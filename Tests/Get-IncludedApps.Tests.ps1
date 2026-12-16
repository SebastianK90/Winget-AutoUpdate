BeforeAll {
    $functions = Join-Path $PSScriptRoot '../Sources/Winget-AutoUpdate/functions'
    . (Join-Path $functions 'Write-ToLog.ps1')
    . (Join-Path $functions 'Get-IncludedApps.ps1')
    . (Join-Path $functions 'Read-WauListFile.ps1')
    $script:GPOPath = 'HKLM:\SOFTWARE\Policies\Romanitho\Winget-AutoUpdate\WhiteList'
}

Describe 'Get-IncludedApps' {

    BeforeEach {
        $root = Join-Path $TestDrive ([Guid]::NewGuid())
        $script:WorkingDir = Join-Path $root 'wau'
        New-Item -ItemType Directory -Path $WorkingDir -Force | Out-Null
        $script:SavedProgramData = $env:ProgramData
        $env:ProgramData = Join-Path $root 'ProgramData'
        New-Item -ItemType Directory -Path "$env:ProgramData\Winget-AutoUpdate" -Force | Out-Null
        Set-Content "$env:ProgramData\Winget-AutoUpdate\included_apps.txt" 'Shared.App'
        Mock Write-ToLog {}
        Mock Test-Path { $false } -ParameterFilter { $Path -eq $script:GPOPath }
    }

    AfterEach { $env:ProgramData = $SavedProgramData }

    It 'uses the user-writable ProgramData list for user-scoped apps' {
        Get-IncludedApps -App ([pscustomobject]@{ Scope = 'user' }) | Should -Be 'Shared.App'
    }

    It 'never uses the ProgramData list for machine-scoped apps' {
        @(Get-IncludedApps -App ([pscustomobject]@{ Scope = 'machine' })).Count | Should -Be 0
    }

    It 'never uses the ProgramData list without an app' {
        @(Get-IncludedApps).Count | Should -Be 0
    }

    It 'ignores an oversized ProgramData list' {
        Set-Content "$env:ProgramData\Winget-AutoUpdate\included_apps.txt" ('x' * 70KB)
        @(Get-IncludedApps -App ([pscustomobject]@{ Scope = 'user' })).Count | Should -Be 0
    }

    It 'prefers the admin file in the WAU folder' {
        Set-Content "$WorkingDir\included_apps.txt" 'Admin.App'
        Get-IncludedApps -App ([pscustomobject]@{ Scope = 'user' }) | Should -Be 'Admin.App'
    }
}
