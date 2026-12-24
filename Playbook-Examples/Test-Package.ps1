<#
.SYNOPSIS
    Test Package
.DESCRIPTION
    The checks a package must pass before anyone reviews it.
    Run it in the pipeline and on your own machine. exit 1 = do not merge.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
param([Parameter(Mandatory)][string]$Path)

# ---- Script ----
$problems = New-Object Collections.Generic.List[string]

foreach ($need in 'README.md', 'package.json', 'source', 'detect') {
    if (-not (Test-Path (Join-Path $Path $need))) {
        $problems.Add("Missing $need")
    }
}

$metaFile = Join-Path $Path 'package.json'
if (Test-Path $metaFile) {
    $meta = Get-Content $metaFile -Raw | ConvertFrom-Json
    foreach ($field in 'name', 'version', 'owner', 'installer', 'sha256') {
        if (-not $meta.$field) { $problems.Add("package.json has no $field") }
    }
    if ($meta.installer) {
        $file = Join-Path $Path "source/$($meta.installer)"
        if (-not (Test-Path $file)) {
            $problems.Add("Installer not found: $($meta.installer)")
        } elseif ((Get-FileHash $file).Hash -ne $meta.sha256) {
            $problems.Add('Installer hash does not match package.json')
        }
    }
}

$secret = '(?i)(password|secret|apikey|licen[cs]ekey)\s*=\s*["''][^"'']{6,}'
foreach ($ps in Get-ChildItem $Path -Filter *.ps1 -Recurse) {
    $err = $null; $tok = $null
    [void][Management.Automation.Language.Parser]::ParseFile(
        $ps.FullName, [ref]$tok, [ref]$err)
    foreach ($e in $err) { $problems.Add("$($ps.Name): $($e.Message)") }
    $body = Get-Content $ps.FullName -Raw
    if ($body -match $secret) { $problems.Add("$($ps.Name): possible secret") }
    if ($body -match '(?i)Restart-Computer|shutdown(\.exe)?\s+/r') {
        $problems.Add("$($ps.Name): restarts the device")
    }
}

if ($problems.Count) { $problems | ForEach-Object { "FAIL  $_" }; exit 1 }
'PASS  package is ready for review'
exit 0
