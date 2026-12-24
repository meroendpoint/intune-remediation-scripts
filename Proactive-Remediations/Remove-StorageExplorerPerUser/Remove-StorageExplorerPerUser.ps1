<#
.SYNOPSIS
    Remove Per-User Azure Storage Explorer
.DESCRIPTION
    Intune Remediations remediation script. Run as the logged-on user.
    Runs the app's own uninstaller, then clears the folder, the Installed
    apps entry and the Start menu shortcut.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
$App      = "$env:LOCALAPPDATA\Programs\Microsoft Azure Storage Explorer"   # per-user install folder
$Key      = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{746B270C-5E45-41AA-BB5E-E81793FBD404}_is1'   # Installed apps entry
$Shortcut = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Microsoft Azure Storage Explorer*.lnk"

# ---- Script ----
Stop-Process -Name StorageExplorer -Force -ErrorAction SilentlyContinue

# Run the app's own uninstaller if it is there
$unins = Get-Item "$App\unins*.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
if ($unins) { Start-Process $unins.FullName '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART' -Wait; Start-Sleep 15 }

# Remove the folder and check it has gone
Remove-Item $App -Recurse -Force -ErrorAction SilentlyContinue
if (Test-Path "$App\StorageExplorer.exe") { Write-Output 'Failed - exe still present'; exit 1 }

# Remove the Installed apps entry and the shortcut
Remove-Item $Key, $Shortcut -Recurse -Force -ErrorAction SilentlyContinue
Write-Output 'Removed'; exit 0
