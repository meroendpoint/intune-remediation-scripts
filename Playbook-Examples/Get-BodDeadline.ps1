<#
.SYNOPSIS
    Get BOD Deadline
.DESCRIPTION
    CISA BOD 26-04 response time for one vulnerability.
    Follows the 16-row table in Chapter 39. Check it against cisa.gov.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
param(
    [Parameter(Mandatory)][bool]$PubliclyExposed,
    [Parameter(Mandatory)][bool]$InKev,
    [Parameter(Mandatory)][bool]$Automatable,
    [Parameter(Mandatory)][ValidateSet('Total', 'Partial')][string]$Impact
)

# ---- Script ----
$total  = $Impact -eq 'Total'
$triage = $false

if ($InKev) {
    # Exposed: total control or automation gives 3 days. Inside: needs both
    $fast   = if ($PubliclyExposed) { $total -or $Automatable }
              else                  { $total -and $Automatable }
    $days   = if ($fast) { 3 } else { 14 }
    $triage = $fast -and $total
} elseif ($PubliclyExposed) {
    $days = if ($total -and $Automatable) { 3 }
            elseif ($total -or $Automatable) { 14 }
            else { 60 }
} else {
    $days = if ($Automatable) { 60 } else { $null }    # next system upgrade
}

[pscustomobject]@{
    Days     = $days
    Deadline = $(if ($days) { "$days days" } else { 'Next system upgrade' })
    Triage   = $triage
}
