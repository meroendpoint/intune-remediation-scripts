<#
.SYNOPSIS
    Test Update Readiness
.DESCRIPTION
    Why might this device refuse an update?
    Detection-only Remediation. exit 1 = at least one blocker was found.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
param([int]$MinFreeGB = 20, [int]$MaxUptimeDays = 14)

# ---- Script ----
$found = @()

$disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'"
$free = [math]::Round($disk.FreeSpace / 1GB)
if ($free -lt $MinFreeGB) { $found += "disk ${free}GB free" }

$boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
$days = [int]((Get-Date) - $boot).TotalDays
if ($days -gt $MaxUptimeDays) { $found += 'not restarted recently' }

$cv = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion'
$pending = @(
    "$cv\Component Based Servicing\RebootPending"
    "$cv\WindowsUpdate\Auto Update\RebootRequired"
)
if ($pending | Where-Object { Test-Path $_ }) { $found += 'restart pending' }

foreach ($svc in 'wuauserv', 'UsoSvc', 'BITS', 'wlidsvc') {
    $s = Get-Service $svc -ErrorAction SilentlyContinue
    if (-not $s) { $found += "$svc missing" }
    elseif ($s.StartType -eq 'Disabled') { $found += "$svc disabled" }
}

# An old WSUS setting is a common reason for cloud updates never arriving
$wu = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
if ((Get-ItemProperty $wu -ErrorAction SilentlyContinue).WUServer) {
    $found += 'WSUS server still set'
}

if ($found.Count -eq 0) { Write-Output 'OK: ready'; exit 0 }
Write-Output ('BLOCKED: ' + ($found -join '; '))
exit 1
