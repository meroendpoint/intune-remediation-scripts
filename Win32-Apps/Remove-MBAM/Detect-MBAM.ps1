<#
.SYNOPSIS
    Detect MDOP MBAM
.DESCRIPTION
    Intune detection script for a removal app. Detected (clean) when no
    version of MBAM is left in Installed apps.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
$App = 'MBAM|BitLocker Administration and Monitoring'   # installed apps to check (name shown in Installed apps)

# ---- Script ----
$keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'

if (Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object DisplayName -match $App) { exit 1 }   # still there
Write-Output 'confirmed'; exit 0   # clean
