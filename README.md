# Intune remediation scripts

PowerShell detection and remediation scripts for Microsoft Intune, from [MERO Endpoint](https://meroendpoint.com).

Each script goes with a write-up in our [Notes from the field](https://meroendpoint.com/notes).

## Scripts

| Script | What it does | Write-up |
| --- | --- | --- |
| `Detect-EolDotNetRuntimes.ps1` | Detects end-of-life .NET runtimes in the registry and in the `dotnet\shared` folders | [Why end-of-life .NET runtimes keep coming back](https://meroendpoint.com/notes/remove-end-of-life-dotnet-runtimes-intune) |
| `Remove-EolDotNetFolders.ps1` | Removes end-of-life version folders left under `dotnet\shared` after the uninstall | Same write-up |
| [`Replace-NodeJs`](Replace-NodeJs) folder | Full Intune app for Node.js: install (remove every version, then install the MSI in the folder), uninstall, and detection for a version equal to or greater than the one you set | [How to use it](Replace-NodeJs/README.md) |

## Before you use them

- Test on a pilot group first. Your list of versions will differ from ours.
- Check which line-of-business apps still need an old runtime before you remove it.
- Provided as-is, with no warranty.

## Need something deeper?

This repository holds the simpler examples. Our private library holds the more in-depth work: complex multi-stage remediations, Intune app packaging wrappers and estate-wide clean-up scripts. [Get in touch](https://meroendpoint.com/contact) if you need one of those.
