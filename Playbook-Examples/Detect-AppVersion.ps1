<#
.SYNOPSIS
    Detect App Version
.DESCRIPTION
    Win32 detection by uninstall key and version.
    Edit the two values for each app. The guides in Volume 3 supply them.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
$keyName = '7-Zip'
$minimum = [version]'26.06'

# ---- Script ----
$tail = 'Microsoft\Windows\CurrentVersion\Uninstall'
$found = "HKLM:\SOFTWARE\$tail\$keyName",
         "HKLM:\SOFTWARE\WOW6432Node\$tail\$keyName" |
    ForEach-Object {
        (Get-ItemProperty $_ -ErrorAction SilentlyContinue).DisplayVersion
    } |
    ForEach-Object {
        # Keep the leading number: '3.2.8-1' and '26.06 beta' become versions
        if ($_ -match '^\d+(\.\d+){1,3}') { [version]$Matches[0] }
    } |
    Sort-Object -Descending

if ($found -and @($found)[0] -ge $minimum) {
    Write-Output "Detected $(@($found)[0])"
    exit 0
}
exit 1
