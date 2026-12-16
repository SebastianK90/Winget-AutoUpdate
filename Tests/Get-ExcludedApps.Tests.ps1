BeforeAll {
    $functions = Join-Path $PSScriptRoot '../Sources/Winget-AutoUpdate/functions'
    . (Join-Path $functions 'Write-ToLog.ps1')
    . (Join-Path $functions 'Get-ExcludedApps.ps1')
    . (Join-Path $functions 'Read-WauListFile.ps1')

    $script:GPOPath = 'HKLM:\SOFTWARE\Policies\Romanitho\Winget-AutoUpdate\BlackList'
    $script:CurrentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value

    function Set-ListFile([string]$Path, [string[]]$Lines) {
        New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
        Set-Content -Path $Path -Value $Lines
    }
    function Set-LocalList([string[]]$Lines) { Set-ListFile "$WorkingDir\excluded_apps.txt" $Lines }
    function Set-DefaultList([string[]]$Lines) { Set-ListFile "$WorkingDir\config\default_excluded_apps.txt" $Lines }
    function Set-SharedList([string[]]$Lines) { Set-ListFile "$env:ProgramData\Winget-AutoUpdate\excluded_apps.txt" $Lines }
    function Set-ProfileList([string]$ProfileDir, [string[]]$Lines) { Set-ListFile "$ProfileDir\AppData\Local\Winget-AutoUpdate\excluded_apps.txt" $Lines }
}

Describe 'Get-ExcludedApps' {

    BeforeEach {
        # Get-ExcludedApps reads $WorkingDir from the caller's scope, like in Winget-Upgrade.ps1.
        $root = Join-Path $TestDrive ([Guid]::NewGuid())
        $script:WorkingDir = Join-Path $root 'wau'
        New-Item -ItemType Directory -Path "$WorkingDir\config" -Force | Out-Null

        # Isolate from the real machine: fake ProgramData and the current user's profile.
        $script:SavedEnv = @{ ProgramData = $env:ProgramData; USERPROFILE = $env:USERPROFILE; LocalAppData = $env:LocalAppData }
        $env:ProgramData = Join-Path $root 'ProgramData'
        $script:MyProfile = Join-Path $root 'Users\me'
        $env:USERPROFILE = $MyProfile
        $env:LocalAppData = Join-Path $MyProfile 'AppData\Local'
        $script:IsSystem = $false

        Mock Write-ToLog {}
        Mock Test-Path { $false } -ParameterFilter { $Path -eq $script:GPOPath }
    }

    AfterEach {
        $env:ProgramData = $SavedEnv.ProgramData
        $env:USERPROFILE = $SavedEnv.USERPROFILE
        $env:LocalAppData = $SavedEnv.LocalAppData
    }

    It 'returns nothing when no list exists' {
        @(Get-ExcludedApps).Count | Should -Be 0
    }

    It 'uses the default list when there is no local list' {
        Set-DefaultList 'Default.One', 'Default.Two'

        Get-ExcludedApps | Should -Be @('Default.One', 'Default.Two')
    }

    It 'prefers the local list over the default list' {
        Set-DefaultList 'Default.One'
        Set-LocalList 'Local.One'

        Get-ExcludedApps | Should -Be @('Local.One')
    }

    It 'trims entries and drops blank lines and comments' {
        Set-LocalList '  Local.One  ', '', '   ', "`tLocal.Two", '# comment'

        Get-ExcludedApps | Should -Be @('Local.One', 'Local.Two')
    }

    It 'merges the GPO list with the machine admin list and skips the default list' {
        Set-DefaultList 'Default.One'
        Set-LocalList 'Local.One'
        $script:GpoValues = @{ '1' = ' Gpo.One '; '2' = 'Gpo.Two' }
        Mock Test-Path { $true } -ParameterFilter { $Path -eq $script:GPOPath }
        Mock Get-Item { [PSCustomObject]@{ Property = @('1', '2') } } -ParameterFilter { $Path -eq $script:GPOPath }
        Mock Get-ItemPropertyValue { $script:GpoValues[$Name] } -ParameterFilter { $Path -eq $script:GPOPath }

        Get-ExcludedApps | Should -Be @('Gpo.One', 'Gpo.Two', 'Local.One')
        Should -Invoke Write-ToLog -ParameterFilter { $LogMsg -eq 'Exclude app (GPO): Gpo.One' } -Times 1
    }

    Context 'user-writable lists' {

        It 'ignores ProgramData and profile lists for machine-scoped apps' {
            Set-DefaultList 'Default.One'
            Set-SharedList 'Shared.One'
            Set-ProfileList $MyProfile 'Profile.One'

            $app = [pscustomobject]@{ Id = 'Some.App'; Scope = 'machine'; UserSid = '' }
            Get-ExcludedApps -App $app | Should -Be @('Default.One')
        }

        It 'ignores user lists when no app is given' {
            Set-SharedList 'Shared.One'
            Set-ProfileList $MyProfile 'Profile.One'

            @(Get-ExcludedApps).Count | Should -Be 0
        }

        It 'applies ProgramData and own profile lists to the current user''s apps' {
            Set-SharedList 'Shared.One'
            Set-ProfileList $MyProfile 'Profile.One'

            $app = [pscustomobject]@{ Id = 'Some.App'; Scope = 'user'; UserSid = $CurrentSid }
            Get-ExcludedApps -App $app | Should -Be @('Shared.One', 'Profile.One')
        }

        It 'ignores oversized user-writable lists' {
            Set-SharedList ('x' * 70KB)
            Set-ProfileList $MyProfile 'Profile.One'

            $app = [pscustomobject]@{ Id = 'Some.App'; Scope = 'user'; UserSid = $CurrentSid }
            Get-ExcludedApps -App $app | Should -Be @('Profile.One')
        }

        It 'does not apply the current profile to another user''s app' {
            Set-ProfileList $MyProfile 'Profile.One'

            $app = [pscustomobject]@{ Id = 'Some.App'; Scope = 'user'; UserSid = 'S-1-5-21-1-2-3-9999' }
            @(Get-ExcludedApps -App $app).Count | Should -Be 0
        }

        It 'as SYSTEM, reads only the profile of the app owner' {
            $script:IsSystem = $true
            $owner = Join-Path (Split-Path $MyProfile) 'owner'
            $other = Join-Path (Split-Path $MyProfile) 'other'
            Set-ProfileList $owner 'Owner.One'
            Set-ProfileList $other 'Other.One'
            $script:OwnerProfile = $owner
            Mock Get-ItemProperty { [pscustomobject]@{ ProfileImagePath = $script:OwnerProfile } } -ParameterFilter { $LiteralPath -like '*ProfileList\S-1-5-21-1-2-3-1001' }

            $userApp = [pscustomobject]@{ Id = 'Some.App'; Scope = 'user'; UserSid = 'S-1-5-21-1-2-3-1001' }
            Get-ExcludedApps -App $userApp | Should -Be @('Owner.One')

            $machineApp = [pscustomobject]@{ Id = 'Some.App'; Scope = 'machine'; UserSid = '' }
            @(Get-ExcludedApps -App $machineApp).Count | Should -Be 0
        }
    }
}
