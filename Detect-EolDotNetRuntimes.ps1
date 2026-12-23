<#
.SYNOPSIS
    Detect End-of-Life .NET Runtimes
.DESCRIPTION
    Detection script for an Intune Win32 removal app. Checks the registry
    and the dotnet\shared folders for end-of-life .NET runtimes.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           23/12/2026
    Version:        1.0
#>

$eol   = '(2\.1|3\.1|5\.0|6\.0|7\.0)\.\d+'
$names = '^Microsoft (\.NET( Core)? Runtime|ASP\.NET Core|Windows Desktop Runtime)'
$found = @()

# 1. Installed programs, 64-bit and 32-bit
$keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
$found += Get-ItemProperty $keys -ErrorAction SilentlyContinue |
    Where-Object { $_.DisplayName -match $names -and $_.DisplayName -match " $eol" }

# 2. The folders the scanner reads
foreach ($root in $env:ProgramFiles, ${env:ProgramFiles(x86)}) {
    $found += Get-ChildItem "$root\dotnet\shared\*\*" -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match "^$eol" }
}

if ($found) { exit 1 }            # still there
Write-Output 'confirmed'; exit 0  # clean
