<#
.SYNOPSIS
    Install App
.DESCRIPTION
    Win32 app wrapper. Runs as SYSTEM, no user interface.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
[CmdletBinding()]
param([string]$Msi = 'KestrelViewer-8.4.2-x64.msi')   # installer in the package

$logDir = Join-Path $env:ProgramData 'MERO\Logs'       # where the MSI log goes
$log    = Join-Path $logDir 'KestrelViewer-8.4.2-install.log'

# ---- Script ----
New-Item -ItemType Directory -Path $logDir -Force | Out-Null

$source = Join-Path $PSScriptRoot $Msi
if (-not (Test-Path -LiteralPath $source)) {
    Write-Output "Installer not found: $source"
    exit 2
}

$msiArgs = "/i `"$source`" /qn /norestart /L*v `"$log`""
$p = Start-Process msiexec.exe -ArgumentList $msiArgs -Wait -PassThru

# Hand the installer's own code back to Intune. Never replace it with 0.
Write-Output "msiexec finished with $($p.ExitCode)"
exit $p.ExitCode
