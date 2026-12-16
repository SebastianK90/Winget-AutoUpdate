function Get-WauBlockReason {
    param($App)
    if (-not ($App.Scope -eq 'user' -and $Script:WAUConfig.WAU_BypassListForUsers -eq 1)) {
        if ($Script:WAUConfig.WAU_UseWhiteList -eq 1) {
            $included = @(Get-IncludedApps -App $App)
            if (-not @($included | Where-Object { $App.Id -like $_ }).Count) { return 'Not in allowlist' }
        }
        else {
            $excluded = @(Get-ExcludedApps -App $App)
            if (@($excluded | Where-Object { $App.Id -like $_ }).Count) { return 'Excluded by policy/list' }
        }
    }
    if (Test-PackageDeferral -App $App -Config $Script:WAUConfig -Source $App.Source -WorkingDir $Script:WorkingDir) {
        if ($App -and $App.DeferUntil) {
            return "Deferred by policy (until $($App.DeferUntil))"
        }
        return 'Deferred by policy'
    }
    return ''
}

# A migrated app ends up installed for all users, so the machine lists and
# policies apply, not the user exemptions (BypassListForUsers, ProgramData lists).
function Get-WauMigrationBlockReason {
    param($App)
    $machineApp = [pscustomobject]@{
        Id               = $App.Id
        Name             = $App.Name
        Version          = $App.Version
        AvailableVersion = $App.AvailableVersion
        Source           = $App.Source
        Scope            = 'machine'
    }
    Get-WauBlockReason $machineApp
}

# Every user inventory entry costs WinGet calls and a registry entry as SYSTEM;
# a forged inventory must not starve the machine updates of the 3 h task limit.
$Script:WauMaxUserInventory = 300

# Plans one app: block reason, scope plan and deadline. Returns $false when the
# app needs nothing further in this cycle (excluded, or already machine-wide).
function Set-WauDeadlinePlan {
    param($App, [int]$DeadlineHours)
    $app | Add-Member NoteProperty BlockReason (Get-WauBlockReason $app) -Force
    $app | Add-Member NoteProperty CanUpdate ([string]::IsNullOrEmpty($app.BlockReason)) -Force
    $app | Add-Member NoteProperty IsDeferred ($app.BlockReason -like 'Deferred by policy*') -Force
    if ($app.BlockReason -in @('Excluded by policy/list', 'Not in allowlist')) {
        Remove-WauUpdateDeadline -App $app
        Write-ToLog "$($app.Name): $($app.BlockReason); existing deadline removed" 'Gray'
        return $false
    }
    $null = Set-WauScopePlan -App $app -Source $app.Source
    if ($app.RequiresScopeMigration -and -not $app.BlockReason) {
        $app.BlockReason = Get-WauMigrationBlockReason $app
        $app.CanUpdate = [string]::IsNullOrEmpty($app.BlockReason)
    }
    if ($app.RequiresScopeMigration -and (Test-WauMachineInstalled -App $app -Source $app.Source)) {
        Remove-WauUpdateDeadline -App $app
        Write-ToLog "$($app.Name): already installed machine-wide; leftover user installation is not offered for migration" 'Gray'
        return $false
    }
    if ($app.InstallerSupport -eq 'Unavailable' -and -not $app.RequiresScopeMigration) {
        if (-not $app.IsDeferred) { $app.BlockReason = 'No compatible installer for existing scope' }
        $app.CanUpdate = $false
    }
    # While deferred by policy, the deadline clock starts only when the deferral ends.
    $deferEnd = $null
    $parsedEnd = [datetime]::MinValue
    if ($app.IsDeferred -and $app.DeferUntil -and
        [datetime]::TryParseExact([string]$app.DeferUntil, 'yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$parsedEnd)) {
        $deferEnd = $parsedEnd
    }
    Set-UpdateDeadline -App $app -DeadlineHours $DeadlineHours -StartAfter $deferEnd
    return $true
}

function Invoke-WauDeadlineCycle {
    param([int]$DeadlineHours, [int]$ReminderIntervalHours)
    # Machine apps are planned and overdue ones installed before the user
    # inventory is read: nothing a user supplies can delay or block them.
    $machineApps = @(Get-WingetOutdatedApps -src $Script:WingetSourceCustom -Scope machine)
    $done = @()
    foreach ($app in $machineApps) { if (-not (Set-WauDeadlinePlan -App $app -DeadlineHours $DeadlineHours)) { $done += $app.Key } }
    $machineDeadlines = @(Get-UpdateDeadlines)
    foreach ($app in $machineApps) {
        if ($app.Key -in $done -or -not $app.CanUpdate -or $app.Version -eq 'Unknown') { continue }
        $entry = $machineDeadlines | Where-Object { $_.AppId -eq $app.Key } | Select-Object -First 1
        if (-not $entry -or $entry.Deadline -ge (Get-Date)) { continue }
        $before = $Script:InstallOK
        Update-App $app -src $app.Source
        if ($Script:InstallOK -gt $before) {
            Remove-WauUpdateDeadline -App $app
            $done += $app.Key
        }
    }

    $apps = @()
    $userSid = Get-WauInteractiveUser
    $inventoryComplete = $true
    if ($userSid) {
        try {
            $userApps = @(Invoke-WauUserOperation -Operation Scan -UserSid $userSid)
            if ($userApps.Count -gt $Script:WauMaxUserInventory) { throw "User inventory has $($userApps.Count) entries (limit $Script:WauMaxUserInventory)." }
            foreach ($item in $userApps) {
                # Treat all user responses as untrusted. Rebuild data-only objects;
                # never accept a user-supplied scope, source, key or approval.
                if ($item.Id -notmatch '^[A-Za-z0-9][A-Za-z0-9._+\-]{0,255}$' -or
                    $item.AvailableVersion -notmatch '^[^\s\-\x00-\x1f][^\x00-\x1f]{0,127}$') { throw 'Invalid user inventory identity/version.' }
                $app = [pscustomobject]@{ Id=[string]$item.Id; Name=[string]$item.Name; Version=[string]$item.Version
                    AvailableVersion=[string]$item.AvailableVersion; Scope='user'; UserSid=$userSid; Source=$Script:WingetSourceCustom
                    UserInstallerSupport= if ($item.UserInstallerSupport -in @('Supported','Unavailable','Unknown')) { $item.UserInstallerSupport } else { 'Unknown' }
                    MachineInstallerSupport= if ($item.MachineInstallerSupport -in @('Supported','Unavailable','Unknown')) { $item.MachineInstallerSupport } else { 'Unknown' }
                }
                $app | Add-Member NoteProperty Key (Get-WauAppKey $app)
                $apps += $app
            }
        }
        catch { $inventoryComplete = $false; Write-ToLog "User inventory incomplete: $_" 'Yellow' }
    }
    # Retain scope/SID identity even when a package exists twice.
    $apps = @($apps | Sort-Object Key -Unique)
    Write-ToLog "Deadline cycle: $($machineApps.Count) machine and $($apps.Count) user update(s) available" 'Gray'
    Convert-WauDeadlineRegistryLayout -Apps (@($machineApps) + @($apps))
    foreach ($app in $apps) { if (-not (Set-WauDeadlinePlan -App $app -DeadlineHours $DeadlineHours)) { $done += $app.Key } }
    # A failed overdue machine update stays in the list and is offered in the prompt.
    $apps = @(@($machineApps) + @($apps) | Where-Object { $_.Key -notin $done })
    # Do not purge another user's deadlines or treat a failed scan as an empty scan.
    $deadlines = @(Get-UpdateDeadlines)
    foreach ($entry in $deadlines) {
        $scanned = $entry.Scope -eq 'machine' -or ($inventoryComplete -and $userSid -and $entry.Scope -eq 'user' -and $entry.UserSid -eq $userSid)
        if ($scanned -and $entry.AppId -notin @($apps | ForEach-Object Key)) {
            Remove-WauUpdateDeadline -App $entry
        }
    }
    $promptApps = @()
    $expiredUserApps = @()
    foreach ($app in $apps) {
        $entry = $deadlines | Where-Object { $_.AppId -eq $app.Key } | Select-Object -First 1
        if (-not $entry) { continue }
        $isOverdue = $entry.Deadline -lt (Get-Date)
        if ($app.CanUpdate -and $app.Version -ne 'Unknown' -and $isOverdue) {
            # Overdue machine updates were already attempted above.
            if ($app.Scope -eq 'user' -and $userSid -and $app.UserSid -eq $userSid -and
                    -not $app.RequiresScopeMigration) {
                # User-scoped WinGet packages must be updated with the owning user's
                # token. Queue them for the fixed user-context worker instead of
                # attempting the update as SYSTEM. Scope migrations remain an
                # explicit GUI choice because they change installation identity.
                $app | Add-Member NoteProperty Deadline ($entry.Deadline.ToString('yyyy-MM-dd HH:mm:ss')) -Force
                $expiredUserApps += $app
                continue
            }
        }
        $app | Add-Member NoteProperty Deadline ($entry.Deadline.ToString('yyyy-MM-dd HH:mm:ss')) -Force
        $promptApps += $app
    }

    if (@($expiredUserApps).Count -gt 0) {
        try {
            Write-ToLog "Installing $($expiredUserApps.Count) overdue user-scoped update(s) for $userSid"
            $completed = @(Invoke-WauUserOperation -Operation Update -UserSid $userSid `
                -Apps $expiredUserApps -TimeoutSeconds 5400)  # well below the 3 h task limit, so failures are still handled
            $completed = @(Confirm-WauUserUpdateResults -Apps $expiredUserApps -Completed $completed -UserSid $userSid)
            foreach ($app in $expiredUserApps) {
                # The worker response is user-writable. Accept completion only when
                # both identity fields match an update that SYSTEM actually queued.
                $confirmed = @($completed | Where-Object {
                    $_.Key -eq $app.Key -and $_.Id -eq $app.Id
                }).Count -gt 0
                if ($confirmed) {
                    Remove-WauUpdateDeadline -App $app
                    Write-ToLog "Overdue user update completed: $($app.Id)"
                }
                else {
                    Write-ToLog "Overdue user update was not completed: $($app.Id)" 'Yellow'
                    $promptApps += $app
                }
            }
        }
        catch {
            Write-ToLog "Overdue user update delegation failed: $_" 'Yellow'
            # Preserve every deadline and fall back to the interactive prompt.
            $promptApps += $expiredUserApps
        }
    }
    if ([string]::IsNullOrWhiteSpace($userSid) -or @($promptApps).Count -eq 0) { return }
    if (@($promptApps | Where-Object { $_.CanUpdate -or -not $_.IsDeferred }).Count -eq 0) {
        Write-ToLog 'All pending updates are deferred; skipping the update prompt.' 'Gray'
        return
    }
    # Device-wide value from earlier versions; reminders are now per user.
    Remove-ItemProperty 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate' -Name NextPromptTime -ErrorAction SilentlyContinue
    $next = Get-WauNextPromptTime -UserSid $userSid
    if ($next -and $next -gt (Get-Date)) { Write-ToLog "Update prompt snoozed until $next" 'Gray'; return }
    Start-UpdatePromptTask -PendingApps $promptApps -ReminderIntervalHours $ReminderIntervalHours `
        -CompanyName $Script:WAUConfig.WAU_CompanyName -UserSid $userSid -InventoryComplete $inventoryComplete
}
