<#
.SYNOPSIS
    Updates a single application using WinGet.

.DESCRIPTION
    Runs a scope-bound WinGet upgrade (explicitly approved migration: install),
    verifies the installed version in that scope, and reports the result.
    Machine upgrades whose installed type is offered only without a scope
    declaration are retried once with that installer type fixed instead.

.PARAMETER app
    PSCustomObject with Name, Id, Version, AvailableVersion properties.

.PARAMETER src
    The WinGet source to use (e.g. 'winget', 'msstore'). Defaults to 'winget'.
#>
Function Update-App ($app, $src = "winget") {
    # Every update is tied to its installed scope.
    if ($app.Scope -notin @('user', 'machine')) {
        Write-ToLog "Refusing update without verified scope: $($app.Id)" 'Red'
        return
    }
    $targetScope = $app.Scope
    $migration = $app.Scope -eq 'user' -and $app.TargetScope -eq 'machine'
    if ($migration) {
        if ($app.ScopeMigrationApproved -ne $true) {
            Write-ToLog "Scope migration not approved: $($app.Id)" 'Yellow'; return
        }
        if ((Get-WauInstallerSupport $app user $src) -ne 'Unavailable' -or
            (Get-WauInstallerSupport $app machine $src) -ne 'Supported') {
            Write-ToLog "Installer scope changed or could not be verified; migration cancelled: $($app.Id)" 'Yellow'; return
        }
        $targetScope = 'machine'
    }
    # An explicitly approved user-to-machine migration starts in the interactive
    # user session so Windows can display the installer's UAC consent dialog.
    if (($targetScope -eq 'machine') -ne $Script:IsSystem -and -not ($migration -and $app.ScopeMigrationApproved)) {
        Write-ToLog "Wrong execution context for $($app.Id) ($targetScope)" 'Red'; return
    }
    if ($targetScope -eq 'user' -and $app.UserSid -ne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) {
        Write-ToLog "Wrong user for $($app.Id)" 'Red'; return
    }
    if ([string]::IsNullOrWhiteSpace($src)) {
        $src = "winget"
    }
    else {
        $src = $src.Trim()
    }

    # Helper function to build winget command parameters
    function Get-WingetParams ($Command, $ModsArguments, $ScopelessInstallerType) {
        $params = @($Command, "--id", $app.Id, "-e", "--accept-package-agreements", "--accept-source-agreements", "-s", $src,
            '--version', $app.AvailableVersion, '--disable-interactivity')
        # Scope-less installers are selected by their fixed type instead of --scope.
        if ($ScopelessInstallerType) { $params += @('--installer-type', $ScopelessInstallerType) }
        else { $params += @('--scope', $targetScope) }
        if ($Command -eq 'upgrade' -and $app.Version -eq 'Unknown') { $params += '--include-unknown' }

        if ($ModsArguments) {
            $argArray = ConvertTo-WingetArgumentArray $ModsArguments
            return @{ Params = $params + $argArray + @('-h'); Log = "$Command (arguments): $ModsArguments" }
        }
        return @{ Params = $params + "-h"; Log = $Command }
    }

    # Load mods
    $ModsPreInstall, $ModsOverride, $ModsCustom, $ModsArguments, $ModsUpgrade, $ModsInstall, $ModsInstalled, $ModsNotInstalled = Test-Mods $app.Id

    # Custom installer switches can override ALLUSERS/scope behind WinGet's back.
    # Only those are refused here; script hooks (preinstall, upgrade, installed,
    # notinstalled) run around the scoped WinGet call exactly as before.
    if ($ModsOverride -or $ModsCustom) {
        Write-ToLog "Update skipped: override/custom installer switches require manual scope review ($($app.Id))." 'Yellow'; return
    }
    if ($ModsArguments) {
        $arguments = @(ConvertTo-WingetArgumentArray $ModsArguments)
        # Allow only known non-scope-changing options, with one value where needed.
        $valid = $true
        for ($i=0; $i -lt $arguments.Count; $i++) {
            if ($arguments[$i] -eq '--skip-dependencies') { continue }
            if ($arguments[$i] -in @('--locale', '--architecture', '-a')) {
                $i++
                if ($i -ge $arguments.Count -or $arguments[$i] -notmatch '^[A-Za-z0-9-]+$') { $valid = $false; break }
            }
            else { $valid = $false; break }
        }
        if (-not $valid) {
            Write-ToLog "Update skipped: mod would override the verified update plan ($($app.Id))." 'Yellow'; return
        }
    }

    # Get release notes for notification button
    $ReleaseNoteURL = Get-AppInfo $app.Id $src
    $Button1Text = if ($ReleaseNoteURL) { $NotifLocale.local.outputs.output[10].message } else { $null }

    # Send "updating" notification
    Write-ToLog "Updating $($app.Name) from $($app.Version) to $($app.AvailableVersion)..." "Cyan"
    Start-NotifTask -Title ($NotifLocale.local.outputs.output[2].title -f $app.Name) `
        -Message ($NotifLocale.local.outputs.output[2].message -f $app.Version, $app.AvailableVersion) `
        -MessageType "info" -Balise $app.Name -Button1Action $ReleaseNoteURL -Button1Text $Button1Text

    Write-ToLog "##########   WINGET UPGRADE: $($app.Id)   ##########" "Gray"

    # Pre-install mod
    if ($ModsPreInstall) {
        Write-ToLog "Running pre-install mod for $($app.Id)..." "DarkYellow"
        if ((& $ModsPreInstall) -eq $false) {
            Write-ToLog "Pre-install requested skip" "Yellow"
            return
        }
    }

    # Only explicit migration consent permits an install instead of an upgrade.
    $command = if ($migration) { 'install' } else { 'upgrade' }
    $cmd = Get-WingetParams $command $ModsArguments
    Write-ToLog "-> $($cmd.Log)"
    $wingetArgs = $cmd.Params
    & $Winget @wingetArgs | Where-Object { $_ -notlike "   *" } | Tee-Object -file $LogFile -Append
    $updateExitCode = $LASTEXITCODE

    # Narrow exception to the scope binding: WinGet ignores installers without a
    # scope declaration once --scope is passed. If that leaves no installer at all
    # (NO_APPLICABLE_INSTALLER 0x8A150010) or only another install technology
    # (with --version WinGet reports UPDATE_NOT_APPLICABLE 0x8A15002B, otherwise
    # 0x8A15008E), nothing was installed: retry a machine upgrade once with the
    # scope-less EXE or MSI type fixed instead of --scope.
    # The result is still verified in the machine scope below.
    if ($command -eq 'upgrade' -and $targetScope -eq 'machine' -and $updateExitCode -in @(-1978335216, -1978335189, -1978335090)) {
        $scopelessType = Get-WauScopelessInstallerType -App $app -Source $src
        if ($scopelessType) {
            Write-ToLog "Installer '$scopelessType' declares no scope; retrying machine upgrade with --installer-type $scopelessType" 'Yellow'
            $cmd = Get-WingetParams $command $ModsArguments $scopelessType
            Write-ToLog "-> $($cmd.Log)"
            $wingetArgs = $cmd.Params
            & $Winget @wingetArgs | Where-Object { $_ -notlike "   *" } | Tee-Object -file $LogFile -Append
            $updateExitCode = $LASTEXITCODE
        }
    }

    # Upgrade mod (also used for *-install.ps1, see Test-Mods)
    if ($ModsUpgrade) {
        Write-ToLog "Running upgrade mod..." "DarkYellow"
        & $ModsUpgrade
    }

    # An upgrade mod may finish the update itself, so then trust the scoped version check.
    $ConfirmInstall = ($updateExitCode -eq 0 -or $ModsUpgrade) -and (Confirm-Installation $app.Id $app.AvailableVersion $src -Scope $targetScope)

    # Otherwise a failed upgrade stays failed. Never retry as an unscoped/forced install.

    # Post-install mods
    if ($ConfirmInstall -and $ModsInstalled) {
        Write-ToLog "Running post-install mod..." "DarkYellow"
        & $ModsInstalled
    }
    elseif (-not $ConfirmInstall -and $ModsNotInstalled) {
        Write-ToLog "Running failure mod..." "DarkYellow"
        & $ModsNotInstalled
    }

    Write-ToLog "##########   FINISHED: $($app.Id)   ##########" "Gray"

    # Result notification
    if ($ConfirmInstall) {
        Write-ToLog "$($app.Name) updated to $($app.AvailableVersion)!" "Green"
        if ($migration) {
            Write-ToLog "Machine installation confirmed. Original user installation was retained: $($app.Id)" "Yellow"
        }
        Start-NotifTask -Title ($NotifLocale.local.outputs.output[3].title -f $app.Name) `
            -Message ($NotifLocale.local.outputs.output[3].message -f $app.AvailableVersion) `
            -MessageType "success" -Balise $app.Name -Button1Action $ReleaseNoteURL -Button1Text $Button1Text
        $Script:InstallOK += 1
    }
    else {
        Write-ToLog "$($app.Name) update failed." "Red"
        Start-NotifTask -Title ($NotifLocale.local.outputs.output[4].title -f $app.Name) `
            -Message $NotifLocale.local.outputs.output[4].message `
            -MessageType "error" -Balise $app.Name -Button1Action $ReleaseNoteURL -Button1Text $Button1Text
    }
}


