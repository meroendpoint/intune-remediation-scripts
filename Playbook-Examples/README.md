# Playbook examples

The 19 PowerShell scripts from **The Ultimate Intune & Endpoint Remediation Playbook** (first edition), so you do not have to retype them.

Read Volume 1 of the playbook (chapters 1 to 20) free at [meroendpoint.com/playbook](https://meroendpoint.com/playbook).

## Before you use them

- These are teaching examples. Several are built around a made-up app, Kestrel Viewer. Change the `Settings` block to match your own app.
- All 19 were syntax-checked in PowerShell 7.4. None has been run on an Intune-managed device.
- Test them in Windows PowerShell 5.1 in your own lab, and follow your change process, before running them on any device that someone relies on.
- They are provided as they are, without warranty.

## What is here

| Script | Chapter | What it does |
|---|---|---|
| `Find-KevMatch.ps1` | 2 | Joins a scanner export to CISA KEV and EPSS |
| `Get-SoftwareInventory.ps1` | 3 | Lists installed software from the three places Windows records it |
| `Install-App.ps1` | 7 | Win32 app wrapper that passes the installer's exit code back to Intune |
| `Detect-Win32App.ps1` | 8 | Custom detection rule: file version at or above a minimum |
| `Detect-OldVersions.ps1` | 10 | Remediations detection: old copies left beside the fixed version |
| `Remediate-OldVersions.ps1` | 10 | Remediations fix: removes old MSI copies and keeps the fixed one |
| `Detect-PerUserCopies.ps1` | 11 | Finds old per-user copies in every local profile |
| `Detect-EolDotNet.ps1` | 12 | Reports out-of-support .NET runtimes |
| `Compare-Closure.ps1` | 17 | Sorts every in-scope device into one closure state |
| `Set-ScriptSignature.ps1` | 25 | Signs a folder of scripts, with a timestamp |
| `Get-WeakDetection.ps1` | 26 | Finds Intune apps that never check a version |
| `Export-Remediations.ps1` | 26 | Backs up every Remediation so you can keep it in Git |
| `Test-Package.ps1` | 27 | Checks a package before anyone reviews it |
| `Get-ImeTimeline.ps1` | 31 | Pulls one app's story out of the Intune agent logs |
| `Convert-ErrorCode.ps1` | 31 | Shows an error code in every form you may meet |
| `Test-UpdateReadiness.ps1` | 33 | Finds reasons why a device cannot update |
| `Get-BodDeadline.ps1` | 39 | Gives the CISA BOD 26-04 response time for one vulnerability |
| `Uninstall-App.ps1` | 42 | Removes a machine-wide app by its uninstall record |
| `Detect-AppVersion.ps1` | 42 | Win32 detection by uninstall key and version |

## Layout

Every script has the same three parts: a header, a `Settings` block with the values you change, and a `Script` block you should not need to touch.

## Want this done for you?

[Talk to MERO Endpoint](https://meroendpoint.com/contact).
