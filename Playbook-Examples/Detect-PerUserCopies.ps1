<#
.SYNOPSIS
    Detect Per-User Copies
.DESCRIPTION
    Finds per-user copies in every local profile.
    Run as SYSTEM so that signed-out profiles are checked as well.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
$ProfileRoot = "$env:SystemDrive\Users"  # where profiles live
$RelativeExe = 'AppData\Local\Kestrel\KestrelViewer.exe'  # file inside each one
$Minimum     = [version]'8.4.2.0'  # first fixed version

# ---- Script ----
$hits = @(foreach ($p in Get-ChildItem $ProfileRoot -Directory -Force) {
    $exe = Join-Path $p.FullName $RelativeExe
    if (Test-Path -LiteralPath $exe) {
        $v = (Get-Item -LiteralPath $exe).VersionInfo.FileVersionRaw
        if ($v -lt $Minimum) { "$v" }
    }
})

if ($hits.Count -eq 0) { Write-Output 'OK: no old per-user copies'; exit 0 }

# Report versions and a count, not user names: output is stored in Intune
$versions = ($hits | Sort-Object -Unique) -join ', '
Write-Output "PER-USER: $($hits.Count) old copies ($versions)"
exit 1
