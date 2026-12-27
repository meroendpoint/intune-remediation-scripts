<#
.SYNOPSIS
    MERO Deploy Studio
.DESCRIPTION
    Builds, checks, tests and wraps MERO Deploy packages for Intune.

    New package:      makes the folder and script from an installer
    Update:           moves a package to a new version and keeps your changes
    Removal package:  takes an app off, with nothing to install
    Check:            finds problems and says how to fix them
    Edit script:      change the settings and add common steps without writing code
    MSI properties:   change what an .msi installs with, and save it in an .mst
    Test in Sandbox:  installs and uninstalls it in a throwaway Windows
    Wrap for Intune:  makes the .intunewin file with Microsoft's own tool
    Recipe:           a handover document with the MERO logo and yours
    Remediation:      Intune Remediations scripts that clear up old versions
    Remember app:     keeps the switches of your own apps in My apps.csv for next time
    Help:             press F1

    New packages use one name and one layout:
    Vendor_Product_v1.2.3_x64_r1\
      Source\      the vendor's installer, untouched, and its SHA-256
      Package\     the script, logo and Files folder (this is what gets wrapped)
      Detection\   Detect.ps1
      Output\      the .intunewin, check report and Intune details
      Docs\        the recipe
      Remediation\ scripts for Intune Remediations, if you make them
      Install.cmd and Uninstall.cmd   double-click to run the script on this PC

    Double-click MERO-Deploy-Studio.cmd, or drag a package folder onto it.
    The first run swaps the .cmd for a 'MERO Deploy Studio' shortcut with the logo.
    If you move the folder and the shortcut stops working, run the .cmd in Template once.
    Nothing is ever installed on this PC.

    No window:  powershell.exe -ExecutionPolicy Bypass -File Template\MERO-Deploy-Studio.ps1 -Folder C:\Package -Report C:\Temp\Report.html
                Checks only, saves the report and exits with 1 if anything failed
                Point it at a folder of packages to check them all
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           27/12/2026
    Version:        7.7
#>

param([string]$Folder, [string]$Report)

$Own     = 'MERO-Deploy-Studio.ps1', 'MERO-Deploy-Studio.cmd', 'MERO Deploy Studio.lnk', 'MERO-Deploy-Check.ps1', 'Check-Package.cmd', 'IntuneWinAppUtil.exe'    # never part of a package
$Main    = Split-Path $PSScriptRoot    # Studio's own folder, this script lives in Template
$Junk    = '.intunewin', '.log', '.tmp', '.bak', '.zip'
$NameFormat = '{Vendor}_{Product}_v{Version}_{Arch}_r{Revision}'    # change this to use your own naming standard
$ToolUrl = 'https://github.com/microsoft/Microsoft-Win32-Content-Prep-Tool/raw/master/IntuneWinAppUtil.exe'
$Rows    = New-Object Collections.ArrayList    # one row per check
$Intune  = New-Object Collections.ArrayList    # what to type into Intune

# The matching rules live in the deployment script, so Studio, the scripts it makes and the package always agree
$Shared = @{}
foreach ($Part in [Management.Automation.Language.Parser]::ParseInput([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'MERO-Deploy-App.ps1')), [ref]$null, [ref]$null).EndBlock.Statements) {
    if ($Part -is [Management.Automation.Language.FunctionDefinitionAst]) { $Shared[$Part.Name] = $Part.Extent.Text }
}
. ([scriptblock]::Create("$($Shared['Test-AppName'])`n$($Shared['Hide-Value'])"))
$Matching = "$($Shared['Get-Ver'])`n`n$($Shared['Test-AppName'])"

function Hide-Secret($Text) {           # spots what looks like a password or licence key in ordinary text, for the report. Command lines go through Hide-Value, which hides every value it does not know
    $Name = '(?:\w*(?:key|password|passwd|passcode|pwd|pword|passphrase|token|secret|serial|licen[cs]e|credential|activation|enrol|regcode|auth|connection_?string)\w*|\w*_?(?:pass|psw|pin|pid|cid|pw|otp|sig))'
    $Out  = "$Text" -replace "(?i)((?<![\w])(?!\w*(?:accept|agree|terms))$Name\s*[=:]\s*|(?<=^|[\s'`"])[/-]{1,2}$Name\s+(?=[^\s/-]))(`"[^`"]*`"|'[^']*'|\S+)", '$1***'
    $Out  = $Out -replace '(?<=://)[^/\s:@"]+:[^/\s@"]+(?=@)', '***'    # https://name:password@server
    $Out  = $Out -replace '(?<![\w{.\\/-])(?=[\w-]*\d)[A-Za-z0-9]{4,12}(?:-[A-Za-z0-9]{4,12}){2,}(?![\w}.\\/-])', '***'    # shaped like a key, whatever it is called
    $Out -replace '(?<=[=:]["'']?)(?=[^\s"'']*\d)(?=[^\s"'']*[A-Za-z])[A-Za-z0-9+/_-]{20,}={0,2}(?=["''\s]|$)', '***'      # a long run of letters and numbers
}

function Add($State, $Text, $Fix) { [void]$Rows.Add([pscustomobject]@{ State = $State; Group = $script:Group; Text = Hide-Secret $Text; Fix = $Fix }) }
function Add-Intune($Name, $Value) { [void]$Intune.Add([pscustomobject]@{ Name = $Name; Value = $Value }) }
function Html($Text) { [Net.WebUtility]::HtmlEncode($Text) -replace '(\$[A-Za-z]\w*)', '<code>$1</code>' }
function Get-VerText($Text) { if ("$Text" -replace ',\s*', '.' -match '\d+(\.\d+){1,3}') { $Matches[0] } }    # the first version number in some text
function Get-Ver($Text) { try { [version](Get-VerText $Text) } catch { } }
function Test-Version($Text) { "$Text" -match '^\d{1,40}(\.\d{1,40}){1,3}$' }    # typed exactly as Windows needs it, so v3.0 and 3.0-beta are not
function Test-Branch($Text) { "$Text" -match '^(\d+(\.\d+){0,2}( (x64|x86|arm64))?)?$' }
function Get-Entry($Name, $Version) { [pscustomobject]@{ DisplayName = $Name; DisplayVersion = $Version } }    # as Add or Remove Programs would list it

# Paths are [string] here because Windows Installer refuses the wrapped ones that Join-Path gives
$MsiTrouble = New-Object Collections.ArrayList    # what went wrong reading .msi files, so a check never passes on something it could not read
function Close-Com($All) { foreach ($One in $All) { if ($null -ne $One -and [Runtime.InteropServices.Marshal]::IsComObject($One)) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($One) } } }    # lets go of the .msi straight away, or the next read of it can fail

function Get-MsiRows([string]$Path, $Query, $Columns, [string]$Mst) {    # the rows of a table in an .msi, each one a list of text values. $Mst = see it with that transform applied
    $Msi = $Db = $View = $Row = $Look = $Has = $null
    $Table = if ($Query -match 'FROM `?(\w+)') { $Matches[1] }
    try {
        $Msi  = New-Object -ComObject WindowsInstaller.Installer
        $Db   = $Msi.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $Msi, @($Path, 0))
        if ($Mst) { try { [void]$Db.GetType().InvokeMember('ApplyTransform', 'InvokeMethod', $null, $Db, @($Mst, 63)) } catch { [void]$MsiTrouble.Add("the transform $(Split-Path $Mst -Leaf)") } }    # 63 = do not stop at small differences
        $Look = $Db.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $Db, "SELECT ``Name`` FROM ``_Tables`` WHERE ``Name`` = '$Table'")
        [void]$Look.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $Look, $null)
        $Has  = $Look.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $Look, $null)
        if (-not $Has) { return }      # an .msi does not need every table, so this is not a problem
        $View = $Db.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $Db, $Query)
        [void]$View.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $View, $null)
        while ($Row = $View.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $View, $null)) {
            , @(1..$Columns | ForEach-Object { $Row.GetType().InvokeMember('StringData', 'GetProperty', $null, $Row, $_) })
            Close-Com $Row
        }
    }
    catch { [void]$MsiTrouble.Add("the $Table table") }
    finally { Close-Com $Row, $View, $Has, $Look, $Db, $Msi }
}

function Get-MsiValue([string]$Path, $Name) { Get-MsiRows $Path "SELECT ``Value`` FROM ``Property`` WHERE ``Property`` = '$Name'" 1 | ForEach-Object { $_[0] } | Select-Object -First 1 }    # reads a property such as ProductName from an .msi

function Test-MsiTransform([string]$Path, [string]$Mst) {    # true if the .mst goes onto this .msi cleanly
    $Msi = $Db = $null
    try {
        $Msi = New-Object -ComObject WindowsInstaller.Installer
        $Db  = $Msi.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $Msi, @($Path, 0))
        [void]$Db.GetType().InvokeMember('ApplyTransform', 'InvokeMethod', $null, $Db, @($Mst, 0))
        $true
    } catch { $false } finally { Close-Com $Db, $Msi }
}

$MsiPair = '(?<!\w)([A-Z][A-Z0-9_]*)=("[^"]*"|\S+)'    # one NAME=value in the install box

function New-MsiTransform([string]$Path, [string]$Settings, [string]$Mst, [string]$Base, $Change, $Drop) {    # makes an .mst that holds settings such as 'INSTALLLEVEL=3 INSTALLDIR="C:\App"', or the names and values in $Change. $Base = an .mst to add them to. $Drop = shortcuts to leave out
    if ($null -eq $Change) {
        $Change = @{}
        foreach ($Pair in [regex]::Matches($Settings, $MsiPair)) { $Change[$Pair.Groups[1].Value] = $Pair.Groups[2].Value.Trim('"') }
        if (-not $Change.Count) { throw 'There are no NAME=value settings to put in a transform. Put some in the install box first (Edit script), such as INSTALLLEVEL=3.' }
    }
    $Copy = Join-Path $env:TEMP "MERO-$([guid]::NewGuid()).msi"
    $Made = [IO.Path]::ChangeExtension($Copy, '.mst')
    Copy-Item -LiteralPath $Path $Copy
    Set-ItemProperty -LiteralPath $Copy IsReadOnly $false
    $Call = {
        param($On, $Name, $With)
        $Raw = New-Object object[] @($With).Count    # each value without PowerShell's wrapper
        for ($i = 0; $i -lt $Raw.Length; $i++) { if ($null -ne @($With)[$i]) { $Raw[$i] = @($With)[$i].PSObject.BaseObject } }
        $On.GetType().InvokeMember($Name, 'InvokeMethod', $null, $On, $(if ($null -ne $With) { , $Raw }))
    }
    try {
        $Msi = New-Object -ComObject WindowsInstaller.Installer
        $New = & $Call $Msi 'OpenDatabase' @($Copy, 1)    # 1 = open it to change
        if ($Base) { [void](& $Call $New 'ApplyTransform' @($Base, 63)) }    # keep what it already changes
        $Ask = {
            param($Sql, $Words)    # each ? in $Sql is filled from $Words, so a value can hold any character
            $Row = & $Call $Msi 'CreateRecord' @(, @($Words).Count)
            for ($i = 1; $i -le @($Words).Count; $i++) { [void]$Row.GetType().InvokeMember('StringData', 'SetProperty', $null, $Row, [object[]]($i, [string]@($Words)[$i - 1])) }
            $View = & $Call $New 'OpenView' $Sql
            [void](& $Call $View 'Execute' @(, $Row))
            [void](& $Call $View 'Close' $null)
            Close-Com $View, $Row
        }
        foreach ($Name in $Change.Keys) {
            & $Ask 'DELETE FROM `Property` WHERE `Property` = ?' @($Name)
            if ("$($Change[$Name])") { & $Ask 'INSERT INTO `Property` (`Property`, `Value`) VALUES (?, ?)' @($Name, $Change[$Name]) }    # a blank one takes the setting out. An .msi cannot hold a blank one
        }
        foreach ($Name in $Drop | Where-Object { $_ }) { & $Ask 'DELETE FROM `Shortcut` WHERE `Shortcut` = ?' @($Name) }
        [void](& $Call $New 'Commit' $null)
        $Old = & $Call $Msi 'OpenDatabase' @($Path, 0)
        if (-not (& $Call $New 'GenerateTransform' @($Old, $Made))) { throw 'The .msi already has those settings, so there is nothing to put in a transform. To stop using one, clear the Transform box in Edit script.' }
        [void](& $Call $New 'CreateTransformSummaryInfo' @($Old, $Made, 0, 0))
        $View = $New = $Old = $Msi = $null
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()
        # Read it back before it is used. Some .msi files are faulty inside, and changing one setting then wipes another
        $Want = Get-MsiProperty $Path $Base
        foreach ($Name in $Change.Keys) { if ("$($Change[$Name])") { $Want[$Name] = "$($Change[$Name])" } else { $Want.Remove($Name) } }
        $Got  = Get-MsiProperty $Path $Made
        $Bad  = @(@($Want.Keys) + @($Got.Keys) | Sort-Object -Unique | Where-Object { $Want[$_] -cne $Got[$_] })
        if ($Bad) { throw "Not saved. This .msi has a fault inside it, so these changes would also have altered $($Bad -join ', '). Put the settings in the install box instead, or ask the vendor for a new .msi." }
        Copy-Item -LiteralPath $Made $Mst -Force -ErrorAction Stop
    }
    finally {
        $View = $New = $Old = $Msi = $null
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()    # lets go of the copy so it can be deleted
        Remove-Item -LiteralPath $Copy, $Made -Force -ErrorAction SilentlyContinue
    }
}

$MsiLocked = 'ProductCode', 'ProductVersion', 'ProductName', 'ProductLanguage', 'UpgradeCode'    # who the app is. Changing one breaks detection, updates or the uninstall
$UpdateOn  = '^((ENABLE_?|ALLOW_?)?(AUTO(MATIC)?_?(SOFTWARE_?)?UPDATES?|UPDATE_?CHECK(ER)?|CHECK_?(FOR_?)?UPDATES?|AUTO_?UPDATE_?CHECK)(_?ENABLED)?|(ENABLE|ALLOW)_?UPDATES?)$'    # names that vendors give the setting, 0 = off
$UpdateOff = '^((DISABLE|NO|SKIP)_?(AUTO(MATIC)?_?)?(SOFTWARE_?)?UPDATES?(_?CHECK)?S?|DISABLE_?CHECK_?(FOR_?)?UPDATES?)$'                                                      # and the ones that work the other way, 1 = off

function New-Names { New-Object Collections.Hashtable ([StringComparer]::Ordinal) }    # to an .msi, InstallDir and INSTALLDIR are two different names

function Get-MsiProperty($Path, $Mst) {    # the Property table, as names and values
    $All = New-Names
    Get-MsiRows $Path 'SELECT `Property`, `Value` FROM `Property`' 2 $Mst | ForEach-Object { $All[$_[0]] = $_[1] }
    $All
}

function Get-MsiDesktop($Path, $Mst) {    # the shortcuts it puts on the desktop
    $Desk = @{}
    $Dirs = @(Get-MsiRows $Path 'SELECT `Directory`, `Directory_Parent` FROM `Directory`' 2 $Mst)
    foreach ($One in $Dirs) { if ($One[0] -cmatch '^DesktopFolder(\.|$)') { $Desk[$One[0]] = $true } }
    do { $More = @($Dirs | Where-Object { $_[1] -and $Desk[$_[1]] -and -not $Desk[$_[0]] }); foreach ($One in $More) { $Desk[$One[0]] = $true } } while ($More)    # and the folders inside it
    $Desk['DesktopFolder'] = $true
    @(Get-MsiRows $Path 'SELECT `Shortcut`, `Directory_` FROM `Shortcut`' 2 $Mst | Where-Object { $Desk[$_[1]] } | ForEach-Object { $_[0] })
}

function Get-MsiUpdate($Props) {    # the auto-update settings it has, and the value that turns each one off
    $Off   = New-Names
    $Names = @($Props.Keys) + @("$($Props.SecureCustomProperties)" -split ';' | Where-Object { $_ }) | Select-Object -Unique
    foreach ($Name in $Names) {
        $Not = $Name -match $UpdateOff
        if (-not $Not -and $Name -notmatch $UpdateOn) { continue }
        $Off[$Name] = switch -regex ("$($Props[$Name])".Trim()) { '^(true|false)$' { ('false', 'true')[[int]$Not] } '^(yes|no)$' { ('no', 'yes')[[int]$Not] } '^(on|off)$' { ('off', 'on')[[int]$Not] } default { ('0', '1')[[int]$Not] } }    # written the way this .msi writes it
    }
    $Off
}

function Get-MsiFolder($Path, $Props, $Mst) {    # the name of the setting for the install folder, if it has one that can be set
    $Dirs = @(Get-MsiRows $Path 'SELECT `Directory` FROM `Directory`' 1 $Mst | ForEach-Object { $_[0] })
    @(@($Props.WIXUI_INSTALLDIR, 'INSTALLDIR', 'INSTALLFOLDER', 'APPDIR', 'APPLICATIONFOLDER', 'INSTALLLOCATION', 'INSTALL_ROOT', 'INSTALLROOT') | Where-Object { $_ -and $_ -cmatch '^[A-Z_][A-Z0-9_.]*$' -and $_ -cin $Dirs })[0]
}

function Get-MstNote($Path, $Mst) {    # what a transform changes in the Property table and on the desktop, in words. Names only, because a value can be a key
    $Was  = Get-MsiProperty $Path
    $Now  = Get-MsiProperty $Path $Mst
    $Sets = @($Now.Keys | Where-Object { $Now[$_] -cne $Was[$_] } | Sort-Object)
    $Gone = @($Was.Keys | Where-Object { -not $Now.ContainsKey($_) } | Sort-Object)
    $Desk = @(Get-MsiDesktop $Path).Count - @(Get-MsiDesktop $Path $Mst).Count
    $(if ($Sets) { "It sets $($Sets -join ', ')" }), $(if ($Gone) { "It takes out $($Gone -join ', ')" }), $(if ($Desk -gt 0) { 'It leaves out the desktop shortcut' }) | Where-Object { $_ }
}

function Get-MsiFacts($Path, $InstallArgs, $Mst) {    # what a silent install of this .msi would do, and what it needs beside it
    $Level = if ($InstallArgs -match 'INSTALLLEVEL="?(\d+)') { [int]$Matches[1] } else { [int](Get-MsiRows $Path 'SELECT `Value` FROM `Property` WHERE `Property` = ''INSTALLLEVEL''' 1 $Mst | ForEach-Object { $_[0] } | Select-Object -First 1) }
    if ($Level -lt 1) { $Level = 1 }    # the level Windows Installer uses when the .msi sets none
    $Maybe    = @(Get-MsiRows $Path 'SELECT `Feature_`, `Level` FROM `Condition`' 2 $Mst | Where-Object { [int]$_[1] -gt 0 -and [int]$_[1] -le $Level } | ForEach-Object { $_[0] })    # switched on by a rule in the .msi
    $Media    = @(Get-MsiRows $Path 'SELECT `Cabinet` FROM `Media`' 1 $Mst | ForEach-Object { $_[0] })
    $Set      = @(Get-MsiRows $Path 'SELECT `Property` FROM `Property`' 1 $Mst | ForEach-Object { $_[0] })
    $Features = @(Get-MsiRows $Path 'SELECT `Feature`, `Level` FROM `Feature`' 2 $Mst | Where-Object { [int]$_[1] -gt 0 })
    $Standard = '^(ARP|MSI|WIX)|^(ALLUSERS|INSTALLLEVEL|REBOOT|REINSTALLMODE|SECURECUSTOMPROPERTIES|LIMITUI|DISKPROMPT|PROMPTROLLBACKCOST|ROOTDRIVE|UPGRADECODE|PRODUCTLANGUAGE)$'
    @{
        Level    = $Level
        Features = $Features.Count
        On       = @($Features | Where-Object { [int]$_[1] -le $Level -or $_[0] -in $Maybe }).Count
        Needs    = ($Features | ForEach-Object { [int]$_[1] } | Measure-Object -Maximum).Maximum
        Picked   = $InstallArgs -match '\b(ADDLOCAL|ADDDEFAULT|ADDSOURCE)=' -or [bool]($Set -match '^(ADDLOCAL|ADDDEFAULT|ADDSOURCE)$')
        Loose    = -not ($Media | Where-Object { $_ }) -and [bool](Get-MsiRows $Path 'SELECT `File` FROM `File`' 1 $Mst | Select-Object -First 1)    # its files sit in folders beside it
        Cabs     = @($Media | Where-Object { $_ -and $_ -notlike '#*' } | Select-Object -Unique)    # # means it is packed inside the .msi
        Props    = @($Set | Where-Object { $_ -cmatch '^[A-Z][A-Z0-9_]+$' -and $_ -notmatch $Standard } | Sort-Object)
    }
}

function Get-InstallerKind($Path) {    # looks for the maker's mark in the first 4 MB
    $Stream = [IO.File]::OpenRead($Path)
    $Bytes  = New-Object byte[] ([Math]::Min($Stream.Length, 4MB))
    [void]$Stream.Read($Bytes, 0, $Bytes.Length)
    $Stream.Close()
    $Text = [Text.Encoding]::ASCII.GetString($Bytes)
    if     ($Text.Contains('.wixburn'))      { @{ Name = 'WiX';           Use = '/quiet /norestart';      Match = '[/-](q|quiet|s|silent)\b' } }
    elseif ($Text.Contains('Inno.Setup') -or $Text.Contains('Inno Setup')) { @{ Name = 'Inno Setup'; Use = '/VERYSILENT /NORESTART'; Match = '/(VERY)?SILENT\b' } }
    elseif ($Text.Contains('Nullsoft'))      { @{ Name = 'NSIS';          Use = '/S';                     Match = '(?-i)(^|\s)/S(\s|$)' } }
    elseif ($Text.Contains('InstallShield')) { @{ Name = 'InstallShield'; Use = '/s /v"/qn"';             Match = '(^|\s)[/-](s|silent)(\s|$)' } }
    else {
        $Flat = $Text.Replace("`0", '')    # these makers write their name in wide letters
        if     ($Flat.Contains('Advanced Installer'))     { @{ Name = 'Advanced Installer';    Use = '/exenoui /qn'; Match = '/exenoui|/q(n|uiet)?\b' } }
        elseif ($Flat.Contains('InstallAware'))           { @{ Name = 'InstallAware';          Use = '/s';           Match = '[/-]s\b' } }
        elseif ($Flat.Contains('Wise Installation'))      { @{ Name = 'Wise';                  Use = '/s';           Match = '[/-]s\b' } }
        elseif ($Flat.Contains('SquirrelTemp'))           { @{ Name = 'Squirrel';              Use = '--silent';     Match = '(^|\s)(-s|--silent)\b' } }
        elseif ($Flat.Contains('WinRAR self-extracting')) { @{ Name = 'WinRAR self-extractor'; Use = '/S';           Match = '[/-]s[12]?\b' } }
    }
}

function Get-SelfExtractor($Path) {    # the kind of archive an .exe really is (7-Zip, WinRAR...), or nothing for a true installer
    if ($Path -notlike '*.exe' -or (Get-InstallerKind $Path).Name -in 'WiX', 'Inno Setup', 'NSIS', 'InstallShield') { return }
    $Stream = [IO.File]::OpenRead($Path)
    $Bytes  = New-Object byte[] ([Math]::Min($Stream.Length, 4MB))
    [void]$Stream.Read($Bytes, 0, $Bytes.Length)
    $Stream.Close()
    $Raw  = [Text.Encoding]::GetEncoding(28591).GetString($Bytes)    # one letter for each byte
    $Flat = $Raw.Replace("`0", '')
    if     ($Raw.Contains("7z$([char]0xBC)$([char]0xAF)'$([char]0x1C)")) { '7-Zip' }
    elseif ($Raw.Contains("Rar!$([char]0x1A)$([char]7)"))                { 'WinRAR' }
    elseif ($Flat.Contains('WinZip Self-Extractor'))                     { 'WinZip' }
    elseif ($Flat.Contains('wextract') -and $Raw.Contains('MSCF'))       { 'cabinet' }
}

function Expand-Installer($Path, $To) {    # unpacks a self-extracting .exe with 7-Zip, or with the tar that comes with Windows
    $Zip = @("$env:ProgramFiles\7-Zip\7z.exe", "${env:ProgramFiles(x86)}\7-Zip\7z.exe" | Where-Object { Test-Path -LiteralPath $_ }) + (Get-Command 7z -ErrorAction SilentlyContinue).Source | Select-Object -First 1
    New-Item $To -ItemType Directory -Force | Out-Null
    if ($Zip) { & $Zip x $Path "-o$To" -y 2>$null | Out-Null } else { & tar.exe -xf $Path -C $To 2>$null }
    if ($LASTEXITCODE -ne 0 -or -not (Get-ChildItem -LiteralPath $To -Force | Select-Object -First 1)) {
        Remove-Item -LiteralPath $To -Recurse -Force -ErrorAction SilentlyContinue
        throw "It could not be extracted.$(if (-not $Zip) { ' Install 7-Zip (free, from 7-zip.org) and try again.' })"
    }
}

function Get-ListedApp($FileName) {    # this installer in Winget apps.csv: common apps, with the switches Microsoft's winget catalogue gives. The closest file name wins
    try { $List = @(Import-Csv (Join-Path $PSScriptRoot 'Winget apps.csv') -ErrorAction Stop) } catch { return }
    $List | Where-Object { $_.Pattern -and $FileName -like $_.Pattern } | Sort-Object { $_.Pattern.Length } -Descending | Select-Object -First 1
}

function Get-ProductName($File) {    # what the installer calls itself, without the version, so the next one is known too
    $Name = if ($File.Extension -eq '.msi') { Get-MsiValue $File.FullName 'ProductName' } else { $File.VersionInfo.ProductName }
    ("$Name".Trim() -replace '\s*\((x64|x86|64-bit|32-bit).*$' -replace '\s*\bv?\d+(\.\d+)+.*$').Trim(' -')
}

function Get-MyApp($File) {    # this installer in My apps.csv, which holds the ones you told Studio to remember. The newest line wins
    try { $List = @(Import-Csv (Join-Path $PSScriptRoot 'My apps.csv') -ErrorAction Stop) } catch { return }
    if (-not $List) { return }
    $Name    = "$($File.BaseName)$($File.Extension)"
    $Product = Get-ProductName $File
    $List | Where-Object { $_.Pattern -and $Name -like $_.Pattern -and (-not $_.Product -or $_.Product -eq $Product) } | Select-Object -Last 1
}

function New-MyApp($File, $Set, $Vendor) {    # one line for My apps.csv, from a package that works
    $Name    = [Management.Automation.WildcardPattern]::Escape("$($File.BaseName)")
    $Pattern = ($Name -replace 'v?\d+([._-]\d+)*', '*' -replace '\*{2,}', '*') + $File.Extension
    $Product = Get-ProductName $File
    $Plain   = $File.BaseName -replace '\d+' -replace '(?i)setup|installer|install|update|x64|x86|amd64|win|bit|full|release' -replace '[\W_]+'
    if (-not $Product -and $Plain.Length -lt 3) { throw "Studio cannot remember $($File.BaseName)$($File.Extension). The name could be any app, and the file does not say what it is. Rename the installer to the name of the app, make the package again, and then remember it." }
    [pscustomobject]@{ Pattern = $Pattern; Product = $Product; AppName = "$($Set.AppName)"; Vendor = "$Vendor"; CloseApps = (@($Set.CloseApps | Where-Object { $_ }) -join ','); UninstallArgs = "$($Set.UninstallArgs)"; InstallArgs = "$($Set.InstallArgs)" }
}

function Save-MyApp($Row) {    # adds the line, in place of an earlier one for the same installer
    $File = Join-Path $PSScriptRoot 'My apps.csv'
    $Rest = @(if (Test-Path -LiteralPath $File) { Import-Csv -LiteralPath $File | Where-Object { $_.Pattern -ne $Row.Pattern -or "$($_.Product)" -ne $Row.Product } })
    $Rest + $Row | Select-Object Pattern, Product, AppName, Vendor, CloseApps, UninstallArgs, InstallArgs | Export-Csv -LiteralPath $File -NoTypeInformation -Encoding UTF8
}

# ---- Apps that are on this PC ----
function Get-Installed {    # what Add or Remove Programs shows for everyone on this PC, in order of name
    Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                     'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { "$($_.DisplayName)".Trim() -and $_.SystemComponent -ne 1 -and -not $_.ParentKeyName -and ($_.UninstallString -or $_.WindowsInstaller -eq 1) } |
        Sort-Object DisplayName, DisplayVersion
}

function Get-RemovalGuess($One) {    # what a removal package for this app needs, from what Windows holds about it
    $Full = "$($One.DisplayName)".Trim()
    $Name = ($Full -replace '\s*\((x64|x86|64-bit|32-bit).*$' -replace '\s+v?\d+(\.\d+)+.*$').Trim(' -')
    if (-not $Name -or -not (Test-AppName $One $Name)) { $Name = $Full }    # a name with other words in it is used whole
    $Arch = if ($Full -match 'arm64') { 'arm64' } elseif ($Full -match '64[\s-]?bit|x64') { 'x64' } elseif ($Full -match '32[\s-]?bit|x86') { 'x86' }
    $Line = "$($One.UninstallString)"
    $Args1 = ''
    if ($One.WindowsInstaller -ne 1 -and $Line -notmatch 'msiexec' -and -not $One.QuietUninstallString) {    # an .msi needs no switch, and one with its own silent command is used as it is
        $Exe = if ($Line -match '^"([^"]+)"' -or $Line -match '^(.+?\.exe)') { $Matches[1] }
        $Args1 = if     ($Exe -match '\\Package Cache\\')       { '/quiet /norestart' }
                 elseif ($Exe -match '\\unins\d+\.exe$')         { '/VERYSILENT /NORESTART' }
                 elseif ($Exe -and (Test-Path -LiteralPath $Exe)) { "$((Get-InstallerKind $Exe).Use)" -replace '/s /v"/qn"', '/s' }
    }
    $Run = if ("$($One.DisplayIcon)" -match '([^\\"]+)\.exe' -and $Matches[1] -notmatch 'unins|setup|install|msiexec|\{') { $Matches[1] }
    @{ AppName = $Name; Branch = "$(if ($One.DisplayVersion) { Get-Branch $Name $One.DisplayVersion $Arch })".Trim(); UninstallArgs = "$Args1"; CloseApps = "$Run" }
}

function Get-SwitchPage($Id, $Name) {    # the page to open to find a silent switch. Studio itself fetches nothing
    if ($Id -match '^[\w+-]+(\.[\w+-]+)+$') { "https://github.com/microsoft/winget-pkgs/tree/master/manifests/$($Id.Substring(0, 1).ToLower())/$($Id.Replace('.', '/'))" }
    else { "https://www.bing.com/search?q=$([uri]::EscapeDataString("$Name silent install switch all users".Trim()))" }
}

function Test-Current($Ast) {    # true if the script has the same matching rules as this Studio
    $Has = $Ast.Find({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Test-AppName' }, $true)
    [bool]$Has -and ($Has.Extent.Text -replace '\s+') -eq ($Shared['Test-AppName'] -replace '\s+')
}

function Get-Stale($Ast) {    # the safety functions in the script that are missing, or not the same as in this Studio
    foreach ($Name in $Shared.Keys | Sort-Object) {
        $Has = @($Ast.FindAll({ $args[0] -is [Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq $Name }, $true))
        if ($Has.Count -ne 1 -or ($Has[0].Extent.Text -replace '\s+') -ne ($Shared[$Name] -replace '\s+')) { $Name }
    }
}

$SafeSums = '2e2aba35fc293f31a05043766f9da0c7e8d82be1c3ce653a2f862342eda3a0aa', 'c5c4c6956afeec68b79d995fee54e5e720d14bb2b0707fdf75b131a81e6f166d'    # the functions of script 4.3 (Studio 6.9 to 7.5) and 4.4 (7.6), which are still safe

function Test-Last($Ast) {    # true if its functions are exactly those of an earlier script that is still safe
    $Has   = @{}
    foreach ($Part in $Ast.EndBlock.Statements) { if ($Part -is [Management.Automation.Language.FunctionDefinitionAst]) { $Has[$Part.Name] = $Part.Extent.Text -replace '\s+' } }
    $Names = [string[]]@($Has.Keys)
    [Array]::Sort($Names, [StringComparer]::Ordinal)
    $Bytes = [Text.Encoding]::UTF8.GetBytes((@($Names | ForEach-Object { $Has[$_] }) -join "`n"))
    (-join ([Security.Cryptography.SHA256]::Create().ComputeHash($Bytes) | ForEach-Object { $_.ToString('x2') })) -in $SafeSums
}

function Fill($Text, $Map) {    # fills every @@WORD@@ in one go, so text that has just been put in is never filled again
    [regex]::Replace($Text, '(= )?(@@[A-Z]+@@)( #)?', {
        param($M)
        $Key = $M.Groups[2].Value
        if (-not $Map.ContainsKey($Key)) { return $M.Value }
        $Value = "$($Map[$Key])"
        if ($M.Groups[1].Success -and $M.Groups[3].Success) { $Value = $Value.PadRight(21) }    # the comments line up
        $M.Groups[1].Value + $Value + $M.Groups[3].Value
    })
}

function Test-Script($File) {
    # ---- The script ----
    $script:Group = $File.Name
    $Tokens = $Errors = $null
    $Ast = [Management.Automation.Language.Parser]::ParseFile($File.FullName, [ref]$Tokens, [ref]$Errors)
    if ($Errors) { Add FAIL "Syntax error on line $($Errors[0].Extent.StartLineNumber): $($Errors[0].Message)" 'Look at that line and the one above it for a missing quote or bracket.'; return }
    Add PASS 'No syntax errors'
    if (Select-String -LiteralPath $File.FullName -SimpleMatch "IsInRole('Administrator')" -Quiet) { Add FAIL 'The administrator check in this script is wrong, so it stops with exit code 1 even when run as administrator or by Intune' "Press Edit script, Open raw .ps1, and change IsInRole('Administrator') to IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)." }

    $Odd = Select-String -LiteralPath $File.FullName -Pattern '[^\x00-\x7F]' | Select-Object -First 1
    if ($Odd) { Add WARN "Line $($Odd.LineNumber) has a character that is not plain text" 'Usually a curly quote or long dash pasted from a web page. Type it again by hand.' }

    # Read the Settings block without running the script
    $S = @{}
    foreach ($Line in $Ast.EndBlock.Statements) {
        try { $S[$Line.Left.VariablePath.UserPath] = $Line.Right.Find({ $args[0] -is [Management.Automation.Language.ExpressionAst] }, $false).SafeGetValue() } catch { }
    }
    $ShowIn = Hide-Value $S.InstallArgs      # as they are safe to show in the report
    $ShowUn = Hide-Value $S.UninstallArgs
    if (-not $S.ContainsKey('AppName')) { Add FAIL 'There is no $AppName setting, so this is not a MERO Deploy script' 'Start from the latest MERO Deploy script and copy your settings in.'; return }
    if ($Ast.ParamBlock.Parameters.Name.VariablePath.UserPath -notcontains 'Silent') { Add WARN 'This is an older MERO Deploy script without the -Silent switch' 'Press More, then Update to a new version, to move it to the latest script.' }

    $Stale = @(Get-Stale $Ast)
    $Is    = '(?m)^\s+Version:\s+([\d.]+)'
    $Same  = [regex]::Match([IO.File]::ReadAllText($File.FullName), $Is).Groups[1].Value -eq [regex]::Match([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'MERO-Deploy-App.ps1')), $Is).Groups[1].Value
    if     ($Stale -and (Test-Last $Ast)) { Add INFO 'Made by Studio 6.9 to 7.6. It is still safe to use. More > Update to a new version gives it the clearer messages of this version' }
    elseif ($Stale -and -not $Same) { Add FAIL 'This is an older script without the latest safety fixes. It can remove the wrong app, or let an ordinary user take over the PC' 'Press More, then Update to a new version, with the same installer. For a removal package, make it again.' }
    elseif ($Stale)                 { Add WARN "These built-in functions were changed by hand: $($Stale -join ', ')" 'Make sure that was meant. They keep the script safe when it runs as System.' }

    # ---- App ----
    $script:Group = 'App'
    $App  = $S.AppName
    $Here = @()
    if (-not $App) { Add FAIL '$AppName is blank' 'Use the name shown in Add or Remove Programs.' }
    else {
        $OnPc = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                                   'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue)
        $Here = @($OnPc | Where-Object { Test-AppName $_ $App $S.Branch })
        $Near = @($OnPc | Where-Object { "$($_.DisplayName)" -match "^$([regex]::Escape($App.Trim()))(?!\w)" -and -not (Test-AppName $_ $App) } | ForEach-Object { $_.DisplayName } | Select-Object -Unique -First 3)
        if ($Here.Count -gt 1)  { Add WARN "`$AppName '$App' matches $($Here.Count) programs on this PC: $($Here.DisplayName -join ', ')" 'An uninstall would remove all of them. If that is not what you want, make $AppName longer.' }
        elseif ($Here)          { Add PASS "`$AppName matches '$($Here[0].DisplayName)' in Add or Remove Programs" }
        elseif (-not $Near)     { Add INFO "'$App' is not installed on this PC, so the name could not be checked against Add or Remove Programs" }
        if ($Near) { Add $(if ($Here) { 'INFO' } else { 'WARN' }) "On this PC but not matched, because the name has other words in it: $($Near -join ', ')" 'This package will not find or remove it. If it is the same app, use its full name. If it is another product, all is well.' }
    }
    if (-not (Test-Branch $S.Branch)) { Add FAIL "`$Branch '$($S.Branch)' is not a release line" 'Use the start of the version, with the architecture if you like: 8.0 or 8.0 x64. Or leave it blank.' }
    elseif ($S.Branch -and $S.Version -and "$($S.Version)." -notlike "$(("$($S.Branch)" -split ' ')[0]).*") { Add FAIL "`$Branch is $($S.Branch) but `$Version is $($S.Version), so the new version would never be found" 'Make them match.' }
    elseif ($S.Branch) { Add PASS "Only touches the $($S.Branch) release line" }
    elseif ($App -and $S.RemoveOld -and (Get-Branch $App '1.0' 'x64')) { Add FAIL "This would remove every older version of $App, because `$RemoveOld is on and `$Branch is blank" 'Press Edit script and set the release line, such as 8.0 x64, or untick Remove older versions.' }
    elseif ($App -and (Get-Branch $App '1.0' 'x64')) { Add WARN "$App can have several versions side by side, and `$Branch is blank, so they all count as this app" 'Press Edit script and set the release line, such as 8.0 x64.' }

    # ---- Installer ----
    $script:Group = 'Installer'
    $Remove = $S.RemoveOnly -eq $true
    $Ver   = $Code = $Hash = $Signer = ''
    $I     = $null
    $Files = @(Get-ChildItem -LiteralPath "$Folder\Files" -File -ErrorAction SilentlyContinue)
    $Found = @($Files | Where-Object { $_.Name -eq $S.Installer })
    if (-not $Found) { $Found = @(try { $Files | Where-Object { $S.Installer -and $_.Name -like $S.Installer } } catch { }) }    # a name such as vlc-*-win64.exe
    if ($Remove) {
        Add PASS 'Removal only, so no installer is needed'
        $OldExe = $Here | Where-Object { $_.WindowsInstaller -ne 1 } | Select-Object -First 1
        if (-not $S.UninstallArgs -and $OldExe) { Add WARN "$('$UninstallArgs') is blank, so '$($OldExe.DisplayName)' can only be removed if it has its own silent command" 'Set it to the silent switch of that app, often /S.' }
        elseif (-not $S.UninstallArgs)          { Add INFO 'If some PCs have an .exe version, set $UninstallArgs to its silent switch' }
    }
    elseif (-not (Test-Path -LiteralPath "$Folder\Files")) { Add FAIL 'There is no Files folder beside the script' 'Create a folder called Files and put the installer in it.' }
    elseif (-not $S.Installer)                         { Add FAIL '$Installer is blank' 'Use the installer file name. A wildcard such as vlc-*-win64.exe is fine.' }
    elseif (-not $Found)                               { Add FAIL "Nothing in the Files folder matches `$Installer '$($S.Installer)'" "Files has: $(if ($Files) { $Files.Name -join ', ' } else { 'nothing in it' })." }
    else {
        $I = $Found[0]
        Add PASS "Found $($I.Name) ($([Math]::Round($I.Length / 1MB, 1)) MB)"
        if ($Found.Count -gt 1) { Add FAIL "$($Found.Count) files match `$Installer, so the script would stop: $($Found.Name -join ', ')" 'Delete the old installer, or make $Installer more exact.' }

        $Sig    = Get-AuthenticodeSignature -LiteralPath $I.FullName
        $Signer = $Sig.SignerCertificate.Subject -replace '^CN=("([^"]+)"|([^,]+)).*', '$2$3'
        if     ($Sig.Status -eq 'Valid')        { Add PASS "Signed by $Signer" }
        elseif ($Sig.Status -eq 'HashMismatch') { Add FAIL 'The installer has been changed since it was signed' 'Do not deploy it. Download it again from the vendor.' }
        else                                    { Add WARN "No valid digital signature ($($Sig.Status))" 'Make sure it came from the vendor, and compare the SHA-256 below with the one on their site.' }

        if ($I.Extension -eq '.msi') {
            $MsiTrouble.Clear()
            $Ver  = Get-MsiValue $I.FullName 'ProductVersion'
            $Code = Get-MsiValue $I.FullName 'ProductCode'
            $Name = Get-MsiValue $I.FullName 'ProductName'
            if (-not $Name)                         { Add FAIL 'The MSI could not be read, so it has not been checked' 'Check the download is complete, and that nothing else has it open.' }
            elseif ($App -and (Test-AppName (Get-Entry $Name $Ver) $App $S.Branch)) { Add PASS "`$AppName matches the MSI product name '$Name'" }
            elseif ($App)                           { Add FAIL "The MSI installs as '$Name', version $Ver, which does not match `$AppName '$App'$(if ($S.Branch) { " and release line $($S.Branch)" })" 'The script would report a good install as failed. Use the full name. Only a version, (x64) and the like may follow it.' }
            if ($S.InstallArgs -match '^\s*[/-].*=') { Add WARN "`$InstallArgs is $ShowIn. It starts with a switch, so the script ignores all of it, settings included" 'Keep only the NAME=value parts. The script adds /qn /norestart itself.' }
            elseif ($S.InstallArgs -match '^\s*[/-]') { Add INFO "`$InstallArgs is $ShowIn, an .exe switch, so the script ignores it for this .msi. MSI properties such as INSTALLLEVEL=3 can go there" }
            elseif ($S.InstallArgs)                 { Add INFO "Extra MSI properties: $ShowIn. The script adds /qn /norestart and writes an MSI log" }

            if ($S.InstallArgs -match 'TRANSFORMS=') { Add WARN '$InstallArgs sets TRANSFORMS itself' 'Take it out and use the Transform box, or More > Add a transform. The script then gives Windows the full path.' }
            $Mst = if ($S.Transform) { Join-Path $I.DirectoryName $S.Transform }
            if ($Mst -and -not (Test-Path -LiteralPath $Mst)) { Add FAIL "The transform $($S.Transform) is not in the Files folder, so the install would fail" 'Copy the .mst into the Files folder, or press Edit script and clear the Transform box.'; $Mst = $null }
            elseif ($Mst -and (Test-MsiTransform $I.FullName $Mst)) { Add PASS "Applies the transform $($S.Transform)" }
            elseif ($Mst) { Add WARN "The transform $($S.Transform) does not go onto this .msi cleanly" 'It may have been made for another version of the app. Make it again for this .msi, or test the install carefully.' }
            if ($Mst) { Add WARN "The transform $($S.Transform) can change what the .msi does, and the .msi's signature does not cover it. SHA-256 $((Get-FileHash -LiteralPath $Mst).Hash)" 'Make sure you know who made it.' }
            if ($Mst) { $Does = @(Get-MstNote $I.FullName $Mst) -join '. '; if ($Does) { Add INFO "The transform: $($Does.Substring(0, 1).ToLower() + $Does.Substring(1))" } }
            $Facts = Get-MsiFacts $I.FullName $S.InstallArgs $Mst
            if ($MsiTrouble.Count -and $Name) { Add WARN "Part of this .msi could not be read, so it has not all been checked: $(($MsiTrouble | Select-Object -Unique) -join ', ')" 'Press Check package again. If it stays, check the download is complete, and that nothing else has it open.' }
            $Off   = $Facts.Features - $Facts.On
            if ($Facts.Features -and -not $Facts.On -and -not $Facts.Picked) { Add FAIL "A silent install of this .msi would install nothing. All $($Facts.Features) of its features are switched off at install level $($Facts.Level)" "Press Edit script and put INSTALLLEVEL=$($Facts.Needs) in the install box. The setup wizard switches them on, a silent install does not. More > Make a transform can then hold it in an .mst." }
            elseif ($Off -gt 0 -and -not $Facts.Picked)                      { Add INFO "$Off of its $($Facts.Features) features $(if ($Off -eq 1) { 'is' } else { 'are' }) off in a silent install. INSTALLLEVEL=$($Facts.Needs) in the install box turns them all on" }
            elseif ($Facts.Features)                                         { Add PASS "A silent install switches on $(if ($Facts.Picked) { 'the features you picked' } elseif ($Facts.Features -eq 1) { 'its one feature' } else { "all $($Facts.Features) features" })" }
            $Odd  = @($Facts.Cabs | Where-Object { $_ -match '[\\/:]' })
            if ($Odd) { Add FAIL "This .msi asks for files outside its own folder: $($Odd -join ', ')" 'That is not normal. Do not use it unless the vendor can explain it.' }
            $Lost = @($Facts.Cabs | Where-Object { $_ -notin $Odd -and -not (Test-Path -LiteralPath (Join-Path $I.DirectoryName $_)) })
            if ($Lost)           { Add FAIL "This .msi needs $($Lost.Count) more file$(if ($Lost.Count -ne 1) { 's' }) beside it in the Files folder: $(($Lost | Select-Object -First 4) -join ', ')$(if ($Lost.Count -gt 4) { '...' })" 'Copy them from the folder the .msi came from. Without them the install fails.' }
            elseif ($Facts.Cabs) { Add PASS "The $($Facts.Cabs.Count) .cab file$(if ($Facts.Cabs.Count -ne 1) { 's' }) this .msi needs $(if ($Facts.Cabs.Count -ne 1) { 'are' } else { 'is' }) beside it" }
            if ($Facts.Loose)    { Add WARN 'This .msi keeps its files in folders beside it, not inside it' 'Copy everything from the folder the .msi came from into the Files folder, or the install fails.' }
            if ($Facts.Props)    { Add INFO "Settings this .msi accepts: $(($Facts.Props | Select-Object -First 10) -join ', ')$(if ($Facts.Props.Count -gt 10) { " and $($Facts.Props.Count - 10) more" }). Put NAME=value in the install box to set one" }
        }
        elseif ($I.Extension -eq '.exe') {
            $Info = Get-InstallerInfo $I
            $Ver  = $Info.Version
            $Kind = Get-InstallerKind $I.FullName
            $Listed = Get-ListedApp $I.Name
            $Name = $Info.Name
            if ($Info.Sure -and $Name -and $App -and -not (Test-AppName (Get-Entry $Name $Ver) $App) -and -not $Here) { Add WARN "`$AppName is '$App' but this installer looks like '$Name'" 'If Add or Remove Programs shows a different name, the script reports a good install as failed. Use the exact name.' }
            if (-not $S.InstallArgs) { Add FAIL '$InstallArgs is blank, so the install would wait for a click that never comes' $(if ($Kind) { "The installer was made with $($Kind.Name). Try $($Kind.Use)" } else { 'Press Edit script, then Look up switch. Or look on the vendor site: /S, /quiet and /VERYSILENT are the common ones.' }) }
            elseif ($Info.Mine -and $S.InstallArgs -eq $Info.InstallArgs) { Add PASS "Silent switch $ShowIn is the one you told Studio to remember" }
            elseif ($Listed -and $S.InstallArgs -eq $Listed.InstallArgs -and $S.InstallArgs -ne $Kind.Use) { Add WARN "Silent switch $ShowIn is from $(if ($Listed.WingetId) { "Microsoft's winget catalogue" } else { "Studio's list of common apps" }). It has not been tried with Studio" "Test it first, in Sandbox or on a test PC.$(if ($S.InstallArgs -match 'accept|eula') { ' It also accepts the licence of the vendor for you, so read that.' })" }
            elseif (-not $Kind)      { Add INFO "Silent switch is $ShowIn. The installer type was not recognised, so test it by hand" }
            elseif ($S.InstallArgs -match $Kind.Match) { Add PASS "Silent switch $ShowIn is right for this installer ($($Kind.Name))" }
            else                     { Add WARN "Silent switch $ShowIn does not look right for this installer ($($Kind.Name))" "Try $($Kind.Use) (capitals can matter)." }
            if ($S.InstallArgs -and $Listed.Everyone -and "$($S.InstallArgs)".IndexOf($Listed.Everyone, [StringComparison]::OrdinalIgnoreCase) -lt 0) { Add WARN 'This installer can install just for one person or for everyone, and the install box does not say which' "Press Edit script and add $($Listed.Everyone) to it$(if ($S.InstallArgs -match '(^|\s)/D=') { ', before /D=' }). Intune installs as System, so without it your users may never see the app." }
            elseif ($Listed.Scope -eq 'user') { Add WARN 'winget lists this installer as one that only installs for one user, and Intune installs as System' 'Look on the vendor site for an .msi, or an installer for all users or for business.' }
            if (-not $S.UninstallArgs) { Add WARN '$UninstallArgs is blank, so the uninstall only works if the app has its own silent command' 'Set the silent switch for the uninstaller.' }
            if ($S.Transform) { Add INFO "`$Transform is $($S.Transform), but a transform only works with an .msi, so the script ignores it" }
            $Sfx = Get-SelfExtractor $I.FullName
            if ($Sfx) { Add INFO "The installer is a self-extracting archive ($Sfx). More > Extract the installer shows what is inside" }
        }
        else { Add FAIL "The installer must be an .exe or .msi, not $($I.Extension)" 'Unzip it first if it is a .zip.' }
        $Hash = (Get-FileHash -LiteralPath $I.FullName).Hash
        Add INFO "SHA-256 $Hash"
        $Kept = Join-Path (Split-Path $Folder) 'Source\SHA-256.txt'
        if ((Test-Standard) -and (Test-Path -LiteralPath $Kept)) {
            $First, $Named = "$(Get-Content -LiteralPath $Kept -TotalCount 1 -Encoding UTF8)" -split '\s+', 2
            if ($Named -eq $I.Name -and $First -ne $Hash) { Add FAIL 'The installer is not the one this package was made with. Its SHA-256 is different from the one in the Source folder' 'If you changed it on purpose, press More, then Update to a new version. If not, find out who did.' }
            elseif ($Named -ne $I.Name) { Add WARN "The installer is $($I.Name), but this package was made with $Named, so its SHA-256 could not be compared" 'If you changed it on purpose, press More, then Update to a new version.' }
        }
    }

    $Known = if (Test-Standard) { Read-Hash (Split-Path $Folder) } else { @{} }
    $Top   = "$Folder\Files\"
    $Every = @(Get-ChildItem -LiteralPath "$Folder\Files" -Recurse -File -Force -ErrorAction SilentlyContinue)
    foreach ($More in $Every | Where-Object { $_.FullName -ne $I.FullName }) {    # prerequisites and everything else that goes on the PC, in folders too
        $Leaf = $More.FullName.Substring($Top.Length)
        $Was  = $Known[$Leaf]
        $Runs = $More.Extension -in '.exe', '.msi', '.msu', '.msp', '.dll', '.ps1', '.psm1', '.cmd', '.bat', '.vbs', '.js', '.cab', '.appx', '.msix', '.msixbundle', '.appxbundle'
        if (-not $Was -and -not $Runs) { continue }
        $Is   = (Get-FileHash -LiteralPath $More.FullName).Hash
        if ($Was -and $Was -ne $Is) { Add FAIL "$Leaf is not the file that was added to this package. Its SHA-256 is different from the one in the Source folder" 'If you changed it on purpose, add it again in Edit script. If not, find out who did.'; continue }
        $Status = if ($Runs) { "$((Get-AuthenticodeSignature -LiteralPath $More.FullName).Status)" }
        if     ($Status -eq 'HashMismatch') { Add FAIL "$Leaf has been changed since it was signed" 'Do not deploy it. Download it again from the vendor.' }
        elseif ($Was)                       { Add PASS "$Leaf is the file that was added to this package" }
        elseif ($Status -ne 'Valid' -and $More.Extension -in '.exe', '.msi', '.msu', '.msp') { Add WARN "$Leaf has no valid digital signature. SHA-256 $Is" 'Make sure it came from the vendor.' }
    }
    if ($Test = @($Known.Keys | Where-Object { -not (Test-Path -LiteralPath (Join-Path $Top $_)) })) { Add INFO "Added to this package before, but not in the Files folder now: $($Test -join ', ')" }
    if ((Hide-Secret $S.InstallArgs) -ne "$($S.InstallArgs)") { Add WARN '$InstallArgs looks like it holds a password or licence key' 'Every value is hidden in the logs and this report unless it is known to be harmless, but anyone with the package can read it. Use a key made for deployment if the vendor has one. A transform does not hide it.' }

    # ---- The commands, the same way the script puts them together ----
    $script:Group = 'What the script will run'
    if ($I.Extension -eq '.msi') {
        $Log   = [bool](Select-String -LiteralPath $File.FullName -SimpleMatch '/l*v' -Quiet)    # older scripts have no MSI log and take no settings
        $Extra = if ($Log -and $S.InstallArgs -notmatch '^\s*[/-]') { [string]$S.InstallArgs }
        $Plain = $S.FullMsiLog -or (-not $S.Transform -and (Hide-Value $Extra) -eq "$Extra")    # the same test the script makes
        $Parts = "msiexec.exe /i `"Files\$($I.Name)`"", $(if ($S.Transform) { "TRANSFORMS=`"Files\$($S.Transform)`"" }), (Hide-Value $Extra), '/qn /norestart', $(if ($Log -and $Plain) { "/l*v `"C:\Windows\Logs\Software\$($App -replace '\W', '_')_msi.log`"" })
        if ($Log -and -not $Plain) { Add INFO 'No .msi log is written, because there is a transform or a setting whose value is hidden in logs. Windows could write a key there. To find out why an install fails, tick Always write the full .msi log while you test' }
        Add INFO "Install: $(($Parts | Where-Object { $_ }) -join ' ')"
        if ($Code) { Add INFO "Uninstall: msiexec.exe /x $Code /qn /norestart" }
    }
    elseif ($I.Extension -eq '.exe') {
        Add INFO "Install: `"Files\$($I.Name)`" $ShowIn".Trim()
        Add INFO "Uninstall: $(if ($S.UninstallArgs) { "the app's own uninstaller, with $ShowUn" } else { "the app's own silent uninstall command" })"
    }
    if ($I -and $S.RemoveOld) { Add INFO "Any older $App is uninstalled first" }

    # ---- Version ----
    $script:Group = 'Version'
    $Want = Get-Ver $S.Version
    $Inst = Get-Ver $Ver
    $Trim = "$(Get-VerText $Ver)" -replace '^(\d+\.\d+.*?)(\.0+)+$', '$1'    # 3.0.24.0 would never match an installed 3.0.24
    if ($Remove) { Add PASS 'Removes every version' }
    elseif (-not $S.Version) { Add WARN '$Version is blank, so the app is reinstalled every time, even when it is up to date' $(if ($Inst) { "The installer says it is $Trim. Set `$Version to '$Trim'." } else { 'Set it to the version you are deploying.' }) }
    elseif (-not (Test-Version $S.Version)) { Add FAIL "`$Version '$($S.Version)' is not a plain version number" "It needs quotes, two to four numbers and nothing else, like '3.0' or '3.0.24'." }
    elseif ($I.Extension -eq '.exe' -and (Test-Squashed $S.Version $Ver)) { Add FAIL "`$Version is $($S.Version) but this is version $Trim with dots left out, so a good install would be reported as failed" "Set `$Version to '$Trim', which is how Add or Remove Programs should show it." }
    elseif ($Inst -and -not ("$Inst.".StartsWith("$Want.") -or "$Want.".StartsWith("$Inst."))) { Add WARN "`$Version is $($S.Version) but the installer says it is $Trim" 'Check you have the right installer, then make them match.' }
    else                 { Add PASS "`$Version is $($S.Version)" }
    if ($S.Version -and -not $Remove -and $I.Extension -eq '.exe') {
        $Named = Get-Ver $Info.Named
        if ($Info.Squashed) { Add INFO "The installer calls itself $($Info.Squashed), but its file name says $($Info.Named). Studio uses the file name. Test in Sandbox shows which one Windows lists" }
        elseif ($Named -and $Inst -and -not ("$Inst.".StartsWith("$Named.") -or "$Named.".StartsWith("$Inst."))) { Add INFO "The file name says $($Info.Named) but the installer says it is $Trim. Test in Sandbox shows which one Windows lists" }
    }

    if ($Here -and $Want) {
        $Top = $Here | Sort-Object { Get-Ver $_.DisplayVersion } | Select-Object -Last 1
        $Now = Get-Ver $Top.DisplayVersion
        if ($S.GoBack -and $Now -gt $Want) { Add INFO "On this PC: $($Top.DisplayVersion) is installed, so it would be removed and $($S.Version) put on" }
        elseif ($Now -ge $Want) { Add INFO "On this PC: $($Top.DisplayVersion) is installed, so the install would skip" }
        elseif ($Now)       { Add INFO "On this PC: $($Top.DisplayVersion) is installed, so the install would go ahead" }
    }

    # Old versions
    if ($S.GoBack -and -not $S.Version) { Add FAIL '$GoBack is on but $Version is blank, so it is not known which version to go back to' 'Press Edit script and type the version, or untick Go back.' }
    elseif ($S.GoBack -and -not $S.Branch -and $App -and (Get-Branch $App '1.0' 'x64')) { Add FAIL "This would remove every newer version of $App, because `$GoBack is on and `$Branch is blank" 'Press Edit script and set the release line, such as 8.0 x64, or untick Go back.' }
    elseif ($S.GoBack) { Add WARN "Goes back to $($S.Version): a newer one is removed first, and Detect.ps1 looks for exactly this version" 'Do not use it for an app that updates itself, or Intune and the app will keep undoing each other. Untick it when the newer version is safe again.' }
    $IsMsi = $I.Extension -eq '.msi'
    $Other = $Here | Where-Object { ($_.WindowsInstaller -eq 1) -ne $IsMsi } | Select-Object -First 1    # put on by the other kind of installer
    if ($I -and $Other -and -not $S.RemoveOld) { Add WARN "'$($Other.DisplayName)' on this PC came from an $(if ($IsMsi) { '.exe' } else { '.msi' }), so this $($I.Extension) will not replace it and both could be listed" $(if ($IsMsi) { 'Set $RemoveOld to $true, and $UninstallArgs to the silent switch of the old version, often /S.' } else { 'Set $RemoveOld to $true.' }) }
    elseif ($S.RemoveOld -and $IsMsi -and -not $S.UninstallArgs -and -not $Other) { Add INFO 'Removes older versions first. If some PCs have an .exe version, set $UninstallArgs to its silent switch too' }
    elseif ($S.RemoveOld -and $IsMsi -and -not $S.UninstallArgs) { Add WARN '$UninstallArgs is blank, so an old .exe version can only be removed if it has its own silent command' 'Set it to the silent switch of the old version, often /S.' }
    elseif ($S.RemoveOld -and $Other) { Add PASS "Removes older versions first, including '$($Other.DisplayName)' on this PC, which came from an $(if ($IsMsi) { ".exe (silent switch $ShowUn)" } else { '.msi' })" }
    elseif ($S.RemoveOld) { Add PASS 'Removes older versions first' }
    if ($S.TrustOpenFolder) { Add WARN '$TrustOpenFolder is on, so an uninstaller that ordinary users can change will run as System' 'A user could swap it for their own program and become an administrator. Fix the permissions on the app folder and turn this off.' }

    $PerUser = @(Get-ItemProperty 'Registry::HKEY_USERS\*\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue | Where-Object { Test-AppName $_ $App $S.Branch })
    if ($PerUser) { Add WARN "'$($PerUser[0].DisplayName)' is also installed on this PC just for one user, and this package will not remove it" 'Scanners still flag per-user installs. Press More, then Make per-user removal scripts.' }

    # ---- What the user sees ----
    $script:Group = 'What the user sees'
    $Apps = @($S.CloseApps | Where-Object { $_ })
    if (-not $Apps)                { Add WARN '$CloseApps is blank, so no app is closed and the user is never warned' "Add the process name, as shown in Task Manager's Details tab without .exe." }
    elseif ($Apps -match '\.exe$') { Add FAIL '$CloseApps has .exe on the end, so the app would never be found or closed' 'Use the name only: vlc, not vlc.exe.' }
    else                           { Add PASS "Closes $($Apps -join ', ')" }

    if ($S.FullMsiLog) { Add WARN '$FullMsiLog is on, so the full .msi log is always written' 'It can hold keys and passwords. Only administrators can read it, but turn this off before you deploy.' }
    $Bad = @('WarnSeconds', 'DoneSeconds', 'MaxDefers', 'MaxMissed' | Where-Object { $S.ContainsKey($_) -and ($S[$_] -isnot [int] -or $S[$_] -lt 0) })
    foreach ($N in $Bad) { Add FAIL "`$$N must be a whole number, 0 or more" 'Take off any quotes or decimals.' }
    if (-not $Bad) {
        if ($S.WarnSeconds -gt 2700)                          { Add WARN "The warning stays up for $([Math]::Round($S.WarnSeconds / 60)) minutes. Intune stops an install after 60 minutes by default" 'Lower $WarnSeconds, or raise the installation time in Intune.' }
        elseif ($S.MaxDefers -gt 0 -and $S.WarnSeconds -eq 0) { Add WARN '$WarnSeconds is 0, so there is no warning window and the user can never defer' 'Set $WarnSeconds to 900, or $MaxDefers to 0.' }
        elseif ($S.WarnSeconds)                               { Add PASS "Warns for $([Math]::Round($S.WarnSeconds / 60, 1)) minutes with $([int]$S.MaxDefers) deferrals" }
    }
    if ($S.Logo) {
        $Logo = Get-Item -LiteralPath "$Folder\$($S.Logo)" -ErrorAction SilentlyContinue
        if (-not $Logo) { Add WARN "$($S.Logo) is not beside the script, so the window will show without a logo" "Add the file, or set `$Logo to ''." }
        else {
            try   { $Pic = [Drawing.Image]::FromFile($Logo.FullName); Add PASS "Logo is $($S.Logo) ($($Pic.Width) x $($Pic.Height))"; $Pic.Dispose() }
            catch { Add FAIL "$($S.Logo) is not a picture Windows can open" 'Save it again as a PNG.' }
        }
    }

    # ---- Exit codes and your own steps ----
    $script:Group = 'Running as System'
    if ($S.ContainsKey('OkCodes') -and 0 -notin $S.OkCodes)            { Add FAIL '$OkCodes does not include 0, so a clean install would report as failed' 'Put it back to 0, 1641, 3010.' }
    if ($S.ContainsKey('DeferCode') -and $S.DeferCode -in 0, 1707, 1641, 3010) { Add FAIL "`$DeferCode is $($S.DeferCode), which Intune treats as a success" 'Put it back to 1602.' }
    if ($S.DeferCode -eq 1618)                                         { Add WARN '$DeferCode is 1618, which Intune retries within minutes, so the deferrals would run out quickly' 'Put it back to 1602.' }

    $Before = $Rows.Count
    foreach ($Cmd in $Ast.FindAll({ $args[0] -is [Management.Automation.Language.CommandAst] }, $true)) {
        $Name = $Cmd.GetCommandName()
        if ($Name -in 'Read-Host', 'Pause', 'Out-GridView', 'Get-Credential')    { Add FAIL "Line $($Cmd.Extent.StartLineNumber) uses $Name, which waits for someone to answer" 'Nobody can see it when Intune runs the script. Take it out.' }
        if ($Name -eq 'Remove-Item' -and "$($Cmd.Extent)" -match '-Recurse' -and "$($Cmd.Extent)" -match 'ProgramData|\\Users\\') { Add WARN "Line $($Cmd.Extent.StartLineNumber) deletes a folder that ordinary users may be able to change, and this runs as System" "Use Remove-Folder 'C:\ProgramData\App' instead. It checks who can change the folders above, and moves the folder away before deleting it." }
        if ($Name -in 'Copy-Item', 'Move-Item', 'New-Item', 'Set-Content' -and "$($Cmd.Extent)" -match "['`"][A-Za-z]:\\(ProgramData|Users)\\") { Add WARN "Line $($Cmd.Extent.StartLineNumber) writes to a folder that ordinary users may be able to change, and this runs as System" "Use Copy-ToFolder or Copy-ToUsers instead. In Edit script, take the old lines out and add the step again." }
        if ($Name -in 'Restart-Computer', 'Stop-Computer', 'shutdown', 'shutdown.exe') { Add FAIL "Line $($Cmd.Extent.StartLineNumber) uses $Name, which restarts the PC with no warning" 'Take it out. Exit code 3010 lets Intune handle the restart.' }
    }
    foreach ($T in $Tokens) {
        if ($T.Kind -eq 'Comment' -and $T.Text -like '# CHECK THIS*') { Add WARN "Line $($T.Extent.StartLineNumber) has a silent switch that is only a guess" 'Look it up on the vendor site or try it in Sandbox, then delete the CHECK THIS note.' }
        if ($T.Kind -ne 'Comment' -and $T.Text.Length -lt 500 -and $T.Text -match 'HKCU:|HKEY_CURRENT_USER|env:(LOCAL)?APPDATA|env:USERPROFILE|C:\\Users\\(?!Public)') {
            Add WARN "Line $($T.Extent.StartLineNumber) uses $($Matches[0]), which belongs to one user" 'Intune runs as System, so this will not reach the person signed in. In Edit script, use one of the ''every user'' steps.'
        }
    }
    foreach ($Line in $Ast.FindAll({ $args[0] -is [Management.Automation.Language.AssignmentStatementAst] }, $true)) {
        if ("$($Line.Left)" -match '(password|secret|api_?key|token)$' -and "$($Line.Right)" -match '^[''"].+[''"]$') { Add WARN "Line $($Line.Extent.StartLineNumber) looks like a password or key written in the script" 'Anyone with the package can read it. Take it out.' }
    }
    foreach ($Text in $Ast.FindAll({ $args[0] -is [Management.Automation.Language.ExpandableStringExpressionAst] }, $true)) {
        $Path = $Text.Value.Replace('$PSScriptRoot', $Folder)
        if ($Text.Value -like '$PSScriptRoot\*' -and $Text.Value.Substring(13) -notmatch '\$' -and -not (Test-Path $Path)) { Add FAIL "Line $($Text.Extent.StartLineNumber) uses a file that is not in the package: $($Text.Value.Substring(14))" 'Add the file or fix the name.' }
    }
    if ($Rows.Count -eq $Before) { Add PASS 'Nothing that would hang, restart the PC or go missing' }

    foreach ($Pair in @('Old versions', 'Test-Open', 'Make old version remediation'), @('Per-user copies', 'Hide-Value', 'Make per-user removal scripts')) {
        $Fixer = Join-Path (Split-Path $Folder) "Remediation\$($Pair[0])\Remediate.ps1"
        if ((Test-Standard) -and (Test-Path -LiteralPath $Fixer) -and -not ([IO.File]::ReadAllText((Get-Item -LiteralPath $Fixer).FullName) -replace '\s+').Contains(($Shared[$Pair[1]] -replace '\s+'))) { Add WARN "The scripts in Remediation\$($Pair[0]) were made by an older Studio, without the latest safety fixes" "Press More, then $($Pair[2]), and upload them to Intune again." }
    }
    Test-Detection $App "$($S.Version)" "$($S.Branch)" $Remove (Test-Current $Ast) ($S.GoBack -eq $true)

    # ---- For Intune ----
    $script:Pack = @{ Name = ("$App $($S.Version)" -replace '[\\/:*?"<>|]').Trim(); Script = $File.Name; Silent = $Ast.ParamBlock.Parameters.Name.VariablePath.UserPath -contains 'Silent'; App = $App; Version = "$($S.Version)"; Set = $S; Remove = $Remove; Installer = $I; Hash = $Hash; Signer = $Signer; Vendor = "$($Here[0].Publisher)"; Ast = $Ast }
    $Leaf = if ($File.Name -match '\s') { '"' + $File.Name + '"' } else { $File.Name }
    $Run  = "powershell.exe -ExecutionPolicy Bypass -File $Leaf"
    Add-Intune 'App' "$App $($S.Version)".Trim()
    Add-Intune 'Install command' $Run
    Add-Intune 'Uninstall command' $(if ($Remove) { $Run } else { "$Run -Mode Uninstall" })
    Add-Intune 'Install behaviour' 'System'
    Add-Intune 'Return codes' "Leave the defaults. A deferral ($($S.DeferCode)) shows as failed until the next try"
    $Key = $Here | Where-Object { $_.DisplayVersion } | Select-Object -First 1
    if ((Test-Standard) -and (Test-Path -LiteralPath (Join-Path (Split-Path $Folder) 'Detection\Detect.ps1'))) { Add-Intune 'Detection rule' 'Custom script, Detection\Detect.ps1, run as 32-bit: No' }
    elseif ($Remove) { Add-Intune 'Detection rule' 'Custom script that writes a line and exits 0 when the app is gone' }
    elseif ($Code) { Add-Intune 'Detection rule' "MSI, product code $Code, version greater than or equal to $Ver" }
    elseif ($Key -and $Want -and $Key.PSChildName -notlike "*$($Key.DisplayVersion)*") {
        $Is32 = $Key.PSPath -like '*WOW6432Node*'
        Add-Intune 'Detection rule' "Registry, HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$($Key.PSChildName), value DisplayVersion, version comparison, greater than or equal to $($S.Version), 32-bit app on 64-bit clients: $(if ($Is32) { 'Yes' } else { 'No' })"
    }
    else { Add-Intune 'Detection rule' "File version of the app's main .exe, greater than or equal to $(if ($Want) { $S.Version } else { 'the version you deploy' })" }
}

function Test-Detection($App, $Version, $Branch, $Remove, $Current, $Exact) {    # Detect.ps1 must be sound and look for the same thing as the script
    $File = Join-Path (Split-Path $Folder) 'Detection\Detect.ps1'
    if (-not (Test-Standard) -or -not (Test-Path -LiteralPath $File)) { return }
    $script:Group = 'Detection'
    $Errors = $null
    $Text   = [IO.File]::ReadAllText((Get-Item -LiteralPath $File).FullName)
    $Ast    = [Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$Errors)
    $Fix    = 'Press Edit script, then Save. Studio writes Detect.ps1 again to match.'
    if ($Errors) { Add FAIL "Detect.ps1 has a mistake on line $($Errors[0].Extent.StartLineNumber): $($Errors[0].Message)" $Fix; return }
    if ($Text -notlike '# Intune detection script -*') { Add INFO 'Detect.ps1 is your own, so check by hand that it matches the name and version'; return }
    if ($Current -and ($Remove -or $Version)) {    # made by this Studio, so it must be exactly what Studio would write now
        $Want = if ($Remove) { Get-DetectText $App '' $Branch -Gone } else { Get-DetectText $App $Version $Branch -Exact $Exact }
        if (($Text -replace '\r\n', "`n").Trim() -eq ($Want -replace '\r\n', "`n").Trim()) { Add PASS 'Detect.ps1 matches the script' }
        else { Add FAIL 'Detect.ps1 does not match the script, so Intune could report the wrong result' $Fix }
        return
    }
    $Words = @($Ast.FindAll({ $args[0] -is [Management.Automation.Language.StringConstantExpressionAst] }, $true) | ForEach-Object { $_.Value })
    if ($App -notin $Words -and "$App*" -notin $Words) { Add FAIL "Detect.ps1 does not look for '$App'" $Fix }
    elseif (-not $Remove -and $Version -and $Version -notin $Words) { Add FAIL "Detect.ps1 does not look for version $Version, so Intune would report the wrong result" $Fix }
    elseif ($Branch -and $Branch -notin $Words) { Add FAIL "Detect.ps1 does not keep to the $Branch release line" $Fix }
    else { Add PASS 'Detect.ps1 matches the script' }
}

function Read-Hash($Root) {    # the SHA-256 of each file Studio put in Files, by name. The first line of the file is the installer, which is checked on its own
    $Known = @{}
    $File  = Join-Path (Join-Path $Root 'Source') 'SHA-256.txt'
    if (Test-Path -LiteralPath $File) { Get-Content -LiteralPath $File -Encoding UTF8 | Select-Object -Skip 1 | ForEach-Object { if ($_ -match '^([0-9A-Fa-f]{64})\s+(\S.*)$') { $Known[$Matches[2]] = $Matches[1] } } }
    $Known
}

function Save-Hash($Root, $New) {    # adds to that list. $New = name and SHA-256
    $File = Join-Path (Join-Path $Root 'Source') 'SHA-256.txt'
    if (-not (Test-Path -LiteralPath (Split-Path $File))) { return }
    $Known = Read-Hash $Root
    foreach ($Name in $New.Keys) { $Known[$Name] = $New[$Name] }
    $First = if (Test-Path -LiteralPath $File) { "$(Get-Content -LiteralPath $File -TotalCount 1 -Encoding UTF8)" } else { '' }    # blank for a removal package
    Set-Content -LiteralPath $File (@($First) + @($Known.Keys | Sort-Object | ForEach-Object { "$($Known[$_])  $_" })) -Encoding UTF8
}

function Get-Hash($Path) {    # name and SHA-256 of a file, or of every file in a folder, named as it will be in Files
    $Out  = @{}
    $Base = (Split-Path $Path).TrimEnd('\', '/').Length + 1
    $All  = if (Test-Path -LiteralPath $Path -PathType Leaf) { Get-Item -LiteralPath $Path -Force } else { Get-ChildItem -LiteralPath $Path -Recurse -File -Force }
    foreach ($One in $All) { $Out[$One.FullName.Substring($Base)] = (Get-FileHash -LiteralPath $One.FullName).Hash }
    $Out
}

function Test-Shared($Path) {    # true if someone other than you, Windows and administrators can change this file or a folder above it, or it could not be checked
    . ([scriptblock]::Create($Shared['Test-Open']))
    Test-Open $Path -Also "$([Security.Principal.WindowsIdentity]::GetCurrent().User)"
}

function Get-PackageFile {    # everything in the package folder except Studio itself
    Get-ChildItem -LiteralPath $Folder -Recurse -File | Where-Object { $_.Name -notin $Own -and -not $_.FullName.StartsWith("$PSScriptRoot\", 'OrdinalIgnoreCase') }
}

function Copy-Package($To) {    # a clean copy to wrap or test, so the original is never touched
    foreach ($File in Get-PackageFile | Where-Object { $_.Extension -notin $Junk }) {
        $Target = Join-Path $To $File.FullName.Substring($Folder.Length + 1)
        New-Item (Split-Path $Target) -ItemType Directory -Force | Out-Null
        Copy-Item -LiteralPath $File.FullName $Target -ErrorAction Stop
        if ((Get-Item -LiteralPath $Target -Force).Length -ne $File.Length) { throw "$($File.Name) did not copy in full. Check there is enough free space." }
    }
}

function New-TempFolder {
    Get-ChildItem ([IO.Path]::GetTempPath()) -Directory -Filter 'MERO-Studio-*' | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-1) } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue    # old tests
    $Dir = Join-Path ([IO.Path]::GetTempPath()) "MERO-Studio-$(Get-Random)"
    (New-Item $Dir -ItemType Directory).FullName
}

function Get-WrapTool {    # Microsoft's tool, downloaded once and kept beside Studio
    $Tool = Join-Path $PSScriptRoot 'IntuneWinAppUtil.exe'
    if (-not (Test-Path -LiteralPath $Tool)) {
        [Net.ServicePointManager]::SecurityProtocol = 'Tls12'
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest $ToolUrl -OutFile $Tool -UseBasicParsing
    }
    $Sig = Get-AuthenticodeSignature -LiteralPath $Tool
    if ($Sig.Status -ne 'Valid' -or ($Sig.SignerCertificate.Subject -replace '"[^"]*"') -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') {
        Remove-Item -LiteralPath $Tool -Force
        throw 'The wrapping tool is not signed by Microsoft, so it was deleted. Try again.'
    }
    $Tool
}

function Test-Standard { (Split-Path $Folder -Leaf) -eq 'Package' -and (Test-Path -LiteralPath (Join-Path (Split-Path $Folder) 'Source')) }    # made with New package
function Get-PackageName { if (Test-Standard) { Split-Path (Split-Path $Folder) -Leaf } else { $Pack.Name } }

function Get-OutputFolder { if (Test-Standard) { Join-Path (Split-Path $Folder) 'Output' } else { Join-Path (Split-Path $Folder) "Output\$(Get-PackageName)" } }

function New-IntunePackage {    # returns the finished .intunewin
    $Tool = Get-WrapTool
    $Temp = New-TempFolder
    $Name = Get-PackageName
    $Out  = Get-OutputFolder
    try {
        Copy-Package (Join-Path $Temp 'Package')
        New-Item $Out, (Join-Path $Temp 'Out') -ItemType Directory -Force | Out-Null
        $Run = Start-Process $Tool "-c `"$Temp\Package`" -s `"$($Pack.Script)`" -o `"$Temp\Out`" -q" -PassThru -WindowStyle Hidden
        $null = $Run.Handle    # or the exit code cannot be read
        while (-not $Run.HasExited) { Start-Sleep -Milliseconds 100; if ($UI) { Wait-Window } }
        $Made = Get-ChildItem (Join-Path $Temp 'Out') -Filter *.intunewin | Select-Object -First 1
        if ($Run.ExitCode) { throw "Microsoft's tool stopped with exit code $($Run.ExitCode), so nothing was saved." }
        if (-not $Made -or -not $Made.Length) { throw 'Microsoft''s tool finished without making a file.' }
        $File = Join-Path $Out "$Name.intunewin"
        Move-Item -LiteralPath $Made.FullName $File -Force -ErrorAction Stop
        if ((Get-Item -LiteralPath $File).Length -ne $Made.Length) { throw "$File was not saved in full." }
        Set-Content -LiteralPath (Join-Path $Out 'Check report.html') $Html -Encoding UTF8
        Set-Content -LiteralPath (Join-Path $Out 'Intune details.txt') (Get-IntuneText) -Encoding UTF8
        $File
    }
    finally { Remove-Item -LiteralPath $Temp -Recurse -Force -ErrorAction SilentlyContinue }
}

# Runs inside Windows Sandbox: install, check, uninstall, check
$SandboxTest = @'
$Host.UI.RawUI.WindowTitle = 'MERO Deploy Studio - Sandbox test'
Copy-Item C:\MERO\Package C:\Package -Recurse
Set-Location C:\Package
Write-Host 'This runs silently, as an administrator. It does not test the warning window, deferrals or running as System, so check those on a pilot PC.' -ForegroundColor Yellow
@@MATCHING@@

function Show-App($When) {             # lists what Add or Remove Programs says
    $Found = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                                'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { Test-AppName $_ @@APP@@ @@BRANCH@@ })
    Write-Host "${When}:"
    if ($Found) { $Found | ForEach-Object { Write-Host "    $($_.DisplayName)  $($_.DisplayVersion)" } } else { Write-Host '    not installed' }
    $script:Listed = $Found.Count
}
function Say($Good, $Yes, $No) { if ($Good) { Write-Host $Yes -ForegroundColor Green } else { Write-Host $No -ForegroundColor Red } }
function Step($Mode) {
    Write-Host "`n$Mode..." -ForegroundColor Cyan
    powershell.exe -ExecutionPolicy Bypass -File @@SCRIPT@@ -Mode $Mode @@SILENT@@
    Say ($LASTEXITCODE -in 0, 1641, 3010) "$Mode worked (exit code $LASTEXITCODE)" "$Mode failed (exit code $LASTEXITCODE)"
}
function Test-Detect {    # the script Intune will use
    if (-not (Test-Path C:\MERO\Detect.ps1)) { return }
    $null = powershell.exe -ExecutionPolicy Bypass -File C:\MERO\Detect.ps1
    Say ($LASTEXITCODE -eq 0) 'PASS - Detect.ps1 agrees, so Intune would report success' 'FAIL - Detect.ps1 does not agree, so Intune would report a failure'
}
@@STEPS@@
Write-Host "`nLogs are in C:\Windows\Logs\Software. Close the Sandbox when you are done." -ForegroundColor Cyan
'@

function New-SandboxTest($Old, $OldArgs, $Online) {    # returns the .wsb file to open. $Old = an older installer to put on first
    $Temp = New-TempFolder
    Copy-Package (Join-Path $Temp 'Package')
    if ($Pack.Remove -or $Pack.Version) { Set-Content (Join-Path $Temp 'Detect.ps1') $(if ($Pack.Remove) { Get-DetectText $Pack.App '' $Pack.Set.Branch -Gone } else { Get-DetectText $Pack.App $Pack.Version $Pack.Set.Branch -Exact ($Pack.Set.GoBack -eq $true) }) -Encoding UTF8 }
    $Steps = @()
    if ($Old) {
        New-Item (Join-Path $Temp 'Old') -ItemType Directory | Out-Null
        Copy-Item -LiteralPath $Old (Join-Path $Temp 'Old')
        $At = "C:\MERO\Old\$(Split-Path $Old -Leaf)"
        $Go = if ($Old -like '*.msi') { "'msiexec.exe' $(Quote "/i `"$At`" /qn /norestart")" } else { "$(Quote $At) $(Quote $OldArgs)" }
        $Steps += "Write-Host `"``nPutting the old version on...`" -ForegroundColor Cyan", "`$Run = Start-Process $Go -Wait -PassThru", 'Write-Host "Exit code $($Run.ExitCode)"', "Show-App 'Before your package'",
                  "Say (`$Listed -gt 0) 'The old version is on' 'The old version did not install, so this is not a fair test. Check its silent switch.'"
    }
    if ($Pack.Remove) { $Steps += 'Step Uninstall', "Show-App 'After your package'", "Say (`$Listed -eq 0) 'PASS - it has gone' 'FAIL - it is still there'", 'Test-Detect' }
    else {
        $Steps += 'Step Install', "Show-App 'After your package'", "Say (`$Listed -eq 1) 'PASS - one version is listed' 'FAIL - there should be exactly one version listed'", 'Test-Detect',
                  '$null = Read-Host "`nHave a look at the app, then press Enter to test the uninstall"', 'Step Uninstall', "Show-App 'After the uninstall'", "Say (`$Listed -eq 0) 'PASS - it has gone' 'FAIL - it is still there'"
    }
    $Test = Fill $SandboxTest @{ '@@STEPS@@' = $Steps -join "`r`n"; '@@SILENT@@' = $(if ($Pack.Silent) { '-Silent' }); '@@SCRIPT@@' = Quote $Pack.Script; '@@MATCHING@@' = $Shared['Test-AppName']; '@@APP@@' = Quote $Pack.App; '@@BRANCH@@' = Quote $Pack.Set.Branch }
    Set-Content (Join-Path $Temp 'Test.ps1') $Test -Encoding UTF8
    $File = Join-Path $Temp 'Test.wsb'
    [IO.File]::WriteAllText($File, @"
<Configuration>
  <Networking>$(if ($Online) { 'Default' } else { 'Disable' })</Networking>
  <ClipboardRedirection>Disable</ClipboardRedirection>
  <MappedFolders><MappedFolder><HostFolder>$([Security.SecurityElement]::Escape($Temp))</HostFolder><SandboxFolder>C:\MERO</SandboxFolder><ReadOnly>true</ReadOnly></MappedFolder></MappedFolders>
  <LogonCommand><Command>cmd.exe /c start powershell.exe -NoExit -ExecutionPolicy Bypass -File C:\MERO\Test.ps1</Command></LogonCommand>
</Configuration>
"@)
    $File
}

function Test-Squashed($Short, $Long) {    # is the first the second with dots left out? Notepad++ 8.9.6.4 calls itself 8.964 inside its installer
    $One, $Two = ($Short, $Long) | ForEach-Object { "$_" -replace '(\.0+)+$' }
    $One -and $Two -and ($One -split '\.').Count -lt ($Two -split '\.').Count -and ($One -replace '\.') -eq ($Two -replace '\.')
}

function Get-InstallerInfo($File) {    # name, vendor, version and process, from the best place that knows
    $Info = @{ Sure = $true }
    if ($File.Extension -eq '.msi') { $Info.Name = Get-MsiValue $File.FullName 'ProductName'; $Info.Version = Get-MsiValue $File.FullName 'ProductVersion'; $Info.Vendor = Get-MsiValue $File.FullName 'Manufacturer' }
    else                            { $Info.Name = $File.VersionInfo.ProductName; $Info.Version = $File.VersionInfo.ProductVersion; $Info.Vendor = $File.VersionInfo.CompanyName }
    if ("$(Get-VerText $Info.Version)" -notmatch '[1-9]') { $Info.Version = '' }

    # The file name: vlc-3.0.24-win64.exe is vlc, 3.0.24
    if (-not $Info.Version -and $File.BaseName -match '\d+(\.\d+)+') { $Info.Version = $Matches[0] }
    $Short = if ($File.BaseName -match '^(7z|[A-Za-z]+)') { $Matches[1] -replace '(setup|installer|install)$' }

    # The list of known apps, then the same app installed on this PC
    $Known = $(try { Import-Csv (Join-Path $PSScriptRoot 'Known apps.csv') -ErrorAction Stop } catch { }) | Where-Object { $_.File -eq $Short } | Select-Object -First 1
    $Plain = "$($Info.Name)".Trim() -replace '\s*\((x64|x86|64-bit|32-bit).*$' -replace '\s+v?\d+(\.\d+)+.*$'    # without the version
    $Look  = if ($Plain) { '^' + [regex]::Escape($Plain) } elseif ($Short.Length -ge 3) { "\b$Short\b" }
    $Here  = if ($Look) {
        Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                         'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -match $Look } | Sort-Object { $_.DisplayName.Length } | Select-Object -First 1
    }
    $Listed = if ($File.Extension -eq '.exe') { Get-ListedApp "$($File.BaseName).exe" }
    $Mine   = Get-MyApp $File    # yours win over every other list
    if ($File.Extension -ne '.msi' -or -not $Info.Name) {    # an .msi always knows its own name
        if     ($Known.AppName) { $Info.Name = $Known.AppName }
        elseif ($Here)          { $Info.Name = $Here.DisplayName }
        elseif (-not $Info.Name -and $Listed) { $Info.Name = $Listed.AppName }
    }
    if ($Mine.AppName) { $Info.Name = $Mine.AppName }
    if ($Mine.Vendor)  { $Info.Vendor = $Mine.Vendor }
    if (-not $Info.Vendor) { $Info.Vendor = if ($Known) { $Known.Vendor } elseif ($Here.Publisher) { $Here.Publisher } else { Get-Signer $File.FullName } }
    $Info.CloseApps = if ($Mine.CloseApps) { $Mine.CloseApps } elseif ($Known) { $Known.CloseApps } elseif ($Here.DisplayIcon -match '([^\\"]+)\.exe' -and $Matches[1] -notmatch 'unins|setup|install|msiexec') { $Matches[1] }
    $Info.UninstallArgs = if ($Mine.UninstallArgs) { $Mine.UninstallArgs } elseif ($Known.UninstallArgs) { $Known.UninstallArgs } else { $Listed.UninstallArgs }
    $Info.InstallArgs   = if ($Mine.InstallArgs -and $File.Extension -ne '.msi') { $Mine.InstallArgs } elseif ($Known.InstallArgs) { $Known.InstallArgs } else { $Listed.InstallArgs }    # Known apps.csv is ours and yours, so it wins
    $Info.WingetId      = if ($Known.WingetId)    { $Known.WingetId }    else { $Listed.WingetId }
    $Info.MsiArgs       = if ($Mine.InstallArgs) { $Mine.InstallArgs } else { $Known.MsiArgs }
    $Info.Mine          = [bool]$Mine
    if (-not $Info.Name) { $Info.Name = $Short; $Info.Sure = $false }    # only a guess

    if ($Mine.AppName) { $Info.Name = $Mine.AppName } else { $Info.Name = ("$($Info.Name)".Trim() -replace '\s*\((x64|x86|64-bit|32-bit).*$' -replace '\s+v?\d+(\.\d+)+.*$').TrimEnd(' -') }
    $Info.Version = if (Get-VerText $Info.Version) { (Get-VerText $Info.Version) -replace '^(\d+\.\d+.*?)(\.0+)+$', '$1' }    # 26.01.00.0 is 26.01
    if ($File.Extension -ne '.msi') {    # Windows lists the version with all its dots, so that is the one to look for
        $Info.Named = Get-VerText $File.BaseName
        if (Test-Squashed $Info.Version $Info.Named) { $Info.Squashed = $Info.Version; $Info.Version = $Info.Named }
    }
    $Info.Vendor  = "$($Info.Vendor)" -replace '\s*\S+@\S+' -replace ',?\s+(Inc|Ltd|Limited|LLC|Corp|Corporation|GmbH|AG|SA|BV|Foundation)\b.*$'
    $Info
}

function Get-Signer($Path) { (Get-AuthenticodeSignature -LiteralPath $Path).SignerCertificate.Subject -replace '^CN=("([^"]+)"|([^,]+)).*', '$2$3' }

function Get-Branch($Name, $Version, $Arch) {    # the release line, for apps where 6.0 and 8.0 are meant to sit side by side. Nothing for the rest
    $Part = "$Version" -split '\.'
    if     ($Name -match '\.NET\b|\bPython\b')                                                 { "$($Part[0]).$($Part[1]) $Arch" }
    elseif ($Name -match '\b(Java|JDK|JRE|OpenJDK|Temurin|Corretto|Zulu)\b|Visual C\+\+.*Redist') { "$($Part[0]) $Arch" }
}

function Get-Suggestion($Path) {    # the settings for a new package
    $File = Get-Item -LiteralPath $Path
    $Info = Get-InstallerInfo $File
    $Msts = @(if ($File.Extension -eq '.msi') { Get-ChildItem -LiteralPath $File.DirectoryName -Filter '*.mst' })
    if ($File.Extension -eq '.msi' -and -not $Info.MsiArgs) {    # an .msi whose features are all off needs a level to install anything
        $Facts = Get-MsiFacts $Path '' ''
        if ($Facts.Features -and -not $Facts.On -and -not $Facts.Picked) { $Info.MsiArgs = "INSTALLLEVEL=$($Facts.Needs)" }
    }
    [GC]::Collect(); [GC]::WaitForPendingFinalizers()    # let go of the .msi and .mst
    $Kind = if ($File.Extension -eq '.exe') { Get-InstallerKind $Path }
    $Arch = if ($File.Name -match 'arm64|aarch64') { 'arm64' } elseif ($File.Name -match 'x86(?!_64)|win32|ia32|32-?bit') { 'x86' } else { 'x64' }
    $Line = if ($Info.Version) { Get-Branch $Info.Name $Info.Version $Arch }
    @{
        Branch        = "$Line"
        Vendor        = $Info.Vendor
        AppName       = $Info.Name
        Version       = $Info.Version
        Arch          = $Arch
        InstallArgs   = if ($File.Extension -eq '.msi') { "$($Info.MsiArgs)" } elseif ($Info.InstallArgs) { "$($Info.InstallArgs)" } else { "$($Kind.Use)" }    # My apps.csv first, then Known apps.csv, Winget apps.csv and the installer type
        UninstallArgs = if ($Info.UninstallArgs) { $Info.UninstallArgs } else { "$($Kind.Use -replace '/s /v"/qn"', '/s')" }
        RemoveOld     = if ($Line) { 'No' } else { 'Yes' }    # a leftover old version is what scanners keep flagging, but runtimes look after their own
        Transform     = ''
        Beside        = $Msts.Name -join ', '    # .mst files beside the .msi. Not used unless asked for, because one can change what a signed .msi does
        CloseApps     = "$($Info.CloseApps)"
    }
}

function Assert-Setting($Set) {    # stops before anything is made with a version or release line that would never match
    foreach ($Key in $Set.Keys) { if ("$($Set[$Key])" -match '[\x00-\x1F]') { throw "$Key has a line break or another hidden character in it. Type it again by hand." } }
    if ($Set.ContainsKey('Version') -and -not (Test-Version "$($Set.Version)".Trim())) { throw "'$($Set.Version)' is not a version number. It needs two to four numbers and nothing else, like 3.0 or 3.0.24." }
    if (-not (Test-Branch "$($Set.Branch)".Trim())) { throw "'$($Set.Branch)' is not a release line. Use the start of the version, such as 8.0 or 8.0 x64, or leave it blank." }
    if ("$($Set.GoBack)" -like 'y*' -and -not "$($Set.Branch)".Trim() -and (Get-Branch "$($Set.AppName)" '1.0' 'x64')) { throw "$($Set.AppName) can have several versions side by side, and going back would remove every newer one. Set the release line, such as 8.0 x64, or untick Go back." }
    if ("$($Set.RemoveOld)" -like 'y*' -and -not "$($Set.Branch)".Trim() -and (Get-Branch "$($Set.AppName)" '1.0' 'x64')) { throw "$($Set.AppName) can have several versions side by side, and this would remove every older one. Set the release line, such as 8.0 x64, or turn off Remove older versions." }
}

function Plain($Text) { "$Text" -replace '[<>]' -replace '\s+', ' ' }    # safe to put in a comment

function Get-DetectText($App, $Version, $Branch, [switch]$Gone, $Exact) {    # $Exact = this version and nothing newer, for a package that goes back
    Fill $(if ($Gone) { $DetectGone } elseif ($Exact) { $DetectExact } else { $Detect }) @{ '@@NAME@@' = Plain $App; '@@MATCHING@@' = $Matching; '@@APP@@' = Quote $App; '@@VERSION@@' = Quote $Version; '@@BRANCH@@' = Quote $Branch }
}

function New-Package($Path, $Set, $In) {    # makes the standard folders and returns the Package one
    $Slug = $Set.AppName -replace '\W'
    if (-not $Slug -or -not ($Set.Vendor -replace '\W') -or -not $Set.Version) { throw 'The vendor, app name and version are needed for the folder name.' }
    Assert-Setting $Set
    $Vendor  = $Set.Vendor -replace '\W'
    $Product = ($Set.AppName -replace "^$([regex]::Escape($Set.Vendor))\s+" -replace '[^\w.-]+', '_').Trim('_')
    $Name    = $NameFormat.Replace('{Vendor}', $Vendor).Replace('{Product}', $Product).Replace('{Version}', $Set.Version).Replace('{Arch}', $Set.Arch) -replace '[\\/:*?"<>|]'
    $Rev     = 1
    while (Test-Path -LiteralPath (Join-Path $In $Name.Replace('{Revision}', $Rev))) { $Rev++ }    # same version again = next revision
    $Root = Join-Path $In $Name.Replace('{Revision}', $Rev)
    $New  = Join-Path $Root 'Package'
    foreach ($Dir in 'Source', 'Detection', 'Output', 'Docs') { New-Item (Join-Path $Root $Dir) -ItemType Directory -Force | Out-Null }
    New-Item (Join-Path $New 'Files') -ItemType Directory -Force | Out-Null

    $File     = Get-Item -LiteralPath $Path
    $MstFrom  = if ($File.Extension -eq '.msi' -and $Set.Transform) { if ([IO.Path]::IsPathRooted($Set.Transform)) { $Set.Transform } else { Join-Path $File.DirectoryName $Set.Transform } }
    $Set.Transform = if ($MstFrom) { Split-Path $MstFrom -Leaf } else { '' }
    $Template = $PSScriptRoot
    $Text = [IO.File]::ReadAllText((Join-Path $Template 'MERO-Deploy-App.ps1'))
    $Text = $Text.Replace('TODAY', (Get-Date -Format 'dd\/MM\/yyyy')).Replace('MERO-Deploy-App', "MERO-Deploy-$Slug").Replace('INSTALLER', $File.Name).Replace('APPNAME', (Plain $Set.AppName))    # the app name last, in case it has one of the other words in it
    $Script = Join-Path $New "MERO-Deploy-$Slug.ps1"
    [IO.File]::WriteAllText($Script, $Text, (New-Object Text.UTF8Encoding $true))
    $Close = @("$($Set.CloseApps)" -split ',' | ForEach-Object { $_.Trim() -replace '\.exe$' } | Where-Object { $_ } | ForEach-Object { Quote $_ }) -join ','
    Write-Script $Script @{ AppName = Quote $Set.AppName; Version = Quote $Set.Version; Branch = Quote $Set.Branch; InstallArgs = Quote $Set.InstallArgs; UninstallArgs = Quote $Set.UninstallArgs; Installer = Quote $File.Name; Transform = Quote $Set.Transform
                            CloseApps = $(if ($Close) { $Close } else { "''" }); RemoveOld = $(if ($Set.RemoveOld -like 'y*') { '$true' } else { '$false' }); Developer = $Set.Developer }
    Set-Content -LiteralPath (Join-Path $Root 'Detection\Detect.ps1') (Get-DetectText $Set.AppName $Set.Version $Set.Branch) -Encoding UTF8
    Copy-Item -LiteralPath $Path (Join-Path $New 'Files')
    if ($File.Extension -eq '.msi') { foreach ($Cab in (Get-MsiFacts $Path).Cabs | Where-Object { $_ -notmatch '[\\/:]' }) { Copy-Item -LiteralPath (Join-Path $File.DirectoryName $Cab) (Join-Path $New 'Files') -ErrorAction SilentlyContinue } }    # the .cab files it needs beside it
    if ($MstFrom) { Copy-Item -LiteralPath $MstFrom (Join-Path $New 'Files') -ErrorAction SilentlyContinue }
    if ((Get-AuthenticodeSignature -LiteralPath $Path).Status -eq 'Valid') { Unblock-File -LiteralPath (Join-Path (Join-Path $New 'Files') $File.Name) -ErrorAction SilentlyContinue }    # signed, so clear the 'downloaded' mark that can hang an install
    Copy-Item -LiteralPath $Path (Join-Path $Root 'Source')
    Set-Content -LiteralPath (Join-Path $Root 'Source\SHA-256.txt') "$((Get-FileHash -LiteralPath $Path).Hash)  $($File.Name)" -Encoding UTF8
    Copy-Item (Get-CompanyLogo (Join-Path $Template 'Logo.png')) (Join-Path $New 'Logo.png')    # the user sees your logo if you have added one
    [void](New-RunFile $New)
    $New
}

$RunFile = @'
@echo off
rem MERO Deploy: double-click to @@WORD@@ @@APPNAME@@ on THIS PC, as administrator.
set "NoDefaultCurrentDirectoryInExePath=1"
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
rem For testing. It is not wrapped. Intune runs the script as System, so test there too.
chcp 65001 >nul
title MERO Deploy - @@WORD@@ @@APPNAME@@
fltmc >nul 2>&1 && goto run
rem Not running as administrator yet, so ask for it
set "ME=%~f0"
"%PS%" -NoProfile -Command "Start-Process -FilePath $env:ME -Verb RunAs"
exit /b

:run
pushd "%~dp0@@FOLDER@@"
set "NoDefaultCurrentDirectoryInExePath="
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "@@SCRIPT@@" -Mode @@MODE@@
set "CODE=%errorlevel%"
popd
echo.
if "%CODE%"=="0"    echo   Worked. Exit code 0.
if "%CODE%"=="3010" echo   Worked, but Windows needs a restart. Exit code 3010.
if "%CODE%"=="1641" echo   Worked, and Windows is restarting. Exit code 1641.
if "%CODE%"=="1602" echo   Put off by the user. Exit code 1602.
if not "%CODE%"=="0" if not "%CODE%"=="3010" if not "%CODE%"=="1641" if not "%CODE%"=="1602" echo   Failed. Exit code %CODE%.
echo   Log: %windir%\Logs\Software
echo.
pause
'@

function New-RunFile($Path) {    # Install.cmd and Uninstall.cmd beside a package folder, to double-click
    $Script = (Get-ChildItem -LiteralPath $Path -Filter 'MERO-Deploy-*.ps1' | Where-Object { $_.Name -notin $Own } | Select-Object -First 1)
    $Text   = [IO.File]::ReadAllText($Script.FullName)
    $App    = if ($Text -match "(?m)^\`$AppName\s*=\s*'((?:[^']|'')*)'") { $Matches[1].Replace("''", "'") -replace '[&|<>^%!"]|@@' -replace '\s+', ' ' } else { 'the app' }
    $Leaf   = Split-Path $Path -Leaf
    $Extra  = if ($Leaf -eq 'Package') { '' } else { " $Leaf" }    # keeps the names apart when packages share a folder
    $Modes  = if ($Text -match '(?m)^\$RemoveOnly\s*=\s*\$true') { @('Uninstall') } else { 'Install', 'Uninstall' }
    foreach ($Mode in $Modes) {
        $Out = Join-Path (Split-Path $Path) "$Mode$Extra.cmd"
        $Cmd = $RunFile.Replace('@@WORD@@', $Mode.ToLower()).Replace('@@APPNAME@@', $App).Replace('@@FOLDER@@', $Leaf.Replace('%', '%%')).Replace('@@SCRIPT@@', $Script.Name.Replace('%', '%%')).Replace('@@MODE@@', $Mode)
        [IO.File]::WriteAllText($Out, ($Cmd -replace '\r?\n', "`r`n"), (New-Object Text.UTF8Encoding $false))
        $Out
    }
}

function Get-RawEdit($Text) {    # lines changed outside the settings and the four step blocks, which an update would lose. $null if the script is too old to compare
    $New = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'MERO-Deploy-App.ps1'))
    $Is  = '(?m)^\s+Version:\s+([\d.]+)'
    if ([regex]::Match($Text, $Is).Groups[1].Value -ne [regex]::Match($New, $Is).Groups[1].Value) { return $null }
    $Bare = foreach ($One in $New, $Text) {
        $Lines = Get-ScriptLine $One
        $Until = $One.IndexOf('# ---- Script ----')
        foreach ($Line in $Lines.Values | Where-Object { $_.Extent.StartOffset -lt $Until } | Sort-Object { -$_.Extent.StartOffset }) { $One = $One.Remove($Line.Extent.StartOffset, $Line.Extent.EndOffset - $Line.Extent.StartOffset) }
        , @($One.Substring($One.IndexOf('#>') + 2) -split '\r?\n' | ForEach-Object { ($_ -replace '\s+', ' ').Trim() } | Where-Object { $_ })
    }
    $Diff = @(Compare-Object $Bare[0] $Bare[1] | ForEach-Object { $_.InputObject })
    if (-not $Diff -and ($Bare[0] -join "`n") -cne ($Bare[1] -join "`n")) { $Diff = @('(some lines are in a different order)') }
    , $Diff
}

function Copy-Custom($New, [switch]$NoFiles) {    # your settings and own steps from the open package, put into a new one
    $Lines   = Get-ScriptLine ([IO.File]::ReadAllText((Join-Path $Folder $Pack.Script)))
    $OldData = Read-Script (Join-Path $Folder $Pack.Script)
    $Keep = @{}
    foreach ($Name in 'WarnSeconds', 'DoneSeconds', 'MaxDefers', 'MaxMissed', 'TrustOpenFolder', 'WaitMinutes', 'DeferCode', 'Logo', 'WindowTitle', 'OkCodes') { if ($Lines.ContainsKey($Name)) { $Keep[$Name] = "$($Lines[$Name])" } }
    foreach ($Name in $Slots) { if ($OldData.ContainsKey($Name)) { $Keep[$Name] = $OldData[$Name] } }
    Write-Script (Get-ChildItem -LiteralPath $New -Filter 'MERO-Deploy-*.ps1').FullName $Keep
    if ($NoFiles) { return }
    Get-ChildItem -LiteralPath (Join-Path $Folder 'Files') -ErrorAction SilentlyContinue | ForEach-Object { Copy-Item -LiteralPath $_.FullName (Join-Path $New 'Files') -Recurse -Force }
    $Known = Read-Hash (Split-Path $Folder)
    if ((Test-Standard) -and $Known.Count) { Save-Hash (Split-Path $New) $Known }
    if (Test-Path -LiteralPath (Join-Path $Folder 'Logo.png')) { Copy-Item -LiteralPath (Join-Path $Folder 'Logo.png') $New -Force }
}

function Update-Package($Path, $Set) {    # a new version of the open package, with everything you changed carried over
    $OldFolder = $Folder
    $OldRoot   = if (Test-Standard) { Split-Path $Folder } else { $Folder }
    $OldText   = [IO.File]::ReadAllText((Join-Path $Folder $Pack.Script))
    $Lines     = Get-ScriptLine $OldText
    $OldData   = Read-Script (Join-Path $Folder $Pack.Script)
    $New       = New-Package $Path $Set (Split-Path $OldRoot)

    Copy-Custom $New -NoFiles

    $Main = @($Pack.Installer.Name) + @(if ($Pack.Installer.Extension -eq '.msi') { (Get-MsiFacts $Pack.Installer.FullName).Cabs }) + @(Get-ChildItem -LiteralPath (Join-Path $OldFolder 'Files') -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq $Pack.Set.Installer -or $_.Name -like $Pack.Set.Installer } | ForEach-Object { $_.Name })
    Get-ChildItem -LiteralPath (Join-Path $OldFolder 'Files') -ErrorAction SilentlyContinue | Where-Object { $_.Name -notin $Main -and -not (Test-Path -LiteralPath (Join-Path (Join-Path $New 'Files') $_.Name)) } | ForEach-Object { Copy-Item -LiteralPath $_.FullName (Join-Path $New 'Files') -Recurse -Force }    # prerequisites and config files, but not over the new installer's own files
    Get-ChildItem -LiteralPath $OldFolder | Where-Object { $_.Name -ne 'Files' -and $_.Name -notlike 'MERO-Deploy-*.ps1' -and $_.Name -notin $Own -and $_.Name -ne 'Template' -and $_.Extension -notin $Junk } | ForEach-Object { Copy-Item -LiteralPath $_.FullName $New -Recurse -Force }    # logo and anything else you added
    $Known = Read-Hash $OldRoot
    foreach ($Name in @($Known.Keys)) { if ($Name -in $Main -or -not (Test-Path -LiteralPath (Join-Path (Join-Path $New 'Files') $Name))) { $Known.Remove($Name) } }
    if ($Known.Count) { Save-Hash (Split-Path $New) $Known }    # the SHA-256 from when each was added, not from now, so a change made since still shows
    $Recipe = Join-Path (Join-Path $OldRoot 'Docs') 'Recipe.json'
    if (Test-Path -LiteralPath $Recipe) { Copy-Item -LiteralPath $Recipe (Join-Path (Split-Path $New) 'Docs') }
    $New
}

function New-RemovalPackage($Set, $In) {    # the same script, switched to only take the app off
    $Slug = $Set.AppName -replace '\W'
    if ($Slug.Length -lt 3) { throw 'Type the app name as shown in Add or Remove Programs, at least 3 letters, so it cannot match the wrong app.' }
    Assert-Setting $Set
    $Name = "Remove_$(($Set.AppName -replace '[^\w.-]+', '_').Trim('_'))_r"
    $Rev  = 1
    while (Test-Path -LiteralPath (Join-Path $In "$Name$Rev")) { $Rev++ }
    $Root = Join-Path $In "$Name$Rev"
    $New  = Join-Path $Root 'Package'
    foreach ($Dir in 'Package\Files', 'Source', 'Detection', 'Output', 'Docs') { New-Item (Join-Path $Root $Dir) -ItemType Directory -Force | Out-Null }
    $Template = $PSScriptRoot
    $File = Join-Path $New "MERO-Deploy-Remove$Slug.ps1"
    $Text = [IO.File]::ReadAllText((Join-Path $Template 'MERO-Deploy-App.ps1')).Replace('Installs or uninstalls APPNAME.', 'Takes APPNAME off the PC.').Replace('TODAY', (Get-Date -Format 'dd\/MM\/yyyy')).Replace('MERO-Deploy-App', "MERO-Deploy-Remove$Slug").Replace('INSTALLER', '(none needed)').Replace('APPNAME', (Plain $Set.AppName))
    [IO.File]::WriteAllText($File, $Text, (New-Object Text.UTF8Encoding $true))
    $Close = @($Set.CloseApps -split ',' | ForEach-Object { $_.Trim() -replace '\.exe$' } | Where-Object { $_ } | ForEach-Object { Quote $_ }) -join ','
    Write-Script $File @{ AppName = Quote $Set.AppName; Branch = Quote $Set.Branch; Installer = "''"; InstallArgs = "''"; UninstallArgs = Quote $Set.UninstallArgs; CloseApps = $(if ($Close) { $Close } else { "''" }); RemoveOnly = '$true'; WindowTitle = "'Software removal'"; Developer = $Set.Developer }
    Set-Content -LiteralPath (Join-Path (Join-Path $Root 'Detection') 'Detect.ps1') (Get-DetectText $Set.AppName '' $Set.Branch -Gone) -Encoding UTF8
    Copy-Item (Get-CompanyLogo (Join-Path $Template 'Logo.png')) (Join-Path $New 'Logo.png')
    [void](New-RunFile $New)
    $New
}

function Get-RemediationFolder { Join-Path (Split-Path $Folder) $(if (Test-Standard) { 'Remediation' } else { "Remediation $($Pack.App -replace '[\\/:*?"<>|]')" }) }

function New-OldRemoval($Set, $Dir) {    # Intune Remediation scripts that find and remove versions older than the one you deploy
    if (($Set.AppName -replace '\W').Length -lt 3) { throw 'Type the app name as shown in Add or Remove Programs, at least 3 letters, so it cannot match the wrong app.' }
    Assert-Setting $Set
    $Close = @($Set.CloseApps -split ',' | ForEach-Object { $_.Trim() -replace '\.exe$' } | Where-Object { $_ } | ForEach-Object { Quote $_ }) -join ', '
    $Fill  = @{
        '@@TODAY@@' = Get-Date -Format 'dd\/MM\/yyyy'; '@@NAME@@' = Plain $Set.AppName; '@@BRANCH@@' = Quote $Set.Branch; '@@VERSION@@' = Quote $Set.Version; '@@APP@@' = Quote $Set.AppName
        '@@SWITCH@@' = Quote $Set.UninstallArgs; '@@CLOSE@@' = $(if ($Close) { $Close } else { "''" })
        '@@NEEDNEW@@' = $(if ($Set.NeedNew -like 'n*') { '$false' } else { '$true' }); '@@REPORT@@' = $(if ($Set.ReportOnly -like 'n*') { '$false' } else { '$true' })
    }
    New-Item $Dir -ItemType Directory -Force | Out-Null
    foreach ($Name in $OldRemoval.Keys) {
        $Text = $OldRemoval[$Name].Replace('@@COMMON@@', $OldCommon).Replace('@@HIDE@@', $Shared['Hide-Value']).Replace('@@OPEN@@', $Shared['Test-Open']).Replace('@@MATCHING@@', $Matching)
        $Text = Fill $Text $Fill
        if ($Name -like '*.ps1') { $Text = Set-Developer $Text $Set.Developer; [void](Get-ScriptLine $Text) }    # stops here if there is a mistake in it
        Set-Content -LiteralPath (Join-Path $Dir $Name) ($Text -replace '\r?\n', "`r`n") -Encoding UTF8
    }
    $Dir
}

# The part both scripts share, so they always agree on what is old
$OldCommon = @'
# ---- Script ----
@@MATCHING@@

function Get-Dir($One) {               # the folder an app lives in, or nothing if it does not say
    $Path = if ($One.InstallLocation) { $One.InstallLocation }
            elseif ($One.UninstallString -notmatch 'msiexec' -and $One.UninstallString -match '^"?(.+?)\\[^\\]+\.exe') { $Matches[1] }
            elseif ($One.DisplayIcon -match '^"?(.+?)\\[^\\]+\.(exe|ico)' -and $Matches[1] -notlike "$env:windir*") { $Matches[1] }
    if ($Path) { $Path.Trim('" \') + '\' }
}
$All = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                          'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
    Where-Object { (Test-AppName $_ $App $Branch) -and $_.DisplayVersion -match '\d' })
$Old  = @($All | Where-Object { (Get-Ver $_.DisplayVersion) -lt (Get-Ver $Version) })
$New  = @($All | Where-Object { (Get-Ver $_.DisplayVersion) -ge (Get-Ver $Version) })
$Dirs = @($New | ForEach-Object { Get-Dir $_ })
$Same = @($Old | Where-Object { $One = Get-Dir $_; $New -and (-not $One -or $Dirs.Count -lt $New.Count -or ($Dirs | Where-Object { $_.StartsWith($One, 'OrdinalIgnoreCase') -or $One.StartsWith($_, 'OrdinalIgnoreCase') })) })
$Go   = @($Old | Where-Object { $_ -notin $Same })    # safe to remove
$List = ($Old | ForEach-Object { "$($_.DisplayName) ($($_.DisplayVersion))" }) -join ', '

if (-not $Old)                  { Write-Output "No $App older than $Version"; exit 0 }
if ($NeedNew -and -not $New)    { Write-Output "Left alone, $Version is not installed yet: $List"; exit 0 }
if (-not $Go)                   { Write-Output "Left alone, it shares a folder with the new version, or one of them does not say which folder it is in. Redeploy the package, which removes old versions first: $List"; exit 0 }
'@

$OldRemoval = @{
    'Detect.ps1' = @'
<#
    Company:   MERO Corporation
    Author:    MERO Endpoint
    Date:      @@TODAY@@
    About:     Finds @@NAME@@ older than the version you deploy
    Intune:    Remediations, detection script. Logged-on credentials: No. 64-bit PowerShell: Yes
#>
# ---- Settings (keep them the same in both scripts) ----
$App     = @@APP@@
$Version = @@VERSION@@ # anything older than this is old
$Branch  = @@BRANCH@@ # only this release line, such as 8.0 x64 ('' = every version)
$NeedNew = @@NEEDNEW@@ # $true = leave a PC alone until it has the new version

@@COMMON@@

Write-Output "Found: $List"
exit 1
'@
    'Remediate.ps1' = @'
<#
    Company:   MERO Corporation
    Author:    MERO Endpoint
    Date:      @@TODAY@@
    About:     Removes @@NAME@@ older than the version you deploy
    Intune:    Remediations, remediation script. Logged-on credentials: No. 64-bit PowerShell: Yes
#>
# ---- Settings (keep the first four the same in both scripts) ----
$App        = @@APP@@
$Version    = @@VERSION@@ # anything older than this is removed
$Branch     = @@BRANCH@@ # only this release line, such as 8.0 x64 ('' = every version)
$NeedNew    = @@NEEDNEW@@ # $true = leave a PC alone until it has the new version
$ReportOnly = @@REPORT@@ # $true = only say what it would do. Change to $false to remove
$Switch     = @@SWITCH@@ # silent switch, for an .exe version that does not give its own
$IfOpen     = @@CLOSE@@ # leave it for the next run while one of these is open

@@COMMON@@

@@HIDE@@

@@OPEN@@

if (-not $ReportOnly -and ($IfOpen -join '') -and (Get-Process $IfOpen -ErrorAction SilentlyContinue)) { Write-Output "$App is open, so it will try again next time"; exit 1 }

$Said = @()
foreach ($One in $Go) {
    if (-not (Test-Path -LiteralPath $One.PSPath)) { continue }    # already went with the one before it
    if (($One.WindowsInstaller -eq 1 -or $One.UninstallString -match 'msiexec') -and "$($One.PSChildName) $($One.UninstallString)" -match '(\{[0-9A-F-]{36}\})') { $Exe = 'msiexec.exe'; $Opt = "/x $($Matches[1]) /qn /norestart" }
    else {
        $Quiet = $One.QuietUninstallString
        $Line  = if ($Quiet) { $Quiet } else { $One.UninstallString }
        if ($Line -notmatch '^"([^"]+)"\s*(.*)$' -and $Line -notmatch '^(.+?\.exe)\s*(.*)$') { $Said += "Cannot read the uninstall command of $($One.DisplayName)"; continue }
        $Exe = $Matches[1]; $Opt = $Matches[2]
        if (-not $Quiet) {
            if (-not $Switch) { $Said += "No silent switch for $($One.DisplayName)"; continue }
            $Opt = "$Opt $Switch".Trim()
        }
        if (Test-Open $Exe $Opt) { $Said += "Left $($One.DisplayName) alone, because ordinary users may be able to change $Exe or a folder above it, it runs another file, or it could not be checked"; continue }
    }
    if ($ReportOnly) { $Said += "Would run: $Exe $(Hide-Value $Opt)"; continue }
    $More = if ($Opt) { @{ ArgumentList = $Opt } } else { @{} }
    $Run  = Start-Process $Exe @More -PassThru -WindowStyle Hidden
    $null = $Run.Handle                # or the exit code cannot be read later
    if (-not $Run.WaitForExit(1200000)) { $Said += "$($One.DisplayName) was not finished after 20 minutes, so it may be waiting for a click"; break }
    $Said += "$($One.DisplayName) ($($One.DisplayVersion)): exit code $($Run.ExitCode)"
}
if ($ReportOnly) { Write-Output "REPORT ONLY, nothing was changed. $($Said -join '. ')"; exit 0 }

$Waited = 0                            # some uninstallers carry on in the background
while (($Go | Where-Object { Test-Path -LiteralPath $_.PSPath }) -and $Waited -lt 60) { Start-Sleep 2; $Waited += 2 }
$Left = @($Go | Where-Object { Test-Path -LiteralPath $_.PSPath })
Write-Output "$(if ($Left) { "Still installed: $($Left.DisplayName -join ', '). " } else { 'Removed. ' })$($Said -join '. ')"
exit [int][bool]$Left
'@
    'How to use in Intune.txt' = @'
Remove old versions of @@NAME@@ (older than @@VERSION@@)

Intune: Devices > Scripts and remediations > Create
  Detection script:                      Detect.ps1
  Remediation script:                    Remediate.ps1
  Run using the logged-on credentials:   No
  Enforce script signature check:        No (Yes if you sign your scripts)
  Run script in 64-bit PowerShell:       Yes
  Schedule:                              Daily is a good start

1. Assign it to a small pilot group.
2. While $ReportOnly in Remediate.ps1 is $true, it changes nothing. It only says what it would run.
   In Intune, open the remediation, then Device status, and add the output columns to read it.
3. Happy with the list? Change $ReportOnly to $false in Remediate.ps1, upload it again, and test on the pilot group.
4. Then widen the group.

Good to know
  It has no installer in it. Your Win32 app installs the new version, this clears up what is left.
  It leaves a PC alone if the old and new versions share a folder, or if Windows does not say which folder one of them is in, because removing the old one could break the new one.
It only matches the exact app name, followed by nothing but a version, (x64) and the like.
  Copies people installed just for themselves need the per-user scripts: More > Make per-user removal scripts.
  Remediations need a licence that includes them, such as Windows Enterprise E3 or E5.
'@
}

function New-UserRemoval {    # Intune Remediation scripts for installs made by one user, for themselves
    $Dir = Join-Path (Get-RemediationFolder) 'Per-user copies'
    New-Item $Dir -ItemType Directory -Force | Out-Null
    $Dev  = (Read-Script (Join-Path $Folder $Pack.Script)).Developer
    foreach ($Name in $UserRemoval.Keys) {
        $Text = Fill $UserRemoval[$Name].Replace('@@HIDE@@', $Shared['Hide-Value']).Replace('@@MATCHING@@', $Shared['Test-AppName']) @{ '@@NAME@@' = Plain $Pack.App; '@@APP@@' = Quote $Pack.App; '@@BRANCH@@' = Quote $Pack.Set.Branch; '@@SWITCH@@' = Quote $Pack.Set.UninstallArgs; '@@TODAY@@' = Get-Date -Format 'dd\/MM\/yyyy' }
        $Text = Set-Developer $Text $Dev
        [void](Get-ScriptLine $Text)
        Set-Content -LiteralPath (Join-Path $Dir $Name) $Text -Encoding UTF8
    }
    $Dir
}

$UserRemoval = @{
    'Detect.ps1' = @'
<#
    Company:   MERO Corporation
    Author:    MERO Endpoint
    Date:      @@TODAY@@
    About:     Finds @@NAME@@ installed by one user, for themselves
    Intune:    Remediations. Run using the logged-on credentials: Yes. Run in 64-bit PowerShell: Yes
#>
@@MATCHING@@

$App = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue | Where-Object { Test-AppName $_ @@APP@@ @@BRANCH@@ }
if ($App) { Write-Output "Found $($App.DisplayName -join ', ')"; exit 1 }
Write-Output 'Not found'
exit 0
'@
    'Remediate.ps1' = @'
<#
    Company:   MERO Corporation
    Author:    MERO Endpoint
    Date:      @@TODAY@@
    About:     Removes @@NAME@@ installed by one user, for themselves
    Intune:    Remediations. Run using the logged-on credentials: Yes. Run in 64-bit PowerShell: Yes
#>
$Switch = @@SWITCH@@ # silent switch, used when the app does not give its own
@@MATCHING@@

@@HIDE@@

function Get-App { Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue | Where-Object { Test-AppName $_ @@APP@@ @@BRANCH@@ } }

foreach ($App in Get-App) {
    if (($App.WindowsInstaller -eq 1 -or $App.UninstallString -match 'msiexec') -and "$($App.PSChildName) $($App.UninstallString)" -match '(\{[0-9A-F-]{36}\})') { $Exe = 'msiexec.exe'; $Opt = "/x $($Matches[1]) /qn /norestart" }
    else {
        $Quiet = $App.QuietUninstallString
        $Line  = if ($Quiet) { $Quiet } else { $App.UninstallString }
        if ($Line -notmatch '^"([^"]+)"\s*(.*)$' -and $Line -notmatch '^(.+?\.exe)\s*(.*)$') { Write-Output "Cannot read the uninstall command of $($App.DisplayName)"; continue }
        $Exe = $Matches[1]; $Opt = $Matches[2]
        if (-not $Quiet) {
            if (-not $Switch) { Write-Output "No silent switch for $($App.DisplayName)"; continue }
            $Opt = "$Opt $Switch".Trim()
        }
    }
    Write-Output "Running: $Exe $(Hide-Value $Opt)"
    $More = if ($Opt) { @{ ArgumentList = $Opt } } else { @{} }
    $Run  = Start-Process $Exe @More -PassThru -WindowStyle Hidden
    if (-not $Run.WaitForExit(1200000)) { Write-Output "Not finished after 20 minutes, so it may be waiting for a click"; exit 1 }
}

$Waited = 0                            # some uninstallers carry on in the background
while ((Get-App) -and $Waited -lt 60) { Start-Sleep 2; $Waited += 2 }
if (Get-App) { Write-Output 'Still installed'; exit 1 }
Write-Output 'Removed'
exit 0
'@
}

$DetectGone = @'
# Intune detection script - @@NAME@@ has gone
@@MATCHING@@

$App = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
    Where-Object { Test-AppName $_ @@APP@@ @@BRANCH@@ }
if ($App) { exit 1 }
Write-Output 'confirmed'
exit 0
'@

$Detect = @'
# Intune detection script - @@NAME@@ @@VERSION@@ or newer
@@MATCHING@@

$App = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
    Where-Object { (Test-AppName $_ @@APP@@ @@BRANCH@@) -and (Get-Ver $_.DisplayVersion) -ge (Get-Ver @@VERSION@@) }
if ($App) { Write-Output 'confirmed'; exit 0 }
exit 1
'@

$DetectExact = @'
# Intune detection script - @@NAME@@ @@VERSION@@ and nothing newer
@@MATCHING@@

$App = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                          'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
    Where-Object { Test-AppName $_ @@APP@@ @@BRANCH@@ } | ForEach-Object { Get-Ver $_.DisplayVersion } | Sort-Object)
if ($App -and $App[-1] -eq (Get-Ver @@VERSION@@)) { Write-Output 'confirmed'; exit 0 }
exit 1
'@

# ---- Recipe ----
function Hide-Step($Code) {    # your own steps, as they are safe to print. Every piece of text in them is hidden unless it is known to be harmless: a path, a registry key, a program, or a switch that Hide-Value knows. Comments are left out
    $Tokens = $Errors = $null
    $Ast  = [Management.Automation.Language.Parser]::ParseInput($Code, [ref]$Tokens, [ref]$Errors)
    if ($Errors) { return '(not shown, because it could not be read)' }
    $Safe = '^(\$PSScriptRoot\\|[A-Za-z]:\\|HK(LM|CU|CR|U)?:?\\|HKEY_\w+\\|AppData\\|Software\\)[^;|&]*$|^(DWord|QWord|String|ExpandString|Disabled|Manual|Automatic|SilentlyContinue|Stop|Continue|Ignore|[\w-]+\.exe)$'
    $Swap = @(foreach ($Part in $Ast.FindAll({ $args[0] -is [Management.Automation.Language.StringConstantExpressionAst] -or $args[0] -is [Management.Automation.Language.ExpandableStringExpressionAst] -or $args[0] -is [Management.Automation.Language.ConstantExpressionAst] }, $true)) {
        $Up  = $Part.Parent
        $Cmd = $Up -is [Management.Automation.Language.CommandAst]
        if ($Up -is [Management.Automation.Language.MemberExpressionAst] -and $Up.Member -eq $Part) { continue }    # the name of a property, not a value
        if ($Cmd -and $Up.CommandElements[0] -eq $Part) { continue }                                              # the name of a command
        if ($Part -isnot [Management.Automation.Language.StringConstantExpressionAst] -and $Part -isnot [Management.Automation.Language.ExpandableStringExpressionAst]) {
            if ($Cmd -and "$($Part.Value)" -match '^-?\d{4,}$') { [pscustomobject]@{ From = $Part.Extent.StartOffset; To = $Part.Extent.EndOffset; New = '***' } }    # a long number handed to a command could be a PIN
            continue
        }
        $Value = "$($Part.Value)".Replace('`"', '"')
        $New   = if ($Cmd -and $Up.GetCommandName() -eq 'Run' -and $Up.CommandElements.Count -gt 2 -and $Up.CommandElements[2] -eq $Part) { "'" + (Hide-Value $Value).Replace("'", "''") + "'" } elseif ($Value -match $Safe) { continue } else { "'***'" }
        [pscustomobject]@{ From = $Part.Extent.StartOffset; To = $Part.Extent.EndOffset; New = $New }
    }) + @($Tokens | Where-Object { $_.Kind -eq 'Comment' } | ForEach-Object { [pscustomobject]@{ From = $_.Extent.StartOffset; To = $_.Extent.EndOffset; New = '' } })
    $Done = $Code.Length
    foreach ($One in @($Swap | Sort-Object @{ Expression = 'From'; Descending = $true }, @{ Expression = 'To'; Descending = $false })) {    # last first, so the positions stay right
        if ($One.To -gt $Done) { continue }    # inside one that is already hidden
        $Inside = @($Swap | Where-Object { $_ -ne $One -and $_.From -le $One.From -and $_.To -ge $One.To -and ($_.To - $_.From) -gt ($One.To - $One.From) })
        if ($Inside) { continue }              # the text around it is dealt with as a whole
        $Code = $Code.Substring(0, $One.From) + $One.New + $Code.Substring($One.To)
        $Done = $One.From
    }
    $Code
}

function Get-CompanyLogo($Else) {    # your own logo, saved once and used on every recipe and new package
    $Logo = Join-Path $PSScriptRoot 'Company.png'
    if (Test-Path -LiteralPath $Logo) { $Logo } else { $Else }
}

function Get-DocsFolder {
    $Docs = Join-Path (Split-Path $Folder) $(if (Test-Standard) { 'Docs' } else { "Output\$($Pack.Name)" })
    (New-Item $Docs -ItemType Directory -Force).FullName
}

function Get-RecipeAnswer {    # what was typed last time, or a sensible start
    $Old = Join-Path (Get-DocsFolder) 'Recipe.json'
    $Ans = @{ Vendor = $Pack.Vendor; Arch = 'x64'; Company = ''; PreparedBy = ''; Owner = ''; Licence = ''; Needs = 'None'; Notes = '' }
    if ((Get-PackageName) -match '^([^_]+)_.+_v[^_]+_([^_]+)_r\d') { $Ans.Vendor = $Matches[1]; $Ans.Arch = $Matches[2] }
    $Mine = Join-Path $PSScriptRoot 'Company.json'
    foreach ($File in $Mine, $Old) {
        if (Test-Path -LiteralPath $File) { (Get-Content -LiteralPath $File -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $Ans[$_.Name] = $_.Value } }
    }
    $Ans
}

function New-Recipe($Ans) {    # returns the finished recipe
    $Docs = Get-DocsFolder
    $Ans | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Docs 'Recipe.json') -Encoding UTF8
    @{ Company = $Ans.Company; PreparedBy = $Ans.PreparedBy } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $PSScriptRoot 'Company.json') -Encoding UTF8

    function E($Text) { [Net.WebUtility]::HtmlEncode("$Text") -replace "`r?`n", '<br>' }
    function Pic($Path, $Alt) { "<img alt='$Alt' src='data:image/png;base64,$([Convert]::ToBase64String([IO.File]::ReadAllBytes($Path)))'>" }
    function Table($Pairs) { '<table>' + (($Pairs | ForEach-Object { "<tr><th>$(E $_[0])</th><td class='$($_[2])'>$(if ("$($_[1])") { E $_[1] } else { '-' })</td></tr>" }) -join '') + '</table>' }
    function Steps($List) { '<ol>' + (($List | ForEach-Object { "<li>$(E $_)</li>" }) -join '') + '</ol>' }
    function Ticks($List) { '<ul class="ticks">' + (($List | ForEach-Object { "<li><span></span>$(E $_)</li>" }) -join '') + '</ul>' }

    $Name  = Get-PackageName
    $Group = 'Intune_App_' + (("$($Ans.Vendor)" -replace '\W') + '_' + ($Pack.App -replace "^$([regex]::Escape("$($Ans.Vendor)"))\s+" -replace '[^\w.-]+', '_')).Trim('_')
    $Logo  = Get-CompanyLogo
    $Own   = @(foreach ($Step in 'BeforeInstall', 'AfterInstall', 'BeforeUninstall', 'AfterUninstall') {
        $Block = $Pack.Ast.EndBlock.Statements | Where-Object { "$($_.Left)" -eq "`$$Step" }
        $Lines = @((Hide-Step "$($Block.Right)".Trim().TrimStart('{').TrimEnd('}')) -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($Lines) { , @(($Step -creplace '(?<=[a-z])(?=[A-Z])', ' ').Replace('Install', 'install').Replace('Uninstall', 'uninstall'), ($Lines -join "`n"), 'mono') }
    })
    $Set   = $Pack.Set
    $Count = foreach ($State in 'PASS', 'WARN', 'FAIL') { @($Rows | Where-Object { $_.State -eq $State }).Count }

    $Page  = $RecipeStyle.Replace('TITLE', (E "$($Pack.App) $($Pack.Version) - Package recipe"))
    $Page += "<div class='logos'>$(Pic (Join-Path $PSScriptRoot 'Logo.png') 'MERO Endpoint')$(if ($Logo) { Pic $Logo (E $Ans.Company) } else { "<b>$(E $Ans.Company)</b>" })</div>"
    $Page += "<div class='kick'>PACKAGE RECIPE</div><h1>$(E "$($Pack.App) $($Pack.Version)")</h1><p class='mono'>$(E $Name)</p>"
    $Page += '<h2>The app</h2>' + (Table @(@('Vendor', $Ans.Vendor), @('Version', $Pack.Version), @('Architecture', $Ans.Arch), @('App owner', $Ans.Owner), @('Licence', $Ans.Licence), @('Needs first', $Ans.Needs),
        @('Installer', $Pack.Installer.Name, 'mono'), @('Signed by', $Pack.Signer), @('SHA-256', $Pack.Hash, 'mono')))
    $Page += '<h2>Intune settings</h2>' + (Table (@($Intune | Where-Object { $_.Name -ne 'App' } | ForEach-Object { , @($_.Name, $_.Value, 'mono') }) + @(, @('Assignment groups', "$($Group)_Test`n$($Group)_Prod", 'mono'))))
    $Page += '<h2>How it behaves</h2>' + (Table @(@('Closes', ($Set.CloseApps -join ', ')), @('Warning', "$([Math]::Round($Set.WarnSeconds / 60, 1)) minutes, then the app is closed"), @('Deferrals', $Set.MaxDefers),
        @('Removes old versions', "$(if ($Set.RemoveOld) { 'Yes' } else { 'No' })$(if ($Set.GoBack) { '. Goes back to this version from a newer one' })"), @('Log', "C:\Windows\Logs\Software\$($Pack.App -replace '\W', '_')_$(if ($Pack.Remove) { 'Uninstall' } else { 'Install' }).log", 'mono')))
    if ($Own) { $Page += '<h2>Extra steps in this package</h2>' + (Table $Own) }
    if ($Pack.Remove) { $Page += '<h2>Build it again</h2>' + (Steps @('Open the package in MERO Deploy Studio and clear anything marked FAIL.', 'Press Test in Sandbox and pick an installer for the app, to see it taken off.', 'Press Wrap for Intune.', 'Add the .intunewin to Intune as a Windows app (Win32) with the settings above.', "Assign it as Required to $($Group)_Test first, then $($Group)_Prod.")) }
    else { $Page += '<h2>Build it again</h2>' + (Steps @("Download $($Pack.Installer.Name) from the vendor and check its SHA-256 matches the one above.", "Put it in the Files folder beside $($Pack.Script).",
        'Open the package in MERO Deploy Studio and clear anything marked FAIL.', 'Press Test in Sandbox, then Wrap for Intune.', 'Add the .intunewin to Intune as a Windows app (Win32) with the settings above.', "Assign it to $($Group)_Test first, then $($Group)_Prod."))
    $Page += '<h2>Move to a new version</h2>' + (Steps @('Open this package in MERO Deploy Studio.', 'Press More, then Update to a new version, and pick the new installer. Your settings and extra steps come across.', 'Check, test and wrap it.', 'In Intune, set the new app to supersede this one.')) }
    if ("$($Ans.Notes)".Trim()) { $Page += "<h2>Known quirks</h2><p>$(E $Ans.Notes)</p>" }
    $Page += "<h2>Tests</h2><p>Studio check: $($Count[0]) passed, $($Count[1]) to look at, $($Count[2]) to fix.</p>" + (Ticks @('Installs with nobody signed in', 'Warning shows, and Defer works', 'Updates over the old version', 'Detected by Intune', 'Uninstalls cleanly', 'Works for a standard user', 'App owner has signed it off'))
    $Page += "<div class='foot'>Prepared by $(E $(if ($Ans.PreparedBy) { $Ans.PreparedBy } else { '-' })) on $(Get-Date -Format 'dd\/MM\/yyyy'). Made with MERO Deploy Studio, meroendpoint.com</div></body></html>"

    $File = Join-Path $Docs "$Name recipe.html"
    Set-Content -LiteralPath $File $Page -Encoding UTF8
    $File
}

$RecipeStyle = @'
<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>TITLE</title><style>
@page  { size: A4; margin: 16mm; }
body   { max-width: 780px; margin: 0 auto; padding: 32px 24px; background: #FFFFFF; color: #0B0F17; font: 14px/1.5 'Segoe UI', sans-serif; }
.logos { display: flex; justify-content: space-between; align-items: center; padding-bottom: 18px; border-bottom: 4px solid #FF5A1F; }
.logos img { max-height: 56px; max-width: 45%; }
.logos b { font-size: 18px; }
.kick  { margin-top: 26px; color: #C2410C; font: bold 12px Consolas, monospace; letter-spacing: 2px; }
h1     { margin: 4px 0; font-size: 30px; font-weight: 600; }
h2     { margin: 28px 0 8px; font-size: 17px; font-weight: 600; break-after: avoid; }
p      { margin: 4px 0; }
table  { width: 100%; border-collapse: collapse; }
tr     { break-inside: avoid; }
th, td { padding: 8px 10px; border: 1px solid #E4E2DC; text-align: left; vertical-align: top; }
th     { width: 160px; background: #FAFAF8; font-weight: 600; }
.mono  { font: 13px/1.5 Consolas, monospace; overflow-wrap: anywhere; }
li     { margin: 4px 0; }
.ticks { padding: 0; list-style: none; }
.ticks span { display: inline-block; width: 12px; height: 12px; margin-right: 10px; border: 1.5px solid #0B0F17; vertical-align: -1px; }
.foot  { margin-top: 32px; padding-top: 12px; border-top: 1px solid #E4E2DC; color: #6B7280; font-size: 12px; }
@media print { body { padding: 0; } * { -webkit-print-color-adjust: exact; print-color-adjust: exact; } }
</style></head><body>
'@

# ---- Script editor: read and write the script without touching anything else in it ----
$Slots = 'BeforeInstall', 'AfterInstall', 'BeforeUninstall', 'AfterUninstall'

function Quote($Text) { "'" + [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent("$Text".Trim()) + "'" }    # curly quotes end a string in PowerShell too, so they are doubled as well

function Get-ScriptLine($Text) {    # the 'name = value' lines at the top level, by name
    $Errors = $null
    $Ast = [Management.Automation.Language.Parser]::ParseInput($Text, [ref]$null, [ref]$Errors)
    if ($Errors) { throw "Line $($Errors[0].Extent.StartLineNumber): $($Errors[0].Message)" }
    $Lines = @{}
    foreach ($Line in $Ast.EndBlock.Statements) {
        $Name = if ($Line -is [Management.Automation.Language.AssignmentStatementAst]) { "$($Line.Left)".TrimStart('$') }
        if ($Name -and -not $Lines.ContainsKey($Name)) { $Lines[$Name] = $Line.Right }
    }
    $Lines
}

function Set-Developer($Text, $Name) {    # the Developer line in the script header, under Author. No name, no line
    $Name = ("$Name" -replace '[<>]' -replace '\s+', ' ').Trim()
    $Old  = [regex]'(?m)^( +Developer:) *[^\r\n]*\r?\n'
    if (-not $Name) { return $Old.Replace($Text, '', 1) }
    $Safe = $Name.Replace('$', '$$')
    if ($Old.IsMatch($Text)) { return ([regex]'(?m)^( +Developer: *)[^\r\n]*').Replace($Text, "`${1}$Safe", 1) }
    ([regex]'(?m)^( +Author:( *) {3}[^\r\n]*)(\r?\n)').Replace($Text, "`${1}`${3}    Developer:`${2}$Safe`${3}", 1)
}

function Get-Developer {    # the name used last time, shared with the recipe
    $File = Join-Path $PSScriptRoot 'Company.json'
    if (Test-Path -LiteralPath $File) { "$((Get-Content -LiteralPath $File -Raw | ConvertFrom-Json).PreparedBy)" }
}

function Save-Developer($Name) {
    $File = Join-Path $PSScriptRoot 'Company.json'
    $Company = if (Test-Path -LiteralPath $File) { "$((Get-Content -LiteralPath $File -Raw | ConvertFrom-Json).Company)" }
    @{ Company = "$Company"; PreparedBy = "$Name".Trim() } | ConvertTo-Json | Set-Content -LiteralPath $File -Encoding UTF8
}

function Read-Script($Path) {    # settings and extra steps, ready to show
    $Text  = [IO.File]::ReadAllText($Path)
    $Lines = Get-ScriptLine $Text
    $Data  = @{ Developer = [regex]::Match($Text, '(?m)^ +Developer: *([^\r\n]*)').Groups[1].Value.Trim() }
    foreach ($Name in $Lines.Keys) {
        if ($Name -in $Slots) {
            $Body = "$($Lines[$Name])".Trim()
            $Data[$Name] = (($Body.Substring(1, $Body.Length - 2) -split "`r?`n" | ForEach-Object { $_ -replace '^    ' }) -join "`r`n").Trim()
        }
        else { try { $Data[$Name] = $Lines[$Name].Find({ $args[0] -is [Management.Automation.Language.ExpressionAst] }, $false).SafeGetValue() } catch { } }
    }
    $Data
}

function Write-Script($Path, $Data) {    # $Data holds PowerShell code for settings, and plain lines for the steps
    $Text  = [IO.File]::ReadAllText($Path)
    $Lines = Get-ScriptLine $Text
    foreach ($Name in $Data.Keys | Where-Object { $Lines.ContainsKey($_) } | Sort-Object { -$Lines[$_].Extent.StartOffset }) {    # last one first, so the positions stay right
        $From = $Lines[$Name].Extent.StartOffset
        $To   = $Lines[$Name].Extent.EndOffset
        if ($Name -in $Slots) {
            $Body = ("$($Data[$Name])".Trim() -split "`r?`n" | ForEach-Object { if ($_.Trim()) { "    $_" } else { '' } }) -join "`r`n"
            $New  = if ($Body.Trim()) { "{`r`n$Body`r`n}" } else { "{`r`n}" }
        }
        else {
            $New = $Data[$Name]
            if ($Text.Substring($To) -match '^( +)#') { $New = $New.PadRight($To - $From + $Matches[1].Length - 1) + ' '; $To += $Matches[1].Length }    # keep the comments lined up
        }
        $Text = $Text.Substring(0, $From) + $New + $Text.Substring($To)
    }
    if ($Data.ContainsKey('Developer')) { $Text = Set-Developer $Text $Data.Developer }
    [void](Get-ScriptLine $Text)    # stops here if the result has a mistake in it, so a broken script is never saved
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding $true))
}

function Update-Detection($App, $Version, $Branch, $Exact) {    # keep Detect.ps1 in step, if it is the one Studio wrote
    $File = Join-Path (Join-Path (Split-Path $Folder) 'Detection') 'Detect.ps1'
    if ($Pack.Remove -and (Test-Standard)) { Set-Content -LiteralPath $File (Get-DetectText $App '' $Branch -Gone) -Encoding UTF8; return }
    if ((Test-Standard) -and $Version -and (Test-Path -LiteralPath $File) -and (Get-Content -LiteralPath $File -TotalCount 1) -like '# Intune detection script -*') {
        Set-Content -LiteralPath $File (Get-DetectText $App $Version $Branch -Exact $Exact) -Encoding UTF8
    }
}

# The common jobs. Ask: name and label for each box. Pick: choose a file, which is copied into Files
$Jobs = @(
    @{ Name = 'Install something first (prerequisite)'; Slot = 'BeforeInstall'; Pick = 'Installers (*.exe;*.msi;*.msu)|*.exe;*.msi;*.msu' }
    @{ Name = 'Copy a config or licence file';          Slot = 'AfterInstall';  Pick = 'All files (*.*)|*.*'; Ask = @(, @('To', 'Folder to copy it to, such as C:\Program Files\App')) }
    @{ Name = 'Set a registry value';                   Slot = 'AfterInstall';  Ask = @('Key', 'Key, such as HKLM:\SOFTWARE\Policies\App'), @('Value', 'Value name'), @('Data', 'Data (a whole number is saved as a DWORD)') }
    @{ Name = 'Copy a file to every user profile';      Slot = 'AfterInstall';  Pick = 'All files (*.*)|*.*'; Ask = @(, @('To', 'Folder in the profile, such as AppData\Roaming\App')) }
    @{ Name = 'Copy a folder to every user profile';    Slot = 'AfterInstall';  PickFolder = $true; Ask = @(, @('To', 'Where in the profile, such as AppData\Roaming')) }
    @{ Name = 'Set a registry value for every user';    Slot = 'AfterInstall';  Ask = @('Key', 'Key, such as HKCU\Software\App'), @('Value', 'Value name'), @('Data', 'Data (a whole number is saved as a DWORD)') }
    @{ Name = 'Delete a folder from every user profile'; Slot = 'AfterUninstall'; Ask = @(, @('Text', 'Folder in the profile, such as AppData\Local\App')) }
    @{ Name = 'Remove the desktop shortcut';            Slot = 'AfterInstall';  Ask = @(, @('Text', 'Shortcut name')) }
    @{ Name = 'Turn off a scheduled task (updater)';    Slot = 'AfterInstall';  Ask = @(, @('Text', 'Task name, or the start of it')) }
    @{ Name = 'Stop and disable a service';             Slot = 'AfterInstall';  Ask = @(, @('Text', 'Service name')) }
    @{ Name = 'Stop a service before installing';       Slot = 'BeforeInstall'; Ask = @(, @('Text', 'Service name')) }
    @{ Name = 'Delete a leftover folder';               Slot = 'AfterUninstall'; Ask = @(, @('Text', 'Full path of the folder, such as C:\ProgramData\App')) }
)

function Save-MsiChange($Change, $Drop) {    # puts changed properties in an .mst in Files, and points the script at it. Returns its name
    foreach ($Name in $Change.Keys) {
        if ($Name -in $MsiLocked) { throw "$Name says which app this is. Changing it would break detection, updates or the uninstall." }
        if ($Name -cnotmatch '^[A-Za-z_][A-Za-z0-9_.]{0,71}$') { throw "'$Name' is not a name an .msi can hold. Use letters, numbers, _ and dots, starting with a letter." }
        if ("$($Change[$Name])" -match '[\x00-\x08\x0B\x0C\x0E-\x1F]') { throw "The value of $Name has a hidden character in it. Type it again by hand." }
    }
    if (-not $Change.Count -and -not @($Drop | Where-Object { $_ }).Count) { throw 'Nothing has been changed yet.' }
    $File = Join-Path $Folder $Pack.Script
    $Set  = Read-Script $File
    if (-not $Set.ContainsKey('Transform')) { throw 'This script was made by an older Studio and cannot use a transform. Use Update to a new version, and pick the same .msi to move it to the latest script.' }
    $Dir  = $Pack.Installer.DirectoryName
    $Base = if ($Set.Transform) { Join-Path $Dir $Set.Transform }
    if ($Base -and -not (Test-Path -LiteralPath $Base)) { throw "The transform $($Set.Transform) is not in the Files folder. Put it back, or clear the Transform box first." }
    $Name = "$($Pack.App -replace '\W').mst"
    $To   = Join-Path $Dir $Name
    New-MsiTransform $Pack.Installer.FullName '' $To $Base $Change $Drop
    $Left = ([regex]::Replace("$($Set.InstallArgs)", $MsiPair, { param($One) if ($One.Groups[1].Value -cin $Change.Keys) { '' } else { $One.Value } }) -replace '\s+', ' ').Trim()    # the install box wins over a transform, so a setting must not be in both
    Write-Script $File @{ Transform = Quote $Name; InstallArgs = Quote $Left }
    if (Test-Standard) { Save-Hash (Split-Path $Folder) (Get-Hash $To) }    # so Check package can tell if it is changed later
    $Name
}

function Get-ProfilePath($Text) {    # tidies a path inside a user profile
    $Path = "$Text".Trim().Replace('/', '\').Trim('\') -replace '^(%APPDATA%|\$env:APPDATA)', 'AppData\Roaming' -replace '^(%LOCALAPPDATA%|\$env:LOCALAPPDATA)', 'AppData\Local' -replace '^(%USERPROFILE%|\$env:USERPROFILE)\\?' -replace '^[A-Za-z]:\\Users\\[^\\]+\\?'
    if (-not $Path -or $Path -match '[:*?"<>|%$]|(^|\\)\.\.?(\\|$)|^\\|[. ](\\|$)|~\d') { throw 'Give the folder as it is inside the profile, such as AppData\Roaming\App.' }
    $Path
}

function New-Step($Job, $Ans, $File) {    # returns the lines for a common job
    foreach ($Field in $Job.Ask) { if (-not "$($Ans[$Field[0]])".Trim()) { throw "Fill in '$($Field[1])'." } }
    if ($File) {
        $To = Join-Path (Join-Path $Folder 'Files') (Split-Path $File -Leaf)
        if ($File -ne $To) { Copy-Item -LiteralPath $File (Join-Path $Folder 'Files') -Recurse -Force }
        if (Test-Standard) { Save-Hash (Split-Path $Folder) (Get-Hash $To) }    # so Check package can tell if it is changed later
        $Leaf = (Split-Path $File -Leaf) -replace '[`$\u201C-\u201E]', '`$0'    # curly double quotes end a string in PowerShell too
        $Full = "`$PSScriptRoot\Files\$Leaf"
    }
    $Q = Quote $Ans.Text
    switch ($Job.Name) {
        'Install something first (prerequisite)' {
            switch ([IO.Path]::GetExtension($File)) {
                '.msi'  { "Run 'msiexec.exe' `"/i ```"$Full```" /qn /norestart`"" }
                '.msu'  {
                    '$OkCodes += 2359302, -2145124329      # already installed, or not needed on this PC'
                    "Run 'wusa.exe' `"```"$Full```" /quiet /norestart`""
                    '$OkCodes = @($OkCodes | Where-Object { $_ -notin 2359302, -2145124329 })'
                }
                default {
                    $Kind = Get-InstallerKind $File
                    if ($Kind.Name -eq 'WiX') {
                        '$OkCodes += 1638                       # 1638 = a newer version is already there'
                        "Run `"$Full`" '$($Kind.Use)'"
                        '$OkCodes = @($OkCodes -ne 1638); if ($Code -eq 1638) { $Code = 0 }'
                    }
                    elseif ($Kind) { "Run `"$Full`" $(Quote $Kind.Use)" }
                    else           { "Run `"$Full`" '/S'    # CHECK THIS: the silent switch is a guess" }
                }
            }
        }
        'Copy a config or licence file' {
            if ("$($Ans.To)".Trim() -notmatch '^[A-Za-z]:\\[^\\%$*?:]') { throw 'Give the full path of the folder, such as C:\Program Files\App.' }
            "Copy-ToFolder `"$Full`" $(Quote $Ans.To)" }
        'Set a registry value' {
            $Key = "$($Ans.Key)".Trim() -replace '^(HKLM|HKEY_LOCAL_MACHINE):?\\', 'HKLM:\'
            if ($Key -notlike 'HKLM:\?*') { throw 'The key must start with HKLM:\ because the script runs as System, not as the user.' }
            $Num = "$($Ans.Data)".Trim() -match '^\d{1,9}$'
            "if (-not (Test-Path $(Quote $Key))) { New-Item $(Quote $Key) -Force | Out-Null }"
            "Set-ItemProperty $(Quote $Key) $(Quote $Ans.Value) $(if ($Num) { "$($Ans.Data)".Trim() + ' -Type DWord' } else { (Quote $Ans.Data) + ' -Type String' })"
        }
        { $_ -like 'Copy a * to every user profile' } { "Copy-ToUsers `"$Full`" $(Quote (Get-ProfilePath $Ans.To))" }
        'Set a registry value for every user' {
            $Key = "$($Ans.Key)".Trim().Trim('\') -replace '^(Registry::)?(HKCU|HKEY_CURRENT_USER):?\\'
            if ($Key -match '^(HKLM|HKEY_)' -or $Key -notmatch '^[^\\]+\\.') { throw 'Give a key under HKCU, such as HKCU\Software\App.' }
            $Num = "$($Ans.Data)".Trim() -match '^\d{1,9}$'
            "Set-UserReg $(Quote $Key) $(Quote $Ans.Value) $(if ($Num) { "$($Ans.Data)".Trim() + " 'DWord'" } else { Quote $Ans.Data })"
        }
        'Delete a folder from every user profile' {
            $Dir = Get-ProfilePath $Ans.Text
            if ($Dir -notmatch '^AppData\\(Local|LocalLow|Roaming)\\.' -or $Dir -match '^AppData\\[^\\]+\\(Microsoft|Packages|Programs|Temp)(\\(Windows|WindowsApps|Credentials|Protect|Crypto|Vault|Outlook|Signatures|Office|SystemCertificates|Edge|Word|Excel|Templates|OneNote)(\\.*)?)?$') { throw 'That could remove people''s own files or Windows settings. Give the app folder, such as AppData\Local\App.' }
            "Remove-FromUsers $(Quote $Dir)"
        }
        'Remove the desktop shortcut'         { "Remove-Item $(Quote "C:\Users\Public\Desktop\$("$($Ans.Text)".Trim() -replace '\.lnk$').lnk") -ErrorAction SilentlyContinue" }
        'Turn off a scheduled task (updater)' { "Get-ScheduledTask $(Quote "$("$($Ans.Text)".Trim().TrimEnd('*'))*") -ErrorAction SilentlyContinue | Disable-ScheduledTask | Out-Null" }
        'Stop and disable a service'          { "Stop-Service $Q -Force -ErrorAction SilentlyContinue"; "Set-Service $Q -StartupType Disabled -ErrorAction SilentlyContinue" }
        'Stop a service before installing'    { "Stop-Service $Q -Force -ErrorAction SilentlyContinue" }
        'Delete a leftover folder' {
            $Dir = "$($Ans.Text)".Trim().Replace('/', '\').TrimEnd('\')
            $Guard = '^[A-Za-z]:\\(Windows|Users|Recovery|Boot|PerfLogs|System Volume Information|\$[^\\]*)(\\|$)',                      # Windows itself, and people's own files
                     '^[A-Za-z]:\\ProgramData\\(Microsoft|Packages|Package Cache|ssh)(\\|$)',
                     '^[A-Za-z]:\\Program Files( \(x86\))?\\(WindowsApps|ModifiableWindowsApps|Windows [^\\]+|WindowsPowerShell|Internet Explorer)(\\|$)',
                     '^[A-Za-z]:\\Program Files( \(x86\))?\\Common Files(\\(Microsoft Shared|System|Services)(\\.*)?)?$',
                     '(^|\\)\.\.?(\\|$)|[. ](\\|$)|~\d'                                                                             # .. and other ways to write the same folder
            if ($Dir -notmatch '^[A-Za-z]:\\[^\\*?:]+\\[^*?:]+$' -or ($Guard | Where-Object { $Dir -match $_ })) { throw 'That folder is too close to Windows itself to delete safely. Give the full path of the app folder.' }
            if (-not (Select-String -LiteralPath (Get-ChildItem -LiteralPath $Folder -Filter 'MERO-Deploy-*.ps1' | Select-Object -First 1).FullName -SimpleMatch 'function Remove-Folder' -Quiet)) { throw 'This script was made by an older Studio and cannot do that. Press More, then Update to a new version, to move it to the latest script. Then add this step.' }
            "Remove-Folder $(Quote $Dir)"
        }
    }
}

function Get-IntuneText { ($Intune | ForEach-Object { "$($_.Name): $($_.Value)" }) -join "`r`n" }

function Set-PackageFolder($Path) {    # pick either the package folder or the standard folder above it
    $Path  = (Get-Item -LiteralPath $Path -ErrorAction Stop).FullName.TrimEnd('\')
    $Inner = Join-Path $Path 'Package'
    if (Get-ChildItem -LiteralPath $Inner -Filter 'MERO-Deploy-*.ps1' -ErrorAction SilentlyContinue) { $Path = $Inner }
    $script:Whole  = $null
    $script:Folder = $Path
}

function Find-Package($Path) {    # every package folder at or below a folder
    $Mine = $PSScriptRoot
    $script:NoAccess = @()
    @(Get-ChildItem -LiteralPath $Path -Recurse -File -Filter 'MERO-Deploy-*.ps1' -ErrorAction SilentlyContinue -ErrorVariable script:NoAccess | Where-Object { $_.Name -notin $Own -and $_.DirectoryName -ne $Mine } | ForEach-Object { $_.DirectoryName } | Sort-Object -Unique)
}

function Test-AllPackage($Path) {    # checks them all and returns one page
    $Newest = if ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'MERO-Deploy-App.ps1')) -match '(?m)^\s+Version:\s+([\d.]+)') { [version]$Matches[1] }
    $script:Found = @(foreach ($Dir in Find-Package $Path) {
        $script:Folder = $Dir
        $script:Pack   = $null
        Test-Package
        $Text = if ($Pack) { [IO.File]::ReadAllText((Join-Path $Dir $Pack.Script)) }
        $Made = if ($Text -match '(?m)^\s+Version:\s+([\d.]+)') { [version]$Matches[1] }
        [pscustomobject]@{ Folder = $Dir; Name = $(if ($Pack) { Get-PackageName } else { Split-Path $Dir -Leaf }); Fails = $Fails; Warns = @($Rows | Where-Object { $_.State -eq 'WARN' }).Count
                           First = (@($Rows | Where-Object { $_.State -eq 'FAIL' }) + @($Rows | Where-Object { $_.State -eq 'WARN' }) | Select-Object -First 1).Text; Old = ($Made -and $Made -lt $Newest -and $Made -lt [version]'4.3') }    # 4.3 is still safe
    })
    $Bad  = @($Found | Where-Object { $_.Fails })
    $Look = @($Found | Where-Object { -not $_.Fails -and $_.Warns })
    $Good = @($Found | Where-Object { -not $_.Fails -and -not $_.Warns })
    $script:Fails = $Bad.Count
    $script:Verdict = "$($Good.Count) of $($Found.Count) ready to wrap"
    $Page  = $Style + "<div class='hero'><div class='wrap'><div class='top'><div class='brand'><span class='mark' style='color:#0B0F17'>&gt;_</span>MERO <span>Deploy Studio</span></div><div class='when'>$(Get-Date -Format 'dd/MM/yyyy HH:mm')</div></div>"
    $Page += "<div class='kick'>FOLDER CHECK RESULTS</div><h1>$Verdict</h1><div class='did'>Studio checked every package in this folder. Nothing has been installed.</div><div class='path' style='padding-bottom:22px'>$([Net.WebUtility]::HtmlEncode($Path))</div></div></div><div class='wrap main'>"
    foreach ($Part in @('Fix these', $Bad, 'FAIL'), @('Look at these', $Look, 'WARN'), @('Ready to wrap', $Good, 'PASS')) {
        if (-not $Part[1]) { continue }
        $Page += "<h2>$($Part[0]) ($($Part[1].Count))</h2><div class='box'>"
        foreach ($One in $Part[1]) {
            $Note  = if ($One.First) { "<div class='fix'>$(Html $One.First)$(if ($One.Fails + $One.Warns -gt 1) { " (and $($One.Fails + $One.Warns - 1) more)" })</div>" }
            if ($One.Old) { $Note += "<div class='fix'>Made with an older script. It lacks the latest safety fixes. Use More, Update to a new version, before you use it again.</div>" }
            $Page += "<div class='row $($Part[2].ToLower())'><div class='tag'>$($Part[2])</div><div class='text'><a class='go' href='mero:$([array]::IndexOf($Found, $One))'>$([Net.WebUtility]::HtmlEncode($One.Name))</a>$Note</div></div>"
        }
        $Page += '</div>'
    }
    $script:Pack = $null
    $script:Html = $Page + '</div></body></html>'
}

function Get-Problem { $Rows | Where-Object { $_.State -in 'FAIL', 'WARN' } | ForEach-Object { $_.Text } }

function Test-Package {
    $Rows.Clear(); $Intune.Clear()
    $script:Pack  = $null
    $script:Group = 'Package'
    $All     = @(Get-PackageFile)
    $Scripts = @($All | Where-Object { $_.Name -like 'MERO-Deploy-*.ps1' -and $_.DirectoryName -eq $Folder })
    if (-not $Scripts)        { Add FAIL 'There is no MERO-Deploy script in this folder' 'Press Open package and pick the folder with your script in it.' }
    if ($Scripts.Count -gt 1) { Add FAIL "There are $($Scripts.Count) MERO-Deploy scripts here" 'Give each app its own folder, so each package holds one script.' }
    foreach ($File in $Scripts) { try { Test-Script $File } catch { Add FAIL "The check could not finish: $_" 'Some checks have not run. Fix what it says and check again.' } }

    $script:Group = 'Package'
    foreach ($One in @('Studio is', (Join-Path $PSScriptRoot 'MERO-Deploy-Studio.ps1')), @('This package is', "$(Join-Path $Folder $(if ($Scripts) { $Scripts[0].Name }))")) {
        if (Test-Shared $One[1]) { Add WARN "$($One[0]) in a folder that other people may be able to change, or it could not be checked: $(Split-Path $One[1])" 'They could add their own code to what you send out. Keep it in a folder that only you and administrators can change, on a drive of this PC.' }
    }
    $Blocked = @($All | Where-Object { Get-Item -LiteralPath $_.FullName -Stream Zone.Identifier -ErrorAction SilentlyContinue })
    if ($Blocked) { Add WARN "Windows has marked these as downloaded from the internet: $($Blocked.Name -join ', ')" "This can hang a test run. In PowerShell: Get-ChildItem '$Folder' -Recurse | Unblock-File" }
    $Extra = @($All | Where-Object { $_.Extension -in $Junk })
    if ($Extra) { Add WARN "These files will be left out when you wrap: $($Extra.Name -join ', ')" 'If the package needs one of them, wrap it by hand instead.' }
    Add INFO "$($All.Count) files, $([Math]::Round(($All | Measure-Object Length -Sum).Sum / 1MB, 1)) MB"
    [GC]::Collect(); [GC]::WaitForPendingFinalizers()    # let go of the .msi

    $script:Fails = @($Rows | Where-Object { $_.State -eq 'FAIL' }).Count
    $script:Note  = ''
    if ($null -ne $Previous) {    # Check package was pressed, so say what is different
        $Now   = @(Get-Problem)
        $Fixed = @($Previous | Where-Object { $_ -notin $Now }).Count
        $Fresh = @($Now | Where-Object { $_ -notin $Previous }).Count
        $script:Note = "Checked at $(Get-Date -Format 'HH:mm:ss'). " + $(if ($Fixed -or $Fresh) { "$Fixed sorted, $Fresh new since the last check." } else { 'Same results as the last check.' })
        $script:Previous = $null
    }
    $script:Html  = Get-Page
    $script:JustMade = $false
}

# ---- The results page, in MERO Endpoint colours ----
$Style = @'
<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta http-equiv="X-UA-Compatible" content="IE=edge"><title>MERO Deploy Studio</title><style>
body   { margin: 0; background: #FAFAF8; color: #0B0F17; font: 14px 'Segoe UI', sans-serif; }
.wrap  { max-width: 980px; margin: 0 auto; padding: 0 28px; }
.hero  { padding: 22px 0 0; color: #FFFFFF; background-color: #0B0F17;
         background-image: linear-gradient(#131926 1px, transparent 1px), linear-gradient(90deg, #131926 1px, transparent 1px); background-size: 32px 32px; }
.top   { display: flex; align-items: center; justify-content: space-between; }
.mark  { display: inline-block; background: #FF5A1F; color: #0B0F17; font: bold 15px Consolas, monospace; padding: 4px 7px; margin-right: 10px; }
.brand { font-size: 16px; font-weight: 600; }
.brand span, .when { color: #9CA3AF; font-weight: normal; }
.when  { font: 12px Consolas, monospace; }
.kick  { margin-top: 22px; color: #FF5A1F; font: bold 12px Consolas, monospace; letter-spacing: 2px; }
h1     { margin: 6px 0 8px; font-size: 30px; font-weight: 600; }
.did   { margin-bottom: 4px; color: #D1D5DB; font-size: 15px; }
.did b { color: #FFFFFF; }
.path  { margin-top: 10px; color: #9CA3AF; font: 13px Consolas, monospace; word-wrap: break-word; }
.note  { margin-top: 14px; padding: 8px 12px; border: 1px solid #FF5A1F; background: #0B0F17; }
.bar   { display: flex; height: 6px; margin: 20px 0 0; background: #2A3242; }
.bar div { height: 6px; }
.tabs  { padding: 14px 0 18px; }
.tabs a { display: inline-block; margin-right: 8px; padding: 6px 13px; border: 1px solid #2A3242; background: #0B0F17; color: #D1D5DB; font-size: 13px; text-decoration: none; cursor: pointer; }
.tabs a b { color: #FFFFFF; margin-right: 4px; }
.tabs a:hover { border-color: #6B7280; }
.tabs a.on { border-color: #FF5A1F; color: #FFFFFF; }
.main  { padding-top: 8px; padding-bottom: 32px; }
h2     { margin: 24px 0 8px; font-size: 16px; font-weight: 600; }
.box   { background: #FFFFFF; border: 1px solid #E4E2DC; }
.row   { display: flex; padding: 11px 16px; border-top: 1px solid #EEECE6; line-height: 1.45; }
.row:first-child { border-top: 0; }
.tag   { flex: 0 0 62px; padding-top: 2px; font: bold 12px Consolas, monospace; }
.text  { flex: 1 1 0%; min-width: 0; word-wrap: break-word; overflow-wrap: anywhere; }
.go    { color: #0B0F17; font-weight: 600; }
.fix   { margin-top: 3px; color: #4B5563; }
.pass .tag { color: #15803D; } .warn .tag { color: #B45309; } .fail .tag { color: #B91C1C; } .info .tag, .info .text { color: #6B7280; }
.fail  { background: #FEF2F2; }
.warn  { background: #FFFBEB; }
.name  { flex: 0 0 150px; color: #6B7280; }
.value { flex: 1 1 0%; min-width: 0; font: 13px Consolas, monospace; word-wrap: break-word; overflow-wrap: anywhere; }
code   { font: 13px Consolas, monospace; background: #ECEAE4; color: #3B4250; padding: 1px 4px; }
@media print { .tabs { display: none; } .hero { padding-bottom: 20px; } * { -webkit-print-color-adjust: exact; print-color-adjust: exact; } }
.step  { padding: 16px; } .step b { display: block; margin-bottom: 2px; font-size: 15px; }
</style><script>
function show(state, tab) {
    var i, j, rows, any, boxes = document.querySelectorAll('.group'), tabs = document.querySelectorAll('.tabs a');
    for (i = 0; i < tabs.length; i++) tabs[i].className = tabs[i] === tab ? 'on' : '';
    for (i = 0; i < boxes.length; i++) {
        rows = boxes[i].querySelectorAll('.row'); any = false;
        for (j = 0; j < rows.length; j++) {
            var on = !state || rows[j].className === 'row ' + state;
            rows[j].style.display = on ? '' : 'none';
            if (on) any = true;
        }
        boxes[i].style.display = any ? '' : 'none';
    }
}
</script></head><body>
'@

function Get-Page {
    $N = @{}
    foreach ($State in 'FAIL', 'WARN', 'PASS') { $N[$State] = @($Rows | Where-Object { $_.State -eq $State }).Count }
    $script:Verdict = if ($N.FAIL) { 'Not ready to wrap' } elseif ($N.WARN) { 'Nearly ready to wrap' } else { 'Ready to wrap' }

    $Page  = $Style + "<div class='hero'><div class='wrap'><div class='top'><div class='brand'><span class='mark' style='color:#0B0F17'>&gt;_</span>MERO <span>Deploy Studio</span></div><div class='when'>$(Get-Date -Format 'dd/MM/yyyy HH:mm')</div></div>"
    $Did   = if ($JustMade) { 'Your package has been made. Studio then checked' } else { 'Studio has checked' }
    $Next  = if ($N.FAIL) { 'Fix the items marked FAIL, then press Check package.' } elseif ($N.WARN) { 'Look at the items marked WARN, then press Test in Sandbox.' } else { 'Press Test in Sandbox, then Wrap for Intune.' }
    $Page += "<div class='kick'>PACKAGE CHECK RESULTS</div><h1>$Verdict</h1><div class='did'>$Did the script, installer, settings and logo. Nothing has been installed.</div><div class='did'><b>Next:</b> $Next</div><div class='path'>$([Net.WebUtility]::HtmlEncode($Folder))</div>$(if ($Note) { "<div class='note'>$Note</div>" })<div class='bar'>"
    foreach ($Part in ('PASS', '#22C55E'), ('WARN', '#F59E0B'), ('FAIL', '#EF4444')) { if ($N[$Part[0]]) { $Page += "<div style='flex:$($N[$Part[0]]) 1 0%;background:$($Part[1])'></div>" } }
    $Page += "</div><div class='tabs'><a class='on' onclick=`"show('', this)`">Everything</a><a onclick=`"show('fail', this)`"><b>$($N.FAIL)</b> to fix</a><a onclick=`"show('warn', this)`"><b>$($N.WARN)</b> to look at</a><a onclick=`"show('pass', this)`"><b>$($N.PASS)</b> passed</a></div></div></div><div class='wrap main'>"

    $Last = ''
    $First = @($Rows | Where-Object { $_.State -eq 'FAIL' }) + @($Rows | Where-Object { $_.State -eq 'WARN' }) |
        ForEach-Object { [pscustomobject]@{ State = $_.State; Group = 'Look at these first'; Text = $_.Text; Fix = $_.Fix } }
    foreach ($Row in @($First) + @($Rows | Where-Object { $_.State -notin 'FAIL', 'WARN' })) {    # problems go to the top
        if (-not $Row) { continue }
        if ($Row.Group -ne $Last) {
            if ($Last) { $Page += '</div></div>' }
            $Page += "<div class='group'><h2>$(Html $Row.Group)</h2><div class='box'>"
            $Last  = $Row.Group
        }
        $Fix   = if ($Row.Fix) { "<div class='fix'>$(Html $Row.Fix)</div>" }
        $Page += "<div class='row $($Row.State.ToLower())'><div class='tag'>$($Row.State)</div><div class='text'>$(Html $Row.Text)$Fix</div></div>"
    }
    $Page += '</div></div>'
    if ($Intune.Count) {
        $Page += "<h2>For Intune</h2><div class='box'>"
        foreach ($Item in $Intune) { $Page += "<div class='row'><div class='name'>$($Item.Name)</div><div class='value'>$([Net.WebUtility]::HtmlEncode($Item.Value))</div></div>" }
        $Page += '</div>'
    }
    $Page + "</div></body></html>"
}

function Get-Welcome {
    $Style + @'
<div class='hero'><div class='wrap' style='padding-bottom:28px'><div class='brand'><span class='mark' style='color:#0B0F17'>&gt;_</span>MERO <span>Deploy Studio</span></div>
<h1>Build, check, test and wrap</h1><div class='path'>From an installer to a package ready for Intune</div></div></div>
<div class='wrap main'><h2>Start here</h2><div class='box'>
<div class='row step'><div class='text'><b>New package</b>Pick an installer and Studio makes the folders, script, detection and settings for you, all named to one standard.</div></div>
<div class='row step'><div class='text'><b>Open package</b>Pick a MERO Deploy package you already have, and Studio checks it.</div></div></div>
<h2>Then</h2><div class='box'>
<div class='row step'><div class='text'><b>Test in Sandbox</b>Installs and uninstalls it in a throwaway copy of Windows. Your PC is not touched. Use <b style='display:inline;font-size:inherit'>More</b> to test it over an old version.</div></div>
<div class='row step'><div class='text'><b>Wrap for Intune</b>Makes the .intunewin file, with the check report and Intune details beside it.</div></div>
<div class='row step'><div class='text'><b>Recipe</b>Writes the handover document, with your company logo on it.</div></div>
<div class='row step'><div class='text'><b>More</b>Update a package to a new version, make a removal package, or check a whole folder at once.</div></div></div></div></body></html>
'@
}

# ---- Start ----
if (-not $Folder -and (Get-ChildItem -Path (Join-Path $Main '*') -Include 'MERO-Deploy-*.ps1' -Exclude $Own)) { $Folder = $Main }
if ($Folder) {
    if (Test-Path -LiteralPath $Folder -PathType Leaf) { $Folder = Split-Path $Folder }    # a file was dropped, use its folder
    $All = @(Find-Package $Folder)
    if ($All.Count -gt 1) { $Whole = $Folder } else { Set-PackageFolder $(if ($All) { $All[0] } else { $Folder }) }    # a folder of packages, or the one that is in there
}
Add-Type -AssemblyName System.Drawing

if ($Report) {    # no window
    if ($Whole) { Test-AllPackage $Whole; $Rows.Clear(); $Found | Where-Object { $_.First } | ForEach-Object { Write-Host "$($_.Name): $($_.First)" } }
    else { Test-Package }
    $Blind = @($NoAccess | ForEach-Object { "$($_.TargetObject)" })
    try { Set-Content -LiteralPath $Report $Html -Encoding UTF8 -ErrorAction Stop } catch { Write-Host "The report could not be saved: $_"; exit 1 }
    if ($Blind) { Write-Host "FAIL  These folders could not be read, so they have not been checked: $($Blind -join ', ')" }
    $Rows | Where-Object { $_.State -in 'FAIL', 'WARN' } | ForEach-Object { Write-Host "$($_.State)  $($_.Text)" }
    Write-Host "$Verdict - report saved to $Report"
    exit [int]($Fails -gt 0 -or $Blind.Count -gt 0)
}

# ---- Window ----
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml
Add-Type -AssemblyName System.Windows.Forms    # only for the folder picker, which WPF does not have

$IconFile = Join-Path $PSScriptRoot 'Studio.ico'
$LookFile = Join-Path $PSScriptRoot 'Studio.json'    # remembers light or dark

try {    # its own name on the taskbar, so Windows shows the MERO logo and not the PowerShell one
    Add-Type -Namespace Mero -Name Shell -MemberDefinition @'
[DllImport("shell32.dll")] public static extern int SetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] string id);
[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);
'@
    [void][Mero.Shell]::SetCurrentProcessExplicitAppUserModelID('MERO.DeployStudio')
} catch { }

try {    # a .cmd cannot have its own icon, so swap it for a shortcut with the logo and keep the .cmd in Template
    $First  = Join-Path $Main 'MERO-Deploy-Studio.cmd'
    $Target = Join-Path $PSScriptRoot 'MERO-Deploy-Studio.cmd'
    $File   = Join-Path $Main 'MERO Deploy Studio.lnk'
    foreach ($Try in 1..4) {    # antivirus can hold a new file for a moment
        if (-not (Test-Path -LiteralPath $First)) { break }
        try { Copy-Item -LiteralPath $First $Target -Force -ErrorAction Stop; break } catch { Start-Sleep -Milliseconds 500 }
    }
    if (-not (Test-Path -LiteralPath $Target)) { $Target = $First }    # could not move it, so point at it where it is
    $Link = (New-Object -ComObject WScript.Shell).CreateShortcut($File)
    if ($Link.TargetPath -ne $Target) {    # new, or the folder has moved
        $Link.TargetPath       = $Target
        $Link.WorkingDirectory = $Main
        $Link.IconLocation     = "$IconFile,0"
        $Link.WindowStyle      = 7         # minimised, so no black window
        $Link.Description      = 'Build, check, test and wrap packages for Intune'
        $Link.Save()
    }
    if ($Target -ne $First -and (Test-Path -LiteralPath $File) -and (Test-Path -LiteralPath $First)) { Remove-Item -LiteralPath $First -ErrorAction Stop }
} catch { }

# ---- Colours: the same names in light and dark, so one layout serves both ----
$Looks = @{
    light = @{ BG = '#FAFAF8'; CARD = '#FFFFFF'; LINE = '#E4E2DC'; BAR = '#C8CED8'; TEXT = '#0B0F17'; MUTE = '#5B6270'; SOFT = '#F1F0EC'; CHIP = '#FAFAF8'; HEAD = '#0B0F17'; RAIL = '#3A4452'; ON = '#0B0F17'; TAB = '#FAFAF8'
               OKB = '#DDF2E7'; OKT = '#0F7A4B'; WB = '#FFF0C7'; WT = '#8A5700'; FB = '#FDE3E0'; FT = '#B3261E'; IB = '#F1F0EC'; IT = '#5B6270'; HOT = '#FF5A1F' }
    dark  = @{ BG = '#121821'; CARD = '#1A212C'; LINE = '#2A3242'; BAR = '#3A4452'; TEXT = '#F3F4F6'; MUTE = '#8B94A3'; SOFT = '#232B38'; CHIP = '#121821'; HEAD = '#0B0F17'; RAIL = '#3A4452'; ON = '#0B0F17'; TAB = '#2F3A4B'
               OKB = '#0F3A29'; OKT = '#5ED39B'; WB = '#43330A'; WT = '#FFC83D'; FB = '#4A1C18'; FT = '#FF8A80'; IB = '#2A3242'; IT = '#8B94A3'; HOT = '#FF5A1F' }
}

function Get-Look {    # what was picked last time, or else what Windows is set to
    try { $Saved = "$((Get-Content -LiteralPath $LookFile -Raw -ErrorAction Stop | ConvertFrom-Json).Look)" } catch { }
    if ($Saved -in 'light', 'dark') { return $Saved }
    try { if ((Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction Stop).AppsUseLightTheme -eq 0) { return 'dark' } } catch { }
    'light'
}
$Look = Get-Look

# ---- How each kind of control is drawn ----
$Styles = @'
<Style x:Key="Thumb" TargetType="Thumb"><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb"><Border CornerRadius="3" Background="{DynamicResource BAR}" Margin="2"/></ControlTemplate></Setter.Value></Setter></Style>
<Style x:Key="Page" TargetType="RepeatButton"><Setter Property="Focusable" Value="False"/><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter></Style>
<Style TargetType="ScrollBar">
 <Setter Property="Width" Value="10"/><Setter Property="MinWidth" Value="10"/>
 <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar"><Track x:Name="PART_Track" IsDirectionReversed="True">
  <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource Page}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
  <Track.Thumb><Thumb Style="{StaticResource Thumb}"/></Track.Thumb>
  <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource Page}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton></Track></ControlTemplate></Setter.Value></Setter>
 <Style.Triggers><Trigger Property="Orientation" Value="Horizontal">
  <Setter Property="Width" Value="Auto"/><Setter Property="MinWidth" Value="0"/><Setter Property="Height" Value="10"/><Setter Property="MinHeight" Value="10"/>
  <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar"><Track x:Name="PART_Track">
   <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource Page}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
   <Track.Thumb><Thumb Style="{StaticResource Thumb}"/></Track.Thumb>
   <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource Page}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton></Track></ControlTemplate></Setter.Value></Setter>
 </Trigger></Style.Triggers>
</Style>

<Style x:Key="Ring"><Setter Property="Control.Template"><Setter.Value><ControlTemplate><Rectangle Stroke="#FF5A1F" StrokeThickness="2" RadiusX="6" RadiusY="6" Margin="-1"/></ControlTemplate></Setter.Value></Setter></Style>
<Style x:Key="Stop" TargetType="Button">
 <Setter Property="Foreground" Value="#FFFFFF"/><Setter Property="Background" Value="Transparent"/><Setter Property="Cursor" Value="Hand"/><Setter Property="FocusVisualStyle" Value="{StaticResource Ring}"/>
 <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
  <Grid><Border x:Name="H" Background="#1FFFFFFF" CornerRadius="8,8,0,0" Opacity="0" IsHitTestVisible="False"/><Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="Transparent" BorderThickness="0,3,0,0" CornerRadius="8,8,0,0" Padding="6,9,6,13"><ContentPresenter/></Border></Grid>
  <ControlTemplate.Triggers>
   %GLOW%
   <Trigger Property="IsEnabled" Value="False"><Setter Property="Foreground" Value="#8B94A3"/></Trigger>
   <Trigger Property="Tag" Value="on"><Setter TargetName="B" Property="Background" Value="{DynamicResource TAB}"/><Setter TargetName="B" Property="BorderBrush" Value="#FF5A1F"/><Setter Property="Foreground" Value="{DynamicResource TEXT}"/></Trigger>
  </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
</Style>
<Style x:Key="Head" TargetType="Button">
 <Setter Property="Foreground" Value="#FFFFFF"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Height" Value="32"/><Setter Property="Margin" Value="4,0,0,0"/><Setter Property="Cursor" Value="Hand"/><Setter Property="FocusVisualStyle" Value="{StaticResource Ring}"/>
 <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
  <Grid><Border x:Name="H" Background="#1FFFFFFF" CornerRadius="5" Opacity="0" IsHitTestVisible="False"/><Border x:Name="B" Background="Transparent" CornerRadius="5" Padding="11,0,11,1"><StackPanel Orientation="Horizontal" VerticalAlignment="Center">
   <TextBlock FontFamily="Segoe MDL2 Assets" Text="{Binding Tag, RelativeSource={RelativeSource TemplatedParent}}" FontSize="14" FontWeight="Normal" VerticalAlignment="Center"/>
   <ContentPresenter x:Name="C" VerticalAlignment="Center" Margin="8,0,0,0"/></StackPanel></Border></Grid>
  <ControlTemplate.Triggers>
   <Trigger Property="Content" Value="{x:Null}"><Setter TargetName="C" Property="Visibility" Value="Collapsed"/></Trigger>
   %GLOW%
  </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
</Style>

<Style x:Key="Main" TargetType="Button">
 <Setter Property="Foreground" Value="#0B0F17"/><Setter Property="Background" Value="#FF5A1F"/><Setter Property="BorderBrush" Value="Transparent"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="MinHeight" Value="36"/><Setter Property="Padding" Value="18,0,18,1"/><Setter Property="Cursor" Value="Hand"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/>
 <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
  <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="5" Padding="{TemplateBinding Padding}"><StackPanel Orientation="Horizontal" HorizontalAlignment="Center" VerticalAlignment="Center">
   <TextBlock x:Name="G" FontFamily="Segoe MDL2 Assets" Text="{Binding Tag, RelativeSource={RelativeSource TemplatedParent}}" FontSize="13" FontWeight="Normal" VerticalAlignment="Center" Margin="0,1,9,0"/>
   <ContentPresenter VerticalAlignment="Center"/></StackPanel></Border>
  <ControlTemplate.Triggers>
   <Trigger Property="Tag" Value="{x:Null}"><Setter TargetName="G" Property="Visibility" Value="Collapsed"/></Trigger>
   %DIM%
   <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{DynamicResource TEXT}"/></Trigger>
   <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Background" Value="{DynamicResource SOFT}"/><Setter Property="Foreground" Value="{DynamicResource MUTE}"/></Trigger>
  </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
</Style>
<Style x:Key="Line" TargetType="Button" BasedOn="{StaticResource Main}"><Setter Property="Foreground" Value="{DynamicResource TEXT}"/><Setter Property="Background" Value="Transparent"/><Setter Property="BorderBrush" Value="{DynamicResource BAR}"/></Style>
<Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource Line}"><Setter Property="MinHeight" Value="28"/><Setter Property="Padding" Value="12,0,12,1"/><Setter Property="FontSize" Value="12"/></Style>

<Style x:Key="Link" TargetType="Button">
 <Setter Property="Cursor" Value="Hand"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/><Setter Property="HorizontalAlignment" Value="Left"/>
 <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
  <Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="0,0,0,1"><ContentPresenter/></Border>
  <ControlTemplate.Triggers>
   <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="#FF5A1F"/></Trigger>
   <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="#FF5A1F"/></Trigger>
  </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
</Style>
<Style x:Key="Pick" TargetType="Button">
 <Setter Property="Cursor" Value="Hand"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/><Setter Property="Foreground" Value="{DynamicResource TEXT}"/>
 <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
  <Grid><Border x:Name="H" Background="{DynamicResource SOFT}" CornerRadius="5" Opacity="0" IsHitTestVisible="False"/><Border x:Name="B" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" CornerRadius="5" Padding="11,8,11,9"><ContentPresenter/></Border></Grid>
  <ControlTemplate.Triggers>
   %GLOW%
   <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="#FF5A1F"/></Trigger>
  </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
</Style>
<Style x:Key="Icon" TargetType="Button">
 <Setter Property="Cursor" Value="Hand"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/><Setter Property="Width" Value="26"/><Setter Property="Height" Value="26"/><Setter Property="Foreground" Value="{DynamicResource MUTE}"/><Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="12"/><Setter Property="VerticalAlignment" Value="Top"/>
 <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
  <Grid><Border x:Name="H" Background="{DynamicResource LINE}" CornerRadius="5" Opacity="0" IsHitTestVisible="False"/><Border x:Name="B" Background="Transparent" CornerRadius="5"><ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border></Grid>
  <ControlTemplate.Triggers>
   %GLOW%
   <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="Background" Value="{DynamicResource LINE}"/></Trigger>
  </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
</Style>

<Style TargetType="TextBox">
 <Setter Property="Foreground" Value="{DynamicResource TEXT}"/><Setter Property="Background" Value="{DynamicResource CARD}"/><Setter Property="BorderBrush" Value="{DynamicResource BAR}"/><Setter Property="CaretBrush" Value="{DynamicResource TEXT}"/><Setter Property="SelectionBrush" Value="#FF5A1F"/>
 <Setter Property="Padding" Value="7,5,7,6"/><Setter Property="FontSize" Value="13"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/>
 <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
  <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="5"><ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}"/></Border>
  <ControlTemplate.Triggers><Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="#FF5A1F"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
</Style>
<Style x:Key="Read" TargetType="TextBox">
 <Setter Property="Foreground" Value="{DynamicResource TEXT}"/><Setter Property="IsReadOnly" Value="True"/><Setter Property="AcceptsReturn" Value="True"/><Setter Property="IsTabStop" Value="False"/><Setter Property="TextWrapping" Value="Wrap"/><Setter Property="SelectionBrush" Value="#FF5A1F"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/>
 <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox"><ScrollViewer x:Name="PART_ContentHost" Margin="-2,0,-2,0"/></ControlTemplate></Setter.Value></Setter>
</Style>

<Style TargetType="CheckBox">
 <Setter Property="Foreground" Value="{DynamicResource TEXT}"/><Setter Property="Cursor" Value="Hand"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/>
 <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox"><StackPanel Orientation="Horizontal" Background="Transparent">
  <Border x:Name="B" Width="18" Height="18" CornerRadius="4" BorderThickness="1" BorderBrush="{DynamicResource BAR}" Background="{DynamicResource CARD}" VerticalAlignment="Center">
   <TextBlock x:Name="M" FontFamily="Segoe MDL2 Assets" Text="&#xE73E;" FontSize="11" Foreground="#0B0F17" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/></Border>
  <ContentPresenter Margin="9,0,0,1" VerticalAlignment="Center"/></StackPanel>
  <ControlTemplate.Triggers>
   <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="#FF5A1F"/></Trigger>
   <Trigger Property="IsChecked" Value="True"><Setter TargetName="B" Property="Background" Value="#FF5A1F"/><Setter TargetName="B" Property="BorderBrush" Value="#FF5A1F"/><Setter TargetName="M" Property="Visibility" Value="Visible"/></Trigger>
  </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
</Style>

<Style x:Key="Cut" TargetType="Separator"><Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Separator"><Border Height="1" Background="{DynamicResource LINE}" Margin="6,5,6,5"/></ControlTemplate></Setter.Value></Setter></Style>
<Style x:Key="Tab" TargetType="RadioButton">
 <Setter Property="Foreground" Value="{DynamicResource MUTE}"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="4,0,0,0"/><Setter Property="FocusVisualStyle" Value="{StaticResource Ring}"/>
 <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
  <Border x:Name="B" CornerRadius="5" Padding="12,6,12,7" Background="Transparent"><ContentPresenter/></Border>
  <ControlTemplate.Triggers>
   <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{DynamicResource SOFT}"/></Trigger>
   <Trigger Property="IsChecked" Value="True"><Setter TargetName="B" Property="Background" Value="{DynamicResource TEXT}"/><Setter Property="Foreground" Value="{DynamicResource BG}"/></Trigger>
  </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
</Style>

<Style TargetType="ContextMenu">
 <Setter Property="Foreground" Value="{DynamicResource TEXT}"/><Setter Property="FontFamily" Value="Segoe UI"/><Setter Property="FontSize" Value="13"/>
 <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ContextMenu">
  <Border Background="{DynamicResource CARD}" BorderBrush="{DynamicResource BAR}" BorderThickness="1" CornerRadius="8" Padding="5"><ScrollViewer VerticalScrollBarVisibility="Auto" MaxHeight="600"><StackPanel IsItemsHost="True"/></ScrollViewer></Border></ControlTemplate></Setter.Value></Setter>
</Style>
<Style TargetType="MenuItem">
 <Setter Property="Cursor" Value="Hand"/>
 <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="MenuItem">
  <Border x:Name="B" Background="Transparent" CornerRadius="5" Padding="12,7,20,8"><ContentPresenter ContentSource="Header" RecognizesAccessKey="False"/></Border>
  <ControlTemplate.Triggers>
   <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{DynamicResource SOFT}"/></Trigger>
   <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
  </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
</Style>
'@

$Head = 'xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Background="{DynamicResource BG}" Foreground="{DynamicResource TEXT}" FontFamily="Segoe UI" FontSize="13.5" UseLayoutRounding="True" TextOptions.TextFormattingMode="Ideal"'

# The five stops of the job, in the order you do them: name, words, icon
$Stops = @('Edit', 'Edit script', 'E70F'), @('Check', 'Check package', 'E73E'), @('Test', 'Test in Sandbox', 'E768'), @('Wrap', 'Wrap for Intune', 'E7B8'), @('Intune', 'Add to Intune', 'E898')

$MainXaml = @'
<Window %HEAD% Title="MERO Deploy Studio" Width="1280" Height="840" MinWidth="960" MinHeight="560" WindowStartupLocation="CenterScreen">
<Window.Resources>%RES%</Window.Resources>
<Grid x:Name="Root"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>

<Border Background="{DynamicResource HEAD}" Padding="20,13,20,0"><StackPanel>
 <DockPanel Margin="8,0,0,13">
  <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
   <Button x:Name="New" Style="{StaticResource Head}" Tag="&#xE710;" Content="New package"/>
   <Button x:Name="Open" Style="{StaticResource Head}" Tag="&#xE8B7;" Content="Open package"/>
   <Button x:Name="More" Style="{StaticResource Head}" Tag="&#xE712;" Content="More"/>
   <Button x:Name="Theme" Style="{StaticResource Head}"/>
  </StackPanel>
  <TextBlock x:Name="Title" MaxWidth="430" Foreground="#FFFFFF" FontSize="21" FontWeight="SemiBold" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
  <TextBlock x:Name="Path" Foreground="#C8CED8" FontFamily="Consolas" FontSize="12.5" VerticalAlignment="Center" Margin="14,4,12,0" TextTrimming="CharacterEllipsis"/>
 </DockPanel>
 <Grid x:Name="Route">
  <Grid VerticalAlignment="Top" Margin="0,27,0,0"><Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="8*"/><ColumnDefinition/></Grid.ColumnDefinitions><Border Grid.Column="1" Height="4" Background="{DynamicResource RAIL}"/><Border x:Name="Done" Grid.Column="1" Height="4" Background="#FF5A1F"/></Grid>
  <UniformGrid Rows="1">%STOPS%</UniformGrid>
 </Grid>
</StackPanel></Border>

<ScrollViewer x:Name="Body" Grid.Row="1" VerticalScrollBarVisibility="Auto" Focusable="False"/>
<DockPanel x:Name="Editor" Grid.Row="1" Margin="36,24,22,0" Visibility="Collapsed">
 <DockPanel DockPanel.Dock="Top" Margin="0,0,14,10"><StackPanel x:Name="Tabs" DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center"/><TextBlock Text="Edit script" FontSize="25" FontWeight="SemiBold"/></DockPanel>
 <Grid x:Name="Pages"/>
</DockPanel>

<Border Grid.Row="2" Background="{DynamicResource CARD}" BorderBrush="{DynamicResource LINE}" BorderThickness="0,1,0,0" Padding="36,14,36,14"><DockPanel MinHeight="38">
 <StackPanel x:Name="Foot" DockPanel.Dock="Right" Orientation="Horizontal"/>
 <TextBlock x:Name="Status" Foreground="{DynamicResource MUTE}" VerticalAlignment="Center" Margin="0,0,16,0" TextTrimming="CharacterEllipsis"/>
</DockPanel></Border>
</Grid></Window>
'@
$MainXaml = $MainXaml.Replace('%STOPS%', $(foreach ($One in $Stops) {
    "<Button x:Name=`"Stop$($One[0])`" Uid=`"go:$($One[0])`" Style=`"{StaticResource Stop}`"><StackPanel>" +
    "<Border x:Name=`"Node$($One[0])`" Width=`"34`" Height=`"34`" CornerRadius=`"17`" BorderThickness=`"4`" HorizontalAlignment=`"Center`"><TextBlock x:Name=`"Glyph$($One[0])`" FontFamily=`"Segoe MDL2 Assets`" FontSize=`"13`" HorizontalAlignment=`"Center`" VerticalAlignment=`"Center`"/></Border>" +
    "<TextBlock Text=`"$($One[1])`" FontSize=`"14.5`" FontWeight=`"SemiBold`" HorizontalAlignment=`"Center`" Margin=`"0,6,0,0`"/><TextBlock x:Name=`"Sub$($One[0])`" FontSize=`"12`" Opacity=`"0.82`" HorizontalAlignment=`"Center`" TextTrimming=`"CharacterEllipsis`" Margin=`"0,1,0,0`"/></StackPanel></Button>"
}))

$SayXaml = @'
<Window %HEAD% Title="MERO Deploy Studio" SizeToContent="WidthAndHeight" MinWidth="380" MaxWidth="600" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner">
<Window.Resources>%RES%</Window.Resources>
<DockPanel>
 <Border DockPanel.Dock="Bottom" Background="{DynamicResource CARD}" BorderBrush="{DynamicResource LINE}" BorderThickness="0,1,0,0" Padding="22,14,22,14"><StackPanel x:Name="Buttons" Orientation="Horizontal" HorizontalAlignment="Right"/></Border>
 <Grid Margin="22,22,26,22"><Grid.ColumnDefinitions><ColumnDefinition Width="50"/><ColumnDefinition/></Grid.ColumnDefinitions>
  <Border x:Name="Chip" Width="34" Height="34" CornerRadius="17" VerticalAlignment="Top" HorizontalAlignment="Left"><TextBlock x:Name="Mark" FontFamily="Segoe MDL2 Assets" FontSize="15" HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
  <ScrollViewer Grid.Column="1" VerticalScrollBarVisibility="Auto" MaxHeight="460" Focusable="False"><TextBox x:Name="Text" Style="{StaticResource Read}" Margin="0,6,8,0" MaxWidth="480"/></ScrollViewer>
 </Grid>
</DockPanel></Window>
'@

$AskXaml = @'
<Window %HEAD% Width="580" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner">
<Window.Resources>%RES%</Window.Resources>
<DockPanel>
 <Border DockPanel.Dock="Bottom" Background="{DynamicResource CARD}" BorderBrush="{DynamicResource LINE}" BorderThickness="0,1,0,0" Padding="22,14,22,14"><StackPanel>
  <Grid><Button x:Name="Add" Style="{StaticResource Line}" HorizontalAlignment="Left" Visibility="Collapsed"/><Button x:Name="Ok" Style="{StaticResource Main}" HorizontalAlignment="Right" MinWidth="170" IsDefault="True"/></Grid>
  <TextBlock x:Name="Tip" Text="Best logo: a wide PNG, about 800 x 160, that looks good on white. Any size works, and big ones are shrunk to fit." FontSize="12" Foreground="{DynamicResource MUTE}" TextWrapping="Wrap" Margin="0,10,0,0" Visibility="Collapsed"/>
 </StackPanel></Border>
 <ScrollViewer VerticalScrollBarVisibility="Auto" Focusable="False"><StackPanel x:Name="Fields" Margin="22,18,22,6"/></ScrollViewer>
</DockPanel></Window>
'@

$MsiXaml = @'
<Window %HEAD% Title="MSI properties" Width="1120" Height="720" MinWidth="900" MinHeight="520" ShowInTaskbar="False" WindowStartupLocation="CenterOwner">
<Window.Resources>%RES%</Window.Resources>
<DockPanel>
 <Border DockPanel.Dock="Bottom" Background="{DynamicResource CARD}" BorderBrush="{DynamicResource LINE}" BorderThickness="0,1,0,0" Padding="26,14,26,14"><DockPanel>
  <Button x:Name="Ok" DockPanel.Dock="Right" Style="{StaticResource Main}" MinWidth="130" Content="Save as MST"/>
  <TextBlock x:Name="Total" Foreground="{DynamicResource MUTE}" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Margin="0,0,16,0"/></DockPanel></Border>
 <StackPanel DockPanel.Dock="Top" Margin="26,20,26,16">
  <TextBlock x:Name="Head" FontSize="21" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
  <TextBlock x:Name="Note" Foreground="{DynamicResource MUTE}" TextWrapping="Wrap" Margin="0,3,0,0"/></StackPanel>
 <Grid Margin="26,0,18,14"><Grid.ColumnDefinitions><ColumnDefinition Width="290"/><ColumnDefinition/></Grid.ColumnDefinitions>
  <ScrollViewer VerticalScrollBarVisibility="Auto" Focusable="False" VerticalAlignment="Top" Margin="0,0,22,0"><Border Background="{DynamicResource CARD}" BorderBrush="{DynamicResource LINE}" BorderThickness="1" CornerRadius="8" Padding="18,14,16,16"><StackPanel>
   <TextBlock Text="Common jobs" FontWeight="SemiBold" FontSize="14.5" Margin="0,0,0,12"/>
   <CheckBox x:Name="Desk"/><TextBlock x:Name="DeskNote" Foreground="{DynamicResource MUTE}" FontSize="12" TextWrapping="Wrap" Margin="27,3,0,14"/>
   <CheckBox x:Name="Auto"/><TextBlock x:Name="AutoNote" Foreground="{DynamicResource MUTE}" FontSize="12" TextWrapping="Wrap" Margin="27,3,0,14"/>
   <CheckBox x:Name="Dir"/><TextBox x:Name="DirText" Margin="27,7,0,0" IsEnabled="False"/><TextBlock x:Name="DirNote" Foreground="{DynamicResource MUTE}" FontSize="12" TextWrapping="Wrap" Margin="27,5,0,0"/>
  </StackPanel></Border></ScrollViewer>
  <DockPanel Grid.Column="1">
   <DockPanel DockPanel.Dock="Top" Margin="0,0,8,10">
    <CheckBox x:Name="All" DockPanel.Dock="Right" Content="Show every property" VerticalAlignment="Center" Margin="16,0,0,0"/>
    <TextBlock Text="Find" VerticalAlignment="Center" Margin="0,0,10,0"/><TextBox x:Name="Find"/></DockPanel>
   <Grid DockPanel.Dock="Top" Margin="0,2,18,6"><Grid.ColumnDefinitions><ColumnDefinition Width="210"/><ColumnDefinition/><ColumnDefinition Width="170"/></Grid.ColumnDefinitions>
    <TextBlock Text="Property" Foreground="{DynamicResource MUTE}" FontSize="12"/><TextBlock Grid.Column="1" Text="Value (blank takes it out)" Foreground="{DynamicResource MUTE}" FontSize="12"/><TextBlock Grid.Column="2" Text="In the vendor's .msi" Foreground="{DynamicResource MUTE}" FontSize="12" Margin="14,0,0,0"/></Grid>
   <Grid DockPanel.Dock="Bottom" Margin="0,10,8,0"><Grid.ColumnDefinitions><ColumnDefinition Width="198"/><ColumnDefinition Width="12"/><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition/></Grid.RowDefinitions>
    <TextBlock Text="New property" Foreground="{DynamicResource MUTE}" FontSize="12" Margin="0,0,0,4"/><TextBlock Grid.Column="2" Text="Its value" Foreground="{DynamicResource MUTE}" FontSize="12"/>
    <TextBox x:Name="NewName" Grid.Row="1"/><TextBox x:Name="NewValue" Grid.Row="1" Grid.Column="2"/><Button x:Name="Add" Grid.Row="1" Grid.Column="3" Style="{StaticResource Line}" Content="Add" Margin="12,0,0,0" MinHeight="32"/></Grid>
   <ScrollViewer x:Name="Scroll" VerticalScrollBarVisibility="Auto" Focusable="False"><StackPanel x:Name="List" Margin="0,0,8,0"/></ScrollViewer>
  </DockPanel>
 </Grid>
</DockPanel></Window>
'@

# ---- Windows and dialogs ----
# Movement: short, and only to show what changed. None at all if animation is turned off in Windows
$Motion = try { [bool][Windows.SystemParameters]::ClientAreaAnimation } catch { $false }

function Get-HoverXaml($Part, $In, $Out) {    # a button that changes gently as the mouse goes over it
    $Go = { param($To) "<BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName='$Part' Storyboard.TargetProperty='Opacity' To='$To' Duration='0:0:$(if ($Motion) { '0.13' } else { '0' })'/></Storyboard></BeginStoryboard>" }
    "<Trigger Property='IsMouseOver' Value='True'><Trigger.EnterActions>$(& $Go $In)</Trigger.EnterActions><Trigger.ExitActions>$(& $Go $Out)</Trigger.ExitActions></Trigger>"
}
$Styles = $Styles.Replace('%GLOW%', (Get-HoverXaml 'H' '1' '0')).Replace('%DIM%', (Get-HoverXaml 'B' '0.86' '1'))

function Move-Part($Thing, $Property, $From, $To, $Time) {    # goes from one value to another. It always ends on the second, even if the movement cannot be shown
    $Thing.SetValue($Property, $To)
    if (-not $Motion) { return }
    try {
        $Go = if ($To -is [Windows.Rect]) { New-Object Windows.Media.Animation.RectAnimation } else { New-Object Windows.Media.Animation.DoubleAnimation }
        $Go.From = $From; $Go.To = $To
        $Go.Duration = New-Object Windows.Duration ([TimeSpan]::FromMilliseconds($Time))
        $Go.FillBehavior = 'Stop'
        $Go.EasingFunction = New-Object Windows.Media.Animation.CubicEase    # quick at first, then settles
        $Thing.BeginAnimation($Property, $Go)
    }
    catch { }
}

function New-Window($Xaml) {    # returns the window and everything in it that has a name
    $Brushes = ($Looks[$Look].GetEnumerator() | ForEach-Object { "<SolidColorBrush x:Key=`"$($_.Key)`" Color=`"$($_.Value)`"/>" }) -join ''
    $Window  = [Windows.Markup.XamlReader]::Parse($Xaml.Replace('%HEAD%', $Head).Replace('%RES%', $Brushes + $Styles))
    $Parts   = @{ Window = $Window }
    foreach ($Name in [regex]::Matches($Xaml, 'x:Name="(\w+)"') | ForEach-Object { $_.Groups[1].Value }) { $Parts[$Name] = $Window.FindName($Name) }
    if (Test-Path -LiteralPath $IconFile) { try { $Window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([Uri]$IconFile) } catch { } }
    $Window.Add_SourceInitialized({ Set-TitleBar $this })
    $Parts
}

function Set-TitleBar($Window) {    # a dark title bar in dark mode, and the main window's in the colour of its header, where Windows can do it
    try {
        $Main = $UI -and $Window -eq $UI.Window
        $Num  = (New-Object Windows.Interop.WindowInteropHelper $Window).Handle
        $Dark = [int]($Main -or $Look -eq 'dark')
        [void][Mero.Shell]::DwmSetWindowAttribute($Num, 20, [ref]$Dark, 4)
        if ($Main) { $Tone = $Looks[$Look].HEAD; $Tone = [Convert]::ToInt32($Tone.Substring(5, 2) + $Tone.Substring(3, 2) + $Tone.Substring(1, 2), 16); [void][Mero.Shell]::DwmSetWindowAttribute($Num, 35, [ref]$Tone, 4) }    # Windows 11
    } catch { }
}

$Open = New-Object Collections.ArrayList    # the windows that are open, the newest last

function Get-Top { $Top = @($Open)[-1]; if ($Top -and $Top.IsVisible) { $Top } }

function Show-Dialog($Window) {    # shows it over the newest window and waits. True if they pressed the main button
    $Top = Get-Top
    if ($Top) { $Window.Owner = $Top } else { $Window.WindowStartupLocation = 'CenterScreen' }
    [void]$Open.Add($Window)
    try { [bool]$Window.ShowDialog() } finally { $Open.Remove($Window) }
}

function Wait-Window { $UI.Window.Dispatcher.Invoke([Action]{ }, [Windows.Threading.DispatcherPriority]::Background) }    # lets the window draw while a job runs

function Say($Text, $Icon = 'Information', $Buttons = 'OK', $Default) {    # a message, returns the button they pressed
    $D    = New-Window $SayXaml
    $Got  = @{ Is = '' }
    $Kind = @{ Information = 0xE946, 'I'; Warning = 0xE7BA, 'W'; Question = 0xE897, 'I' }[$Icon]
    $D.Mark.Text = [string][char]$Kind[0]
    $D.Chip.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, "$($Kind[1])B")
    $D.Mark.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, "$($Kind[1])T")
    $D.Text.Text = "$Text"
    $Names = @{ OK = @('OK'); YesNo = 'Yes', 'No'; YesNoCancel = 'Yes', 'No', 'Cancel' }[$Buttons]
    if (-not $Default) { $Default = $Names[0] }
    foreach ($Name in $Names) {
        $B = New-Object Windows.Controls.Button
        $B.Content   = $Name
        $B.MinWidth  = 96
        $B.Margin    = '8,0,0,0'
        $B.Style     = $D.Window.FindResource($(if ($Name -eq $Names[0]) { 'Main' } else { 'Line' }))
        $B.IsDefault = $Name -eq $Default
        $B.IsCancel  = $Name -eq 'Cancel' -or $Buttons -eq 'OK'
        $B.Add_Click({ $Got.Is = "$($this.Content)"; $D.Window.Close() })
        [void]$D.Buttons.Children.Add($B)
        if ($B.IsDefault) { $First = $B }
    }
    $D.Window.Add_Loaded({ [void]$First.Focus() })
    $D.Window.Add_Closing({ if (-not $Got.Is -and $Buttons -eq 'YesNo') { $_.Cancel = $true } })    # a yes or no question has to be answered
    [void](Show-Dialog $D.Window)
    if ($Got.Is) { $Got.Is } elseif ($Buttons -eq 'OK') { 'OK' } else { 'Cancel' }
}

function Select-File($Title, $Filter, $SaveAs) {    # the path they picked, or nothing
    $Ask = if ($SaveAs) { New-Object Microsoft.Win32.SaveFileDialog } else { New-Object Microsoft.Win32.OpenFileDialog }
    if ($Title)  { $Ask.Title = $Title }
    if ($SaveAs) { $Ask.FileName = $SaveAs }
    $Ask.Filter = $Filter
    $Top = Get-Top
    if ($(if ($Top) { $Ask.ShowDialog($Top) } else { $Ask.ShowDialog() })) { $Ask.FileName }
}

function Select-Folder($Text, $Start) {
    $Pick = New-Object Windows.Forms.FolderBrowserDialog
    $Pick.Description  = $Text
    $Pick.SelectedPath = if ($Start) { $Start } else { Join-Path $env:USERPROFILE 'Downloads' }
    $Top  = Get-Top
    $Over = New-Object Windows.Forms.NativeWindow    # so the picker opens over Studio and not behind it
    try {
        if ($Top) { $Over.AssignHandle((New-Object Windows.Interop.WindowInteropHelper $Top).Handle) }
        if ($(if ($Top) { $Pick.ShowDialog($Over) } else { $Pick.ShowDialog() }) -eq 'OK') { $Pick.SelectedPath }
    }
    finally { $Over.ReleaseHandle() }
}

function Select-Installer($Title) { Select-File $Title 'Installers (*.exe;*.msi)|*.exe;*.msi' }

function Get-SwitchNote($Path) {    # the most likely silent switch and where it comes from
    $Info = Get-InstallerInfo (Get-Item -LiteralPath $Path)
    $Kind = Get-InstallerKind $Path
    if     ($Info.Mine -and $Info.InstallArgs) { @{ Id = $Info.WingetId; Use = $Info.InstallArgs; Why = 'You told Studio to remember this one.' } }
    elseif ($Info.InstallArgs)                 { @{ Id = $Info.WingetId; Use = $Info.InstallArgs; Why = "It is on Studio's lists." } }
    elseif ($Kind)                             { @{ Id = $Info.WingetId; Use = $Kind.Use; Why = "It is the usual one for an installer made with $($Kind.Name), which this is." } }
    else                                       { @{ Id = $Info.WingetId; Use = ''; Why = '' } }
}

function Open-SwitchPage($Path, $Name) {    # says the switch, offers the page to check it on, and returns the switch
    $Note = Get-SwitchNote $Path
    $Page = Get-SwitchPage $Note.Id $Name
    $Text = if ($Note.Use) { "Silent switch:  $($Note.Use)`n`n$($Note.Why) Test it in Sandbox before you deploy.`n`n" } else { "Studio does not know the silent switch for this one.`n`n" }
    $Text += if ($Note.Id) { "Open the page for $($Note.Id) in Microsoft's winget catalogue to check it?`n`nThere, open the newest version, then the file that ends in installer.yaml. Look for Silent and Custom. If there is no Silent line, look at InstallerType: nullsoft is /S, inno is /VERYSILENT /NORESTART, burn is /quiet /norestart." }
             else          { "Search the web for '$Name' to $(if ($Note.Use) { 'check' } else { 'find' }) it? Use the vendor's own page if there is one." }
    if ((Say $Text 'Question' 'YesNo') -eq 'Yes') { Start-Process $Page }
    $Note.Use
}

$PickXaml = @'
<Window %HEAD% Title="Pick an app on this PC" Width="620" Height="600" MinWidth="460" MinHeight="380" ShowInTaskbar="False" WindowStartupLocation="CenterOwner">
<Window.Resources>%RES%</Window.Resources>
<DockPanel Margin="22,18,12,14">
 <DockPanel DockPanel.Dock="Top" Margin="0,0,10,10"><TextBlock Text="Find" VerticalAlignment="Center" Margin="0,0,10,0"/><TextBox x:Name="Find"/></DockPanel>
 <TextBlock x:Name="Total" DockPanel.Dock="Bottom" Foreground="{DynamicResource MUTE}" FontSize="12" Margin="0,10,10,0"/>
 <ScrollViewer x:Name="Scroll" VerticalScrollBarVisibility="Auto" Focusable="False"><StackPanel x:Name="List" Margin="0,0,10,0"/></ScrollViewer>
</DockPanel></Window>
'@

function Show-Installed {    # a list of the apps on this PC, returns the one they press
    $D    = New-Window $PickXaml
    $Got  = @{ Is = $null }
    $Apps = @(Get-Installed)
    foreach ($One in $Apps) {
        $B = New-Object Windows.Controls.Button
        $B.Content = "$($One.DisplayName)$(if ($One.DisplayVersion -and "$($One.DisplayName)" -notlike "*$($One.DisplayVersion)*") { "   $($One.DisplayVersion)" })"
        $B.Style   = $D.Window.FindResource('Link')
        $B.Tag     = $One
        $B.Margin  = '0,7,0,0'
        $B.SetResourceReference([Windows.Controls.Control]::ForegroundProperty, 'TEXT')
        $B.Add_Click({ $Got.Is = $this.Tag; $D.Window.Close() })
        [void]$D.List.Children.Add($B)
    }
    $D.Total.Text = "$($Apps.Count) apps installed for everyone on this PC"
    $D.Find.Add_TextChanged({
        $Look1 = $D.Find.Text.Trim()
        $Left  = 0
        foreach ($B in $D.List.Children) { $Is = -not $Look1 -or "$($B.Content)".IndexOf($Look1, [StringComparison]::OrdinalIgnoreCase) -ge 0; $B.Visibility = if ($Is) { 'Visible' } else { 'Collapsed' }; $Left += [int]$Is }
        $D.Total.Text = "$Left of $($D.List.Children.Count) apps"
    })
    $D.Window.Add_Loaded({ [void]$D.Find.Focus() })
    [void](Show-Dialog $D.Window)
    $Got.Is
}

function Show-Question($Title, $Fields, $Answers, $OkText, [switch]$Logo, $Find, [switch]$Installed) {    # a small form, returns false if cancelled
    $D = New-Window $AskXaml
    $D.Window.Title     = $Title
    $D.Window.MaxHeight = [Windows.SystemParameters]::WorkArea.Height - 30    # small screen: the boxes scroll, so the button can always be reached
    $Boxes = @{}
    if ($Installed) {    # offer to fill the form in from an app on this PC
        $Pick = New-Object Windows.Controls.Button
        $Pick.Content = 'Pick an app on this PC...'
        $Pick.Style   = $D.Window.FindResource('Line')
        $Pick.Margin  = '0,0,0,14'
        $Pick.Add_Click({
            $One = Show-Installed
            if (-not $One) { return }
            $Guess = Get-RemovalGuess $One
            foreach ($Name in $Guess.Keys) { if ($Boxes[$Name]) { $Boxes[$Name].Text = "$($Guess[$Name])" } }
        })
        [void]$D.Fields.Children.Add($Pick)
    }
    foreach ($Field in $Fields) {    # name, label, height
        $Label = New-Object Windows.Controls.TextBlock
        $Label.Text         = $Field[1]
        $Label.TextWrapping = 'Wrap'
        $Label.FontSize     = 12.5
        $Label.Margin       = '0,0,0,5'
        $Box = New-Object Windows.Controls.TextBox
        if ($Field[2]) { $Box.AcceptsReturn = $true; $Box.TextWrapping = 'Wrap'; $Box.VerticalScrollBarVisibility = 'Auto'; $Box.Height = $Field[2] }
        $Box.Text   = "$($Answers[$Field[0]])"
        $Box.Margin = '0,0,0,12'
        [void]$D.Fields.Children.Add($Label)
        [void]$D.Fields.Children.Add($Box)
        $Boxes[$Field[0]] = $Box
        if (-not $Start) { $Start = $Box }
    }
    if ($Find -and $Boxes.InstallArgs) {    # an .exe: offer to look its silent switch up
        $Seek = New-Object Windows.Controls.Button
        $Seek.Content = 'Look up the silent switch'
        $Seek.Style   = $D.Window.FindResource('Line')
        $Seek.Margin  = '0,0,0,12'
        $Seek.Add_Click({ $Use = Open-SwitchPage $Find $Boxes.AppName.Text; if ($Use -and -not $Boxes.InstallArgs.Text.Trim()) { $Boxes.InstallArgs.Text = $Use } })
        [void]$D.Fields.Children.Add($Seek)
    }
    $D.Ok.Content = $OkText
    $D.Ok.Add_Click({ $D.Window.DialogResult = $true })
    if ($Logo) {
        $D.Add.Visibility = $D.Tip.Visibility = 'Visible'
        $D.Add.Content = if (Get-CompanyLogo) { 'Change company logo' } else { 'Add company logo' }
        $D.Add.Add_Click({
            $File = Select-File 'Pick your company logo' 'Pictures (*.png;*.jpg;*.jpeg;*.bmp;*.gif)|*.png;*.jpg;*.jpeg;*.bmp;*.gif'
            if (-not $File) { return }
            try {
                $Old = [Drawing.Image]::FromFile($File)
                $Scale = [Math]::Min(1.0, [Math]::Min(800.0 / $Old.Width, 320.0 / $Old.Height))    # shrink big logos, keep the shape
                $Png   = New-Object Drawing.Bitmap $Old, ([Math]::Max(1, [int]($Old.Width * $Scale))), ([Math]::Max(1, [int]($Old.Height * $Scale)))
                $Old.Dispose()
                $Png.Save((Join-Path $PSScriptRoot 'Company.png'), [Drawing.Imaging.ImageFormat]::Png)
                $Png.Dispose()
                $D.Add.Content = 'Logo added'
            }
            catch { [void](Say "That picture could not be used. $_" 'Warning') }
        })
    }
    $D.Window.Add_Loaded({ if ($Start) { [void]$Start.Focus(); $Start.CaretIndex = $Start.Text.Length } })
    if (-not (Show-Dialog $D.Window)) { return $false }
    foreach ($Name in $Boxes.Keys) { $Answers[$Name] = $Boxes[$Name].Text.Trim() }
    $true
}

function Show-Extract($Path) {    # extracts a self-extracting .exe to a folder they pick and says what is inside
    $In = Select-Folder "Pick where to extract $(Split-Path $Path -Leaf). A new folder is made inside." (Split-Path $Path)
    if (-not $In) { return }
    $To = $Base = Join-Path $In "$([IO.Path]::GetFileNameWithoutExtension($Path)) extracted"
    $Num = 1
    while (Test-Path -LiteralPath $To) { $Num++; $To = "$Base $Num" }    # never touch a folder that is already there
    [Windows.Input.Mouse]::OverrideCursor = [Windows.Input.Cursors]::Wait
    try { Expand-Installer $Path $To } catch { $Problem = "$_" }
    [Windows.Input.Mouse]::OverrideCursor = $null
    if ($Problem) { [void](Say $Problem 'Warning'); return }
    $Inside = @(Get-ChildItem -LiteralPath $To -Recurse -File | Where-Object { $_.Extension -in '.msi', '.msp', '.exe' } | Sort-Object { $_.Extension -ne '.msi' }, { -$_.Length } | Select-Object -First 6)
    $List   = if ($Inside) { "Installers inside:`n" + (($Inside | ForEach-Object { '   ' + $_.FullName.Substring($To.Length + 1) }) -join "`n") + "`n`nTo package one of them, press New package and pick it. If it has files beside it (.cab, .msp, setup.ini), copy those into the package's Files folder too." }
              else          { 'There is no .msi or .exe inside, so the .exe itself is the installer.' }
    Start-Process explorer.exe "`"$To`""
    [void](Say "Extracted to:`n$To`n`n$List")
    [bool]$Inside    # true if there is something to package instead
}

function Show-NewPackage($Path, $Update) {    # asks for the settings, returns the new package folder
    $Sfx = Get-SelfExtractor $Path
    if ($Sfx -and (Say "$(Split-Path $Path -Leaf) is a self-extracting archive ($Sfx).`n`nSome installers, like Adobe Reader, are an MSI packed inside one. Extract it to see what is inside?`n`nNo carries on with the .exe as it is." 'Question' 'YesNo') -eq 'Yes' -and (Show-Extract $Path)) { return }    # they will pick what was inside
    $Set = Get-Suggestion $Path
    $Set.Developer = Get-Developer
    if ($Update) {    # start from the package that is open
        $Was = Read-Script (Join-Path $Folder $Pack.Script)
        $Ans = Get-RecipeAnswer
        if ("$($Set.AppName)".Trim() -and $Set.AppName -notlike "$($Pack.App)*" -and $Pack.App -notlike "$($Set.AppName)*" -and
            (Say "This installer looks like '$($Set.AppName)', but the open package is '$($Pack.App)'.`n`nCarry on?" 'Question' 'YesNo') -ne 'Yes') { return }
        $Same = [IO.Path]::GetExtension($Path) -eq $Pack.Installer.Extension    # the switches only carry over for the same kind of installer
        $Set.AppName   = $Pack.App.TrimEnd(' -')
        if ($Was.Branch -and -not $Set.Branch) { $Set.Branch = $Was.Branch }
        $Lost = Get-RawEdit ([IO.File]::ReadAllText((Join-Path $Folder $Pack.Script)))
        if ($null -eq $Lost) { $Warn = 'This package has an older script. Its settings and own steps come across, but anything you changed by hand elsewhere in the .ps1 does not.' }
        elseif ($Lost) { $Warn = "These lines were changed by hand outside the settings and own steps, and will NOT come across:`n`n$(($Lost | Select-Object -First 6) -join "`n")$(if ($Lost.Count -gt 6) { "`n...and $($Lost.Count - 6) more" })" }
        if ($Warn -and (Say "$Warn`n`nThe old package is kept. Carry on?" 'Question' 'YesNo') -ne 'Yes') { return }
        if (-not $Set.Developer) { $Set.Developer = $Was.Developer }
        $Set.CloseApps = $Was.CloseApps -join ', '
        $Set.RemoveOld = if ($Was.RemoveOld) { 'Yes' } else { 'No' }    # never switched on for you
        if ($Ans.Vendor) { $Set.Vendor = $Ans.Vendor }
        if ($Same -and $Was.InstallArgs) { $Set.InstallArgs = $Was.InstallArgs }
        if ($Same -and $Was.Transform -and -not $Set.Transform) { $Set.Transform = Join-Path (Join-Path $Folder 'Files') ([IO.Path]::GetFileName($Was.Transform)) }    # the old .mst is carried over, so check it suits the new version
        if ($Was.UninstallArgs) { $Set.UninstallArgs = $Was.UninstallArgs } elseif (-not $Same -and $Was.InstallArgs) { $Set.UninstallArgs = $Was.InstallArgs }
    }
    $Fields = @('Vendor', 'Vendor'), @('AppName', 'App name, as shown in Add or Remove Programs'), @('Version', 'Version'), @('Arch', 'Architecture (x64, x86 or arm64)'), @('Branch', 'Keep to one release line, such as 8.0 x64, for .NET, Python or Java (blank = every version)'),
              @('InstallArgs', 'Silent switch to install (for an .msi: extra properties, usually blank)'), @('UninstallArgs', 'Silent switch to uninstall an .exe version'), @('RemoveOld', 'Remove older versions first (No for apps with settings or a licence to keep)'),
              @('CloseApps', 'Process to close, such as vlc (commas for more than one)'), @('Developer', 'Developer, for the script header (remembered for next time)')
    if ($Path -like '*.msi') { $Fields += , @('Transform', "Transform (.mst), blank = none$(if ($Set.Beside) { ". Found: $($Set.Beside)" })") }
    foreach ($Field in $Fields) {
        if (-not $Set[$Field[0]] -and $Field[0] -notin 'Developer', 'Transform', 'Branch' -and -not ($Path -like '*.msi' -and $Field[0] -like '*Args')) { $Field[1] += '  -  NOT FOUND, please type it' }
    }
    if ($Update) {
        if (Show-Question "Update $($Pack.App) - $(Split-Path $Path -Leaf)" $Fields $Set 'Make the new version' -Find $(if ($Path -like '*.exe') { $Path })) { Save-Developer $Set.Developer; Update-Package $Path $Set }
        return
    }
    if (-not (Show-Question "New package - $(Split-Path $Path -Leaf)" $Fields $Set 'Choose where to save' -Logo -Find $(if ($Path -like '*.exe') { $Path }))) { return }
    Save-Developer $Set.Developer
    $In = Select-Folder 'Pick where to put the new package folder' (Split-Path $Path)
    if ($In) { New-Package $Path $Set $In }
}

function Open-Made($Made, $At = 'Check') { if ($Made) { Set-PackageFolder $Made; $script:JustMade = $script:Fresh = $true; $script:Stop = $At; Update-Window } }    # $At = the stop to open on

function Start-Sandbox([switch]$Upgrade) {
    $Exe = "$env:windir\System32\WindowsSandbox.exe"
    if (-not (Test-Path $Exe)) { throw "Windows Sandbox is not turned on. It needs Windows Pro or Enterprise.`n`nSearch the Start menu for 'Turn Windows features on or off', tick Windows Sandbox and restart." }
    $Online = (Say "Does this installer need the internet?`n`nNo is safer. With Yes, it can also reach your own network while the test runs." 'Question' 'YesNo' 'No') -eq 'Yes'
    if (-not $Upgrade) { Start-Process $Exe "`"$(New-SandboxTest '' '' $Online)`""; return }
    $Old = Select-Installer $(if ($Pack.Remove) { "Pick an installer for $($Pack.App), to put on before removing it" } else { "Pick an OLDER installer for $($Pack.App)" })
    if (-not $Old) { return }
    $Ans = @{ Args = '' }
    if ($Old -like '*.exe') {
        $Kind = Get-InstallerKind $Old
        $Ans.Args = if ($Kind) { $Kind.Use } elseif ($Pack.Set.UninstallArgs) { $Pack.Set.UninstallArgs } else { '/S' }
        if (-not (Show-Question 'Old version' @(, @('Args', "Silent switch for $(Split-Path $Old -Leaf)")) $Ans 'Start the test')) { return }
    }
    Start-Process $Exe "`"$(New-SandboxTest $Old $Ans.Args $Online)`""
}

function Open-RawScript($Path) {
    $Ise = "$env:windir\System32\WindowsPowerShell\v1.0\powershell_ise.exe"
    Start-Process $(if (Test-Path $Ise) { $Ise } else { 'notepad.exe' }) "`"$Path`""
}

# ---- The script editor: settings in boxes, extra steps in tabs, and the raw script one click away ----
$EditFields = @(    # heading, then name, label, hint, kind
    @('The app',         @('AppName', 'App name', 'As shown in Add or Remove Programs', 'text'), @('Version', 'Version you are deploying', 'Numbers only, such as 3.0.24', 'text'), @('Branch', 'One release line only', 'Such as 8.0 x64, or blank', 'text'), @('Developer', 'Developer', 'Shown in the script header', 'plain')),
    @('The installer',   @('Installer', 'Installer file', 'In the Files folder', 'text'), @('InstallArgs', 'Silent switch for an .exe', 'Or properties for an .msi, such as INSTALLLEVEL=3', 'text'), @('UninstallArgs', 'Silent switch to uninstall', 'For an .exe version', 'text'), @('Transform', 'Transform (.mst)', 'In the Files folder, for an .msi', 'text')),
    @('What people see', @('CloseApps', 'Apps to close', 'Such as vlc, with commas for more', 'list'), @('WindowTitle', 'Title of the warning window', 'Shown at the top of it', 'text'), @('WarnSeconds', 'Minutes to warn the user', '0 = no warning', 'minutes'), @('MaxDefers', 'Times they can defer', '0 = no Defer button', 'number'), @('MaxMissed', 'Close anyway after this many missed warnings', '0 = never', 'number'), @('DoneSeconds', 'Seconds to show the finished message', '0 = none', 'number')),
    @('Older versions',  @('RemoveOld', 'Remove older versions before installing', '', 'tick'), @('GoBack', 'Go back to this version if a newer one is installed', '', 'tick'), @('TrustOpenFolder', 'Run uninstallers that users can change (not safe)', '', 'tick'), @('FullMsiLog', 'Always write the full .msi log (only for testing)', '', 'tick'))
)
$Ed = $null    # what is in the editor, while it is open

function Add-Tab($Name, $Text, $Page) {
    $Tab = New-Object Windows.Controls.RadioButton
    $Tab.Content = $Text
    $Tab.Tag     = $Name
    $Tab.Style   = $UI.Window.FindResource('Tab')
    $Tab.Add_Checked({ foreach ($Key in @($Ed.Pages.Keys)) { $Ed.Pages[$Key].Visibility = if ($Key -eq $this.Tag) { 'Visible' } else { 'Collapsed' } } })
    $Page.Visibility = 'Collapsed'
    [void]$UI.Tabs.Children.Add($Tab)
    [void]$UI.Pages.Children.Add($Page)
    $Ed.Pages[$Name] = $Page
    $Ed.Tabs[$Name]  = $Tab
}

function New-Text($Text, $Size, $Colour, $Margin) {
    $New = New-Object Windows.Controls.TextBlock
    $New.Text = $Text; $New.FontSize = $Size; $New.Margin = $Margin; $New.TextWrapping = 'Wrap'
    $New.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $Colour)
    $New
}

function New-Editor {    # reads the script and fills the editor from it
    $Path = Join-Path $Folder $Pack.Script
    $Data = Read-Script $Path
    $script:Ed = @{ Path = $Path; Boxes = @{}; Pages = @{}; Tabs = @{}; Was = '' }
    $UI.Tabs.Children.Clear()
    $UI.Pages.Children.Clear()

    $List = New-Object Windows.Controls.StackPanel
    $List.Margin = '0,0,14,20'
    foreach ($Part in $EditFields) {
        $Some = @($Part | Select-Object -Skip 1 | Where-Object { $Data.ContainsKey($_[0]) })    # an older script may not have them all
        if (-not $Some) { continue }
        $Row = New-Object Windows.Controls.Grid
        foreach ($Wide in 200, 0) { $Col = New-Object Windows.Controls.ColumnDefinition; if ($Wide) { $Col.Width = New-Object Windows.GridLength $Wide }; [void]$Row.ColumnDefinitions.Add($Col) }
        $Name = New-Text $Part[0] 15 'TEXT' '0,0,16,0'
        $Name.FontWeight = 'SemiBold'
        [void]$Row.Children.Add($Name)
        $Grid = New-Object Windows.Controls.Primitives.UniformGrid
        $Grid.Columns = if ($Some[0][3] -eq 'tick') { 1 } else { 2 }
        $Grid.Margin  = '0,0,-22,0'
        [Windows.Controls.Grid]::SetColumn($Grid, 1)
        [void]$Row.Children.Add($Grid)
        foreach ($Field in $Some) {
            $Was  = $Data[$Field[0]]
            $Cell = New-Object Windows.Controls.StackPanel
            $Cell.Margin = '0,0,22,14'
            if ($Field[3] -eq 'tick') {
                $Box = New-Object Windows.Controls.CheckBox
                $Box.Content   = $Field[1]
                $Box.IsChecked = [bool]$Was
            }
            else {
                $Label = New-Text $Field[1] 13.5 'TEXT' '0'
                $Label.FontWeight = 'SemiBold'
                [void]$Cell.Children.Add($Label)
                [void]$Cell.Children.Add((New-Text $Field[2] 12 'MUTE' '0,0,0,5'))
                $Box = New-Object Windows.Controls.TextBox
                $Box.Text = switch ($Field[3]) { 'list' { $Was -join ', ' } 'minutes' { [Math]::Round($Was / 60, 1) } default { "$Was" } }
                [Windows.Automation.AutomationProperties]::SetName($Box, "$($Field[1]). $($Field[2])")
            }
            $Box.Tag = $Field[3]
            [void]$Cell.Children.Add($Box)
            $Hit = @($Rows | Where-Object { $_.State -in 'FAIL', 'WARN' -and $_.Text -match "\`$$($Field[0])(?!\w)" } | Sort-Object { $_.State -ne 'FAIL' })[0]    # what the check said about this box
            if ($Hit) {
                $Tone = if ($Hit.State -eq 'FAIL') { 'FT' } else { 'WT' }
                $Said = $Hit.Text -replace "^\`$$($Field[0]) "
                [void]$Cell.Children.Add((New-Text ($Said.Substring(0, 1).ToUpper() + $Said.Substring(1)) 12 $Tone '0,4,0,0'))
                if ($Field[3] -ne 'tick') { $Box.SetResourceReference([Windows.Controls.Control]::BorderBrushProperty, $Tone) }
            }
            [void]$Grid.Children.Add($Cell)
            $Ed.Boxes[$Field[0]] = $Box
        }
        $Line = New-Object Windows.Controls.Border
        $Line.Child   = $Row
        $Line.Padding = '0,18,0,6'
        if ($List.Children.Count) { $Line.BorderThickness = '0,1,0,0'; $Line.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty, 'LINE') }
        [void]$List.Children.Add($Line)
    }
    $Scroll = New-Object Windows.Controls.ScrollViewer
    $Scroll.VerticalScrollBarVisibility = 'Auto'
    $Scroll.Focusable = $false
    $Scroll.Content   = $List
    Add-Tab 'Settings' 'Settings' $Scroll

    # Extra steps: one tab for each point in the script
    foreach ($Slot in $Slots | Where-Object { $Data.ContainsKey($_) }) {
        $Box = New-Object Windows.Controls.TextBox
        $Box.AcceptsReturn = $Box.AcceptsTab = $true
        $Box.TextWrapping  = 'NoWrap'
        $Box.HorizontalScrollBarVisibility = $Box.VerticalScrollBarVisibility = 'Auto'
        $Box.VerticalContentAlignment = 'Top'
        $Box.FontFamily = 'Consolas'
        $Box.FontSize   = 13.5
        $Box.Margin     = '0,8,14,22'
        $Box.Text       = "$($Data[$Slot])"
        $Box.CaretIndex = $Box.Text.Length
        $Text = @{ BeforeInstall = 'Before install'; AfterInstall = 'After install'; BeforeUninstall = 'Before uninstall'; AfterUninstall = 'After uninstall' }[$Slot]
        [Windows.Automation.AutomationProperties]::SetName($Box, "Your own steps, $Text")
        Add-Tab $Slot $Text $Box
        $Ed.Boxes[$Slot] = $Box
    }
    $Ed.Tabs.Settings.IsChecked = $true
    $Ed.Was = Get-EditText
}

function Get-EditText { (@($Ed.Boxes.Keys | Sort-Object | ForEach-Object { $Box = $Ed.Boxes[$_]; "$_=$(if ($Box -is [Windows.Controls.CheckBox]) { $Box.IsChecked } else { $Box.Text })" }) -join "`n") }    # everything in it, to tell if something was changed

function Show-Field($Name) {    # puts the cursor in the box for this setting
    if (-not $Ed -or -not $Ed.Boxes[$Name]) { return }
    $Ed.Tabs.Settings.IsChecked = $true
    Wait-Window
    $Ed.Boxes[$Name].BringIntoView()
    [void]$Ed.Boxes[$Name].Focus()
}

function Add-EditStep($Job) {    # asks what the step needs and writes its lines into the right tab
    $File = $null
    $Ans  = @{}
    if ($Job.Name -eq 'Remove the desktop shortcut') { $Ans.Text = $Ed.Boxes.AppName.Text.Trim() }    # usually the same name
    if ($Job.Pick) { $File = Select-File $Job.Name $Job.Pick; if (-not $File) { return } }
    if ($Job.PickFolder) { $File = Select-Folder $Job.Name $Folder; if (-not $File) { return } }
    if (($Job.Name -like '*every user*' -or $Job.Name -eq 'Copy a config or licence file') -and [IO.File]::ReadAllText($Ed.Path) -notmatch 'function Copy-ToFolder') { throw 'This script was made by an older Studio and cannot do that. Use Update to a new version to move it to the latest script. Then add this step.' }
    if (-not $Ed.Boxes[$Job.Slot]) { throw 'This script was made by an older Studio and has no place for that step. Use Update to a new version to move it to the latest script.' }
    if ($Job.Ask -and -not (Show-Question $Job.Name $Job.Ask $Ans 'Add this step')) { return }
    $Lines = @(New-Step $Job $Ans $File) -join "`r`n"
    $Box   = $Ed.Boxes[$Job.Slot]
    $Box.Text = "$($Box.Text.TrimEnd())`r`n$Lines".Trim()
    $Ed.Tabs[$Job.Slot].IsChecked = $true
    [void]$Box.Focus()
    $Box.CaretIndex = $Box.Text.Length
    $Box.ScrollToEnd()
}
$StepMenu = New-Object Windows.Controls.ContextMenu
foreach ($Job in $Jobs) {
    $Item = New-Object Windows.Controls.MenuItem
    $Item.Header = $Job.Name
    $Item.Tag    = $Job
    $Item.Add_Click({ $script:Next = $this.Tag; Busy 'Adding the step...' { Add-EditStep $Next } })
    [void]$StepMenu.Items.Add($Item)
}

function Find-EditSwitch {    # says the silent switch, and opens the page to check it on
    $Exe = Join-Path (Join-Path $Folder 'Files') "$($Ed.Boxes.Installer.Text)".Trim()
    if ($Exe -notlike '*.exe' -or -not (Test-Path -LiteralPath $Exe)) { [void](Say 'This looks up the silent switch of an .exe installer in the Files folder.'); return }
    $Use = Open-SwitchPage $Exe $Ed.Boxes.AppName.Text
    if ($Use -and -not $Ed.Boxes.InstallArgs.Text.Trim()) { $Ed.Boxes.InstallArgs.Text = $Use }    # never over what they typed
    Show-Field 'InstallArgs'
}

function Save-Editor {    # returns true if it saved
    try {
        $New = @{}
        foreach ($Name in $Ed.Boxes.Keys) {
            $Box = $Ed.Boxes[$Name]
            if ($Name -in $Slots) { $New[$Name] = $Box.Text; continue }
            $New[$Name] = switch ($Box.Tag) {
                'tick'  { if ($Box.IsChecked) { '$true' } else { '$false' } }
                'list'  { $All = @($Box.Text -split ',' | ForEach-Object { $_.Trim() -replace '\.exe$' } | Where-Object { $_ }); if ($All) { ($All | ForEach-Object { Quote $_ }) -join ',' } else { "''" } }
                'text'  { Quote $Box.Text }
                'plain' { $Box.Text }
                default {
                    $Num = 0.0
                    if (-not [double]::TryParse($Box.Text.Trim(), [ref]$Num) -or $Num -lt 0) { throw 'Minutes, deferrals and seconds must be numbers, 0 or more.' }
                    if ($Num -gt 100000) { throw 'Minutes, deferrals and seconds must be smaller than that.' }
                    "$([int]($Num * $(if ($Box.Tag -eq 'minutes') { 60 } else { 1 })))"
                }
            }
        }
        $Try = @{ AppName = $Ed.Boxes.AppName.Text; Branch = "$($Ed.Boxes.Branch.Text)"; RemoveOld = $(if ($Ed.Boxes.RemoveOld.IsChecked) { 'Yes' } else { 'No' }); GoBack = $(if ($Ed.Boxes.GoBack.IsChecked) { 'Yes' } else { 'No' }) }
        if ($Ed.Boxes.GoBack.IsChecked -and -not $Ed.Boxes.Version.Text.Trim()) { throw 'To go back to a version, type which one in Version you are deploying.' }
        if ($Ed.Boxes.Version.Text.Trim()) { $Try.Version = $Ed.Boxes.Version.Text }
        Assert-Setting $Try
        Write-Script $Ed.Path $New
        Update-Detection $Ed.Boxes.AppName.Text.Trim() $Ed.Boxes.Version.Text.Trim() "$($Ed.Boxes.Branch.Text)".Trim() ([bool]$Ed.Boxes.GoBack.IsChecked)
        $true
    }
    catch { [void](Say "Not saved. $_" 'Warning'); $false }
}

function Close-Editor {    # before anything that would lose what was typed. False = they want to stay in the editor
    if ($Stop -ne 'Edit' -or -not $Ed -or (Get-EditText) -ceq $Ed.Was) { return $true }
    $Reply = Say "Save your changes to $($Pack.Script)?`n`nNo throws them away." 'Question' 'YesNoCancel'
    if ($Reply -eq 'Cancel' -or ($Reply -eq 'Yes' -and -not (Save-Editor))) { return $false }
    if ($Reply -eq 'Yes') { $script:Previous = @(Get-Problem); Update-Window } else { $script:Ed = $null; Show-View }
    $true
}

# ---- The Property table of an .msi, like Orca's, saved in an .mst ----
function Show-MsiEditor {
    $Msi  = $Pack.Installer.FullName
    $Set  = Read-Script (Join-Path $Folder $Pack.Script)    # as saved right now
    if (-not $Set.ContainsKey('Transform')) { throw 'This script was made by an older Studio and cannot use a transform. Use Update to a new version, and pick the same .msi to move it to the latest script.' }
    $Mst  = if ($Set.Transform) { Join-Path $Pack.Installer.DirectoryName $Set.Transform }
    if ($Mst -and -not (Test-Path -LiteralPath $Mst)) { throw "The transform $($Set.Transform) is not in the Files folder. Put it back, or clear the Transform box first." }
    $MsiTrouble.Clear()
    $Was  = Get-MsiProperty $Msi                                      # the vendor's own
    $Now  = if ($Mst) { Get-MsiProperty $Msi $Mst } else { $Was }     # with the transform it uses now
    if (-not $Now.Count) { throw "The properties of $($Pack.Installer.Name) could not be read. Check the file is complete, and that nothing else has it open." }
    $Desk = @(Get-MsiDesktop $Msi $Mst)
    $Off  = Get-MsiUpdate $Now
    $DirName = Get-MsiFolder $Msi $Now $Mst
    if ($MsiTrouble.Count) { throw "Part of this .msi could not be read: $(($MsiTrouble | Select-Object -Unique) -join ', '). Press Check package and try again." }

    $D    = New-Window $MsiXaml
    $Line = New-Names    # one for each property: its box, what it was, and the parts that show a change
    $D.Window.Height = [Math]::Min(720, [Windows.SystemParameters]::WorkArea.Height - 20)
    $D.Window.Width  = [Math]::Min(1120, [Windows.SystemParameters]::WorkArea.Width - 20)
    $D.Head.Text = "Properties of $($Pack.Installer.Name)"
    $D.Note.Text = "Like the Property table in Orca. $(if ($Mst) { "Shown with $($Set.Transform) on it. " })Changes are saved in an .mst, so the vendor's .msi is never touched."

    $Show = {    # which rows to show, and how many have changed
        $Word = $D.Find.Text.Trim()
        $Num  = 0
        foreach ($Name in $Line.Keys) {
            $One  = $Line[$Name]
            $Text = $One.Box.Text
            $New  = $Text -cne $One.Start
            $Not  = $Text -cne $One.Vendor    # not what the vendor ships
            if ($New) { $Num++ }
            $One.Box.SetResourceReference([Windows.Controls.Control]::BorderBrushProperty, $(if ($Not) { 'HOT' } else { 'BAR' }))
            $One.Old.Text = if (-not $Not) { '' } elseif (-not $One.In) { 'Not in it' } else { $One.Vendor }
            $One.Undo.Visibility = if ($Not -and -not $One.Lock) { 'Visible' } else { 'Hidden' }
            $Hit = if ($Word) { $Name -like "*$([Management.Automation.WildcardPattern]::Escape($Word))*" -or $Text -like "*$([Management.Automation.WildcardPattern]::Escape($Word))*" } else { $D.All.IsChecked -or $Not -or $New -or $Name -cmatch '^[A-Z][A-Z0-9_.]*$' }
            $One.Row.Visibility = if ($Hit) { 'Visible' } else { 'Collapsed' }
        }
        if ($Desk.Count -and $D.Desk.IsEnabled -and $D.Desk.IsChecked) { $Num++ }
        $D.Total.Text    = if ($Num) { Get-Many $Num 'change to save' 'changes to save' } else { 'Nothing changed yet' }
        $D.Ok.IsEnabled = [bool]$Num
    }

    $Put = {    # adds one row
        param($Name, $Start, $Vendor, $In)
        $Lock = $Name -in $MsiLocked
        $Row  = New-Object Windows.Controls.Grid
        $Row.Margin = '0,0,0,6'
        foreach ($Wide in 210, 0, 170) { $Col = New-Object Windows.Controls.ColumnDefinition; if ($Wide) { $Col.Width = New-Object Windows.GridLength $Wide }; [void]$Row.ColumnDefinitions.Add($Col) }
        $Label = New-Text $Name 13 $(if ($Lock) { 'MUTE' } else { 'TEXT' }) '0,0,10,0'
        $Label.TextWrapping = 'NoWrap'; $Label.TextTrimming = 'CharacterEllipsis'; $Label.VerticalAlignment = 'Center'; $Label.ToolTip = $Name
        $Box = New-Object Windows.Controls.TextBox
        $Box.Text = "$Start"
        [Windows.Controls.Grid]::SetColumn($Box, 1)
        [Windows.Automation.AutomationProperties]::SetName($Box, "Value of $Name")
        if ($Lock) { $Box.IsReadOnly = $true; $Box.Opacity = 0.55; $Box.ToolTip = 'Locked, because it says which app this is. Changing it would break detection, updates or the uninstall.' }
        $Side = New-Object Windows.Controls.DockPanel
        $Side.Margin = '14,0,0,0'
        [Windows.Controls.Grid]::SetColumn($Side, 2)
        $Undo = New-Object Windows.Controls.Button
        $Undo.Style   = $D.Window.FindResource('Icon')
        $Undo.Content = [string][char]0xE7A7
        $Undo.ToolTip = 'Put back what the vendor has'
        $Undo.Tag     = $Name
        $Undo.VerticalAlignment = 'Center'
        [Windows.Automation.AutomationProperties]::SetName($Undo, "Put $Name back")
        [Windows.Controls.DockPanel]::SetDock($Undo, 'Right')
        $Undo.Add_Click({ $One = $Line[$this.Tag]; $One.Box.Text = $One.Vendor; [void]$One.Box.Focus() })
        $Old = New-Text '' 12 'MUTE' '0'
        $Old.TextWrapping = 'NoWrap'; $Old.TextTrimming = 'CharacterEllipsis'; $Old.VerticalAlignment = 'Center'
        [void]$Side.Children.Add($Undo); [void]$Side.Children.Add($Old)
        [void]$Row.Children.Add($Label); [void]$Row.Children.Add($Box); [void]$Row.Children.Add($Side)
        $Line[$Name] = @{ Row = $Row; Box = $Box; Old = $Old; Undo = $Undo; Lock = $Lock; In = $In; Start = $Box.Text; Vendor = "$Vendor" }
        $Box.Add_TextChanged({ & $Show })
        $Row
    }
    foreach ($Name in @($Now.Keys) + @($Was.Keys | Where-Object { -not $Now.ContainsKey($_) }) | Sort-Object) { [void]$D.List.Children.Add((& $Put $Name $Now[$Name] $Was[$Name] $Was.ContainsKey($Name))) }
    $AddRow = { param($Name) $New = & $Put $Name '' "$($Was[$Name])" $Was.ContainsKey($Name); $D.List.Children.Insert(0, $New) }    # a new one goes at the top, where it can be seen

    # The tick boxes
    $D.Desk.Content = 'Leave out the desktop shortcut'
    $Gone = -not $Desk.Count -and $Mst -and @(Get-MsiDesktop $Msi).Count
    $D.Desk.IsEnabled = [bool]$Desk.Count
    $D.Desk.IsChecked = [bool]$Gone
    $D.DeskNote.Text  = if ($Gone) { "$($Set.Transform) already leaves it out" } elseif ($Desk.Count) { "$(Get-Many $Desk.Count 'shortcut' 'shortcuts') on the desktop. The Start menu is not changed" } else { 'This .msi puts none on the desktop. If the app makes one itself, use Edit script > Add a common step' }
    $D.Auto.Content = 'Turn off auto-update'
    $D.Auto.IsEnabled = [bool]$Off.Count
    $D.Auto.IsChecked = [bool]$Off.Count -and -not @($Off.Keys | Where-Object { "$($Now[$_])" -ne $Off[$_] }).Count
    $D.AutoNote.Text  = if ($Off.Count) { "Sets $((@($Off.Keys | Sort-Object) | ForEach-Object { "$_ to $($Off[$_])" }) -join ', '). Check with the vendor that this is the right value" } else { 'No auto-update setting was found in this .msi. If it uses a scheduled task, use Edit script > Add a common step' }
    $D.Auto.Add_Click({
        foreach ($Name in $Off.Keys) {
            if (-not $Line[$Name]) { & $AddRow $Name }
            $Line[$Name].Box.Text = if ($D.Auto.IsChecked) { $Off[$Name] } else { $Line[$Name].Vendor }
        }
        & $Show
    })
    $D.Dir.Content = 'Install to this folder'
    $D.Dir.IsEnabled = [bool]$DirName
    $D.DirNote.Text  = if ($DirName) { "Sets $DirName. Some installers ignore it, so test it in Sandbox" } else { 'No setting for the install folder was found in this .msi' }
    if ($DirName) {
        $D.DirText.Text = "$($Now[$DirName])"
        $D.Dir.IsChecked = $D.DirText.IsEnabled = [bool]"$($Now[$DirName])"
    }
    [Windows.Automation.AutomationProperties]::SetName($D.DirText, 'Install folder')
    $SetDir = { if (-not $Line[$DirName]) { & $AddRow $DirName }; $Line[$DirName].Box.Text = if ($D.Dir.IsChecked) { $D.DirText.Text.Trim() } else { $Line[$DirName].Vendor } }
    $D.Dir.Add_Click({ $D.DirText.IsEnabled = [bool]$D.Dir.IsChecked; & $SetDir; & $Show; if ($D.Dir.IsChecked) { [void]$D.DirText.Focus() } })
    $D.DirText.Add_TextChanged({ & $SetDir; & $Show })

    [Windows.Automation.AutomationProperties]::SetName($D.Find, 'Find a property')
    [Windows.Automation.AutomationProperties]::SetName($D.NewName, 'Name of a new property')
    [Windows.Automation.AutomationProperties]::SetName($D.NewValue, 'Value of a new property')
    $D.Desk.Add_Click({ & $Show })
    $D.All.Add_Click({ & $Show })
    $D.Find.Add_TextChanged({ & $Show })
    $D.Add.Add_Click({
        $Name = $D.NewName.Text.Trim()
        if ($Name -cnotmatch '^[A-Za-z_][A-Za-z0-9_.]{0,71}$') { [void](Say 'Give the property a name with letters, numbers, _ and dots, starting with a letter. Such as ALLUSERS.' 'Warning'); return }
        if ($Name -in $MsiLocked) { [void](Say "$Name is locked, because it says which app this is." 'Warning'); return }
        if (-not $D.NewValue.Text) { [void](Say "Give $Name a value." 'Warning'); return }
        if (-not $Line[$Name]) { & $AddRow $Name }
        $Line[$Name].Box.Text = $D.NewValue.Text
        $D.NewName.Text = $D.NewValue.Text = ''
        & $Show
        $Line[$Name].Row.BringIntoView()
    })
    $D.Ok.Add_Click({
        if ($DirName -and $D.Dir.IsChecked -and $D.DirText.Text.Trim() -notmatch '^[A-Za-z]:\\[^*?"<>|/:\[\]%]+$') { [void](Say 'Give the full path of the install folder, such as C:\Program Files\App, or untick it.' 'Warning'); return }
        $D.Window.DialogResult = $true
    })
    & $Show
    $D.Window.Add_Loaded({ [void]$D.Find.Focus() })
    $D.Window.Add_Closing({ if (-not $D.Window.DialogResult -and $D.Ok.IsEnabled -and (Say 'Close without saving your changes?' 'Question' 'YesNo' 'No') -ne 'Yes') { $_.Cancel = $true } })
    if (-not (Show-Dialog $D.Window)) { return }

    $Change = New-Names
    foreach ($Name in $Line.Keys) { if ($Line[$Name].Box.Text -cne $Line[$Name].Start) { $Change[$Name] = $Line[$Name].Box.Text } }
    $Drop = if ($D.Desk.IsEnabled -and $D.Desk.IsChecked) { $Desk }
    $Made = Save-MsiChange $Change $Drop
    Update-Window
    $Sets = @($Change.Keys | Where-Object { $Change[$_] } | Sort-Object)
    $Outs = @($Change.Keys | Where-Object { -not $Change[$_] } | Sort-Object)
    [void](Say "Made $Made in the Files folder and set the script to apply it.`n$(if ($Sets) { "`nSet: $($Sets -join ', ')" })$(if ($Outs) { "`nTaken out: $($Outs -join ', ')" })$(if ($Drop) { "`nLeft out: the desktop shortcut" })$(if ($Mst) { "`nKept: everything else in $($Set.Transform)" })`n`nTest it in Sandbox before you deploy.")
}

# ---- More: words, what it needs (Pack, Installer or nothing), what it does, and its group in the menu ----
$MoreItems = @(
    @('Update to a new version...', 'Installer', { $Path = Select-Installer "Pick the new installer for $($Pack.App)"; if ($Path) { Open-Made (Show-NewPackage $Path $true) } }, ''),
    @('Make a removal package...', '', {
        $Set = @{ AppName = "$($Pack.App)"; Branch = "$($Pack.Set.Branch)"; UninstallArgs = "$($Pack.Set.UninstallArgs)"; CloseApps = ($Pack.Set.CloseApps -join ', '); Developer = Get-Developer }
        $Fields = @('AppName', 'App to remove, as shown in Add or Remove Programs'), @('Branch', 'Keep to one release line, such as 8.0 x64, for .NET, Python or Java (blank = every version)'), @('UninstallArgs', 'Silent switch to uninstall an .exe version. Only the silent part, such as /S'), @('CloseApps', 'Process to close, such as vlc (commas for more than one)'), @('Developer', 'Developer, for the script header (remembered for next time)')
        if (-not (Show-Question 'Removal package' $Fields $Set 'Choose where to save' -Installed)) { return }
        Save-Developer $Set.Developer
        $In = Select-Folder 'Pick where to put the removal package' $Folder
        if ($In) {
            $New = New-RemovalPackage $Set $In
            if ($Pack.Remove) { Copy-Custom $New }    # the same package made again, so keep what you changed
            Open-Made $New
        }
    }, ''),
    @('Remember this app', 'Installer', {
        $Now = Read-Script (Join-Path $Folder $Pack.Script)    # as saved right now
        $Row = New-MyApp $Pack.Installer $Now "$((Get-RecipeAnswer).Vendor)"
        foreach ($Name in 'InstallArgs', 'UninstallArgs') { if ((Hide-Secret $Row.$Name) -ne $Row.$Name) { $Row.$Name = ''; $Left = $true } }
        if ($Left) { [void](Say 'One of the switches looks like it holds a password or licence key, so that box is left out of what Studio remembers. You will need to type it each time.' 'Warning') }
        elseif ((Hide-Value $Row.InstallArgs) -ne $Row.InstallArgs -and (Say "Studio will keep this switch in a plain text file:`n`n$($Row.InstallArgs)`n`nIs it free of passwords and keys?`n`nNo remembers the app without it." 'Question' 'YesNo') -ne 'Yes') { $Row.InstallArgs = '' }
        Save-MyApp $Row
        [void](Say "Remembered $($Row.AppName).`n`nThe next time you package $($Row.Pattern.Replace('``', ''))$(if ($Row.Product) { " from $($Row.Product)" }), Studio fills in the name, vendor, switches and apps to close.`n`nIt is kept in My apps.csv, in Studio's Template folder. Copy that file into the next version of Studio, or give it to your team.")
    }, ''),
    @('Edit MSI properties...', 'Msi', { Show-MsiEditor }, 'Transforms'),
    @('Add a transform (.mst)...', 'Msi', {
        $File = Join-Path $Folder $Pack.Script
        if (-not (Read-Script $File).ContainsKey('Transform')) { throw 'This script was made by an older Studio and cannot use a transform. Use Update to a new version, and pick the same .msi to move it to the latest script.' }
        $From = Select-File "Pick the transform for $($Pack.Installer.Name)" 'Transforms (*.mst)|*.mst'
        if (-not $From) { return }
        $To = Join-Path $Pack.Installer.DirectoryName (Split-Path $From -Leaf)
        if ($From -ne $To) { Copy-Item -LiteralPath $From $To -Force }
        Write-Script $File @{ Transform = Quote (Split-Path $To -Leaf) }
        Update-Window
    }, 'Transforms'),
    @('Make a transform from the settings', 'Settings', {
        $Was    = "$((Read-Script (Join-Path $Folder $Pack.Script)).InstallArgs)"
        $Old    = $Pack.Set.Transform
        $Change = @{}
        foreach ($Pair in [regex]::Matches($Was, $MsiPair)) { $Change[$Pair.Groups[1].Value] = $Pair.Groups[2].Value.Trim('"') }
        $Name   = Save-MsiChange $Change    # Busy shows what went wrong, if anything
        Update-Window
        [void](Say "Made $Name in the Files folder and set the script to apply it.`n`nIt holds: $Was$(if ($Old) { "`nand everything that was in $Old" })`n`nThose settings were taken out of the install box, because the transform now carries them.")
    }, 'Transforms'),
    @('Make old version remediation...', '', {
        $Set = @{ AppName = "$($Pack.App)"; Version = "$($Pack.Version)"; Branch = "$($Pack.Set.Branch)"; UninstallArgs = "$($Pack.Set.UninstallArgs)"; CloseApps = ($Pack.Set.CloseApps -join ', '); NeedNew = 'Yes'; ReportOnly = 'Yes'; Developer = Get-Developer }
        $Fields = @('AppName', 'App name, as shown in Add or Remove Programs'), @('Version', 'Remove anything older than this version'), @('Branch', 'Keep to one release line, such as 8.0 x64, for .NET, Python or Java (blank = every version)'), @('UninstallArgs', 'Silent switch to uninstall an .exe version'),
                  @('CloseApps', 'Wait while this is open, such as vlc (commas for more than one)'), @('NeedNew', 'Only on PCs that already have the new version (Yes or No)'),
                  @('ReportOnly', 'Report only to start with, change nothing (Yes or No)'), @('Developer', 'Developer, for the script header (remembered for next time)')
        if (-not (Show-Question 'Remove old versions with Intune Remediations' $Fields $Set 'Make the scripts' -Installed)) { return }
        Save-Developer $Set.Developer
        $To = if ($Pack) { Join-Path (Get-RemediationFolder) 'Old versions' } else { $In = Select-Folder 'Pick where to put the scripts' $Folder; if (-not $In) { return }; Join-Path $In "Remediation $($Set.AppName -replace '[\\/:*?"<>|]')" }
        $Dir = New-OldRemoval $Set $To
        Start-Process explorer.exe "`"$Dir`""
        [void](Say "Made Detect.ps1, Remediate.ps1 and How to use in Intune.txt.`n`n$(if ($Set.ReportOnly -like 'n*') { 'It WILL remove old versions as soon as you assign it. Start with a pilot group.' } else { 'It starts in report only, so it changes nothing until you say so. The text file has the steps.' })")
    }, 'Remediations'),
    @('Make per-user removal scripts', 'Pack', { $Dir = New-UserRemoval; Start-Process explorer.exe "`"$Dir`""; [void](Say "Made Detect.ps1 and Remediate.ps1 for copies of $($Pack.App) that users installed for themselves.`n`nIn Intune, add them under Remediations and turn on 'Run this script using the logged-on credentials'.") }, 'Remediations'),
    @('Test an upgrade in Sandbox...', 'Pack', { Start-Sandbox -Upgrade }, 'More tools'),
    @('Make Install and Uninstall files', 'Pack', { $Made = @(New-RunFile $Folder); Start-Process explorer.exe "/select,`"$($Made[0])`""; [void](Say "Made $(($Made | Split-Path -Leaf) -join ' and ').`n`nDouble-click one to run the script on this PC. It really installs or removes $($Pack.App).") }, 'More tools'),
    @('Extract the installer...', 'Installer', {
        $Exe = $Pack.Installer.FullName
        if (Get-SelfExtractor $Exe) { [void](Show-Extract $Exe) } else { [void](Say "$($Pack.Installer.Name) is not a self-extracting archive that Studio knows (7-Zip, WinRAR, WinZip or cabinet), so there is nothing to extract.") }
    }, 'More tools'),
    @('Check a folder of packages...', '', { $Pick = Select-Folder 'Pick the folder that holds your packages' $Folder; if ($Pick) { Open-Whole $Pick } }, 'More tools'),
    @('Save this report...', 'Folder', {
        $To = Select-File '' 'Web page (*.html)|*.html' "$(if ($Pack) { Get-PackageName } else { 'Folder' }) check $(Get-Date -Format 'yyyy-MM-dd').html"
        if ($To) { Set-Content -LiteralPath $To $Html -Encoding UTF8; Start-Process $To }
    }, 'More tools'),
    @('Open the package folder', 'Pack', { Start-Process explorer.exe "`"$Folder`"" }, 'More tools'),
    @('Help', '', { Open-Help }, 'Help'),
    @('About', '', { Show-About }, 'Help')
)

function Open-Help {    # the help page that comes with Studio. It needs no internet
    $Page = Join-Path $PSScriptRoot 'Help.html'
    if (Test-Path -LiteralPath $Page) { Start-Process $Page } else { [void](Say "Help.html is missing from Studio's Template folder. The same help is at https://merodeploystudio.com/guide" 'Warning') }
}

$AboutXaml = @'
<Window %HEAD% Title="About MERO Deploy Studio" Width="430" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner">
<Window.Resources>%RES%</Window.Resources>
<DockPanel>
 <Border DockPanel.Dock="Bottom" Background="{DynamicResource CARD}" BorderBrush="{DynamicResource LINE}" BorderThickness="0,1,0,0" Padding="22,14,22,14"><DockPanel>
  <Button x:Name="Ok" DockPanel.Dock="Right" Style="{StaticResource Main}" Content="OK" MinWidth="96" IsDefault="True" IsCancel="True"/>
  <StackPanel Orientation="Horizontal"><Button x:Name="Site" Style="{StaticResource Line}" Content="merodeploystudio.com"/><Button x:Name="Help" Style="{StaticResource Line}" Content="Help" Margin="8,0,0,0"/></StackPanel></DockPanel></Border>
 <StackPanel Margin="26,24,26,24">
  <StackPanel Orientation="Horizontal"><Image x:Name="Icon" Width="48" Height="48" Margin="0,0,14,0"/><StackPanel VerticalAlignment="Center"><TextBlock Text="MERO Deploy Studio" FontSize="20" FontWeight="SemiBold"/><TextBlock x:Name="Version" Foreground="{DynamicResource MUTE}"/></StackPanel></StackPanel>
  <TextBlock Text="Builds, checks, tests and wraps apps for Microsoft Intune." TextWrapping="Wrap" Margin="0,18,0,0"/>
  <TextBlock Text="Made by Beardy Ranks and Blessed Billionaire." TextWrapping="Wrap" Margin="0,10,0,0"/>
  <TextBlock Text="Free software, under the MIT licence." Foreground="{DynamicResource MUTE}" TextWrapping="Wrap" Margin="0,2,0,0"/>
 </StackPanel>
</DockPanel></Window>
'@

function Show-About {
    $D    = New-Window $AboutXaml
    $Top  = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'MERO-Deploy-Studio.ps1') -TotalCount 60) -join "`n"
    $Date = if ($Top -match '(?m)^\s+Date:\s+(\S+)') { $Matches[1] }
    $D.Version.Text = "Version $($About -replace '^Studio ')$(if ($Date) { ", $Date" })"
    if (Test-Path -LiteralPath $IconFile) { try { $D.Icon.Source = [Windows.Media.Imaging.BitmapFrame]::Create([Uri]$IconFile) } catch { } }
    $D.Site.Add_Click({ Start-Process 'https://merodeploystudio.com' })
    $D.Help.Add_Click({ Open-Help })
    $D.Ok.Add_Click({ $D.Window.DialogResult = $true })
    [void](Show-Dialog $D.Window)
}

function Get-TransformNote {    # why there is no transform to make, or nothing if there is one
    if ($Pack.Installer.Extension -ne '.msi') { return 'only for an .msi' }
    $Now = try { Read-Script (Join-Path $Folder $Pack.Script) } catch { $Pack.Set }    # as saved right now
    if ($Now.InstallArgs -cmatch '(?<!\w)[A-Z][A-Z0-9_]*=') { return }
    if ($Now.Transform) { "already using $($Now.Transform)" } else { 'not needed, no settings in the install box' }
}

function Test-Need($Kind) {    # can this be used right now?
    switch ($Kind) { 'Pack' { [bool]$Pack } 'Installer' { [bool]$Pack.Installer } 'Msi' { $Pack.Installer.Extension -eq '.msi' } 'Settings' { [bool]$Pack -and -not (Get-TransformNote) } 'Folder' { [bool]$Folder } default { $true } }
}

function Open-Whole($Path) {
    if (-not (Find-Package $Path)) { throw 'There are no MERO Deploy packages in that folder.' }
    $script:Whole  = $Path
    $script:Folder = $Path
    $script:Pack   = $null
    Update-Window
}

# ---- What the middle of the window shows ----
function X($Text) {    # text made safe to put inside XAML
    $Safe = [Security.SecurityElement]::Escape(("$Text" -replace '[^\u0009\u000A\u000D\u0020-\uFFFD]')) -replace '\r?\n', '&#10;'
    if ($Safe -like '{*') { "{}$Safe" } else { $Safe }
}

function Get-MarkXaml($State) {    # the round tick, triangle or cross beside a line
    if ($State -eq 'WARN') { return "<Grid Width='18' Height='17' VerticalAlignment='Top' HorizontalAlignment='Left' Margin='0,1,0,0'><Path Data='M9,2 L16.4,15 L1.6,15 Z' Fill='{DynamicResource WT}' Stroke='{DynamicResource WT}' StrokeThickness='2.4' StrokeLineJoin='Round'/><TextBlock Text='!' FontSize='11' FontWeight='Bold' Foreground='{DynamicResource CARD}' HorizontalAlignment='Center' VerticalAlignment='Bottom' Margin='0,0,0,0.5'/></Grid>" }
    if ($State -eq 'INFO') { return "<TextBlock FontFamily='Segoe MDL2 Assets' Text='&#xE946;' FontSize='15' Foreground='{DynamicResource MUTE}' VerticalAlignment='Top' HorizontalAlignment='Left' Margin='1,2,0,0'/>" }
    $Mark = @{ PASS = 'E73E', 'OKT'; FAIL = 'E711', 'FT' }[$State]
    "<Border Width='17' Height='17' CornerRadius='8.5' Background='{DynamicResource $($Mark[1])}' VerticalAlignment='Top' HorizontalAlignment='Left' Margin='0,1,0,0'><TextBlock FontFamily='Segoe MDL2 Assets' Text='&#x$($Mark[0]);' FontSize='9' FontWeight='Bold' Foreground='{DynamicResource CARD}' HorizontalAlignment='Center' VerticalAlignment='Center'/></Border>"
}

function Get-ButtonXaml($Do, $Text, $Icon, $Style = 'Small', [bool]$Can = $true) { "<Button Style='{DynamicResource $Style}' Uid='$Do' Content='$(X $Text)'$(if ($Icon) { " Tag='&#x$Icon;'" }) IsEnabled='$Can' HorizontalAlignment='Left' Margin='0,11,8,2'/>" }

function Get-RowXaml($State, $Text, $Fix, $Buttons, $Link, [switch]$First) {    # one line of a card: a mark, the words, how to fix it, and what to press
    $Words = if ($Link) { "<Button Style='{DynamicResource Link}' Uid='$Link' FontSize='14.5' FontWeight='SemiBold' Foreground='{DynamicResource TEXT}' Content='$(X $Text)'/>" }
             else       { "<TextBox Style='{DynamicResource Read}' Text='$(X $Text)' FontSize='14.5' FontWeight='SemiBold'/>" }
    $How   = foreach ($One in @($Fix) | Where-Object { $_ }) { "<TextBox Style='{DynamicResource Read}' Text='$(X $One)' Foreground='{DynamicResource MUTE}' Margin='0,3,0,0'/>" }
    $Icon  = if ($State -match '^[0-9A-F]{4}$') { "<TextBlock FontFamily='Segoe MDL2 Assets' Text='&#x$State;' FontSize='16' Foreground='{DynamicResource MUTE}' VerticalAlignment='Top' Margin='0,2,0,0'/>" } else { Get-MarkXaml $State }
    "<Border BorderBrush='{DynamicResource LINE}' BorderThickness='0,$([int](-not $First)),0,0' Padding='20,16,20,16'><Grid><Grid.ColumnDefinitions><ColumnDefinition Width='36'/><ColumnDefinition/></Grid.ColumnDefinitions>$Icon" +
    "<StackPanel Grid.Column='1'>$Words$($How -join '')$(if ($Buttons) { "<WrapPanel>$($Buttons -join '')</WrapPanel>" })</StackPanel></Grid></Border>"
}

function Get-CardXaml($Lines) { "<Border Background='{DynamicResource CARD}' BorderBrush='{DynamicResource LINE}' BorderThickness='1' CornerRadius='8' Margin='0,18,0,0'><StackPanel>$($Lines -join '')</StackPanel></Border>" }
function Get-HeadXaml($Title, $Text) { "<TextBlock Text='$(X $Title)' FontSize='25' FontWeight='SemiBold' TextWrapping='Wrap'/><TextBlock Text='$(X $Text)' Foreground='{DynamicResource MUTE}' TextWrapping='Wrap' Margin='0,3,0,0'/>" }
function Get-PairXaml($Left, $Right) { "<Grid><Grid.ColumnDefinitions><ColumnDefinition Width='1.55*'/><ColumnDefinition Width='44'/><ColumnDefinition/></Grid.ColumnDefinitions><StackPanel>$Left</StackPanel><StackPanel Grid.Column='2'>$Right</StackPanel></Grid>" }

function Get-ListXaml($Title, $Some, $Margin) {    # a heading and plain lines under it
    $Num = 0
    "<TextBlock Text='$(X $Title)' FontSize='15' FontWeight='SemiBold' Margin='$Margin'/>" + (@(foreach ($Row in $Some) {
        "<Border BorderBrush='{DynamicResource LINE}' BorderThickness='0,$([int]($Num -gt 0)),0,0' Padding='0,8,0,8'><Grid><Grid.ColumnDefinitions><ColumnDefinition Width='30'/><ColumnDefinition/></Grid.ColumnDefinitions>$(Get-MarkXaml $Row.State)<StackPanel Grid.Column='1'><TextBox Style='{DynamicResource Read}' Text='$(X $Row.Text)'/>$(foreach ($One in @($Row.Fix) | Where-Object { $_ }) { "<TextBox Style='{DynamicResource Read}' Text='$(X $One)' Foreground='{DynamicResource MUTE}' FontSize='12.5'/>" })</StackPanel></Grid></Border>"
        $Num++
    }) -join '')
}

function ConvertTo-Panel($Xaml, $Margin) { [Windows.Markup.XamlReader]::Parse("<StackPanel xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' Margin='$Margin'>$Xaml</StackPanel>") }

function Get-Many($Num, $One, $Many) { "$Num $(if ($Num -eq 1) { $One } else { $Many })" }

function Get-CheckXaml($N) {    # the checks of one package, what to look at first on the left
    $Next = if     ($N.FAIL) { 'Fix what is marked below, then check again.' }
            elseif ($N.WARN) { "Look at $(if ($N.WARN -eq 1) { 'the thing' } else { "the $($N.WARN) things" }) below, then test in Sandbox." }
            else             { 'Test it in Sandbox, then wrap it.' }
    $Top  = @($Rows | Where-Object { $_.State -eq 'FAIL' }) + @($Rows | Where-Object { $_.State -eq 'WARN' })
    $Left = Get-HeadXaml $Verdict "$Next Nothing has been installed on this PC."
    if ($Top) {
        $Hash = @($Rows | Where-Object { $_.Text -match '^SHA-256 [0-9a-f]{64}' }).Count
        $Left += Get-CardXaml $(foreach ($Row in $Top) {
            $Name = if ($Pack) { [regex]::Matches($Row.Text, '\$([A-Za-z]\w*)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -First 1 }    # it names a setting, so the editor is where to change it
            $Press = @($(if ($Name) { Get-ButtonXaml "edit:$Name" 'Fix in editor' 'E70F' }), $(if ($Hash -and $Row.Fix -like '*SHA-256 below*') { Get-ButtonXaml 'sha' 'Copy SHA-256' 'E8C8' })) | Where-Object { $_ }
            Get-RowXaml $Row.State $Row.Text $Row.Fix $Press -First:($Row -eq $Top[0])
        })
    }
    $Info = @($Rows | Where-Object { $_.State -eq 'INFO' })
    if ($Info) { $Left += Get-ListXaml 'Good to know' $Info '0,26,0,4' }
    if (-not $N.PASS) { return $Left }
    Get-PairXaml $Left (Get-ListXaml "$(Get-Many $N.PASS 'check' 'checks') passed" @($Rows | Where-Object { $_.State -eq 'PASS' }) '0,7,0,4')
}

function Get-StopText { if ($Fails) { "$(Get-Many $Fails 'thing needs' 'things need') fixing first. Look at Check package." } }

function Get-TestXaml {
    $App = "$("$($Pack.App)".TrimEnd(' -')) $($Pack.Version)".Trim()
    $Can = -not $Fails
    if ($Pack.Remove) {
        (Get-HeadXaml 'Test in Sandbox' "Puts $App on and takes it off again, in a throwaway copy of Windows. Your PC is not touched.") +
        (Get-CardXaml @((Get-RowXaml 'E768' 'Install the app, then remove it' "Pick an installer for the app. The Sandbox puts it on, then runs your removal package. The results show in the Sandbox window." (Get-ButtonXaml 'upgrade' 'Pick an installer' '' 'Main' $Can) -First)))
    }
    else {
        (Get-HeadXaml 'Test in Sandbox' "Installs and uninstalls $App in a throwaway copy of Windows. Your PC is not touched.") +
        (Get-CardXaml @(
            (Get-RowXaml 'E768' 'Install, check, uninstall, check' 'Uses the same detection script as Intune. The results show in the Sandbox window.' (Get-ButtonXaml 'test' 'Start the test' '' 'Main' $Can) -First),
            (Get-RowXaml 'E72C' 'Test an upgrade' 'Puts an older version on first, then your package over it.' (Get-ButtonXaml 'upgrade' 'Pick an older installer' '' 'Line' $Can))))
    }
    "<TextBlock Text='It does not test the warning window, deferrals or running as System, so check those on a pilot PC.' Foreground='{DynamicResource MUTE}' TextWrapping='Wrap' Margin='0,18,0,0'/>"
}

function Get-WrapXaml {
    $Made = if (-not $Wrapped) { 'The file you upload to Intune.' } elseif ($Wrapped.Old) { "Made $($Wrapped.When), but the package has changed since. Wrap it again." } else { "Made $($Wrapped.When). This is the file you upload to Intune." }
    $Mark = if (-not $Wrapped) { 'E7B8' } elseif ($Wrapped.Old) { 'WARN' } else { 'PASS' }
    (Get-HeadXaml 'Wrap for Intune' "Makes the file to upload with Microsoft's own tool, and two notes to go with it. Your package is not changed.") +
    (Get-CardXaml @(
        (Get-RowXaml $Mark "$(Get-PackageName).intunewin" $Made -First),
        (Get-RowXaml 'E8A5' 'Check report.html' 'What was checked, and what was found.'),
        (Get-RowXaml 'E8A5' 'Intune details.txt' 'The settings to type into Intune.'))) +
    "<TextBlock Text='$(X "They go in $(Get-OutputFolder)")' Foreground='{DynamicResource MUTE}' TextWrapping='Wrap' Margin='0,18,0,0'/>"
}

function Get-IntuneXaml {    # the settings to type into Intune, each with a copy button
    $Num = 0
    (Get-HeadXaml 'Add to Intune' 'Add a Windows app (Win32) and upload the .intunewin file, then copy these into it.') + "<Border BorderBrush='{DynamicResource LINE}' BorderThickness='0,0,0,1' Margin='0,18,0,0'><StackPanel>" + (@(foreach ($Item in $Intune) {
        "<Border BorderBrush='{DynamicResource LINE}' BorderThickness='0,1,0,0' Padding='0,10,0,10' MinHeight='46'><Grid><Grid.ColumnDefinitions><ColumnDefinition Width='190'/><ColumnDefinition/><ColumnDefinition Width='Auto'/></Grid.ColumnDefinitions><TextBlock Text='$(X $Item.Name)' FontWeight='SemiBold' VerticalAlignment='Center'/>" +
        "<TextBox Grid.Column='1' Style='{DynamicResource Read}' Text='$(X $Item.Value)' VerticalAlignment='Center'$(if ($Item.Name -like '*command') { " FontFamily='Consolas' FontSize='13'" })/><Button Grid.Column='2' Style='{DynamicResource Icon}' Uid='copy:$Num' Content='&#xE8C8;' ToolTip='Copy' AutomationProperties.Name='$(X "Copy $($Item.Name)")' VerticalAlignment='Center' Margin='14,0,0,0'/></Grid></Border>"
        $Num++
    }) -join '') + '</StackPanel></Border>'
}

function Get-WholeXaml {    # every package in a folder, the ones to fix first
    $Out = Get-HeadXaml $Verdict 'Studio checked every package in this folder. Nothing has been installed. Press a name to open that package.'
    foreach ($Part in @('Fix these', 'FAIL', { $_.Fails }), @('Look at these', 'WARN', { -not $_.Fails -and $_.Warns }), @('Ready to wrap', 'PASS', { -not $_.Fails -and -not $_.Warns })) {
        $Some = @($Found | Where-Object $Part[2])
        if (-not $Some) { continue }
        $Out += "<TextBlock Text='$($Part[0]) ($($Some.Count))' FontSize='15' FontWeight='SemiBold' Margin='0,24,0,-8'/>" + (Get-CardXaml $(foreach ($One in $Some) {
            $Why = @($(if ($One.First) { "$($One.First)$(if ($One.Fails + $One.Warns -gt 1) { " (and $($One.Fails + $One.Warns - 1) more)" })" }),
                     $(if ($One.Old) { 'Made with an older script. It lacks the latest safety fixes. Use Update to a new version before you use it again.' }))
            Get-RowXaml $Part[1] $One.Name $Why -Link "pack:$([array]::IndexOf($Found, $One))" -First:($One -eq $Some[0])
        }))
    }
    $Out
}

function Get-WelcomeXaml {
    $About = @{ 'Make a removal package' = 'E74D', 'Takes an app off PCs. Nothing is installed.'; 'Make old version remediation' = 'E90F', 'Intune scripts that find and clear old versions.'; 'Check a folder of packages' = 'E8FD', 'Checks them all and lists what to fix first.'; 'Help' = 'E897', 'Switches, exit codes and common problems.' }
    $Num  = 0
    $Free = foreach ($One in $MoreItems | Where-Object { -not $_[1] -and $_[0] -ne 'About' }) {    # the whole row is the button
        $Name = $One[0].TrimEnd('.')
        "<Border BorderBrush='{DynamicResource LINE}' BorderThickness='0,$([int]($Num -gt 0)),0,0' Padding='4'><Button Style='{DynamicResource Pick}' Uid='more:$([array]::IndexOf($MoreItems, $One))' AutomationProperties.Name='$(X $Name)'><Grid><Grid.ColumnDefinitions><ColumnDefinition Width='28'/><ColumnDefinition/></Grid.ColumnDefinitions>" +
        "<TextBlock FontFamily='Segoe MDL2 Assets' Text='&#x$($About[$Name][0]);' FontSize='14' Foreground='{DynamicResource MUTE}' VerticalAlignment='Top' Margin='0,3,0,0'/><StackPanel Grid.Column='1'><TextBlock Text='$(X $Name)' FontWeight='SemiBold' TextWrapping='Wrap'/><TextBlock Text='$(X $About[$Name][1])' FontSize='12' Foreground='{DynamicResource MUTE}' TextWrapping='Wrap' Margin='0,1,0,0'/></StackPanel></Grid></Button></Border>"
        $Num++
    }
    Get-PairXaml ((Get-HeadXaml 'Start with an installer' 'Studio takes it through the five steps above, from installer to Intune.') + (Get-CardXaml @(
        (Get-RowXaml 'E710' 'Make a new package' 'Pick an .exe or .msi. Studio makes the folders, script, detection and settings for you, all named to one standard.' (Get-ButtonXaml 'new' 'New package' '' 'Main') -First),
        (Get-RowXaml 'E8B7' 'Open a package' 'One you already have, or a folder that holds several. Studio checks it.' (Get-ButtonXaml 'open' 'Open package' '' 'Line'))))) `
        "<TextBlock Text='No package needed' FontSize='15' FontWeight='SemiBold' Margin='0,11,0,2'/><TextBlock Text='Jobs you can do on their own.' Foreground='{DynamicResource MUTE}' TextWrapping='Wrap' Margin='0,3,0,0'/>$(Get-CardXaml $Free)"
}

function Set-Foot($Buttons, [switch]$Quiet) {    # the buttons at the bottom: what it does, words, icon, and whether it can be pressed. The last one is the main one, unless the page has its own
    $UI.Foot.Children.Clear()
    foreach ($One in $Buttons) {
        $New = New-Object Windows.Controls.Button
        $New.Uid     = $One[0]
        $New.Content = $One[1]
        if ($One[2]) { $New.Tag = [string][char]$One[2] }
        $New.Style     = $UI.Window.FindResource($(if (-not $Quiet -and [object]::ReferenceEquals($One, $Buttons[-1])) { 'Main' } else { 'Line' }))
        $New.IsEnabled = $One.Count -lt 4 -or [bool]$One[3]
        $New.Margin    = '8,0,0,0'
        [void]$UI.Foot.Children.Add($New)
    }
}

function Get-Wrapped {    # when this package was last wrapped, and whether it has changed since. Nothing if it never was
    if (-not $Pack) { return }
    $File = Get-Item -LiteralPath (Join-Path (Get-OutputFolder) "$(Get-PackageName).intunewin") -ErrorAction SilentlyContinue
    if (-not $File) { return }
    $New = @(Get-PackageFile | Where-Object { $_.LastWriteTime -gt $File.LastWriteTime -or $_.CreationTime -gt $File.LastWriteTime }).Count
    @{ File = $File.FullName; When = $File.LastWriteTime.ToString('d MMM, HH:mm'); Old = [bool]$New }
}

function Get-RawScript {    # the script to open by hand: the one that was read, or the only one there if it could not be
    if ($Pack) { return Join-Path $Folder $Pack.Script }
    $All = @(Get-ChildItem -LiteralPath $Folder -Filter 'MERO-Deploy-*.ps1' -File -ErrorAction SilentlyContinue)
    if ($All.Count -eq 1) { $All[0].FullName }
}

function Show-View {    # draws what Studio knows now. It checks nothing
    $Mode = if (-not $Folder) { 'Welcome' } elseif ($Whole) { 'Whole' } else { 'Pack' }
    if ($Mode -ne 'Pack' -or -not $Pack) { $script:Stop = 'Check' }
    if ($Stop -eq 'Edit' -and -not $Ed) { try { New-Editor } catch { $script:Ed = $null; $script:Stop = 'Check'; $Bad = "The settings in this script could not be read. $_" } }
    $N = @{}
    foreach ($State in 'FAIL', 'WARN', 'PASS') { $N[$State] = if ($Mode -eq 'Pack') { @($Rows | Where-Object { $_.State -eq $State }).Count } else { 0 } }

    $Name = if ($Mode -ne 'Pack') { '' } elseif ((Split-Path $Folder -Leaf) -eq 'Package') { Split-Path (Split-Path $Folder) -Leaf } else { Split-Path $Folder -Leaf }    # what to call it if the script could not be read
    $UI.Window.Title = switch ($Mode) { 'Welcome' { 'MERO Deploy Studio' } 'Whole' { 'Folder check - MERO Deploy Studio' } default { "$(if ($Pack) { Get-PackageName } else { $Name }) - MERO Deploy Studio" } }
    $UI.Title.Text   = switch ($Mode) { 'Welcome' { 'MERO Deploy Studio' } 'Whole' { 'Folder check' } default { if ($Pack) { "$("$($Pack.App)".TrimEnd(' -')) $($Pack.Version)".Trim() } else { $Name } } }
    $UI.Path.Text    = switch ($Mode) { 'Welcome' { '' } 'Whole' { $Whole } default { $Folder } }
    foreach ($One in $UI.Title, $UI.Path) { $One.ToolTip = if ($One.Text) { $One.Text } }

    # The route
    $UI.Route.Visibility = if ($Mode -eq 'Whole') { 'Collapsed' } else { 'Visible' }
    $UI.SubEdit.Text   = 'Settings and your own steps'
    $UI.SubCheck.Text  = if ($Mode -ne 'Pack') { 'More than 50 kinds of problem' } elseif ($N.FAIL) { "$($N.FAIL) to fix$(if ($N.WARN) { ", $($N.WARN) to review" })" } elseif ($N.WARN) { "$($N.WARN) to review, $($N.PASS) passed" } else { "All $($N.PASS) passed" }
    $UI.SubTest.Text   = 'In a throwaway Windows'
    $UI.SubWrap.Text   = if (-not $Wrapped) { 'Makes the .intunewin file' } elseif ($Wrapped.Old) { 'Changed since you wrapped it' } else { "Made $($Wrapped.When)" }
    $UI.SubIntune.Text = if ($Mode -eq 'Pack' -and $Intune.Count) { "$($Intune.Count) settings to copy" } else { 'The settings to copy' }
    $Far = if ($Mode -ne 'Pack' -or -not $Pack -or $N.FAIL) { 0.0 } elseif ($Wrapped -and -not $Wrapped.Old) { 0.75 } else { 0.25 }    # how far along the line is orange: to Check, or to Wrap
    if ($UI.Done.RenderTransform -isnot [Windows.Media.ScaleTransform]) { $UI.Done.RenderTransform = New-Object Windows.Media.ScaleTransform 0, 1 }
    if ($UI.Done.RenderTransform.ScaleX -ne $Far) { Move-Part $UI.Done.RenderTransform ([Windows.Media.ScaleTransform]::ScaleXProperty) $UI.Done.RenderTransform.ScaleX $Far 320 }
    foreach ($One in $Stops) {
        $Name = $One[0]
        $On   = $Mode -eq 'Pack' -and $Stop -eq $Name
        $Tone = if ($Mode -ne 'Pack') { } elseif ($Name -eq 'Check') { if ($N.FAIL) { 'E711', '#FF8A80' } elseif ($N.WARN) { 'E7BA', '#FFC83D' } else { 'E73E', '#5ED39B' } }
                elseif ($Name -eq 'Wrap' -and $Wrapped) { if ($Wrapped.Old) { 'E7BA', '#FFC83D' } else { 'E73E', '#5ED39B' } }
        $Node = $UI["Node$Name"]
        $UI["Glyph$Name"].Text = [string][char][Convert]::ToInt32($(if ($Tone) { $Tone[0] } else { $One[2] }), 16)
        if ($Tone) {
            $Fill = (New-Object Windows.Media.BrushConverter).ConvertFromString($Tone[1])
            $Node.Background = $Node.BorderBrush = $Fill
            $UI["Glyph$Name"].Foreground = [Windows.Media.Brushes]::Black
        }
        else {
            $Node.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, $(if ($On) { 'ON' } else { 'HEAD' }))
            $Node.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty, $(if ($On) { 'ON' } else { 'RAIL' }))
            $UI["Glyph$Name"].Foreground = [Windows.Media.Brushes]::White
        }
        $Mark = "$Folder $Tone"
        if ($Tone -and $Marks[$Name] -ne $Mark) {    # a new result: the circle grows into place, and a tick is drawn from left to right
            $Size = New-Object Windows.Media.ScaleTransform 1, 1
            $Node.RenderTransformOrigin = New-Object Windows.Point 0.5, 0.5
            $Node.RenderTransform = $Size
            Move-Part $Size ([Windows.Media.ScaleTransform]::ScaleXProperty) 0.7 1.0 240
            Move-Part $Size ([Windows.Media.ScaleTransform]::ScaleYProperty) 0.7 1.0 240
            $UI["Glyph$Name"].Clip = $null
            if ($Tone[0] -eq 'E73E') {
                $UI["Glyph$Name"].Clip = New-Object Windows.Media.RectangleGeometry
                Move-Part $UI["Glyph$Name"].Clip ([Windows.Media.RectangleGeometry]::RectProperty) ([Windows.Rect]::new(-4, -4, 0, 40)) ([Windows.Rect]::new(-4, -4, 40, 40)) 450
            }
        }
        if (-not $Tone) { $UI["Glyph$Name"].Clip = $null }
        $Marks[$Name] = if ($Tone) { $Mark }
        $Button = $UI["Stop$Name"]
        $Button.Tag = if ($On) { 'on' } else { '' }
        $Button.IsEnabled = $Mode -eq 'Pack' -and ([bool]$Pack -or $Name -eq 'Check')
        [Windows.Automation.AutomationProperties]::SetName($Button, "$($One[1]). $($UI["Sub$Name"].Text)$(if ($On) { ', open now' })")
    }

    # The page
    $Edit = $Mode -eq 'Pack' -and $Stop -eq 'Edit'
    $UI.Editor.Visibility = if ($Edit) { 'Visible' } else { 'Collapsed' }
    $UI.Body.Visibility   = if ($Edit) { 'Collapsed' } else { 'Visible' }
    if (-not $Edit) {
        $script:Ed = $null
        $UI.Body.Content = ConvertTo-Panel $(switch ($(if ($Mode -eq 'Pack') { $Stop } else { $Mode })) { 'Welcome' { Get-WelcomeXaml } 'Whole' { Get-WholeXaml } 'Check' { Get-CheckXaml $N } 'Test' { -join (Get-TestXaml) } 'Wrap' { Get-WrapXaml } 'Intune' { Get-IntuneXaml } }) '36,24,26,26'
        $UI.Body.ScrollToTop()
    }
    $Page = "$Mode $Stop $Folder"
    if ($Page -ne $LastPage) { Move-Part $(if ($Edit) { $UI.Editor } else { $UI.Body }) ([Windows.UIElement]::OpacityProperty) 0.2 1.0 170 }
    $script:LastPage = $Page

    # The bottom line
    $Ready = $Pack -and -not $Fails    # no wrapping while there is something to fix
    if     ($Mode -eq 'Welcome') { $script:Hint = "$About. Nothing is installed on this PC"; Set-Foot @() }
    elseif ($Mode -eq 'Whole')   { $script:Hint = "Checked at $CheckedAt"; Set-Foot @(@('more:save', 'Save this report', 0xE74E), @('check', 'Check again', 0xE72C)) }
    else {
        switch ($Stop) {
            'Edit'   { $script:Hint = 'Nothing changes until you save'
                       Set-Foot @(@('step', 'Add a common step', 0xE710), $(if (Test-Need 'Msi') { , @('props', 'MSI properties', 0xE90F) } else { , @('seek', 'Look up switch', 0xE721) }), @('raw', 'Open raw .ps1', 0xE943), @('save', 'Save and check')) }
            'Check'  { $script:Hint = $Line
                       if ($Ready) { Set-Foot @(@('check', 'Check again', 0xE72C), @('go:Test', 'Next: test in Sandbox', 0xE72A)) } elseif (-not $Pack -and (Get-RawScript)) { Set-Foot @(@('raw', 'Open raw .ps1', 0xE943), @('check', 'Check again', 0xE72C)) } else { Set-Foot @(, @('check', 'Check again', 0xE72C)) } }
            'Test'   { $script:Hint = if ($Fails) { Get-StopText } else { 'Needs Windows Pro or Enterprise' }
                       if ($Fails) { Set-Foot @(, @('go:Check', 'Look at the checks')) } else { Set-Foot @(@('go:Check', 'Back to the checks'), @('go:Wrap', 'Next: wrap', 0xE72A)) -Quiet } }
            'Wrap'   { $script:Hint = if ($Fails) { Get-StopText } elseif ($N.WARN) { "$(Get-Many $N.WARN 'thing is' 'things are') still to review" } else { 'Every check has passed' }
                       if ($Fails) { Set-Foot @(, @('go:Check', 'Look at the checks')) }
                       elseif ($Wrapped -and -not $Wrapped.Old) { Set-Foot @(@('wrap', 'Wrap again', 0xE7B8), @('go:Intune', 'Next: add to Intune', 0xE72A)) }
                       else { Set-Foot @(@('go:Check', 'Look at the checks'), @('wrap', 'Wrap for Intune', 0xE7B8)) } }
            'Intune' { $script:Hint = if (-not $Wrapped) { 'There is no .intunewin file yet. Wrap it first' } elseif ($Wrapped.Old) { 'The package has changed since you wrapped it' } else { "$(Split-Path $Wrapped.File -Leaf) is ready to upload" }
                       Set-Foot @(@('recipe', 'Recipe', 0xE8A5), @('output', 'Open the Output folder', 0xE8B7, [bool]$Wrapped), @('copyall', 'Copy all', 0xE8C8)) }
        }
    }
    $UI.Status.Text = $Hint
    if ($Bad) { [void](Say $Bad 'Warning') }
}

function Update-Window {    # checks again and draws the result
    [Windows.Input.Mouse]::OverrideCursor = [Windows.Input.Cursors]::Wait
    try {
        $script:Ed = $null
        if ($Folder) { if ($Whole) { Test-AllPackage $Whole } else { Test-Package } }
        $script:CheckedAt = Get-Date -Format 'HH:mm:ss'
        $script:Line      = if ($Note) { $Note } elseif ($Fresh) { 'Your package has been made and checked' } else { "Checked at $CheckedAt" }
        $script:Fresh     = $false
        $script:Wrapped   = if (-not $Whole) { Get-Wrapped }
        Show-View
    }
    finally { [Windows.Input.Mouse]::OverrideCursor = $null }
}

function Open-Stop($Name) {    # goes to one of the five stops
    if (-not $UI["Stop$Name"].IsEnabled -or -not (Close-Editor)) { return }
    if ($Name -ne 'Edit' -or $Stop -ne 'Edit') { $script:Stop = $Name; Show-View }
    [void]$UI["Stop$Name"].Focus()
}

function Busy($Text, $Job) {    # runs a job with the window held still, and shows what went wrong if it fails
    $Was = $UI.Root.IsEnabled -and $UI.Root.IsHitTestVisible
    $script:Hint = $UI.Status.Text
    $UI.Status.Text = $Text
    $UI.Root.IsHitTestVisible = $false
    $UI.Window.Cursor = [Windows.Input.Cursors]::Wait
    Wait-Window
    try     { & $Job }
    catch   { [void](Say "$_" 'Warning') }
    finally { $UI.Status.Text = $Hint; $UI.Root.IsHitTestVisible = $Was; $UI.Window.Cursor = $null }
}

function Set-Theme {    # the light or dark button shows what you would get
    $UI.Theme.Tag     = [string][char]$(if ($Look -eq 'dark') { 0xE706 } else { 0xE708 })
    $UI.Theme.ToolTip = if ($Look -eq 'dark') { 'Light mode' } else { 'Dark mode' }
    [Windows.Automation.AutomationProperties]::SetName($UI.Theme, $UI.Theme.ToolTip)
}

function Set-Look($Name) {    # light or dark, and remember it
    $script:Look = $Name
    $Paint = New-Object Windows.Media.BrushConverter
    foreach ($Key in $Looks[$Name].Keys) { $UI.Window.Resources[$Key] = $Paint.ConvertFromString($Looks[$Name][$Key]) }
    Set-Theme
    Set-TitleBar $UI.Window
    try { @{ Look = $Name } | ConvertTo-Json | Set-Content -LiteralPath $LookFile -Encoding UTF8 -ErrorAction Stop } catch { }
}

# ---- The main window ----
$About = "Studio $(if ((Get-Content -LiteralPath $PSCommandPath -TotalCount 60) -join "`n" -match '(?m)^\s+Version:\s+([\d.]+)') { $Matches[1] })"
$Stop  = 'Check'    # the stop that is open: Edit, Check, Test, Wrap or Intune
$Marks = @{}        # the result each stop last showed, so only a new one moves
$LastPage = ''      # the page that was last drawn, so only a new one fades in
$Hint  = ''         # what the bottom line goes back to after a job
$Wrapped = $null
$UI    = New-Window $MainXaml
[void]$Open.Add($UI.Window)
$UI.Window.Width  = [Math]::Min(1280, [Windows.SystemParameters]::WorkArea.Width - 20)
$UI.Window.Height = [Math]::Min(840, [Windows.SystemParameters]::WorkArea.Height - 20)
Set-Theme
$UI.Window.Dispatcher.Add_UnhandledException({ $_.Handled = $true; try { [void](Say "$($_.Exception.Message)" 'Warning') } catch { } })    # or one slip would close the window

$MoreMenu = New-Object Windows.Controls.ContextMenu
foreach ($Place in '', 'Transforms', 'Remediations', 'More tools', 'Help') {
    foreach ($One in $MoreItems | Where-Object { $_[3] -eq $Place }) {
        $Item = New-Object Windows.Controls.MenuItem
        $Item.Header = $One[0]
        $Item.Tag    = $One
        $Item.Add_Click({ Start-More $this.Tag })
        [void]$MoreMenu.Items.Add($Item)
    }
    if ($Place -ne 'Help') { $Cut = New-Object Windows.Controls.Separator; $Cut.Style = $UI.Window.FindResource('Cut'); [void]$MoreMenu.Items.Add($Cut) }
}
$MoreMenu.Add_Opened({
    foreach ($Item in $this.Items | Where-Object { $_.Tag }) {
        $Item.IsEnabled = [bool](Test-Need $Item.Tag[1])
        if ($Item.Tag[1] -eq 'Settings') { $Why = if ($Pack) { Get-TransformNote }; $Item.Header = $Item.Tag[0] + $(if ($Why) { " ($Why)" }) }    # says why it is grey
    }
})
foreach ($Menu in $MoreMenu, $StepMenu) { $Menu.Style = $UI.Window.FindResource([Windows.Controls.ContextMenu]) }
foreach ($Item in @($MoreMenu.Items) + @($StepMenu.Items) | Where-Object { $_.Tag }) { $Item.Style = $UI.Window.FindResource([Windows.Controls.MenuItem]) }

function Show-Menu($Menu, $Button, $Place) { $Menu.PlacementTarget = $Button; $Menu.Placement = $Place; $Menu.IsOpen = $true }

function Start-More($Item) {    # one of the tools under More
    if ($UI.Root.IsHitTestVisible -and $Item[3] -eq 'Help') { & $Item[2]; return }    # changes nothing, so there is nothing to save first
    if (-not $UI.Root.IsHitTestVisible -or -not (Test-Need $Item[1]) -or -not (Close-Editor)) { return }
    Busy 'Working...' $Item[2]
}

function Start-Check { if ($UI.Root.IsHitTestVisible -and $Folder -and (Close-Editor)) { if (-not $Whole) { $script:Previous = @(Get-Problem) }; $script:Stop = 'Check'; Busy 'Checking...' { Update-Window } } }

function Start-Wrap {
    if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'IntuneWinAppUtil.exe')) -and
        (Say "Wrapping needs Microsoft's Win32 Content Prep Tool, which is not here yet.`n`nDownload it from Microsoft's GitHub and keep it beside Studio?" 'Question' 'YesNo') -ne 'Yes') { return }
    Busy 'Wrapping...' {
        Test-Package                       # check again, in case something changed
        if ($Fails) { $script:Stop = 'Check'; Update-Window; throw 'Something has changed and there is now a problem to fix.' }
        [void](New-IntunePackage)
        $script:Wrapped = Get-Wrapped
        $script:Stop    = 'Intune'
        Show-View
    }
}

function Copy-Text($Text, $Name) { try { [Windows.Clipboard]::SetText("$Text"); $UI.Status.Text = "Copied: $Name" } catch { [void](Say "Windows would not let Studio copy that. $_" 'Warning') } }

function Invoke-Press($Do, $Button) {    # every button in the page and along the bottom
    if (-not $UI.Root.IsHitTestVisible) { return }    # a job is running, and a key press can still reach a button
    switch -regex ($Do) {
        '^go:(\w+)$'    { Open-Stop $Matches[1]; break }
        '^edit:(\w+)$'  { $Name = $Matches[1]; Open-Stop 'Edit'; Show-Field $Name; break }
        '^pack:(\d+)$'  { $script:Next = [int]$Matches[1]; Busy 'Opening...' { Set-PackageFolder $Found[$Next].Folder; $script:Stop = 'Check'; Update-Window }; break }
        '^more:(\d+)$'  { Start-More $MoreItems[[int]$Matches[1]]; break }
        '^more:save$'   { Start-More @($MoreItems | Where-Object { $_[0] -like 'Save this report*' })[0]; break }
        '^copy:(\d+)$'  { $Item = $Intune[[int]$Matches[1]]; Copy-Text $Item.Value $Item.Name; break }
        '^copyall$'     { Copy-Text (Get-IntuneText) 'all the Intune settings'; break }
        '^sha$'         { $Hash = @($Rows | Where-Object { $_.Text -match '^SHA-256 [0-9a-f]{64}' })[0].Text; Copy-Text $Hash.Substring(8, 64) 'the SHA-256'; break }
        '^check$'       { Start-Check; break }
        '^new$'         {
            if (-not (Close-Editor)) { return }
            Busy 'Creating...' { $Path = Select-Installer 'Pick the installer'; if ($Path) { Open-Made (Show-NewPackage $Path) 'Edit' } }    # a new package opens on Edit script, to review what Studio suggested
            break
        }
        '^open$'        {
            if (-not (Close-Editor)) { return }
            Busy 'Opening...' {
                $Pick = Select-Folder 'Pick a package folder, or a folder that holds several' $Folder
                if ($Pick) { Open-Folder $Pick }
            }
            break
        }
        '^test$'        { Busy 'Opening...' { Start-Sandbox }; break }
        '^upgrade$'     { Busy 'Opening...' { Start-Sandbox -Upgrade }; break }
        '^wrap$'        { Start-Wrap; break }
        '^output$'      { Start-Process explorer.exe "/select,`"$($Wrapped.File)`""; break }
        '^recipe$'      {
            Busy 'Writing...' {
                $Ans = Get-RecipeAnswer
                $Fields = @('Company', 'Company'), @('PreparedBy', 'Prepared by'), @('Vendor', 'Vendor'), @('Arch', 'Architecture'), @('Owner', 'App owner'), @('Licence', 'Licence'),
                          @('Needs', 'Anything it needs installed first'), @('Notes', 'Known quirks and how they were handled', 80)
                if (Show-Question "Recipe - $($Pack.Name)" $Fields $Ans 'Make the recipe' -Logo) { Start-Process (New-Recipe $Ans) }
            }
            break
        }
        '^step$'        { Show-Menu $StepMenu $Button 'Top'; break }
        '^props$'       { Start-More @($MoreItems | Where-Object { $_[0] -eq 'Edit MSI properties...' })[0]; break }
        '^seek$'        { Find-EditSwitch; break }
        '^raw$'         { if (Close-Editor) { Open-RawScript (Get-RawScript); $script:Stop = 'Check'; Show-View; $script:Hint = $UI.Status.Text = 'When you have saved the raw script, press Check again' }; break }
        '^save$'        { if (Save-Editor) { $script:Previous = @(Get-Problem); $script:Stop = 'Check'; Busy 'Checking...' { Update-Window } }; break }
    }
}

function Open-Folder($Pick) {    # one package, or a folder of them
    $All = @(Find-Package $Pick)
    if ($All.Count -gt 1) { Open-Whole $Pick } else { Set-PackageFolder $(if ($All.Count -eq 1) { $All[0] } else { $Pick }); $script:Stop = 'Check'; Update-Window }
}

$OnPress = [Windows.RoutedEventHandler]{ param($From, $Click) if ($Click.OriginalSource.Uid) { Invoke-Press $Click.OriginalSource.Uid $Click.OriginalSource } }
foreach ($Area in $UI.Route, $UI.Body, $UI.Foot) { $Area.AddHandler([Windows.Controls.Primitives.ButtonBase]::ClickEvent, $OnPress) }
$UI.New.Add_Click({ Invoke-Press 'new' })
$UI.Open.Add_Click({ Invoke-Press 'open' })
$UI.More.Add_Click({ if ($UI.Root.IsHitTestVisible) { Show-Menu $MoreMenu $UI.More 'Bottom' } })
$UI.Theme.Add_Click({ Set-Look $(if ($Look -eq 'dark') { 'light' } else { 'dark' }) })
$UI.Window.Add_KeyDown({
    if (-not $UI.Root.IsHitTestVisible) { return }
    if ($_.Key -eq 'F5') { $_.Handled = $true; Start-Check }
    elseif ($_.Key -eq 'F1') { $_.Handled = $true; Open-Help }
    elseif ($_.Key -eq 'S' -and [Windows.Input.Keyboard]::Modifiers -eq 'Control' -and $Stop -eq 'Edit' -and $Ed) { $_.Handled = $true; Invoke-Press 'save' }
})
$UI.Window.Add_Closing({ if (-not $UI.Root.IsHitTestVisible -or -not (Close-Editor)) { $_.Cancel = $true } })    # not in the middle of a job, and ask before losing what was typed
$UI.Window.Add_ContentRendered({ Update-Window })

# ---- Run ----
[void]$UI.Window.ShowDialog()
