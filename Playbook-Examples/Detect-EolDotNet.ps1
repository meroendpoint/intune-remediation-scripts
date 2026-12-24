<#
.SYNOPSIS
    Detect End-of-Life .NET
.DESCRIPTION
    Reports out-of-support .NET runtimes.
    Covers modern .NET only. .NET Framework is part of Windows: see the text.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
$Roots = @("$env:ProgramFiles\dotnet",
           "${env:ProgramFiles(x86)}\dotnet")    # where runtimes are installed
# Check against the .NET support policy page before every release
$SupportedMajors = @(10, 11)

# ---- Script ----
$eol = foreach ($root in $Roots) {
    $shared = Join-Path $root 'shared'
    if (-not (Test-Path -LiteralPath $shared)) { continue }
    foreach ($family in Get-ChildItem $shared -Directory) {
        foreach ($dir in Get-ChildItem $family.FullName -Directory) {
            $v = ($dir.Name -split '-')[0] -as [version]  # drops '-rc.1'
            if ($v -and $SupportedMajors -notcontains $v.Major) {
                "$($family.Name) $($dir.Name)"
            }
        }
    }
}

$eol = @($eol | Sort-Object -Unique)
if ($eol.Count -eq 0) { Write-Output 'OK: supported runtimes only'; exit 0 }
$text = 'EOL: ' + ($eol -join '; ')
# Intune keeps 2,048 characters of output, so trim it deliberately
Write-Output $text.Substring(0, [Math]::Min($text.Length, 2000))
exit 1
