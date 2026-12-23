# Remove per-user installs of Zoom and Firefox

A detection and remediation pair for Intune Remediations (formerly Proactive Remediations).

Zoom and Firefox are often installed into a user's own profile, where a normal Intune app cannot see them. Vulnerability scanners still flag them. This pair finds those copies in every user profile on the device and removes them.

| Script | Job |
| --- | --- |
| `Detect-PerUserApps.ps1` | **Detection.** Exits 1 and lists the paths when a per-user copy is found. Exits 0 with `Clean` when none are |
| `Remove-PerUserApps.ps1` | **Remediation.** Closes the per-user copy if it is running, then removes its program folder |

## How to set it up in Intune

1. Deploy the machine-wide version of each app first, so users are not left without it.
2. In the Intune admin centre go to **Devices > Scripts and remediations** and create a script package.
3. Upload the two scripts and use these settings:

| Setting | Value |
| --- | --- |
| Detection script file | `Detect-PerUserApps.ps1` |
| Remediation script file | `Remove-PerUserApps.ps1` |
| Run this script using the logged-on credentials | No |
| Enforce script signature check | No |
| Run script in 64-bit PowerShell | Yes |

4. Assign it to a pilot group and run it daily.

## How it works

- It checks every profile under `C:\Users`, not just the signed-in user.
- It only closes Zoom or Firefox when it is running from a user profile. A machine-wide install keeps running.
- Firefox bookmarks and Zoom settings are kept. They live in a different folder.

## Reuse it for another app

Add a line to `$Apps` in **both** scripts. Each line is the path to the app's main `.exe`, relative to the user profile:

```powershell
$Apps = 'AppData\Roaming\Zoom\bin\Zoom.exe',
        'AppData\Local\Mozilla Firefox\firefox.exe'
```

The remediation removes the folder that holds that `.exe`.

## Good to know

- It removes the program files only. The Start menu shortcut and the entry in that user's Installed apps list are left behind, and some scanners read that entry.
- Remediations needs a Windows licence that includes it, such as Windows Enterprise E3 or E5.
- Test on a pilot group before a wide rollout. Provided as-is, with no warranty.

From [MERO Endpoint](https://meroendpoint.com).
