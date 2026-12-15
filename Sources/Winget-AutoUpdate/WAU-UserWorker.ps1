#Requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory=$true)][ValidatePattern('^[a-f0-9]{32}$')][string]$RequestId)

$Script:WorkingDir = $PSScriptRoot
Get-ChildItem "$PSScriptRoot\functions" -Filter '*.ps1' -File | ForEach-Object { . $_.FullName }
$Script:IsSystem = [Security.Principal.WindowsIdentity]::GetCurrent().IsSystem
if ($Script:IsSystem) { throw 'The user worker must not run as SYSTEM.' }
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$directory = Join-Path $PSScriptRoot "config\scope-requests\$RequestId"
$request = Get-Content (Join-Path $directory 'request.json') -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
if ($request.UserSid -ne $sid -or $request.RequestId -ne $RequestId) { throw 'Request belongs to another user or run.' }
$logDirectory = Join-Path $env:LOCALAPPDATA 'Winget-AutoUpdate\Logs'
New-Item -ItemType Directory -Path $logDirectory -Force | Out-Null
$LogFile = Join-Path $logDirectory "scope-$RequestId.log"
New-Item -ItemType File -Path $LogFile -Force | Out-Null
$response = [pscustomobject]@{ RequestId=$RequestId; UserSid=$sid; Success=$false; Apps=@(); Error='' }
try {
    $Script:Winget = Get-WingetCmd
    if (-not $Script:Winget) { throw 'WinGet was not found in the user context.' }
    $Script:WAUConfig = Get-WAUConfig
    $Script:WingetSourceCustom = $request.Source
    if ($request.Operation -eq 'Update') { $null = Get-NotifLocale }
    $response.Apps = @(Invoke-WauUserRequest -Request $request)
    $response.Success = $true
}
catch { $response.Error = $_.Exception.Message; Write-ToLog $response.Error 'Red' }
Write-WauAtomicJson (Join-Path $directory 'response\result.json') $response
if (-not $response.Success) { exit 1 }
