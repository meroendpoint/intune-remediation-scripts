<#
.SYNOPSIS
    Remove Per-User Installs Of Zoom And Firefox
.DESCRIPTION
    Intune Remediations remediation script. Closes the per-user copy if it
    is running, then removes its program folder from every user profile.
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
# Close and remove the copy in every user profile
foreach ($exe in $Apps) {
    Get-Process | Where-Object Path -like "C:\Users\*\$exe" | Stop-Process -Force
    Get-Item "C:\Users\*\$exe" -ErrorAction SilentlyContinue |
        ForEach-Object { Remove-Item $_.DirectoryName -Recurse -Force }
}
