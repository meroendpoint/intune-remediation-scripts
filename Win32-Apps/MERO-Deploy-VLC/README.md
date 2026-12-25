# MERO Deploy - VLC media player

A simple alternative to PSAppDeployToolkit, written in plain PowerShell. One script installs or uninstalls VLC media player through Microsoft Intune.

Full guide: [meroendpoint.com/mero-deploy](https://meroendpoint.com/mero-deploy)

## What it does

- Installs and uninstalls from one script (`-Mode Uninstall` to remove)
- Shows the user a warning window with your logo, a countdown and a Continue now button, then closes the app
- Lets the user defer up to 3 times. A deferral exits with code 1602, so Intune tries again later
- Runs an EXE or MSI installer from the `Files` folder
- Checks the result in Add or Remove Programs, so a failed install reports as failed
- Passes reboot codes 3010 and 1641 back to Intune
- Writes a log to `C:\Windows\Logs\Software`

It uses only standard PowerShell commands, so there is no toolkit to ship and nothing new to learn.

## Files

| File | What it is |
| --- | --- |
| `MERO-Deploy-VLC.ps1` | The script |
| `Logo.png` | Sample logo for the warning window. Replace it with your own |

## How to use it

1. Download both files into a folder.
2. Create a folder called `Files` beside the script and put the VLC installer in it.
3. Replace `Logo.png` with your own logo. A wide logo works best, and it should suit a white window.
4. Wrap the folder as a Win32 app with the Microsoft Win32 Content Prep Tool.

| Intune setting | Value |
| --- | --- |
| Install command | `powershell.exe -ExecutionPolicy Bypass -File MERO-Deploy-VLC.ps1` |
| Uninstall command | `powershell.exe -ExecutionPolicy Bypass -File MERO-Deploy-VLC.ps1 -Mode Uninstall` |
| Install behaviour | System |
| Detection rule | File version of `C:\Program Files\VideoLAN\VLC\vlc.exe`, equal to or greater than the version you deploy |

## Use it for another app

Copy the script and change the Settings block at the top. Nothing below it needs to change.

| Setting | What it is |
| --- | --- |
| `$AppName` | The name as shown in Add or Remove Programs |
| `$Installer` | The installer file name. A wildcard is fine |
| `$InstallArgs`, `$UninstallArgs` | The silent switches |
| `$CloseApps` | Process names to close first |
| `$WarnSeconds` | How long the warning shows. 0 for no warning |
| `$MaxDefers` | How many times a user can defer. 0 for no Defer button |
| `$Logo`, `$WindowTitle` | The logo file and the title of the warning window |

## Before you roll it out

This script is new. Run the install and the uninstall on a test device before a wider rollout.
