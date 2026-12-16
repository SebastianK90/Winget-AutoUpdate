<#
.SYNOPSIS
    Ensures all WinGet prerequisites are installed and up-to-date.

.DESCRIPTION
    Checks and installs the following prerequisites for WinGet:
    - Microsoft Visual C++ 2015-2022 Redistributable
    - Microsoft.VCLibs.140.00.UWPDesktop (UWP dependency)
    - Microsoft.UI.Xaml.2.8 (UI framework dependency)
    - WinGet CLI (App Installer) itself

.EXAMPLE
    Install-Prerequisites

.NOTES
    Must run with administrative privileges.
    Downloads installers from Microsoft's official sources.
    Falls back to Store update if WinGet installation fails.
#>
# SYSTEM's TEMP is C:\Windows\Temp, where standard users can create files and
# replace a download before it runs. Downloads go to a fresh, unguessable folder
# that only SYSTEM and Administrators can access.
function New-WauPrivateDirectory {
    $path = Join-Path $env:TEMP ('WAU_' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $path -ErrorAction Stop | Out-Null
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            [Security.Principal.SecurityIdentifier]::new($sid), 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow'))
    }
    Set-Acl -LiteralPath $path -AclObject $acl -ErrorAction Stop
    return $path
}

# Only run an executable that carries a valid Microsoft Authenticode signature.
function Assert-WauMicrosoftSignature ([string]$Path) {
    $signature = Get-AuthenticodeSignature -FilePath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') {
        throw "Invalid or non-Microsoft signature on $Path ($($signature.Status))"
    }
}

function Install-Prerequisites {

    $downloadDir = $null
    try {

        Write-ToLog "Checking prerequisites..." "Yellow"
        $downloadDir = New-WauPrivateDirectory

        Write-ToLog "Checking prerequisites..." "Yellow"

        $MinVersion = [version]"14.50.0.0"

        # Determine OS architecture, not just the current PowerShell process architecture
        $processorArch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }

        if ($processorArch -eq "ARM64") {
            $osArch = "arm64"
        }
        elseif ($processorArch -like "*64*") {
            $osArch = "x64"
        }
        else {
            $osArch = "x86"
        }

        $regPath = "HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\$osArch"
        $needsInstall = $true

        if (Test-Path $regPath) {
            $v = Get-ItemProperty $regPath
            if ($v.Installed -eq 1 -and
                $null -ne $v.Major -and
                $null -ne $v.Minor -and
                $null -ne $v.Bld   -and
                $null -ne $v.Rbld) {
                try {
                    $ver = [version]"$($v.Major).$($v.Minor).$($v.Bld).$($v.Rbld)"
                    if ($ver -ge $MinVersion) {
                        Write-ToLog "VC++ $osArch already installed ($ver)" "Green"
                        $needsInstall = $false
                    }
                }
                catch {
                    Write-ToLog "VC++ $osArch registry version information is invalid. Forcing reinstall." "Yellow"
                }
            }
        }

        if ($needsInstall) {
            try {
                Write-ToLog "Installing VC++ Redistributable ($osArch)..."
                $VCRedistUrl = "https://aka.ms/vc14/VC_redist.$osArch.exe"
                $installer = "$downloadDir\VC_redist.$osArch.exe"

                Invoke-WebRequest $VCRedistUrl -OutFile $installer -UseBasicParsing
                Assert-WauMicrosoftSignature $installer
                Start-Process -FilePath $installer -ArgumentList "/quiet /norestart" -Wait
                Write-ToLog "VC++ $osArch installed successfully." "Green"
            }
            catch {
                Write-ToLog "Failed to install VC++ $osArch" "Red"
                throw
            }
            finally {
                Remove-Item $installer -ErrorAction SilentlyContinue
            }
        }



        # === Check Microsoft.VCLibs.140.00.UWPDesktop ===
        if (!(Get-AppxPackage -Name 'Microsoft.VCLibs.140.00.UWPDesktop' -AllUsers)) {
            try {
                Write-ToLog "Microsoft.VCLibs.140.00.UWPDesktop is not installed" "Red"

                # Download VCLibs package
                $VCLibsUrl = "https://aka.ms/Microsoft.VCLibs.$osArch.14.00.Desktop.appx"
                $VCLibsFile = "$downloadDir\Microsoft.VCLibs.$osArch.14.00.Desktop.appx"
                Write-ToLog "-> Downloading Microsoft.VCLibs.140.00.UWPDesktop..."
                Invoke-WebRequest -Uri $VCLibsUrl -OutFile $VCLibsFile -UseBasicParsing

                # Install package
                Write-ToLog "-> Installing Microsoft.VCLibs.140.00.UWPDesktop..."
                Add-AppxProvisionedPackage -Online -PackagePath $VCLibsFile -SkipLicense | Out-Null
                Write-ToLog "-> Microsoft.VCLibs.140.00.UWPDesktop installed successfully." "Green"
            }
            catch {
                Write-ToLog "-> Failed to install Microsoft.VCLibs.140.00.UWPDesktop..." "Red"
            }
            finally {
                Remove-Item -Path $VCLibsFile -Force
            }
        }

        # === Check Microsoft.UI.Xaml.2.8 ===
        if (!(Get-AppxPackage -Name 'Microsoft.UI.Xaml.2.8' -AllUsers)) {
            try {
                Write-ToLog "Microsoft.UI.Xaml.2.8 is not installed" "Red"

                # Download UI.Xaml package
                $UIXamlUrl = "https://github.com/microsoft/microsoft-ui-xaml/releases/download/v2.8.6/Microsoft.UI.Xaml.2.8.$osArch.appx"
                $UIXamlFile = "$downloadDir\Microsoft.UI.Xaml.2.8.$osArch.appx"
                Write-ToLog "-> Downloading Microsoft.UI.Xaml.2.8..."
                Invoke-WebRequest -Uri $UIXamlUrl -OutFile $UIXamlFile -UseBasicParsing

                # Install package
                Write-ToLog "-> Installing Microsoft.UI.Xaml.2.8..."
                Add-AppxProvisionedPackage -Online -PackagePath $UIXamlFile -SkipLicense | Out-Null
                Write-ToLog "-> Microsoft.UI.Xaml.2.8 installed successfully." "Green"
            }
            catch {
                Write-ToLog "-> Failed to install Microsoft.UI.Xaml.2.8..." "Red"
            }
            finally {
                Remove-Item -Path $UIXamlFile -Force
            }
        }

        # === Check WinGet CLI ===
        try {
            # Get currently installed WinGet version
            $WingetInfo = (Get-Item "$env:ProgramFiles\WindowsApps\Microsoft.DesktopAppInstaller_*_8wekyb3d8bbwe\winget.exe").VersionInfo | Sort-Object -Property FileVersionRaw
            $WingetCmd = $WingetInfo[-1].FileName
            $WingetInstalledVersion = (& $WingetCmd -v).Trim().TrimStart("v")
        }
        catch {
            Write-ToLog "WinGet is not installed" "Red"
            $WinGetInstalledVersion = "0.0.0"
        }

        # Only replace WinGet when it is missing or older than the minimum WAU needs.
        # Newer releases reach devices through the Store/App Installer servicing;
        # checking GitHub on every run of every client hits API limits behind NAT.
        $WinGetMinimumVersion = "1.11.430"
        if ((Compare-SemVer -Version1 $WinGetInstalledVersion -Version2 $WinGetMinimumVersion) -ge 0) {
            $WinGetAvailableVersion = $WinGetInstalledVersion
        }
        else {
            try {
                # Get latest WinGet version from GitHub
                $WinGetReleaseApiUrl = 'https://api.github.com/repos/microsoft/winget-cli/releases/latest'
                $WinGetAvailableVersion = ((Invoke-WebRequest $WinGetReleaseApiUrl -UseBasicParsing | ConvertFrom-Json)[0].tag_name).TrimStart("v")
            }
            catch {
                # Fallback to the minimum version if the API fails
                $WinGetAvailableVersion = $WinGetMinimumVersion
            }
        }

        Write-ToLog "WinGet installed version: $WinGetInstalledVersion | WinGet available version: $WinGetAvailableVersion"

        # Install WinGet if outdated
        if ((Compare-SemVer -Version1 $WinGetInstalledVersion -Version2 $WinGetAvailableVersion) -lt 0) {
            try {
                # Download WinGet MSIXBundle
                Write-ToLog "-> Downloading WinGet MSIXBundle for App Installer..."
                $WinGetURL = "https://github.com/microsoft/winget-cli/releases/download/v$WinGetAvailableVersion/Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle"
                $WingetInstaller = "$downloadDir\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle"
                Invoke-WebRequest -Uri $WinGetURL -OutFile $WingetInstaller -UseBasicParsing

                # Download the framework packages this release depends on (e.g. Microsoft.WindowsAppRuntime.1.8).
                # Without them the package is provisioned anyway, but App Installer is broken for every
                # interactive user ("winget.exe: The system cannot access the file") while SYSTEM still works.
                Write-ToLog "-> Downloading WinGet dependencies..."
                $DepsURL = "https://github.com/microsoft/winget-cli/releases/download/v$WinGetAvailableVersion/DesktopAppInstaller_Dependencies.zip"
                $DepsZip = "$downloadDir\DesktopAppInstaller_Dependencies.zip"
                $DepsDir = "$downloadDir\DesktopAppInstaller_Dependencies"
                Remove-Item -Path $DepsDir -Recurse -Force -ErrorAction SilentlyContinue
                Invoke-WebRequest -Uri $DepsURL -OutFile $DepsZip -UseBasicParsing
                Expand-Archive -Path $DepsZip -DestinationPath $DepsDir -Force
                $DepsFiles = @(Get-ChildItem -Path (Join-Path $DepsDir $osArch) -File -Include *.appx, *.msix -Recurse -ErrorAction SilentlyContinue | ForEach-Object FullName)
                foreach ($dep in $DepsFiles) {
                    if ((Get-AuthenticodeSignature -FilePath $dep).Status -ne 'Valid') { throw "Invalid signature on WinGet dependency: $dep" }
                }
                if (-not $DepsFiles) { throw "No WinGet dependencies found for $osArch in $DepsURL" }

                # Install WinGet together with its dependencies
                Write-ToLog "-> Installing WinGet MSIXBundle for App Installer..."
                Add-AppxProvisionedPackage -Online -PackagePath $WingetInstaller -DependencyPackagePath $DepsFiles -SkipLicense | Out-Null
                Write-ToLog "-> WinGet MSIXBundle (v$WinGetAvailableVersion) for App Installer installed successfully!" "green"

                # Reset WinGet sources after installation
                $WingetInfo = (Get-Item "$env:ProgramFiles\WindowsApps\Microsoft.DesktopAppInstaller_*_8wekyb3d8bbwe\winget.exe").VersionInfo | Sort-Object -Property FileVersionRaw
                $WingetCmd = $WingetInfo[-1].FileName
                & $WingetCmd source reset --force
                Write-ToLog "-> WinGet sources reset." "green"
            }
            catch {
                Write-ToLog "-> Failed to install WinGet MSIXBundle for App Installer..." "red"
                # Try to update via Microsoft Store as fallback
                Update-StoreApps
            }

            # Cleanup installer
            Remove-Item -Path $WingetInstaller, $DepsZip -Force -ErrorAction SilentlyContinue
            Remove-Item -Path $DepsDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        else {
            Write-ToLog "-> WinGet is up to date." "Green"
        }

        Write-ToLog "Prerequisites checked. OK" "Green"

    }
    catch {
        Write-ToLog "Prerequisites check failed" "Red"
    }
    finally {
        if ($downloadDir) { Remove-Item -LiteralPath $downloadDir -Recurse -Force -ErrorAction SilentlyContinue }
    }

}
