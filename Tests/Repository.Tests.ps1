# Consistency checks for files that no unit test loads: a mistake here otherwise
# shows up only on a client, in one language or in the Group Policy editor.
BeforeDiscovery {
    $root = Split-Path $PSScriptRoot
    $scripts = Get-ChildItem $root -Recurse -File -Include '*.ps1', '*.psd1' |
        ForEach-Object { @{ Name = $_.FullName.Substring($root.Length + 1); Path = $_.FullName } }
    $locales = Get-ChildItem (Join-Path $root 'Sources/Winget-AutoUpdate/locale') -Filter '*.xml' |
        Where-Object Name -ne 'en.xml' | ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } }
}

Describe 'PowerShell scripts' {
    It '<Name> parses without errors' -ForEach $scripts {
        $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
    }

    # Windows PowerShell 5.1 reads a file without BOM as ANSI and garbles such characters.
    It '<Name> has a BOM if it contains non-ASCII characters' -ForEach $scripts {
        $bytes = [IO.File]::ReadAllBytes($Path)
        if (@($bytes -gt 127).Count) { $bytes[0..2] -join ',' | Should -Be '239,187,191' }
    }
}

Describe 'Notification languages' {
    BeforeAll {
        # "<output id>: <placeholders of the title>|<placeholders of the message>"
        function Get-LocaleShape([string]$File) {
            $xml = New-Object xml
            $xml.Load($File)
            foreach ($output in $xml.local.outputs.output) {
                $placeholders = foreach ($text in $output.title, $output.message) {
                    ([regex]::Matches("$text", '\{\d+\}').Value | Sort-Object -Unique) -join ''
                }
                "$($output.id): $($placeholders -join '|')"
            }
        }
        $english = Get-LocaleShape (Join-Path $PSScriptRoot '../Sources/Winget-AutoUpdate/locale/en.xml')
    }

    # WAU picks messages by position, so a missing entry shifts all later ones.
    It '<Name> has the same messages and placeholders as en.xml' -ForEach $locales {
        (Get-LocaleShape $Path) -join "`n" | Should -Be ($english -join "`n")
    }
}

Describe 'Group Policy templates' {
    BeforeAll {
        $sources = Join-Path $PSScriptRoot '../Sources'
        $admx = Get-Content (Join-Path $sources 'Policies/ADMX/WAU.admx') -Raw -Encoding UTF8
        $adml = [xml](Get-Content (Join-Path $sources 'Policies/ADMX/en-US/WAU.adml') -Raw -Encoding UTF8)
        $code = (Get-ChildItem (Join-Path $sources 'Winget-AutoUpdate') -Recurse -Filter '*.ps1' | Get-Content -Raw) -join "`n"
    }

    It 'defines every <Kind> that the ADMX refers to' -ForEach @(@{ Kind = 'string' }, @{ Kind = 'presentation' }) {
        $used = [regex]::Matches($admx, "\`$\($Kind\.([^)]+)\)") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
        $used | Should -Not -BeNullOrEmpty
        $defined = $adml.policyDefinitionResources.resources."${Kind}Table".$Kind.id
        $used | Where-Object { $_ -cnotin $defined } | Should -BeNullOrEmpty
    }

    It 'offers only policies that WAU reads' {
        $values = [regex]::Matches($admx, 'valueName="(WAU_\w+)"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
        $values | Should -Not -BeNullOrEmpty
        # Deprecated and documented as without effect.
        $values = $values | Where-Object { $_ -ne 'WAU_ActivateGPOManagement' }
        $values | Where-Object { $code -notmatch "\b$_\b" } | Should -BeNullOrEmpty
    }
}
