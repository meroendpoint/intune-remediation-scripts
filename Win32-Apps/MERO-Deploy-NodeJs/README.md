# MERO Deploy - Node.js (MSI example)

[MERO Deploy](../MERO-Deploy-VLC) set up for an app that installs from an MSI. Only the Settings block is different from the VLC script.

Full guide: [meroendpoint.com/mero-deploy](https://meroendpoint.com/mero-deploy)

> [!TIP]
> [MERO Deploy Studio](../../MERO-Deploy-Studio) writes this script for you, checks it and wraps it for Intune.

## What is different from the VLC script

| Setting | Value | Why |
| --- | --- | --- |
| `$AppName` | `'Node.js'` | The name in Add or Remove Programs |
| `$Installer` | `'node-v*-x64.msi'` | Picks up any Node.js x64 MSI in the `Files` folder |
| `$Version` | `'24.18.1'` | **Change this to the version you are deploying.** Older versions are removed first, newer ones are left alone |
| `$InstallArgs` | blank | Extra MSI properties if you need them, such as `INSTALLDIR="C:\Tools\Node"`. The script adds the silent switches for you |
| `$UninstallArgs` | blank | Only used to remove a version that came from an EXE |
| `$Transform` | blank | An `.mst` in the `Files` folder, if you have one |
| `$CloseApps` | `'node'` | The process to close first |
| `$RemoveOld` | `$true` | Removes older versions before installing the new one |

## How to use it

1. Download `MERO-Deploy-NodeJs.ps1` and `Logo.png` into a folder.
2. Create a folder called `Files` beside the script and put the Node.js MSI in it.
3. Replace `Logo.png` with your own logo.
4. Wrap the folder as a Win32 app with the Microsoft Win32 Content Prep Tool.

| Intune setting | Value |
| --- | --- |
| Install command | `powershell.exe -ExecutionPolicy Bypass -File MERO-Deploy-NodeJs.ps1` |
| Uninstall command | `powershell.exe -ExecutionPolicy Bypass -File MERO-Deploy-NodeJs.ps1 -Mode Uninstall` |
| Forced silent | Add `-Silent` to the end of either command |
| Install behaviour | System |
| Detection rule | File version of `C:\Program Files\nodejs\node.exe`, equal to or greater than the version you deploy |

## Before you roll it out

Run the install and the uninstall on a test device before a wider rollout. Closing `node` stops any Node.js program that is running, so warn developers first.
