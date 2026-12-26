# MERO Deploy Studio

**From installer to Intune package.** Pick an EXE or MSI. Studio writes the deployment script, checks it, tests it in Windows Sandbox and makes the `.intunewin` file. Then it builds the Intune remediation that clears up old versions. Free, and every script it writes is plain PowerShell you can read.

[Download the zip](https://meroendpoint.com/downloads/MERO-Deploy-Studio.zip) · [Full guide with screenshots](https://meroendpoint.com/mero-deploy-studio) · [PDF guide](https://meroendpoint.com/downloads/MERO-Deploy-Studio-Guide.pdf)

![MERO Deploy Studio](../assets/mero-deploy-studio.png)

## What it does

| Button | What happens |
| --- | --- |
| New package | Reads the installer, suggests the settings, and makes the script, detection script and folders |
| Open package | Opens and checks a package you already have, or a whole folder of them |
| Edit script | Change the settings in boxes and add common steps without writing code. The raw `.ps1` is one click away |
| Check package | Looks for more than 50 kinds of problem, each with how to fix it, and shows the exact commands the script will run |
| Test in Sandbox | Installs and uninstalls it in a throwaway copy of Windows |
| Wrap for Intune | Makes the `.intunewin` with Microsoft's own tool, with the check report and Intune details beside it |
| Recipe | A handover document with your company logo |
| More | Update a package to a new version, make a removal package, test an upgrade, extract a self-extracting `.exe`, add or make an MST transform, make Intune Remediations scripts |

## MSI files and MST transforms

Some MSI files install nothing when they run silently, and still return exit code 0. Studio reads the tables inside the MSI and tells you:

- whether a silent install switches its features on, and which `INSTALLLEVEL` fixes it if not
- which `.cab` files it needs beside it
- which settings it accepts

Put settings on the install line, use an MST you already have, or let Studio make an MST from your settings.

## Remove old versions with Intune Remediations

Choose **More > Make old version remediation**. Studio writes `Detect.ps1`, `Remediate.ps1` and the steps for Intune. The scripts are careful:

- They start in report only, so nothing changes until you set `$ReportOnly` to `$false`
- They leave a PC alone until it has the new version
- They leave it alone if the old and new versions share a folder, because removing the old one could break the new one
- They wait if the app is open, and try again at the next run

Remediations need a licence that includes them, such as Windows Enterprise E3 or E5.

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
- Internet access the first time you wrap, and to look up a silent switch in the winget catalogue. Studio asks before it downloads the Microsoft Win32 Content Prep Tool, and checks Microsoft signed it

Studio itself never installs your app on your own PC. Only the `Install.cmd` it makes in each package does that, when you double-click it. Studio does not sign in to Intune and does not send your packages anywhere.

## Files

| File | What it is |
| --- | --- |
| `MERO-Deploy-Studio.cmd` | Double-click this the first time. It then moves into `Template` and leaves a shortcut |
| `Template\MERO-Deploy-Studio.ps1` | Studio itself |
| `Template\MERO-Deploy-App.ps1` | The deployment script every new package starts from |
| `Template\Known apps.csv` | Names and switches for common apps. Add your own |
| `Template\Logo.png`, `Studio.ico` | The sample logo and the icon |

To use your own naming standard, change the `$NameFormat` line near the top of `Template\MERO-Deploy-Studio.ps1`.

## What changed in 6.0

- New: old version remediation for Intune Remediations
- New: MST transforms, and checks that read inside the MSI
- New: the check results show the exact install and uninstall commands
- New: `Install.cmd` and `Uninstall.cmd` in every package, and a Developer line in the script header
- New: silent switch lookup in the winget catalogue, and unpacking of self-extracting installers
- Fixed: the administrator check in script 3.0. It stopped with exit code 1 even when run as administrator. **If you made packages with Studio 5.2, open each one and choose More > Update to a new version, with the same installer**

## Before you roll it out

Studio is new. Its checks catch common mistakes, but they cannot prove an install works. Use the Sandbox test, then a pilot group.
