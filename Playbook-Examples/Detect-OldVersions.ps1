<#
.SYNOPSIS
    Detect Old Versions
.DESCRIPTION
    Remediations detection script.
    exit 1 = old copies remain beside the fixed version, so run the fix
    exit 0 = nothing for this package to do
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
$name    = 'Kestrel Viewer*'      # display name to look for
$minimum = [version]'8.4.2'       # first fixed version

$tail  = 'Microsoft\Windows\CurrentVersion\Uninstall\*'
$paths = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\$tail",
         "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\$tail"

# ---- Script ----
$apps = @(Get-ItemProperty $paths -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -like $name -and
                   ($_.DisplayVersion -as [version]) })

$old   = @($apps | Where-Object { [version]$_.DisplayVersion -lt $minimum })
$fixed = @($apps | Where-Object { [version]$_.DisplayVersion -ge $minimum })

if ($old.Count -eq 0) { Write-Output 'OK: no old versions'; exit 0 }
if ($fixed.Count -eq 0) {
    # Removing the only copy would break the user. The Win32 app fixes this.
    Write-Output 'SKIP: fixed version not installed yet'
    exit 0
}
Write-Output ('OLD: ' + (($old.DisplayVersion | Sort-Object) -join ', '))
exit 1
