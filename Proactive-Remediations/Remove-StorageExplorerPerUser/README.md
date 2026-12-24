# Remove old per-user Azure Storage Explorer

A detection and remediation pair for Intune Remediations (formerly Proactive Remediations).

Azure Storage Explorer installs into the user's own profile by default, so old versions stay behind and vulnerability scanners keep flagging them. This pair removes the per-user copy when it is older than the version you set.

| Script | Job |
| --- | --- |
| `Detect-StorageExplorerPerUser.ps1` | **Detection.** Exits 1 and reports the version when the per-user copy is older than `$MinVersion`. Exits 0 with `Clean` otherwise |
| `Remove-StorageExplorerPerUser.ps1` | **Remediation.** Runs the app's own uninstaller, then clears the folder, the Installed apps entry and the Start menu shortcut |

## How to set it up in Intune

1. Deploy the machine-wide version of Azure Storage Explorer first if users still need it.
2. In the Intune admin centre go to **Devices > Scripts and remediations** and create a script package.
3. Upload the two scripts and use these settings:

| Setting | Value |
| --- | --- |
| Detection script file | `Detect-StorageExplorerPerUser.ps1` |
| Remediation script file | `Remove-StorageExplorerPerUser.ps1` |
| Run this script using the logged-on credentials | **Yes** |
| Enforce script signature check | No |
| Run script in 64-bit PowerShell | Yes |

4. Assign it to a pilot group and run it daily.

## How it works

- It runs as the signed-in user, because the Installed apps entry lives in that user's own registry.
- Detection compares the version of `StorageExplorer.exe` with `$MinVersion`. A copy at or above it is left alone.
- The remediation waits 15 seconds after the uninstaller, because the uninstaller hands off to a second process and returns early.
- It reports `Failed - exe still present` and exits 1 if the program could not be removed.

## Settings

```powershell
$App        = "$env:LOCALAPPDATA\Programs\Microsoft Azure Storage Explorer"   # per-user install folder
$MinVersion = '1.46.0'   # anything older is removed
```

Raise `$MinVersion` when a newer fixed version comes out.

## Good to know

- It only cleans the user who is signed in when it runs. Other users on a shared device are cleaned when they next sign in.
- Remediations needs a Windows licence that includes it, such as Windows Enterprise E3 or E5.
- Test on a pilot group before a wide rollout. Provided as-is, with no warranty.

From [MERO Endpoint](https://meroendpoint.com).
