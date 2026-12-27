<#
.SYNOPSIS
    MERO Deploy - APPNAME
.DESCRIPTION
    A simple take on PSAppDeployToolkit. Installs or uninstalls APPNAME.
    Shows the user a warning window with your logo, lets them defer up to 3 times, closes the app, runs the installer, checks the result and
    writes a log to C:\Windows\Logs\Software.

    Layout:     MERO-Deploy-App.ps1
                Logo.png                    (optional)
                Files\INSTALLER
    Install:    powershell.exe -ExecutionPolicy Bypass -File MERO-Deploy-App.ps1
    Uninstall:  powershell.exe -ExecutionPolicy Bypass -File MERO-Deploy-App.ps1 -Mode Uninstall
    Silent:     add -Silent to either command - no windows, the app is closed straight away
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           TODAY
    Version:        4.5
#>

param([ValidateSet('Install','Uninstall')][string]$Mode = 'Install', [switch]$Silent)

# ---- Settings ----
$AppName       = 'App'                 # name as shown in Add/Remove Programs
$Installer     = 'app.exe'             # file in the Files folder (.exe or .msi)
$Version       = ''                    # e.g. '3.0.24' = skip the install if this version or newer is there ('' = always install)
$Branch        = ''                    # keep to one release line, e.g. '8.0' or '8.0 x64', for apps that sit side by side ('' = every version)
$InstallArgs   = '/S'                  # silent switch for an .exe, or extra properties for an .msi
$UninstallArgs = '/S'                  # silent switch for an .exe uninstaller
$Transform     = ''                    # .mst file in the Files folder to apply to an .msi ('' = none)
$CloseApps     = 'app'                 # process names to close, e.g. 'vlc','other'
$RemoveOld     = $false                # $true = remove every installed version before installing
$GoBack        = $false                # $true = put exactly this version on, and take a newer one off first. Not for apps that update themselves
$TrustOpenFolder = $false              # $true = run an app's uninstaller as System even if ordinary users can change it, or it runs a script
$RemoveOnly    = $false                # $true = this package only takes the app off
$WarnSeconds   = 900                   # warning shown before closing, 900 = 15 minutes (0 = no warning)
$DoneSeconds   = 60                    # 'finished' message shown if the app was closed (0 = no message)
$MaxDefers     = 3                     # times a user can defer (0 = no Defer button)
$MaxMissed     = 0                     # close the app anyway after this many warnings nobody answered (0 = never)
$FullMsiLog    = $false                # $true = always write the full .msi log, to find out why an install fails. It can hold keys and passwords, so only for testing
$WaitMinutes   = 40                    # longest to wait for everything it runs, all together
$DeferCode     = 1602                  # exit code returned to Intune when the user defers
$Logo          = 'Logo.png'            # logo on the warning window, beside this script ('' = none)
$WindowTitle   = 'Software update'     # title of the warning window
$OkCodes       = 0, 1641, 3010         # exit codes treated as success

# ---- Your own steps (optional) ----
# Add extra lines between the braces, e.g. a prerequisite or a config file.
# Run 'file' 'switches' starts a program, waits for it and checks its exit code.
$BeforeInstall   = {
    # Run "$PSScriptRoot\Files\VC_redist.x64.exe" '/install /quiet /norestart'
}
$AfterInstall    = {
    # Copy-Item "$PSScriptRoot\Files\settings.ini" 'C:\Program Files\App' -Force
}
$BeforeUninstall = {
}
$AfterUninstall  = {
    # Remove-Folder 'C:\ProgramData\App'
}

# ---- Script ----
if ($RemoveOnly) { $Mode = 'Uninstall' }
if ($env:PROCESSOR_ARCHITEW6432) {     # relaunch in 64-bit PowerShell
    $Quiet = if ($Silent) { '-Silent' }
    & "$env:windir\sysnative\WindowsPowerShell\v1.0\powershell.exe" -ExecutionPolicy Bypass -File $PSCommandPath -Mode $Mode $Quiet
    exit $LASTEXITCODE
}

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Run this as administrator. Intune does that for you by running it as System.' -ForegroundColor Yellow
    Start-Sleep 15                     # long enough to read it
    exit 1
}

$LogDir = "$env:windir\Logs\Software"
New-Item $LogDir -ItemType Directory -Force | Out-Null
$LogFile = "$LogDir\$($AppName -replace '\W','_')_$Mode.log"
if ((Get-Item $LogFile -ErrorAction SilentlyContinue).Length -gt 5MB) { Remove-Item $LogFile -Force }
Start-Transcript $LogFile -Append -Force | Out-Null    # adds to the last one, so deferrals stay in the log
function Protect-Log($File) { icacls $File /inheritance:r /grant '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null }    # only administrators can read it, in case it holds something private
Protect-Log $LogFile
$Code    = 0
$LastCode = 0
$Until   = $null
$Removed = $false
if ($Silent) { $WarnSeconds = 0; $DoneSeconds = 0; Write-Host 'Silent - no warning, no defer, no finished message' }

function Finish($ExitCode) {
    if ($Mode -eq 'Install' -and $Removed -and $ExitCode -notin $OkCodes) { Write-Host "WARNING: the old $AppName was removed, but the new one did not install" }
    Write-Host "Finished with exit code $ExitCode"
    Stop-Transcript | Out-Null
    exit $ExitCode
}

function Hide-Value($Text) {            # a command line, as it is safe to write in a log. Every value is hidden unless it is known to be harmless: a common switch, a setting on the list below, a setting in capitals that is yes, no, true, false, 0 or 1, a full path or a product code. So a password or key never shows, whatever it is called
    $Switch = '^(s|q[nbr]?|quiet|silent|verysilent|sp-|suppressmsgboxes|norestart|forcerestart|promptrestart|passive|exenoui|exebasicui|install|uninstall|repair|update|modify|i|x|a|y|nocancel|noicons|(no|force)?closeapplications|(no)?restartapplications|allusers|currentuser|removeonly|runfromtemp|force|wait|nowait|log|l\*v?|l0x[0-9a-f]{4}|accept-?eula)$'
    $Known  = '^(INSTALLLEVEL|ALLUSERS|REBOOT|REBOOTPROMPT|INSTALLDIR|TARGETDIR|APPDIR|INSTALLLOCATION|INSTALLFOLDER|ADDLOCAL|ADDDEFAULT|ADDSOURCE|REMOVE|REINSTALL|REINSTALLMODE|TRANSFORMS|MSIINSTALLPERUSER|MSIRESTARTMANAGERCONTROL|MSIRMSHUTDOWN|ARPSYSTEMCOMPONENT|ARPNOMODIFY|ARPNOREMOVE|ARPNOREPAIR|LIMITUI|ROOTDRIVE|DIR|D|LOG|LANG|LANGUAGE|TASKS|MERGETASKS|COMPONENTS|TYPE|GROUP|_\?)$'
    [regex]::Replace("$Text", '(?:[^\s"]+|"[^"]*")+', {
        param($M)
        $T = $M.Value
        if ($T -match '^[/-]{1,2}([\w*-]+)$' -and $Matches[1] -match $Switch) { return $T }
        if ($T -match '^"?([A-Za-z]:\\|\$PSScriptRoot\\)[^"]*"?$' -or $T -match '^\{[0-9A-Fa-f-]{36}\}$' -or $T -match '^[/-][A-Za-z]"[A-Za-z]:\\[^"]*"$') { return $T }
        if ($T -match '^([/-](?:v|sp))"(.*)"$') { $Lead = $Matches[1]; $In = $Matches[2]; return "$Lead`"$(Hide-Value $In)`"" }    # switches handed on to an .msi inside
        if ($T -match '^([/-]{0,2}[\w.?-]+?)[=:](.*)$') {    # NAME=value. An unknown name is hidden too, because a password can have = in it
            $N = $Matches[1]; $V = $Matches[2]
            if ($N.TrimStart('/', '-') -match $Known -or ($N -cmatch '^[A-Z][A-Z0-9_]+$' -and $V.Trim('"') -match '^(0|1|yes|no|true|false)$')) { return $T }
        }
        '***'
    })
}

function Run($Exe, $Arguments) {
    Write-Host "Running: $Exe $(Hide-Value $Arguments)"
    $More  = if ($Arguments) { @{ ArgumentList = $Arguments } } else { @{} }
    $Began = Get-Date
    if (-not $Until) { $script:Until = $Began.AddMinutes($WaitMinutes) }    # one time limit for the whole job
    $p = Start-Process $Exe @More -PassThru -WindowStyle Hidden
    if (-not $p) { Write-Host 'It could not be started'; Finish 1 }
    $null  = $p.Handle                 # or the exit code cannot be read later
    $Tree  = @($p.Id)
    $Ended = $null
    $Quiet = @($CloseApps) + 'conhost', 'WerFault'    # the app itself may have been opened by its installer
    while ($true) {                    # wait for it and for anything it started, but not for ever
        $Left = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.CreationDate -ge $Began.AddSeconds(-2) -and ($_.ProcessId -in $Tree -or $_.ParentProcessId -in $Tree) })
        $Tree = @($Tree + $Left.ProcessId | Select-Object -Unique)
        $Left = @($Left | Where-Object { $_.ProcessId -ne $p.Id -and ($_.Name -replace '\.exe$') -notin $Quiet })
        if ($p.HasExited) {
            if (-not $Left) { break }
            if (-not $Ended) { $Ended = Get-Date }
            $Busy = @($Left | Where-Object { $_.Name -match 'setup|install|msiexec|^(un_|au_|is-)|\.tmp$' -or "$($_.ExecutablePath)" -match '\\Temp\\' -or "$($_.ExecutablePath)" -like (Join-Path $PSScriptRoot '*') })    # still installing. Anything else is a helper or updater that stays open
            if (((Get-Date) - $Ended).TotalMinutes -ge $(if ($Busy) { 10 } else { 1 }) -or (Get-Date) -ge $Until) { Write-Host "Carried on, but these are still running: $($Left.Name -join ', ')"; break }
        }
        elseif ((Get-Date) -ge $Until) { Write-Host "Not finished after $WaitMinutes minutes, so it may be waiting for a click. It is still running: $($p.Id) $Exe"; Finish 1460 }
        Start-Sleep 2
    }
    Write-Host "Exit code: $($p.ExitCode)"
    $script:LastCode = $p.ExitCode
    if ($p.ExitCode -notin $OkCodes) { Finish $p.ExitCode }
    if ($p.ExitCode -in 1641, 3010) { $script:Code = $p.ExitCode }    # tell Intune a restart is needed
}

# ---- Matching (Studio puts these two in the detection and remediation scripts too) ----
function Get-Ver($Text) {              # the first version number in some text, as four parts padded with zeros. That way 3.0 is the same as 3.0.0.0, and a part of any length compares correctly
    $Part = @(if ("$Text" -replace ',\s*', '.' -match '\d+(\.\d+)*') { $Matches[0] -split '\.' }) + 0, 0, 0, 0
    -join ($Part[0..3] | ForEach-Object { "$_".TrimStart('0').PadLeft(40, '0') })
}

function Test-AppName($One, $Name, $Branch) {    # is this Add or Remove Programs entry the app? Only a version, (x64) and the like may follow the name. If in doubt, it is not
    $Name = "$Name".Trim(' -')
    $Full = "$($One.DisplayName)"
    foreach ($Odd in @('^Anaconda[^(]*$', '\(Python [\d.]+ ((?:64|32)-bit)\)$', '($1)'), @('^QGIS$', " '[^']{1,40}'$", ''), @('^MySQL Workbench$', ' CE$', ''), @('^MongoDB$', ' 2008R2Plus SSL', '')) { if ($Name -match $Odd[0]) { $Full = $Full -replace $Odd[1], $Odd[2] } }    # these put more words in their names: Anaconda3 2022.10 (Python 3.9.13 64-bit), QGIS 3.44.4 'Solothurn', MySQL Workbench 8.0 CE, MongoDB 8.0.11 2008R2Plus SSL (64 bit)
    if (-not $Name -or $Full.Length -gt 300) { return $false }    # a very long name could keep this busy for ever
    $Word = '(?>(?:x64|x86|amd64|arm64|64-bit|32-bit)\s+edition|v?\d[\w.+-]*|version|release|build|update|bit|x64|x86|amd64|arm64|win32|win64|user|system|[a-z]{2}-[a-z]{2})(?![\w])'
    if ($Full -notmatch "^$([regex]::Escape($Name))(?>\s*\([\s,_-]*$Word(?>[\s,_-]+$Word)*\s*\)|[\s,_-]+$Word)*[\s,_-]*$") { return $false }
    $Rest = $Full.Substring($Name.Length) -replace '(32|64)[\s-]?bit'
    foreach ($Num in [regex]::Matches($Rest, '(?i)(version|release|build|update)?(?<!\d)[\s,_(-]+v?(\d+)(?![\w.])')) {    # a lone number is only a version if Windows says so. Contoso 365 is another product
        if (-not $Num.Groups[1].Success -and "$($One.DisplayVersion)" -notmatch "^0*$($Num.Groups[2].Value)(\.|$)") { return $false }
    }
    $Line, $Arch = "$Branch".Trim() -split '\s+'
    if ($Line -and "$($One.DisplayVersion)." -notlike "$Line.*") { return $false }
    if (-not $Arch) { return $true }
    $Is = if ($Full -match 'arm64') { 'arm64' } elseif ($Full -match 'x64|amd64|win64|x86_64|64[\s-]?bit') { 'x64' } elseif ($Full -match 'x86|win32|32[\s-]?bit' -or "$($One.PSPath)" -like '*WOW6432Node*') { 'x86' }
    $Is -eq $Arch                      # it has to say so. No label means it is left alone
}

function Get-OneUser {                 # copies that one user, or System, has just for themselves
    Get-ItemProperty 'Registry::HKEY_USERS\*\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { Test-AppName $_ $AppName $Branch }
}

function Get-Near {                    # programs that start with the same name but do not match, to say so in the log
    Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                     'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { "$($_.DisplayName)" -match "^$([regex]::Escape("$AppName".Trim()))(?!\w)" -and -not (Test-AppName $_ $AppName) }
}

function Get-App {
    Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                     'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { Test-AppName $_ $AppName $Branch }
}

function Test-Open($Path, [string]$Arguments, [switch]$Above, $Also) {    # true unless only Windows and administrators can change this program and every folder above it. -Above = look only at the folders above. $Also = one more person to trust. If in doubt, true
    $Trusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464') + @($Also | Where-Object { $_ })    # System, Administrators, TrustedInstaller
    if ($Path -match '(^|[\\/])\.\.([\\/]|$)') { return $true }
    if ($Above -and -not ($Path -match '^([A-Za-z]:\\|/)' -and (Split-Path $Path))) { return $true }
    if (-not $Above) {
        if ($Path -notmatch '^[A-Za-z]:\\') { $Path = Join-Path "$env:windir\System32" $Path }
        # If it runs another file, that has to be safe too. This is any launcher, not only the ones named here
        $Runs   = '\.(bat|cmd|ps1|psm1|vbs|vbe|js|jse|mjs|cjs|wsf|wsh|hta|jar|py|pyw|pyz|pl|rb|lua|php|tcl|au3|a3x|ahk|dll|ocx|cpl|inf|isu|iss|msi|msp|mst|scr|exe)$'
        $Launch = (Split-Path $Path -Leaf) -match '^(cmd|powershell|pwsh|wscript|cscript|mshta|rundll32|regsvr32|msiexec|javaw?|python[\d.]*w?|pyw?|forfiles|conhost|installutil|isuninst|node|perl|ruby|php|bash|wsl|msbuild|wmic|mmc|control|hh|schtasks|pcalua|autoit3|autohotkey\w*)(\.exe)?$'
        $Full   = '[A-Za-z]:[\\/][^"*?<>|,]+?\.\w{2,10}(?=["''\s,;)&]|$)'
        $Files  = @([regex]::Matches($Arguments, $Full) | ForEach-Object { $_.Value.Replace('/', '\') } | Where-Object { $Launch -or $_ -match $Runs })
        $Rest   = [regex]::Replace($Arguments, $Full, ' ')
        if ($Launch -and (-not $Files -or $Rest -match '[A-Za-z]:[\\/]|\\\\|%\w+%|\$\w+')) { return $true }    # it does not say which file, or not in a way that can be followed
        foreach ($Word in $Rest -split '[\s"'',;=()&]+') { if ($Word -match $Runs) { return $true } }          # a file with no full path, or on another PC
        foreach ($File in $Files) { if (Test-Open $File -Also $Also) { return $true } }
    }
    $At   = if ($Above) { Split-Path $Path } else { $Path }
    $Mask = if ($Above) { 0x500D0040 } else { 0x500D0046 }    # to write, add, delete or take over
    $Step = 0
    while ($At) {
        try {
            if ("$((Get-Item -LiteralPath $At -Force -ErrorAction Stop).Attributes)" -match 'ReparsePoint') { return $true }
            $Acl = Get-Acl -LiteralPath $At -ErrorAction Stop
            if ("$($Acl.GetOwner([Security.Principal.SecurityIdentifier]))" -notin $Trusted) { return $true }
            foreach ($Rule in $Acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
                if ("$($Rule.IdentityReference)" -notin $Trusted -and "$($Rule.AccessControlType)" -eq 'Allow' -and "$($Rule.PropagationFlags)" -notmatch 'InheritOnly' -and ([int]$Rule.FileSystemRights -band $Mask)) { return $true }
            }
        } catch { return $true }
        if ($Step -ge 1) { $Mask = 0x500D0040 }    # higher up than its own folder, only swapping a folder matters
        $Step++
        $At = Split-Path $At
    }
    $false
}

function Remove-App($UpTo, [switch]$Check, [switch]$Newer) {           # $UpTo = only this version and older. Newer ones, and any that do not say, are left alone. -Newer = only the ones newer than it
    function Get-Target { Get-App | Where-Object { -not $UpTo -or ("$($_.DisplayVersion)" -match '\d' -and (Get-Ver $_.DisplayVersion) -gt (Get-Ver '') -and $(if ($Newer) { (Get-Ver $_.DisplayVersion) -gt $UpTo } else { (Get-Ver $_.DisplayVersion) -le $UpTo })) } }
    $Found = @(Get-Target)
    if ($Found -and -not $Check) { Write-Host "Removing: $(($Found | ForEach-Object { "$($_.DisplayName) [$($_.DisplayVersion)]" }) -join ', ')" }
    foreach ($App in $Found) {
        if (-not (Test-Path -LiteralPath $App.PSPath)) { continue }    # already went with the one before it
        $Line = "$($App.UninstallString)"
        if (($App.WindowsInstaller -eq 1 -or $Line -match 'msiexec') -and "$($App.PSChildName) $Line" -match '(\{[0-9A-F-]{36}\})') { if ($Check) { continue }; Run 'msiexec.exe' "/x $($Matches[1]) /qn /norestart"; $script:Removed = $true; continue }
        $Own = $UninstallArgs
        if (-not $Own) { $Line = "$($App.QuietUninstallString)" }    # no switch set, so only use the app's own silent command
        if ($Line -match '^"([^"]+)"\s*(.*)$' -or $Line -match '^(.+?\.exe)\s*(.*)$') {
            $Exe = $Matches[1]; $Opt = "$($Matches[2]) $Own".Trim()
            if (-not $TrustOpenFolder -and (Test-Open $Exe $Opt)) { Write-Host "Not run: $Exe. Ordinary users may be able to change it or a folder above it, it runs another file, or it could not be checked, so it is not safe to run as System. Fix the permissions, or set `$TrustOpenFolder to `$true"; Finish 1 }
            if ($Check) { continue }
            Run $Exe $Opt; $script:Removed = $true
        }
        else { Write-Host "No silent way to remove $($App.DisplayName). Set `$UninstallArgs"; Finish 1 }
    }

    if ($Check) { return }
    $Waited = 0                        # some uninstallers carry on in the background
    while ((Get-Target) -and $Waited -lt 60) { Start-Sleep 2; $Waited += 2 }
    if (Get-Target) { Write-Host "$AppName is still installed"; Finish 1 }
}

# ---- For every user on the PC ----
$ActiveSetup = 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\MERO-' + ($AppName -replace '\W')

$Private = "$env:ProgramFiles\MERO-Deploy"    # only administrators can write here
$AppId   = $AppName -replace '\W'

function Test-Link($User, $Path) {      # true if any folder on the way points somewhere else. This script runs as System, so a user could use that to reach Windows folders
    $At = $User
    foreach ($Part in @('') + "$Path".Replace('/', '\').Trim('\').Split('\')) {
        if ($Part -eq '..') { return $true }
        if ($Part) { $At = Join-Path $At $Part }
        try { if ([IO.File]::GetAttributes($At) -match 'ReparsePoint') { return $true } }
        catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] { return $false }    # not there yet, so nothing below it is either
        catch { return $true }         # it cannot be read, so do not trust it
    }
    $false
}

function Invoke-ForUsers($Id, $Lines) {    # runs a few lines as the user, never as System: now for whoever is signed in, and once at the next sign-in for everyone else (Active Setup)
    $Key  = "$ActiveSetup-$Id"
    $When = Get-Date -Format 'yyyy,M,d,Hmm'
    $Mark = "reg.exe add `"HKCU\SOFTWARE\Microsoft\Active Setup\Installed Components\$(Split-Path $Key -Leaf)`" /v Version /d `"$When`" /f >nul"    # it worked, so not again at the next sign-in
    $File = Join-Path (Join-Path $Private $AppId) "$Id.cmd"    # users can run this but not change it
    New-Item (Split-Path $File) -ItemType Directory -Force | Out-Null
    [IO.File]::WriteAllText($File, ((@('@echo off', 'chcp 65001 >nul', 'cd /d "%SystemRoot%\System32"') + $Lines + $Mark) -join "`r`n") + "`r`n", (New-Object Text.UTF8Encoding $false))
    $Run  = "$env:windir\System32\cmd.exe /d /c `"$File`""
    New-Item $Key -Force | Out-Null
    Set-ItemProperty $Key '(default)' "$AppName - $Id"
    Set-ItemProperty $Key 'StubPath' $Run
    Set-ItemProperty $Key 'Version' $When
    if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { return }
    $Task   = "MERO-Deploy-User-$([guid]::NewGuid())"
    $Action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless $Run"
    Register-ScheduledTask $Task -Action $Action -Principal (New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545') -Settings (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries) -Force | Out-Null
    Start-ScheduledTask $Task
    $Waited = 0
    do { Start-Sleep 2; $Waited += 2 } while ((Get-ScheduledTask $Task).State -eq 'Running' -and $Waited -lt 60)
    Unregister-ScheduledTask $Task -Confirm:$false
}

function Test-ProfilePath($Path) { $Path -and $Path -notmatch '[%"&|<>^*?:]|(^|\\)\.\.?(\\|$)' }

function Copy-ToUsers($From, $To) {    # e.g. Copy-ToUsers "$PSScriptRoot\Files\settings.ini" 'AppData\Roaming\App'
    $To = "$To".Replace('/', '\').Trim('\')
    if (-not (Test-ProfilePath $To)) { Write-Host "WARNING: '$To' is not a folder inside a profile, so nothing was copied"; return }
    $Id    = 'Copy-' + ("$To-$(Split-Path $From -Leaf)" -replace '\W')
    $Stage = "$Private\$AppId\$Id"     # users can read this but not change it
    New-Item $Stage -ItemType Directory -Force | Out-Null
    try { Copy-Item -LiteralPath $From $Stage -Recurse -Force -ErrorAction Stop } catch { Write-Host "WARNING: nothing was copied to $To. $_"; return }
    Invoke-ForUsers $Id @("mkdir `"%USERPROFILE%\$To`" 2>nul", "xcopy.exe `"$Stage\*`" `"%USERPROFILE%\$To`" /e /i /y /q /h /r >nul || exit /b 1")
    Write-Host "$(Split-Path $From -Leaf) goes to $To for anyone signed in now, and at the next sign-in for everyone else"
}

function Remove-FromUsers($Path) {     # e.g. Remove-FromUsers 'AppData\Local\App'
    $Path = "$Path".Replace('/', '\').Trim('\')
    if (-not (Test-ProfilePath $Path)) { Write-Host "WARNING: '$Path' is not a folder inside a profile, so nothing was removed"; return }
    $At = "%USERPROFILE%\$Path"
    Invoke-ForUsers "Remove-$($Path -replace '\W')" @("if exist `"$At`" rd /s /q `"$At`" 2>nul", "if exist `"$At`" del /f /q `"$At`" 2>nul", "if exist `"$At`" exit /b 1")
    Write-Host "$Path is removed for anyone signed in now, and at the next sign-in for everyone else"
}

function Set-Pin($Folder) {            # a hidden file held open, so nobody can delete it. A folder with something in it cannot be turned into a link, moved or removed. Dispose() lets go and deletes it. Not Join-Path, which Windows PowerShell cannot use on a \\?\ path
    try { New-Object IO.FileStream([IO.Path]::Combine($Folder, "MERO-$([guid]::NewGuid()).tmp"), [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None, 1, [IO.FileOptions]::DeleteOnClose) } catch { }
}

function Clear-Folder($Dir) {          # deletes a folder and all that is in it, and never goes through a link, even if a program still has the folder open. Anything it cannot delete stays
    $Pin = $null
    try {
        if ("$([IO.File]::GetAttributes($Dir))" -notmatch 'ReparsePoint') {
            $Pin = Set-Pin $Dir
            if (-not $Pin) { return }
            if ("$([IO.File]::GetAttributes($Dir))" -notmatch 'ReparsePoint') {    # looked at again now that it cannot change
                [IO.File]::SetAttributes($Dir, 'Directory')    # Windows does not delete a read-only folder
                foreach ($One in [IO.Directory]::GetFileSystemEntries($Dir)) {
                    if ($One -eq $Pin.Name) { continue }
                    try {
                        $Is = "$([IO.File]::GetAttributes($One))"
                        if ($Is -match 'Directory') { Clear-Folder $One; continue }
                        if ($Is -match 'ReadOnly' -and $Is -notmatch 'ReparsePoint') { [IO.File]::SetAttributes($One, 'Normal') }
                        [IO.File]::Delete($One)
                    } catch { }        # carry on with the rest
                }
            }
        }
    } catch { } finally { if ($Pin) { $Pin.Dispose() } }
    try { [IO.Directory]::Delete($Dir) } catch { }    # only works if it is empty. If it is a link, only the link goes
}

function Copy-ToFolder($From, $To) {   # e.g. Copy-ToFolder "$PSScriptRoot\Files\settings.ini" 'C:\ProgramData\App'
    if (-not [IO.Path]::IsPathRooted($To)) { Write-Host "WARNING: nothing was copied, because $To is not a full path"; return }
    $Root = [IO.Path]::GetPathRoot($To)
    $Goal = Join-Path $To (Split-Path $From -Leaf)
    if (-not (Test-Link $Root $To.Substring($Root.Length))) { New-Item $To -ItemType Directory -Force | Out-Null }
    $Pin  = Set-Pin $To
    try {
        $Link = @(Get-ChildItem -LiteralPath $Goal -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.Attributes -match 'ReparsePoint' })
        if (-not $Pin -or $Link -or (Test-Link $Root $Goal.Substring($Root.Length)) -or (Test-Open $Goal -Above)) { Write-Host "WARNING: nothing was copied to $To, because ordinary users can change that folder or one above it, a link is in the way, or it could not be checked"; return }
        if (Test-Path -LiteralPath $Goal -PathType Leaf) { [IO.File]::Delete($Goal) }    # a new file, not one a user made earlier
        Copy-Item -LiteralPath $From $To -Recurse -Force -ErrorAction Stop
        Write-Host "Copied to $To"
    }
    catch   { Write-Host "WARNING: nothing was copied to $To. $_" }
    finally { if ($Pin) { $Pin.Dispose() } }
}

function Remove-Folder($Path) {        # e.g. Remove-Folder 'C:\ProgramData\App'. For a folder in a profile use Remove-FromUsers
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $Pin = Set-Pin (Split-Path $Path)
    try {
        if (-not $Pin -or (Test-Open $Path -Above)) { Write-Host "WARNING: $Path was not removed, because ordinary users can change a folder above it, or it could not be checked"; return }
        $Safe = Join-Path $Private ([guid]::NewGuid())
        New-Item $Safe -ItemType Directory -Force | Out-Null
        icacls $Safe /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
        $Hold = Join-Path $Safe ([guid]::NewGuid())    # users cannot see this name, so they cannot reach what is inside
        if ([IO.Path]::GetPathRoot($Path) -ne [IO.Path]::GetPathRoot($Hold)) { $Hold = $Path }    # Windows cannot move a folder to another drive, so it is deleted where it is
        else { foreach ($Try in 1..5) {    # move it there first, then delete it. If it is a link, only the link moves
            try { [IO.Directory]::Move($Path, $Hold); $Why = ''; break } catch { $Why = "$($_.Exception.InnerException.Message)"; Start-Sleep 2 }
        } }
        if ($Hold -eq $Path) { Clear-Folder $Path }    # while the folder above is still held
    }
    finally { if ($Pin) { $Pin.Dispose() } }
    if ($Why) { Write-Host "WARNING: could not remove $Path, it may be in use. $Why" }
    elseif (Test-Path -LiteralPath $Hold -PathType Leaf) { [IO.File]::Delete($Hold) }
    elseif ($Hold -ne $Path) {
        $Long = "\\?\$Hold"           # copes with paths over 260 characters, where Windows PowerShell allows it
        Clear-Folder $(if ([IO.Directory]::Exists($Long)) { $Long } else { $Hold })
    }
    if ($Hold -eq $Path) {
        [IO.Directory]::Delete($Safe)
        Write-Host $(if (Test-Path -LiteralPath $Path) { "WARNING: part of $Path could not be deleted. It may be in use" } else { "Removed $Path" })
        return
    }
    if (Test-Path -LiteralPath $Hold) { Write-Host "WARNING: part of $Path could not be deleted. It was moved to $Safe, so delete it by hand"; return }
    [IO.Directory]::Delete($Safe)
    if (-not $Why) { Write-Host "Removed $Path" }
}

function Protect-Arg($Text) { "$Text" -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1' }    # safe between double quotes on a command line

function Set-UserReg($Key, $Name, $Value, $Type = 'String') {    # e.g. Set-UserReg 'Software\App' 'NoUpdate' 1 'DWord'
    # Anyone signed in gets it now
    foreach ($Sid in (Get-ChildItem 'Registry::HKEY_USERS').PSChildName -match '^S-1-(5-21|12-1)-[\d-]+$') {
        $Path = "Registry::HKEY_USERS\$Sid\$Key"
        if (-not (Test-Path $Path)) { New-Item $Path -Force | Out-Null }
        Set-ItemProperty $Path $Name $Value -Type $Type
    }
    # Everyone else, and new users, get it once at their next sign-in (Active Setup)
    $Kind  = if ($Type -eq 'DWord') { 'REG_DWORD' } else { 'REG_SZ' }
    $Setup = "$ActiveSetup-$("$Key-$Name" -replace '\W')"
    New-Item $Setup -Force | Out-Null
    Set-ItemProperty $Setup '(default)' "$AppName - $Name"
    Set-ItemProperty $Setup 'StubPath' "$env:windir\System32\reg.exe add `"$(Protect-Arg "HKCU\$("$Key".Trim('\'))")`" /v `"$(Protect-Arg $Name)`" /t $Kind /d `"$(Protect-Arg $Value)`" /f"
    Set-ItemProperty $Setup 'Version' (Get-Date -Format 'yyyy,M,d,Hmm')    # a new version makes it run again
    Write-Host "Set $Key\$Name for every user"
}

function Get-Open { if ($CloseApps -join '') { Get-Process $CloseApps -ErrorAction SilentlyContinue } }

function Get-Owner {                   # the people signed in where the app is open, so nobody else is asked. Nothing if it cannot tell
    $Ids = @((Get-Open).Id | Where-Object { $_ })
    if (-not $Ids) { return }
    $All = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
    foreach ($In in @($All | Where-Object { $_.ProcessId -in $Ids -and $_.SessionId } | ForEach-Object { $_.SessionId } | Select-Object -Unique)) {
        $Shell = @($All | Where-Object { $_.SessionId -eq $In -and $_.Name -eq 'explorer.exe' }) + @($All | Where-Object { $_.SessionId -eq $In -and $_.ProcessId -in $Ids }) | Select-Object -First 1    # the desktop first, as the app may run as someone else
        "$((Invoke-CimMethod -InputObject $Shell -MethodName GetOwnerSid -ErrorAction SilentlyContinue).Sid)" | Where-Object { $_ -match '^S-1-(5-21|12-1)-[\d-]+$' }
    }
}

# The warning window. It runs as the logged-on user so they can see it.
$Window = @'
$Config     = Get-Content "$PSScriptRoot\Config.json" -Raw -Encoding UTF8 | ConvertFrom-Json    # from a file, so a quote in the app name cannot break it
$Title      = $Config.Title
$Text       = $Config.Text
$Seconds    = [int]$Config.Seconds
$DefersLeft = [int]$Config.DefersLeft
$Done       = [int]$Config.Done
$Logo       = "$PSScriptRoot\Logo.png"
$Marker = "$PSScriptRoot\Answer.txt"
function Get-Message {
    if ($Done) { return $Text }        # the 'finished' message has no countdown
    "$Text`n`nIt will close automatically in {0}:{1:00}." -f [Math]::Floor($script:Seconds / 60), ($script:Seconds % 60)
}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
function Set-Button($One, $Back, $Fore, $Edge) {    # flat, so every edge is drawn whatever the screen scaling
    $One.FlatStyle = 'Flat'
    $One.Font      = New-Object Drawing.Font('Segoe UI', 10)
    $One.BackColor = [Drawing.ColorTranslator]::FromHtml($Back)
    $One.ForeColor = [Drawing.ColorTranslator]::FromHtml($Fore)
    $One.FlatAppearance.BorderSize  = 1
    $One.FlatAppearance.BorderColor = [Drawing.ColorTranslator]::FromHtml($Edge)
}

$Form = New-Object Windows.Forms.Form
$Form.Text = $Title
$Form.StartPosition = 'CenterScreen'
$Form.FormBorderStyle = 'FixedDialog'
$Form.ControlBox = $false
$Form.TopMost = $true
$Form.BackColor = 'White'

$Top = 15                              # the text moves up when there is no logo
if ($Logo -and (Test-Path $Logo)) {
    $Top = 105
    $Picture = New-Object Windows.Forms.PictureBox
    $Picture.Image = [Drawing.Image]::FromFile($Logo)
    $Picture.SizeMode = 'Zoom'
    $Picture.SetBounds(20, 15, 400, 80)
    $Form.Controls.Add($Picture)
}

$Label = New-Object Windows.Forms.Label
$Label.Font = New-Object Drawing.Font('Segoe UI', 11)
$Label.TextAlign = 'MiddleCenter'
$Form.ClientSize = New-Object Drawing.Size(440, ($Top + 180))
$Label.SetBounds(20, $Top, 400, 115)
$Label.Text = Get-Message
$Form.Controls.Add($Label)

$Button = New-Object Windows.Forms.Button
$Button.Text = if ($Done) { 'OK' } else { 'Continue now' }
$Button.SetBounds(150, ($Top + 128), 140, 38)
Set-Button $Button '#0B0F17' '#FFFFFF' '#0B0F17'
$Button.Add_Click({ if (-not $Done) { Set-Content $Marker 'C' }; $Form.Close() })
$Form.Controls.Add($Button)

if ($DefersLeft -gt 0) {
    $Button.Left = 70
    $Defer = New-Object Windows.Forms.Button
    $Defer.Text = "Defer ($DefersLeft left)"
    $Defer.SetBounds(230, ($Top + 128), 140, 38)
    Set-Button $Defer '#FFFFFF' '#0B0F17' '#8B94A3'
    $Defer.Add_Click({ Set-Content $Marker 1; $Form.Close() })
    $Form.Controls.Add($Defer)
}

$Timer = New-Object Windows.Forms.Timer
$Timer.Interval = 1000
$Timer.Add_Tick({
    $script:Seconds--
    $Label.Text = Get-Message
    if ($script:Seconds -le 0) { if (-not $Done) { Set-Content $Marker 'C' }; $Form.Close() }
})
$Timer.Start()
if (-not $Done) { $Form.Add_Shown({ Set-Content $Marker 'S' }) }    # the user can see it, but has not answered yet
[void]$Form.ShowDialog()
'@

function Show-Window($Text, $Seconds, $DefersLeft = 0, $Done = 0, $People) {    # returns Deferred, Agreed (everyone who has it open pressed Continue, or the time ran out) or Unknown
    if (-not $People) { Write-Host 'It is not known who has the app open, so anyone signed in is asked'; $People = @('S-1-5-32-545') }
    $Asked = @(foreach ($Who in @($People | Select-Object -Unique)) {
        $Dir  = "$Private\$([guid]::NewGuid())"    # never writable by users, not even for a moment
        $Task = "MERO-Deploy-Warning-$(Split-Path $Dir -Leaf)"
        New-Item $Dir -ItemType Directory -Force | Out-Null    # this person can read this folder, and only write to the answer file. Nobody else can do either
        icacls $Dir /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' "*${Who}:(OI)(CI)RX" | Out-Null
        Set-Content "$Dir\Answer.txt" 0
        icacls "$Dir\Answer.txt" /grant "*${Who}:(R,W)" | Out-Null
        Set-Content "$Dir\Warning.ps1" $Window -Encoding UTF8
        @{ Title = "$WindowTitle"; Text = "$Text"; Seconds = $Seconds; DefersLeft = $DefersLeft; Done = $Done } | ConvertTo-Json | Set-Content "$Dir\Config.json" -Encoding UTF8
        if ($Logo) { Copy-Item "$PSScriptRoot\$Logo" "$Dir\Logo.png" -Force -ErrorAction SilentlyContinue }

        # conhost --headless stops a console window flashing up before the warning
        $Action    = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Dir\Warning.ps1`""
        $Principal = if ($Who -eq 'S-1-5-32-545') { New-ScheduledTaskPrincipal -GroupId $Who } else { New-ScheduledTaskPrincipal -UserId $Who -LogonType Interactive }
        $Settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
        Register-ScheduledTask $Task -Action $Action -Principal $Principal -Settings $Settings -Force | Out-Null
        Start-ScheduledTask $Task
        [pscustomobject]@{ Who = $Who; Dir = $Dir; Task = $Task }
    })

    Start-Sleep 3                      # wait until the windows close, someone defers, the app is closed or the time runs out
    $Waited = 3
    while (@($Asked | Where-Object { (Get-ScheduledTask $_.Task).State -eq 'Running' }) -and ($Done -or (Get-Open)) -and $Waited -lt ($Seconds + 10)) {
        if ($DefersLeft -gt 0 -and @($Asked | Where-Object { "$(Get-Content "$($_.Dir)\Answer.txt")".Trim() -eq '1' })) { break }
        Start-Sleep 1; $Waited++
    }
    foreach ($One in $Asked) { Stop-ScheduledTask $One.Task -ErrorAction SilentlyContinue }

    $Still = if (-not $Done) { @(Get-Owner) }    # someone who closed the app themselves does not need to answer
    $Said  = @(foreach ($One in $Asked) {
        $Answer = "$(Get-Content "$($One.Dir)\Answer.txt")".Trim()
        Unregister-ScheduledTask $One.Task -Confirm:$false
        Remove-Item $One.Dir -Recurse -Force -ErrorAction SilentlyContinue
        if ($Answer -eq '1' -and $DefersLeft -gt 0) { 'Deferred' } elseif ($Answer -in '1', 'C') { 'Agreed' } elseif ($Asked.Count -eq 1 -or $One.Who -in $Still) { 'Unknown' }
    })
    if (-not $Done -and @($Still | Where-Object { $_ -and $_ -notin $Asked.Who }) -and 'S-1-5-32-545' -notin $Asked.Who) { $Said += 'Unknown' }    # someone else opened it since, and has not been asked
    if ($Said -contains 'Deferred') { 'Deferred' } elseif ($Said -contains 'Unknown') { 'Unknown' } else { 'Agreed' }
}

if (-not "$AppName".Trim()) { Write-Host 'AppName is blank, so nothing was changed'; Finish 1 }

# Nothing to do if this version or newer is already installed
if ($Mode -eq 'Install' -and $Version) {
    $Want      = Get-Ver $Version
    $All       = @(Get-App | Sort-Object { Get-Ver $_.DisplayVersion })
    $Installed = if ($All) { Get-Ver $All[-1].DisplayVersion }
    $Older     = $All -and (Get-Ver $All[0].DisplayVersion) -lt $Want
    $Leftover  = $RemoveOld -and $Installed -eq $Want -and $Older    # an old one is still listed beside this exact version, so clear both and install again
    $Back      = $GoBack -and $All -and $Installed -gt $Want
    if ($Back) { Write-Host "Going back to $Version. $($All[-1].DisplayVersion) is installed now" }
    if ($All -and $Installed -ge $Want -and -not $Leftover -and -not $Back) { Write-Host "$AppName $($All[-1].DisplayVersion) is already installed - nothing to do$(if ($Older) { ". An older one is still listed too: $($All[0].DisplayVersion)" })"; Finish 0 }
}

# Make sure the new one is here before anything is closed or removed
if ($Mode -eq 'Install') {
    $File = Get-Item -LiteralPath "$PSScriptRoot\Files\$Installer" -ErrorAction SilentlyContinue | Where-Object { -not $_.PSIsContainer }
    if (-not $File) {                  # a name such as vlc-*-win64.exe
        $File = @(Get-ChildItem "$PSScriptRoot\Files\$Installer" -File -ErrorAction SilentlyContinue)
        if ($File.Count -gt 1) { Write-Host "$($File.Count) files match $Installer, so nothing was changed: $($File.Name -join ', ')"; Finish 1 }
        $File = $File | Select-Object -First 1
    }
    if (-not $Installer -or -not $File) { Write-Host 'Installer not found in the Files folder, so nothing was changed'; Finish 1 }
    if ($Transform -and $File.Extension -eq '.msi' -and -not (Test-Path -LiteralPath "$PSScriptRoot\Files\$Transform")) { Write-Host "Transform $Transform not found in the Files folder, so nothing was changed"; Finish 1 }
}

# Make sure every old version can be removed safely before anything is closed. This stops here if not
if ($Mode -eq 'Uninstall') { Remove-App -Check } else {
    if ($GoBack -and $Version)    { Remove-App (Get-Ver $Version) -Newer -Check }
    if ($RemoveOld -and $Version) { Remove-App (Get-Ver $Version) -Check }
}

# Warn the user, let them defer, then close the app
$WasOpen  = $false
$Asked    = @()
$DeferKey = "HKLM:\SOFTWARE\MERO-Deploy\$($AppName -replace '[\[\]*?`\\/]', '_')"    # without the characters PowerShell reads as a pattern, or the count is lost
$Used     = [int](Get-ItemProperty $DeferKey -ErrorAction SilentlyContinue).Defers

if (Get-Open) {
    $WasOpen = $true
    if ($WarnSeconds -gt 0) {
        Write-Host "$AppName is open - warning the user for $WarnSeconds seconds"
        $Left  = [Math]::Max($MaxDefers - $Used, 0)
        $Doing = if ($Mode -eq 'Install') { 'updating' } else { 'removing' }
        $Text  = "We are $Doing $AppName, but it is open. Please save your work and close it."
        if ($MaxDefers -gt 0 -and $Left -eq 0) { $Text += " This can no longer be deferred." }
        $Asked  = @(Get-Owner)
        $Answer = Show-Window $Text $WarnSeconds $Left 0 $Asked
        if ($Answer -eq 'Unknown' -and (Get-Open) -and (Get-Process explorer -ErrorAction SilentlyContinue)) {    # someone is signed in and never answered, so do not close their work
            $Missed = 1 + [int](Get-ItemProperty $DeferKey -ErrorAction SilentlyContinue).Missed
            if (-not (Test-Path $DeferKey)) { New-Item $DeferKey -Force | Out-Null }
            Set-ItemProperty $DeferKey Missed $Missed
            if ($MaxMissed -lt 1 -or $Missed -lt $MaxMissed) {
                Write-Host "WARNING: the warning was not shown, or closed without an answer, so $AppName was left open. Times so far: $Missed$(if ($MaxMissed -gt 0) { " of $MaxMissed" })"
                Finish $DeferCode
            }
            Write-Host "WARNING: nobody answered $Missed warnings, so $AppName is being closed, as MaxMissed says"
        }
        if ($Answer -eq 'Deferred' -and $Left -gt 0) {
            if (-not (Test-Path $DeferKey)) { New-Item $DeferKey -Force | Out-Null }
            Set-ItemProperty $DeferKey Defers ($Used + 1)
            Write-Host "The user deferred ($($Used + 1) of $MaxDefers)"
            Finish $DeferCode
        }
    }
    Get-Open | Stop-Process -Force -ErrorAction SilentlyContinue
}

if ($Mode -eq 'Install') {
    Remove-Item "$ActiveSetup-Remove-*" -Recurse -Force -ErrorAction SilentlyContinue    # an earlier uninstall must not clear up after this install
    . $BeforeInstall
    if ($GoBack -and $Version) { Remove-App (Get-Ver $Version) -Newer }
    if ($RemoveOld -and $Version) { Remove-App (Get-Ver $Version) }
    elseif ($RemoveOld) { Write-Host 'Version is blank, so it is not known which ones are old. None were removed first' }

    if ($File.Extension -eq '.msi' -and $InstallArgs -match '^\s*[/-]') { Write-Host "NOTE: InstallArgs starts with a switch, which is for an .exe, so all of it was ignored: $(Hide-Value $InstallArgs)" }
    $MsiLog  = "$LogDir\$($AppName -replace '\W','_')_msi.log"
    $Extra   = if ($InstallArgs -notmatch '^\s*[/-]') { $InstallArgs }
    $LogPart = if ($FullMsiLog -or (-not $Transform -and (Hide-Value $Extra) -eq "$Extra")) { "/l*v `"$MsiLog`"" }    # Windows writes every setting into an .msi log, and a failed step can write its own command there, so there is only a log when nothing is hidden. A transform can hold a key too
    if ($File.Extension -eq '.msi' -and $LogPart)     { Set-Content $MsiLog ''; Protect-Log $MsiLog }
    elseif ($File.Extension -eq '.msi')               { Remove-Item $MsiLog -Force -ErrorAction SilentlyContinue; Write-Host 'No .msi log is written, because there is a transform or a setting whose value is hidden. To find out why an install fails, set $FullMsiLog to $true while you test' }
    $Mst = if ($Transform) { 'TRANSFORMS="{0}\Files\{1}"' -f $PSScriptRoot, $Transform }
    if ($File.Extension -eq '.msi') { Run 'msiexec.exe' "/i `"$($File.FullName)`" $Mst $Extra /qn /norestart $LogPart" }
    else                            { Run $File.FullName $InstallArgs }

    # Check it the same way as Detect.ps1, so this and Intune agree. Some apps take a moment to be listed
    $Waited  = 0
    $Restart = $LastCode -in 1641, 3010    # this installer needs a restart, not one that ran before it
    while ($true) {
        $Now = @(Get-App)
        $Good = @($Now | Where-Object { -not $Version -or $(if ($GoBack) { (Get-Ver $_.DisplayVersion) -eq (Get-Ver $Version) } else { (Get-Ver $_.DisplayVersion) -ge (Get-Ver $Version) }) })
        if ($Good -or $Restart -or $Waited -ge 60) { break }
        Start-Sleep 5; $Waited += 5
    }
    if (-not $Good -and $Restart) { Write-Host "Not confirmed yet. $AppName $Version should be listed once the PC has restarted" }
    elseif (-not $Now)  {
        Write-Host "$AppName not found after install. AppName must be the name shown in Add or Remove Programs"
        if (Get-OneUser) { Write-Host 'It is on this PC for one user only, not for everyone. Add the all users switch of this installer to InstallArgs, such as /ALLUSERS or /InstallationType=AllUsers, and remove that copy before you try again' }
        $Near = @(Get-Near)
        if ($Near) { Write-Host "Add or Remove Programs has a name like it: $(($Near.DisplayName | Select-Object -First 3) -join ', '). If that is the app, use that name" }
        Finish 1
    }
    elseif (-not $Good) { Write-Host "Only this is installed, not $Version$(if (-not $GoBack) { ' or newer' }): $(($Now | ForEach-Object { "$($_.DisplayName) [$(if ($_.DisplayVersion) { $_.DisplayVersion } else { 'no version given' })]" }) -join ', ')"; Finish 1 }
    . $AfterInstall
}

if ($Mode -eq 'Uninstall') {
    Remove-Item "$ActiveSetup-*" -Recurse -Force -ErrorAction SilentlyContinue    # stop setting it for new users
    if ($AppId) { Remove-Item "$Private\$AppId" -Recurse -Force -ErrorAction SilentlyContinue }
    . $BeforeUninstall
    Remove-App
    . $AfterUninstall
}

Remove-Item $DeferKey -ErrorAction SilentlyContinue    # done - reset the defer count

# Installs made by one user, for themselves, cannot be removed from here - say so in the log
Get-OneUser | ForEach-Object { $Line = "$($_.DisplayName) $($_.DisplayVersion) in $($_.InstallLocation)" -replace '[\p{C}\u2028\u2029]', ' '; Write-Host "WARNING: per-user install still here: $($Line.Substring(0, [Math]::Min($Line.Length, 300)))" }    # a user wrote this text, so keep it to one line

# Tell the user it has finished, if their app was closed
if ($WasOpen -and $DoneSeconds -gt 0) {
    $Text = if ($Mode -eq 'Install') { $(if ($Code) { "$AppName will finish updating when you restart your PC." } else { "$AppName has been updated. You can open it again." }) } else { "$AppName has been removed." }
    Show-Window $Text $DoneSeconds 0 1 $Asked | Out-Null
}
Finish $Code
