#Requires -Version 5.1
<#
.SYNOPSIS
    Records an administrator's approval for one user-to-machine scope migration.

.DESCRIPTION
    Started elevated (UAC) by the update prompt when the user confirms that a
    user-scoped app may be reinstalled for all users. Writes a one-time,
    version-specific approval below HKLM, which standard users cannot write.
    The SYSTEM task Winget-AutoUpdate-UpdateNow migrates the app only with this
    approval and consumes it.
#>
param(
    [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._+\-]{0,255}$')][string]$Id,
    [Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._+\-]{0,127}$')][string]$Version,
    # The user whose prompt asked; UpdateNow accepts the approval only for that user.
    [Parameter(Mandatory = $true)][ValidatePattern('^S-1-(?:5-21|12-1)-\d+-\d+-\d+-\d+$')][string]$UserSid
)

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { exit 5 }

$path = 'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate\ApprovedMigrations'
try {
    if (-not (Test-Path -LiteralPath $path)) { New-Item -Path $path -Force -ErrorAction Stop | Out-Null }
    Set-ItemProperty -LiteralPath $path -Name $Id -Value "$Version|$([datetime]::UtcNow.ToString('o'))|$UserSid" -ErrorAction Stop
}
catch { exit 1 }
exit 0
