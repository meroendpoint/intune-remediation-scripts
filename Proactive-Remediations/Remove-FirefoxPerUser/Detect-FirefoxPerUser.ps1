<#
.SYNOPSIS
    Detect Per-User Installs Of Firefox
.DESCRIPTION
    Intune Remediations detection script. Looks in every user profile for
    a per-user install of Firefox. Exits 1 when one is found.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           23/12/2026
    Version:        1.0
#>

# ---- Settings ----
$App = 'AppData\Local\Mozilla Firefox\firefox.exe'   # per-user install, relative to each user profile

# ---- Script ----
# Look in every user profile
$found = Get-Item "C:\Users\*\$App" -ErrorAction SilentlyContinue

if ($found) { Write-Output ($found.FullName -join '; '); exit 1 }   # run the remediation
Write-Output 'Clean'; exit 0
