<#
.SYNOPSIS
    Uninstall App
.DESCRIPTION
    Removes one machine-wide app by its uninstall key name.
    KeyName is the ID shown in each guide: a product code or a vendor's key.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
param(
    [Parameter(Mandatory)][string]$KeyName,
    [string]$SilentSwitches        # only for installers with their own rules
)

# ---- Script ----
$tail = 'Microsoft\Windows\CurrentVersion\Uninstall'
$app = "HKLM:\SOFTWARE\$tail\$KeyName",
       "HKLM:\SOFTWARE\WOW6432Node\$tail\$KeyName" |
    ForEach-Object { Get-ItemProperty $_ -ErrorAction SilentlyContinue } |
    Select-Object -First 1
if (-not $app) { Write-Output "Not installed: $KeyName"; exit 0 }

$isMsi = $KeyName -match '^\{[0-9A-Fa-f-]{36}\}$'
if ($isMsi -and $app.WindowsInstaller -eq 1) {
    $exe = 'msiexec.exe'
    $arguments = "/x $KeyName /qn /norestart"
} else {
    # Prefer the vendor's own silent command when there is one
    $cmd = if ($app.QuietUninstallString) { $app.QuietUninstallString }
           else { "$($app.UninstallString) $SilentSwitches" }
    if (-not $app.QuietUninstallString -and -not $SilentSwitches) {
        Write-Output 'STOP: no silent command known. It would wait.'
        exit 2
    }
    # Split "C:\path\setup.exe" /switches, with or without the quotes
    if ($cmd -match '^\s*"([^"]+)"\s*(.*)$' -or
        $cmd -match '^\s*(.+?\.exe)\s*(.*)$') {
        $exe, $arguments = $Matches[1, 2]
    } else { Write-Output "STOP: cannot read command: $cmd"; exit 3 }
}

$start = @{ FilePath = $exe; Wait = $true; PassThru = $true }
if ($arguments.Trim()) { $start.ArgumentList = $arguments.Trim() }
$p = Start-Process @start
Write-Output "$($app.DisplayName): exit $($p.ExitCode)"
exit $p.ExitCode
