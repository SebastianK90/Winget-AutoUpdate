# Installs, upgrades, runs and removes the real WAU.msi. It changes the machine it
# runs on, so it is meant for a disposable GitHub runner only. The name does not
# end in .Tests.ps1 on purpose: "Invoke-Pester Tests" must not pick it up.
#
# WAU_NEW_MSI: the MSI under test. WAU_OLD_MSI: the last published release.

BeforeDiscovery {
    if (-not $env:GITHUB_ACTIONS) { throw 'This test installs and removes WAU and other apps. Run it on a GitHub runner only.' }

    # Real packages, one per way an update can reach WinGet. All of them are
    # updated from the previous to the current version in the catalog. They must
    # not be part of the runner image, or the old version cannot be installed.
    $apps = @(
        @{ Id = 'PuTTY.PuTTY'; Why = 'installer with a machine scope' }
        @{ Id = 'EuroOffice.DesktopEditors'; Why = 'EXE without a scope, PR 37' }
        @{ Id = 'Audacity.Audacity'; Why = 'MSI without a scope, PR 39' }
    )
}

BeforeAll {
    $wauKey = 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate'
    $installDir = Join-Path $env:ProgramFiles 'Winget-AutoUpdate'
    $taskNames = '', '-Notify', '-Policies', '-Reminder', '-UpdateNow', '-UpdatePrompt', '-UserContext' |
        ForEach-Object { "Winget-AutoUpdate$_" }

    function Invoke-Msi([string[]]$Arguments) {
        $log = Join-Path $env:RUNNER_TEMP "msi-$([guid]::NewGuid().ToString('N')).log"
        $process = Start-Process msiexec.exe -ArgumentList ($Arguments + @('/qn', '/norestart', '/l*v', "`"$log`"")) -Wait -PassThru
        if ($process.ExitCode -ne 0) { Get-Content $log -Tail 80 | Out-Host }
        $process.ExitCode
    }
    function Get-WauUninstallEntry {
        Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' |
            Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -eq 'Winget-AutoUpdate' }
    }
    # The version after the id; a later column holds the available version.
    # Trailing zeros are dropped: an app can register 9.3.10 as 9.3.10.0.
    function Get-InstalledVersion([string]$Id) {
        $list = winget list --id $Id --exact --source winget --scope machine --accept-source-agreements | Out-String
        if ($list -match "\s$([regex]::Escape($Id))\s+(\S+)") { $Matches[1] -replace '(\.0)+$' }
    }
    function Get-WauTaskName { @(Get-ScheduledTask -TaskPath '\WAU\' -ErrorAction SilentlyContinue).TaskName | Sort-Object }
}

Describe 'Upgrade from the last release' {
    BeforeAll {
        $oldExit = Invoke-Msi '/i', "`"$env:WAU_OLD_MSI`"", 'NOTIFICATIONLEVEL=None', 'UPDATESINTERVAL=Weekly', 'UPDATESATTIME=03:00:00', 'DEFERRALDAYS=3'
        Set-Content (Join-Path $installDir 'excluded_apps.txt') 'Demo.Excluded'
        $newExit = Invoke-Msi '/i', "`"$env:WAU_NEW_MSI`""
    }

    It 'installs both versions without an error' {
        $oldExit | Should -Be 0
        $newExit | Should -Be 0
    }

    It 'leaves one entry in the installed apps, with the new version' {
        $entry = @(Get-WauUninstallEntry)
        $entry.Count | Should -Be 1
        $entry[0].DisplayVersion | Should -BeLike "$env:WAU_NEW_VERSION*"
    }

    It 'keeps the settings and the app list' {
        $config = Get-ItemProperty $wauKey
        $config.WAU_NotificationLevel | Should -Be 'None'
        $config.WAU_UpdatesInterval | Should -Be 'Weekly'
        $config.WAU_UpdatesAtTime | Should -Be '03:00:00'
        $config.WAU_DeferralDays | Should -Be '3'
        Get-Content (Join-Path $installDir 'excluded_apps.txt') | Should -Be 'Demo.Excluded'
    }

    It 'registers all scheduled tasks' {
        Get-WauTaskName | Should -Be $taskNames
        (Get-ScheduledTask -TaskPath '\WAU\' -TaskName 'Winget-AutoUpdate').Principal.UserId | Should -Be 'SYSTEM'
    }

    # Scripts in this folder run as SYSTEM.
    It 'gives users no write access to the installation' {
        $write = [Security.AccessControl.FileSystemRights]'WriteData, AppendData, Delete, DeleteSubdirectoriesAndFiles, ChangePermissions, TakeOwnership'
        $writable = foreach ($item in @(Get-Item $installDir) + @(Get-ChildItem $installDir -Recurse -Force)) {
            foreach ($rule in (Get-Acl $item.FullName).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
                if ($rule.AccessControlType -eq 'Allow' -and ($rule.FileSystemRights -band $write) -and
                    $rule.IdentityReference.Value -notin 'S-1-5-18', 'S-1-5-32-544') { "$($item.FullName): $($rule.IdentityReference)" }
            }
        }
        $writable | Should -BeNullOrEmpty
    }
}

Describe 'App updates as SYSTEM' {
    BeforeAll {
        $wauLog = Join-Path $installDir 'logs\updates.log'
        $versions = @{}
        foreach ($app in 'PuTTY.PuTTY', 'EuroOffice.DesktopEditors', 'Audacity.Audacity') {
            $lines = @(winget show --id $app --exact --source winget --versions --accept-source-agreements)
            $list = @($lines | Select-Object -Skip (1 + [array]::FindIndex([string[]]$lines, [Predicate[string]] { $args[0] -match '^-+$' })) |
                    ForEach-Object Trim | Where-Object { $_ })
            # Audacity lists one release as both 4.0.2 and 4.0.2.<build>.
            $old = $list | Where-Object { -not $list[0].StartsWith($_) } | Select-Object -First 1
            Write-Host "Installing $app $old, versions: $(($list | Select-Object -First 6) -join ', ')"
            winget install --id $app --exact --source winget --version $old --silent --disable-interactivity --accept-package-agreements --accept-source-agreements |
                Where-Object { $_ -notlike '   *' } | Out-Host
            $versions[$app] = @{ New = $list[0] -replace '(\.0)+$'; Before = Get-InstalledVersion $app }
        }

        # Only these apps, no deferral: the runner image contains many outdated ones.
        Set-ItemProperty $wauKey WAU_UseWhiteList 1
        Set-ItemProperty $wauKey WAU_DeferralDays '0'
        Set-ItemProperty $wauKey WAU_DoNotRunOnMetered '0'
        Set-Content (Join-Path $installDir 'included_apps.txt') @($versions.Keys)

        Start-ScheduledTask -TaskPath '\WAU\' -TaskName 'Winget-AutoUpdate'
        $deadline = (Get-Date).AddMinutes(20)
        do { Start-Sleep 5 }
        until ((Get-Date) -gt $deadline -or ((Test-Path $wauLog) -and (Select-String $wauLog -Pattern 'End of process!' -SimpleMatch -Quiet)))
        if (Test-Path $wauLog) { Get-Content $wauLog -Encoding UTF8 | Out-Host }
    }

    It 'finishes the run' {
        $wauLog | Should -FileContentMatch 'End of process!'
    }

    It 'updates <Id> (<Why>)' -ForEach $apps {
        $versions[$Id].Before | Should -Not -BeNullOrEmpty -Because 'an older version must be installed first'
        $versions[$Id].Before | Should -Not -Be $versions[$Id].New
        Get-InstalledVersion $Id | Should -Be $versions[$Id].New
    }
}

Describe 'Uninstall' {
    BeforeAll {
        $exit = Invoke-Msi '/x', "`"$env:WAU_NEW_MSI`""
    }

    It 'removes the app, its tasks and its scripts' {
        $exit | Should -Be 0
        Get-WauUninstallEntry | Should -BeNullOrEmpty
        Get-WauTaskName | Should -BeNullOrEmpty
        Get-ChildItem $installDir -Recurse -Filter '*.ps1' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }
}
