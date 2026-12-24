<#
.SYNOPSIS
    Export Remediations
.DESCRIPTION
    Saves every Remediation to a Git folder.
    Uses the beta endpoint. Permission: DeviceManagementScripts.Read.All
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
param([Parameter(Mandatory)][string]$OutFolder)

$base = 'https://graph.microsoft.com/beta/deviceManagement' +
        '/deviceHealthScripts'
$utf8 = New-Object Text.UTF8Encoding($false)

# ---- Script ----
$uri = $base
$list = @()
while ($uri) {
    $page  = Invoke-MgGraphRequest -Method GET -Uri $uri
    $list += $page.value
    $uri   = $page.'@odata.nextLink'
}

foreach ($item in $list) {
    if ($item.isGlobalScript) { continue }      # Microsoft's own
    # The list leaves the script bodies out, so fetch each one by itself
    $s    = Invoke-MgGraphRequest -Method GET -Uri "$base/$($item.id)"
    $name = $s.displayName -replace '[^\w\-. ]', '_'
    $dir  = Join-Path $OutFolder $name
    New-Item -ItemType Directory -Path $dir -Force | Out-Null

    foreach ($part in 'detection', 'remediation') {
        $b64 = $s."$($part)ScriptContent"
        if (-not $b64) { continue }
        $raw  = [Convert]::FromBase64String($b64)
        $text = [Text.Encoding]::UTF8.GetString($raw)
        [IO.File]::WriteAllText((Join-Path $dir "$part.ps1"), $text, $utf8)
    }
    [ordered]@{
        id = $s.id; runAsAccount = $s.runAsAccount; runAs32Bit = $s.runAs32Bit
        enforceSignatureCheck = $s.enforceSignatureCheck
    } | ConvertTo-Json | Set-Content (Join-Path $dir 'settings.json')
    Write-Output "Saved $name"
}
