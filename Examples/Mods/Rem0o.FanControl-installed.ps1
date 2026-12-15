<#
.SYNOPSIS
    Example post-install mod: starts the FanControl service again after an update.

.DESCRIPTION
    Copy this file into WAU's mods folder as "Rem0o.FanControl-installed.ps1" AND as
    "Rem0o.FanControl-notinstalled.ps1", so the fan control service also runs again when
    the update fails. Belongs to Rem0o.FanControl-preinstall.ps1.

    The FanControl app itself is not started: from SYSTEM it would run invisibly in
    session 0. It starts again at the next sign-in or by hand.
#>

<# SETTINGS #>
# Display names of the services to start (wildcards allowed).
$ServiceDisplayNames = @('FanControl*')


<# MAIN #>
function Write-ModLog ($Message, $Color = 'DarkYellow') {
    if (Get-Command Write-ToLog -ErrorAction SilentlyContinue) { Write-ToLog $Message $Color } else { Write-Host $Message }
}

foreach ($service in @(Get-Service -DisplayName $ServiceDisplayNames -ErrorAction SilentlyContinue)) {
    if ($service.Status -eq 'Running') { Write-ModLog "-> Service '$($service.DisplayName)' is running"; continue }
    Write-ModLog "-> Starting service '$($service.DisplayName)' ($($service.Name))..."
    try {
        Start-Service -Name $service.Name -ErrorAction Stop
        Write-ModLog "-> Service '$($service.DisplayName)' started" 'Green'
    }
    catch {
        Write-ModLog "-> Could not start service '$($service.DisplayName)': $($_.Exception.Message)" 'Red'
    }
}
