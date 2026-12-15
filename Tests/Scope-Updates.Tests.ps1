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

    It 'returns nothing when no EXE-family installer exists' {
        Mock Get-WauInstallerSupport { 'Unknown' }
        Get-WauScopelessInstallerType $fc winget | Should -BeNullOrEmpty
    }
}
