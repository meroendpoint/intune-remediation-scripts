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
- They leave it alone if the old and new versions share a folder, or if Windows does not say which folder one of them is in, because removing the old one could break the new one
- They match the exact app name, so removing old Firefox does not touch Firefox ESR
- They wait if the app is open, and try again at the next run

Remediations need a licence that includes them, such as Windows Enterprise E3 or E5.

## How apps are matched

The app name must be the full name shown in Add or Remove Programs. Only a version, `(x64)` and the like may follow it, so `Python` matches `Python 3.12.4 (64-bit)` but not `Python Launcher`, and `Contoso` does not match `Contoso (Preview)` or `Contoso 365`. If in doubt, it leaves the app alone.

Some apps are meant to have several versions side by side, such as .NET, Python and Java. For those, Studio fills in **Keep to one release line**, such as `8.0 x64`, and the package leaves every other line alone. With an architecture in it, only entries that say `x64` or `64-bit` count.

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

## If the user does not answer

The app is only closed when the user presses Continue or the countdown ends, or when nobody is signed in. If the window cannot open, or closes without an answer, the app is left open, the script returns 1602 and Intune tries again later. If a PC keeps doing this, the log says how many times. There is no limit unless you set `$MaxMissed` (Edit script), which closes the app anyway after that many.

Only the people who have the app open are asked, each in their own window that nobody else can answer. If two people have it open, it is closed when both have pressed Continue or run out of time. If either defers or does not answer, it is left open for both. If the script cannot tell who has it open, it asks anyone signed in, as before.

`-Silent` is different: it closes the app straight away, with no warning. Only use it where that is safe.

Allow for the whole job in Intune. A 15 minute warning and a 40 minute limit leave little of its default 60 minutes, so raise the installation time or lower one of them.

## What runs as System, and what does not

- Files in a user's profile are copied and removed by that user, never by System. Anyone signed in gets it straight away. Everyone else gets it at their next sign-in, so a profile nobody signs in to is not cleaned up
- `Remove-Folder` and `Copy-ToFolder` stop if ordinary users can change the folder or one above it, and say so in the log
- An app's .exe uninstaller only runs if nobody but Windows and administrators can change it, its folder and every folder above. The same goes for any script, .dll or program named in its uninstall command, and one named without a full path is refused. If not, the package stops before it closes or removes anything
- The logs in `C:\Windows\Logs\Software` that these scripts write can only be read by administrators
- In those logs, the check report and the recipe, every value on a command line is hidden as `***` unless it is known to be harmless: a common switch such as `/S` or `/qn`, a common setting such as `INSTALLLEVEL=3`, a setting in capitals that is yes, no, true, false, 0 or 1, a full path, or a product code. So a password or key does not show, whatever it is called. It is still inside the package, where anyone who has the package can read it
- An .msi only gets its own log when nothing is hidden and there is no transform, because Windows writes every setting into that log. To get it anyway while you test, set `$FullMsiLog` to `$true`

Keep Studio and your packages in a folder that only you and administrators can change. Check package warns if other people can.

## What changed in 6.9

**Stop using packages made with 6.5 or earlier. Check package fails them.** The older script could let an ordinary user take over a PC, because it ran an app's uninstaller as System without checking who could change it. Each package carries its own copy of the script, so open each one and choose **More > Update to a new version**, with the same installer. Make removal packages and remediations again.

Safer when it runs as System

- An uninstaller is only run if just Windows and administrators can change it, every folder above it and anything it runs. If not, the script stops and says so
- Folder deletes and copies cannot be redirected by a user. Files for a profile are copied and removed as that person, never as System
- Only the people who have the app open get the warning, and only they can answer it
- Check package notices if an installer or a file you added with a step was swapped later, and warns if other people can change the folder Studio or the package is in

Private things stay private

- Logs, reports and the recipe hide every value unless it is known to be harmless. Only administrators can read the logs
- An `.msi` with a transform, or with a setting Studio does not know, gets no `.msi` log, because Windows could write a key there. New: set `$FullMsiLog` to `$true` while you test to get the log anyway
- A transform beside an `.msi` is only used if you ask for it
- The Sandbox test asks before it allows the internet, and does not share your clipboard

Other fixes

- Studio will not make a .NET, Python or Java package that removes every older version. Set the release line, such as `8.0 x64`, or leave old versions alone
- Deferrals are counted when the app name has a square bracket in it
- `Remove-Folder` works on another drive, such as `D:\App`
- Studio says so if part of an `.msi` could not be read

Not tested yet: two people signed in at once, and running as System from Intune. Try each package on a test PC, then a pilot group.

## Before you roll it out

Studio is new. The Sandbox test runs silently as an administrator, so it does not test the warning window, deferrals or running as System. Its checks catch common mistakes, but they cannot prove an install works. Use the Sandbox test, then a pilot group.
