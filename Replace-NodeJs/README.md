# Replace-NodeJs.ps1

Removes every installed version of Node.js from a Windows device, then installs the MSI that sits in the same folder as the script. Built for a Microsoft Intune Win32 app, and easy to reuse for other MSI-based apps.

## What it does

1. Closes any running `node` process.
2. Finds every Node.js install in the registry (64-bit and 32-bit) and removes it silently.
3. Installs the `.msi` file in the script's folder and returns its exit code to Intune.

## How to use it with Intune

1. Download the Node.js Windows MSI you want from [nodejs.org](https://nodejs.org/en/download).
2. Put the MSI and `Replace-NodeJs.ps1` in one folder. Keep only one MSI in it.
3. Wrap the folder with the [Microsoft Win32 Content Prep Tool](https://github.com/microsoft/Microsoft-Win32-Content-Prep-Tool).
4. Create a Win32 app in Intune with these settings:

| Setting | Value |
| --- | --- |
| Install command | `powershell.exe -ExecutionPolicy Bypass -File .\Replace-NodeJs.ps1` |
| Uninstall command | `msiexec /x "node-vXX.X.X-x64.msi" /qn /norestart` (use your MSI's file name) |
| Install behaviour | System |
| Detection rule | File `C:\Program Files\nodejs\node.exe`, version greater than or equal to the version you packaged |

When a new Node.js version comes out, swap the MSI and raise the version in the detection rule. The script does not change.

## Reuse it for another app

Change the two settings at the top, and the process name on the `Stop-Process` line:

```powershell
$Remove  = '^Node\.js$'   # installed app to remove (name shown in Installed apps)
$Install = '*.msi'        # installer in this folder (or a full name, e.g. node-v24.msi)
```

`$Remove` is a pattern. `^` means the name starts here, `$` means it ends here, and `\.` is a real dot. So `'^Node\.js$'` matches exactly "Node.js". For an app with the version in its name, drop the `$`, for example `'^7-Zip'`.

## Good to know

- It closes running `node` processes, so anything mid-build on the device is stopped.
- It only removes MSI installs. Per-user copies installed through nvm or similar are left alone.
- Exit code 0 is success. 3010 means success, restart needed.
- Test on a pilot group before a wide rollout. Provided as-is, with no warranty.

From [MERO Endpoint](https://meroendpoint.com).
