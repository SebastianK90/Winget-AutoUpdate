<#
.SYNOPSIS
    Publishes the pending updates and starts the user-facing update prompt.

.DESCRIPTION
    Runs as SYSTEM. Writes the pending apps and reminder config to a protected
    prompt folder (config\prompts\<id>\pending.json) that only the target user
    can read, with an empty result.json whose content only that user can write. Then starts
    the Winget-AutoUpdate-UpdatePrompt task, which shows the WPF dialog as the
    logged-on user, never as SYSTEM.

    The dialog writes the user's choice to result.json and starts the
    Winget-AutoUpdate-UpdateNow task. UpdateNow acts only on apps listed in
    pending.json; the answer can select them, nothing more.

    This function is fire-and-forget -- it returns immediately after starting the prompt.

.PARAMETER PendingApps
    Array of PSCustomObjects with Name, Id, Key, Scope, Version, AvailableVersion,
    Deadline and CanUpdate.

.PARAMETER ReminderIntervalHours
    Number of hours to snooze when the user dismisses the dialog.
#>
function Start-UpdatePromptTask {

    param(
        [Parameter(Mandatory = $true)]
        [array]$PendingApps,

        [Parameter(Mandatory = $true)]
        [int]$ReminderIntervalHours,

        [Parameter(Mandatory = $false)]
        [string]$CompanyName = '',
        [string]$UserSid = '',
        [bool]$InventoryComplete = $true
    )

    if ($UserSid -notmatch '^S-1-(?:5-21|12-1)-\d+-\d+-\d+-\d+$') {
        Write-ToLog "ERROR: Invalid user for the update prompt: $UserSid" 'Red'
        return
    }

    $root = Join-Path $Script:WorkingDir $Script:WauPromptRoot
    # Prompts that nobody answered within a day are stale.
    Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.CreationTimeUtc -lt [datetime]::UtcNow.AddDays(-1) } |
        ForEach-Object { Remove-WauRequestDirectory -Path $_.FullName }

    $promptId = [guid]::NewGuid().ToString('N')
    $directory = Join-Path $root $promptId
    # @($PendingApps) forces array serialization in JSON even for a single app.
    $payload = [PSCustomObject]@{
        Config = [PSCustomObject]@{
            PromptId              = $promptId
            CreatedUtc            = [datetime]::UtcNow.ToString('o')
            ReminderIntervalHours = $ReminderIntervalHours
            ReminderIntervalDays  = [math]::Max(1, [int][math]::Round($ReminderIntervalHours / 24))
            CompanyName           = $CompanyName
            UserSid               = $UserSid
            InventoryComplete     = $InventoryComplete
        }
        Apps = @($PendingApps)
    }

    try {
        $null = New-WauUserRequestDirectory -Path $directory -UserSid $UserSid
        Write-WauAtomicJson -Path (Join-Path $directory 'pending.json') -Value $payload
        Write-ToLog "Pending updates written: $($PendingApps.Count) apps - $directory"
    }
    catch {
        Write-ToLog "ERROR: Could not write the update prompt data -- $($_.Exception.Message)" "Red"
        Remove-WauRequestDirectory -Path $directory
        return
    }

    # The task runs for logged-on users; the prompt exits for anyone but $UserSid.
    try {
        $task = Get-ScheduledTask -TaskName 'Winget-AutoUpdate-UpdatePrompt' -TaskPath '\WAU\' -ErrorAction Stop
        Start-ScheduledTask -InputObject $task -ErrorAction Stop
        Write-ToLog "Update prompt started for $UserSid"
    }
    catch {
        Write-ToLog "ERROR: Update prompt could not be started -- $($_.Exception.Message)" 'Red'
    }
}
