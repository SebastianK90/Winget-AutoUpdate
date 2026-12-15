<#
.SYNOPSIS
    Example pre-install mod: stops the FanControl service and app before an update.

.DESCRIPTION
    Copy this file into WAU's mods folder as "<AppID>-preinstall.ps1"
    (here: Rem0o.FanControl-preinstall.ps1), together with
    Rem0o.FanControl-installed.ps1 (also as -notinstalled.ps1) to start the service again.

    The FanControl installer (Inno Setup) cannot stop its own "FanControl Service" through
    the Restart Manager. In silent mode the resulting Abort/Retry/Ignore box defaults to
    Abort and the update fails with exit code 5 ("You cancelled the installation").
    Closing the app is not enough: the service must be stopped as well.
    If the service cannot be stopped, the update is skipped for this run.
#>

<# SETTINGS #>
# Display names of the services to stop (wildcards allowed).
$ServiceDisplayNames = @('FanControl*')
# Process names to stop, without .exe (wildcards allowed).
$ProcessNames = @('FanControl*')


<# MAIN #>
function Write-ModLog ($Message, $Color = 'DarkYellow') {
    if (Get-Command Write-ToLog -ErrorAction SilentlyContinue) { Write-ToLog $Message $Color } else { Write-Host $Message }
}

Write-ModLog "FanControl update: the service and the app must be stopped, the installer cannot close the service itself."

foreach ($service in @(Get-Service -DisplayName $ServiceDisplayNames -ErrorAction SilentlyContinue)) {
    if ($service.Status -eq 'Stopped') { Write-ModLog "-> Service '$($service.DisplayName)' is already stopped"; continue }
    Write-ModLog "-> Stopping service '$($service.DisplayName)' ($($service.Name))..."
    try {
        Stop-Service -Name $service.Name -Force -ErrorAction Stop
        $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
        Write-ModLog "-> Service '$($service.DisplayName)' stopped" 'Green'
    }
    catch {
        Write-ModLog "-> Could not stop service '$($service.DisplayName)': $($_.Exception.Message). Update skipped." 'Red'
        return $false
    }
}

foreach ($process in @(Get-Process -Name $ProcessNames -ErrorAction SilentlyContinue)) {
    Write-ModLog "-> Closing app '$($process.ProcessName)' (PID $($process.Id))..."
    $process | Stop-Process -Force -ErrorAction SilentlyContinue
}
# Give Windows a moment to release the file handles.
Start-Sleep -Seconds 2
