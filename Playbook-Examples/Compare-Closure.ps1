<#
.SYNOPSIS
    Compare Closure
.DESCRIPTION
    Sorts every in-scope device into one closure state.
    Scope.csv      DeviceName
    After.csv      DeviceName               (devices the rescan still flags)
    LastSeen.csv   DeviceName,LastSeen      (last successful scan, yyyy-MM-dd)
    Exceptions.csv DeviceName,Reference,Expires               (yyyy-MM-dd)
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
[CmdletBinding()]
param(
    [string]$Folder = '.',                        # where the four files are
    [Parameter(Mandatory)][datetime]$FixDate,     # day the fix reached devices
    [datetime]$Today = (Get-Date)
)

# ---- Script ----
$iso   = [cultureinfo]::InvariantCulture
$scope = Import-Csv (Join-Path $Folder 'Scope.csv')
$still = @((Import-Csv (Join-Path $Folder 'After.csv')).DeviceName)
$seen  = @{}
Import-Csv (Join-Path $Folder 'LastSeen.csv') | ForEach-Object {
    $seen[$_.DeviceName] =
        [datetime]::ParseExact($_.LastSeen, 'yyyy-MM-dd', $iso)
}
$exempt = @{}
Import-Csv (Join-Path $Folder 'Exceptions.csv') | ForEach-Object {
    $end = [datetime]::ParseExact($_.Expires, 'yyyy-MM-dd', $iso)
    if ($end -ge $Today.Date) { $exempt[$_.DeviceName] = $_.Reference }
}

$result = foreach ($d in $scope.DeviceName | Sort-Object -Unique) {
    $state =
        if     ($exempt.ContainsKey($d))       { 'Exception' }
        elseif (-not $seen.ContainsKey($d) -or
                $seen[$d] -le $FixDate)        { 'Not rescanned' }
        elseif ($still -contains $d)           { 'Still open' }
        else                                   { 'Verified closed' }
    [pscustomobject]@{ DeviceName = $d; State = $state }
}

$result | Export-Csv (Join-Path $Folder 'Closure.csv') -NoTypeInformation
$result | Group-Object State | Select-Object Name, Count
