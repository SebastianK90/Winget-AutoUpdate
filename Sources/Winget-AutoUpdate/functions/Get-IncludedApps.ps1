<#
.SYNOPSIS
    Retrieves the list of included (whitelisted) applications.

.DESCRIPTION
    Returns application IDs to include in automatic updates (whitelist mode).
    Priority: GPO registry > local file > shared ProgramData file.
    The shared ProgramData file is writable by standard users, so it only
    applies to user-scoped apps, never to machine-scoped apps.

.PARAMETER App
    Optional app object (Scope). Without it, or for machine-scoped apps,
    the ProgramData file is ignored.

.OUTPUTS
    Array of application IDs to include.
#>
function Get-IncludedApps {
    param($App)

    $GPOPath = "HKLM:\SOFTWARE\Policies\Romanitho\Winget-AutoUpdate\WhiteList"
    $LocalFile = "$WorkingDir\included_apps.txt"
    $ProgramDataFile = if ($env:ProgramData) { [System.IO.Path]::Combine($env:ProgramData, 'Winget-AutoUpdate', 'included_apps.txt') }

    # GPO takes priority
    if (Test-Path $GPOPath) {
        Write-ToLog "-> Included apps from GPO is activated"
        $AppIDs = (Get-Item $GPOPath).Property | ForEach-Object {
            $id = (Get-ItemPropertyValue $GPOPath -Name $_).Trim()
            Write-ToLog "Include app $id"
            $id
        }
    }
    elseif (Test-Path $LocalFile) {
        Write-ToLog "-> Successfully loaded local included apps list: $LocalFile"
        $AppIDs = (Get-Content $LocalFile -ErrorAction SilentlyContinue) |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ -and -not $_.StartsWith("#") }
    }
    elseif ($App -and $App.Scope -eq 'user' -and $ProgramDataFile -and (Test-Path -LiteralPath $ProgramDataFile -PathType Leaf) -and
            (Get-Item -LiteralPath $ProgramDataFile -Force).Length -le 64KB) {
        # User-writable: an oversized file is ignored so it cannot stall SYSTEM.
        Write-ToLog "-> Successfully loaded shared included apps list: $ProgramDataFile"
        $AppIDs = (Get-Content -LiteralPath $ProgramDataFile -ErrorAction SilentlyContinue) |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ -and -not $_.StartsWith("#") }
    }

    return @($AppIDs | Where-Object { $_ } | Select-Object -Unique)
}
