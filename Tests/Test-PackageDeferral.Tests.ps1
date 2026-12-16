BeforeAll {
    $functions = Join-Path $PSScriptRoot '../Sources/Winget-AutoUpdate/functions'
    . (Join-Path $functions 'Write-ToLog.ps1')
    . (Join-Path $functions 'Get-WingetPackageReleaseDate.ps1')
    . (Join-Path $functions 'Test-PackageDeferral.ps1')

    function New-TestApp {
        [PSCustomObject]@{ Id = 'Vendor.App'; Name = 'Vendor App'; Version = '1.0.0'; AvailableVersion = '2.0.0' }
    }

    function Set-ReleaseDate([DateTime]$Utc) {
        Mock Get-WingetPackageReleaseDate { [PSCustomObject]@{ ReleaseDateUtc = $Utc; Source = 'test' } }.GetNewClosure()
    }

    function Set-DeferralMod([string]$Content) {
        New-Item -ItemType Directory -Path (Join-Path $script:WorkDir 'mods') -Force | Out-Null
        Set-Content -Path (Join-Path $script:WorkDir "mods\Vendor.App-deferral.txt") -Value $Content
    }
}

Describe 'Test-PackageDeferral' {

    BeforeEach {
        $script:WorkDir = Join-Path $TestDrive ([Guid]::NewGuid())
        New-Item -ItemType Directory -Path $script:WorkDir | Out-Null
        $script:App = New-TestApp
        $script:Config = [PSCustomObject]@{ WAU_DeferralDays = 7 }
        Mock Write-ToLog {}
        Set-ReleaseDate ([DateTime]::UtcNow.AddDays(-2))
    }

    Context 'deferral period' {

        It 'is inactive when no deferral days are configured' {
            $result = Test-PackageDeferral -App $App -Config ([PSCustomObject]@{}) -WorkingDir $WorkDir

            $result | Should -BeFalse
            Should -Invoke Get-WingetPackageReleaseDate -Times 0
        }

        It 'is inactive for sources other than winget' {
            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir -Source 'msstore' | Should -BeFalse
            Should -Invoke Get-WingetPackageReleaseDate -Times 0
        }

        It 'defers a release younger than the policy and annotates the app' {
            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Should -BeTrue

            $App.DeferralDays | Should -Be 7
            $App.DeferralRemainingDays | Should -BeGreaterThan 4.9
            $App.DeferralRemainingDays | Should -BeLessOrEqual 5
            $App.DeferUntil | Should -Not -BeNullOrEmpty
            $App.ReleaseDate | Should -Not -BeNullOrEmpty
        }

        It 'allows a release older than the policy' {
            Set-ReleaseDate ([DateTime]::UtcNow.AddDays(-10))

            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Should -BeFalse
            $App.PSObject.Properties.Name | Should -Not -Contain 'DeferUntil'
        }

        It 'lets a per-app mod override the global setting' {
            Set-DeferralMod '30'
            Set-ReleaseDate ([DateTime]::UtcNow.AddDays(-10))

            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Should -BeTrue
            $App.DeferralDays | Should -Be 30
        }

        It 'lets a per-app mod of 0 disable a global deferral' {
            Set-DeferralMod '0'

            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Should -BeFalse
            Should -Invoke Get-WingetPackageReleaseDate -Times 0
        }

        It 'falls back to the global setting when the mod is not a number' {
            Set-DeferralMod 'abc'

            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Should -BeTrue
            $App.DeferralDays | Should -Be 7
        }
    }

    Context 'release date lookup' {

        It 'proceeds with the update when the lookup fails' {
            Mock Get-WingetPackageReleaseDate { throw 'rate limited' }

            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Should -BeFalse
        }

        It 'proceeds with the update when no release date is found' {
            Mock Get-WingetPackageReleaseDate { $null }

            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Should -BeFalse
        }

        It 'passes the configured GitHub token to the lookup' {
            $Config | Add-Member NoteProperty WAU_GitHubToken 'secret-token'

            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Out-Null
            Should -Invoke Get-WingetPackageReleaseDate -Times 1 -ParameterFilter {
                $Id -eq 'Vendor.App' -and $Version -eq '2.0.0' -and $Token -eq 'secret-token'
            }
        }
    }

    Context 'local cache' {

        It 'writes the release date to the local cache after a lookup' {
            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Out-Null

            $cache = Get-Content (Join-Path $WorkDir 'cache/deferral_cache.json') -Raw | ConvertFrom-Json
            $cache.'Vendor.App'.'2.0.0'.ReleaseDateUtc | Should -Not -BeNullOrEmpty
        }

        It 'uses the local cache on the next run without a lookup' {
            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Should -BeTrue
            Test-PackageDeferral -App (New-TestApp) -Config $Config -WorkingDir $WorkDir | Should -BeTrue

            Should -Invoke Get-WingetPackageReleaseDate -Times 1 -Exactly
        }

        It 'looks up again when only another version is cached' {
            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Out-Null
            $newer = New-TestApp
            $newer.AvailableVersion = '3.0.0'

            Test-PackageDeferral -App $newer -Config $Config -WorkingDir $WorkDir | Out-Null
            Should -Invoke Get-WingetPackageReleaseDate -Times 1 -Exactly -ParameterFilter { $Version -eq '3.0.0' }
        }
    }

    Context 'shared cache' {

        BeforeEach {
            $script:Shared = Join-Path $TestDrive ("shared-" + [Guid]::NewGuid())
            New-Item -ItemType Directory -Path $script:Shared | Out-Null
            $Config | Add-Member NoteProperty WAU_SharedCachePath $script:Shared
        }

        It 'reads the release date from the shared cache without a lookup' {
            @{ Id = 'Vendor.App'; Version = '2.0.0'; ReleaseDateUtc = [DateTime]::UtcNow.AddDays(-1).ToString('o') } |
                ConvertTo-Json | Set-Content (Join-Path $Shared 'Vendor.App#2.0.0.json')

            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Should -BeTrue
            Should -Invoke Get-WingetPackageReleaseDate -Times 0
        }

        It 'ignores a shared entry dated in the future and looks the date up' {
            @{ Id = 'Vendor.App'; Version = '2.0.0'; ReleaseDateUtc = [DateTime]::UtcNow.AddDays(30).ToString('o') } |
                ConvertTo-Json | Set-Content (Join-Path $Shared 'Vendor.App#2.0.0.json')

            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Should -BeTrue
            Should -Invoke Get-WingetPackageReleaseDate -Times 1 -Exactly
        }

        It 'ignores a shared entry for another package version' {
            @{ Id = 'Other.App'; Version = '2.0.0'; ReleaseDateUtc = [DateTime]::UtcNow.AddDays(-1).ToString('o') } |
                ConvertTo-Json | Set-Content (Join-Path $Shared 'Vendor.App#2.0.0.json')

            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Out-Null
            Should -Invoke Get-WingetPackageReleaseDate -Times 1 -Exactly
        }

        It 'never defers longer than from when this client first saw the version' {
            New-Item -ItemType Directory -Path (Join-Path $WorkDir 'cache') -Force | Out-Null
            @{ 'Vendor.App' = @{ '2.0.0' = @{ FirstSeenUtc = [DateTime]::UtcNow.AddDays(-10).ToString('o') } } } |
                ConvertTo-Json -Depth 5 | Set-Content (Join-Path $WorkDir 'cache/deferral_cache.json')
            @{ Id = 'Vendor.App'; Version = '2.0.0'; ReleaseDateUtc = [DateTime]::UtcNow.AddDays(-1).ToString('o') } |
                ConvertTo-Json | Set-Content (Join-Path $Shared 'Vendor.App#2.0.0.json')

            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Should -BeFalse
            Should -Invoke Get-WingetPackageReleaseDate -Times 0
        }

        It 'records when it first saw a version taken from the shared cache' {
            @{ Id = 'Vendor.App'; Version = '2.0.0'; ReleaseDateUtc = [DateTime]::UtcNow.AddDays(-1).ToString('o') } |
                ConvertTo-Json | Set-Content (Join-Path $Shared 'Vendor.App#2.0.0.json')

            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Out-Null
            $cache = Get-Content (Join-Path $WorkDir 'cache/deferral_cache.json') -Raw | ConvertFrom-Json
            $cache.'Vendor.App'.'2.0.0'.FirstSeenUtc | Should -Not -BeNullOrEmpty
        }

        It 'publishes a lookup result to the shared cache' {
            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Out-Null

            $file = Join-Path $Shared 'Vendor.App#2.0.0.json'
            $file | Should -Exist
            (Get-Content $file -Raw | ConvertFrom-Json).Version | Should -Be '2.0.0'
            @(Get-ChildItem $Shared -Filter '*.tmp_*').Count | Should -Be 0
        }

        It 'falls back to the local cache when the shared path is missing' {
            $Config.WAU_SharedCachePath = Join-Path $TestDrive 'does-not-exist'

            Test-PackageDeferral -App $App -Config $Config -WorkingDir $WorkDir | Should -BeTrue
            Join-Path $WorkDir 'cache/deferral_cache.json' | Should -Exist
        }
    }
}
