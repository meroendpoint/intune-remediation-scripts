<#
.SYNOPSIS
    Find KEV Match
.DESCRIPTION
    Joins a scanner export to CISA KEV and EPSS, on an admin workstation.
    The export needs CveId and DeviceName columns; rename yours to match.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        2.0
#>

# ---- Settings ----
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$FindingsCsv,
    [Parameter(Mandatory)][string]$KevJson,   # downloaded KEV catalogue
    [Parameter(Mandatory)][string]$EpssCsv    # downloaded, unzipped EPSS file
)

# ---- Script ----
$kev = @{}
(Get-Content $KevJson -Raw | ConvertFrom-Json).vulnerabilities |
    ForEach-Object { $kev[$_.cveID] = $_ }

# The EPSS file starts with a '#model_version' comment line: skip it
$epss = @{}
Get-Content $EpssCsv | Where-Object { $_ -notlike '#*' } |
    ConvertFrom-Csv | ForEach-Object { $epss[$_.cve] = [double]$_.epss }

Import-Csv $FindingsCsv | Group-Object CveId | ForEach-Object {
    $hit = $kev[$_.Name]
    [pscustomobject]@{
        CveId      = $_.Name
        Devices    = @($_.Group.DeviceName | Sort-Object -Unique).Count
        InKev      = [bool]$hit
        Ransomware = $(if ($hit) { $hit.knownRansomwareCampaignUse })
        Epss       = $epss[$_.Name]      # blank means no score, not zero
    }
} | Sort-Object @{ e = 'InKev'; Descending = $true },
                @{ e = 'Epss';  Descending = $true },
                @{ e = 'Devices'; Descending = $true }
