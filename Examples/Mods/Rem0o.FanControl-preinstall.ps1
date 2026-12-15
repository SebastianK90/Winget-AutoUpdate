<#
.SYNOPSIS
    Example pre-install mod: tells the signed-in user that the FanControl service and app
    must be stopped, then stops both before WAU updates FanControl.

.DESCRIPTION
    Copy this file into WAU's mods folder as "Rem0o.FanControl-preinstall.ps1", together with
    Rem0o.FanControl-installed.ps1 (also as Rem0o.FanControl-notinstalled.ps1) to start the
    service again.

    Why: the FanControl installer (Inno Setup) cannot stop its own "FanControl Service" via
    the Restart Manager. In silent mode the Abort/Retry/Ignore box defaults to Abort and the
    update fails with exit code 5 ("You cancelled the installation"). Closing the app alone
    is not enough, the service has to be stopped as well.

    - Nobody signed in: service and app are stopped, the update goes ahead.
    - Every signed-in user answers "Yes": service and app are stopped, the update goes ahead.
    - "No", no answer in time or no dialog possible: the update is skipped for this run
      (returns $false). Set $StopOnTimeout to update anyway.
    - The service does not stop: the update is skipped for this run.

    Only write output with Write-ToLog/Write-Host: anything sent to the pipeline
    becomes part of the return value that WAU checks for $false.
#>

<# SETTINGS #>
# Display names of the services to stop (wildcards allowed)
$ServiceDisplayNames = @('FanControl*')
# Process names without .exe (wildcards allowed)
$ProcessNames = @('FanControl*')
# Seconds the dialog waits for an answer. Never 0: that would block WAU until someone clicks.
$TimeoutSeconds = 300
# $true stops FanControl when nobody answers in time, $false postpones the update
$StopOnTimeout = $false


<# MAIN #>
function Write-ModLog ($Message, $Color = 'DarkYellow') {
    if (Get-Command Write-ToLog -ErrorAction SilentlyContinue) { Write-ToLog $Message $Color } else { Write-Host $Message }
}

$services = @(Get-Service -DisplayName $ServiceDisplayNames -ErrorAction SilentlyContinue | Where-Object Status -ne 'Stopped')
$processes = @(Get-Process -Name $ProcessNames -ErrorAction SilentlyContinue)
if (-not $services -and -not $processes) { return }

# Signed-in desktops: every session with an Explorer shell (session 0 has no desktop).
$sessions = @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object SessionId -gt 0 |
        Select-Object -ExpandProperty SessionId -Unique)

if ($sessions) {
    if (-not ('FanControlModWts' -as [type])) {
        Add-Type -Namespace '' -Name 'FanControlModWts' -MemberDefinition @'
[DllImport("wtsapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
public static extern bool WTSSendMessageW(IntPtr hServer, int session, string title, int titleLength,
    string text, int textLength, int style, int timeout, out int result, bool wait);
'@
    }
    $from = if ($app.Version) { $app.Version } else { '?' }
    $to = if ($app.AvailableVersion) { $app.AvailableVersion } else { '?' }
    $title = "FanControl - update $from -> $to"
    $text = "To install the FanControl update, the FanControl SERVICE and the FanControl APP must be stopped.`n`n" +
    "While the update runs (usually under a minute) your custom fan curves are not applied; the fans fall back to BIOS control.`n`n" +
    "Yes: stop FanControl and update now.`nNo: postpone the update.`n`n" +
    "This message closes after $([math]::Ceiling($TimeoutSeconds / 60)) minute(s)."
    # MB_YESNO | MB_ICONWARNING | MB_SETFOREGROUND | MB_TOPMOST
    $style = 0x4 -bor 0x30 -bor 0x10000 -bor 0x40000

    foreach ($session in $sessions) {
        $answer = 0
        if (-not [FanControlModWts]::WTSSendMessageW([IntPtr]::Zero, $session, $title, $title.Length * 2,
                $text, $text.Length * 2, $style, $TimeoutSeconds, [ref]$answer, $true)) {
            Write-ModLog "Session ${session}: dialog could not be shown (error $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))." 'Yellow'
            $answer = 32000
        }
        # 6 = Yes, 32000 = timeout
        if ($answer -eq 6) { Write-ModLog "Session ${session}: user agreed to stop FanControl."; continue }
        if ($answer -eq 32000 -and $StopOnTimeout) { Write-ModLog "Session ${session}: no answer, stopping FanControl anyway."; continue }
        Write-ModLog "Session ${session}: FanControl update postponed (answer $answer)." 'Yellow'
        return $false
    }
}

Write-ModLog 'FanControl update: stopping the FanControl service and app (the installer cannot close the service itself).'
foreach ($service in $services) {
    Write-ModLog "-> Stopping service '$($service.DisplayName)' ($($service.Name))..."
    try {
        Stop-Service -Name $service.Name -Force -ErrorAction Stop
        $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
    }
    catch {
        Write-ModLog "-> Could not stop service '$($service.DisplayName)': $($_.Exception.Message). Update postponed." 'Red'
        return $false
    }
}
foreach ($process in $processes) {
    Write-ModLog "-> Closing app '$($process.ProcessName)' (PID $($process.Id), session $($process.SessionId))..."
    $process | Stop-Process -Force -ErrorAction SilentlyContinue
}
# Give Windows a moment to release the file handles.
Start-Sleep -Seconds 2
Write-ModLog 'FanControl service and app stopped, continuing with the update.' 'Green'
