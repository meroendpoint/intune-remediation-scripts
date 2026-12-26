# MERO Deploy Studio

**From installer to Intune package.** Pick an EXE or MSI. Studio writes the deployment script, checks it, tests it in Windows Sandbox and makes the `.intunewin` file. Free, and every script it writes is plain PowerShell you can read.

[Download the zip](https://meroendpoint.com/downloads/MERO-Deploy-Studio.zip) · [Full guide with screenshots](https://meroendpoint.com/mero-deploy-studio)

![MERO Deploy Studio](../assets/mero-deploy-studio.png)

## What it does

| Button | What happens |
| --- | --- |
| New package | Reads the installer, suggests the settings, and makes the script, detection script and folders |
| Open package | Opens and checks a package you already have, or a whole folder of them |
| Edit script | Change the settings in boxes and add common steps without writing code. The raw `.ps1` is one click away |
| Check package | Around 30 checks, each with how to fix it |
| Test in Sandbox | Installs and uninstalls it in a throwaway copy of Windows |
| Wrap for Intune | Makes the `.intunewin` with Microsoft's own tool, with the check report and Intune details beside it |
| Recipe | A handover document with your company logo |
| More | Update a package to a new version, make a removal package, test an upgrade, make per-user removal scripts |

## How to start

1. Download the zip. Right-click it, choose Properties and tick Unblock.
2. Right-click it and choose Extract All. It will not run from inside the zip.
3. Double-click `MERO-Deploy-Studio.cmd`. The first run swaps it for a shortcut with the logo, which you use from then on. If you move the folder and the shortcut stops working, run the `.cmd` in `Template` once.
4. Press New package and pick your installer.

Check a folder of packages with no window, for example in a pipeline. It exits with 1 if anything failed:

```powershell
powershell.exe -ExecutionPolicy Bypass -File Template\MERO-Deploy-Studio.ps1 -Folder C:\Packages -Report C:\Temp\Report.html
```

## What you need

- Windows 10 or 11 with Windows PowerShell 5.1, which is built in
- Windows Sandbox (Pro or Enterprise), for the test button only
- Internet access the first time you wrap. Studio asks before it downloads the Microsoft Win32 Content Prep Tool, and checks Microsoft signed it

Studio never installs your app on your own PC, does not sign in to Intune and does not send your packages anywhere.

## Files

| File | What it is |
| --- | --- |
| `MERO-Deploy-Studio.cmd` | Double-click this the first time. It then moves into `Template` and leaves a shortcut |
| `Template\MERO-Deploy-Studio.ps1` | Studio itself |
| `Template\MERO-Deploy-App.ps1` | The deployment script every new package starts from |
| `Template\Known apps.csv` | Names and switches for common apps. Add your own |
| `Template\Logo.png`, `Studio.ico` | The sample logo and the icon |

To use your own naming standard, change the `$NameFormat` line near the top of `Template\MERO-Deploy-Studio.ps1`.

## Before you roll it out

Studio is new. Its checks catch common mistakes, but they cannot prove an install works. Use the Sandbox test, then a pilot group.
