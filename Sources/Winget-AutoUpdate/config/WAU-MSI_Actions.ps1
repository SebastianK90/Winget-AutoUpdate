<#
.SYNOPSIS
    MSI installer post-actions script for WAU.

.DESCRIPTION
    Handles installation and uninstallation tasks for the WAU MSI package.
    Creates scheduled tasks and configures permissions.

.PARAMETER AppListPath
    Path to the app list file (excluded_apps.txt or included_apps.txt).

.PARAMETER InstallPath
    WAU installation directory.

.PARAMETER CurrentDir
    Current working directory for the installer.

.PARAMETER Upgrade
    Upgrade product code when performing an upgrade.

.PARAMETER Uninstall
    Switch to trigger uninstallation instead of installation.
#>
[CmdletBinding()]
param(
    [string]$AppListPath,
    [string]$InstallPath,
    [string]$CurrentDir,
    [string]$Upgrade,
    [switch]$Uninstall
)

# Debug output
Write-Output "AppListPath:  $AppListPath"
Write-Output "InstallPath:  $InstallPath"
Write-Output "CurrentDir:   $CurrentDir"
Write-Output "Upgrade:      $Upgrade"
Write-Output "Uninstall:    $Uninstall"


<# FUNCTIONS #>

function Add-ACLRule {
    param (
        [System.Security.AccessControl.DirectorySecurity]$acl,
        [string]$sid,
        [string]$access,
        [string]$inheritance = "ContainerInherit,ObjectInherit",
        [string]$propagation = "None",
        [string]$type = "Allow"
    )
    $userSID = New-Object System.Security.Principal.SecurityIdentifier($sid)
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($userSID, $access, $inheritance, $propagation, $type)
    $acl.SetAccessRule($rule)
}

function Install-WingetAutoUpdate {
    Write-Host "### Post install actions ###"

    try {
        # Fail before registering any SYSTEM task when its scripts cannot be
        # protected. Also normalize trailing separators used by task commands.
        $InstallPath = [IO.Path]::GetFullPath($InstallPath).TrimEnd('\') + '\'
        # Prompts and user requests are transient, and users can write into them
        # (a response\ folder up to 3.0.4, result.json now). Delete them without
        # following links, so no junction or reparse tag makes the protection
        # below refuse the upgrade. Open prompts return with the next run.
        foreach ($root in @('config\prompts', 'config\scope-requests')) {
            # A leftover plain file is harmless; Protect-WauInstallation still refuses any link.
            try { Remove-WauTree -Path (Join-Path $InstallPath $root) }
            catch { Write-Host "-> Could not fully remove $root`: $($_.Exception.Message)" }
        }
        Protect-WauInstallation -Path $InstallPath
        Protect-WauRegistrySecrets
        Protect-WauRegistrySecrets -Root 'HKLM:\SOFTWARE\Policies\Romanitho\Winget-AutoUpdate'
        # Clean old v1 installation if present
        $OldConfRegPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Winget-AutoUpdate"
        $OldWAUConfig = Get-ItemProperty $OldConfRegPath -ErrorAction SilentlyContinue
        if ($OldWAUConfig.InstallLocation) {
            Write-Host "-> Cleaning old v1 WAU version ($($OldWAUConfig.DisplayVersion))"
            Start-Process powershell.exe -ArgumentList "-ExecutionPolicy Bypass -WindowStyle Hidden -File ""$($OldWAUConfig.InstallLocation)\WAU-Uninstall.ps1""" -Wait
        }

        # Get WAU config from registry
        $WAUconfig = Get-ItemProperty "HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate"
        Write-Output "-> WAU configuration loaded (secret values omitted)."

        # Create scheduled tasks
        Write-Host "-> Installing WAU scheduled tasks"

        # Main update task (System context)
        $taskAction = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"${InstallPath}winget-upgrade.ps1`""
        $taskTriggers = @()

        if ($WAUconfig.WAU_UpdatesAtLogon -eq 1) {
            $taskTriggers += New-ScheduledTaskTrigger -AtLogOn
        }

        # Interval-based trigger
        $time = $WAUconfig.WAU_UpdatesAtTime
        $delay = $WAUconfig.WAU_UpdatesTimeDelay
        switch ($WAUconfig.WAU_UpdatesInterval) {
            "Daily"    { $taskTriggers += New-ScheduledTaskTrigger -Daily -At $time -RandomDelay $delay }
            "BiDaily"  { $taskTriggers += New-ScheduledTaskTrigger -Daily -At $time -DaysInterval 2 -RandomDelay $delay }
            "Weekly"   { $taskTriggers += New-ScheduledTaskTrigger -Weekly -At $time -DaysOfWeek 2 -RandomDelay $delay }
            "BiWeekly" { $taskTriggers += New-ScheduledTaskTrigger -Weekly -At $time -DaysOfWeek 2 -WeeksInterval 2 -RandomDelay $delay }
            "Monthly"  { $taskTriggers += New-ScheduledTaskTrigger -Weekly -At $time -DaysOfWeek 2 -WeeksInterval 4 -RandomDelay $delay }
        }

        $taskPrincipal = New-ScheduledTaskPrincipal -UserId S-1-5-18 -RunLevel Highest
        $taskSettings = New-ScheduledTaskSettingsSet -Compatibility Win8 -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit 03:00:00

        $taskParams = @{
            Action    = $taskAction
            Principal = $taskPrincipal
            Settings  = $taskSettings
        }
        if ($taskTriggers) { $taskParams.Trigger = $taskTriggers }

        $task = New-ScheduledTask @taskParams
        Register-ScheduledTask -TaskName 'Winget-AutoUpdate' -TaskPath 'WAU' -InputObject $task -Force | Out-Null

        # User context task
        $taskAction = New-ScheduledTaskAction -Execute "conhost.exe" -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File winget-upgrade.ps1" -WorkingDirectory $InstallPath
        $taskPrincipal = New-ScheduledTaskPrincipal -GroupId S-1-5-11
        $taskSettings = New-ScheduledTaskSettingsSet -Compatibility Win8 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit 03:00:00
        $task = New-ScheduledTask -Action $taskAction -Principal $taskPrincipal -Settings $taskSettings
        Register-ScheduledTask -TaskName 'Winget-AutoUpdate-UserContext' -TaskPath 'WAU' -InputObject $task -Force | Out-Null

        # Notification task
        $taskAction = New-ScheduledTaskAction -Execute "conhost.exe" -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File WAU-Notify.ps1" -WorkingDirectory $InstallPath
        $taskSettings = New-ScheduledTaskSettingsSet -Compatibility Win8 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit 00:05:00
        $task = New-ScheduledTask -Action $taskAction -Principal $taskPrincipal -Settings $taskSettings
        Register-ScheduledTask -TaskName 'Winget-AutoUpdate-Notify' -TaskPath 'WAU' -InputObject $task -Force | Out-Null

        # GPO policies task
        $taskAction = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"${InstallPath}WAU-Policies.ps1`""
        $taskTrigger = New-ScheduledTaskTrigger -Daily -At 6am
        $taskPrincipal = New-ScheduledTaskPrincipal -UserId S-1-5-18 -RunLevel Highest
        $taskSettings = New-ScheduledTaskSettingsSet -Compatibility Win8 -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit 00:05:00
        $task = New-ScheduledTask -Action $taskAction -Principal $taskPrincipal -Settings $taskSettings -Trigger $taskTrigger
        Register-ScheduledTask -TaskName 'Winget-AutoUpdate-Policies' -TaskPath 'WAU' -InputObject $task -Force | Out-Null

        # UpdatePrompt task. Runs as the logged-on user, never as SYSTEM: the dialog
        # picks the prompt SYSTEM published for its own SID and exits otherwise.
        $taskAction = New-ScheduledTaskAction -Execute "conhost.exe" `
            -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -Sta -File WAU-UpdatePrompt.ps1" `
            -WorkingDirectory $InstallPath
        $taskPrincipal = New-ScheduledTaskPrincipal -GroupId S-1-5-11
        $taskSettings = New-ScheduledTaskSettingsSet -Compatibility Win8 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit 1.00:00:00 -MultipleInstances Parallel
        $task = New-ScheduledTask -Action $taskAction -Principal $taskPrincipal -Settings $taskSettings
        Register-ScheduledTask -TaskName 'Winget-AutoUpdate-UpdatePrompt' -TaskPath 'WAU' -InputObject $task -Force | Out-Null

        # UpdateNow task (SYSTEM -- installs updates triggered by user clicking "Update Now" in the deadline dialog)
        $taskAction = New-ScheduledTaskAction -Execute "powershell.exe" `
            -Argument "-NoProfile -ExecutionPolicy Bypass -File `"${InstallPath}WAU-UpdateNow.ps1`""
        $taskPrincipal = New-ScheduledTaskPrincipal -UserId S-1-5-18 -RunLevel Highest
        $taskSettings = New-ScheduledTaskSettingsSet -Compatibility Win8 -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit 03:00:00 -MultipleInstances IgnoreNew
        $task = New-ScheduledTask -Action $taskAction -Principal $taskPrincipal -Settings $taskSettings
        Register-ScheduledTask -TaskName 'Winget-AutoUpdate-UpdateNow' -TaskPath 'WAU' -InputObject $task -Force | Out-Null

        # Reminder task (SYSTEM -- wakes WAU when a user snoozed the deadline prompt).
        # It has no trigger of its own; WAU-UpdatePrompt.ps1 adds one-time triggers.
        $taskAction = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"${InstallPath}winget-upgrade.ps1`""
        $taskPrincipal = New-ScheduledTaskPrincipal -UserId S-1-5-18 -RunLevel Highest
        $taskSettings = New-ScheduledTaskSettingsSet -Compatibility Win8 -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit 03:00:00 -MultipleInstances IgnoreNew
        $task = New-ScheduledTask -Action $taskAction -Principal $taskPrincipal -Settings $taskSettings
        Register-ScheduledTask -TaskName 'Winget-AutoUpdate-Reminder' -TaskPath 'WAU' -InputObject $task -Force | Out-Null

        # Set task permissions for all users
        $scheduler = New-Object -ComObject "Schedule.Service"
        $scheduler.Connect()
        # UpdateNow too: the prompt (running as the user) starts it after answering.
        foreach ($taskName in @("Winget-AutoUpdate", "Winget-AutoUpdate-UpdateNow")) {
            $task = $scheduler.GetFolder("WAU").GetTask($taskName)
            $sec = $task.GetSecurityDescriptor(0xF) + '(A;;GRGX;;;AU)'
            $task.SetSecurityDescriptor($sec, 0)
        }

        # Copy app list (except on self-update)
        if ($AppListPath -and ($AppListPath -notlike "$InstallPath*")) {
            Write-Output "-> Copying $AppListPath to $InstallPath"
            Copy-Item -Path $AppListPath -Destination $InstallPath
        }

        # Copy mods folder if present (CurrentDir is set only with IMPORTFROMMSIFOLDER=1)
        $ModsFolder = if ($CurrentDir) { Join-Path $CurrentDir "Mods" }
        if ($ModsFolder -and (Test-Path -LiteralPath $ModsFolder)) {
            Write-Output "-> Copying $ModsFolder to $InstallPath"
            Copy-Item -Path $ModsFolder -Destination $InstallPath -Recurse
        }

        # Reapply after imported lists/mods; copied files must not retain a
        # writable ACL or reparse point from an external source.
        Protect-WauInstallation -Path $InstallPath

        Write-Host "### WAU MSI Post actions succeeded! ###"
    }
    catch {
        Write-Host "### WAU Installation failed. ###"
        throw
    }
}

# Deletes Path and everything below it. A reparse point (junction, symbolic
# link or any other tag) is removed itself, never anything behind it.
# Remove-Item -Recurse has followed junctions in some PowerShell versions.
function Remove-WauTree {
    param([string]$Path)
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return }
    if ($item.PSIsContainer -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        foreach ($child in @(Get-ChildItem -LiteralPath $item.FullName -Force -ErrorAction Stop)) { Remove-WauTree -Path $child.FullName }
    }
    # Read-only (settable by users up to 3.0.4) would make the delete fail.
    if ($item.Attributes -band [IO.FileAttributes]::ReadOnly) { $item.Attributes = $item.Attributes -bxor [IO.FileAttributes]::ReadOnly }
    if ($item.PSIsContainer) { [IO.Directory]::Delete($item.FullName) } else { [IO.File]::Delete($item.FullName) }
}

function Protect-WauRegistrySecrets {
    param([string]$Root = 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate')
    $path = Join-Path $root 'Secrets'
    # New-Item -Force can reset an existing registry key. Preserve values
    # already written by MSI, including during repairs and upgrades.
    if (-not (Test-Path -LiteralPath $path)) {
        $null = New-Item -Path $path -ErrorAction Stop
    }
    $acl = [Security.AccessControl.RegistrySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-18'))
    foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {
        $acl.AddAccessRule([Security.AccessControl.RegistryAccessRule]::new(
            [Security.Principal.SecurityIdentifier]::new($sid), 'FullControl', 'ContainerInherit', 'None', 'Allow'))
    }
    Set-Acl -LiteralPath $path -AclObject $acl -ErrorAction Stop
    $legacy = Get-ItemProperty -LiteralPath $root -ErrorAction Stop
    foreach ($name in @('WAU_GitHubToken', 'WAU_AzureBlobSASURL')) {
        $stored = Get-ItemProperty -LiteralPath $path -Name $name -ErrorAction SilentlyContinue
        if ($legacy.$name -and -not $stored.$name) {
            Set-ItemProperty -LiteralPath $path -Name $name -Value $legacy.$name -ErrorAction Stop
        }
        if ($legacy.PSObject.Properties[$name]) {
            Remove-ItemProperty -LiteralPath $root -Name $name -ErrorAction Stop
        }
    }
}

function Protect-WauInstallation {
    param([Parameter(Mandatory=$true)][string]$Path)
    $fullPath = [IO.Path]::GetFullPath($Path).TrimEnd('\')
    if ($fullPath -eq [IO.Path]::GetPathRoot($fullPath).TrimEnd('\') -or
        $fullPath -eq $env:ProgramFiles -or $fullPath -eq $env:WINDIR) {
        throw 'Refusing to change permissions on a system or volume root.'
    }
    $trustedOwners = @('S-1-5-18', 'S-1-5-32-544',
        'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    $item = Get-Item -LiteralPath $fullPath -Force -ErrorAction Stop
    if (-not $item.PSIsContainer) { throw 'Installation path is not a directory.' }
    $parent = $item
    while ($parent) {
        if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Reparse points are not permitted in the installation path.' }
        if ($parent.FullName -ne $item.FullName) {
            $parentAcl = Get-Acl -LiteralPath $parent.FullName -ErrorAction Stop
            if ($parentAcl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $trustedOwners) {
                throw 'An installation ancestor is controlled by a non-administrator.'
            }
            foreach ($rule in $parentAcl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
                if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $trustedOwners -and
                    ($rule.FileSystemRights -band [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles)) {
                    throw 'An installation ancestor permits untrusted users to replace child directories.'
                }
            }
        }
        $parent = $parent.Parent
    }
    $items = @($item) + @(Get-ChildItem -LiteralPath $fullPath -Recurse -Force -ErrorAction Stop)
    foreach ($entry in $items) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Reparse points are not permitted in the installation tree.' }
    }
    foreach ($entry in $items) {
        $acl = if ($entry.PSIsContainer) { [Security.AccessControl.DirectorySecurity]::new() }
               else { [Security.AccessControl.FileSecurity]::new() }
        $acl.SetAccessRuleProtection($true, $false)
        $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-18'))
        foreach ($sid in @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-32-545', 'S-1-5-11')) {
            $rights = if ($sid -in @('S-1-5-18', 'S-1-5-32-544')) { 'FullControl' } else { 'ReadAndExecute' }
            $inheritance = if ($entry.PSIsContainer) { 'ContainerInherit,ObjectInherit' } else { 'None' }
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
                [Security.Principal.SecurityIdentifier]::new($sid), $rights, $inheritance, 'None', 'Allow'))
        }
        Set-Acl -LiteralPath $entry.FullName -AclObject $acl -ErrorAction Stop
        $actual = Get-Acl -LiteralPath $entry.FullName -ErrorAction Stop
        $writeRights = [Security.AccessControl.FileSystemRights]::Write -bor
            [Security.AccessControl.FileSystemRights]::Delete -bor
            [Security.AccessControl.FileSystemRights]::DeleteSubdirectoriesAndFiles -bor
            [Security.AccessControl.FileSystemRights]::ChangePermissions -bor
            [Security.AccessControl.FileSystemRights]::TakeOwnership
        foreach ($rule in $actual.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
            if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $trustedOwners -and
                ($rule.FileSystemRights -band $writeRights)) { throw 'Installation ACL verification failed.' }
        }
        if ($actual.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $trustedOwners) {
            throw 'Installation ownership verification failed.'
        }
    }
}

function Uninstall-WingetAutoUpdate {
    Write-Host "### Uninstalling WAU started! ###"

    # Remove scheduled tasks
    Write-Host "-> Removing scheduled tasks."
    @("Winget-AutoUpdate", "Winget-AutoUpdate-Notify", "Winget-AutoUpdate-UserContext", "Winget-AutoUpdate-Policies", "Winget-AutoUpdate-UpdatePrompt", "Winget-AutoUpdate-UpdateNow", "Winget-AutoUpdate-Reminder") | ForEach-Object {
        Get-ScheduledTask -TaskName $_ -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false
    }

    # Keep app lists and mods on upgrade, remove on full uninstall
    if ($Upgrade -like "#{*}") {
        Write-Output "-> Upgrade detected. Keeping *.txt and mods app lists"
    }
    else {
        $AppLists = Get-Item (Join-Path $InstallPath "*_apps.txt") -ErrorAction SilentlyContinue
        if ($AppLists) {
            Write-Output "-> Removing items: $AppLists"
            Remove-Item $AppLists -Force
        }
        Remove-Item "$InstallPath\mods" -Recurse -Force -ErrorAction SilentlyContinue
    }

    # Remove config folder without following links
    $ConfFolder = Join-Path $InstallPath "config"
    if (Test-Path -LiteralPath $ConfFolder) {
        Write-Output "-> Removing item: $ConfFolder"
        Remove-WauTree -Path $ConfFolder
    }

    Write-Host "### Uninstallation done! ###"
    Start-Sleep 1
}


<# MAIN #>

[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$Script:ProgressPreference = 'SilentlyContinue'

try {
    if ($Uninstall) { Uninstall-WingetAutoUpdate }
    else { Install-WingetAutoUpdate }
}
catch {
    Write-Error 'WAU MSI actions failed; installation is incomplete.'
    exit 1
}
