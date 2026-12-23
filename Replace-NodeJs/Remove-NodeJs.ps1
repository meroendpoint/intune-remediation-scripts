<#
.SYNOPSIS
    Remove Every Version Of Node.js
.DESCRIPTION
    Intune uninstall script. Closes Node.js and removes every installed
    version silently.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           23/12/2026
    Version:        1.0
#>

$Remove = '^Node\.js$'   # installed app to remove (name shown in Installed apps)

Stop-Process -Name node -Force -ErrorAction SilentlyContinue

$keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
Get-ItemProperty $keys -ErrorAction SilentlyContinue |
    Where-Object DisplayName -match $Remove |
    ForEach-Object { Start-Process msiexec -ArgumentList "/x $($_.PSChildName) /qn /norestart" -Wait }
