[![MERO Endpoint](banner.png)](https://www.youtube.com/@MEROEndpoint?sub_confirmation=1)

[![Subscribe on YouTube](https://img.shields.io/badge/Subscribe%20on%20YouTube-FF0000?style=for-the-badge&logo=youtube&logoColor=white)](https://www.youtube.com/@MEROEndpoint?sub_confirmation=1)

## Watch the tutorials

- [PowerShell vs Batch Files for Intune App Deployment: The 80s Called | MERO Deploy Studio](https://www.youtube.com/@MEROEndpoint)
- [MERO Deploy Studio Full Tutorial: Intune App Packaging, EXE and MSI to .intunewin](https://www.youtube.com/@MEROEndpoint)
- [Free Intune Packaging Tool: EXE or MSI to .intunewin | MERO Deploy Studio](https://www.youtube.com/@MEROEndpoint)

Free web tools: [https://meroendpoint.com/tools/](https://meroendpoint.com/tools/)

# Intune remediation scripts

PowerShell detection and remediation scripts for Microsoft Intune, and the Defender advanced hunting queries that go with them, from [MERO Endpoint](https://meroendpoint.com).

Each script goes with a write-up in our [Notes from the field](https://meroendpoint.com/notes).

> [!TIP]
> **Updated to 7.8: [MERO Deploy Studio](MERO-Deploy-Studio), a free tool that takes you from installer to Intune package.** Pick an EXE or MSI. Studio writes the PowerShell script, checks it, tests it in Windows Sandbox, edits MSI properties into an MST, makes the `.intunewin` file and writes Intune detection and remediation scripts for registry values, apps and files. [Download](https://merodeploystudio.com/downloads/MERO-Deploy-Studio.zip) · [Guide](https://merodeploystudio.com/guide) · [Website](https://merodeploystudio.com)

<a href="MERO-Deploy-Studio"><img src="assets/mero-deploy-studio.png" alt="MERO Deploy Studio showing the check results for an Intune Win32 package" width="720"></a>

Prefer just the script? There is one example for each kind of installer: [EXE (VLC)](Win32-Apps/MERO-Deploy-VLC) and [MSI (Node.js)](Win32-Apps/MERO-Deploy-NodeJs).

## Scripts

### Win32 apps

Install, uninstall and detection scripts to wrap as an Intune Win32 app.

| Folder | What it does | Guide |
| --- | --- | --- |
| [MERO-Deploy-VLC](Win32-Apps/MERO-Deploy-VLC) | **EXE example.** MERO Deploy: a simple alternative to PSAppDeployToolkit in plain PowerShell. Warns the user with your logo, closes the app, installs or uninstalls VLC, checks the result and writes a log. Easy to reuse for other apps | [How to use it](Win32-Apps/MERO-Deploy-VLC/README.md) · [Full guide](https://meroendpoint.com/mero-deploy) |
| [MERO-Deploy-NodeJs](Win32-Apps/MERO-Deploy-NodeJs) | **MSI example.** MERO Deploy set up for an MSI app: the same script with the settings changed for Node.js, and old versions removed first | [How to use it](Win32-Apps/MERO-Deploy-NodeJs/README.md) |
| [Replace-NodeJs](Win32-Apps/Replace-NodeJs) | Removes every installed version of Node.js, installs the MSI in the folder, and detects a version equal to or greater than the one you set. Easy to reuse for other MSI apps | [How to use it](Win32-Apps/Replace-NodeJs/README.md) |
| [EndOfLife-DotNet](Win32-Apps/EndOfLife-DotNet) | Detects end-of-life .NET runtimes and removes the version folders left under `dotnet\shared` | [Why end-of-life .NET runtimes keep coming back](https://meroendpoint.com/notes/remove-end-of-life-dotnet-runtimes-intune) |
| [Remove-MBAM](Win32-Apps/Remove-MBAM) | Removes every version of MDOP MBAM, including orphaned Installed apps entries, with a detection script that checks for any MBAM version or component | [How to use it](Win32-Apps/Remove-MBAM/README.md) |

### Proactive remediations

Detection and remediation pairs for Intune Remediations.

| Folder | What it does | Guide |
| --- | --- | --- |
| [Remove-PythonPerUser](Proactive-Remediations/Remove-PythonPerUser) | Finds and removes per-user installs of Python 3 from every user profile | [How to use it](Proactive-Remediations/Remove-PythonPerUser/README.md) |
| [Remove-StorageExplorerPerUser](Proactive-Remediations/Remove-StorageExplorerPerUser) | Removes per-user Azure Storage Explorer when it is older than the version you set, including its Installed apps entry | [How to use it](Proactive-Remediations/Remove-StorageExplorerPerUser/README.md) |
| [Remove-ZoomPerUser](Proactive-Remediations/Remove-ZoomPerUser) | Finds and removes per-user installs of Zoom from every user profile | [How to use it](Proactive-Remediations/Remove-ZoomPerUser/README.md) |
| [Remove-FirefoxPerUser](Proactive-Remediations/Remove-FirefoxPerUser) | Finds and removes per-user installs of Firefox from every user profile | [How to use it](Proactive-Remediations/Remove-FirefoxPerUser/README.md) |

### Advanced hunting queries

KQL queries for Microsoft Defender that find what the scripts fix.

| Folder | What it does | Guide |
| --- | --- | --- |
| [Advanced-Hunting](Advanced-Hunting) | Six queries: app versions, devices with an app, CVE exposure, vulnerable installs with paths, orphaned installs, and a script to run the app version query against a list of devices | [How to use them](Advanced-Hunting/README.md) |

## One pattern for every script

Every script here is laid out the same way, so you can read and reuse any of them quickly:

1. A header saying what the script does.
2. A **Settings** block. This is the only part you change.
3. A **Script** block that does the work.

Names follow the job: `Detect-` checks, `Remove-` removes, `Replace-` removes then installs.

## Before you use them

- Test on a pilot group first. Your list of versions will differ from ours.
- Check what still needs the old version before you remove it.
- Free to use under the [MIT licence](LICENSE). Provided as-is, with no warranty.

## Need something deeper?

This repository holds the simpler examples. Our private library holds the more in-depth work: complete remediation packs for a device, app lifecycle management, end-of-life and upgrade planning and more. [Get in touch](https://meroendpoint.com/contact) if you need one of those.
