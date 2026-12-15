<#
.SYNOPSIS
    Configures WinGet to prefer machine-scope installations.

.DESCRIPTION
    Updates the WinGet settings file to set the installation scope
    preference to "Machine". This ensures applications are installed
    for all users when running in system context.

    In system context it also sets the archive extraction method to "tar".
    WinGet's default extraction (Windows shell API) fails as SYSTEM with
    HRESULT 0x80010105, which breaks every zip and portable
    package ("Failed to extract the contents of the archive").

.EXAMPLE
    Add-ScopeMachine

.NOTES
    Settings file location varies by context:
    - System: %WINDIR%\System32\config\systemprofile\AppData\Local\Microsoft\WinGet\Settings
    - User: %LOCALAPPDATA%\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState
#>
function Add-ScopeMachine {
    param(
        [bool]$IsSystem = [System.Security.Principal.WindowsIdentity]::GetCurrent().IsSystem,
        [string]$SettingsPath
    )

    # Determine settings path based on execution context
    if (-not $SettingsPath) {
        if ($IsSystem) {
            $SettingsPath = "$Env:windir\System32\config\systemprofile\AppData\Local\Microsoft\WinGet\Settings\defaultState\settings.json"
        }
        else {
            $SettingsPath = "$env:LOCALAPPDATA\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState\settings.json"
        }
    }

    # Load existing settings (excluding comment lines) or start with an empty object
    $ConfigFile = $null
    if (Test-Path $SettingsPath) {
        $ConfigFile = Get-Content -Path $SettingsPath | Where-Object { $_ -notmatch '^\s*//' } | Out-String | ConvertFrom-Json
    }
    else {
        New-Item -Path $SettingsPath -Force | Out-Null
    }
    if (-not $ConfigFile) { $ConfigFile = [pscustomobject]@{} }

    # Keep any other installBehavior settings and only add or update our keys
    if (-not $ConfigFile.installBehavior) {
        Add-Member -InputObject $ConfigFile -MemberType NoteProperty -Name "installBehavior" -Value ([pscustomobject]@{}) -Force
    }
    if (-not $ConfigFile.installBehavior.preferences) {
        Add-Member -InputObject $ConfigFile.installBehavior -MemberType NoteProperty -Name "preferences" -Value ([pscustomobject]@{}) -Force
    }
    Add-Member -InputObject $ConfigFile.installBehavior.preferences -MemberType NoteProperty -Name "scope" -Value "Machine" -Force
    if ($IsSystem) {
        Add-Member -InputObject $ConfigFile.installBehavior -MemberType NoteProperty -Name "archiveExtractionMethod" -Value "tar" -Force
    }

    # Save the updated settings
    $ConfigFile | ConvertTo-Json -Depth 100 | Out-File $SettingsPath -Encoding utf8 -Force
}
