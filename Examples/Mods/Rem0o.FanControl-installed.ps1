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
# Outside WAU (manual test) there is no Write-ToLog.
$insideWau = [bool](Get-Command Write-ToLog -ErrorAction SilentlyContinue)
function Write-ModLog ($Message, $Color = 'DarkYellow') {
    if ($insideWau) { Write-ToLog $Message $Color } else { Write-Host $Message -ForegroundColor $Color }
}

foreach ($service in @(Get-Service -DisplayName $ServiceDisplayNames -ErrorAction SilentlyContinue)) {
    if ($service.Status -ne 'Running') {
        Write-ModLog "-> Starting service '$($service.DisplayName)' ($($service.Name))..."
        Start-Service -Name $service.Name -ErrorAction SilentlyContinue
        $service.Refresh()
    }
    $color = if ($service.Status -eq 'Running') { 'Green' } else { 'Red' }
    Write-ModLog "-> Service '$($service.DisplayName)' is $($service.Status)" $color
}
