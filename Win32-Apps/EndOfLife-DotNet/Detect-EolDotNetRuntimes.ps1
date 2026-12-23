<#
.SYNOPSIS
    Detect End-of-Life .NET Runtimes
.DESCRIPTION
    Intune detection script for a removal app. Checks the registry and the
    dotnet\shared folders for end-of-life .NET runtimes.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           23/12/2026
    Version:        1.0
#>

# ---- Settings ----
$App         = '^Microsoft (\.NET( Core)? Runtime|ASP\.NET Core|Windows Desktop Runtime)'   # installed apps to check
$EolVersions = '(2\.1|3\.1|5\.0|6\.0|7\.0)\.\d+'   # end-of-life versions

# ---- Script ----
# Installed programs, 64-bit and 32-bit
$keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
$found = @(Get-ItemProperty $keys -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -match $App -and $_.DisplayName -match " $EolVersions" })

# The folders the scanner reads
$found += @(Get-Item "C:\Program Files*\dotnet\shared\*\*" -ErrorAction SilentlyContinue |
    Where-Object Name -match "^$EolVersions")

if ($found) { exit 1 }            # still there
Write-Output 'confirmed'; exit 0  # clean
