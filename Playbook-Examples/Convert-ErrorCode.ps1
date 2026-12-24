<#
.SYNOPSIS
    Convert Error Code
.DESCRIPTION
    Shows one error code in every form you may meet.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           24/12/2026
    Version:        1.0
#>

# ---- Settings ----
param([Parameter(Mandatory)][string]$Code)

# ---- Script ----
$t = $Code.Trim()
if ($t -match '^0x[0-9A-Fa-f]{1,8}$') {
    $n = [Convert]::ToUInt32($t.Substring(2), 16)
} elseif ($t -match '^-?\d+$') {
    # Mask to 32 bits so that negative log values convert correctly
    $n = [uint32]([int64]$t -band 4294967295L)
} else {
    throw "Not a code I recognise: $Code"
}

$signed = [BitConverter]::ToInt32([BitConverter]::GetBytes($n), 0)
$isWin32 = ($n -shr 16) -eq 0x8007      # 0x8007xxxx wraps a Win32 error
[pscustomobject]@{
    Hex       = '0x{0:X8}' -f $n
    Signed    = $signed
    Win32Code = $(if ($isWin32) { $n -band 0xFFFF })
    Meaning   = $(if ($isWin32) {
        ([ComponentModel.Win32Exception][int]($n -band 0xFFFF)).Message })
}
