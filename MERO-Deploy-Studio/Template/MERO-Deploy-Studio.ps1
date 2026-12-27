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
    Test in Sandbox:  installs and uninstalls it in a throwaway Windows
    Wrap for Intune:  makes the .intunewin file with Microsoft's own tool
    Recipe:           a handover document with the MERO logo and yours
    Remediation:      Intune Remediations scripts that clear up old versions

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
    Date:           26/12/2026
    Version:        6.9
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

function New-MsiTransform([string]$Path, [string]$Settings, [string]$Mst, [string]$Base) {    # makes an .mst that holds settings such as 'INSTALLLEVEL=3 INSTALLDIR="C:\App"'. $Base = an .mst to add them to
    $Pairs = [regex]::Matches($Settings, '(?<!\w)([A-Z][A-Z0-9_]*)=("[^"]*"|\S+)')
    if (-not $Pairs.Count) { throw 'There are no NAME=value settings to put in a transform. Put some in the install box first (Edit script), such as INSTALLLEVEL=3.' }
    if ($Settings.Contains("'")) { throw "A value with a ' in it cannot go in a transform." }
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
        foreach ($Pair in $Pairs) {
            $Name = $Pair.Groups[1].Value
            $Value = $Pair.Groups[2].Value.Trim('"')
            foreach ($Sql in ('DELETE FROM `Property` WHERE `Property` = ''{0}''' -f $Name), ('INSERT INTO `Property` (`Property`, `Value`) VALUES (''{0}'', ''{1}'')' -f $Name, $Value) | Select-Object -First $(if ($Value) { 2 } else { 1 })) {    # NAME="" takes the setting out. An .msi cannot hold a blank one
                $View = & $Call $New 'OpenView' $Sql
                [void](& $Call $View 'Execute' $null)
                [void](& $Call $View 'Close' $null)
            }
        }
        [void](& $Call $New 'Commit' $null)
        $Old = & $Call $Msi 'OpenDatabase' @($Path, 0)
        if (-not (& $Call $New 'GenerateTransform' @($Old, $Made))) { throw 'The .msi already has those settings, so there is nothing to put in a transform.' }
        [void](& $Call $New 'CreateTransformSummaryInfo' @($Old, $Made, 0, 0))
        $View = $New = $Old = $Msi = $null
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()
        Copy-Item -LiteralPath $Made $Mst -Force -ErrorAction Stop
    }
    finally {
        $View = $New = $Old = $Msi = $null
        [GC]::Collect(); [GC]::WaitForPendingFinalizers()    # lets go of the copy so it can be deleted
        Remove-Item -LiteralPath $Copy, $Made -Force -ErrorAction SilentlyContinue
    }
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

function Get-WingetRow($Lines) {    # the Id and Version from each row of 'winget search'
    $Rows = $false
    foreach ($Line in $Lines) {
        if ($Line -match '^-{10,}') { $Rows = $true; continue }
        if ($Rows -and $Line -match '^.+?\s+(?<Id>[\w+-]+(\.[\w+-]+)+)\s+(?<Ver>\S+)') { [pscustomobject]@{ Id = $Matches.Id; Version = $Matches.Ver } }
    }
}

function Read-WingetManifest($Yaml, $Hash) {    # the installer type and silent switch, from the entry for this exact file if it is there
    $Parts = $Yaml -split '(?m)^Installers:[ \t]*\r?$', 2
    $Block = ($Parts[1] -split '(?m)^- ') | Where-Object { $_ -match "InstallerSha256:\s*$Hash" } | Select-Object -First 1
    $Out = @{ Exact = [bool]$Block }
    foreach ($Key in 'InstallerType', 'Silent') {
        foreach ($Text in $(if ($Block) { $Block, $Parts[0] } else { $Parts[0], $Parts[1] })) {
            if ("$Text" -notmatch "(?m)^[ \t]*${Key}:[ \t]*(\S.*?)[ \t]*\r?$") { continue }
            $Value = $Matches[1]
            if ($Value -match '^([''"])(.*)\1$') { $Value = $Matches[2].Replace("''", "'") }
            $Out[$Key] = $Value
            break
        }
    }
    if (-not $Out.Silent) { $Out.Silent = @{ nullsoft = '/S'; inno = '/VERYSILENT /NORESTART'; burn = '/quiet /norestart' }["$($Out.InstallerType)"] }    # winget's own default for these types
    $Out
}

function Find-WingetSwitch($Path, $Name, $Version) {    # looks the installer up in Microsoft's winget catalogue. Needs the internet
    [Net.ServicePointManager]::SecurityProtocol = 'Tls12'
    $Tries = @()
    $Known = (Get-InstallerInfo (Get-Item -LiteralPath $Path)).WingetId
    if ($Known) { $Tries += [pscustomobject]@{ Id = $Known; Version = '' } }
    if ($Name -and (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        $Tries += Get-WingetRow (& winget.exe search $Name --source winget --accept-source-agreements --disable-interactivity 2>$null) | Select-Object -First 4
    }
    $Hash = (Get-FileHash -LiteralPath $Path).Hash
    foreach ($Try in $Tries) {
        $Base = "https://raw.githubusercontent.com/microsoft/winget-pkgs/master/manifests/$($Try.Id.Substring(0, 1).ToLower())/$($Try.Id.Replace('.', '/'))"
        foreach ($Ver in @($Version, "$Version.0", $Try.Version) | Where-Object { "$_".Trim('.0') } | Select-Object -Unique) {
            try { $Yaml = (Invoke-WebRequest "$Base/$Ver/$($Try.Id).installer.yaml" -UseBasicParsing -TimeoutSec 15).Content } catch { continue }
            $Hit = Read-WingetManifest "$Yaml" $Hash
            $Hit.Id = $Try.Id
            $Hit.Version = $Ver
            return $Hit
        }
    }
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
    if     ($Stale -and -not $Same) { Add FAIL 'This is an older script without the latest safety fixes. It can remove the wrong app, or let an ordinary user take over the PC' 'Press More, then Update to a new version, with the same installer. For a removal package, make it again.' }
    elseif ($Stale)                 { Add WARN "These built-in functions were changed by hand: $($Stale -join ', ')" 'Make sure that was meant. They keep the script safe when it runs as System.' }

    # ---- App ----
    $script:Group = 'App'
    $App  = $S.AppName
    $Here = @()
    if (-not $App) { Add FAIL '$AppName is blank' 'Use the name shown in Add or Remove Programs.' }
    else {
        $Here = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                                   'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
            Where-Object { Test-AppName $_ $App $S.Branch })
        if ($Here.Count -gt 1)  { Add WARN "`$AppName '$App' matches $($Here.Count) programs on this PC: $($Here.DisplayName -join ', ')" 'An uninstall would remove all of them. If that is not what you want, make $AppName longer.' }
        elseif ($Here)          { Add PASS "`$AppName matches '$($Here[0].DisplayName)' in Add or Remove Programs" }
        else                    { Add INFO "'$App' is not installed on this PC, so the name could not be checked against Add or Remove Programs" }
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
            $Name = $Info.Name
            if ($Info.Sure -and $Name -and $App -and -not (Test-AppName (Get-Entry $Name $Ver) $App) -and -not $Here) { Add WARN "`$AppName is '$App' but this installer looks like '$Name'" 'If Add or Remove Programs shows a different name, the script reports a good install as failed. Use the exact name.' }
            if (-not $S.InstallArgs) { Add FAIL '$InstallArgs is blank, so the install would wait for a click that never comes' $(if ($Kind) { "The installer was made with $($Kind.Name). Try $($Kind.Use)" } else { 'Press Edit script, then Look up switch. Or look on the vendor site: /S, /quiet and /VERYSILENT are the common ones.' }) }
            elseif (-not $Kind)      { Add INFO "Silent switch is $ShowIn. The installer type was not recognised, so test it by hand" }
            elseif ($S.InstallArgs -match $Kind.Match) { Add PASS "Silent switch $ShowIn is right for this installer ($($Kind.Name))" }
            else                     { Add WARN "Silent switch $ShowIn does not look right for this installer ($($Kind.Name))" "Try $($Kind.Use) (capitals can matter)." }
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
    elseif ($Inst -and -not ("$Inst.".StartsWith("$Want.") -or "$Want.".StartsWith("$Inst."))) { Add WARN "`$Version is $($S.Version) but the installer says it is $Trim" 'Check you have the right installer, then make them match.' }
    else                 { Add PASS "`$Version is $($S.Version)" }

    if ($Here -and $Want) {
        $Top = $Here | Sort-Object { Get-Ver $_.DisplayVersion } | Select-Object -Last 1
        $Now = Get-Ver $Top.DisplayVersion
        if ($Now -ge $Want) { Add INFO "On this PC: $($Top.DisplayVersion) is installed, so the install would skip" }
        elseif ($Now)       { Add INFO "On this PC: $($Top.DisplayVersion) is installed, so the install would go ahead" }
    }

    # Old versions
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
    Test-Detection $App "$($S.Version)" "$($S.Branch)" $Remove (Test-Current $Ast)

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

function Test-Detection($App, $Version, $Branch, $Remove, $Current) {    # Detect.ps1 must be sound and look for the same thing as the script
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
        $Want = if ($Remove) { Get-DetectText $App '' $Branch -Gone } else { Get-DetectText $App $Version $Branch }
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

function New-IntunePackage {    # returns the finished .intunewin
    $Tool = Get-WrapTool
    $Temp = New-TempFolder
    $Name = Get-PackageName
    $Out  = if (Test-Standard) { Join-Path (Split-Path $Folder) 'Output' } else { Join-Path (Split-Path $Folder) "Output\$Name" }
    try {
        Copy-Package (Join-Path $Temp 'Package')
        New-Item $Out, (Join-Path $Temp 'Out') -ItemType Directory -Force | Out-Null
        $Run = Start-Process $Tool "-c `"$Temp\Package`" -s `"$($Pack.Script)`" -o `"$Temp\Out`" -q" -PassThru -WindowStyle Hidden
        $null = $Run.Handle    # or the exit code cannot be read
        while (-not $Run.HasExited) { Start-Sleep -Milliseconds 100; if ($Form) { [Windows.Forms.Application]::DoEvents() } }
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
    if ($Pack.Remove -or $Pack.Version) { Set-Content (Join-Path $Temp 'Detect.ps1') $(if ($Pack.Remove) { Get-DetectText $Pack.App '' $Pack.Set.Branch -Gone } else { Get-DetectText $Pack.App $Pack.Version $Pack.Set.Branch }) -Encoding UTF8 }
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
    if ($File.Extension -ne '.msi' -or -not $Info.Name) {    # an .msi always knows its own name
        if     ($Known) { $Info.Name = $Known.AppName }
        elseif ($Here)  { $Info.Name = $Here.DisplayName }
    }
    if (-not $Info.Vendor) { $Info.Vendor = if ($Known) { $Known.Vendor } elseif ($Here.Publisher) { $Here.Publisher } else { Get-Signer $File.FullName } }
    $Info.CloseApps = if ($Known) { $Known.CloseApps } elseif ($Here.DisplayIcon -match '([^\\"]+)\.exe' -and $Matches[1] -notmatch 'unins|setup|install|msiexec') { $Matches[1] }
    $Info.UninstallArgs = $Known.UninstallArgs
    $Info.InstallArgs   = $Known.InstallArgs
    $Info.WingetId      = $Known.WingetId
    $Info.MsiArgs       = $Known.MsiArgs
    if (-not $Info.Name) { $Info.Name = $Short; $Info.Sure = $false }    # only a guess

    $Info.Name = ("$($Info.Name)".Trim() -replace '\s*\((x64|x86|64-bit|32-bit).*$' -replace '\s+v?\d+(\.\d+)+.*$').TrimEnd(' -')
    $Info.Version = if (Get-VerText $Info.Version) { (Get-VerText $Info.Version) -replace '^(\d+\.\d+.*?)(\.0+)+$', '$1' }    # 26.01.00.0 is 26.01
    $Info.Vendor  = "$($Info.Vendor)" -replace ',?\s+(Inc|Ltd|Limited|LLC|Corp|Corporation|GmbH|AG|SA|BV|Foundation)\b.*$'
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
        InstallArgs   = if ($File.Extension -eq '.msi') { "$($Info.MsiArgs)" } elseif ($Info.InstallArgs) { "$($Info.InstallArgs)" } else { "$($Kind.Use)" }    # Known apps.csv first, then the installer type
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
    if ("$($Set.RemoveOld)" -like 'y*' -and -not "$($Set.Branch)".Trim() -and (Get-Branch "$($Set.AppName)" '1.0' 'x64')) { throw "$($Set.AppName) can have several versions side by side, and this would remove every older one. Set the release line, such as 8.0 x64, or set Remove older versions to No." }
}

function Plain($Text) { "$Text" -replace '[<>]' -replace '\s+', ' ' }    # safe to put in a comment

function Get-DetectText($App, $Version, $Branch, [switch]$Gone) {
    Fill $(if ($Gone) { $DetectGone } else { $Detect }) @{ '@@NAME@@' = Plain $App; '@@MATCHING@@' = $Matching; '@@APP@@' = Quote $App; '@@VERSION@@' = Quote $Version; '@@BRANCH@@' = Quote $Branch }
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
    Write-Script $File @{ AppName = Quote $Set.AppName; Branch = Quote $Set.Branch; Installer = "''"; InstallArgs = "''"; UninstallArgs = Quote $Set.UninstallArgs; CloseApps = $(if ($Close) { $Close } else { "''" }); RemoveOnly = '$true'; Developer = $Set.Developer }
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
        @('Removes old versions', $(if ($Set.RemoveOld) { 'Yes' } else { 'No' })), @('Log', "C:\Windows\Logs\Software\$($Pack.App -replace '\W', '_')_$(if ($Pack.Remove) { 'Uninstall' } else { 'Install' }).log", 'mono')))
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

function Update-Detection($App, $Version, $Branch) {    # keep Detect.ps1 in step, if it is the one Studio wrote
    $File = Join-Path (Join-Path (Split-Path $Folder) 'Detection') 'Detect.ps1'
    if ($Pack.Remove -and (Test-Standard)) { Set-Content -LiteralPath $File (Get-DetectText $App '' $Branch -Gone) -Encoding UTF8; return }
    if ((Test-Standard) -and $Version -and (Test-Path -LiteralPath $File) -and (Get-Content -LiteralPath $File -TotalCount 1) -like '# Intune detection script -*') {
        Set-Content -LiteralPath $File (Get-DetectText $App $Version $Branch) -Encoding UTF8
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
    $script:Whole = $null
    $Inner = Join-Path $Path 'Package'
    if (Test-Path -Path (Join-Path $Inner 'MERO-Deploy-*.ps1')) { $Path = $Inner }
    $script:Folder = (Get-Item -LiteralPath $Path).FullName.TrimEnd('\')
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
                           First = (@($Rows | Where-Object { $_.State -eq 'FAIL' }) + @($Rows | Where-Object { $_.State -eq 'WARN' }) | Select-Object -First 1).Text; Old = ($Made -and $Made -lt $Newest) }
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
Add-Type -AssemblyName System.Windows.Forms
[Windows.Forms.Application]::EnableVisualStyles()
$Navy   = [Drawing.ColorTranslator]::FromHtml('#0B0F17')
$Orange = [Drawing.ColorTranslator]::FromHtml('#FF5A1F')

$IconFile = Join-Path $PSScriptRoot 'Studio.ico'

try {    # its own name on the taskbar, so Windows shows the MERO logo and not the PowerShell one
    Add-Type -Namespace Mero -Name Shell -MemberDefinition '[DllImport("shell32.dll")] public static extern int SetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] string id);'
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

$Form = New-Object Windows.Forms.Form
$Form.Text = 'MERO Deploy Studio'
if (Test-Path -LiteralPath $IconFile) { $Form.Icon = New-Object Drawing.Icon $IconFile }
$Form.StartPosition = 'CenterScreen'
$Form.ClientSize = New-Object Drawing.Size(1070, 760)
$Form.MinimumSize = New-Object Drawing.Size(1070, 520)
$Form.BackColor = $Navy

$Web = New-Object Windows.Forms.WebBrowser    # shows the results page
$Web.Dock = 'Fill'
$Web.IsWebBrowserContextMenuEnabled = $false
$Web.AllowWebBrowserDrop = $false
$Web.ScriptErrorsSuppressed = $true
$Web.Add_Navigating({    # a package clicked in the folder check
    if ($_.Url.Scheme -ne 'mero') { return }
    $_.Cancel = $true
    $script:Next = [int]$_.Url.AbsolutePath
    [void]$Form.BeginInvoke([Action]{ Set-PackageFolder $Found[$Next].Folder; Update-Window })
})
$Form.Controls.Add($Web)

$Bar = New-Object Windows.Forms.FlowLayoutPanel    # buttons along the bottom, filled from the right
$Bar.Dock = 'Bottom'
$Bar.Height = 60
$Bar.FlowDirection = 'RightToLeft'
$Bar.Padding = New-Object Windows.Forms.Padding(14, 13, 14, 0)
$Form.Controls.Add($Bar)

function New-Button($Text, $Click, $Main) {
    $B = New-Object Windows.Forms.Button
    $B.Text = $Text
    $B.Size = New-Object Drawing.Size(118, 34)
    $B.Margin = New-Object Windows.Forms.Padding(8, 0, 0, 0)
    $B.FlatStyle = 'Flat'
    $B.Font = New-Object Drawing.Font('Segoe UI', 8.5, [Drawing.FontStyle]::Bold)
    $B.Cursor = [Windows.Forms.Cursors]::Hand
    if ($Main) { $B.BackColor = $Orange; $B.ForeColor = $Navy; $B.FlatAppearance.BorderSize = 0 }
    else       { $B.BackColor = $Navy; $B.ForeColor = [Drawing.Color]::White; $B.FlatAppearance.BorderColor = [Drawing.ColorTranslator]::FromHtml('#3B4250') }
    $B.Add_Click($Click)
    $B.Add_Paint({    # Windows draws a greyed-out button too dark to read on navy, so draw its words here
        if ($this.Enabled) { return }
        $Area = New-Object Drawing.Rectangle 2, 2, ($this.Width - 4), ($this.Height - 4)
        $_.Graphics.FillRectangle((New-Object Drawing.SolidBrush $this.BackColor), $Area)
        [Windows.Forms.TextRenderer]::DrawText($_.Graphics, $this.Text, $this.Font, $this.ClientRectangle, $(if ($this.BackColor -eq $Orange) { $Navy } else { [Drawing.Color]::FromArgb(139, 147, 161) }), 'HorizontalCenter, VerticalCenter')
    })
    $Bar.Controls.Add($B)
    $B
}

function Say($Text, $Icon = 'Information', $Buttons = 'OK') { [Windows.Forms.MessageBox]::Show($Form, $Text, 'MERO Deploy Studio', $Buttons, $Icon) }

function Get-OnlineSwitch($Path, $Name, $Version) {    # looks the switch up, asks, and returns it if they say yes
    $Form.Cursor = [Windows.Forms.Cursors]::WaitCursor
    try { $Hit = Find-WingetSwitch $Path $Name.Trim() $Version.Trim() } catch { $Hit = $null }
    $Form.Cursor = [Windows.Forms.Cursors]::Default
    if (-not $Hit) { [void](Say "Nothing found for '$Name' $Version in Microsoft's winget catalogue.`n`nThis needs the internet, and for an app Studio does not know it needs winget on this PC. Check the app name and version, or look on the vendor's site." 'Warning'); return }
    if (-not $Hit.Silent) { [void](Say "winget lists $($Hit.Id) $($Hit.Version) as installer type '$($Hit.InstallerType)' but gives no silent switch. Look on the vendor's site." 'Warning'); return }
    $Sure = if ($Hit.Exact) { 'It is exactly your file (same SHA-256).' } else { 'Your exact file is not listed, so this comes from another build of the same app.' }
    if ((Say "winget lists $($Hit.Id) $($Hit.Version).`n$Sure`n`nSilent switch:  $($Hit.Silent)`n`nUse it? Test in Sandbox before you deploy." 'Question' 'YesNo') -eq 'Yes') { $Hit.Silent }
}

function Update-Window {
    if ($Folder) {
        $Form.Cursor = [Windows.Forms.Cursors]::WaitCursor
        if ($Whole) { Test-AllPackage $Whole } else { Test-Package }
        $Web.DocumentText = $Html
        $Form.Text   = if ($Whole) { 'Folder check - MERO Deploy Studio' } else { "$(if ($Pack) { Get-PackageName } else { Split-Path $Folder -Leaf }) - MERO Deploy Studio" }
        $Form.Cursor = [Windows.Forms.Cursors]::Default
    }
    else { $Web.DocumentText = Get-Welcome }
    $Ready = $Folder -and $Pack -and -not $Fails
    $Wrap.Enabled = $Sandbox.Enabled = [bool]$Ready    # no wrapping while there is something to fix
    $Wrap.BackColor = if ($Ready) { $Orange } else { [Drawing.ColorTranslator]::FromHtml('#2A3242') }
    $Again.Enabled = [bool]$Folder
    $Recipe.Enabled = $Edit.Enabled = [bool]$Pack
}

function Busy($Button, $Text, $Job) {    # runs a job with the buttons off, and shows what went wrong if it fails
    $Was = $Button.Text
    $Button.Text = $Text
    $Bar.Enabled = $false
    $Form.UseWaitCursor = $true
    [Windows.Forms.Application]::DoEvents()
    try     { & $Job }
    catch   { [void](Say "$_" 'Warning') }
    finally { $Button.Text = $Was; $Bar.Enabled = $true; $Form.UseWaitCursor = $false }
}

function Show-Question($Title, $Fields, $Answers, $OkText, [switch]$Logo, $Find) {    # a small form, returns false if cancelled
    $Ask = New-Object Windows.Forms.Form
    $Ask.Text = $Title
    $Ask.Icon = $Form.Icon
    $Ask.StartPosition = 'CenterParent'
    $Ask.FormBorderStyle = 'FixedDialog'
    $Ask.MaximizeBox = $Ask.MinimizeBox = $false
    $Ask.BackColor = [Drawing.ColorTranslator]::FromHtml('#FAFAF8')
    $Ask.Font = New-Object Drawing.Font('Segoe UI', 9.5)

    $Boxes = @{}
    $Top   = 14
    foreach ($Field in $Fields) {    # name, label, height
        $Label = New-Object Windows.Forms.Label
        $Label.Text = $Field[1]
        $Label.SetBounds(20, $Top, 480, 20)
        $Box = New-Object Windows.Forms.TextBox
        if ($Field[2]) { $Box.Multiline = $true; $Box.AcceptsReturn = $true; $Box.ScrollBars = 'Vertical' }
        $Box.Text = $Answers[$Field[0]]
        $Box.SetBounds(20, ($Top + 21), 480, $(if ($Field[2]) { $Field[2] } else { 26 }))
        $Ask.Controls.Add($Label)
        $Ask.Controls.Add($Box)
        $Boxes[$Field[0]] = $Box
        $Top += 31 + $Box.Height
    }
    if ($Find -and $Boxes.InstallArgs) {    # an .exe: offer to look its silent switch up
        $Seek = New-Object Windows.Forms.Button
        $Seek.Text = 'Look up the silent switch online (winget)'
        $Seek.SetBounds(20, ($Top + 4), 480, 30)
        $Seek.FlatStyle = 'Flat'
        $Seek.Add_Click({ $New = Get-OnlineSwitch $Find $Boxes.AppName.Text $Boxes.Version.Text; if ($New) { $Boxes.InstallArgs.Text = $New } })
        $Ask.Controls.Add($Seek)
        $Top += 40
    }
    $Ok = New-Object Windows.Forms.Button
    $Ok.Text = $OkText
    $Ok.SetBounds(310, ($Top + 8), 190, 36)
    $Ok.FlatStyle = 'Flat'
    $Ok.FlatAppearance.BorderSize = 0
    $Ok.BackColor = $Orange
    $Ok.ForeColor = $Navy
    $Ok.DialogResult = 'OK'
    $Ask.Controls.Add($Ok)
    $Ask.AcceptButton = $Ok
    if ($Logo) {
        $Add = New-Object Windows.Forms.Button
        $Add.Text = if (Get-CompanyLogo) { 'Change company logo' } else { 'Add company logo' }
        $Add.SetBounds(20, ($Top + 8), 190, 36)
        $Add.Add_Click({
            $Pick = New-Object Windows.Forms.OpenFileDialog
            $Pick.Title  = 'Pick your company logo'
            $Pick.Filter = 'Pictures (*.png;*.jpg;*.jpeg;*.bmp;*.gif)|*.png;*.jpg;*.jpeg;*.bmp;*.gif'
            if ($Pick.ShowDialog($Ask) -ne 'OK') { return }
            try {
                $Old = [Drawing.Image]::FromFile($Pick.FileName)
                $Scale = [Math]::Min(1.0, [Math]::Min(800.0 / $Old.Width, 320.0 / $Old.Height))    # shrink big logos, keep the shape
                $Png   = New-Object Drawing.Bitmap $Old, ([Math]::Max(1, [int]($Old.Width * $Scale))), ([Math]::Max(1, [int]($Old.Height * $Scale)))
                $Old.Dispose()
                $Png.Save((Join-Path $PSScriptRoot 'Company.png'), [Drawing.Imaging.ImageFormat]::Png)
                $Add.Text = 'Logo added'
            }
            catch { [void](Say "That picture could not be used. $_" 'Warning') }
        })
        $Ask.Controls.Add($Add)
        $Tip = New-Object Windows.Forms.Label
        $Tip.Text = 'Best logo: a wide PNG, about 800 x 160, that looks good on white. Any size works, and big ones are shrunk to fit.'
        $Tip.Font = New-Object Drawing.Font('Segoe UI', 8.5)
        $Tip.ForeColor = [Drawing.ColorTranslator]::FromHtml('#4B5563')
        $Tip.SetBounds(20, ($Top + 50), 480, 34)
        $Ask.Controls.Add($Tip)
        $Top += 36
    }
    $Room = [Windows.Forms.Screen]::FromControl($Form).WorkingArea.Height - 50
    $Ask.AutoScroll = $Top + 58 -gt $Room    # small screen: scroll, so the button can always be reached
    $Ask.ClientSize = New-Object Drawing.Size($(if ($Ask.AutoScroll) { 540 } else { 520 }), [Math]::Min($Top + 58, $Room))
    if ($Ask.ShowDialog($Form) -ne 'OK') { return $false }
    foreach ($Name in $Boxes.Keys) { $Answers[$Name] = $Boxes[$Name].Text.Trim() }
    $true
}

function Show-Extract($Path) {    # extracts a self-extracting .exe to a folder they pick and says what is inside
    $In = Select-Folder "Pick where to extract $(Split-Path $Path -Leaf). A new folder is made inside." (Split-Path $Path)
    if (-not $In) { return }
    $To = $Base = Join-Path $In "$([IO.Path]::GetFileNameWithoutExtension($Path)) extracted"
    $Num = 1
    while (Test-Path -LiteralPath $To) { $Num++; $To = "$Base $Num" }    # never touch a folder that is already there
    $Form.Cursor = [Windows.Forms.Cursors]::WaitCursor
    try { Expand-Installer $Path $To } catch { $Problem = "$_" }
    $Form.Cursor = [Windows.Forms.Cursors]::Default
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

function Select-Installer($Title) {
    $Ask = New-Object Windows.Forms.OpenFileDialog
    $Ask.Title  = $Title
    $Ask.Filter = 'Installers (*.exe;*.msi)|*.exe;*.msi'
    if ($Ask.ShowDialog($Form) -eq 'OK') { $Ask.FileName }
}

function Open-Made($Made) { if ($Made) { Set-PackageFolder $Made; $script:JustMade = $true; Update-Window } }

function Start-Sandbox([switch]$Upgrade) {
    $Exe = "$env:windir\System32\WindowsSandbox.exe"
    if (-not (Test-Path $Exe)) { throw "Windows Sandbox is not turned on. It needs Windows Pro or Enterprise.`n`nSearch the Start menu for 'Turn Windows features on or off', tick Windows Sandbox and restart." }
    $Online = [Windows.Forms.MessageBox]::Show($Form, "Does this installer need the internet?`n`nNo is safer. With Yes, it can also reach your own network while the test runs.", 'MERO Deploy Studio', 'YesNo', 'Question', 'Button2') -eq 'Yes'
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

function Show-Editor {    # settings in boxes, extra steps in tabs, and the raw script one click away
    $Path = Join-Path $Folder $Pack.Script
    $Data = Read-Script $Path
    $Win  = New-Object Windows.Forms.Form
    $Win.Text = "Edit $($Pack.Script)"
    $Win.Icon = $Form.Icon
    $Win.StartPosition = 'CenterParent'
    $Win.ClientSize = New-Object Drawing.Size(860, 600)
    $Win.MinimumSize = New-Object Drawing.Size(876, 560)
    $Win.BackColor = [Drawing.ColorTranslator]::FromHtml('#FAFAF8')
    $Win.Font = New-Object Drawing.Font('Segoe UI', 9.5)

    $Tabs = New-Object Windows.Forms.TabControl
    $Tabs.SetBounds(14, 14, 832, 474)
    $Tabs.Anchor = 'Top, Bottom, Left, Right'
    $Win.Controls.Add($Tabs)

    # Settings: name, label, kind
    $Page = New-Object Windows.Forms.TabPage 'Settings'
    $Page.BackColor = $Win.BackColor
    $Page.AutoScroll = $true
    $Tabs.TabPages.Add($Page)
    $Boxes = @{}
    $Count = 0
    foreach ($Field in @('AppName', 'App name, as shown in Add or Remove Programs', 'text'), @('Version', 'Version you are deploying', 'text'), @('Branch', 'One release line only, such as 8.0 x64 (or blank)', 'text'),
                       @('Installer', 'Installer file, in the Files folder', 'text'), @('CloseApps', 'Apps to close, such as vlc (commas for more)', 'list'),
                       @('InstallArgs', 'Silent switch for an .exe, or properties for an .msi', 'text'), @('UninstallArgs', 'Silent switch to uninstall an .exe version', 'text'),
                       @('WarnSeconds', 'Minutes to warn the user (0 = no warning)', 'minutes'), @('MaxDefers', 'Times they can defer (0 = no Defer button)', 'number'), @('MaxMissed', 'Close anyway after this many missed warnings (0 = never)', 'number'),
                       @('DoneSeconds', 'Seconds to show the finished message (0 = none)', 'number'), @('WindowTitle', 'Title of the warning window', 'text'),
                       @('Transform', 'Transform (.mst) in the Files folder, for an .msi', 'text'),
                       @('Developer', 'Developer, shown in the script header', 'plain'),
                       @('RemoveOld', 'Remove older versions before installing', 'tick'), @('TrustOpenFolder', 'Run uninstallers that users can change (not safe)', 'tick'), @('FullMsiLog', 'Always write the full .msi log (only for testing)', 'tick')) {
        if (-not $Data.ContainsKey($Field[0])) { continue }    # an older script without this setting
        $Left = 18 + 402 * ($Count % 2)
        $Top  = 14 + 60 * [Math]::Floor($Count / 2)
        $Count++
        $Was = $Data[$Field[0]]
        if ($Field[2] -eq 'tick') {
            $Box = New-Object Windows.Forms.CheckBox
            $Box.Text = $Field[1]
            $Box.Checked = [bool]$Was
            $Box.SetBounds($Left, ($Top + 20), 380, 28)
        }
        else {
            $Label = New-Object Windows.Forms.Label
            $Label.Text = $Field[1]
            $Label.SetBounds($Left, $Top, 380, 20)
            $Page.Controls.Add($Label)
            $Box = New-Object Windows.Forms.TextBox
            $Box.Text = switch ($Field[2]) { 'list' { $Was -join ', ' } 'minutes' { [Math]::Round($Was / 60, 1) } default { "$Was" } }
            $Box.SetBounds($Left, ($Top + 21), 380, 26)
        }
        $Box.Tag = $Field[2]
        $Page.Controls.Add($Box)
        $Boxes[$Field[0]] = $Box
    }

    # Extra steps: one tab for each point in the script
    foreach ($Slot in $Slots | Where-Object { $Data.ContainsKey($_) }) {
        $Page = New-Object Windows.Forms.TabPage
        $Page.Text = @{ BeforeInstall = 'Before install'; AfterInstall = 'After install'; BeforeUninstall = 'Before uninstall'; AfterUninstall = 'After uninstall' }[$Slot]
        $Page.Name = $Slot
        $Box = New-Object Windows.Forms.TextBox
        $Box.Multiline = $true
        $Box.AcceptsReturn = $true
        $Box.WordWrap = $false
        $Box.ScrollBars = 'Both'
        $Box.Dock = 'Fill'
        $Box.Font = New-Object Drawing.Font('Consolas', 10.5)
        $Box.Text = $Data[$Slot]
        $Box.Select($Box.TextLength, 0)    # or Windows selects it all, and one key press would wipe it
        $Page.Controls.Add($Box)
        $Tabs.TabPages.Add($Page)
        $Boxes[$Slot] = $Box
    }

    $Pick = New-Object Windows.Forms.ComboBox
    $Pick.DropDownStyle = 'DropDownList'
    $Pick.SetBounds(14, 505, 330, 28)
    $Pick.Anchor = 'Bottom, Left'
    [void]$Pick.Items.Add('Add a common step...')
    foreach ($Job in $Jobs) { [void]$Pick.Items.Add($Job.Name) }
    $Pick.SelectedIndex = 0
    $Win.Controls.Add($Pick)

    $Hint = New-Object Windows.Forms.Label
    $Hint.Text = 'Pick a step and Studio writes the lines for you. Nothing changes until you press Save.'
    $Hint.ForeColor = [Drawing.ColorTranslator]::FromHtml('#4B5563')
    $Hint.SetBounds(14, 560, 560, 22)
    $Hint.Anchor = 'Bottom, Left'
    $Win.Controls.Add($Hint)

    $Raw = New-Object Windows.Forms.Button
    $Raw.Text = 'Open raw .ps1'
    $Raw.SetBounds(586, 500, 124, 36)
    $Keep = New-Object Windows.Forms.Button
    $Keep.Text = 'Save'
    $Keep.SetBounds(722, 500, 124, 36)
    $Keep.BackColor = $Orange
    $Keep.ForeColor = $Navy
    $Seek = New-Object Windows.Forms.Button
    $Seek.Text = 'Look up switch'
    $Seek.SetBounds(450, 500, 124, 36)
    $Seek.Add_Click({
        $Exe = Join-Path (Join-Path $Folder 'Files') "$($Boxes.Installer.Text)".Trim()
        if ($Exe -notlike '*.exe' -or -not (Test-Path -LiteralPath $Exe)) { [void](Say 'This looks up the silent switch of an .exe installer in the Files folder.'); return }
        $New = Get-OnlineSwitch $Exe $Boxes.AppName.Text $Boxes.Version.Text
        if ($New) { $Boxes.InstallArgs.Text = $New; $Tabs.SelectedIndex = 0 }
    })
    foreach ($B in $Seek, $Raw, $Keep) { $B.FlatStyle = 'Flat'; $B.Anchor = 'Bottom, Right'; $Win.Controls.Add($B) }
    $Keep.FlatAppearance.BorderSize = 0

    $Pick.Add_SelectedIndexChanged({
        if ($Pick.SelectedIndex -lt 1) { return }
        $Job  = $Jobs[$Pick.SelectedIndex - 1]
        $Pick.SelectedIndex = 0
        try {
            $File = $null
            $Ans  = @{}
            if ($Job.Name -eq 'Remove the desktop shortcut') { $Ans.Text = $Boxes.AppName.Text.Trim() }    # usually the same name
            if ($Job.Pick) {
                $Ask = New-Object Windows.Forms.OpenFileDialog
                $Ask.Title  = $Job.Name
                $Ask.Filter = $Job.Pick
                if ($Ask.ShowDialog($Win) -ne 'OK') { return }
                $File = $Ask.FileName
            }
            if ($Job.PickFolder) { $File = Select-Folder $Job.Name $Folder; if (-not $File) { return } }
            if (($Job.Name -like '*every user*' -or $Job.Name -eq 'Copy a config or licence file') -and [IO.File]::ReadAllText($Path) -notmatch 'function Copy-ToFolder') { throw 'This script was made by an older Studio and cannot do that. Press More, then Update to a new version, to move it to the latest script. Then add this step.' }
            if ($Job.Ask -and -not (Show-Question $Job.Name $Job.Ask $Ans 'Add this step')) { return }
            $Lines = @(New-Step $Job $Ans $File) -join "`r`n"
            $Box   = $Boxes[$Job.Slot]
            $Box.Text = "$($Box.Text.TrimEnd())`r`n$Lines".Trim()
            $Box.Select($Box.TextLength, 0)
            $Tabs.SelectedTab = $Tabs.TabPages[$Job.Slot]
        }
        catch { [void](Say "$_" 'Warning') }
    })

    $SaveAll = {    # returns true if it saved
        try {
            $New = @{}
            foreach ($Name in $Boxes.Keys) {
                $Box = $Boxes[$Name]
                if ($Name -in $Slots) { $New[$Name] = $Box.Text; continue }
                $New[$Name] = switch ($Box.Tag) {
                    'tick'  { if ($Box.Checked) { '$true' } else { '$false' } }
                    'list'  { $All = @($Box.Text -split ',' | ForEach-Object { $_.Trim() -replace '\.exe$' } | Where-Object { $_ }); if ($All) { ($All | ForEach-Object { Quote $_ }) -join ',' } else { "''" } }
                    'text'  { Quote $Box.Text }
                    'plain' { $Box.Text }
                    default {
                        $Num = 0.0
                        if (-not [double]::TryParse($Box.Text.Trim(), [ref]$Num) -or $Num -lt 0) { throw 'Minutes, deferrals and seconds must be numbers, 0 or more.' }
                        "$([int]($Num * $(if ($Box.Tag -eq 'minutes') { 60 } else { 1 })))"
                    }
                }
            }
            Assert-Setting $(if ($Boxes.Version.Text.Trim()) { @{ Version = $Boxes.Version.Text; Branch = "$($Boxes.Branch.Text)" } } else { @{ Branch = "$($Boxes.Branch.Text)" } })
            Write-Script $Path $New
            Update-Detection $Boxes.AppName.Text.Trim() $Boxes.Version.Text.Trim() "$($Boxes.Branch.Text)".Trim()
            $true
        }
        catch { [void](Say "Not saved. $_" 'Warning'); $false }
    }
    $Keep.Add_Click({ if (& $SaveAll) { $Win.DialogResult = 'OK' } })
    $Raw.Add_Click({
        $Reply = Say 'Save your changes here before opening the raw script?' 'Question' 'YesNoCancel'
        if ($Reply -eq 'Cancel') { return }
        if ($Reply -eq 'Yes' -and -not (& $SaveAll)) { return }
        Open-RawScript $Path
        $Win.DialogResult = 'OK'
    })
    if ($Win.ShowDialog($Form) -eq 'OK') { $script:Previous = @(Get-Problem); Update-Window }
}

function Select-Folder($Text, $Start) {
    $Pick = New-Object Windows.Forms.FolderBrowserDialog
    $Pick.Description  = $Text
    $Pick.SelectedPath = if ($Start) { $Start } else { Join-Path $env:USERPROFILE 'Downloads' }
    if ($Pick.ShowDialog($Form) -eq 'OK') { $Pick.SelectedPath }
}

# ---- More menu: words, what it needs (Pack, Installer or nothing), what it does ----
$MoreItems = @(
    @('Update to a new version...', 'Installer', { $Path = Select-Installer "Pick the new installer for $($Pack.App)"; if ($Path) { Open-Made (Show-NewPackage $Path $true) } }),
    @('Make a removal package...', '', {
        $Set = @{ AppName = "$($Pack.App)"; Branch = "$($Pack.Set.Branch)"; UninstallArgs = "$($Pack.Set.UninstallArgs)"; CloseApps = ($Pack.Set.CloseApps -join ', '); Developer = Get-Developer }
        $Fields = @('AppName', 'App to remove, as shown in Add or Remove Programs'), @('Branch', 'Keep to one release line, such as 8.0 x64, for .NET, Python or Java (blank = every version)'), @('UninstallArgs', 'Silent switch to uninstall an .exe version'), @('CloseApps', 'Process to close, such as vlc (commas for more than one)'), @('Developer', 'Developer, for the script header (remembered for next time)')
        if (-not (Show-Question 'Removal package' $Fields $Set 'Choose where to save')) { return }
        Save-Developer $Set.Developer
        $In = Select-Folder 'Pick where to put the removal package' $Folder
        if ($In) {
            $New = New-RemovalPackage $Set $In
            if ($Pack.Remove) { Copy-Custom $New }    # the same package made again, so keep what you changed
            Open-Made $New
        }
    }),
    @('-'),
    @('Test an upgrade in Sandbox...', 'Pack', { Start-Sandbox -Upgrade }),
    @('Make Install and Uninstall files', 'Pack', { $Made = @(New-RunFile $Folder); Start-Process explorer.exe "/select,`"$($Made[0])`""; [void](Say "Made $(($Made | Split-Path -Leaf) -join ' and ').`n`nDouble-click one to run the script on this PC. It really installs or removes $($Pack.App).") }),
    @('Extract the installer...', 'Installer', {
        $Exe = $Pack.Installer.FullName
        if (Get-SelfExtractor $Exe) { [void](Show-Extract $Exe) } else { [void](Say "$($Pack.Installer.Name) is not a self-extracting archive that Studio knows (7-Zip, WinRAR, WinZip or cabinet), so there is nothing to extract.") }
    }),
    @('Add a transform (.mst)...', 'Msi', {
        $File = Join-Path $Folder $Pack.Script
        if (-not (Read-Script $File).ContainsKey('Transform')) { throw 'This script was made by an older Studio and cannot use a transform. Press More, then Update to a new version, and pick the same .msi to move it to the latest script.' }
        $Ask = New-Object Windows.Forms.OpenFileDialog
        $Ask.Title  = "Pick the transform for $($Pack.Installer.Name)"
        $Ask.Filter = 'Transforms (*.mst)|*.mst'
        if ($Ask.ShowDialog($Form) -ne 'OK') { return }
        $To = Join-Path $Pack.Installer.DirectoryName (Split-Path $Ask.FileName -Leaf)
        if ($Ask.FileName -ne $To) { Copy-Item -LiteralPath $Ask.FileName $To -Force }
        Write-Script $File @{ Transform = Quote (Split-Path $To -Leaf) }
        Update-Window
    }),
    @('Make a transform from the settings', 'Settings', {
        $File = Join-Path $Folder $Pack.Script
        if (-not (Read-Script $File).ContainsKey('Transform')) { throw 'This script was made by an older Studio and cannot use a transform. Press More, then Update to a new version, and pick the same .msi to move it to the latest script.' }
        $Was  = "$((Read-Script $File).InstallArgs)"
        $Dir  = $Pack.Installer.DirectoryName
        $Base = if ($Pack.Set.Transform) { Join-Path $Dir $Pack.Set.Transform }
        if ($Base -and -not (Test-Path -LiteralPath $Base)) { throw "The transform $($Pack.Set.Transform) is not in the Files folder. Put it back, or clear the Transform box first." }
        $Name = "$($Pack.App -replace '\W').mst"
        New-MsiTransform $Pack.Installer.FullName $Was (Join-Path $Dir $Name) $Base    # Busy shows what went wrong, if anything
        $Left = ([regex]::Replace($Was, '(?<!\w)[A-Z][A-Z0-9_]*=("[^"]*"|\S+)', '') -replace '\s+', ' ').Trim()
        Write-Script $File @{ Transform = Quote $Name; InstallArgs = Quote $Left }
        Update-Window
        [void](Say "Made $Name in the Files folder and set the script to apply it.`n`nIt holds: $Was$(if ($Base) { "`nand everything that was in $($Pack.Set.Transform)" })`n`nThose settings were taken out of the install box, because the transform now carries them.")
    }),
    @('Make old version remediation...', '', {
        $Set = @{ AppName = "$($Pack.App)"; Version = "$($Pack.Version)"; Branch = "$($Pack.Set.Branch)"; UninstallArgs = "$($Pack.Set.UninstallArgs)"; CloseApps = ($Pack.Set.CloseApps -join ', '); NeedNew = 'Yes'; ReportOnly = 'Yes'; Developer = Get-Developer }
        $Fields = @('AppName', 'App name, as shown in Add or Remove Programs'), @('Version', 'Remove anything older than this version'), @('Branch', 'Keep to one release line, such as 8.0 x64, for .NET, Python or Java (blank = every version)'), @('UninstallArgs', 'Silent switch to uninstall an .exe version'),
                  @('CloseApps', 'Wait while this is open, such as vlc (commas for more than one)'), @('NeedNew', 'Only on PCs that already have the new version (Yes or No)'),
                  @('ReportOnly', 'Report only to start with, change nothing (Yes or No)'), @('Developer', 'Developer, for the script header (remembered for next time)')
        if (-not (Show-Question 'Remove old versions with Intune Remediations' $Fields $Set 'Make the scripts')) { return }
        Save-Developer $Set.Developer
        $To = if ($Pack) { Join-Path (Get-RemediationFolder) 'Old versions' } else { $In = Select-Folder 'Pick where to put the scripts' $Folder; if (-not $In) { return }; Join-Path $In "Remediation $($Set.AppName -replace '[\\/:*?"<>|]')" }
        $Dir = New-OldRemoval $Set $To
        Start-Process explorer.exe "`"$Dir`""
        [void](Say "Made Detect.ps1, Remediate.ps1 and How to use in Intune.txt.`n`n$(if ($Set.ReportOnly -like 'n*') { 'It WILL remove old versions as soon as you assign it. Start with a pilot group.' } else { 'It starts in report only, so it changes nothing until you say so. The text file has the steps.' })")
    }),
    @('Make per-user removal scripts', 'Pack', { $Dir = New-UserRemoval; Start-Process explorer.exe "`"$Dir`""; [void](Say "Made Detect.ps1 and Remediate.ps1 for copies of $($Pack.App) that users installed for themselves.`n`nIn Intune, add them under Remediations and turn on 'Run this script using the logged-on credentials'.") }),
    @('Check a folder of packages...', '', { $Pick = Select-Folder 'Pick the folder that holds your packages' $Folder; if ($Pick) { Open-Whole $Pick } }),
    @('-'),
    @('Copy details for Intune', 'Pack', { [Windows.Forms.Clipboard]::SetText((Get-IntuneText)); [void](Say 'Copied. Paste them into Notepad, or straight into Intune.') }),
    @('Save this report...', 'Folder', {
        $Ask = New-Object Windows.Forms.SaveFileDialog
        $Ask.Filter   = 'Web page (*.html)|*.html'
        $Ask.FileName = "$(if ($Pack) { Get-PackageName } else { 'Folder' }) check $(Get-Date -Format 'yyyy-MM-dd').html"
        if ($Ask.ShowDialog($Form) -eq 'OK') { Set-Content -LiteralPath $Ask.FileName $Html -Encoding UTF8; Start-Process $Ask.FileName }
    }),
    @('Open the package folder', 'Pack', { Start-Process explorer.exe "`"$Folder`"" })
)

function Get-TransformNote {    # why there is no transform to make, or nothing if there is one
    if ($Pack.Installer.Extension -ne '.msi') { return 'only for an .msi' }
    $Now = try { Read-Script (Join-Path $Folder $Pack.Script) } catch { $Pack.Set }    # as saved right now
    if ($Now.InstallArgs -cmatch '(?<!\w)[A-Z][A-Z0-9_]*=') { return }
    if ($Now.Transform) { "already using $($Now.Transform)" } else { 'not needed, no settings in the install box' }
}

function Open-Whole($Path) {
    if (-not (Find-Package $Path)) { throw 'There are no MERO Deploy packages in that folder.' }
    $script:Whole  = $Path
    $script:Folder = $Path
    Update-Window
}

$Menu = New-Object Windows.Forms.ContextMenuStrip
$Menu.Font = New-Object Drawing.Font('Segoe UI', 10)
$Menu.ShowImageMargin = $false
foreach ($One in $MoreItems) {
    $Item = $Menu.Items.Add($One[0])    # '-' makes a line
    if ($One.Count -lt 3) { continue }
    $Item.Tag = $One
    $Item.Add_Click({ Busy $More 'Working...' $this.Tag[2] })
}
$Menu.Add_Opening({
    foreach ($Item in $Menu.Items) {
        $Note = if ($Item.Tag -and $Item.Tag[1] -eq 'Settings' -and $Pack) { Get-TransformNote } elseif (-not $Pack) { 'no package open' }
        if ($Item.Tag -and $Item.Tag[1] -eq 'Settings') { $Item.Text = $Item.Tag[0] + $(if ($Note -and $Pack) { " ($Note)" }) }    # says why it is grey
        if ($Item.Tag) { $Item.Enabled = switch ($Item.Tag[1]) { 'Pack' { [bool]$Pack } 'Installer' { [bool]$Pack.Installer } 'Msi' { $Pack.Installer.Extension -eq '.msi' } 'Settings' { -not $Note } 'Folder' { [bool]$Folder } default { $true } } }
    }
})

# ---- Buttons, right to left ----
$More = New-Button 'More' { $Menu.Show($More, (New-Object Drawing.Point 0, 0), 'AboveRight') }
$Recipe = New-Button 'Recipe' {
    Busy $Recipe 'Writing...' {
        $Ans = Get-RecipeAnswer
        $Fields = @('Company', 'Company'), @('PreparedBy', 'Prepared by'), @('Vendor', 'Vendor'), @('Arch', 'Architecture'), @('Owner', 'App owner'), @('Licence', 'Licence'),
                  @('Needs', 'Anything it needs installed first'), @('Notes', 'Known quirks and how they were handled', 80)
        if (Show-Question "Recipe - $($Pack.Name)" $Fields $Ans 'Make the recipe' -Logo) { Start-Process (New-Recipe $Ans) }
    }
}
$Wrap = New-Button 'Wrap for Intune' {
    if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'IntuneWinAppUtil.exe')) -and
        (Say "Wrapping needs Microsoft's Win32 Content Prep Tool, which is not here yet.`n`nDownload it from Microsoft's GitHub and keep it beside Studio?" 'Question' 'YesNo') -ne 'Yes') { return }
    Busy $Wrap 'Wrapping...' {
        Test-Package                       # check again, in case something changed
        if ($Fails) { Update-Window; throw 'Something has changed and there is now a problem to fix.' }
        $File = New-IntunePackage
        Start-Process explorer.exe "/select,`"$File`""
        [void](Say "Done. $(Split-Path $File -Leaf) is ready to upload.`n`nThe check report and Intune details are in the same folder.")
    }
} $true
$Sandbox = New-Button 'Test in Sandbox' { Busy $Sandbox 'Opening...' { Start-Sandbox -Upgrade:([bool]$Pack.Remove) } }
$Again = New-Button 'Check package' { if (-not $Whole) { $script:Previous = @(Get-Problem) }; Busy $Again 'Checking...' { Update-Window } }
$Edit  = New-Button 'Edit script' { Busy $Edit 'Editing...' { Show-Editor } }
$Open  = New-Button 'Open package' {
    Busy $Open 'Opening...' {
        $Pick = Select-Folder 'Pick a package folder, or a folder that holds several' $Folder
        if (-not $Pick) { return }
        $All = @(Find-Package $Pick)
        if ($All.Count -gt 1) { Open-Whole $Pick } else { Set-PackageFolder $(if ($All.Count -eq 1) { $All[0] } else { $Pick }); Update-Window }
    }
}
$New   = New-Button 'New package' {
    Busy $New 'Creating...' {
        $Path = Select-Installer 'Pick the installer'
        if ($Path) { Open-Made (Show-NewPackage $Path) }
    }
}

$Form.Add_Shown({ $Form.Refresh(); Update-Window })
[void]$Form.ShowDialog()
