<#
.SYNOPSIS
    Detect Per-User Installs Of Zoom And Firefox
.DESCRIPTION
    Intune Remediations detection script. Looks in every user profile for
    apps installed per-user. Exits 1 when any are found.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           23/12/2026
    Version:        1.0
#>

# ---- Settings ----
$Apps = 'AppData\Roaming\Zoom\bin\Zoom.exe',           # per-user installs, relative to each user profile
        'AppData\Local\Mozilla Firefox\firefox.exe'

# ---- Script ----
# Look in every user profile
$found = foreach ($exe in $Apps) { Get-Item "C:\Users\*\$exe" -ErrorAction SilentlyContinue }

if ($found) { Write-Output ($found.FullName -join '; '); exit 1 }   # run the remediation
Write-Output 'Clean'; exit 0
