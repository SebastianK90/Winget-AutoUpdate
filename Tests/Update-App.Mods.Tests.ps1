BeforeAll {
    $functions = Join-Path $PSScriptRoot '../Sources/Winget-AutoUpdate/functions'
    . (Join-Path $functions 'Write-ToLog.ps1')
    . (Join-Path $functions 'ConvertTo-WingetArgumentArray.ps1')
    . (Join-Path $functions 'Test-Mods.ps1')
    . (Join-Path $functions 'Confirm-Installation.ps1')
    . (Join-Path $functions 'Get-AppInfo.ps1')
    . (Join-Path $functions 'Start-NotifTask.ps1')
    . (Join-Path $functions 'Update-App.ps1')
    . (Join-Path $functions 'Scope-Updates.ps1')

    # Stand-in for winget.exe: records its arguments and returns the configured exit code.
    # WingetExit may be an array: one exit code per call, in order.
    function Invoke-FakeWinget {
        $script:WingetCalls += , @($args)
        $codes = @($script:WingetExit)
        $global:LASTEXITCODE = $codes[[math]::Min($script:WingetCalls.Count, $codes.Count) - 1]
    }
    function Set-Mod([string]$Name, [string]$Content = '# mod') { Set-Content -Path (Join-Path "$WorkingDir\mods" $Name) -Value $Content }
}

Describe 'Update-App with mods' {

    BeforeEach {
        $script:WorkingDir = Join-Path $TestDrive ([Guid]::NewGuid())
        New-Item -ItemType Directory -Path "$WorkingDir\mods" -Force | Out-Null
        $script:IsSystem = $true
        $script:InstallOK = 0
        $script:Winget = 'Invoke-FakeWinget'
        $script:WingetCalls = @()
        $script:WingetExit = 0
        $script:LogFile = Join-Path $TestDrive 'updates.log'
        $script:NotifLocale = [xml]'<local><outputs><output><title>t</title><message>m</message></output></outputs></local>'
        $script:app = [pscustomobject]@{ Id = 'Demo.App'; Name = 'Demo'; Version = '1.0'; AvailableVersion = '2.0'; Scope = 'machine'; UserSid = ''; Source = 'winget' }
        Mock Write-ToLog {}
        Mock Start-NotifTask {}
        Mock Get-AppInfo { $null }
        Mock Confirm-Installation { $true }
    }

    It 'updates an app without mods' {
        Update-App $app
        $WingetCalls.Count | Should -Be 1
        $script:InstallOK | Should -Be 1
    }

    It 'updates an app that has only an installed mod and then runs the mod' {
        Set-Mod 'Demo.App-installed.ps1' 'Set-Content -Path $env:WAU_TEST_MARKER -Value ran'
        $env:WAU_TEST_MARKER = Join-Path $TestDrive 'installed.txt'
        Update-App $app
        $WingetCalls.Count | Should -Be 1
        Test-Path $env:WAU_TEST_MARKER | Should -BeTrue
        $script:InstallOK | Should -Be 1
    }

    It 'is not blocked by the global notinstalled mod' {
        Set-Mod '_WAU-notinstalled.ps1'
        Update-App $app
        $WingetCalls.Count | Should -Be 1
    }

    It 'runs the failure mod when the update fails' {
        $script:WingetExit = 1
        Mock Confirm-Installation { $false }
        Set-Mod 'Demo.App-notinstalled.ps1' 'Set-Content -Path $env:WAU_TEST_MARKER -Value ran'
        $env:WAU_TEST_MARKER = Join-Path $TestDrive 'notinstalled.txt'
        Update-App $app
        Test-Path $env:WAU_TEST_MARKER | Should -BeTrue
        $script:InstallOK | Should -Be 0
    }

    It 'skips the update when the preinstall mod returns $false' {
        Set-Mod 'Demo.App-preinstall.ps1' 'return $false'
        Update-App $app
        $WingetCalls.Count | Should -Be 0
    }

    It 'still passes the verified scope to winget when script mods exist' {
        Set-Mod 'Demo.App-upgrade.ps1'
        Update-App $app
        $WingetCalls[0] | Should -Contain '--scope'
        $WingetCalls[0][([array]::IndexOf($WingetCalls[0], '--scope') + 1)] | Should -Be 'machine'
    }

    It 'still refuses override mods, which can change the install scope' {
        Set-Mod 'Demo.App-override.txt' '/S ALLUSERS=1'
        Update-App $app
        $WingetCalls.Count | Should -Be 0
        Should -Invoke Write-ToLog -ParameterFilter { $LogMsg -like 'Update skipped: override/custom*' } -Times 1
    }
}

Describe 'Update-App with installers that declare no scope' {

    BeforeEach {
        $script:WorkingDir = Join-Path $TestDrive ([Guid]::NewGuid())
        New-Item -ItemType Directory -Path "$WorkingDir\mods" -Force | Out-Null
        $script:IsSystem = $true
        $script:InstallOK = 0
        $script:Winget = 'Invoke-FakeWinget'
        $script:WingetCalls = @()
        $script:LogFile = Join-Path $TestDrive 'updates.log'
        $script:NotifLocale = [xml]'<local><outputs><output><title>t</title><message>m</message></output></outputs></local>'
        $script:app = [pscustomobject]@{ Id = 'Rem0o.FanControl'; Name = 'FanControl'; Version = '287'; AvailableVersion = '289'; Scope = 'machine'; UserSid = ''; Source = 'winget' }
        Mock Write-ToLog {}
        Mock Start-NotifTask {}
        Mock Get-AppInfo { $null }
        Mock Confirm-Installation { $true }
        Mock Get-WauScopelessInstallerType { 'inno' }
    }

    It 'retries a machine upgrade once with the installer type instead of --scope after a technology mismatch' {
        $script:WingetExit = @(-1978335090, 0)
        Update-App $app
        $WingetCalls.Count | Should -Be 2
        $WingetCalls[0] | Should -Contain '--scope'
        $WingetCalls[1] | Should -Not -Contain '--scope'
        $WingetCalls[1][([array]::IndexOf($WingetCalls[1], '--installer-type') + 1)] | Should -Be 'inno'
        Should -Invoke Confirm-Installation -ParameterFilter { $Scope -eq 'machine' } -Times 1
        $script:InstallOK | Should -Be 1
    }

    It 'does not retry when every matching installer declares a scope' {
        $script:WingetExit = -1978335090
        Mock Get-WauScopelessInstallerType { $null }
        Update-App $app
        $WingetCalls.Count | Should -Be 1
        $script:InstallOK | Should -Be 0
    }

    It 'does not retry other failures' {
        $script:WingetExit = 1
        Mock Confirm-Installation { $false }
        Update-App $app
        $WingetCalls.Count | Should -Be 1
        Should -Invoke Get-WauScopelessInstallerType -Times 0
    }
}
