BeforeAll {
    $functions = Join-Path $PSScriptRoot '../Sources/Winget-AutoUpdate/functions'
    . (Join-Path $functions 'Write-ToLog.ps1')
    . (Join-Path $functions 'Scope-Updates.ps1')
    . (Join-Path $functions 'Get-UpdateDeadlines.ps1')

    $script:RegPath = 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate\UpdateDeadlines'

    # Builds a fake registry key (as returned by Get-ChildItem) plus its values.
    function New-FakeEntry {
        param([string]$Name, [hashtable]$Values)
        $path = "$script:RegPath\$Name"
        $script:Values[$path] = if ($Values) { [PSCustomObject]$Values } else { $null }
        [PSCustomObject]@{ PSPath = $path; PSChildName = $Name }
    }
}

Describe 'Get-UpdateDeadlines' {

    BeforeEach {
        $script:Values = @{}
        $script:Entries = @()
        Mock Write-ToLog {}
        Mock Test-Path { $true } -ParameterFilter { $Path -eq $script:RegPath }
        Mock Get-ChildItem { $script:Entries }
        Mock Get-ItemProperty {
            $key = if ($LiteralPath) { $LiteralPath } else { $Path }
            $script:Values["$key"]
        }
        Mock Remove-Item {}
        Mock Remove-WauUpdateDeadline {}
    }

    It 'returns nothing when the deadline key does not exist' {
        Mock Test-Path { $false } -ParameterFilter { $Path -eq $script:RegPath }

        @(Get-UpdateDeadlines).Count | Should -Be 0
        Should -Invoke Get-ChildItem -Times 0
    }

    It 'ignores keys that do not have both FirstDetected and Deadline' {
        $script:Entries = @(
            New-FakeEntry 'OnlyFirst' @{ FirstDetected = '2026-12-01' }
            New-FakeEntry 'Container' $null
        )

        @(Get-UpdateDeadlines).Count | Should -Be 0
    }

    It 'parses all supported date formats and maps the registry values' {
        $script:Entries = @(
            New-FakeEntry 'Vendor.App' @{
                FirstDetected    = '2026-12-01 08:30:00'
                Deadline         = '2026-12-08T08:30:00'
                AvailableVersion = '2.0.0'
                PackageId        = 'Vendor.App'
                Source           = 'winget'
                Scope            = 'machine'
                IdentityKey      = 'ABC123'
            }
            New-FakeEntry 'Legacy.App' @{ FirstDetected = '2026-12-01'; Deadline = '2026-12-15' }
        )

        $result = @(Get-UpdateDeadlines)

        $result.Count | Should -Be 2
        $scoped = $result | Where-Object AppId -eq 'ABC123'
        $scoped.IdentityKey | Should -Be 'ABC123'
        $scoped.Id | Should -Be 'Vendor.App'
        $scoped.Scope | Should -Be 'machine'
        $scoped.AvailableVersion | Should -Be '2.0.0'
        $scoped.FirstDetected | Should -Be ([DateTime]'2026-12-01 08:30:00')
        $scoped.Deadline | Should -Be ([DateTime]'2026-12-08 08:30:00')

        # Legacy entries without IdentityKey fall back to the key name.
        $legacy = $result | Where-Object AppId -eq 'Legacy.App'
        $legacy.Deadline | Should -Be ([DateTime]'2026-12-15')
    }

    It 'purges entries with unparseable dates instead of returning them' {
        $script:Entries = @(
            New-FakeEntry 'Bad.Legacy' @{ FirstDetected = '01/12/2026'; Deadline = '2026-12-15' }
            New-FakeEntry 'Bad.Scoped' @{ FirstDetected = '2026-12-01'; Deadline = 'garbage'; PackageId = 'Bad.Scoped'; Scope = 'machine' }
        )

        @(Get-UpdateDeadlines).Count | Should -Be 0
        Should -Invoke Remove-Item -Times 1 -ParameterFilter { $Path -eq "$script:RegPath\Bad.Legacy" }
        Should -Invoke Remove-WauUpdateDeadline -Times 1 -ParameterFilter { $App.PackageId -eq 'Bad.Scoped' }
        Should -Invoke Write-ToLog -ParameterFilter { $LogMsg -like '*corrupt date values*' } -Times 2
    }

    It 'does not purge anything when OutdatedApps is not passed' {
        $script:Entries = @(New-FakeEntry 'Some.App' @{ FirstDetected = '2026-12-01'; Deadline = '2026-12-15' })

        @(Get-UpdateDeadlines).Count | Should -Be 1
        Should -Invoke Remove-Item -Times 0
        Should -Invoke Remove-WauUpdateDeadline -Times 0
    }

    It 'keeps entries still outdated and purges the rest' {
        $outdated = [PSCustomObject]@{ Id = 'Still.Outdated'; Source = 'winget'; Scope = 'machine'; UserSid = $null }
        $key = Get-WauAppKey $outdated
        $script:Entries = @(
            New-FakeEntry 'Still.Outdated' @{ FirstDetected = '2026-12-01'; Deadline = '2026-12-15'; IdentityKey = $key; PackageId = 'Still.Outdated'; Scope = 'machine' }
            New-FakeEntry 'Updated.Scoped' @{ FirstDetected = '2026-12-01'; Deadline = '2026-12-15'; IdentityKey = 'OTHER'; PackageId = 'Updated.Scoped'; Scope = 'machine' }
            New-FakeEntry 'Updated.Legacy' @{ FirstDetected = '2026-12-01'; Deadline = '2026-12-15' }
        )

        $result = @(Get-UpdateDeadlines -OutdatedApps @($outdated))

        $result.Count | Should -Be 1
        $result[0].AppId | Should -Be $key
        Should -Invoke Remove-WauUpdateDeadline -Times 1 -ParameterFilter { $App.PackageId -eq 'Updated.Scoped' }
        Should -Invoke Remove-Item -Times 1 -ParameterFilter { $Path -eq "$script:RegPath\Updated.Legacy" }
    }

    It 'purges every entry when OutdatedApps is an empty list' {
        $script:Entries = @(New-FakeEntry 'Some.App' @{ FirstDetected = '2026-12-01'; Deadline = '2026-12-15' })

        @(Get-UpdateDeadlines -OutdatedApps @()).Count | Should -Be 0
        Should -Invoke Remove-Item -Times 1
    }
}
