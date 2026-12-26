<#
.SYNOPSIS
    MERO Deploy - VLC media player (EXE example)
.DESCRIPTION
    A simple take on PSAppDeployToolkit. Installs or uninstalls VLC media player.
    Shows the user a warning window with your logo, lets them defer up to 3 times, closes the app, runs the installer, checks the result and
    writes a log to C:\Windows\Logs\Software.

    Layout:     MERO-Deploy-VLC.ps1
                Logo.png                    (optional)
                Files\vlc-x.x.x-win64.exe
    Install:    powershell.exe -ExecutionPolicy Bypass -File MERO-Deploy-VLC.ps1
    Uninstall:  powershell.exe -ExecutionPolicy Bypass -File MERO-Deploy-VLC.ps1 -Mode Uninstall
    Silent:     add -Silent to either command - no windows, the app is closed straight away
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           26/12/2026
    Version:        3.8
#>

param([ValidateSet('Install','Uninstall')][string]$Mode = 'Install', [switch]$Silent)

# ---- Settings ----
$AppName       = 'VLC media player'    # name as shown in Add/Remove Programs
$Installer     = 'vlc-*-win64.exe'     # file in the Files folder (.exe or .msi)
$Version       = ''                    # e.g. '3.0.24' = skip the install if this version or newer is there ('' = always install)
$Branch        = ''                    # keep to one release line, e.g. '8.0' or '8.0 x64', for apps that sit side by side ('' = every version)
$InstallArgs   = '/S'                  # silent switch for an .exe, or extra properties for an .msi
$UninstallArgs = '/S'                  # silent switch for an .exe uninstaller
$Transform     = ''                    # .mst file in the Files folder to apply to an .msi ('' = none)
$CloseApps     = 'vlc'                 # process names to close, e.g. 'vlc','other'
$RemoveOld     = $false                # $true = remove older versions before installing (needs $Version)
$RemoveOnly    = $false                # $true = this package only takes the app off
$WarnSeconds   = 900                   # warning shown before closing, 900 = 15 minutes (0 = no warning)
$DoneSeconds   = 60                    # 'finished' message shown if the app was closed (0 = no message)
$MaxDefers     = 3                     # times a user can defer (0 = no Defer button)
$MaxMissed     = 0                     # close it anyway after this many warnings nobody answered (0 = never)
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
    # Remove-Item 'C:\ProgramData\App' -Recurse -Force -ErrorAction SilentlyContinue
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

function Hide-Secret($Text) {           # keeps passwords and licence keys out of logs and reports
    "$Text" -replace '(?i)(\w*(?:key|password|passwd|pwd|token|secret|serial|licen[cs]e)\w*\s*[=:]\s*|(?<=^|\s)[/-]{1,2}\w*(?:key|password|passwd|pwd|token|secret|serial)\w*\s+(?=[^\s/-]))("[^"]*"|\S+)', '$1***'
}

function Run($Exe, $Arguments) {
    Write-Host "Running: $Exe $(Hide-Secret $Arguments)"
    $More  = if ($Arguments) { @{ ArgumentList = $Arguments } } else { @{} }
    $Began = Get-Date
    if (-not $Until) { $script:Until = $Began.AddMinutes($WaitMinutes) }    # one time limit for the whole job
    $p = Start-Process $Exe @More -PassThru -WindowStyle Hidden
    if (-not $p) { Write-Host 'It could not be started'; Finish 1 }
    $null  = $p.Handle                 # or the exit code cannot be read later
    $Tree  = @($p.Id)
    $Ended = $null
    while ($true) {                    # wait for it and for anything it started, but not for ever
        $Left = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.CreationDate -ge $Began.AddSeconds(-2) -and ($_.ProcessId -in $Tree -or $_.ParentProcessId -in $Tree) })
        $Tree = @($Tree + $Left.ProcessId | Select-Object -Unique)
        $Left = @($Left | Where-Object { $_.ProcessId -ne $p.Id -and ($_.Name -replace '\.exe$') -notin $CloseApps })    # the app itself may have been opened by its installer
        if ($p.HasExited) {
            if (-not $Left) { break }
            if (-not $Ended) { $Ended = Get-Date }
            $Most = if ($Left.Name -match 'setup|install|msiexec|unins|\.tmp$') { 10 } else { 1 }    # minutes. A helper or updater left running is not worth waiting for
            if (((Get-Date) - $Ended).TotalMinutes -ge $Most -or (Get-Date) -ge $Until) { Write-Host "Carried on, but these are still running: $($Left.Name -join ', ')"; break }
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
    if (-not $Name) { return $false }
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

function Get-App {
    Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                     'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { Test-AppName $_ $AppName $Branch }
}

function Remove-App($UpTo) {           # $UpTo = only this version and older. Newer ones, and any that do not say, are left alone
    function Get-Target { Get-App | Where-Object { -not $UpTo -or ("$($_.DisplayVersion)" -match '\d' -and (Get-Ver $_.DisplayVersion) -le $UpTo) } }
    $Found = @(Get-Target)
    if ($Found) { Write-Host "Removing: $(($Found | ForEach-Object { "$($_.DisplayName) [$($_.DisplayVersion)]" }) -join ', ')" }
    foreach ($App in $Found) {
        if (-not (Test-Path -LiteralPath $App.PSPath)) { continue }    # already went with the one before it
        $Line = "$($App.UninstallString)"
        if (($App.WindowsInstaller -eq 1 -or $Line -match 'msiexec') -and "$($App.PSChildName) $Line" -match '(\{[0-9A-F-]{36}\})') { Run 'msiexec.exe' "/x $($Matches[1]) /qn /norestart"; $script:Removed = $true; continue }
        $Own = $UninstallArgs
        if (-not $Own) { $Line = "$($App.QuietUninstallString)" }    # no switch set, so only use the app's own silent command
        if ($Line -match '^"([^"]+)"\s*(.*)$' -or $Line -match '^(.+?\.exe)\s*(.*)$') { Run $Matches[1] "$($Matches[2]) $Own".Trim(); $script:Removed = $true }
        else { Write-Host "No silent way to remove $($App.DisplayName). Set `$UninstallArgs"; Finish 1 }
    }

    $Waited = 0                        # some uninstallers carry on in the background
    while ((Get-Target) -and $Waited -lt 60) { Start-Sleep 2; $Waited += 2 }
    if (Get-Target) { Write-Host "$AppName is still installed"; Finish 1 }
}

# ---- For every user on the PC ----
$ActiveSetup = 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\MERO-' + ($AppName -replace '\W')

function Get-UserFolder {              # everyone's profile, plus Default so new users get it too
    @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\S-1-5-21-*',
                       'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\S-1-12-1-*' -ErrorAction SilentlyContinue |
        ForEach-Object { $_.ProfileImagePath }) + "$env:SystemDrive\Users\Default" | Where-Object { Test-Path -LiteralPath $_ }
}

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

function Copy-ToUsers($From, $To) {    # e.g. Copy-ToUsers "$PSScriptRoot\Files\settings.ini" 'AppData\Roaming\App'
    foreach ($User in Get-UserFolder) {
        $Leaf = "$To\$(Split-Path $From -Leaf)"
        $Link = (Test-Link $User $Leaf) -or (Get-ChildItem -LiteralPath "$User\$Leaf" -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.Attributes -match 'ReparsePoint' })
        if ($Link) { Write-Host "Skipped $User\$To - a folder on the way points somewhere else"; continue }
        New-Item "$User\$To" -ItemType Directory -Force | Out-Null
        if (Test-Link $User $Leaf) { Write-Host "Skipped $User\$To - it changed while this was running"; continue }
        Copy-Item -LiteralPath $From "$User\$To" -Recurse -Force
        Write-Host "Copied to $User\$To"
    }
}

function Remove-FromUsers($Path) {     # e.g. Remove-FromUsers 'AppData\Local\App'
    foreach ($User in Get-UserFolder) {
        if (Test-Link $User $Path) { Write-Host "Skipped $User\$Path - a folder on the way points somewhere else"; continue }
        if (Test-Path -LiteralPath "$User\$Path") { cmd.exe /c rd /s /q "$User\$Path"; Write-Host $(if (Test-Path -LiteralPath "$User\$Path") { "WARNING: could not remove all of $User\$Path" } else { "Removed $User\$Path" }) }
    }
}

function Set-UserReg($Key, $Name, $Value, $Type = 'String') {    # e.g. Set-UserReg 'Software\App' 'NoUpdate' 1 'DWord'
    # Anyone signed in gets it now
    foreach ($Sid in (Get-ChildItem 'Registry::HKEY_USERS').PSChildName -match '^S-1-(5-21|12-1)-[\d-]+$') {
        $Path = "Registry::HKEY_USERS\$Sid\$Key"
        if (-not (Test-Path $Path)) { New-Item $Path -Force | Out-Null }
        Set-ItemProperty $Path $Name $Value -Type $Type
    }
    # Everyone else, and new users, get it once at their next sign-in (Active Setup)
    $Kind  = if ($Type -eq 'DWord') { 'REG_DWORD' } else { 'REG_SZ' }
    $K, $N, $V = "HKCU\$("$Key".Trim('\'))", "$Name", "$Value" | ForEach-Object { $_ -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1' }    # so quotes and backslashes arrive as typed
    $Setup = "$ActiveSetup-$("$Key-$Name" -replace '\W')"
    New-Item $Setup -Force | Out-Null
    Set-ItemProperty $Setup '(default)' "$AppName - $Name"
    Set-ItemProperty $Setup 'StubPath' "reg.exe add `"$K`" /v `"$N`" /t $Kind /d `"$V`" /f"
    Set-ItemProperty $Setup 'Version' (Get-Date -Format 'yyyy,M,d,Hmm')    # a new version makes it run again
    Write-Host "Set $Key\$Name for every user"
}

function Get-Open { if ($CloseApps -join '') { Get-Process $CloseApps -ErrorAction SilentlyContinue } }

# The warning window. It runs as the logged-on user so they can see it.
$Window = @'
$Say = Import-Clixml "$PSScriptRoot\Message.xml"
$Title, $Text, $Logo = $Say.Title, $Say.Text, "$PSScriptRoot\Logo.png"
[int]$Seconds, [int]$DefersLeft, [int]$Done = $Say.Seconds, $Say.DefersLeft, $Say.Done
$Marker = "$PSScriptRoot\Answer.txt"
function Get-Message {
    if ($Done) { return $Text }        # the 'finished' message has no countdown
    "$Text`n`nIt will close automatically in {0}:{1:00}." -f [Math]::Floor($script:Seconds / 60), ($script:Seconds % 60)
}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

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
$Button.SetBounds(150, ($Top + 130), 140, 34)
$Button.Add_Click({ if (-not $Done) { Set-Content $Marker 'C' }; $Form.Close() })
$Form.Controls.Add($Button)

if ($DefersLeft -gt 0) {
    $Button.Left = 70
    $Defer = New-Object Windows.Forms.Button
    $Defer.Text = "Defer ($DefersLeft left)"
    $Defer.SetBounds(230, ($Top + 130), 140, 34)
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

function Show-Window($Text, $Seconds, $DefersLeft = 0, $Done = 0) {    # returns Deferred, Agreed (they pressed Continue or the time ran out) or Unknown
    $Dir  = "$env:ProgramData\MERO-Deploy-$([guid]::NewGuid())"
    $Task = "MERO-Deploy-Warning-$(Split-Path $Dir -Leaf)"
    New-Item $Dir -ItemType Directory | Out-Null    # users can read this folder, and only write to the answer file
    icacls $Dir /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
    Set-Content "$Dir\Answer.txt" 0
    icacls "$Dir\Answer.txt" /grant '*S-1-5-32-545:(R,W)' | Out-Null
    Set-Content "$Dir\Warning.ps1" $Window
    @{ Title = $WindowTitle; Text = $Text; Seconds = $Seconds; DefersLeft = $DefersLeft; Done = $Done } | Export-Clixml "$Dir\Message.xml"    # in a file, so a quote in the app name cannot break the command
    if ($Logo) { Copy-Item "$PSScriptRoot\$Logo" "$Dir\Logo.png" -Force -ErrorAction SilentlyContinue }

    # conhost --headless stops a console window flashing up before the warning
    $Action    = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Dir\Warning.ps1`""
    $Principal = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545'    # the logged-on user
    $Settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask $Task -Action $Action -Principal $Principal -Settings $Settings -Force | Out-Null
    Start-ScheduledTask $Task

    Start-Sleep 3                      # wait until the window closes, the user closes the app or the time runs out
    $Waited = 3
    while ((Get-ScheduledTask $Task).State -eq 'Running' -and ($Done -or (Get-Open)) -and $Waited -lt ($Seconds + 10)) { Start-Sleep 1; $Waited++ }
    Stop-ScheduledTask $Task -ErrorAction SilentlyContinue

    $Answer = "$(Get-Content "$Dir\Answer.txt")".Trim()
    Unregister-ScheduledTask $Task -Confirm:$false
    Remove-Item $Dir -Recurse -Force -ErrorAction SilentlyContinue
    if ($Answer -eq '1') { 'Deferred' } elseif ($Answer -eq 'C') { 'Agreed' } else { 'Unknown' }
}

if (-not "$AppName".Trim()) { Write-Host 'AppName is blank, so nothing was changed'; Finish 1 }

# Nothing to do if this version or newer is already installed
if ($Mode -eq 'Install' -and $Version) {
    $Want      = Get-Ver $Version
    $All       = @(Get-App | Sort-Object { Get-Ver $_.DisplayVersion })
    $Installed = if ($All) { Get-Ver $All[-1].DisplayVersion }
    $Older     = $All -and (Get-Ver $All[0].DisplayVersion) -lt $Want
    $Leftover  = $RemoveOld -and $Installed -eq $Want -and $Older    # an old one is still listed beside this exact version, so clear both and install again
    if ($All -and $Installed -ge $Want -and -not $Leftover) { Write-Host "$AppName $($All[-1].DisplayVersion) is already installed - nothing to do$(if ($Older) { ". An older one is still listed too: $($All[0].DisplayVersion)" })"; Finish 0 }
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

# Warn the user, let them defer, then close the app
$WasOpen  = $false
$DeferKey = "HKLM:\SOFTWARE\MERO-Deploy\$AppName"
$Used     = [int](Get-ItemProperty $DeferKey -ErrorAction SilentlyContinue).Defers

if (Get-Open) {
    $WasOpen = $true
    if ($WarnSeconds -gt 0) {
        Write-Host "$AppName is open - warning the user for $WarnSeconds seconds"
        $Left  = [Math]::Max($MaxDefers - $Used, 0)
        $Doing = if ($Mode -eq 'Install') { 'updating' } else { 'removing' }
        $Text  = "We are $Doing $AppName, but it is open. Please save your work and close it."
        if ($MaxDefers -gt 0 -and $Left -eq 0) { $Text += " This can no longer be deferred." }
        $Answer = Show-Window $Text $WarnSeconds $Left
        if ($Answer -eq 'Unknown' -and (Get-Open) -and (Get-Process explorer -ErrorAction SilentlyContinue)) {    # someone is signed in and never answered, so do not close their work
            $Missed = 1 + [int](Get-ItemProperty $DeferKey -ErrorAction SilentlyContinue).Missed
            if (-not (Test-Path $DeferKey)) { New-Item $DeferKey -Force | Out-Null }
            Set-ItemProperty $DeferKey Missed $Missed
            if ($MaxMissed -le 0 -or $Missed -lt $MaxMissed) {
                Write-Host "WARNING: the warning was not shown, or closed without an answer, so $AppName was left open. Times so far: $Missed"
                Finish $DeferCode
            }
            Write-Host "WARNING: nobody answered $Missed warnings, so $AppName is being closed"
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
    . $BeforeInstall
    if ($RemoveOld -and $Version) { Remove-App (Get-Ver $Version) }
    elseif ($RemoveOld) { Write-Host 'Version is blank, so it is not known which ones are old. None were removed first' }

    $LogKind = if ((Hide-Secret $InstallArgs) -ne $InstallArgs) { '/le' } else { '/l*v' }    # the full MSI log would show a password or key, so then log errors only
    $Mst = if ($Transform) { 'TRANSFORMS="{0}\Files\{1}"' -f $PSScriptRoot, $Transform }
    if ($File.Extension -eq '.msi' -and $InstallArgs -match '^\s*[/-]') { Write-Host "Ignored InstallArgs '$(Hide-Secret $InstallArgs)'. An .msi takes NAME=value settings, not switches" }
    if ($File.Extension -eq '.msi') { Run 'msiexec.exe' "/i `"$($File.FullName)`" $Mst $(if ($InstallArgs -notmatch '^\s*[/-]') { $InstallArgs }) /qn /norestart $LogKind `"$LogDir\$($AppName -replace '\W','_')_msi.log`"" }
    else                            { Run $File.FullName $InstallArgs }

    # Check it the same way as Detect.ps1, so this and Intune agree. Some apps take a moment to be listed
    $Waited  = 0
    $Restart = $LastCode -in 1641, 3010    # this installer needs a restart, not one that ran before it
    while ($true) {
        $Now = @(Get-App)
        $Good = @($Now | Where-Object { -not $Version -or (Get-Ver $_.DisplayVersion) -ge (Get-Ver $Version) })
        if ($Good -or $Restart -or $Waited -ge 60) { break }
        Start-Sleep 5; $Waited += 5
    }
    if (-not $Good -and $Restart) { Write-Host "Not confirmed yet. $AppName $Version should be listed once the PC has restarted" }
    elseif (-not $Now)  { Write-Host "$AppName not found after install. AppName must be the name shown in Add or Remove Programs"; Finish 1 }
    elseif (-not $Good) { Write-Host "Only this is installed, not $Version or newer: $(($Now | ForEach-Object { "$($_.DisplayName) [$(if ($_.DisplayVersion) { $_.DisplayVersion } else { 'no version given' })]" }) -join ', ')"; Finish 1 }
    . $AfterInstall
}

if ($Mode -eq 'Uninstall') {
    . $BeforeUninstall
    Remove-App
    Remove-Item "$ActiveSetup-*" -Recurse -Force -ErrorAction SilentlyContinue    # stop setting it for new users
    . $AfterUninstall
}

Remove-Item $DeferKey -ErrorAction SilentlyContinue    # done - reset the defer count

# Installs made by one user, for themselves, cannot be removed from here - say so in the log
Get-ItemProperty 'Registry::HKEY_USERS\*\Software\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
    Where-Object { Test-AppName $_ $AppName $Branch } |
    ForEach-Object { Write-Host "WARNING: per-user install still here: $($_.DisplayName) $($_.DisplayVersion) in $($_.InstallLocation)" }

# Tell the user it has finished, if their app was closed
if ($WasOpen -and $DoneSeconds -gt 0) {
    $Text = if ($Mode -eq 'Install') { $(if ($Code) { "$AppName will finish updating when you restart your PC." } else { "$AppName has been updated. You can open it again." }) } else { "$AppName has been removed." }
    Show-Window $Text $DoneSeconds 0 1 | Out-Null
}
Finish $Code
