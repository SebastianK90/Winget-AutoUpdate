BeforeAll {
    $functions = Join-Path $PSScriptRoot '../Sources/Winget-AutoUpdate/functions'
    . (Join-Path $functions 'Write-ToLog.ps1')
    . (Join-Path $functions 'Scope-Updates.ps1')
    . (Join-Path $functions 'Get-WingetOutdatedApps.ps1')
}

Describe 'Deadline values' {
    It 'stores UTC with a Z suffix and reads it back as the same instant' {
        $local = [datetime]::new(2026, 7, 1, 14, 30, 0, [DateTimeKind]::Local)
        $stored = ConvertTo-WauDeadlineValue $local
        $stored | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$'
        (ConvertFrom-WauDeadlineValue $stored) | Should -Be $local
    }

    It 'reads values from earlier versions as local time' {
        (ConvertFrom-WauDeadlineValue '2026-12-01 08:30:00') | Should -Be ([datetime]::new(2026, 12, 1, 8, 30, 0))
        (ConvertFrom-WauDeadlineValue '2026-12-15') | Should -Be ([datetime]::new(2026, 12, 15))
    }

    It 'returns nothing for <Value>' -ForEach @(@{ Value = '' }, @{ Value = 'garbage' }, @{ Value = '01/12/2026' }, @{ Value = '2026-13-01T00:00:00Z' }) {
        ConvertFrom-WauDeadlineValue $Value | Should -BeNullOrEmpty
    }
}

Describe 'User request expiry' {
    It 'accepts a request until it expires' {
        Test-WauUserRequestCurrent ([pscustomobject]@{ ExpiresUtc = [datetime]::UtcNow.AddMinutes(5).ToString('o') }) | Should -BeTrue
    }

    It 'skips <Name>' -ForEach @(
        @{ Name = 'an expired request'; Request = [pscustomobject]@{ ExpiresUtc = [datetime]::UtcNow.AddMinutes(-5).ToString('o') } }
        @{ Name = 'a request from an earlier version without expiry'; Request = [pscustomobject]@{ RequestId = 'x' } }
        @{ Name = 'an unreadable expiry'; Request = [pscustomobject]@{ ExpiresUtc = 'soon' } }
    ) {
        Test-WauUserRequestCurrent $Request | Should -BeFalse
    }
}

Describe 'Get-WingetOutdatedApps with an unknown table format' {
    BeforeEach { $script:IsSystem = $true }

    It 'rejects a printed table without a single parsable row' {
        Mock Invoke-WauWingetList {
            [pscustomobject]@{ ExitCode = 0; Details = $false; Output = "Name Id Version Available Source`n-----------------------------------`nsomething unexpected" }
        }
        { Get-WingetOutdatedApps -src winget -Scope machine } | Should -Throw '*Unrecognized WinGet table format*'
    }

    It 'treats "no packages found" as an empty inventory' {
        Mock Invoke-WauWingetList { [pscustomobject]@{ ExitCode = -1978335212; Details = $false; Output = 'No installed package found matching input criteria.' } }
        @(Get-WingetOutdatedApps -src winget -Scope machine).Count | Should -Be 0
    }

    It 'returns a single outdated app (PS 5.1 unrolls one-item arrays)' {
        Mock Invoke-WauWingetList {
            [pscustomobject]@{ ExitCode = 0; Details = $false; Output = @(
                'Name          Id              Version  Available  Source'
                '--------------------------------------------------------'
                'Demo App      Demo.App        1.0      2.0        winget'
            ) -join "`n"
            }
        }
        $apps = @(Get-WingetOutdatedApps -src winget -Scope machine)
        $apps.Count | Should -Be 1
        $apps[0].Id | Should -Be 'Demo.App'
        $apps[0].AvailableVersion | Should -Be '2.0'
    }
}

# The remaining tests use Pester's TestRegistry drive and run on Windows only.
Describe 'Declined scope migrations' -Skip:(-not $IsWindows -and $PSVersionTable.PSVersion.Major -ge 6) {
    BeforeEach {
        $script:Path = 'TestRegistry:\Declined'
        $script:app = [pscustomobject]@{ Id = 'Demo.App'; AvailableVersion = '2.0' }
    }

    It 'remembers a decline only for the declined version' {
        Test-WauScopeMigrationDeclined -App $app -Path $Path | Should -BeFalse
        Set-WauScopeMigrationDeclined -App $app -Path $Path
        Test-WauScopeMigrationDeclined -App $app -Path $Path | Should -BeTrue
        $app.AvailableVersion = '3.0'
        Test-WauScopeMigrationDeclined -App $app -Path $Path | Should -BeFalse
    }
}

Describe 'Prompt reminders' -Skip:(-not $IsWindows -and $PSVersionTable.PSVersion.Major -ge 6) {
    BeforeEach {
        $script:Path = 'TestRegistry:\Reminders'
        Mock Write-ToLog {}
        Mock Get-ScheduledTask { $null }
    }

    It 'keeps one reminder per user' {
        $at = (Get-Date).AddHours(2)
        Set-WauPromptReminder -UserSid 'S-1-5-21-1-2-3-1001' -At $at -Path $Path
        (Get-WauNextPromptTime -UserSid 'S-1-5-21-1-2-3-1001' -Path $Path) | Should -BeGreaterThan $at.AddSeconds(-1)
        Get-WauNextPromptTime -UserSid 'S-1-5-21-1-2-3-1002' -Path $Path | Should -BeNullOrEmpty
        Clear-WauPromptReminder -UserSid 'S-1-5-21-1-2-3-1001' -Path $Path
        Get-WauNextPromptTime -UserSid 'S-1-5-21-1-2-3-1001' -Path $Path | Should -BeNullOrEmpty
    }
}

Describe 'Get-WauScopelessInstallerType' {
    BeforeAll { $script:fc = [pscustomobject]@{ Id = 'Rem0o.FanControl'; AvailableVersion = '289' } }

    It 'returns a type that is only selectable without --scope' {
        # FanControl: inno without scope, portable zip with scope.
        Mock Get-WauInstallerSupport { if ($Scope -eq 'any' -and $InstallerType -eq 'inno') { 'Supported' } else { 'Unknown' } }
        Get-WauScopelessInstallerType $fc winget | Should -Be 'inno'
    }

    It 'ignores types that declare the machine or user scope' {
        Mock Get-WauInstallerSupport { if ($Scope -in 'any', 'user') { 'Supported' } else { 'Unknown' } }
        Get-WauScopelessInstallerType $fc winget | Should -BeNullOrEmpty
    }

    It 'returns a scope-less MSI type (<MsiType>)' -ForEach @(@{ MsiType = 'msi' }, @{ MsiType = 'wix' }) {
        # Audacity 4: only wix without scope.
        Mock Get-WauInstallerSupport { if ($Scope -eq 'any' -and $InstallerType -eq $MsiType) { 'Supported' } else { 'Unavailable' } }
        Get-WauScopelessInstallerType $fc winget | Should -Be $MsiType
    }

    It 'returns nothing when no EXE or MSI installer exists' {
        Mock Get-WauInstallerSupport { 'Unknown' }
        Get-WauScopelessInstallerType $fc winget | Should -BeNullOrEmpty
    }
}

Describe 'Get-WauPromptAnswer' {
    BeforeAll {
        $script:Pending = [pscustomobject]@{ Apps = @(
            [pscustomobject]@{ Key = 'm1'; Id = 'Machine.App'; Scope = 'machine'; CanUpdate = $true }
            [pscustomobject]@{ Key = 'u1'; Id = 'User.App'; Scope = 'user'; CanUpdate = $true }
            [pscustomobject]@{ Key = 'b1'; Id = 'Blocked.App'; Scope = 'machine'; CanUpdate = $false }
        ) }
    }

    It 'keeps only keys that SYSTEM offered as updatable' {
        $answer = Get-WauPromptAnswer -Pending $Pending -Response ([pscustomobject]@{
            Action = 'UpdateNow'; Keys = @('m1', 'b1', 'Evil.App'); Migrations = @() })
        @($answer.Apps.Key) | Should -Be @('m1')
    }

    It 'takes app data from the offer, not from the answer' {
        $answer = Get-WauPromptAnswer -Pending $Pending -Response ([pscustomobject]@{
            Action = 'UpdateNow'; Keys = @('u1'); Apps = @([pscustomobject]@{ Key = 'u1'; Id = 'Evil.App'; Scope = 'machine' }) })
        $answer.Apps[0].Id | Should -Be 'User.App'
        $answer.Apps[0].Scope | Should -Be 'user'
    }

    It 'accepts migrations only for offered user-scoped apps' {
        $answer = Get-WauPromptAnswer -Pending $Pending -Response ([pscustomobject]@{
            Action = 'UpdateNow'; Keys = @('m1', 'u1'); Migrations = @('m1', 'u1', 'Evil.App') })
        @($answer.Migrations) | Should -Be @('u1')
    }

    It 'rejects unknown actions' {
        (Get-WauPromptAnswer -Pending $Pending -Response ([pscustomobject]@{ Action = 'Install' })).Action | Should -Be ''
    }
}

Describe 'Use-WauMigrationApproval' {
    BeforeEach {
        $script:App = [pscustomobject]@{ Id = 'Plezy.App'; AvailableVersion = '1.2.3'; UserSid = 'S-1-5-21-1-2-3-1001' }
        Mock Remove-ItemProperty {}
    }

    It 'accepts a fresh approval for the same version once' {
        Mock Get-ItemProperty { [pscustomobject]@{ 'Plezy.App' = "1.2.3|$([datetime]::UtcNow.AddMinutes(-5).ToString('o'))|S-1-5-21-1-2-3-1001" } }
        Use-WauMigrationApproval -App $App -Path 'HKLM:\x' | Should -BeTrue
        Should -Invoke Remove-ItemProperty -Times 1 -Exactly
    }

    It 'rejects <Name>' -ForEach @(
        @{ Name = 'a missing approval'; Value = $null }
        @{ Name = 'another version'; Value = "1.2.4|$([datetime]::UtcNow.ToString('o'))|S-1-5-21-1-2-3-1001" }
        @{ Name = 'another user'; Value = "1.2.3|$([datetime]::UtcNow.ToString('o'))|S-1-5-21-1-2-3-1002" }
        @{ Name = 'an approval without user (3.0.4)'; Value = "1.2.3|$([datetime]::UtcNow.ToString('o'))" }
        @{ Name = 'an expired approval'; Value = "1.2.3|$([datetime]::UtcNow.AddHours(-3).ToString('o'))" }
        @{ Name = 'a future timestamp'; Value = "1.2.3|$([datetime]::UtcNow.AddDays(1).ToString('o'))" }
        @{ Name = 'an unreadable value'; Value = 'garbage' }
    ) {
        $v = $Value
        Mock Get-ItemProperty { [pscustomobject]@{ 'Plezy.App' = $v } }.GetNewClosure()
        Use-WauMigrationApproval -App $App -Path 'HKLM:\x' | Should -BeFalse
    }
}

Describe 'Remove-WauRequestDirectory' {
    BeforeEach { Mock Write-ToLog {} }

    It 'removes a link inside the folder without touching its target' {
        $target = Join-Path $TestDrive 'outside'
        New-Item -ItemType Directory -Path $target | Out-Null
        Set-Content (Join-Path $target 'keep.txt') 'x'
        $request = Join-Path $TestDrive 'request'
        New-Item -ItemType Directory -Path (Join-Path $request 'response') -Force | Out-Null
        Set-Content (Join-Path $request 'response/result.json') '{}'
        New-Item -ItemType SymbolicLink -Path (Join-Path $request 'response/link') -Target $target | Out-Null

        Remove-WauRequestDirectory -Path $request

        $request | Should -Not -Exist
        Join-Path $target 'keep.txt' | Should -Exist
    }
}

Describe 'User response file' {
    BeforeEach {
        Mock Start-Sleep {}
        $script:Path = Join-Path $TestDrive 'result.json'
        Set-Content -LiteralPath $Path -Value '' -NoNewline
    }

    It 'returns nothing while the file is empty' {
        Read-WauResponseJson -Path $Path | Should -BeNullOrEmpty
    }

    It 'returns nothing for a partly written answer' {
        Set-Content -LiteralPath $Path -Value '{"Action":' -NoNewline
        Read-WauResponseJson -Path $Path | Should -BeNullOrEmpty
    }

    It 'reads back what was written in place, replacing a longer earlier answer' {
        Write-WauResponseJson -Path $Path -Value ([pscustomobject]@{ Action = 'Remind'; Keys = @('a', 'b', 'c') })
        Write-WauResponseJson -Path $Path -Value ([pscustomobject]@{ Action = 'UpdateNow' })
        (Read-WauResponseJson -Path $Path).Action | Should -Be 'UpdateNow'
    }

    It 'never creates the file' {
        Remove-Item -LiteralPath $Path
        { Write-WauResponseJson -Path $Path -Value @{} } | Should -Throw
        $Path | Should -Not -Exist
    }

    It 'rejects an oversized answer' {
        Set-Content -LiteralPath $Path -Value ('x' * 2KB) -NoNewline
        { Read-WauResponseJson -Path $Path -MaxBytes 1KB } | Should -Throw
    }
}
