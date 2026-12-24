<#
.SYNOPSIS
    Set Script Signature
.DESCRIPTION
    Signs every script in a folder, with a timestamp.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][string]$Thumbprint,
    [Parameter(Mandatory)][string]$TimestampServer   # from your CA
)

# ---- Script ----
$cert = Get-ChildItem Cert:\CurrentUser\My, Cert:\LocalMachine\My |
    Where-Object { $_.Thumbprint -eq $Thumbprint } | Select-Object -First 1
if (-not $cert) { throw 'Signing certificate not found' }

$bad = 0
foreach ($f in Get-ChildItem $Path -Filter *.ps1 -Recurse) {
    $r = Set-AuthenticodeSignature -FilePath $f.FullName -Certificate $cert `
        -HashAlgorithm SHA256 -TimestampServer $TimestampServer
    # Without a timestamp, the script stops being trusted with the certificate
    $ok = $r.Status -eq 'Valid' -and $r.TimeStamperCertificate
    Write-Output "$(if ($ok) { 'OK  ' } else { 'FAIL' }) $($f.Name)"
    if (-not $ok) { $bad++ }
}
exit [int]($bad -gt 0)
