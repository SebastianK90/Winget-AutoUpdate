<#
.SYNOPSIS
    Creates or updates a deadline registry entry for a pending app update.

.DESCRIPTION
    For apps with no existing entry: creates a new entry with FirstDetected set to
    the current timestamp, Deadline set to now + DeadlineHours, and AvailableVersion from the app.

    For apps with an existing entry: updates AvailableVersion only if a newer version
    is now available. The original FirstDetected and Deadline are always preserved --
    the deadline clock never resets due to a version bump.

.PARAMETER App
    PSCustomObject with at minimum: Id [string], AvailableVersion [string].
    This is the standard object shape returned by Get-WingetOutdatedApps.

.PARAMETER DeadlineHours
    Number of hours from first detection until the update is forced.
    Sourced from WAU_UpdateDeadlineHours policy/config.

.PARAMETER StartAfter
    Optional end of a policy deferral. The deadline clock does not run while an
    update is deferred: the deadline is never earlier than StartAfter + DeadlineHours,
    so users always get the full warning window once the deferral ends.
#>
function Set-UpdateDeadline {

    param(
        [Parameter(Mandatory = $true)]
        [PSCustomObject]$App,

        [Parameter(Mandatory = $true)]
        [int]$DeadlineHours,

        [Parameter(Mandatory = $false)]
        [string]$DeadlineRegPath = 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate\UpdateDeadlines',

        [Parameter(Mandatory = $false)]
        [Nullable[datetime]]$StartAfter
    )
    $AppRegPath = Get-WauDeadlineRegistryPath -App $App -DeadlineRegPath $DeadlineRegPath

    $now = Get-Date
    $clockStart = if ($StartAfter -and $StartAfter -gt $now) { [datetime]$StartAfter } else { $now }
    $earliestDeadline = $clockStart.AddHours($DeadlineHours)

    # Ensure the parent key exists
    if (-not (Test-Path $DeadlineRegPath)) {
        New-Item -Path $DeadlineRegPath -Force | Out-Null
    }

    if (Test-Path $AppRegPath) {

        # Entry exists -- update AvailableVersion when it changes.
        # FirstDetected and Deadline are intentionally preserved (deadline never resets).
        $existing = Get-ItemProperty -Path $AppRegPath -ErrorAction SilentlyContinue
        if ($existing.AvailableVersion -ne $App.AvailableVersion) {
            Set-ItemProperty -Path $AppRegPath -Name "AvailableVersion" -Value $App.AvailableVersion
            Write-ToLog "Deadline entry updated (new version): $($App.Id) -- $($existing.AvailableVersion) -> $($App.AvailableVersion)"
        }

        # A deferral must not eat the warning window: move the deadline out if needed.
        if ($StartAfter) {
            $current = [datetime]::MinValue
            $formats = [string[]]@('yyyy-MM-dd HH:mm:ss', 'yyyy-MM-dd HH:mm', 'yyyy-MM-ddTHH:mm:ss')
            $parsed = [datetime]::TryParseExact([string]$existing.Deadline, $formats, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$current)
            if (-not $parsed -or $current -lt $earliestDeadline) {
                Set-ItemProperty -LiteralPath $AppRegPath -Name Deadline -Value $earliestDeadline.ToString('yyyy-MM-dd HH:mm:ss')
                Write-ToLog "Deadline moved after deferral: $($App.Id) -- due $($earliestDeadline.ToString('yyyy-MM-dd HH:mm'))"
            }
        }

    }
    else {

        # New entry -- the clock starts now, or when the deferral ends
        $deadline = $earliestDeadline

        Set-WauDeadlineLeafValues -Path $AppRegPath -App $App -FirstDetected $now -Deadline $deadline -AvailableVersion $App.AvailableVersion

        Write-ToLog "Deadline entry created: $($App.Id) -- due $($deadline.ToString('yyyy-MM-dd HH:mm')) ($DeadlineHours hours)"
    }
    Set-ItemProperty -LiteralPath $AppRegPath -Name PackageId -Value $App.Id
    Set-ItemProperty -LiteralPath $AppRegPath -Name Source -Value $(if ($App.Source) { $App.Source } else { 'winget' })
    Set-ItemProperty -LiteralPath $AppRegPath -Name Scope -Value $App.Scope
    Set-ItemProperty -LiteralPath $AppRegPath -Name UserSid -Value ([string]$App.UserSid)
    Set-ItemProperty -LiteralPath $AppRegPath -Name IdentityKey -Value (Get-WauAppKey $App)
}
