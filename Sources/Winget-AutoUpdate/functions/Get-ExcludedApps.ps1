<#
.SYNOPSIS
    Retrieves the list of excluded (blacklisted) applications.

.DESCRIPTION
    Returns application IDs to exclude from automatic updates.
    Supports multi-tier "Mix & Match":
      - Machine tiers (all apps): GPO and the admin file in the WAU folder.
      - User tiers (user-scoped apps only): the shared ProgramData file, which
        standard users can write, and the profile file(s) of the user who owns
        the app (resolved from App.UserSid). A user's list never affects
        machine-scoped apps or apps of other users.
    Falls back to default_excluded_apps.txt only if no custom exclusions apply.

.PARAMETER App
    Optional app object (Scope, UserSid). Without it, or for machine-scoped
    apps, only the machine tiers apply.

.OUTPUTS
    Array of application IDs to exclude.
#>
function Get-ExcludedApps {
    param($App)

    $AppIDs = New-Object System.Collections.Generic.List[string]
    $hasCustomExclusions = $false

    # Helper scriptblock to read and clean text files (ignores empty lines and '#' comments)
    # Users can write the ProgramData and profile lists; SYSTEM reads them for
    # every user app, so an oversized file must not stall the run.
    $GetValidFileEntries = {
        param([string]$FilePath, [long]$MaxBytes = 0)
        if (Test-Path -LiteralPath $FilePath -PathType Leaf) {
            if ($MaxBytes -and (Get-Item -LiteralPath $FilePath -Force).Length -gt $MaxBytes) {
                Write-ToLog "-> Ignored list larger than $MaxBytes bytes: $FilePath" 'Yellow'
                return
            }
            Get-Content -LiteralPath $FilePath -ErrorAction SilentlyContinue |
                ForEach-Object { $_.Trim() } |
                Where-Object { $_ -and -not $_.StartsWith("#") }
        }
    }

    # File tiers to read, in order: path + log label
    $files = New-Object System.Collections.Generic.List[object]

    # 1. GPO Policy (Machine-level via Group Policy / Intune)
    $GPOPath = "HKLM:\SOFTWARE\Policies\Romanitho\Winget-AutoUpdate\BlackList"
    if (Test-Path $GPOPath) {
        $gpoProps = (Get-Item $GPOPath).Property
        if ($gpoProps) {
            Write-ToLog "-> Excluded apps from GPO detected"
            foreach ($prop in $gpoProps) {
                $id = (Get-ItemPropertyValue $GPOPath -Name $prop -ErrorAction SilentlyContinue)
                if ($id) {
                    $trimmedId = $id.ToString().Trim()
                    if ($trimmedId -and -not $trimmedId.StartsWith("#")) {
                        Write-ToLog "Exclude app (GPO): $trimmedId"
                        $AppIDs.Add($trimmedId)
                        $hasCustomExclusions = $true
                    }
                }
            }
        }
    }

    # 2. Machine Admin File (Program Files / WorkingDir)
    $files.Add(@([System.IO.Path]::Combine($WorkingDir, 'excluded_apps.txt'), 'machine admin', 0))

    # 3./4. User tiers: only for user-scoped apps, and only that user's own profile.
    if ($App -and $App.Scope -eq 'user') {
        # 3. Machine Shared User File (ProgramData - writable by standard users)
        if ($env:ProgramData) {
            $files.Add(@([System.IO.Path]::Combine($env:ProgramData, 'Winget-AutoUpdate', 'excluded_apps.txt'), 'shared user', 64KB))
        }

        # 4. Profile of the app's owner (%LocalAppData%\Winget-AutoUpdate\excluded_apps.txt or %USERPROFILE%\excluded_apps.txt)
        $profileDir = $null
        $localAppData = $null
        if (-not $Script:IsSystem) {
            $currentSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            if ($App.UserSid -and $App.UserSid -ne $currentSid) {
                Write-ToLog "Profile exclusions skipped: $($App.Id) belongs to another user" 'Yellow'
            }
            else {
                $profileDir = $env:USERPROFILE
                $localAppData = $env:LocalAppData
            }
        }
        elseif ($App.UserSid -match '^S-1-(?:5-21|12-1)-\d+-\d+-\d+-\d+$') {
            $profileKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$($App.UserSid)"
            $profileDir = (Get-ItemProperty -LiteralPath $profileKey -Name ProfileImagePath -ErrorAction SilentlyContinue).ProfileImagePath
            if ($profileDir) { $localAppData = [System.IO.Path]::Combine($profileDir, 'AppData', 'Local') }
        }
        if ($localAppData) { $files.Add(@([System.IO.Path]::Combine($localAppData, 'Winget-AutoUpdate', 'excluded_apps.txt'), 'user profile', 64KB)) }
        if ($profileDir) { $files.Add(@([System.IO.Path]::Combine($profileDir, 'excluded_apps.txt'), 'user profile', 64KB)) }
    }

    foreach ($file in $files) {
        $entries = & $GetValidFileEntries $file[0] $file[2]
        if ($entries) {
            Write-ToLog "-> Successfully loaded $($file[1]) excluded apps list: $($file[0])"
            foreach ($entry in $entries) {
                $AppIDs.Add($entry)
                $hasCustomExclusions = $true
            }
        }
    }

    # 5. Default fallback if no custom exclusions apply to this app
    $DefaultFile = [System.IO.Path]::Combine($WorkingDir, 'config', 'default_excluded_apps.txt')
    if (-not $hasCustomExclusions -and (Test-Path $DefaultFile)) {
        Write-ToLog "-> No custom exclusions found. Loading default excluded apps list: $DefaultFile"
        $defaultEntries = & $GetValidFileEntries $DefaultFile
        if ($defaultEntries) {
            foreach ($entry in $defaultEntries) {
                $AppIDs.Add($entry)
            }
        }
    }

    return @($AppIDs | Select-Object -Unique)
}
