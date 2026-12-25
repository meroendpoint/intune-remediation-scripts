<#
.SYNOPSIS
    MERO Deploy - VLC media player
.DESCRIPTION
    A simple take on PSAppDeployToolkit. Installs or uninstalls VLC media
    player: shows the user a warning window with your logo, lets them defer
    up to 3 times, closes the app, runs the installer, checks the result and
    writes a log to C:\Windows\Logs\Software.

    Layout:     MERO-Deploy-VLC.ps1
                Logo.png                    (optional)
                Files\vlc-x.x.x-win64.exe
    Install:    powershell.exe -ExecutionPolicy Bypass -File MERO-Deploy-VLC.ps1
    Uninstall:  powershell.exe -ExecutionPolicy Bypass -File MERO-Deploy-VLC.ps1 -Mode Uninstall
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Date:           25/12/2026
    Version:        1.7
#>

param([ValidateSet('Install','Uninstall')][string]$Mode = 'Install')

# ---- Settings ----
$AppName       = 'VLC media player'    # name as shown in Add/Remove Programs
$Installer     = 'vlc-*-win64.exe'     # file in the Files folder (.exe or .msi)
$Version       = ''                    # e.g. '3.0.24' = skip the install if this version or newer is there ('' = always install)
$InstallArgs   = '/S'                  # silent switch for an .exe installer
$UninstallArgs = '/S'                  # silent switch for an .exe uninstaller
$CloseApps     = 'vlc'                 # process names to close, e.g. 'vlc','other'
$RemoveOld     = $false                # $true = remove every installed version before installing
$WarnSeconds   = 900                   # warning shown before closing, 900 = 15 minutes (0 = no warning)
$DoneSeconds   = 60                    # 'finished' message shown if the app was closed (0 = no message)
$MaxDefers     = 3                     # times a user can defer (0 = no Defer button)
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
if ($env:PROCESSOR_ARCHITEW6432) {     # relaunch in 64-bit PowerShell
    & "$env:windir\sysnative\WindowsPowerShell\v1.0\powershell.exe" -ExecutionPolicy Bypass -File $PSCommandPath -Mode $Mode
    exit $LASTEXITCODE
}

$LogDir = "$env:windir\Logs\Software"
New-Item $LogDir -ItemType Directory -Force | Out-Null
Start-Transcript "$LogDir\$($AppName -replace '\W','_')_$Mode.log" -Force | Out-Null
$Code = 0

function Finish($ExitCode) {
    Write-Host "Finished with exit code $ExitCode"
    Stop-Transcript | Out-Null
    exit $ExitCode
}

function Run($Exe, $Arguments) {
    Write-Host "Running: $Exe $Arguments"
    $p = Start-Process $Exe $Arguments -Wait -PassThru -WindowStyle Hidden
    Write-Host "Exit code: $($p.ExitCode)"
    if ($p.ExitCode -notin $OkCodes) { Finish $p.ExitCode }
    if ($p.ExitCode) { $script:Code = $p.ExitCode }
}

function Get-App {
    Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                     'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like "$AppName*" }
}

function Remove-App {
    foreach ($App in Get-App) {
        if ($App.WindowsInstaller -eq 1)                       { Run 'msiexec.exe' "/x $($App.PSChildName) /qn /norestart" }
        elseif ($App.UninstallString -match '^"?(.+?\.exe)')   { Run $Matches[1] $UninstallArgs }
    }

    $Waited = 0                        # some uninstallers carry on in the background
    while ((Get-App) -and $Waited -lt 60) { Start-Sleep 2; $Waited += 2 }
    if (Get-App) { Write-Host "$AppName is still installed"; Finish 1 }
}

# The warning window. It runs as the logged-on user so they can see it.
$Window = @'
param([string]$Title, [string]$Text, [int]$Seconds, [string]$Logo, [int]$DefersLeft, [int]$Done)
$Marker = "$PSScriptRoot\Deferred.txt"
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
$Button.Add_Click({ $Form.Close() })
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
    if ($script:Seconds -le 0) { $Form.Close() }
})
$Timer.Start()
[void]$Form.ShowDialog()
'@

function Show-Window($Text, $Seconds, $DefersLeft = 0, $Done = 0) {    # returns true if the user deferred
    $Dir  = "$env:ProgramData\MERO-Deploy"
    $Task = 'MERO-Deploy-Warning'
    Remove-Item $Dir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item $Dir -ItemType Directory -Force | Out-Null
    icacls $Dir /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null    # let the user's window write its answer
    Set-Content "$Dir\Warning.ps1" $Window
    if ($Logo) { Copy-Item "$PSScriptRoot\$Logo" "$Dir\Logo.png" -Force -ErrorAction SilentlyContinue }

    # conhost --headless stops a console window flashing up before the warning
    $Action    = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Dir\Warning.ps1`" -Title `"$WindowTitle`" -Text `"$Text`" -Seconds $Seconds -Logo `"$Dir\Logo.png`" -DefersLeft $DefersLeft -Done $Done"
    $Principal = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545'    # the logged-on user
    $Settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask $Task -Action $Action -Principal $Principal -Settings $Settings -Force | Out-Null
    Start-ScheduledTask $Task

    Start-Sleep 3                      # wait until the window closes, the user closes the app or the time runs out
    $Waited = 3
    while ((Get-ScheduledTask $Task).State -eq 'Running' -and ($Done -or (Get-Process $CloseApps -ErrorAction SilentlyContinue)) -and $Waited -lt ($Seconds + 10)) { Start-Sleep 1; $Waited++ }
    Stop-ScheduledTask $Task -ErrorAction SilentlyContinue

    $Deferred = Test-Path "$Dir\Deferred.txt"
    Unregister-ScheduledTask $Task -Confirm:$false
    Remove-Item $Dir -Recurse -Force -ErrorAction SilentlyContinue
    $Deferred
}

function Get-Ver($Text) { try { [version]($Text -replace '[^\d.]') } catch { [version]'0.0' } }

# Nothing to do if this version or newer is already installed
if ($Mode -eq 'Install' -and $Version) {
    $Installed = Get-App | ForEach-Object { Get-Ver $_.DisplayVersion } | Sort-Object | Select-Object -Last 1
    if ($Installed -ge (Get-Ver $Version)) { Write-Host "$AppName $Installed is already installed - nothing to do"; Finish 0 }
}

# Warn the user, let them defer, then close the app
$WasOpen  = $false
$DeferKey = "HKLM:\SOFTWARE\MERO-Deploy\$AppName"
$Used     = [int](Get-ItemProperty $DeferKey -ErrorAction SilentlyContinue).Defers

if (Get-Process $CloseApps -ErrorAction SilentlyContinue) {
    $WasOpen = $true
    if ($WarnSeconds -gt 0) {
        Write-Host "$AppName is open - warning the user for $WarnSeconds seconds"
        $Left  = [Math]::Max($MaxDefers - $Used, 0)
        $Doing = if ($Mode -eq 'Install') { 'updating' } else { 'removing' }
        $Text  = "We are $Doing $AppName, but it is open. Please save your work and close it."
        if ($MaxDefers -gt 0 -and $Left -eq 0) { $Text += " This can no longer be deferred." }
        if (Show-Window $Text $WarnSeconds $Left) {
            New-Item $DeferKey -Force | Out-Null
            Set-ItemProperty $DeferKey Defers ($Used + 1)
            Write-Host "The user deferred ($($Used + 1) of $MaxDefers)"
            Finish $DeferCode
        }
    }
    Get-Process $CloseApps -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}

if ($Mode -eq 'Install') {
    . $BeforeInstall
    if ($RemoveOld) { Remove-App }

    $File = Get-ChildItem "$PSScriptRoot\Files\$Installer" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $File) { Write-Host "Installer not found in the Files folder"; Finish 1 }

    if ($File.Extension -eq '.msi') { Run 'msiexec.exe' "/i `"$($File.FullName)`" /qn /norestart" }
    else                            { Run $File.FullName $InstallArgs }

    if (-not (Get-App)) { Write-Host "$AppName not found after install"; Finish 1 }
    . $AfterInstall
}

if ($Mode -eq 'Uninstall') {
    . $BeforeUninstall
    Remove-App
    . $AfterUninstall
}

Remove-Item $DeferKey -ErrorAction SilentlyContinue    # done - reset the defer count

# Tell the user it has finished, if their app was closed
if ($WasOpen -and $DoneSeconds -gt 0) {
    $Text = if ($Mode -eq 'Install') { "$AppName has been updated. You can open it again." } else { "$AppName has been removed." }
    Show-Window $Text $DoneSeconds 0 1 | Out-Null
}
Finish $Code
