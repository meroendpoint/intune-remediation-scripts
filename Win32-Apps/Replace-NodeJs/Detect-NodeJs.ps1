<#
.SYNOPSIS
    Detect Node.js At Or Above A Minimum Version
.DESCRIPTION
    Intune detection script. Detected when Node.js is installed and every
    installed copy is equal to or greater than the minimum version.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           23/12/2026
    Version:        1.0
#>

# ---- Settings ----
$App        = '^Node\.js$'   # installed app to check (name shown in Installed apps)
$MinVersion = '24.0.0'       # detected when equal to or greater than this

# ---- Script ----
# Find the lowest installed version
$keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
$lowest = Get-ItemProperty $keys -ErrorAction SilentlyContinue |
    Where-Object DisplayName -match $App |
    ForEach-Object { [version]$_.DisplayVersion } |
    Sort-Object | Select-Object -First 1

if ($lowest -ge [version]$MinVersion) { Write-Output "Detected $lowest"; exit 0 }
exit 1
