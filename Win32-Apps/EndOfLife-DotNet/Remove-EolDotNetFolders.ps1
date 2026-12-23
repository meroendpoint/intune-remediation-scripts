<#
.SYNOPSIS
    Remove End-of-Life .NET Runtime Folders
.DESCRIPTION
    Runs after the uninstall. Removes any end-of-life version folders
    left under dotnet\shared, which the scanner still reads.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           23/12/2026
    Version:        1.0
#>

$eol = '(2\.1|3\.1|5\.0|6\.0|7\.0)\.\d+'

foreach ($root in $env:ProgramFiles, ${env:ProgramFiles(x86)}) {
    Get-ChildItem "$root\dotnet\shared\*\*" -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match "^$eol" } |
        Remove-Item -Recurse -Force
}
