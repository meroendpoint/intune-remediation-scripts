# Advanced hunting queries

KQL queries for Microsoft Defender advanced hunting. Each one finds a problem that a script in this repository fixes.

They only use the vulnerability management tables (`DeviceTvm...`) and `DeviceInfo`, so they work without the Defender for Endpoint Plan 2 event tables.

| Query | What it finds | Fix it with |
| --- | --- | --- |
| [`Find-AppVersions.kql`](Find-AppVersions.kql) | Every version of an app and how many devices are on each | [Replace-NodeJs](/Win32-Apps/Replace-NodeJs) pattern |
| [`Find-AppDevices.kql`](Find-AppDevices.kql) | Each device that has an app, with its version | Any Win32 app in [Win32-Apps](/Win32-Apps) |
| [`Find-CveExposure.kql`](Find-CveExposure.kql) | Devices exposed to one CVE, with the fix Defender recommends | Depends on the app |
| [`Find-VulnerableAppPaths.kql`](Find-VulnerableAppPaths.kql) | Vulnerable devices for an app, one row each, with install folders | [EndOfLife-DotNet](/Win32-Apps/EndOfLife-DotNet) |
| [`Find-OrphanedInstalls.kql`](Find-OrphanedInstalls.kql) | Installs that are only a leftover registry entry | [Remove-MBAM](/Win32-Apps/Remove-MBAM) |
| [`Find-PerUserInstalls.kql`](Find-PerUserInstalls.kql) | Apps installed inside a user profile, with the user name | [Proactive-Remediations](/Proactive-Remediations) |

## How to use them

1. In the Microsoft Defender portal go to **Hunting > Advanced hunting**.
2. Paste the whole query, comments included.
3. Change the Settings lines at the top, then select **Run query**.
4. Use **Export** to save the device list for an Intune group.

## One pattern for every query

1. A header saying what the query does and which tables it reads.
2. A **Settings** block. This is the only part you change.
3. A **Query** block that does the work.

```kql
// ---- Settings ----
let App = "python";                                      // part of the app name
let Platforms = dynamic(["Windows10", "Windows11"]);   // endpoints only, no servers
```

## Good to know

- There are no blank lines in the queries on purpose. Advanced hunting treats a blank line as the end of a query, so the Settings lines would be cut off.
- `Platforms` keeps servers out of the results. Add `"WindowsServer2022"` and so on if you want them.
- `DeviceTvmSoftwareEvidenceBeta` does not hold paths for every app. If a query returns nothing, check the device with a detection script instead.
- Results are only as fresh as the device's last Defender scan.

From [MERO Endpoint](https://meroendpoint.com).
