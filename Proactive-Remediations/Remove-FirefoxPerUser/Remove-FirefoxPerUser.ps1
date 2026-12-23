<#
.SYNOPSIS
    Remove Per-User Installs Of Firefox
.DESCRIPTION
    Intune Remediations remediation script. Closes the per-user copy of
    Firefox if it is running, then removes it from every user profile.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           23/12/2026
    Version:        1.0
#>

# ---- Settings ----
$App = 'AppData\Local\Mozilla Firefox\firefox.exe'   # per-user install, relative to each user profile

# ---- Script ----
# Close the per-user copy if it is running
Get-Process | Where-Object Path -like "C:\Users\*\$App" | Stop-Process -Force

# Remove it from every user profile
Get-Item "C:\Users\*\$App" -ErrorAction SilentlyContinue |
    ForEach-Object { Remove-Item $_.DirectoryName -Recurse -Force }
