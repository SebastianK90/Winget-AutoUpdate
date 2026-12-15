BeforeAll {
    $functions = Join-Path $PSScriptRoot '../Sources/Winget-AutoUpdate/functions'
    . (Join-Path $functions 'Write-ToLog.ps1')
    . (Join-Path $functions 'Get-ExcludedApps.ps1')

    $script:GPOPath = 'HKLM:\SOFTWARE\Policies\Romanitho\Winget-AutoUpdate\BlackList'

    function Set-LocalList([string[]]$Lines) { Set-Content -Path "$WorkingDir\excluded_apps.txt" -Value $Lines }
    function Set-DefaultList([string[]]$Lines) { Set-Content -Path "$WorkingDir\config\default_excluded_apps.txt" -Value $Lines }
}

Describe 'Get-ExcludedApps' {

    BeforeEach {
        # Get-ExcludedApps reads $WorkingDir from the caller's scope, like in Winget-Upgrade.ps1.
        $script:WorkingDir = Join-Path $TestDrive ([Guid]::NewGuid())
        New-Item -ItemType Directory -Path $WorkingDir | Out-Null
        New-Item -ItemType Directory -Path "$WorkingDir\config" | Out-Null
        Mock Write-ToLog {}
        Mock Test-Path { $false } -ParameterFilter { $Path -eq $script:GPOPath }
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

    It 'trims entries and drops blank lines' {
        Set-LocalList '  Local.One  ', '', '   ', "`tLocal.Two"

        Get-ExcludedApps | Should -Be @('Local.One', 'Local.Two')
    }

    It 'prefers the GPO list over local and default lists' {
        Set-DefaultList 'Default.One'
        Set-LocalList 'Local.One'
        $script:GpoValues = @{ '1' = ' Gpo.One '; '2' = 'Gpo.Two' }
        Mock Test-Path { $true } -ParameterFilter { $Path -eq $script:GPOPath }
        Mock Get-Item { [PSCustomObject]@{ Property = @('1', '2') } } -ParameterFilter { $Path -eq $script:GPOPath }
        Mock Get-ItemPropertyValue { $script:GpoValues[$Name] } -ParameterFilter { $Path -eq $script:GPOPath }

        Get-ExcludedApps | Should -Be @('Gpo.One', 'Gpo.Two')
        Should -Invoke Write-ToLog -ParameterFilter { $LogMsg -eq 'Exclude app Gpo.One' } -Times 1
    }
}
