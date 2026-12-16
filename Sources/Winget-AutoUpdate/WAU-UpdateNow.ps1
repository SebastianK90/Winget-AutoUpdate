<#
.SYNOPSIS
    Installs pending updates selected by the user via the WAU deadline prompt.

.DESCRIPTION
    Runs in SYSTEM context as the Winget-AutoUpdate-UpdateNow scheduled task.
    Triggered when the user clicks "Update Now" in the WAU deadline prompt dialog.

    Processes the answers that the update prompt (running as the user) wrote to
    config\prompts\<id>\response\result.json. The answer is untrusted: it can only
    select apps that SYSTEM itself offered in that prompt's pending.json, and all
    app data comes from pending.json. A user-to-machine migration additionally
    needs the administrator approval that WAU-ApproveMigration.ps1 records after
    a UAC consent. Each app runs through WAU's standard Update-App pipeline
    (which preserves scope and verifies the selected version), then registry
    deadline entries are cleaned up for apps that were successfully updated.
    "Remind" answers store the per-user reminder.

    Initialization mirrors Winget-Upgrade.ps1 so that Update-App and its dependencies
    (Start-NotifTask, Write-ToLog, Confirm-Installation, etc.) have all required
    script-scoped variables in scope.

.NOTES
    Scheduled task: Winget-AutoUpdate-UpdateNow
    Run as:         SYSTEM (S-1-5-18), RunLevel Highest
    Trigger:        On demand (started by WAU-UpdatePrompt.ps1; users may start it)
    Instances:      IgnoreNew (only one instance at a time)
#>

#region LOAD FUNCTIONS
[string]$Script:WorkingDir = $PSScriptRoot

Get-ChildItem -Path "$Script:WorkingDir\functions" -File -Filter "*.ps1" -Depth 0 |
    ForEach-Object { . $_.FullName }
#endregion LOAD FUNCTIONS

#region INITIALIZATION
$null = & "$env:WINDIR\System32\cmd.exe" /c ""
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$Script:ProgressPreference = [System.Management.Automation.ActionPreference]::SilentlyContinue

[string]$LogFile = [System.IO.Path]::Combine($Script:WorkingDir, 'logs', 'updates.log')
#endregion INITIALIZATION

#region CONTEXT AND CONFIG
[bool]$Script:IsSystem = [Security.Principal.WindowsIdentity]::GetCurrent().IsSystem
if (-not $Script:IsSystem) { throw 'UpdateNow must run as SYSTEM.' }

Write-ToLog -LogMsg "USER-INITIATED UPDATE" -IsHeader

$Script:WAUConfig = Get-WAUConfig

[string]$Script:WingetSourceCustom = 'winget'
if (-not [string]::IsNullOrWhiteSpace($Script:WAUConfig.WAU_WingetSourceCustom)) {
    $Script:WingetSourceCustom = $Script:WAUConfig.WAU_WingetSourceCustom.Trim()
}

# Successful requests are deleted immediately below. Retain failed/legacy audit
# records for a limited time and remove abandoned running claims separately.
$requestConfigPath = Join-Path $Script:WorkingDir 'config'
$cleanupRules = @(
    [pscustomobject]@{ Pattern = 'update-completed-*.json'; Cutoff = [datetime]::UtcNow.AddDays(-30) }
    [pscustomobject]@{ Pattern = 'update-failed-*.json';    Cutoff = [datetime]::UtcNow.AddDays(-30) }
    [pscustomobject]@{ Pattern = 'update-running-*.json';   Cutoff = [datetime]::UtcNow.AddHours(-24) }
)
$removedArtifacts = 0
foreach ($rule in $cleanupRules) {
    Get-ChildItem -LiteralPath $requestConfigPath -File -Filter $rule.Pattern -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTimeUtc -lt $rule.Cutoff } |
        ForEach-Object {
            Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
            if (-not (Test-Path -LiteralPath $_.FullName)) { $removedArtifacts++ }
        }
}
# Files of earlier versions, when the prompt still ran as SYSTEM.
Remove-Item -LiteralPath (Join-Path $requestConfigPath 'update-request.json'), (Join-Path $requestConfigPath 'pending-updates.json') -Force -ErrorAction SilentlyContinue
if ($removedArtifacts -gt 0) { Write-ToLog "Removed $removedArtifacts expired update request artifact(s)." 'Gray' }

[string]$LocaleDisplayName = Get-NotifLocale
Write-ToLog "Notification Level: $($Script:WAUConfig.WAU_NotificationLevel). Notification Language: $LocaleDisplayName" "Cyan"
#endregion CONTEXT AND CONFIG

#region WINGET
[string]$Script:Winget = Get-WingetCmd

if (-not $Script:Winget) {
    Write-ToLog "Critical: Winget not found -- cannot process updates" "Red"
    Exit 1
}

Write-ToLog "Selected winget instance: $Script:Winget"
#endregion WINGET

# Answers are written by the user. Read each one once, then remove its prompt
# folder before acting, so an answer can never be replayed.
function Get-WauPromptAnswers {
    $root = Join-Path $Script:WorkingDir $Script:WauPromptRoot
    foreach ($directory in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue | Sort-Object CreationTimeUtc)) {
        $responsePath = Join-Path $directory.FullName 'response\result.json'
        if (-not (Test-Path -LiteralPath $responsePath -PathType Leaf)) { continue }
        try {
            $file = Get-Item -LiteralPath $responsePath -Force -ErrorAction Stop
            if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Reparse point in prompt answer.' }
            if ($file.Length -gt 1MB) { throw 'Oversized prompt answer.' }
            $pending = Get-Content -LiteralPath (Join-Path $directory.FullName 'pending.json') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
            $response = Get-Content -LiteralPath $responsePath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
            if ($pending.Config.PromptId -ne $directory.Name -or $response.PromptId -ne $directory.Name -or
                $response.UserSid -ne $pending.Config.UserSid) { throw 'Prompt answer does not match its prompt.' }
            if ([datetime]::UtcNow - [datetime]::Parse($pending.Config.CreatedUtc).ToUniversalTime() -gt [TimeSpan]::FromHours(24)) { throw 'Prompt expired.' }
            $answer = Get-WauPromptAnswer -Response $response -Pending $pending
            $ignored = @($response.Keys).Count - $answer.Apps.Count
            if ($ignored -gt 0) { Write-ToLog "Prompt answer $($directory.Name): $ignored key(s) that were not offered ignored." 'Yellow' }
            [pscustomobject]@{ Pending = $pending; Answer = $answer }
        }
        catch { Write-ToLog "Prompt answer $($directory.Name) ignored: $_" 'Yellow' }
        finally { Remove-WauRequestDirectory -Path $directory.FullName }
    }
}

function Invoke-WauPromptAnswer {
    param($Pending, $Answer)
    $userSid = [string]$Pending.Config.UserSid
    $reminderHours = [math]::Max(1, [int]$Pending.Config.ReminderIntervalHours)
    if ($Answer.Action -eq 'Remind') {
        Set-WauPromptReminder -UserSid $userSid -At (Get-Date).AddHours($reminderHours)
        Write-ToLog "Update prompt snoozed for $reminderHours hour(s)." 'Gray'
        return $true
    }
    if ($Answer.Action -ne 'UpdateNow' -or $Answer.Apps.Count -eq 0) { Write-ToLog 'Prompt answer without a valid action.' 'Yellow'; return $false }

    # Apps left out are offered again after the reminder interval.
    if ($Answer.Apps.Count -lt @($Pending.Apps).Count) { Set-WauPromptReminder -UserSid $userSid -At (Get-Date).AddHours($reminderHours) }
    else { Clear-WauPromptReminder -UserSid $userSid }

    $source = $Script:WingetSourceCustom
    $requestHadFailure = $false
    $completedKeys = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $freshMachine = @(Get-WingetOutdatedApps -src $source -Scope machine)
    $userSelected = @()
    foreach ($selected in @($Answer.Apps)) {
        if ($selected.Key -ne (Get-WauAppKey $selected) -or $selected.Source -ne $source) {
            $requestHadFailure = $true
            continue
        }
        if ($selected.Scope -eq 'machine') {
            $app = $freshMachine | Where-Object { $_.Key -eq $selected.Key -and $_.AvailableVersion -eq $selected.AvailableVersion } | Select-Object -First 1
            if (-not $app) {
                Write-ToLog "Machine update changed/disappeared: $($selected.Id)" 'Yellow'
                $requestHadFailure = $true
                continue
            }
        }
        elseif ($selected.Scope -eq 'user' -and $selected.UserSid -eq $userSid) {
            if ($selected.Key -notin $Answer.Migrations) { $userSelected += $selected; continue }
            # Only an administrator's UAC approval allows a machine-wide install.
            if (-not (Use-WauMigrationApproval -App $selected)) {
                Write-ToLog "No administrator approval for the machine-scope migration; skipped: $($selected.Id)" 'Yellow'
                $requestHadFailure = $true
                continue
            }
            $app = $selected
            $app | Add-Member NoteProperty TargetScope 'machine' -Force
            $app | Add-Member NoteProperty RequiresScopeMigration $true -Force
            $app | Add-Member NoteProperty ScopeMigrationApproved $true -Force
            # Update-App rechecks both installer scopes at the selected version.
        }
        else {
            Write-ToLog 'Invalid scope or user identity in update selection.' 'Red'
            $requestHadFailure = $true
            continue
        }
        $reason = Get-WauBlockReason $app
        if ($reason) {
            Write-ToLog "$($app.Id): $reason" 'Yellow'
            $requestHadFailure = $true
            continue
        }
        $before = $Script:InstallOK
        Update-App $app -src $source
        if ($Script:InstallOK -gt $before) {
            Remove-WauUpdateDeadline -App $app
            $null = $completedKeys.Add([string]$selected.Key)
        }
        else { $requestHadFailure = $true }
    }
    if ($userSelected.Count -gt 0) {
        $allowed = @()
        foreach ($selected in $userSelected) {
            $reason = Get-WauBlockReason $selected
            if ($reason) {
                Write-ToLog "$($selected.Id): $reason" 'Yellow'
                $requestHadFailure = $true
            }
            else { $allowed += $selected }
        }
        if ($allowed.Count -gt 0) {
            $completed = @(Invoke-WauUserOperation -Operation Update -UserSid $userSid -Apps $allowed -TimeoutSeconds 5400)  # well below the 3 h task limit, so failures are still handled
            $completed = @(Confirm-WauUserUpdateResults -Apps $allowed -Completed $completed -UserSid $userSid)
            foreach ($entry in $completed) {
                # A user response can only acknowledge one of its approved user updates.
                $completedApp = $allowed | Where-Object { $_.Key -eq $entry.Key -and $_.Id -eq $entry.Id } | Select-Object -First 1
                if ($completedApp) {
                    Remove-WauUpdateDeadline -App $completedApp
                    $null = $completedKeys.Add([string]$completedApp.Key)
                }
            }
            foreach ($selected in $allowed) {
                if (-not $completedKeys.Contains([string]$selected.Key)) {
                    $requestHadFailure = $true
                    Write-ToLog "User update was not confirmed: $($selected.Id)" 'Yellow'
                }
            }
            Write-ToLog "$($completed.Count) user updates confirmed."
        }
    }
    $missing = @($Answer.Apps | Where-Object { -not $completedKeys.Contains([string]$_.Key) })
    return (-not $requestHadFailure -and $missing.Count -eq 0)
}

$Script:InstallOK = 0
$failed = 0
# An answer written while this task runs would otherwise wait for the next start.
do {
    $answers = @(Get-WauPromptAnswers)
    foreach ($item in $answers) {
        try {
            if (-not (Invoke-WauPromptAnswer -Pending $item.Pending -Answer $item.Answer)) {
                $failed++
                Write-ToLog 'Update request was not fully completed.' 'Yellow'
            }
        }
        catch {
            $failed++
            Write-ToLog "Update request failed: $_" 'Red'
        }
    }
} while ($answers.Count -gt 0)
if ($failed -gt 0) { exit 1 }
Write-ToLog 'End of scoped update request.' 'Cyan'
