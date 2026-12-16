BeforeAll {
    $functions = Join-Path $PSScriptRoot '../Sources/Winget-AutoUpdate/functions'
    . (Join-Path $functions 'Write-ToLog.ps1')
    . (Join-Path $functions 'Scope-Updates.ps1')
    . (Join-Path $functions 'Get-WingetOutdatedApps.ps1')
    . (Join-Path $functions 'Get-ExcludedApps.ps1')
    . (Join-Path $functions 'Read-WauListFile.ps1')
    . (Join-Path $functions 'Test-PackageDeferral.ps1')
    . (Join-Path $functions 'Set-UpdateDeadline.ps1')
    . (Join-Path $functions 'Get-UpdateDeadlines.ps1')
    . (Join-Path $functions 'Invoke-WauDeadlineCycle.ps1')
    function Update-App ($app, $src) {}
    function Start-UpdatePromptTask { param($PendingApps, $ReminderIntervalHours, $CompanyName, $UserSid, $InventoryComplete) }
}

Describe 'Set-UpdateDeadline with a deferral' {
    BeforeEach {
        $script:RegPath = 'TestRegistry:\UpdateDeadlines'
        $script:app = [pscustomobject]@{ Id = 'Demo.App'; AvailableVersion = '2.0'; Scope = 'machine'; UserSid = ''; Source = 'winget' }
        Mock Write-ToLog {}
    }

    It '<Name>' -ForEach @(
        @{ Name = 'starts the clock at the end of the deferral'; HasEarlierDeadline = $false }
        @{ Name = 'moves an existing earlier deadline behind the deferral'; HasEarlierDeadline = $true }
    ) {
        if ($HasEarlierDeadline) { Set-UpdateDeadline -App $app -DeadlineHours 24 -DeadlineRegPath $RegPath }
        $deferEnd = (Get-Date).AddDays(5)
        Set-UpdateDeadline -App $app -DeadlineHours 24 -DeadlineRegPath $RegPath -StartAfter $deferEnd
        $entry = Get-ItemProperty (Get-WauDeadlineRegistryPath -App $app -DeadlineRegPath $RegPath)
        [datetime]$entry.Deadline | Should -BeGreaterThan $deferEnd.AddHours(23.9)
    }

    It 'keeps a later existing deadline and never resets it without a deferral' {
        Set-UpdateDeadline -App $app -DeadlineHours 240 -DeadlineRegPath $RegPath
        $before = (Get-ItemProperty (Get-WauDeadlineRegistryPath -App $app -DeadlineRegPath $RegPath)).Deadline
        Set-UpdateDeadline -App $app -DeadlineHours 24 -DeadlineRegPath $RegPath -StartAfter (Get-Date).AddDays(1)
        Set-UpdateDeadline -App $app -DeadlineHours 1 -DeadlineRegPath $RegPath
        (Get-ItemProperty (Get-WauDeadlineRegistryPath -App $app -DeadlineRegPath $RegPath)).Deadline | Should -Be $before
    }
}

Describe 'Invoke-WauDeadlineCycle with a deferral' {
    BeforeEach {
        $Script:WAUConfig = [pscustomobject]@{ WAU_UseWhiteList = 0; WAU_BypassListForUsers = 0; WAU_CompanyName = '' }
        $Script:WorkingDir = $TestDrive
        $Script:WingetSourceCustom = 'winget'
        $Script:InstallOK = 0
        $script:app = [pscustomobject]@{ Id = 'Demo.App'; Name = 'Demo'; Version = '1.0'; AvailableVersion = '2.0'; Scope = 'machine'; UserSid = ''; Source = 'winget'; Key = 'k' }
        Mock Write-ToLog {}
        Mock Get-WingetOutdatedApps { $script:app }
        Mock Get-WauInteractiveUser { $null }
        Mock Convert-WauDeadlineRegistryLayout {}
        Mock Get-ExcludedApps { @() }
        Mock Set-WauScopePlan { $App | Add-Member NoteProperty InstallerSupport 'Supported' -Force }
        Mock Set-UpdateDeadline {}
        Mock Get-UpdateDeadlines { @() }
        Mock Remove-WauUpdateDeadline {}
        Mock Update-App {}
    }

    It 'passes the deferral end to Set-UpdateDeadline' {
        Mock Test-PackageDeferral { $App | Add-Member NoteProperty DeferUntil '2030-01-02 03:04' -Force; $true }
        Invoke-WauDeadlineCycle -DeadlineHours 24 -ReminderIntervalHours 4
        Should -Invoke Set-UpdateDeadline -Times 1 -Exactly -ParameterFilter { $StartAfter -eq [datetime]'2030-01-02 03:04' }
        Should -Invoke Update-App -Times 0 -Exactly
    }

    It 'starts the clock immediately when the app is not deferred' {
        Mock Test-PackageDeferral { $false }
        Invoke-WauDeadlineCycle -DeadlineHours 24 -ReminderIntervalHours 4
        Should -Invoke Set-UpdateDeadline -Times 1 -Exactly -ParameterFilter { $null -eq $StartAfter }
    }
}

Describe 'Invoke-WauDeadlineCycle after a scope migration' {
    BeforeEach {
        $Script:WAUConfig = [pscustomobject]@{ WAU_UseWhiteList = 0; WAU_BypassListForUsers = 0; WAU_CompanyName = '' }
        $Script:WorkingDir = $TestDrive
        $Script:WingetSourceCustom = 'winget'
        $script:app = [pscustomobject]@{ Id = 'Plezy.App'; Name = 'Plezy'; Version = '2.25.0'; AvailableVersion = '2.26.0'; Scope = 'user'; UserSid = 'S-1-5-21-1-2-3-1001'; Source = 'winget'; Key = 'u' }
        Mock Write-ToLog {}
        Mock Get-WingetOutdatedApps { $script:app }
        Mock Get-WauInteractiveUser { $null }
        Mock Convert-WauDeadlineRegistryLayout {}
        Mock Get-ExcludedApps { @() }
        Mock Test-PackageDeferral { $false }
        Mock Set-WauScopePlan { $App | Add-Member NoteProperty RequiresScopeMigration $true -Force; $App | Add-Member NoteProperty InstallerSupport 'Unavailable' -Force }
        Mock Set-UpdateDeadline {}
        Mock Get-UpdateDeadlines { @() }
        Mock Remove-WauUpdateDeadline {}
    }

    It 'does not offer the leftover user copy again once the package is machine-wide' {
        Mock Test-WauMachineInstalled { $true }
        Invoke-WauDeadlineCycle -DeadlineHours 24 -ReminderIntervalHours 4
        Should -Invoke Set-UpdateDeadline -Times 0
        Should -Invoke Remove-WauUpdateDeadline -Times 1 -ParameterFilter { $App.Key -eq 'u' }
    }

    It 'still offers the migration while no machine installation exists' {
        Mock Test-WauMachineInstalled { $false }
        Invoke-WauDeadlineCycle -DeadlineHours 24 -ReminderIntervalHours 4
        Should -Invoke Set-UpdateDeadline -Times 1
    }

    It 'applies the machine exclusion list to a migration even when users bypass the lists' {
        $Script:WAUConfig.WAU_BypassListForUsers = 1
        Mock Test-WauMachineInstalled { $false }
        Mock Get-ExcludedApps { if ($App.Scope -eq 'machine') { 'Plezy.App' } }
        Invoke-WauDeadlineCycle -DeadlineHours 24 -ReminderIntervalHours 4
        Should -Invoke Set-UpdateDeadline -Times 1 -ParameterFilter { $App.CanUpdate -eq $false -and $App.BlockReason -eq 'Excluded by policy/list' }
    }

    It 'treats an oversized user inventory as incomplete and keeps the machine apps' {
        $script:app = [pscustomobject]@{ Id = 'Demo.App'; Name = 'Demo'; Version = '1.0'; AvailableVersion = '2.0'; Scope = 'machine'; UserSid = ''; Source = 'winget'; Key = 'm' }
        Mock Test-WauMachineInstalled { $false }
        Mock Get-WauInteractiveUser { 'S-1-5-21-1-2-3-1001' }
        Mock Invoke-WauUserOperation { 1..301 | ForEach-Object { [pscustomobject]@{ Id = "Fake.App$_"; Name = 'x'; Version = '1'; AvailableVersion = '2' } } }
        Mock Start-UpdatePromptTask {}
        Invoke-WauDeadlineCycle -DeadlineHours 24 -ReminderIntervalHours 4
        Should -Invoke Set-UpdateDeadline -Times 1 -Exactly
        Should -Invoke Set-UpdateDeadline -Times 1 -ParameterFilter { $App.Key -eq 'm' }
    }

    It 'installs an overdue machine update before it asks for the user inventory' {
        $script:app = [pscustomobject]@{ Id = 'Demo.App'; Name = 'Demo'; Version = '1.0'; AvailableVersion = '2.0'; Scope = 'machine'; UserSid = ''; Source = 'winget'; Key = 'm' }
        $script:Order = [Collections.Generic.List[string]]::new()
        Mock Set-WauScopePlan { $App | Add-Member NoteProperty InstallerSupport 'Supported' -Force }
        Mock Get-UpdateDeadlines { [pscustomobject]@{ AppId = 'm'; Scope = 'machine'; Deadline = (Get-Date).AddDays(-1) } }
        Mock Get-WauInteractiveUser { 'S-1-5-21-1-2-3-1001' }
        Mock Invoke-WauUserOperation { $script:Order.Add('scan'); @() }
        Mock Update-App { $script:Order.Add('update'); $Script:InstallOK++ }
        Mock Start-UpdatePromptTask {}
        $Script:InstallOK = 0
        Invoke-WauDeadlineCycle -DeadlineHours 24 -ReminderIntervalHours 4
        $script:Order -join ',' | Should -Be 'update,scan'
        Should -Invoke Remove-WauUpdateDeadline -Times 1 -ParameterFilter { $App.Key -eq 'm' }
        Should -Invoke Start-UpdatePromptTask -Times 0
    }
}
