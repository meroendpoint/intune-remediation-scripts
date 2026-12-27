# MERO Deploy - VLC media player

A simple alternative to PSAppDeployToolkit, written in plain PowerShell. One script installs or uninstalls VLC media player through Microsoft Intune.

Full guide: [meroendpoint.com/mero-deploy](https://meroendpoint.com/mero-deploy)

> [!TIP]
> [MERO Deploy Studio](../../MERO-Deploy-Studio) writes this script for you, checks it and wraps it for Intune.

## What it does

- Installs and uninstalls from one script (`-Mode Uninstall` to remove)
- Shows the user a warning window with your logo, a 15 minute countdown and a Continue now button, then closes the app
- Lets the user defer up to 3 times. A deferral exits with code 1602, so Intune tries again later
- Tells the user when it has finished, if their app was closed
- Skips the install when the version you set, or a newer one, is already installed
- Can remove older versions first (`$RemoveOld`)
- Leaves the app open, and tries again later, if the warning closes without an answer
- Has a marked section for your own steps, such as a prerequisite or a config file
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
| Forced silent | Add `-Silent` to the end of either command |
| Install behaviour | System |
| Detection rule | File version of `C:\Program Files\VideoLAN\VLC\vlc.exe`, equal to or greater than the version you deploy |

## Use it for another app

Copy the script and change the Settings block at the top. Nothing below it needs to change.

| Setting | What it is |
| --- | --- |
| `$AppName` | The full name as shown in Add or Remove Programs, without the version. `VLC media player`, not `VLC` |
| `$Installer` | The installer file name. A wildcard is fine, as long as only one file matches |
| `$Version` | The version you are deploying. Blank to always install |
| `$Branch` | One release line, such as `8.0 x64`, for apps like .NET that sit side by side. Blank for the rest |
| `$InstallArgs`, `$UninstallArgs` | The silent switches |
| `$Transform` | An `.mst` in the `Files` folder, for an MSI |
| `$RemoveOld` | `$true` to remove older versions before installing. Needs `$Version` |
| `$RemoveOnly` | `$true` for a package that only takes the app off |
| `$CloseApps` | Process names to close first |
| `$WarnSeconds` | How long the warning shows. 0 for no warning |
| `$DoneSeconds` | How long the finished message shows. 0 for no message |
| `$WaitMinutes` | The longest to wait for everything it runs |
| `$MaxDefers` | How many times a user can defer. 0 for no Defer button |
| `$MaxMissed` | Close the app anyway after this many warnings nobody answered. 0 for never |
| `$TrustOpenFolder` | Leave this off. Turned on, it runs an uninstaller that ordinary users can change |
| `$FullMsiLog` | Turn on while testing to always get the full MSI log. It can hold keys |
| `$Logo`, `$WindowTitle` | The logo file and the title of the warning window |

## Add your own steps

The script has a section called "Your own steps (optional)" with four empty slots: `$BeforeInstall`, `$AfterInstall`, `$BeforeUninstall` and `$AfterUninstall`. Add your lines between the braces, for example a prerequisite:

```powershell
$BeforeInstall = {
    Run "$PSScriptRoot\Files\Prerequisite.exe" '/quiet /norestart'
}
```

`Run` starts a program, waits for it and stops the deployment if it fails. `Copy-ToUsers`, `Set-UserReg` and `Remove-FromUsers` reach every user on the PC.

## Before you roll it out

This script is new. Run the install and the uninstall on a test device before a wider rollout.
