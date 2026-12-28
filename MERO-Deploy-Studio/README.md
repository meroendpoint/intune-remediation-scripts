# MERO Deploy Studio

**From installer to Intune package.** Pick an EXE or MSI. Studio writes the deployment script, checks it, tests it in Windows Sandbox and makes the `.intunewin` file. Then it builds the Intune remediation that clears up old versions. Free, and every script it writes is plain PowerShell you can read.

[Download the zip](https://merodeploystudio.com/downloads/MERO-Deploy-Studio.zip) · [Guide](https://merodeploystudio.com/guide) · [Screenshots](https://merodeploystudio.com/screenshots)

![MERO Deploy Studio](../assets/mero-deploy-studio.png)

## What it does

| Button | What happens |
| --- | --- |
| New package | Reads the installer, suggests the settings, and makes the script, detection script and folders |
| Open package | Opens and checks a package you already have, or a whole folder of them |
| Edit script | Change the settings in boxes and add common steps without writing code. The raw `.ps1` is one click away. It asks before you lose a change |
| Check package | Looks for more than 50 kinds of problem, each with how to fix it, and shows the exact commands the script will run |
| Test in Sandbox | Installs and uninstalls it in a throwaway copy of Windows |
| Wrap for Intune | Makes the `.intunewin` with Microsoft's own tool, with the check report and Intune details beside it |
| Add to Intune | Every setting to type into Intune, each with a copy button, and the **Recipe**: a handover document with your company logo |
| More | Update a package to a new version, make a removal package, test an upgrade, extract a self-extracting `.exe`, edit an MSI's properties, add or make an MST transform, make Intune Remediations scripts, remember an app's switches, Help (F1) and About |

## MSI files and MST transforms

Some MSI files install nothing when they run silently, and still return exit code 0. Studio reads the tables inside the MSI and tells you:

- whether a silent install switches its features on, and which `INSTALLLEVEL` fixes it if not
- which `.cab` files it needs beside it
- which settings it accepts

Put settings on the install line, use an MST you already have, or let Studio make an MST from your settings.

**Edit MSI properties** (under More, or at the bottom of Edit script) lists the Property table, much like Orca does. Change, add or take out a property and press **Save as MST**. It has tick boxes for three common jobs:

- leave out the desktop shortcut
- turn off auto-update, if the MSI has a setting for it
- install to another folder

The vendor's MSI is never touched, and the properties that say which app it is, such as `ProductCode`, are locked.

## Scripts and Remediations

Say what should be true on a PC, and Studio writes the Intune scripts from that one list. It makes a **Proactive Remediation** (`Detect.ps1` and `Remediate.ps1`) or a **Platform Script**, and can switch from one to the other.

- **What can go on the list:** a registry value to add, change or remove, a whole registry key to remove, an app that should not be there, a file or folder that should be gone (or only its old files), and your own lines
- **Small jobs get short scripts.** One to three registry items make a script you can read in a few seconds. Bigger jobs get a longer one, with a log
- **Both scripts always match**, because they are written from the same list
- **It checks its own fix.** After fixing, it looks again, and only returns 0 if that passes
- **Detect only, or Detect and remediate.** Detect only makes just `Detect.ps1` and changes nothing. Detect and remediate adds the fix, and `Undo.ps1` puts back the registry values and keys each PC had before (not special permissions on a key)
- **As System, it is careful:** it does not run an uninstaller that ordinary users can change, does not delete through a link, and will not delete Windows folders or people's own files
- **Test in Sandbox** sets up the problem, detects it, fixes it, detects again, then tests the undo
- **Check scripts you already have**, one job or a whole folder: PowerShell 7 code, a detection that never returns 1, scripts that wait for an answer or restart the PC, passwords, and two scripts that are not about the same thing. Nothing is run or changed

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
- Internet access the first time you wrap. Studio asks before it downloads the Microsoft Win32 Content Prep Tool, and checks Microsoft signed it

Studio itself never installs your app on your own PC. Only the `Install.cmd` it makes in each package does that, when you double-click it. Studio does not sign in to Intune and does not send your packages anywhere.

## Files

| File | What it is |
| --- | --- |
| `MERO-Deploy-Studio.cmd` | Double-click this the first time. It then moves into `Template` and leaves a shortcut |
| `Template\MERO-Deploy-Studio.ps1` | Studio itself |
| `Template\MERO-Deploy-App.ps1` | The deployment script every new package starts from |
| `Template\Known apps.csv` | Names and switches for common apps. Add your own, and keep a copy, because a new Studio comes with its own |
| `Template\Winget apps.csv` | About 200 more, taken from Microsoft's winget catalogue in December 2026. Not all tried, so test them first |
| `Template\My apps.csv` | The apps you told Studio to remember. Made the first time you use **Remember this app**. Copy it across to each new Studio |
| `Template\Help.html` | The help page. Press F1 in Studio, or open it yourself. Works offline |
| `Template\Logo.png`, `Studio.ico` | The sample logo and the icon |

The tests are in the [GitHub repository](https://github.com/meroendpoint/intune-remediation-scripts/tree/main/MERO-Deploy-Studio), not in the download:

| Test | What it does |
| --- | --- |
| `Tests\Test-Studio.ps1` | Tests on a pretend PC. Run it after changing either script |
| `Tests\Test-OnWindows.ps1` | Real tests: installs and removes two small made-up apps (`Tests\Real`). Only for GitHub's Windows machine, Windows Sandbox or a test PC |
| `Tests\Test-Window.ps1` | Opens every Studio window on Windows, presses its buttons and saves a picture of each. Installs nothing. Only for GitHub's Windows machine, or with `-Force` |
| `Tests\Run-tests.yml` | Runs all three on GitHub, on Windows PowerShell 5.1, each time Studio changes |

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
- An .msi only gets its own log when nothing is hidden and there is no transform, because Windows writes every setting into that log

Keep Studio and your packages in a folder that only you and administrators can change. Check package warns if other people can.

## What changed in 7.8

Packages made with 6.9 to 7.7 are still safe and need nothing done. The deployment script has not changed.

- New: **Scripts and Remediations** on the start page and under More, for Proactive Remediations and Platform Scripts. Say what should be true on a PC, and Studio writes the scripts
- New: add, change or remove a registry value, or remove a whole key. Paste the path straight from Registry Editor, and Studio says in words what will happen
- New: pick **Detect only** or **Detect and remediate**. Detect only makes just the detection script and changes nothing
- New: small registry jobs get short scripts you can read in a few seconds. In Intune the scripts say Compliant or Not compliant
- New: an undo script that puts back the registry values and keys each PC had before
- New: a check of the detection and remediation scripts you already have, one job or a whole folder. **Open package** opens them too
- New: a Sandbox test for both kinds, with the undo
- Fixed: opening Studio twice opened an empty Notepad. It now says Studio is already running, and brings it to the front
- Changed: **Make old version remediation** is now inside Scripts and Remediations, and still under More

## What changed in 7.7

Packages made with 6.9 to 7.6 are still safe and need nothing done. If 7.6 said a package has an older script, 7.7 puts that right.

- Fixed: 7.6 failed good packages made with 6.9 to 7.5 as an older script, and would not wrap them
- New: **Remember this app**. Once a package works, Studio keeps its switches in My apps.csv and fills them in next time. Yours win over the lists that come with Studio
- New: **Go back to this version if a newer one is installed**, a tick box in Edit script. It is off by default
- New: pick an app on this PC to fill in the removal package form
- New: Help (F1) and About, in the More menu
- New: older versions of QGIS, MySQL Workbench and MongoDB are found, even with extra words in their names
- New: 25 more apps in the list
- Changed: **Look up switch** tells you the switch it found, and why, before it opens the page
- Changed: tidier buttons in the warning window
- Changed: on the start page, the jobs that need no package are in a card, each with a line saying what it does
- Changed: short animations. The line along the top fills in orange as the package gets further, a new result grows into place, and pages and buttons change gently. There are none if animation is turned off in Windows

## What changed in 7.6

Packages made with 6.9 to 7.5 are still safe and need nothing done. **More > Update to a new version** gives them the clearer messages below.

- New: a list of about 200 common apps, so Studio fills in more silent switches by itself. They come from Microsoft's winget catalogue, and Check package marks them to be tested first. Your own Known apps.csv wins over it
- New: Check package warns when an installer can install just for one person or for everyone and the install box does not say which, and when an installer is only made for one user
- New: if an install only went on for one user, the log says so and what to add. Before, it only said the app was not found
- New: Check package and the log say when a program has nearly the same name but was not matched
- New: Anaconda is known, with its all users switch
- Fixed: older versions of Anaconda were not removed, because their names have the Python version in them
- Changed: **Look up switch** opens the right page in your browser, for you to copy the switch across. Studio no longer runs winget or downloads the page itself, because antivirus can take that for something harmful
- Changed: if a Studio file has gone missing, the message says to look in your antivirus quarantine

## What changed in 7.5

Packages need nothing done.

- New: **Edit MSI properties**. See and change the Property table of an MSI, a bit like Orca, and save it as an MST. It can change mixed-case properties too, which cannot be set on the install line
- New: tick boxes in it for leaving out the desktop shortcut, turning off auto-update and changing the install folder
- New: Check package says what an MST changes, by name
- Changed: when a setting goes into an MST, it comes out of the install box, because the install box would win
- Changed: a value with a `'` in it can now go in an MST
- Changed: Studio reads every MST back before it saves it. Some MSI files are faulty inside, and changing one setting then wipes another. If that happens, nothing is saved and it tells you which

## What changed in 7.4

**Check package fails a package whose version has lost its dots, such as Notepad++ 8.9.6.4 packaged as 8.964.** Set the version it gives you, then Save and wrap again. Other packages made with 6.9 or later need nothing done.

- Fixed: some installers, such as Notepad++, leave dots out of the version in their own details. Studio copied that, so a good install was reported as failed, and a newer version could be taken for an older one. Studio now uses the version in the file name when the digits are the same
- New: Check package says when the file name and the installer give different versions
- Fixed: Edit script could save Remove older versions for .NET, Python, Java and Visual C++ with no release line. It is now refused when you save, not only at the check
- Changed: the step you are on has an orange line on top, and stands out in dark mode
- Changed: the links go to merodeploystudio.com

## What changed in 7.3

Packages need nothing done.

- Changed: a new package opens on **Edit script**, so you can review and change what Studio suggested straight away. It has still been checked, and the Check stop shows the result
- Fixed: an email address in the vendor's name, as in Notepad++, no longer ends up in the package folder name

## What changed in 7.2

7.1 with the 6.9 fixes put back, and the original MERO colours. The script template is 4.3 again, so packages made with 7.0 or 7.1 should be updated with **More > Update to a new version**. Packages made with 6.9 need nothing done.

- Fixed: the wrapping tool is only kept if Microsoft really signed it. A certificate with Microsoft's name hidden inside another field no longer passes
- Fixed: very long build numbers, such as 1.0.202612260130, are allowed again and compared properly, so a newer one still installs over an older one
- Fixed: names such as "7-Zip (x64 edition)" are matched again
- Fixed: for .NET, Python, Java and Visual C++, Remove older versions with no release line is stopped, because it would remove every version side by side
- Back: the **Always write the full .msi log** tick box, for finding out why an install fails. It is off by default, because that log can hold keys
- Changed: the window uses the original MERO colours, near-black and orange, to match meroendpoint.com

## What changed in 7.1

A new layout. The checks, the scripts Studio makes and the Intune files are the same as 7.0, so packages made with 6.8 or later need nothing done.

- New: the job runs along the top as five stops, in order: Edit script, Check package, Test in Sandbox, Wrap for Intune, Add to Intune. Each says how it stands, such as "2 to review, 10 passed"
- New: Edit script is in the window itself, with the settings in groups and a warning under the box it is about. Ctrl+S saves
- New: Studio asks before you lose changes you have not saved, whether you go to another stop, open another package, press F5 or close the window
- New: the Wrap stop says when the package was last wrapped, and if it has changed since
- New: **Copy SHA-256** on the signature warning, to compare with the vendor's site
- New: if a script has a mistake in it and cannot be read, **Open raw .ps1** is there to fix it
- Changed: every tool that was in the side bar is under **More**, at the top
- Changed: Intune settings and Recipe are on the Add to Intune stop
- Fixed: a package in a folder with square brackets in its name could not be opened from the folder above it
- Fixed: the window could be closed, and other buttons reached with the keyboard, while a job was running
- Not tested yet: a person using the window with a mouse and keyboard, a high-contrast theme, and a screen reader

## What changed in 7.0

A new window. The checks, the scripts Studio makes, the report and the Intune files are the same as 6.8, so packages made with 6.8 need nothing done.

- New: the window is built with WPF, which is part of Windows, so there is still nothing to install
- New: the buttons are in a side bar, in the order you use them. **More** is at the bottom of it: Update to a new version, Make a removal package, Transforms, Remediations and More tools
- New: the checks are shown in the window itself, with what to look at first on top. Press Passed, To review or To fix to see only those
- New: the Intune settings are beside the checks, each with its own copy button
- New: a warning that names a setting has a **Fix in editor** button
- New: light and dark mode. Studio starts in the one Windows is set to, and remembers what you pick (in `Template\Studio.json`)
- New: F5 checks the package again
- New: `Tests\Test-Window.ps1` opens every window on Windows PowerShell 5.1, presses its buttons, and saves a picture of each
- Changed: Copy details for Intune is now the **Copy all** button above the Intune settings
- Not tested yet: a person using the window with a mouse and keyboard, a high-contrast theme, and a screen reader

## What changed in 6.8

The first version tested on real Windows: Windows PowerShell 5.1 on Windows Server 2025, on GitHub. **Check package fails packages made before 6.8. Use More > Update to a new version. Make removal packages and remediations again.**

- Fixed: in 6.6 and 6.7, `Remove-Folder` moved the folder to the hidden folder and then deleted nothing, with a warning in the log. Windows PowerShell 5.1 could not build one path. The real run found it
- New: `Tests\Test-OnWindows.ps1` really installs, upgrades and removes an .msi and an .exe, makes a transform, deletes folders with links in them, and opens the real warning window
- Seen working on real Windows: the warning opens for the person who has the app open, as a task that runs as them alone. Only they, Windows and administrators can read or answer it. Defer is counted. When the countdown ends the app is closed. No task or file is left behind
- Seen working on real Windows: a password on the command line is in no log file, and only Windows and administrators can read the logs
- Not tested yet: two people signed in at once, running as System from Intune, and the buttons being clicked by a person

## What changed in 6.7

**Check package fails packages made before 6.7. Use More > Update to a new version. Make removal packages and remediations again.**

- Fixed: a password or key with an unusual name could still show in a log. Logs no longer look for names that sound secret. They hide every value unless it is known to be harmless, so `FOO=hunter2`, `/p hunter2` and `-phunter2` all show as `***`
- Fixed: the same in the check report, the remediation output and the recipe. In the recipe, every piece of text in your own steps is hidden unless it is a path, a registry key or a program
- Changed: an .msi with a setting that is hidden, or with a transform, gets no .msi log at all. Before, it got a log of errors only, and a failed step can write its own command there. The main log still has the exit code
- Changed: a setting Studio does not know, such as `THEME=dark`, shows as `***` in the log. To see one, add its name to the `$Known` list in `Hide-Value`, in `Template\MERO-Deploy-App.ps1`

## What changed in 6.6

After running 6.5 in a simulation, with real .msi and .exe installers, links, permissions and a registry. **Check package fails packages made before 6.6. Use More > Update to a new version. Make removal packages and remediations again.**

- Fixed: with a square bracket in the app name, deferrals were never counted, so a user could put an update off for ever
- Fixed: an uninstall command could still run a script or .dll that users can change, if its launcher was not on a list of 15. Now any launcher is checked
- Fixed: a program that already had a folder open could still redirect a delete. Each folder is now held while it is emptied
- Fixed: `Remove-Folder` could not remove a folder on another drive, such as `D:\App`
- Fixed: someone else signed in could answer the warning. Now only the people with the app open are asked
- Fixed: reading an .msi could fail without saying so, and leave settings blank. Studio now lets go of the file after each read, and Check package warns if part of it could not be read
- New: the SHA-256 of each file you add with a step is kept, so Check package fails if one is changed later. Files in folders inside `Files` are checked too
- New: a warning if other people can change the folder Studio or the package is in
- Changed: more kinds of key are hidden in logs, by their shape as well as their name (6.7 hides every value that is not known)

## What changed in 6.5

After a full security audit of 6.4 by independent reviewers. **Check package now fails every package made before 6.5, because the older scripts can let an ordinary user take over a PC.** Use More > Update to a new version. Make removal packages and remediations again. A removal package keeps your settings and own steps.

- Fixed: the uninstaller check added in 6.4 could be got round. It now accepts only Windows and administrators, and checks every folder above, scripts and .dll files that the uninstall command names, and who owns them
- Fixed: folder deletes and copies could still be redirected by a user
- Fixed: a crafted app name, developer name, file name or .msi could add code or private files to a package
- Fixed: licence keys in a transform could show in the .msi log, and the recipe could print them
- Fixed: a prerequisite that was changed after it was signed was not noticed, nor was an installer swapped inside a package
- Changed: a transform beside an .msi is no longer used unless you ask for it
- Changed: the Sandbox test asks before it allows the internet, and does not share your clipboard

## What changed in 6.4

After a security review of what an ordinary user could do while a package runs as System:

- Fixed: an app's uninstaller could be run as System even if ordinary users could change it. The package now stops and says so. Fix the permissions on the folder, or set `$TrustOpenFolder`
- Fixed: a user could swap a folder while it was being deleted from their profile or from ProgramData. Folders are now moved out of reach first. If a file in one is in use, the whole folder is left and the log says so
- Fixed: the files for the warning window were made in a folder that users could write to for a moment
- New: `Remove-Folder`, for your own steps. Check package warns about `Remove-Item -Recurse` in ProgramData or Users

## What changed in 6.3

After a second independent review:

- Fixed: a quote in the app name or window title stopped the warning from opening
- Fixed: a backslash before a quote in a registry value for every user broke the command that sets it for new users
- Fixed: making a transform from a blank setting, such as `NAME=""`, now takes that setting out
- Fixed: a helper or updater left running by an installer held things up for 10 minutes. It is now 1 minute, unless something still looks like an installer
- Fixed: versions with a very long build stamp were read as 0.0.0.0
- Fixed: a blank silent switch in the winget catalogue could pick up the next line
- New: `$MaxMissed`, to close the app after a set number of unanswered warnings. It is off unless you set it
- New: the log says when install settings are ignored for an .msi

## What changed in 6.2

After an independent review of 6.1:

- Fixed: a newer build, such as 3.0.24.9, could be removed by a 3.0.24 package if an older one was listed beside it
- Fixed: other editions, such as `Contoso (Preview)` and `Contoso 365`, counted as `Contoso`
- Fixed: the app could be closed if the warning window ended without an answer
- Fixed: an install with no version listed, or with a restart code from something else, could be reported as a success when Intune would not detect it
- Changed: `$WaitMinutes` is now one limit for everything the package runs, and remediations have a 20 minute limit for each uninstall
- Changed: if several files match `$Installer`, the script stops
- Changed: Check package compares the whole of `Detect.ps1`, and the Sandbox test runs it
- Changed: an update never turns on Remove older versions for you
- Changed: remediations hide passwords and keys in what Intune shows
- Fixed: a folder check could miss packages inside other folders, and now fails if it cannot read a folder or save the report
- Fixed: wrapping now stops if a file does not copy or Microsoft's tool reports an error

## What changed in 6.1

**Every package made with an older Studio carries the older script. Open each one and choose More > Update to a new version, with the same installer. Make removal packages and remediations again.**

- Fixed: a package could remove other apps whose names start the same way, such as .NET 6 when you deployed .NET 8
- Fixed: a newer version could be removed and replaced with an older one
- Fixed: the old version was removed before the script checked the new installer was there
- Fixed: if the warning window could not open, the app was closed straight away. It was left open and tried again later, up to 3 times (6.2 took that limit away)
- Fixed: the every user steps could follow a link a user had made to another folder
- Fixed: `Detect.ps1` could be out of step with the script. Check package now compares them
- Fixed: an install that changed nothing was reported as a success
- New: a time limit on installers, `$WaitMinutes`, 40 minutes unless you change it
- New: passwords and licence keys are kept out of logs and reports
- New: a warning before an update drops lines you changed by hand
- New: stricter checks on versions, folders to delete and .msi files that cannot be read

## What changed in 6.0

- New: old version remediation for Intune Remediations
- New: MST transforms, and checks that read inside the MSI
- New: the check results show the exact install and uninstall commands
- New: `Install.cmd` and `Uninstall.cmd` in every package, and a Developer line in the script header
- New: silent switch lookup in the winget catalogue, and unpacking of self-extracting installers
- Fixed: the administrator check in script 3.0. It stopped with exit code 1 even when run as administrator. **If you made packages with Studio 5.2, open each one and choose More > Update to a new version, with the same installer**

## Before you roll it out

Studio is new. The Sandbox test runs silently as an administrator, so it does not test the warning window, deferrals or running as System. Its checks catch common mistakes, but they cannot prove an install works. Use the Sandbox test, then a pilot group.
