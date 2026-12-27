BeforeAll {
    $functions = Join-Path $PSScriptRoot '../Sources/Winget-AutoUpdate/functions'
    foreach ($name in 'Compare-SemVer', 'Compare-WingetVersion', 'ConvertTo-WingetArgumentArray') {
        . (Join-Path $functions "$name.ps1")
    }
}

# Decides whether WAU replaces itself with a release.
Describe 'Compare-SemVer' {
    It '<A> against <B> gives <Expected>' -ForEach @(
        @{ A = '3.0.9'; B = '3.0.9'; Expected = 0 }
        @{ A = '3.0.9'; B = '3.0.10'; Expected = -1 }
        @{ A = '3.1.0'; B = '3.0.10'; Expected = 1 }
        @{ A = '3.0.9'; B = '4.0.0'; Expected = -1 }
        @{ A = '3.1.0-1'; B = '3.1.0'; Expected = -1 }
        @{ A = '3.1.0'; B = '3.1.0-1'; Expected = 1 }
        @{ A = '3.1.0-1'; B = '3.1.0-2'; Expected = -1 }
    ) {
        Compare-SemVer -Version1 $A -Version2 $B | Should -Be $Expected
    }
}

Describe 'Compare-WingetVersion' {
    It '<A> against <B> gives <Expected>' -ForEach @(
        @{ A = '1.10'; B = '1.9'; Expected = 1 }
        @{ A = '24.07'; B = '24.7'; Expected = 0 }
        @{ A = '1.2'; B = '1.2.1'; Expected = -1 }
        @{ A = '2026-12-01'; B = '2026-11-30'; Expected = 1 }
        @{ A = '1.0.a'; B = '1.0.B'; Expected = -1 }
    ) {
        Compare-WingetVersion -A $A -B $B | Should -Be $Expected
    }
}

# Update-App checks mod arguments against an allowlist after this split.
Describe 'ConvertTo-WingetArgumentArray' {
    It 'splits <Text>' -ForEach @(
        @{ Text = '--skip-dependencies'; Expected = @('--skip-dependencies') }
        @{ Text = '--locale "en-US"   --architecture x64'; Expected = @('--locale', 'en-US', '--architecture', 'x64') }
        @{ Text = "--override '/S /D=C:\Program Files\App'"; Expected = @('--override', '/S /D=C:\Program Files\App') }
        @{ Text = '   '; Expected = @() }
    ) {
        @(ConvertTo-WingetArgumentArray $Text) -join '|' | Should -Be ($Expected -join '|')
    }
}
