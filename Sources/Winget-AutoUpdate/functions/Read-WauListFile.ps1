<#
.SYNOPSIS
    Reads an app list file: trimmed lines without blanks and '#' comments.

.PARAMETER MaxBytes
    When set, a file longer than this is ignored (nothing returned). Users can
    write some lists that SYSTEM reads, so the cap is applied while reading
    instead of checking the size first: the file can change in between.
#>
function Read-WauListFile {
    param([Parameter(Mandatory = $true)][string]$Path, [long]$MaxBytes = 0)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $text = $null
    try {
        if ($MaxBytes) {
            $stream = [System.IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
            try {
                $buffer = New-Object byte[] ($MaxBytes + 1)
                $read = 0
                while ($read -le $MaxBytes) {
                    $n = $stream.Read($buffer, $read, $buffer.Length - $read)
                    if ($n -le 0) { break }
                    $read += $n
                }
            }
            finally { $stream.Dispose() }
            if ($read -gt $MaxBytes) {
                Write-ToLog "-> Ignored list larger than $MaxBytes bytes: $Path" 'Yellow'
                return
            }
            $reader = New-Object System.IO.StreamReader((New-Object System.IO.MemoryStream($buffer, 0, $read)), $true)
            try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
        }
        else {
            $text = [System.IO.File]::ReadAllText($Path)
        }
    }
    catch { return }
    $text -split "\r?\n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and -not $_.StartsWith('#') }
}
