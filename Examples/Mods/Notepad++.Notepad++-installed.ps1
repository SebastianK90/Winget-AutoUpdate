<#
.SYNOPSIS
    Example post-install mod: cleans up after every successful Notepad++ update.

.DESCRIPTION
    Copy this file into WAU's mods folder as "<AppID>-installed.ps1"
    (here: Notepad++.Notepad++-installed.ps1).

    WAU runs it only after the new version has been confirmed. Each update brings back
    the built-in updater, which is not needed while WAU keeps the app current, so it is
    removed again together with an optional desktop shortcut.
#>

<# SETTINGS #>
# Files or folders to remove. Missing entries are ignored.
$RemovePaths = @(
    "$env:ProgramFiles\Notepad++\updater"
    "${env:ProgramFiles(x86)}\Notepad++\updater"
    "$env:PUBLIC\Desktop\Notepad++.lnk"
)


<# MAIN #>
function Write-ModLog ($Message, $Color = 'DarkYellow') {
    if (Get-Command Write-ToLog -ErrorAction SilentlyContinue) { Write-ToLog $Message $Color } else { Write-Host $Message }
}

foreach ($path in $RemovePaths) {
    # Skips entries whose environment variable is empty, e.g. ProgramFiles(x86) on 32-bit Windows.
    if ($path -notmatch '^[A-Za-z]:\\.+' -or -not (Test-Path -LiteralPath $path)) { continue }
    try {
        Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop
        Write-ModLog "Removed $path"
    }
    catch {
        Write-ModLog "Could not remove ${path}: $($_.Exception.Message)" 'Yellow'
    }
}
