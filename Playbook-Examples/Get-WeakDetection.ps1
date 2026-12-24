<#
.SYNOPSIS
    Get Weak Detection
.DESCRIPTION
    Lists Win32 apps whose rules never check a version.
    Needs Microsoft.Graph.Authentication and DeviceManagementApps.Read.All
    Connect-MgGraph -Scopes DeviceManagementApps.Read.All
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
$uri = 'https://graph.microsoft.com/v1.0/deviceAppManagement/mobileApps' +
       "?`$filter=isof('microsoft.graph.win32LobApp')"

# ---- Script ----
$apps = @()
while ($uri) {
    $page = Invoke-MgGraphRequest -Method GET -Uri $uri
    $apps += $page.value
    $uri   = $page.'@odata.nextLink'      # large tenants return many pages
}

foreach ($app in $apps) {
    $rules = @($app.rules | Where-Object { $_.ruleType -eq 'detection' })
    $weak  = @($rules | Where-Object {
        $_.operationType -eq 'exists' -or
        ($_.'@odata.type' -like '*ProductCodeRule' -and
         -not $_.productVersion)
    })
    # All rules must be true, so one strong rule is enough
    if ($rules.Count -gt 0 -and $weak.Count -eq $rules.Count) {
        [pscustomobject]@{
            App   = $app.displayName
            Id    = $app.id
            Rules = ($weak | ForEach-Object {
                if ($_.fileOrFolderName) { "file: $($_.fileOrFolderName)" }
                elseif ($_.keyPath)      { "key: $($_.keyPath)" }
                else                     { 'product code, any version' }
            }) -join '; '
        }
    }
}
