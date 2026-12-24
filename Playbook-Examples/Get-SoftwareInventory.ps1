<#
.SYNOPSIS
    Get Software Inventory
.DESCRIPTION
    Lists installed software from the three places Windows records it.
    Read-only. Run as SYSTEM or an administrator, in 64-bit PowerShell.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
[CmdletBinding()]
param([string]$NameLike = '*')     # show only names like this

$tail = 'Microsoft\Windows\CurrentVersion\Uninstall\*'
$sources = @(
    @{ Scope = 'Machine'; Arch = '64-bit'
       Path  = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\$tail" }
    @{ Scope = 'Machine'; Arch = '32-bit'
       Path  = "Registry::HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\$tail" }
    # Only profiles that are loaded right now appear under HKEY_USERS
    @{ Scope = 'User'; Arch = 'n/a'
       Path  = "Registry::HKEY_USERS\*\SOFTWARE\$tail" }
)

# ---- Script ----
foreach ($s in $sources) {
    Get-ItemProperty -Path $s.Path -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -and $_.DisplayName -like $NameLike } |
        ForEach-Object {
            [pscustomobject]@{
                Device    = $env:COMPUTERNAME
                Scope     = $s.Scope
                Arch      = $s.Arch
                Name      = $_.DisplayName
                Version   = $_.DisplayVersion
                Publisher = $_.Publisher
                Key       = $_.PSChildName
                Uninstall = $_.UninstallString
            }
        }
}
