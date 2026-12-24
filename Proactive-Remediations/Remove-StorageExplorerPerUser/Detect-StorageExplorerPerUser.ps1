<#
.SYNOPSIS
    Detect Old Per-User Azure Storage Explorer
.DESCRIPTION
    Intune Remediations detection script. Run as the logged-on user.
    Exits 1 when the per-user copy is older than the minimum version.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
$App        = "$env:LOCALAPPDATA\Programs\Microsoft Azure Storage Explorer"   # per-user install folder
$MinVersion = '1.46.0'   # anything older is removed

# ---- Script ----
# Read the installed version
$version = (Get-Item "$App\StorageExplorer.exe" -ErrorAction SilentlyContinue).VersionInfo.ProductVersion -replace '[^\d\.].*$'

if ($version -and [version]$version -lt [version]$MinVersion) { Write-Output "Old version found: $version"; exit 1 }   # run the remediation
Write-Output 'Clean'; exit 0
