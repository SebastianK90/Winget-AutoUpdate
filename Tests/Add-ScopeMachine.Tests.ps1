BeforeAll {
    . (Join-Path $PSScriptRoot '../Sources/Winget-AutoUpdate/functions/Add-ScopeMachine.ps1')
}

Describe 'Add-ScopeMachine' {
    BeforeEach {
        $script:path = Join-Path $TestDrive 'settings.json'
        Remove-Item $script:path -ErrorAction SilentlyContinue
    }

    It 'creates machine scope and tar extraction in a new SYSTEM settings file' {
        Add-ScopeMachine -IsSystem $true -SettingsPath $script:path
        $json = Get-Content $script:path -Raw | ConvertFrom-Json
        $json.installBehavior.preferences.scope | Should -Be 'Machine'
        $json.installBehavior.archiveExtractionMethod | Should -Be 'tar'
    }

    It 'keeps existing settings and comment lines do not break parsing' {
        Set-Content $script:path @(
            '{'
            '    "$schema": "https://aka.ms/winget-settings.schema.json",'
            '    // user comment'
            '    "source": { "autoUpdateIntervalInMinutes": 60 },'
            '    "installBehavior": { "preferences": { "locale": [ "de-DE" ] }, "portablePackageMachineRoot": "D:\\Apps" }'
            '}'
        )
        Add-ScopeMachine -IsSystem $true -SettingsPath $script:path
        $json = Get-Content $script:path -Raw | ConvertFrom-Json
        $json.'$schema' | Should -Be 'https://aka.ms/winget-settings.schema.json'
        $json.source.autoUpdateIntervalInMinutes | Should -Be 60
        $json.installBehavior.portablePackageMachineRoot | Should -Be 'D:\Apps'
        $json.installBehavior.preferences.locale | Should -Be 'de-DE'
        $json.installBehavior.preferences.scope | Should -Be 'Machine'
        $json.installBehavior.archiveExtractionMethod | Should -Be 'tar'
    }

    It 'does not change the extraction method in user context' {
        Add-ScopeMachine -IsSystem $false -SettingsPath $script:path
        $json = Get-Content $script:path -Raw | ConvertFrom-Json
        $json.installBehavior.preferences.scope | Should -Be 'Machine'
        $json.installBehavior.PSObject.Properties.Name | Should -Not -Contain 'archiveExtractionMethod'
    }

    It 'gives the same file when run twice' {
        Add-ScopeMachine -IsSystem $true -SettingsPath $script:path
        $first = Get-Content $script:path -Raw
        Add-ScopeMachine -IsSystem $true -SettingsPath $script:path
        Get-Content $script:path -Raw | Should -Be $first
    }
}
