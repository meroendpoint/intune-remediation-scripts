<#
.SYNOPSIS
    Remove End-of-Life .NET Runtime Folders
.DESCRIPTION
    Runs after the uninstall. Removes any end-of-life version folders
    left under dotnet\shared, which the scanner still reads.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           23/12/2026
    Version:        1.0
#>

# ---- Settings ----
$EolVersions = '(2\.1|3\.1|5\.0|6\.0|7\.0)\.\d+'   # end-of-life versions

# ---- Script ----
# Remove the version folders the scanner reads
Get-Item "C:\Program Files*\dotnet\shared\*\*" -ErrorAction SilentlyContinue |
    Where-Object Name -match "^$EolVersions" |
    Remove-Item -Recurse -Force
