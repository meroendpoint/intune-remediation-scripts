<#
.SYNOPSIS
    Remediate Old Versions
.DESCRIPTION
    Remediations fix script. Removes old MSI copies, keeps the fixed one.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        2.0
#>

# ---- Settings ----
$name    = 'Kestrel Viewer*'      # display name to look for
$minimum = [version]'8.4.2'       # first fixed version
$okCodes = 0, 1605, 3010          # done, already gone, done but needs restart

$tail  = 'Microsoft\Windows\CurrentVersion\Uninstall\*'
$paths = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\$tail",
         "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\$tail"

# ---- Script ----
$apps = @(Get-ItemProperty $paths -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -like $name -and
                   ($_.DisplayVersion -as [version]) })
$old   = @($apps | Where-Object { [version]$_.DisplayVersion -lt $minimum })
$fixed = @($apps | Where-Object { [version]$_.DisplayVersion -ge $minimum })

# Check again: the device may have changed since detection ran
if ($fixed.Count -eq 0) { Write-Output 'STOP: no fixed version'; exit 1 }

$failed = 0
foreach ($app in $old) {
    # Only act on MSI products, whose key name is a product code GUID
    if ($app.PSChildName -notmatch '^\{[0-9A-Fa-f-]{36}\}$') {
        Write-Output "MANUAL: $($app.DisplayVersion) is not an MSI"
        $failed++
        continue
    }
    $p = Start-Process msiexec.exe -Wait -PassThru `
        -ArgumentList "/x $($app.PSChildName) /qn /norestart"
    Write-Output "$($app.DisplayVersion): exit $($p.ExitCode)"
    if ($okCodes -notcontains $p.ExitCode) { $failed++ }
}
if ($failed -gt 0) { exit 1 }
exit 0
