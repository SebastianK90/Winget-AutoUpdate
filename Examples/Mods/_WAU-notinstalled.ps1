<#
.SYNOPSIS
    Example global failure mod: writes a Windows event for every failed update.

.DESCRIPTION
    Copy this file into WAU's mods folder as "_WAU-notinstalled.ps1".
    WAU runs it after any failed update, unless the app has its own "<AppID>-notinstalled.ps1".

    The event (Application log, source "WAU-Mods", ID 1001) can be picked up by monitoring,
    Intune remediation or a SIEM. Registering the event source needs admin rights, so for
    per-user apps (which run as the user) it only works once the SYSTEM run has created it.
    $app holds the failed package (Name, Id, Version, AvailableVersion).
#>

<# SETTINGS #>
$EventSource = 'WAU-Mods'
$EventId = 1001


<# MAIN #>
function Write-ModLog ($Message, $Color = 'DarkYellow') {
    if (Get-Command Write-ToLog -ErrorAction SilentlyContinue) { Write-ToLog $Message $Color } else { Write-Host $Message }
}

$message = "WAU could not update $($app.Name) ($($app.Id)) from $($app.Version) to $($app.AvailableVersion) " +
"on $env:COMPUTERNAME as $([Security.Principal.WindowsIdentity]::GetCurrent().Name)."
try {
    if (-not [Diagnostics.EventLog]::SourceExists($EventSource)) {
        New-EventLog -LogName Application -Source $EventSource -ErrorAction Stop
    }
    Write-EventLog -LogName Application -Source $EventSource -EventId $EventId -EntryType Warning -Message $message -ErrorAction Stop
    Write-ModLog "Failure written to the Application event log ($EventSource, ID $EventId)."
}
catch {
    Write-ModLog "Could not write the failure event: $($_.Exception.Message)" 'Yellow'
}
