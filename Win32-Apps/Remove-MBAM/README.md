# Remove MDOP MBAM with Intune

Two short PowerShell scripts that make an Intune Win32 removal app for Microsoft BitLocker Administration and Monitoring (MBAM). MBAM is out of support, and the old agent keeps showing up in vulnerability scans.

| Script | Job |
| --- | --- |
| `Remove-MBAM.ps1` | **Install command.** Stops the MBAM agent, uninstalls every installed version and clears orphaned Installed apps entries |
| `Detect-MBAM.ps1` | **Detection.** Detected when no version of MBAM is left |

## How to use them with Intune

1. Put `Remove-MBAM.ps1` in a folder and wrap it with the [Microsoft Win32 Content Prep Tool](https://github.com/microsoft/Microsoft-Win32-Content-Prep-Tool).
2. Create a Win32 app in Intune with these settings:

| Setting | Value |
| --- | --- |
| Install command | `powershell.exe -ExecutionPolicy Bypass -File .\Remove-MBAM.ps1` |
| Uninstall command | `cmd.exe /c exit 0` |
| Install behaviour | System |
| Detection rule | Use a custom detection script: `Detect-MBAM.ps1`. Run script as 32-bit process: No |

Because this app removes something, "installed" means MBAM has gone.

## How it works

- It finds MBAM by the name shown in Installed apps, in both the 64-bit and 32-bit lists.
- It disables and stops the `MBAMAgent` service first, so the agent cannot block or restart during removal.
- A genuine install is removed with `msiexec`. A verbose log is written to `C:\Windows\Temp\MBAM_Uninstall_<product code>.log`.
- An orphaned entry, where the product has gone but the Installed apps entry is still there, is deleted directly. This is the part most removal scripts miss.
- It checks again at the end and exits 1 if anything is left.

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Removed, or nothing to remove |
| 1 | Something matching MBAM is still there |
| Other | The `msiexec` exit code from a failed uninstall |

## Reuse them for another app

Change the Settings block at the top of both scripts:

```powershell
$App     = 'MBAM|BitLocker Administration and Monitoring'   # installed apps to remove (name shown in Installed apps)
$Service = 'MBAMAgent'                                       # agent service to stop first
```

`$App` is a pattern. The `|` means "or", so this matches any name containing either phrase.

## Good to know

- Removing MBAM does not decrypt drives. BitLocker stays on.
- Make sure recovery keys are backed up somewhere else first, such as Microsoft Entra ID, because MBAM stops escrowing them once it has gone.
- Test on a pilot group before a wide rollout. Provided as-is, with no warranty.

From [MERO Endpoint](https://meroendpoint.com).
