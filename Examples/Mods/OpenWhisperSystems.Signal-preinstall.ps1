<#
.SYNOPSIS
    Example pre-install mod: asks the signed-in user to close an app before WAU updates it.

.DESCRIPTION
    Copy this file into WAU's mods folder as "<AppID>-preinstall.ps1"
    (here: OpenWhisperSystems.Signal-preinstall.ps1) and adjust the settings below.

    WAU runs the script right before "winget upgrade", as SYSTEM for machine-wide apps
    and as the user for per-user apps. $app holds the package being updated
    (Name, Id, Version, AvailableVersion), so no extra winget call is needed.

    - App not running: the update goes ahead.
    - Every session that runs the app answers "Yes": the app is closed, the update goes ahead.
    - "No", no answer in time or no dialog possible: the update is skipped for this run
      (returns $false) and WAU tries again next time. Set $CloseOnTimeout to force it instead.

    Only write output with Write-ToLog/Write-Host: anything sent to the pipeline
    becomes part of the return value that WAU checks for $false.
#>

<# SETTINGS #>
# Process names without .exe
$ProcessNames = @('Signal')
# Seconds the dialog waits for an answer. Never 0: that would block WAU until someone clicks.
$TimeoutSeconds = 300
# $true closes the app when nobody answers in time, $false postpones the update
$CloseOnTimeout = $false
# Seconds to wait for a clean exit before the process is ended
$GraceSeconds = 10


<# MAIN #>
function Write-ModLog ($Message, $Color = 'DarkYellow') {
    if (Get-Command Write-ToLog -ErrorAction SilentlyContinue) { Write-ToLog $Message $Color } else { Write-Host $Message }
}

# Session 0 holds services and has no desktop that could show the dialog.
$running = @(Get-Process -Name $ProcessNames -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -gt 0 })
if (-not $running) { return }

if (-not ('WauModsWts' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WauModsWts {
    [DllImport("wtsapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool WTSSendMessageW(IntPtr server, int sessionId, string title, int titleBytes,
        string message, int messageBytes, int style, int timeoutSeconds, out int response, bool wait);
}
'@
}

$appName = if ($app.Name) { $app.Name } else { $ProcessNames[0] }
$fromVersion = if ($app.Version) { $app.Version } else { '?' }
$toVersion = if ($app.AvailableVersion) { $app.AvailableVersion } else { '?' }
$title = "$appName - update ready"
$message = "$appName must be closed to install the update $fromVersion -> $toVersion.`n`n" +
"Save your work, then click Yes to close $appName now.`n" +
"Click No to postpone the update.`n`n" +
"This message closes after $([math]::Ceiling($TimeoutSeconds / 60)) minute(s)."
# MB_YESNO | MB_ICONWARNING | MB_SETFOREGROUND | MB_TOPMOST
$style = 0x4 -bor 0x30 -bor 0x10000 -bor 0x40000
$IDYES = 6
$IDTIMEOUT = 32000

# Ask every session first, so nothing is closed unless everyone agreed.
foreach ($sessionId in ($running.SessionId | Sort-Object -Unique)) {
    $answer = 0
    $sent = [WauModsWts]::WTSSendMessageW([IntPtr]::Zero, $sessionId, $title, $title.Length * 2,
        $message, $message.Length * 2, $style, $TimeoutSeconds, [ref]$answer, $true)
    if (-not $sent) {
        Write-ModLog "Could not show the dialog in session $sessionId (error $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))." 'Yellow'
        $answer = $IDTIMEOUT
    }
    if ($answer -eq $IDYES) {
        Write-ModLog "Session ${sessionId}: user agreed to close $appName."
    }
    elseif ($answer -eq $IDTIMEOUT -and $CloseOnTimeout) {
        Write-ModLog "Session ${sessionId}: no answer, closing $appName anyway."
    }
    else {
        Write-ModLog "Session ${sessionId}: update of $appName postponed (answer $answer)." 'Yellow'
        return $false
    }
}

foreach ($process in $running) {
    # Works when the mod runs as the user. As SYSTEM the window is in another session, so this returns $false.
    if ($process.CloseMainWindow()) { [void]$process.WaitForExit($GraceSeconds * 1000) }
}
$running | Where-Object { -not $_.HasExited } | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
if (Get-Process -Name $ProcessNames -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -gt 0 }) {
    Write-ModLog "$appName is still running, update postponed." 'Yellow'
    return $false
}
Write-ModLog "$appName closed, continuing with the update."
