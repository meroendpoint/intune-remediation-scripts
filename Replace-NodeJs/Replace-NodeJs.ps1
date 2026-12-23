<#
.SYNOPSIS
    Replace Node.js With The Version In This Folder
.DESCRIPTION
    Removes every installed version of Node.js, then installs the MSI
    that sits next to this script.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           23/12/2026
    Version:        1.0
#>

$Remove  = '^Node\.js$'   # installed app to remove (name shown in Installed apps)
$Install = '*.msi'        # installer in this folder (or a full name, e.g. node-v24.msi)

Stop-Process -Name node -Force -ErrorAction SilentlyContinue

# Remove every installed version
$keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
Get-ItemProperty $keys -ErrorAction SilentlyContinue |
    Where-Object DisplayName -match $Remove |
    ForEach-Object { Start-Process msiexec -ArgumentList "/x $($_.PSChildName) /qn /norestart" -Wait }

# Install the MSI in this folder
$msi = Get-ChildItem $PSScriptRoot -Filter $Install | Select-Object -First 1
exit (Start-Process msiexec -ArgumentList "/i `"$($msi.FullName)`" /qn /norestart" -Wait -PassThru).ExitCode
