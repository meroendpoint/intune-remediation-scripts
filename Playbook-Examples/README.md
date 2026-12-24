# Playbook examples

The nine PowerShell scripts from **The Ultimate Intune & Endpoint Remediation Playbook** (second edition), so you do not have to retype them.

Read the playbook free at [meroendpoint.com/playbook](https://meroendpoint.com/playbook).

## Before you use them

- These are teaching examples built around a made-up app, Kestrel Viewer. Change the `Settings` block to match your own app.
- All nine were syntax-checked in PowerShell 7.4, and three were run on test data. None has been run on an Intune-managed device.
- Test them in your own lab and follow your change process before running them on any device that someone relies on.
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

## Layout

Every script has the same three parts: a header, a `Settings` block with the values you change, and a `Script` block you should not need to touch.

## Want this done for you?

[Talk to MERO Endpoint](https://meroendpoint.com/contact).
