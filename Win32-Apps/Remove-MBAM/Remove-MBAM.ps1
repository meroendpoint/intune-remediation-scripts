<#
.SYNOPSIS
    Remove Every Version Of MDOP MBAM
.DESCRIPTION
    Intune install script for a removal app. Stops the MBAM agent, uninstalls
    every installed version and clears orphaned Installed apps entries.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
$App     = 'MBAM|BitLocker Administration and Monitoring'   # installed apps to remove (name shown in Installed apps)
$Service = 'MBAMAgent'                                       # agent service to stop first

# ---- Script ----
$keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
$apps = Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object DisplayName -match $App
if (-not $apps) { exit 0 }

# Stop and disable the agent so it cannot restart during removal
Set-Service $Service -StartupType Disabled -ErrorAction SilentlyContinue
Stop-Service $Service -Force -ErrorAction SilentlyContinue

# Uninstall genuine installs, then clear any leftover entry
$installer = New-Object -ComObject WindowsInstaller.Installer
foreach ($a in $apps) {
    $guid = $a.PSChildName
    if ($installer.ProductState($guid) -eq 5) {
        $p = Start-Process msiexec -ArgumentList "/x $guid /qn /norestart /l*v `"$env:windir\Temp\MBAM_Uninstall_$guid.log`"" -Wait -PassThru
        if ($p.ExitCode -notin 0, 3010, 1605) { exit $p.ExitCode }
    }
    Remove-Item $a.PSPath -Recurse -Force -ErrorAction SilentlyContinue
}

# Fail if anything is left
if (Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object DisplayName -match $App) { exit 1 }
exit 0
