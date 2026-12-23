# Replace Node.js with Intune

Three short PowerShell scripts that make a complete Microsoft Intune Win32 app: install, uninstall and detection. Easy to reuse for other MSI-based apps.

| Script | Job |
| --- | --- |
| `Replace-NodeJs.ps1` | **Install.** Removes every installed version of Node.js, then installs the MSI in the same folder |
| `Remove-NodeJs.ps1` | **Uninstall.** Removes every installed version of Node.js |
| `Detect-NodeJs.ps1` | **Detection.** Detected when Node.js is installed at a version equal to or greater than the one you set |

## How to use them with Intune

1. Download the Node.js Windows MSI you want from [nodejs.org](https://nodejs.org/en/download).
2. Put the MSI, `Replace-NodeJs.ps1` and `Remove-NodeJs.ps1` in one folder. Keep only one MSI in it.
3. Open `Detect-NodeJs.ps1` and set `$MinVersion` to the version of your MSI, for example `'24.0.0'`.
4. Wrap the folder with the [Microsoft Win32 Content Prep Tool](https://github.com/microsoft/Microsoft-Win32-Content-Prep-Tool).
5. Create a Win32 app in Intune with these settings:

| Setting | Value |
| --- | --- |
| Install command | `powershell.exe -ExecutionPolicy Bypass -File .\Replace-NodeJs.ps1` |
| Uninstall command | `powershell.exe -ExecutionPolicy Bypass -File .\Remove-NodeJs.ps1` |
| Install behaviour | System |
| Detection rule | Use a custom detection script: `Detect-NodeJs.ps1`. Run script as 32-bit process: No |

When a new Node.js version comes out, swap the MSI and raise `$MinVersion` in the detection script. The install and uninstall scripts do not change.

## How detection works

`Detect-NodeJs.ps1` reads the installed version from the registry and compares it with `$MinVersion`.

- Equal to or greater: it writes `Detected <version>` and exits 0, which Intune reads as installed.
- Lower, or not installed: it exits 1, so Intune runs the install.
- If an old copy is still installed next to a new one, it is not detected until the old copy is gone.

## Reuse them for another app

Change the Settings block at the top of each script, and the process name on the `Stop-Process` line:

```powershell
$App       = '^Node\.js$'   # installed app to remove (name shown in Installed apps)
$Installer = '*.msi'        # installer in this folder (or a full name, e.g. node-v24.msi)
```

The app name is a pattern. `^` means the name starts here, `$` means it ends here, and `\.` is a real dot. So `'^Node\.js$'` matches exactly "Node.js". For an app with the version in its name, drop the `$`, for example `'^7-Zip'`.

## Good to know

- Install and uninstall close running `node` processes, so anything mid-build on the device is stopped.
- Only MSI installs are covered. Per-user copies installed through nvm or similar are left alone.
- Exit code 0 is success. 3010 means success, restart needed.
- Test on a pilot group before a wide rollout. Provided as-is, with no warranty.

From [MERO Endpoint](https://meroendpoint.com).
