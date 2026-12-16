<#
.SYNOPSIS
    Verifies application installation at expected version.

.PARAMETER AppName
    WinGet package identifier.

.PARAMETER AppVer
    Expected version prefix.

.PARAMETER src
    The WinGet source to query (e.g. "winget", "msstore"). Defaults to
    "winget".

.OUTPUTS
    Boolean: True if installed at version.
#>
Function Confirm-Installation ($AppName, $AppVer, $src = "winget", $Scope) {
    if ($Scope) {
        if ($Scope -notin @('user', 'machine')) { return $false }
        $result = Invoke-WauWingetList -Arguments @('--id', $AppName, '--exact', '--source', $src, '--scope', $Scope)
        if ($result.ExitCode -ne 0) { return $false }
        $installed = if ($result.Details) { @(ConvertFrom-WauWingetDetails $result.Output -Source $src) }
                     else { @(ConvertFrom-WauWingetTable $result.Output) }
        return [bool]($installed | Where-Object { $_.Id -eq $AppName -and (Test-WauSameVersion $_.Version $AppVer) })
    }
    if ([string]::IsNullOrWhiteSpace($src)) {
        $src = "winget"
    }
    else {
        $src = $src.Trim()
    }

    # SYSTEM's TEMP is C:\Windows\Temp: a fixed name could be pre-created by a user.
    $JsonFile = Join-Path $env:TEMP ('wau-export-' + [guid]::NewGuid().ToString('N') + '.json')
    try {
        & $Winget export -s $src -o $JsonFile --include-versions | Out-Null
        $Packages = (Get-Content -LiteralPath $JsonFile -Raw | ConvertFrom-Json).Sources.Packages
    }
    finally { Remove-Item -LiteralPath $JsonFile -Force -ErrorAction SilentlyContinue }
    $match = $Packages | Where-Object { $_.PackageIdentifier -eq $AppName -and ($_.Version -like "$AppVer*" -or (Test-WauSameVersion $_.Version $AppVer)) }

    return [bool]$match
}

