BeforeAll {
    $functions = Join-Path $PSScriptRoot '../Sources/Winget-AutoUpdate/functions'
    . (Join-Path $functions 'Write-ToLog.ps1')
    . (Join-Path $functions 'Read-WauListFile.ps1')
    Mock Write-ToLog {}
}

Describe 'Read-WauListFile' {
    It 'returns trimmed entries without blanks and comments' {
        $file = Join-Path $TestDrive 'list.txt'
        Set-Content -LiteralPath $file -Value @(' App.One ', '', '# comment', 'App.Two')
        Read-WauListFile -Path $file -MaxBytes 64KB | Should -Be @('App.One', 'App.Two')
    }

    It 'ignores a file over the cap' {
        $file = Join-Path $TestDrive 'big.txt'
        Set-Content -LiteralPath $file -Value ('A' * 100)
        Read-WauListFile -Path $file -MaxBytes 50 | Should -BeNullOrEmpty
        Should -Invoke Write-ToLog -Times 1
    }

    It 'reads a file at the cap and without a cap' {
        $file = Join-Path $TestDrive 'exact.txt'
        [IO.File]::WriteAllText($file, 'App.One')
        Read-WauListFile -Path $file -MaxBytes 7 | Should -Be 'App.One'
        Read-WauListFile -Path $file | Should -Be 'App.One'
    }

    It 'returns nothing for a missing file' {
        Read-WauListFile -Path (Join-Path $TestDrive 'none.txt') -MaxBytes 10 | Should -BeNullOrEmpty
    }
}
