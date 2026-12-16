<#
.SYNOPSIS
    Tests whether an application update should be deferred based on its release date.

.DESCRIPTION
    Checks if a package's available update is within a deferral window.
    Supports both a global deferral period (WAU_DeferralDays) and per-app overrides
    via mods\<AppID>-deferral.txt.
    Supports local caching and a centralized network share cache (WAU_SharedCachePath)
    enabling a decentralized write-once peer-to-peer cache across enterprise clients.
    Shared entries are untrusted: they must match the package version, may not lie
    in the future and can only shorten a deferral, never extend it past the time
    this client first saw the version.

.PARAMETER App
    Application object with Id, Name, Version, and AvailableVersion properties.

.PARAMETER Config
    WAU configuration object (from Get-WAUConfig).

.PARAMETER Source
    WinGet repository source (e.g., 'winget'). Defaults to 'winget'.

.PARAMETER WorkingDir
    The WAU root installation directory.

.PARAMETER SharedCachePath
    Optional path to a central network share cache. Defaults to $Config.WAU_SharedCachePath.

.OUTPUTS
    Boolean: $true if the update is deferred (should be skipped), $false otherwise.

.EXAMPLE
    if (Test-PackageDeferral -App $app -Config $WAUConfig -WorkingDir $WorkingDir) { continue }
#>
function Test-PackageDeferral {
    [CmdletBinding()]
    [OutputType([bool])]
    param (
        [Parameter(Mandatory = $true)]
        $App,

        [Parameter(Mandatory = $false)]
        $Config = $Script:WAUConfig,

        [Parameter(Mandatory = $false)]
        [string]$Source = "winget",

        [Parameter(Mandatory = $false)]
        [string]$WorkingDir = $Script:WorkingDir,

        [Parameter(Mandatory = $false)]
        [string]$SharedCachePath = $null
    )

    if (-not $WorkingDir) {
        $WorkingDir = $PSScriptRoot
    }

    # Step 1: Determine deferral days (per-app mod takes precedence over global setting)
    $deferralDays = 0
    $isPerAppMod = $false

    $modDeferralPath = Join-Path $WorkingDir "mods\$($App.Id)-deferral.txt"
    if (Test-Path $modDeferralPath) {
        $modContent = Get-Content -Path $modDeferralPath -Raw -ErrorAction SilentlyContinue
        if ($modContent) {
            $parsedDays = 0
            if ([int]::TryParse($modContent.Trim(), [ref]$parsedDays)) {
                $deferralDays = $parsedDays
                $isPerAppMod = $true
            }
        }
    }

    if (-not $isPerAppMod -and $Config -and $Config.WAU_DeferralDays) {
        $parsedGlobalDays = 0
        if ([int]::TryParse($Config.WAU_DeferralDays.ToString().Trim(), [ref]$parsedGlobalDays)) {
            $deferralDays = $parsedGlobalDays
        }
    }

    # If deferral period is 0 or negative, deferral is inactive for this app
    if ($deferralDays -le 0) {
        return $false
    }

    # Step 2: Check source - only 'winget' community repository is hosted on microsoft/winget-pkgs
    if ($Source -ne "winget") {
        Write-ToLog "$($App.Name) : Source is '$Source' (not community winget). Deferral check skipped." "Gray"
        return $false
    }

    # Step 3: Setup local cache paths
    $localCacheDir = Join-Path $WorkingDir "cache"
    $localCacheFile = Join-Path $localCacheDir "deferral_cache.json"

    if (-not (Test-Path $localCacheDir)) {
        New-Item -ItemType Directory -Path $localCacheDir -Force -ErrorAction SilentlyContinue | Out-Null
    }

    # Setup shared cache path if configured
    if (-not $SharedCachePath -and $Config -and $Config.WAU_SharedCachePath) {
        $SharedCachePath = $Config.WAU_SharedCachePath.ToString().TrimEnd(" ", "\", "/")
    }

    $safeId = ($App.Id -replace '[^\w\.\-]', '_')
    $safeVersion = ($App.AvailableVersion -replace '[^\w\.\-]', '_')
    $sharedPkgFileName = "$safeId#$safeVersion.json"

    $sharedCacheAvailable = $false
    $sharedPkgFilePath = $null

    if ($SharedCachePath) {
        try {
            if (Test-Path -Path $SharedCachePath -ErrorAction Stop) {
                $sharedCacheAvailable = $true
                $sharedPkgFilePath = Join-Path $SharedCachePath $sharedPkgFileName
            }
            else {
                Write-ToLog "Shared cache path '$SharedCachePath' not found/accessible. Using local cache." "Yellow"
            }
        }
        catch {
            Write-ToLog "Warning: Could not access shared cache '$SharedCachePath': $_. Using local cache." "Yellow"
        }
    }

    $releaseDateUtc = $null
    $parseUtc = {
        param($Value)
        [DateTime]::Parse(
            [string]$Value,
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal
        )
    }

    # Step 3a: Local cache first. It lives in the WAU folder (admin-only), so it is trusted.
    $localCache = @{}
    if (Test-Path $localCacheFile) {
        try {
            $cacheContent = Get-Content -Path $localCacheFile -Raw -Encoding UTF8 -ErrorAction Stop
            if ($cacheContent) {
                $cacheObj = $cacheContent | ConvertFrom-Json
                foreach ($prop in $cacheObj.PSObject.Properties) {
                    $localCache[$prop.Name] = @{}
                    foreach ($subProp in $prop.Value.PSObject.Properties) {
                        $localCache[$prop.Name][$subProp.Name] = $subProp.Value
                    }
                }
            }
        }
        catch {
            Write-ToLog "Warning: Could not read local deferral cache: $_" "Yellow"
        }
    }

    $cachedEntry = if ($localCache.ContainsKey($App.Id) -and $localCache[$App.Id].ContainsKey($App.AvailableVersion)) { $localCache[$App.Id][$App.AvailableVersion] }
    if ($cachedEntry -and $cachedEntry.ReleaseDateUtc) {
        try {
            $releaseDateUtc = & $parseUtc $cachedEntry.ReleaseDateUtc
            Write-ToLog "$($App.Name) : Found in local cache." "Gray"
        }
        catch {
            $releaseDateUtc = $null
        }
    }

    # Step 3b: Shared cache. Any client can write the share, so an entry is only a
    # hint: it must name this package version, must not lie in the future, and
    # can only shorten a deferral. The date never counts later than the moment
    # this client first saw the version, so a forged entry cannot block updates.
    if (-not $releaseDateUtc -and $sharedCacheAvailable -and (Test-Path $sharedPkgFilePath)) {
        try {
            if ((Get-Item -LiteralPath $sharedPkgFilePath).Length -gt 64KB) { throw 'Oversized shared cache entry.' }
            $sharedJson = Get-Content -Path $sharedPkgFilePath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
            if ($sharedJson.Id -ne $App.Id -or $sharedJson.Version -ne $App.AvailableVersion) { throw 'Entry does not match the package version.' }
            $sharedDate = & $parseUtc $sharedJson.ReleaseDateUtc
            if ($sharedDate -gt [DateTime]::UtcNow) { throw 'Release date lies in the future.' }

            $firstSeenUtc = $null
            if ($cachedEntry -and $cachedEntry.FirstSeenUtc) {
                try { $firstSeenUtc = & $parseUtc $cachedEntry.FirstSeenUtc } catch { $firstSeenUtc = $null }
            }
            if (-not $firstSeenUtc) {
                $firstSeenUtc = [DateTime]::UtcNow
                if (-not $localCache.ContainsKey($App.Id)) { $localCache[$App.Id] = @{} }
                $localCache[$App.Id][$App.AvailableVersion] = [PSCustomObject]@{ FirstSeenUtc = $firstSeenUtc.ToString("o") }
                try { $localCache | ConvertTo-Json -Depth 5 | Set-Content -Path $localCacheFile -Encoding UTF8 -Force }
                catch { Write-ToLog "Warning: Could not save local deferral cache: $_" "Yellow" }
            }
            $releaseDateUtc = if ($sharedDate -lt $firstSeenUtc) { $sharedDate } else { $firstSeenUtc }
            Write-ToLog "$($App.Name) : Found in shared cache." "Gray"
        }
        catch {
            $releaseDateUtc = $null
            Write-ToLog "$($App.Name) : Shared cache entry ignored: $_" "Yellow"
        }
    }
    # Step 3c: Cache Miss on both Shared & Local -> Query GitHub API
    if (-not $releaseDateUtc) {
        $token = if ($Config -and $Config.WAU_GitHubToken) { $Config.WAU_GitHubToken } elseif ($env:GITHUB_TOKEN) { $env:GITHUB_TOKEN } else { $null }

        try {
            $relInfo = Get-WingetPackageReleaseDate -Id $App.Id -Version $App.AvailableVersion -Token $token -ErrorAction Stop
            if ($relInfo -and $relInfo.ReleaseDateUtc) {
                $releaseDateUtc = $relInfo.ReleaseDateUtc

                # 1. Update Shared Cache atomically (if available)
                if ($sharedCacheAvailable) {
                    $tmpSharedFile = Join-Path $SharedCachePath "$safeId#$safeVersion.tmp_$([Guid]::NewGuid().ToString('N'))"
                    $sharedPayload = [PSCustomObject]@{
                        Id               = $App.Id
                        Version          = $App.AvailableVersion
                        ReleaseDateUtc   = $releaseDateUtc.ToString("o")
                        ReleaseDateLocal = $releaseDateUtc.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss")
                        Source           = $relInfo.Source
                        CreatedBy        = $env:COMPUTERNAME
                        CreatedAtUtc     = ([DateTime]::UtcNow).ToString("o")
                    } | ConvertTo-Json -Depth 3

                    try {
                        Set-Content -Path $tmpSharedFile -Value $sharedPayload -Encoding UTF8 -Force
                        Move-Item -Path $tmpSharedFile -Destination $sharedPkgFilePath -Force -ErrorAction Stop
                        Write-ToLog "$($App.Name) : Saved to shared cache." "Gray"
                    }
                    catch {
                        # Another client won the race or file locked - clean up tmp.
                        # Keep our own lookup result; the winner's file is untrusted.
                        Remove-Item -Path $tmpSharedFile -Force -ErrorAction SilentlyContinue
                    }
                }

                # 2. Update Local Cache
                if (-not $localCache.ContainsKey($App.Id)) {
                    $localCache[$App.Id] = @{}
                }
                $localCache[$App.Id][$App.AvailableVersion] = [PSCustomObject]@{
                    ReleaseDateUtc   = $releaseDateUtc.ToString("o")
                    ReleaseDateLocal = $releaseDateUtc.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss")
                    Source           = $relInfo.Source
                    CachedAtUtc      = ([DateTime]::UtcNow).ToString("o")
                }

                try {
                    $localCache | ConvertTo-Json -Depth 5 | Set-Content -Path $localCacheFile -Encoding UTF8 -Force
                }
                catch {
                    Write-ToLog "Warning: Could not save local deferral cache: $_" "Yellow"
                }
            }
        }
        catch {
            Write-ToLog "Warning: Could not determine release date for '$($App.Name)' ($($App.Id)): $_. Proceeding with update." "Yellow"
            return $false
        }
    }

    if (-not $releaseDateUtc) {
        Write-ToLog "Warning: Release date for '$($App.Name)' ($($App.Id)) could not be resolved. Proceeding with update." "Yellow"
        return $false
    }

    # Step 4: Evaluate deferral threshold
    $nowUtc = [DateTime]::UtcNow
    $ageDays = ($nowUtc - $releaseDateUtc).TotalDays

    $modNotice = if ($isPerAppMod) { " [per-app mod]" } else { "" }

    if ($ageDays -lt $deferralDays) {
        $remainingDays = [Math]::Round($deferralDays - $ageDays, 1)
        $deferUntil = $releaseDateUtc.AddDays($deferralDays).ToLocalTime().ToString("yyyy-MM-dd HH:mm")
        $releaseStr = $releaseDateUtc.ToLocalTime().ToString("yyyy-MM-dd HH:mm")
        if ($App) {
            $App | Add-Member NoteProperty DeferUntil $deferUntil -Force
            $App | Add-Member NoteProperty ReleaseDate $releaseStr -Force
            $App | Add-Member NoteProperty DeferralDays $deferralDays -Force
            $App | Add-Member NoteProperty DeferralRemainingDays $remainingDays -Force
        }
        Write-ToLog "$($App.Name) : Upgrade to v$($App.AvailableVersion) is deferred ($remainingDays days remaining, until $deferUntil). Released on $releaseStr ($([Math]::Round($ageDays, 1)) days ago, policy: $deferralDays days$modNotice)." "DarkYellow"
        return $true
    }
    else {
        Write-ToLog "$($App.Name) : Deferral period passed ($([Math]::Round($ageDays, 1)) days >= $deferralDays days$modNotice). Ready to upgrade to v$($App.AvailableVersion)." "Green"
        return $false
    }
}
