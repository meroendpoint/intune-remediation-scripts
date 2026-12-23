<#
.SYNOPSIS
    Replace Node.js With The Version In This Folder
.DESCRIPTION
    Intune install script. Removes every installed version of Node.js,
    then installs the MSI that sits next to this script.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           23/12/2026
    Version:        1.0
#>

# ---- Settings ----
$App       = '^Node\.js$'   # installed app to remove (name shown in Installed apps)
$Installer = '*.msi'        # installer in this folder (or a full name, e.g. node-v24.msi)

# ---- Script ----
Stop-Process -Name node -Force -ErrorAction SilentlyContinue

# Remove every installed version
$keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
Get-ItemProperty $keys -ErrorAction SilentlyContinue |
    Where-Object DisplayName -match $App |
    ForEach-Object { Start-Process msiexec -ArgumentList "/x $($_.PSChildName) /qn /norestart" -Wait }

# Install the MSI in this folder
$msi = Get-ChildItem $PSScriptRoot -Filter $Installer | Select-Object -First 1
exit (Start-Process msiexec -ArgumentList "/i `"$($msi.FullName)`" /qn /norestart" -Wait -PassThru).ExitCode
