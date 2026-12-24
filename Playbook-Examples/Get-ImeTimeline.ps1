<#
.SYNOPSIS
    Get IME Timeline
.DESCRIPTION
    One app's story from the Intune agent logs.
    Find the app ID in the admin centre: it is the GUID in the app's URL.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
param(
    [Parameter(Mandatory)][guid]$AppId,
    [string]$LogFolder =
        "$env:ProgramData\Microsoft\IntuneManagementExtension\Logs",
    [string[]]$Logs = @('AppWorkload*.log', 'AppActionProcessor*.log',
                        'IntuneManagementExtension*.log')
)

# ---- Script ----
# CMTrace format: <![LOG[text]LOG]!><time="10:15:01.123" date="12-24-2026"
$rx = '(?s)<!\[LOG\[(?<m>.*?)\]LOG\]!>' +
      '<time="(?<t>[\d:]+)[^"]*"\s+date="(?<d>[\d-]+)"'

$rows = foreach ($f in Get-ChildItem $LogFolder -Include $Logs -Recurse) {
    # Share the file: the agent keeps its log open while you read
    $fs = [IO.File]::Open($f.FullName, 'Open', 'Read', 'ReadWrite')
    $sr = New-Object IO.StreamReader($fs)
    try { $text = $sr.ReadToEnd() } finally { $sr.Dispose() }

    foreach ($m in [regex]::Matches($text, $rx)) {
        $msg = $m.Groups['m'].Value
        if ($msg -notmatch [regex]::Escape("$AppId")) { continue }
        $msg = $msg -replace '\s+', ' '
        [pscustomobject]@{
            Time = [datetime]::ParseExact(
                "$($m.Groups['d'].Value) $($m.Groups['t'].Value)",
                'MM-dd-yyyy HH:mm:ss', [cultureinfo]::InvariantCulture)
            Log  = $f.BaseName
            Text = $msg.Substring(0, [Math]::Min(160, $msg.Length))
        }
    }
}
$rows | Sort-Object Time
