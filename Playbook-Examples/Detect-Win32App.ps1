<#
.SYNOPSIS
    Detect Win32 App
.DESCRIPTION
    Custom detection rule for a Win32 app.
    Detected     = exit 0 AND something written to STDOUT
    Not detected = any other result
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
$Exe     = "$env:ProgramFiles\Kestrel\Viewer\KestrelViewer.exe"  # file to check
$Minimum = [version]'8.4.2.0'                 # first fixed version

# ---- Script ----
if (-not (Test-Path -LiteralPath $Exe)) { exit 1 }

# FileVersionRaw is a real version object. FileVersion is only text.
$found = (Get-Item -LiteralPath $Exe).VersionInfo.FileVersionRaw
if ($found -ge $Minimum) {
    Write-Output "Detected $found"
    exit 0
}
exit 1
