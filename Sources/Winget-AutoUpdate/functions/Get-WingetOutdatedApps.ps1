function Get-WingetOutdatedApps {
    param([Parameter(Mandatory=$true)][string]$src,
          [ValidateSet('user','machine')][string]$Scope)
    if (-not $Scope) { $Scope = if ($Script:IsSystem) { 'machine' } else { 'user' } }
    if ($Scope -eq 'user' -and $Script:IsSystem) { throw 'User inventory must run as the owning user.' }
    # list reports catalog updates even if the new installer cannot preserve scope.
    $result = Invoke-WauWingetList -Arguments @('--upgrade-available', '--include-unknown', '--source', $src, '--scope', $Scope)
    if ($result.ExitCode -ne 0 -and $result.ExitCode -ne -1978335212) {
        throw "WinGet inventory failed ($($result.ExitCode)): $($result.Output)"
    }
    $sid = if ($Scope -eq 'user') { [Security.Principal.WindowsIdentity]::GetCurrent().User.Value } else { '' }
    # Outer @() keeps a single row an array: PS 5.1 unrolls it and PSCustomObject has no .Count there.
    $catalog = @(if ($result.Details) { ConvertFrom-WauWingetDetails -Text $result.Output -Source $src -Upgrade }
                 else { ConvertFrom-WauWingetTable -Text $result.Output -Upgrade })
    # A printed table with no parsable row means the output format changed. Treating
    # it as "nothing outdated" would purge every deadline, so fail instead.
    if (-not $catalog.Count -and $result.Output -match '(?m)^\s*-{5,}\s*$') {
        throw 'Unrecognised WinGet table format; inventory rejected.'
    }
    foreach ($app in $catalog) {
        $app | Add-Member NoteProperty Scope $Scope
        $app | Add-Member NoteProperty UserSid $sid
        $app | Add-Member NoteProperty Source $src
        $app | Add-Member NoteProperty Key (Get-WauAppKey $app)
        $app
    }
}

