<#
.SYNOPSIS
    Tests for MERO Deploy Studio
.DESCRIPTION
    Runs the deployment script and Studio's own functions against a pretend PC. The installed apps, installers,
    processes and scheduled tasks are all made up, so nothing on this PC is installed, removed or closed.
    Run it after every change:  powershell.exe -ExecutionPolicy Bypass -File Tests\Test-Studio.ps1
    Exits with 1 if anything failed.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Version:        2.0
#>
param([string]$Template = (Join-Path (Split-Path $PSScriptRoot) 'Template'))

$Temp = Join-Path ([IO.Path]::GetTempPath()) "MERO-Test-$(Get-Random)"
$Pkg  = Join-Path $Temp 'Package'
$null = New-Item (Join-Path $Pkg 'Files') -ItemType Directory -Force
$script:Bad = $script:Good = 0
function Check($Name, $Is, $Saw) { if ($Is) { $script:Good++; Write-Host "PASS  $Name" } else { $script:Bad++; Write-Host "FAIL  $Name" -ForegroundColor Red; if ($Saw) { Write-Host "      Saw: $Saw" } } }    # $Saw = what to print if it fails

# ---- Part 1: the deployment script on a pretend PC ----
$AppText = [IO.File]::ReadAllText((Join-Path $Template 'MERO-Deploy-App.ps1'))
$AppText = [regex]::Replace($AppText, '(?s)if \(\$env:PROCESSOR_ARCHITEW6432\).*?\r?\n\}\r?\n', '')
$AppText = [regex]::Replace($AppText, '(?s)if \(-not \(\[Security\.Principal.*?\r?\n\}\r?\n', '')

function Invoke-Package($Set, $Apps, $Adds, $Mode = 'Install', [switch]$Open, [string]$Window = 'Ready', [switch]$SignedIn, $Defers = 0, [string[]]$File = 'app.exe', $ExitCode = 0, $UninstallCode = 0, $Rights, $People, $Leaves) {
    $Text = $AppText
    $Use  = @{ AppName = "'Contoso'"; Installer = "'app.exe'"; Version = "'2.0'"; CloseApps = "'app'" }
    foreach ($Key in $Set.Keys) { $Use[$Key] = $Set[$Key] }
    if ($Use.After) { $Text = [regex]::Replace($Text, '(?m)^\$AfterInstall\s*= \{', '$0' + "`r`n    $($Use.After)".Replace('$', '$$')); $Use.Remove('After') }
    foreach ($Key in $Use.Keys) { $Text = [regex]::Replace($Text, "(?m)^\`$$Key\s*=[^\r\n]*", "`$$Key = $($Use[$Key])".Replace('$', '$$')) }
    $Run = Join-Path $Pkg 'Run.ps1'
    [IO.File]::WriteAllText($Run, $Text)
    [IO.Directory]::GetFiles((Join-Path $Pkg 'Files')) | ForEach-Object { [IO.File]::Delete($_) }
    foreach ($One in $File | Where-Object { $_ }) { [IO.File]::WriteAllText((Join-Path (Join-Path $Pkg 'Files') $One), 'x') }

    $global:PC = @{ Apps = [Collections.ArrayList]@(); Log = [Collections.ArrayList]@(); Open = [bool]$Open; Window = $Window; SignedIn = [bool]$SignedIn; Defers = $Defers; Missed = 0; Closed = $false; Adds = $Adds; ExitCode = $ExitCode; UninstallCode = $UninstallCode; Files = $File; Rights = $Rights; People = $People; Leaves = $Leaves; Asked = @(); Locks = ''; Ran = ''; Args = ''; Tasks = ''; Stubs = @() }
    foreach ($One in $Apps) { [void]$PC.Apps.Add((New-Entry $One[0] $One[1])) }
    if ($Rights) { foreach ($One in $PC.Apps) { $One.WindowsInstaller = 0; $One.UninstallString = '"C:\Vendor\unins.exe"' } }    # an .exe uninstaller, with these permissions on it
    $Old = $env:windir, $env:ProgramData, $env:ProgramFiles
    $env:windir = $env:ProgramData = $env:ProgramFiles = $Temp
    try { & $Run -Mode $Mode 6>&1 | ForEach-Object { [void]$PC.Log.Add("$_") }; $PC.Exit = $LASTEXITCODE } finally { $env:windir, $env:ProgramData, $env:ProgramFiles = $Old }
    $PC.Names = @($PC.Apps | ForEach-Object { "$($_.DisplayName) $($_.DisplayVersion)" })
    $PC.Text  = $PC.Log -join "`n"
    $PC
}
function global:New-Entry($Name, $Version) {
    $Id = "{$([guid]::NewGuid().ToString().ToUpper())}"
    [pscustomobject]@{ DisplayName = $Name; DisplayVersion = $Version; WindowsInstaller = 1; PSChildName = $Id; UninstallString = "MsiExec.exe /X$Id"; QuietUninstallString = ''; PSPath = "pretend:$Id" }
}

function global:New-Rights($Rights, $Owner = 'S-1-5-32-544') {    # what Get-Acl gives back, with one rule in it: who, which rights, how it is passed on
    $Rule = [pscustomobject]@{ IdentityReference = $Rights[0]; FileSystemRights = $Rights[1]; PropagationFlags = $Rights[2]; AccessControlType = 'Allow' }
    [pscustomobject]@{ Rule = $Rule; Who = $Owner } | Add-Member ScriptMethod GetAccessRules { , @($this.Rule) } -PassThru | Add-Member ScriptMethod GetOwner { $this.Who } -PassThru
}

$Fakes = @{
    'Get-ItemProperty'    = { param($Path) if ("$Path" -match 'HKLM.*Uninstall') { @($PC.Apps) } elseif ("$Path" -match 'HKEY_USERS.*Uninstall') { @($PC.Own | Where-Object { $_ }) } elseif ("$Path" -like 'HKLM:\SOFTWARE\MERO-Deploy*') { [pscustomobject]@{ Defers = $PC.Defers; Missed = $PC.Missed } } }
    'Set-ItemProperty'    = { param($Path, $Name, $Value) if ($Name -eq 'Defers') { $PC.Defers = $Value; $PC.Key = $Path } elseif ($Name -eq 'Missed') { $PC.Missed = $Value } elseif ($Name -eq 'StubPath') { $PC.Stubs += $Value } }
    'New-Item'            = { param($Path, $ItemType, [switch]$Force) if ("$Path" -notlike 'HK*') { Microsoft.PowerShell.Management\New-Item $Path -ItemType Directory -Force } }
    'Remove-Item'         = { param($Path, $LiteralPath, [switch]$Recurse, [switch]$Force, $ErrorAction) $At = "$Path$LiteralPath"; if ($At -like 'HK*') { $PC.Defers = 0 } elseif ($At -like '*MERO-*') { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $At -Recurse -Force -ErrorAction SilentlyContinue } }
    'Test-Path'           = { param($Path, $LiteralPath) $At = "$Path$LiteralPath"; if ($At -like 'pretend:*') { $At -in $PC.Apps.PSPath } else { Microsoft.PowerShell.Management\Test-Path -LiteralPath $At } }
    'Start-Process'       = {
        param($FilePath, $ArgumentList, [switch]$Wait, [switch]$PassThru, $WindowStyle)
        $Code = 0; $PC.Ran += "$FilePath;"; $PC.Args += "$ArgumentList;"
        if ("$ArgumentList" -match '/x (\{.+?\})') { $PC.Apps.Remove(($PC.Apps | Where-Object { $_.PSChildName -eq $Matches[1] })); $Code = $PC.UninstallCode }
        elseif ("$FilePath" -eq 'C:\Vendor\unins.exe') { $PC.Apps.Clear() }
        elseif ($PC.Adds -and $PC.Adds[0][2] -eq 'me') { $PC.Own = New-Entry $PC.Adds[0][0] $PC.Adds[0][1] }    # puts it on for one user only
        else { $Code = $PC.ExitCode; foreach ($One in $PC.Adds) { [void]$PC.Apps.Add((New-Entry $One[0] $One[1])) } }
        [pscustomobject]@{ Id = 1; Handle = 1; HasExited = $true; ExitCode = $Code }
    }
    'Get-Process'         = { param($Name) if ("$Name" -eq 'explorer') { if ($PC.SignedIn) { 1 } } elseif ($PC.Open) { if ($PC.People) { $i = 100; foreach ($One in $PC.People) { $i++; [pscustomobject]@{ Name = 'app'; Id = $i } } } else { [pscustomobject]@{ Name = 'app' } } } }
    'Stop-Process'        = { process { $PC.Open = $false; $PC.Closed = $true } }
    'Get-Acl'             = { param($LiteralPath) New-Rights $PC.Rights }
    'Get-Item'            = { param($Path, $LiteralPath, [switch]$Force, $ErrorAction) $At = "$Path$LiteralPath"; if ($At -match '^C:[\\/]?(Vendor.*)?$') { [pscustomobject]@{ Attributes = 'Normal' } } else { Microsoft.PowerShell.Management\Get-Item -LiteralPath $At -Force -ErrorAction SilentlyContinue } }
    'Get-CimInstance'     = { $i = 100; foreach ($One in $PC.People) { $i++; if ($One.Left) { continue }; [pscustomobject]@{ Name = 'app.exe'; ProcessId = $i; SessionId = $i; Sid = $One.RunAs }; if (-not $One.NoDesktop) { [pscustomobject]@{ Name = 'explorer.exe'; ProcessId = $i + 100; SessionId = $i; Sid = $One.Sid } } } }
    'Invoke-CimMethod'    = { param($InputObject, $MethodName, $ErrorAction) [pscustomobject]@{ Sid = $InputObject.Sid } }
    'Start-Sleep'         = { }
    'Start-Transcript'    = { }
    'Stop-Transcript'     = { }
    'icacls'              = { $PC.Locks += "$args`n" }
    'New-ScheduledTaskAction' = { param($Execute, $Argument) $PC.Argument = $Argument; $PC.Tasks += "$Argument`n" }; 'New-ScheduledTaskPrincipal' = { param($UserId, $GroupId, $LogonType) $PC.Who = "$UserId$GroupId"; 1 }; 'New-ScheduledTaskSettingsSet' = { 1 }
    'Register-ScheduledTask'  = { }; 'Stop-ScheduledTask' = { }; 'Unregister-ScheduledTask' = { }
    'Start-ScheduledTask'     = { if ($PC.Argument -match '\.cmd') { return }; $PC.Asked += $PC.Who; if ($PC.People) { $One = $PC.People | Where-Object { $_.Sid -eq $PC.Who }; if ($PC.Argument -match '-File "(.+)\\Warning\.ps1"') { if ($One.Says) { Set-Content "$($Matches[1])\Answer.txt" $One.Says } }; if ($One.Closes) { $One.Left = $true }; return }; Get-ChildItem (Join-Path $env:ProgramFiles 'MERO-Deploy') -Directory | Where-Object { $_.Name -like '*-*-*' } | ForEach-Object { $PC.Home = $_.FullName; $_ } | ForEach-Object { $PC.Config = [IO.File]::ReadAllText((Join-Path $_.FullName 'Config.json')) | ConvertFrom-Json }; if ($PC.Window -ne 'Ready') { Get-ChildItem (Join-Path $env:ProgramFiles 'MERO-Deploy') -Directory | Where-Object { $_.Name -like '*-*-*' } | ForEach-Object { Set-Content (Join-Path $_.FullName 'Answer.txt') $PC.Window } } }
    'Get-ScheduledTask'       = { [pscustomobject]@{ State = 'Ready' } }
}
foreach ($Name in $Fakes.Keys) { Set-Item "function:global:$Name" $Fakes[$Name] }

try {
    $R = Invoke-Package @{ AppName = "'Microsoft .NET Runtime'"; Version = "'8.0.12'"; Branch = "'8.0 x64'"; RemoveOld = '$true' } @(@('Microsoft .NET Runtime - 6.0.36 (x64)', '6.0.36.34217'), @('Microsoft .NET Runtime - 8.0.10 (x64)', '8.0.10.34118'), @('Microsoft .NET Runtime - 8.0.10 (x86)', '8.0.10.34118')) @(, @('Microsoft .NET Runtime - 8.0.12 (x64)', '8.0.12.34404'))
    Check '.NET 8 package leaves .NET 6 and the 32-bit copy alone' ("$($R.Names)" -match ' 6\.0\.36' -and "$($R.Names)" -match '\(x86\)' -and "$($R.Names)" -notmatch '8\.0\.10 \(x64\)' -and $R.Exit -eq 0)
    $R = Invoke-Package @{ AppName = "'Microsoft .NET Runtime'"; Version = "'8.0.12'"; Branch = "'8.0 x64'" } @(, @('Microsoft .NET Runtime - 9.0.1 (x64)', '9.0.1.34221')) @(, @('Microsoft .NET Runtime - 8.0.12 (x64)', '8.0.12.34404'))
    Check '.NET 8 still installs when only .NET 9 is there' ($R.Names.Count -eq 2 -and $R.Exit -eq 0)
    $R = Invoke-Package @{ AppName = "'Python'"; Version = "'3.12.4150'"; RemoveOld = '$true' } @(@('Python Launcher', '3.10.8'), @('Python 3.12.1 (64-bit)', '3.12.1150.0')) @(, @('Python 3.12.4 (64-bit)', '3.12.4150.0'))
    Check 'Python package leaves Python Launcher alone' ("$($R.Names)" -match 'Launcher' -and "$($R.Names)" -notmatch '3\.12\.1 ')
    $R = Invoke-Package @{ Version = "'9.0'"; RemoveOld = '$true' } @(@('Contoso', '8.0'), @('Contoso', '10.0')) @(, @('Contoso', '9.0'))
    Check 'A newer version is never downgraded' ("$($R.Names)" -match 'Contoso 10\.0' -and $R.Exit -eq 0)
    $R = Invoke-Package @{ Version = "'9.0'"; RemoveOld = '$true' } @(@('Contoso', '8.0'), @('Contoso', '9.0')) @(, @('Contoso', '9.0'))
    Check 'A leftover old version beside the same one is still cleared' ("$($R.Names)" -eq 'Contoso 9.0' -and $R.Exit -eq 0)
    $R = Invoke-Package @{ RemoveOld = '$true' } @(, @('Contoso', '1.0')) @() -File ''
    Check 'A missing installer changes nothing' ("$($R.Names)" -eq 'Contoso 1.0' -and $R.Exit -eq 1)
    $R = Invoke-Package @{} @(, @('Contoso', '1.0')) @()
    Check 'An installer that changes nothing is reported as failed' ($R.Exit -eq 1)
    $R = Invoke-Package @{ Version = "'3.0.24'"; RemoveOld = '$true' } @(@('Contoso', '3.0.23'), @('Contoso', '3.0.24.9')) @(, @('Contoso', '3.0.24.1'))
    Check 'A newer build of the same version is never removed' ("$($R.Names)" -match '3\.0\.24\.9' -and "$($R.Names)" -notmatch '3\.0\.24\.1' -and $R.Exit -eq 0)
    $R = Invoke-Package @{ RemoveOld = '$true' } @(@('Contoso', '1.0'), @('Contoso', '')) @(, @('Contoso', '2.0'))
    Check 'An entry with no version is left alone' ($R.Names -contains 'Contoso ' -and "$($R.Names)" -notmatch '1\.0')
    $R = Invoke-Package @{ Version = "''"; RemoveOld = '$true' } @(, @('Contoso', '9.0')) @(, @('Contoso', '2.0'))
    Check 'Nothing is removed first when Version is blank' ("$($R.Names)" -match '9\.0')
    $R = Invoke-Package @{} @() @(, @('Contoso', ''))
    Check 'An install with no version listed is not called a success' ($R.Exit -eq 1)
    $R = Invoke-Package @{ RemoveOld = '$true' } @(, @('Contoso', '1.0')) @(, @('Contoso', '1.5')) -UninstallCode 3010
    Check 'A restart code from an uninstall does not hide a failed install' ($R.Exit -eq 1)
    $R = Invoke-Package @{ Installer = "'app-*.exe'" } @(, @('Contoso', '1.0')) @() -File 'app-1.exe', 'app-2.exe'
    Check 'Two installers that match change nothing' ($R.Exit -eq 1 -and $R.Text -match '2 files match')
    $R = Invoke-Package @{} @(, @('Contoso', '1.0')) @() -ExitCode 3010
    Check 'A restart code is still passed to Intune' ($R.Exit -eq 3010)
    $R = Invoke-Package @{} @(, @('Contoso', '2.0.0.0')) @()
    Check 'The same version is skipped' ($R.Exit -eq 0 -and $R.Text -match 'already installed')
    $R = Invoke-Package @{ Version = "'2024.1'" } @(, @('Contoso', '2024.1.0.5.7')) @()
    Check 'A five-part version can be read' ($R.Text -match 'already installed')
    $R = Invoke-Package @{ AppName = "''" } @(@('Company VPN', '5.0'), @('Microsoft Office', '16.0')) @() -Mode Uninstall
    Check 'A blank app name removes nothing' ($R.Names.Count -eq 2 -and $R.Exit -eq 1)
    $R = Invoke-Package @{} @(@('Contoso', '1.0'), @('Contoso Reader', '1.0')) @() -Mode Uninstall
    Check 'Uninstall takes off the app and nothing else' ("$($R.Names)" -eq 'Contoso Reader 1.0' -and $R.Exit -eq 0)
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open -SignedIn
    Check 'The app stays open if the warning could not be shown' (-not $R.Closed -and $R.Exit -eq 1602 -and $R.Missed -eq 1)
    Check 'A missed warning does not use up a deferral' ($R.Defers -eq 0)
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open -SignedIn -Defers 3
    Check 'It is never closed without an answer, even with no deferrals left' (-not $R.Closed -and $R.Exit -eq 1602)
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open -SignedIn -Window 'S'
    Check 'A window that was shown but ended without an answer does not close the app' (-not $R.Closed -and $R.Exit -eq 1602)
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open -SignedIn -Window 'C'
    Check 'Continue closes the app and carries on' ($R.Closed -and $R.Exit -eq 0)
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open -SignedIn -Window '1'
    Check 'Defer works' (-not $R.Closed -and $R.Exit -eq 1602)
    $R = Invoke-Package @{ AppName = "'Contoso [LTS]'" } @() @(, @('Contoso [LTS]', '2.0')) -Open -SignedIn -Window '1'
    Check 'Deferrals are counted for an app with square brackets in its name' ($R.Exit -eq 1602 -and $R.Key -like 'HKLM*' -and $R.Key -notmatch '[\[\]*?]')
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open -SignedIn -Window '1' -Defers 3
    Check 'A user cannot defer more times than allowed' ($R.Closed -and $R.Exit -eq 0)
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open
    Check 'It carries on when nobody is signed in' ($R.Closed -and $R.Exit -eq 0)
    $R = Invoke-Package @{ AppName = "'Contoso ""Pro"" Tools\'"; WindowTitle = "'IT ""notice""'" } @() @(, @('Contoso "Pro" Tools\', '2.0')) -Open -SignedIn -Window 'C'
    Check 'Quotes in the app name or title cannot break the warning' ($R.Argument -notmatch 'Contoso|notice' -and $R.Config.Title -eq 'IT "notice"' -and $R.Config.Text -match 'Contoso "Pro" Tools' -and $R.Exit -eq 0)
    Check 'The warning lives where only administrators can write' ($R.Home -like (Join-Path (Join-Path $Temp 'MERO-Deploy') '*'))
    # Two people signed in. Only those who have the app open are asked, and each has their own answer
    $A = 'S-1-5-21-1-2-3-1001'; $B = 'S-1-12-1-9-9-9-9'
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open -SignedIn -People @(, @{ Sid = $A; Says = 'C' })
    Check 'Two people: only the one with the app open is asked' ("$($R.Asked | Select-Object -Unique)" -eq $A -and $R.Closed -and $R.Exit -eq 0)
    Check 'Two people: nobody else can read or answer the warning' ($R.Locks -match "\*${A}:\(R,W\)" -and $R.Locks -notmatch 'S-1-5-32-545')
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open -SignedIn -People @(@{ Sid = $A; Says = 'C' }, @{ Sid = $B; Says = 'C' })
    Check 'Two people: closed when both agree' ($R.Closed -and $R.Exit -eq 0 -and @($R.Asked | Select-Object -Unique).Count -eq 2)
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open -SignedIn -People @(@{ Sid = $A; Says = 'C' }, @{ Sid = $B; Says = '1' })
    Check 'Two people: one of them deferring is enough' (-not $R.Closed -and $R.Exit -eq 1602 -and $R.Defers -eq 1)
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open -SignedIn -People @(@{ Sid = $A; Says = 'C' }, @{ Sid = $B; Says = 'S' })
    Check 'Two people: one cannot answer for the other' (-not $R.Closed -and $R.Exit -eq 1602 -and $R.Missed -eq 1)
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open -SignedIn -People @(@{ Sid = $A; Says = 'C' }, @{ Sid = $B; Says = 'S'; Closes = $true })
    Check 'Two people: someone who closed the app does not have to answer' ($R.Closed -and $R.Exit -eq 0)
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open -SignedIn -Defers 3 -People @(@{ Sid = $A; Says = '1' }, @{ Sid = $B; Says = 'S' })
    Check 'Two people: a made-up deferral does not close the app on someone else' (-not $R.Closed -and $R.Exit -eq 1602)
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0')) -Open -SignedIn -People @(, @{ Sid = $A; Says = 'C'; RunAs = 'S-1-5-18' })
    Check 'If the app runs as someone else, the person at that desktop is asked' ("$($R.Asked | Select-Object -Unique)" -eq $A -and $R.Exit -eq 0)

    $R = Invoke-Package @{} @(, @('Contoso', '1.0')) @() -Mode Uninstall -Rights 'S-1-5-11', 0x1301BF, 'None'
    Check 'An uninstaller that users can change is not run as System' ($R.Ran -notmatch 'unins' -and $R.Exit -eq 1 -and $R.Names.Count -eq 1)
    $R = Invoke-Package @{ RemoveOld = '$true' } @(, @('Contoso', '1.0')) @(, @('Contoso', '2.0')) -Open -SignedIn -Window 'C' -Rights 'S-1-5-11', 0x1301BF, 'None'
    Check 'If the old version cannot be removed safely, nothing is closed first' (-not $R.Closed -and $R.Exit -eq 1)
    $R = Invoke-Package @{ TrustOpenFolder = '$true' } @(, @('Contoso', '1.0')) @() -Mode Uninstall -Rights 'S-1-5-11', 0x1301BF, 'None'
    Check 'TrustOpenFolder runs it anyway' ($R.Ran -match 'unins' -and $R.Exit -eq 0)
    $R = Invoke-Package @{} @(, @('Contoso', '1.0')) @() -Mode Uninstall -Rights 'S-1-5-32-545', 0x1200A9, 'None'
    Check 'An uninstaller that users can only read is run' ($R.Ran -match 'unins' -and $R.Exit -eq 0)
    $R = Invoke-Package @{ After = 'Copy-ToUsers "$PSScriptRoot\Files\app.exe" "AppData\Roaming\App"; Remove-FromUsers "AppData/Local/Old"; Remove-FromUsers "..\..\Windows"; Remove-FromUsers "x%WINDIR%"' } @() @(, @('Contoso', '2.0')) -SignedIn
    $Cmds = @(Get-ChildItem (Join-Path $Temp 'MERO-Deploy') -Recurse -Filter '*.cmd' | Sort-Object Name | ForEach-Object { [IO.File]::ReadAllText($_.FullName) })
    Check 'Files in a profile are copied and removed by the user, not by System' ($R.Stubs.Count -eq 2 -and $Cmds.Count -eq 2 -and $Cmds[0] -match 'xcopy.exe ".+" "%USERPROFILE%\\AppData\\Roaming\\App"' -and $Cmds[1] -match 'rd /s /q "%USERPROFILE%\\AppData\\Local\\Old"')
    Check 'It is only marked as done if it worked' ($Cmds[0] -match '(?s)exit /b 1.*reg.exe add' -and $Cmds[1] -match '(?s)exit /b 1.*reg.exe add')
    Check 'Someone signed in gets it now, and the profile path is not on the command line' ($R.Tasks -match '--headless .+cmd\.exe /d /c ".+\.cmd"' -and $R.Tasks -notmatch 'USERPROFILE')
    Check 'A path that leaves the profile is refused' ("$($R.Stubs)" -notmatch 'WINDIR|\.\.' -and $R.Text -match 'not a folder inside a profile')
    $R = Invoke-Package @{ Installer = "'app.msi'" } @() @(, @('Contoso', '2.0')) -File 'app.msi'
    Check 'An .msi normally gets the full log' ($R.Args -match '/l\*v')
    $R = Invoke-Package @{ Installer = "'app.msi'"; Transform = "'a.mst'" } @() @(, @('Contoso', '2.0')) -File 'app.msi', 'a.mst'
    Check 'A transform can hold a key, so there is no .msi log' ($R.Args -notmatch '/l' -and $R.Text -match 'No \.msi log')
    $R = Invoke-Package @{ Installer = "'app.msi'"; InstallArgs = "'INSTALLLEVEL=3 ALLUSERS=1 ACCEPT=yes'" } @() @(, @('Contoso', '2.0')) -File 'app.msi'
    Check 'Settings that are known to be harmless keep the full .msi log' ($R.Args -match 'INSTALLLEVEL=3 ALLUSERS=1 ACCEPT=yes /qn /norestart /l\*v')
    $R = Invoke-Package @{ Installer = "'app.msi'"; InstallArgs = "'INSTALLLEVEL=3 SITE=Zq7Hush'" } @() @(, @('Contoso', '2.0')) -File 'app.msi'
    Check 'A setting that is not known means no .msi log, and is hidden' ($R.Args -match 'SITE=Zq7Hush /qn' -and $R.Args -notmatch '/l' -and $R.Text -match 'INSTALLLEVEL=3 \*\*\* /qn' -and $R.Text -notmatch 'Zq7Hush')
    $R = Invoke-Package @{ InstallArgs = "'/S /p Zq7Hush -pZq7Hush FOO=Zq7Hush /foo:Zq7Hush Zq7Hush ""Zq7Hush x"" /v""/qn BAR=Zq7Hush""'" } @() @(, @('Contoso', '2.0'))
    Check 'A password with any name, or none, stays out of the log' ($R.Args -match 'FOO=Zq7Hush' -and $R.Text -notmatch 'Zq7Hush' -and $R.Text -match 'Running: \S+ /S \*\*\* \*\*\* \*\*\* \*\*\* \*\*\* \*\*\* \*\*\* /v"/qn \*\*\*"')
    $R = Invoke-Package @{ MaxMissed = '2' } @() @(, @('Contoso', '2.0')) -Open -SignedIn
    Check 'MaxMissed still leaves it open the first time' (-not $R.Closed -and $R.Exit -eq 1602)
    $R = Invoke-Package @{ MaxMissed = '1' } @() @(, @('Contoso', '2.0')) -Open -SignedIn
    Check 'MaxMissed closes it once the limit is reached' ($R.Closed -and $R.Exit -eq 0)
    $R = Invoke-Package @{ Version = "'1.0.202612260130'" } @(, @('Contoso', '1.0.202612260130')) @()
    Check 'A version with a very long build stamp can be read' ($R.Text -match 'already installed')
    $R = Invoke-Package @{ RemoveOld = '$true' } @(, @('Contoso', '1.0.202612260130')) @(, @('Contoso', '2.0'))
    Check 'A long build stamp is still seen as older' ("$($R.Names)" -eq 'Contoso 2.0')
    $R = Invoke-Package @{ Version = "'1.0.202612260131'" } @(, @('Contoso', '1.0.202612260130')) @(, @('Contoso', '1.0.202612260131'))
    Check 'A newer long build stamp is still installed over an older one' ($R.Text -notmatch 'already installed')
    $R = Invoke-Package @{ Installer = "'app.msi'"; InstallArgs = "'/quiet LEVEL=3'" } @() @(, @('Contoso', '2.0')) -File 'app.msi'
    Check 'The log says when install settings are ignored for an .msi' ($R.Text -match 'all of it was ignored')
    $R = Invoke-Package @{ Installer = "'app[1].exe'" } @() @(, @('Contoso', '2.0')) -File 'app[1].exe'
    Check 'An installer with square brackets in its name works' ($R.Exit -eq 0)
    $R = Invoke-Package @{ InstallArgs = "'/S /license LIC-777 ADMINPASS=HUSH1 PIN=4321 LICENSEKEY=ABC-123 PASSWORD=""my secret"" /key XYZ789 INSTALLLEVEL=3'" } @() @(, @('Contoso', '2.0'))
    Check 'Keys and passwords stay out of the log' ($R.Text -notmatch 'ABC-123|my secret|XYZ789|LIC-777|HUSH1|4321' -and $R.Text -match 'INSTALLLEVEL=3')

    # Going back to an older version
    $R = Invoke-Package @{ GoBack = '$true' } @(, @('Contoso', '3.0')) @(, @('Contoso', '2.0'))
    Check 'Go back takes the newer one off and puts this one on' ($R.Exit -eq 0 -and "$($R.Names)" -eq 'Contoso 2.0' -and $R.Text -match 'Going back to 2\.0\. 3\.0 is installed now') $R.Text
    $R = Invoke-Package @{} @(, @('Contoso', '3.0')) @(, @('Contoso', '2.0'))
    Check 'Without it, a newer one is left alone' ($R.Exit -eq 0 -and "$($R.Names)" -eq 'Contoso 3.0' -and $R.Text -match 'nothing to do') $R.Text
    $R = Invoke-Package @{ GoBack = '$true' } @(, @('Contoso', '2.0')) @(, @('Contoso', '2.0'))
    Check 'Go back does nothing if this version is already on' ($R.Exit -eq 0 -and -not $R.Ran -and $R.Text -match 'nothing to do') $R.Text
    $R = Invoke-Package @{ GoBack = '$true' } @(, @('Contoso', '1.0')) @(, @('Contoso', '2.0'))
    Check 'Go back does not remove an older one unless told to' ($R.Exit -eq 0 -and $R.Text -notmatch 'Removing') $R.Text
    $R = Invoke-Package @{ GoBack = '$true'; RemoveOld = '$true' } @(@('Contoso', '1.0'), @('Contoso', '3.0')) @(, @('Contoso', '2.0'))
    Check 'With both ticked, only this version is left' ($R.Exit -eq 0 -and "$($R.Names)" -eq 'Contoso 2.0') $R.Text
    $R = Invoke-Package @{ GoBack = '$true'; Branch = "'8.0'"; Version = "'8.0.1'" } @(@('Contoso', '8.0.5'), @('Contoso', '9.0.1')) @(, @('Contoso', '8.0.1'))
    Check 'Go back keeps to its release line' ($R.Exit -eq 0 -and "$($R.Names)" -match '9\.0\.1' -and "$($R.Names)" -match '8\.0\.1' -and "$($R.Names)" -notmatch '8\.0\.5') "$($R.Names) $($R.Text)"
    $R = Invoke-Package @{ GoBack = '$true' } @(, @('Contoso', '3.0')) @(, @('Contoso', '2.0')) -File ''
    Check 'Go back removes nothing if the installer is missing' ($R.Exit -eq 1 -and "$($R.Names)" -eq 'Contoso 3.0') $R.Text
    $R = Invoke-Package @{ GoBack = '$true' } @(, @('Contoso', '3.0')) @(, @('Contoso', '2.0')) -Open -SignedIn -Window 'Deferred'
    Check 'Go back can be deferred, and removes nothing then' ("$($R.Names)" -eq 'Contoso 3.0' -and $R.Exit -ne 0) $R.Text
    $R = Invoke-Package @{ AppName = "'QGIS'"; Version = "'4.4.0'"; RemoveOld = '$true' } @(, @("QGIS 3.44.4 'Solothurn'", '3.44.4')) @(, @("QGIS 4.4.0 'Next'", '4.4.0'))
    Check 'An old QGIS is removed, whatever its nickname' ($R.Exit -eq 0 -and "$($R.Names)" -match '4\.4\.0$' -and $R.Names.Count -eq 1) $R.Text

    # An install that nobody else can see, and names that are nearly right
    $R = Invoke-Package @{} @() @(, @('Contoso', '2.0', 'me'))
    Check 'An install for one user only fails, and says why' ($R.Exit -eq 1 -and $R.Text -match 'for one user only' -and $R.Text -match '/InstallationType=AllUsers') $R.Text
    $R = Invoke-Package @{} @() @(, @('Contoso (Studio Edition)', '2.0'))
    Check 'A name that is nearly right is given in the log' ($R.Exit -eq 1 -and $R.Text -match 'a name like it: Contoso \(Studio Edition\)' -and $R.Text -notmatch 'one user only') $R.Text
    $R = Invoke-Package @{ AppName = "'Anaconda3'"; Version = "'2026.07'"; RemoveOld = '$true' } @(, @('Anaconda3 2022.10 (Python 3.9.13 64-bit)', '2022.10')) @(, @('Anaconda3 2026.07-1 (Python 3.13.9 64-bit)', '2026.07-1'))
    Check 'An old Anaconda is removed first, and the new one is found' ($R.Exit -eq 0 -and $R.Names.Count -eq 1 -and $R.Names[0] -match '2026') $R.Text
}
finally { foreach ($Name in $Fakes.Keys) { Microsoft.PowerShell.Management\Remove-Item "function:$Name" } }

# ---- Part 2: Studio's own functions ----
$Need = '$Shared', '$Matching', '$OldCommon', '$OldRemoval', '$UserRemoval', '$Detect', '$DetectGone', '$DetectExact', '$SafeSums', '$SandboxTest', '$Slots', '$Jobs', '$Own', '$Junk', '$NameFormat', '$RunFile', '$Rows', '$Intune', '$MsiTrouble', '$MsiPair', '$MsiLocked', '$UpdateOn', '$UpdateOff', '$Style', '$TaskFile', '$ItemKinds', '$TaskPart', '$TaskSandbox', '$IsDetect', '$IsFix'
$Code = [IO.File]::ReadAllText((Join-Path $Template 'MERO-Deploy-Studio.ps1'))
$Tree = [Management.Automation.Language.Parser]::ParseInput($Code, [ref]$null, [ref]$null).EndBlock.Statements
$Load = foreach ($Part in $Tree) {
    if ($Part.Extent.Text -match '^# ---- Start') { break }
    if ($Part -is [Management.Automation.Language.FunctionDefinitionAst] -or "$($Part.Left)" -in $Need -or $Part.Extent.Text -match '^(foreach \(\$Part in|\. \(\[scriptblock\])') { $Part.Extent.Text }
}
$Lib = Join-Path $Temp 'Lib'
$null = New-Item $Lib -ItemType Directory
Copy-Item (Join-Path $Template '*') $Lib
[IO.File]::WriteAllText((Join-Path $Lib 'Functions.ps1'), ($Load -join "`r`n"), (New-Object Text.UTF8Encoding $true))    # in the same folder as the template, where Studio lives
. (Join-Path $Lib 'Functions.ps1')
Set-Item function:Show-NewPackage { }

$Curly = "Children$([char]0x2019)s Player"
$Names = @(
    @('VLC media player', 'VLC media player', $true), @('7-Zip 24.08 (x64)', '7-Zip', $true), @('7-Zip 24.08 (x64 edition)', '7-Zip', $true), @('Notepad++ (64-bit x64)', 'Notepad++', $true), @('Mozilla Firefox (x64 en-GB)', 'Mozilla Firefox', $true),
    @('Mozilla Firefox ESR (x64 en-US)', 'Mozilla Firefox', $false), @('PuTTY release 0.81 (64-bit)', 'PuTTY', $true), @('WinRAR 7.01 (64-bit)', 'WinRAR', $true), @('FME Form 2024.1 (Build 24627 - win64)', 'FME Form', $true),
    @('Google Chrome Beta', 'Google Chrome', $false), @('Microsoft Visual Studio Code (User)', 'Microsoft Visual Studio Code', $true), @('Python 3.12.4 Core Interpreter (64-bit)', 'Python', $false), @('Git', 'Git', $true), @('GitHub CLI', 'Git', $false),
    @('Microsoft Visual C++ 2015-2022 Redistributable (x64) - 14.40.33810', 'Microsoft Visual C++ 2015-2022 Redistributable', $true), @('Anything 1.0', '', $false), @('1.0', ' - ', $false)
)
foreach ($One in 'Contoso (Preview)', 'Contoso 365', 'Contoso (365)', 'Contoso (LTS)', 'Contoso 2024') { Check "Matching: '$One' is not 'Contoso'" (-not (Test-AppName (Get-Entry $One '2.0') 'Contoso')) }
foreach ($One in @('Java 8 Update 391 (64-bit)', 'Java', '8.0.3910.13'), @('Contoso 2024', 'Contoso', '2024.1'), @('Eclipse Temurin JDK with Hotspot 17.0.10+7 (x64)', 'Eclipse Temurin JDK with Hotspot', '17.0.10.7')) { Check "Matching: '$($One[0])' is '$($One[1])'" (Test-AppName (Get-Entry $One[0] $One[2]) $One[1]) }
foreach ($One in @('Contoso 2.0 (x64)', $true), @('Contoso 2.0 (64-bit)', $true), @('Contoso 2.0 (32 bit)', $false), @('Contoso 2.0 (x86)', $false), @('Contoso 2.0 (arm64)', $false), @('Contoso 2.0', $false)) { Check "Matching: '$($One[0])' on the 2.0 x64 line is $($One[1])" ((Test-AppName (Get-Entry $One[0] '2.0') 'Contoso' '2.0 x64') -eq $One[1]) }
foreach ($One in $Names) { Check "Matching: '$($One[0])' for '$($One[1])' is $($One[2])" ((Test-AppName (Get-Entry $One[0] '1.0') $One[1]) -eq $One[2]) }
Check 'Matching stays quick on an awkward name' ((Measure-Command { Test-AppName (Get-Entry "App $('1-_ ' * 60)x!" '1') 'App' }).TotalSeconds -lt 1)

foreach ($One in @('3.0.24-beta2', '3.0.24'), @('v3.0.24', '3.0.24'), @('1.2.3 (build 456)', '1.2.3'), @('3, 0, 24, 0', '3.0.24.0'), @('1.2.3.4.5', '1.2.3.4'), @('2024', '')) { Check "Version in '$($One[0])' is '$($One[1])'" ("$(Get-Ver $One[0])" -eq $One[1]) }
foreach ($One in 'v3.0.24', '3.0.24-beta', '3', '1.2.3.4.5') { Check "Version '$One' is refused" (-not (Test-Version $One)) }
Check "Version '1.0.202612260130' with a long build stamp is allowed" (Test-Version '1.0.202612260130')
Check 'Release lines are suggested for runtimes only' ((Get-Branch 'Microsoft .NET Runtime' '8.0.12' 'x64') -eq '8.0 x64' -and (Get-Branch 'Python' '3.12.4' 'x64') -eq '3.12 x64' -and (Get-Branch 'Java(TM) SE Development Kit' '17.0.10' 'x64') -eq '17 x64' -and -not (Get-Branch '7-Zip' '24.08' 'x64'))
Check 'Remove older versions with no release line is stopped for .NET' ($(try { Assert-Setting @{ AppName = 'Microsoft .NET Runtime'; RemoveOld = 'Yes'; Branch = '' }; $false } catch { "$_" -match 'side by side' }))
Check 'Remove older versions with a release line is allowed for .NET' ($(try { Assert-Setting @{ AppName = 'Microsoft .NET Runtime'; RemoveOld = 'Yes'; Branch = '8.0 x64' }; $true } catch { $false }))
$StudioText = [IO.File]::ReadAllText((Join-Path $Template 'MERO-Deploy-Studio.ps1'))
Check 'The wrapping tool check ignores Microsoft named inside quotes' ($StudioText -match [regex]::Escape("(`$Sig.SignerCertificate.Subject -replace '`"[^`"]*`"') -notmatch"))
Check 'A quoted fake Microsoft name does not pass' (-not (('CN="Evil, O=Microsoft Corporation", O=Evil Ltd' -replace '"[^"]*"') -match '(^|,\s*)O=Microsoft Corporation(,|$)'))
foreach ($One in @('8.964', '8.9.6.4', $true), @('8.67', '8.6.7', $true), @('8.9', '8.9.0', $false), @('3.0.24', '3.0.24', $false), @('8.9.6.4', '8.964', $false), @('24.08', '24.8.0', $false), @('2.0', '3.0.1', $false), @('', '1.2.3', $false)) { Check "'$($One[0])' is '$($One[1])' with dots left out: $($One[2])" ([bool](Test-Squashed $One[0] $One[1]) -eq $One[2]) }
function New-FakeFile($Name, $Version) { [pscustomobject]@{ Extension = '.exe'; BaseName = $Name; FullName = "C:\$Name.exe"; VersionInfo = [pscustomobject]@{ ProductName = 'Some App'; ProductVersion = $Version; CompanyName = 'Vendor' } } }
foreach ($One in @('npp.8.9.6.4.Installer.x64', '8.964', '8.9.6.4'), @('npp.8.6.7.Installer', '8.67', '8.6.7'), @('vlc-3.0.24-win64', '3.0.24.0', '3.0.24'), @('Setup', '8.964', '8.964'), @('tool-9.9.9', '2.1.0', '2.1'), @('app-1.0', '1.0.202612260130', '1.0.202612260130')) { Check "$($One[0]) that says $($One[1]) is version $($One[2])" ((Get-InstallerInfo (New-FakeFile $One[0] $One[1])).Version -eq $One[2]) "$((Get-InstallerInfo (New-FakeFile $One[0] $One[1])).Version)" }
Check 'A new package opens on Edit script' ($StudioText -match [regex]::Escape("Open-Made (Show-NewPackage `$Path) 'Edit'") -and $StudioText -match [regex]::Escape("`$script:Stop = `$At"))
Check 'An email address is taken out of the vendor name' (('Don HO don.h@free.fr' -replace '\s*\S+@\S+') -eq 'Don HO' -and $StudioText -match [regex]::Escape("-replace '\s*\S+@\S+' -replace ',?"))
Check 'The script editor has the full .msi log tick box' ($StudioText -match "@\('FullMsiLog', 'Always write the full \.msi log")
Check 'The script template has FullMsiLog, off' ($AppText -match '(?m)^\$FullMsiLog\s*=\s*\$false')
. ([scriptblock]::Create($Shared['Protect-Arg']))
foreach ($One in @('plain', 'plain'), @('a"b', 'a\"b'), @('a\"b', 'a\\\"b'), @('C:\App\', 'C:\App\\')) { Check "Command line text $($One[0]) becomes $($One[1])" ((Protect-Arg $One[0]) -ceq $One[1]) }
# The list of common apps from winget
$List = @(Import-Csv (Join-Path $Template 'Winget apps.csv'))
Check 'The winget list has about 200 apps' ($List.Count -ge 190) $List.Count
$Off = @($List | Where-Object { -not $_.Pattern -or $_.Pattern -notlike '*.exe' -or $_.Pattern -like '`**' -or -not $_.InstallArgs -or ($_.WingetId -and $_.WingetId -notmatch '^[\w+-]+(\.[\w+-]+)+$') -or "$($_.InstallArgs)" -match '[\x00-\x1F;&|<>`$]|https?:' -or $_.AppName -match '[\x00-\x1F<>`$]' -or ($_.Everyone -and $_.InstallArgs -notlike "*$($_.Everyone)*") -or $_.Scope -notin '', 'user' })
Check 'Every line of it is sound' (-not $Off) ($Off.Pattern -join ', ')
Check 'No file name is in it twice' (@($List.Pattern | Group-Object | Where-Object { $_.Count -gt 1 }).Count -eq 0)
foreach ($One in @('python-3.13.1-amd64.exe', 'InstallAllUsers=1'), @('python-3.12.10.exe', 'InstallAllUsers=1'), @('pycharm-community-2025.2.6.exe', '/S'), @('Miniconda3-latest-Windows-x86_64.exe', '/InstallationType=AllUsers'), @('RStudio-2026.12.1-304.exe', '/allusers'), @('OneDriveSetup.exe', '/allusers')) { Check "$($One[0]) is in the list" ("$((Get-ListedApp $One[0]).InstallArgs)" -like "*$($One[1])*") (Get-ListedApp $One[0]).InstallArgs }
Check 'The closest file name wins' ((Get-ListedApp 'pycharm-community-2025.2.6.exe').WingetId -eq 'JetBrains.PyCharm.Community' -and (Get-ListedApp 'pycharm-2026.3.2.exe').WingetId -eq 'JetBrains.PyCharm')
Check 'An unknown installer is not in it' ($null -eq (Get-ListedApp 'contoso-1.0.exe') -and $null -eq (Get-ListedApp 'setup.exe'))
$Conda = Get-InstallerInfo (New-FakeFile 'Anaconda3-2026.07-1-Windows-x86_64' '')
Check 'Anaconda is filled in for everyone, with the folder last' ($Conda.Name -eq 'Anaconda3' -and $Conda.InstallArgs -match '^/InstallationType=AllUsers .*/S /D=C:\\ProgramData\\Anaconda3$' -and $Conda.Version -eq '2026.07') "$($Conda.Name) | $($Conda.Version) | $($Conda.InstallArgs)"
Check 'Known apps.csv wins over the winget list' ((Get-InstallerInfo (New-FakeFile 'winrar-x64-730' '7.30')).InstallArgs -eq '/S')
Check 'A gap in Known apps.csv is filled from the winget list' ((Get-InstallerInfo (New-FakeFile 'VSCodeSetup-x64-1.151.1' '1.151.1')).InstallArgs -match 'VERYSILENT')
foreach ($One in 'Anaconda3 2022.10 (Python 3.9.13 64-bit)', 'Anaconda3 2026.07-1 (Python 3.13.9 64-bit)') { Check "Matching: '$One' is 'Anaconda3'" (Test-AppName (Get-Entry $One '2022.10') 'Anaconda3') }
Check 'Matching: the full Anaconda name still works' (Test-AppName (Get-Entry 'Anaconda3 2022.10 (Python 3.9.13 64-bit)' '2022.10') 'Anaconda3 2022.10 (Python 3.9.13 64-bit)')
foreach ($One in @("QGIS 3.44.4 'Solothurn'", 'QGIS', '3.44.4'), @('MySQL Workbench 8.0 CE', 'MySQL Workbench', '8.0.47'), @('MongoDB 8.0.11 2008R2Plus SSL (64 bit)', 'MongoDB', '8.0.11')) { Check "Matching: '$($One[0])' is '$($One[1])'" (Test-AppName (Get-Entry $One[0] $One[2]) $One[1]) }
foreach ($One in @('MongoDB Compass', 'MongoDB'), @("QGIS 3.44.4 'Solothurn' Plugin Pack", 'QGIS'), @('MySQL Workbench 8.0 CE Tools', 'MySQL Workbench'), @("Contoso 2.0 'Nick'", 'Contoso')) { Check "Matching: '$($One[0])' is not '$($One[1])'" (-not (Test-AppName (Get-Entry $One[0] '8.0.11') $One[1])) }
Check 'Matching: the extra words are only allowed for Anaconda' (-not (Test-AppName (Get-Entry 'Contoso 2.0 (Python 3.9.13 64-bit)' '2.0') 'Contoso') -and -not (Test-AppName (Get-Entry 'Anaconda Navigator' '2.0') 'Anaconda'))


# Apps you tell Studio to remember
$MyFile = Join-Path $Lib 'My apps.csv'
function New-FakeSetup($Name, $Product, $Version) { [pscustomobject]@{ Extension = '.exe'; BaseName = $Name; FullName = "C:\$Name.exe"; VersionInfo = [pscustomobject]@{ ProductName = $Product; ProductVersion = $Version; CompanyName = 'Vendor' } } }
$Net2 = New-FakeSetup 'setup' 'Paxton Net2 6.7' '6.7'
Check 'Nothing is remembered to start with' ($null -eq (Get-MyApp $Net2) -and -not (Test-Path $MyFile))
Save-MyApp (New-MyApp $Net2 @{ AppName = 'Paxton Net2'; InstallArgs = '/install /quiet /norestart'; UninstallArgs = '/quiet'; CloseApps = 'net2', 'net2svc' } 'Paxton')
$Next = New-FakeSetup 'setup' 'Paxton Net2 6.8' '6.8'
$Got  = Get-InstallerInfo $Next
Check 'A remembered setup.exe is known by what is inside it, in its next version too' ($Got.Name -eq 'Paxton Net2' -and $Got.InstallArgs -eq '/install /quiet /norestart' -and $Got.UninstallArgs -eq '/quiet' -and $Got.CloseApps -eq 'net2,net2svc' -and $Got.Vendor -eq 'Paxton' -and $Got.Mine) ($Got | Out-String)
Check 'Another setup.exe is not taken for it' (-not (Get-InstallerInfo (New-FakeSetup 'setup' 'Other App' '6.8')).Mine -and -not (Get-InstallerInfo (New-FakeSetup 'setup' '' '')).Mine)
Save-MyApp (New-MyApp $Next @{ AppName = 'Paxton Net2'; InstallArgs = '/new'; UninstallArgs = ''; CloseApps = '' } 'Paxton')
Check 'Remembering it again replaces the line' (@(Import-Csv $MyFile).Count -eq 1 -and (Get-InstallerInfo $Next).InstallArgs -eq '/new')
Save-MyApp (New-MyApp (New-FakeSetup 'vlc-3.0.24-win64' '' '') @{ AppName = 'VLC media player'; InstallArgs = '/S /mine'; UninstallArgs = '/S'; CloseApps = 'vlc' } 'VideoLAN')
Check 'Yours win over the lists that come with Studio' ((Get-InstallerInfo (New-FakeSetup 'vlc-3.0.25-win64' '' '')).InstallArgs -eq '/S /mine' -and @(Import-Csv $MyFile).Count -eq 2)
Check 'A name that could be any app is refused' ($(try { $null = New-MyApp (New-FakeSetup 'setup_x64' '' '') @{ AppName = 'A' } ''; $false } catch { "$_" -match 'could be any app' }))
Save-MyApp (New-MyApp (New-FakeSetup 'Con[1] toso' '' '') @{ AppName = 'Con'; InstallArgs = '/c "x"' } 'V')
Check 'Odd letters in a name are kept safe' ((Get-MyApp (New-FakeSetup 'Con[1] toso' '' '')).InstallArgs -eq '/c "x"' -and -not (Get-MyApp (New-FakeSetup 'Con1 toso' '' '')))
[IO.File]::Delete($MyFile)

# What a removal package needs, from an app on this PC
function New-Arp($Name, $Ver, $Line, $Quiet, $Icon, $Msi = 0) { [pscustomobject]@{ DisplayName = $Name; DisplayVersion = $Ver; UninstallString = $Line; QuietUninstallString = $Quiet; DisplayIcon = $Icon; WindowsInstaller = $Msi; PSPath = 'x' } }
$Got = Get-RemovalGuess (New-Arp 'Wireshark 4.6.4 x64' '4.6.4' '"C:\Program Files\Wireshark\uninstall-wireshark.exe"' '"C:\Program Files\Wireshark\uninstall-wireshark.exe" /S' 'C:\Program Files\Wireshark\Wireshark.exe')
Check 'Picking an app gives its name without the version, and what to close' ($Got.AppName -eq 'Wireshark' -and $Got.CloseApps -eq 'Wireshark' -and $Got.UninstallArgs -eq '') ($Got | Out-String)
$Got = Get-RemovalGuess (New-Arp 'GIMP 3.2.4' '3.2.4' '"C:\Program Files\GIMP 3\uninst\unins000.exe"' '' '"C:\Program Files\GIMP 3\bin\gimp-3.exe",0')
Check 'The switch is worked out from the uninstaller' ($Got.UninstallArgs -eq '/VERYSILENT /NORESTART' -and $Got.CloseApps -eq 'gimp-3') ($Got | Out-String)
Check 'A bundle in the package cache gets the quiet switch' ((Get-RemovalGuess (New-Arp 'FSLogix Apps' '2.9' '"C:\ProgramData\Package Cache\{1}\FSLogixAppsSetup.exe"  /uninstall' '' '')).UninstallArgs -eq '/quiet /norestart')
$Got = Get-RemovalGuess (New-Arp 'Azul Zulu JDK 25.34.17 (25.0.3), 64-bit' '25.34.17' 'MsiExec.exe /X{1}' '' '' 1)
Check 'Java keeps to its release line, and an .msi needs no switch' ($Got.AppName -eq 'Azul Zulu JDK' -and $Got.Branch -eq '25 x64' -and $Got.UninstallArgs -eq '') ($Got | Out-String)
$Got = Get-RemovalGuess (New-Arp 'Contoso 2.0 (Studio Edition)' '2.0' 'x.exe' '' 'C:\WINDOWS\Installer\{1}\setup.exe')
Check 'A name with other words in it is used whole, and an installer is not a process to close' ($Got.AppName -eq 'Contoso 2.0 (Studio Edition)' -and $Got.CloseApps -eq '') ($Got | Out-String)

# Looking a switch up opens the browser. Studio fetches nothing
Check 'The page for a known app is its winget folder' ((Get-SwitchPage 'Python.Python.3.13' 'Python') -eq 'https://github.com/microsoft/winget-pkgs/tree/master/manifests/p/Python/Python/3/13')
Check 'Any other app gets a search, with its name made safe' ((Get-SwitchPage '' 'A & B "x"') -match '^https://www\.bing\.com/search\?q=A%20%26%20B%20%22x%22%20silent' -and (Get-SwitchPage 'x/../../y' 'App') -match '^https://www\.bing')
Check 'Power Automate has its uninstall switch too' ((Get-InstallerInfo (New-FakeFile 'Setup.Microsoft.PowerAutomate' '2.75')).UninstallArgs -eq '-Silent')
${function:Real-Kind} = ${function:Get-InstallerKind}; ${function:Real-Info2} = ${function:Get-InstallerInfo}
function Get-Item { [pscustomobject]@{ Name = 'x' } }
function Get-InstallerKind { @{ Name = 'NSIS'; Use = '/S' } }
function Get-InstallerInfo { @{ InstallArgs = ''; WingetId = 'WiresharkFoundation.Wireshark' } }
$Note = Get-SwitchNote 'C:\x.exe'
Check 'Look up says the switch and why' ($Note.Use -eq '/S' -and $Note.Why -match 'made with NSIS' -and $Note.Id -eq 'WiresharkFoundation.Wireshark')
function Get-InstallerInfo { @{ InstallArgs = '/q'; WingetId = ''; Mine = $true } }
Check 'Look up puts your own first' ((Get-SwitchNote 'C:\x.exe').Use -eq '/q' -and (Get-SwitchNote 'C:\x.exe').Why -match 'remember')
Remove-Item function:Get-Item
${function:Get-InstallerKind} = ${function:Real-Kind}; ${function:Get-InstallerInfo} = ${function:Real-Info2}
Check 'Studio does not run winget, or read web pages\' ($StudioText -notmatch 'winget\.exe|raw\.githubusercontent')
Check 'A curly apostrophe is quoted safely' ((& ([scriptblock]::Create((Quote $Curly)))) -eq $Curly)
$Trap = "X$([char]0x2019);throw 'ran';$([char]0x2019) #> throw 'ran' <#"
Check 'A comment marker cannot be hidden inside another' ((Plain 'x ##>> <<## #<#> y') -notmatch '#>|<#' -and (Set-Developer "<#`r`n    Author:         A`r`n#>" 'x ##>> throw 1 <<##') -match '(?s)^<#.*Developer:.*\r\n#>$' -and ((Set-Developer "<#`r`n    Author:         A`r`n#>" 'x ##>> y') -split '#>').Count -eq 2)
Check 'A long run of spaces cannot hold up matching' ((Measure-Command { Test-AppName (Get-Entry "App$(' ' * 200000)" '1') 'App' }).TotalSeconds -lt 1)
Check 'Text in an app name cannot run as code' ((& ([scriptblock]::Create((Quote $Trap)))) -eq $Trap -and (Plain $Trap) -notmatch '#>|<#')

# Who can change a program that runs as System. Each folder has an owner and one rule
$Users = 'S-1-5-32-545'; $Me = 'S-1-5-21-1-2-3-1001'; $System = 'S-1-5-18'
function Test-Case($Map, $Path = 'C:\Vendor\App\unins.exe', [switch]$Above, $Link, $Arguments, $Also) {
    function Get-Item { param($LiteralPath, [switch]$Force, $ErrorAction) [pscustomobject]@{ Attributes = $(if ("$LiteralPath".Replace('/', '\') -eq $Link) { 'Directory, ReparsePoint' } else { 'Directory' }) } }
    function Get-Acl { param($LiteralPath, $ErrorAction)
        $At = "$LiteralPath".Replace('/', '\')
        if ($Map[$At] -eq 'unreadable') { throw 'no access' }
        $One = if ($Map[$At]) { $Map[$At] } else { @($System, $Users, 0x1200A9) }    # owner, who, rights
        New-Rights @($One[1], $One[2], $(if ($One[3]) { $One[3] } else { 'None' })) $One[0]
    }
    . ([scriptblock]::Create($Shared['Test-Open']))
    Test-Open $Path $Arguments -Above:$Above -Also $Also
}
Check 'Uninstaller: a normal Program Files app is fine' (-not (Test-Case @{}))
Check 'Uninstaller: refused if users can write to it' (Test-Case @{ 'C:\Vendor\App\unins.exe' = @($System, $Users, 0x1301BF) })
Check 'Uninstaller: refused if one named user can write to it' (Test-Case @{ 'C:\Vendor\App\unins.exe' = @($System, $Me, 0x1F01FF) })
Check 'Uninstaller: refused if a user owns the folder' (Test-Case @{ 'C:\Vendor\App' = @($Me, $System, 0x1F01FF) })
Check 'Uninstaller: refused if users can add a file beside it' (Test-Case @{ 'C:\Vendor\App' = @($System, $Users, 0x2) })
Check 'Uninstaller: refused if users can swap a folder higher up' (Test-Case @{ 'C:\Vendor' = @($System, $Users, 0x10000) })
Check 'Uninstaller: users adding other folders to C:\ is fine' (-not (Test-Case @{ 'C:' = @($System, 'S-1-5-11', 0x4); 'C:\' = @($System, 'S-1-5-11', 0x4) }))
Check 'Uninstaller: a rule that is only for new files is fine' (-not (Test-Case @{ 'C:\Vendor\App' = @($System, 'S-1-3-0', 0x1F01FF, 'InheritOnly') }))
Check 'Uninstaller: refused if the permissions cannot be read' (Test-Case @{ 'C:\Vendor\App' = 'unreadable' })
Check 'Uninstaller: refused if it goes through a link' (Test-Case @{} -Link 'C:\Vendor')
Check 'Uninstaller: a script in a safe folder is fine' (-not (Test-Case @{} 'cmd.exe' -Arguments '/c "C:\Vendor\App\un.bat" /q'))
Check 'Uninstaller: a script that users can change is refused' (Test-Case @{ 'C:\Vendor\App' = @($System, $Users, 0x1301BF) } 'C:\Windows\System32\rundll32.exe' -Arguments 'C:\Vendor\App\un.dll,Remove')
foreach ($One in 'cmd.exe', 'C:\Windows\System32\rundll32.exe', 'C:\Windows\System32\wscript.exe', 'C:\Vendor\..\x.exe') { Check "Uninstaller: $One is refused" (Test-Case @{} $One) }
Check 'Uninstaller: one more person can be trusted, for Studio itself' ((Test-Case @{ 'C:\Vendor\App' = @($Me, $Me, 0x1F01FF) }) -and -not (Test-Case @{ 'C:\Vendor\App' = @($Me, $Me, 0x1F01FF) } -Also $Me) -and (Test-Case @{ 'C:\Vendor\App' = @($Me, $Users, 0x1301BF) } -Also $Me))
$Bad2 = @{ 'C:\Users\Bob' = @($Me, $Me, 0x1F01FF) }
foreach ($One in @('C:\Vendor\App\node.exe', '"C:\Users\Bob\un.js"'), @('C:\Vendor\App\python3.12.exe', '"C:\Users\Bob\un.py" /S'), @('C:\Vendor\App\new-launcher.exe', '"C:\Users\Bob\un.ps1"'), @('C:\Vendor\App\new-launcher.exe', 'C:/Users/Bob/un.dll,Go'), @('C:\Vendor\App\new-launcher.exe', '\\server\share\un.bat'),
                 @('C:\Vendor\App\new-launcher.exe', 'un.vbs /S'), @('C:\Vendor\App\new-launcher.exe', '%TEMP%\un.cmd'), @('cmd.exe', '/c "C:\Vendor\App\un.bat" & "C:\Users\Bob\x"'), @('cmd.exe', "/c C:\Vendor\App\un.bat 'C:\Users\Bob\un.bat'"), @('cmd.exe', '/c "C:\Vendor\App\un.bat" %TEMP%\x'), @('powershell.exe', '-EncodedCommand SQBFAFgA')) {
    Check "Uninstaller: refused, $(Split-Path $One[0].Replace('\', '/') -Leaf) $($One[1])" (Test-Case $Bad2 $One[0] -Arguments $One[1])
}
foreach ($One in @('C:\Vendor\App\unins000.exe', '/VERYSILENT /NORESTART'), @('C:\Vendor\App\un.exe', '/S _?=C:\Vendor\App'), @('C:\Vendor\App\un.exe', '/S /LOG="C:\Users\Bob\un.log"'), @('C:\Vendor\App\setup.exe', '-runfromtemp -l0x0409 -removeonly'), @('C:\Vendor\App\node.exe', '"C:\Vendor\App\un.js"'), @('C:\Vendor\App\Update.exe', '--uninstall -s'), @('C:\Vendor\App\setup.exe', '--site=https://www.contoso.com --quiet')) {
    Check "Uninstaller: allowed, $($One[1])" (-not (Test-Case $Bad2 $One[0] -Arguments $One[1]))
}
Check 'Remove-Folder: only the folders above count' (-not (Test-Case @{ 'C:\Vendor\App' = @($Me, $Me, 0x1F01FF) } 'C:\Vendor\App' -Above) -and (Test-Case @{ 'C:\Vendor' = @($Me, $Me, 0x1F01FF) } 'C:\Vendor\App' -Above))

# Deleting and copying folders, with real folders and links
$Yard = Join-Path $Temp 'Yard'
foreach ($One in 'Data/App/Sub', 'Target/App') { $null = New-Item (Join-Path $Yard $One) -ItemType Directory -Force; [IO.File]::WriteAllText((Join-Path (Join-Path $Yard $One) 'keep.txt'), 'x') }
$Kind   = if ($env:OS -eq 'Windows_NT') { 'Junction' } else { 'SymbolicLink' }
$Linked = try { foreach ($One in 'Data/App/Link', 'Data/Trap', 'Data/Way') { $null = New-Item (Join-Path $Yard $One) -ItemType $Kind -Value (Join-Path $Yard 'Target') -ErrorAction Stop }; $true } catch { $false }
$Keep = Join-Path $Yard 'Target/App/keep.txt'
$Deep = [IO.Path]::Combine((Join-Path $Yard 'Data/App/Sub').Replace('/', [IO.Path]::DirectorySeparatorChar), ('a' * 150), ('b' * 150))    # longer than the 260 characters Windows allows by default
if ($env:OS -eq 'Windows_NT') { $Deep = "\\?\$Deep" }
[void][IO.Directory]::CreateDirectory($Deep); [IO.File]::WriteAllText([IO.Path]::Combine($Deep, 'deep.txt'), 'x')
[IO.File]::SetAttributes((Join-Path $Yard 'Data/App/Sub/keep.txt'), 'ReadOnly')
& {
    $Private = Join-Path $Temp 'Private'
    function icacls { }
    . ([scriptblock]::Create("$($Shared['Test-Link'])`n$($Shared['Set-Pin'])`n$($Shared['Clear-Folder'])`n$($Shared['Remove-Folder'])`n$($Shared['Copy-ToFolder'])"))
    function Test-Open { $script:Deny }
    $script:Deny = $false
    Remove-Folder (Join-Path $Yard 'Data/App')
    $Left = @(Get-ChildItem $Private -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object { $At = $_.FullName; $Why = try { if ($_.PSIsContainer) { [IO.Directory]::Delete($At) } else { [IO.File]::Delete($At) }; 'could be deleted a moment later' } catch { "$($_.Exception.InnerException.Message)" }; "$At [$($_.Attributes)] $Why" })
    Check 'A folder is moved away and deleted, and links in it are not followed' ($Linked -and -not (Test-Path (Join-Path $Yard 'Data/App')) -and -not $Left -and -not (Get-ChildItem $Private) -and (Test-Path $Keep)) ($Left -join ' | ')
    Remove-Folder (Join-Path $Yard 'Data/Trap')
    Check 'If the folder itself is a link, only the link goes' (-not (Test-Path (Join-Path $Yard 'Data/Trap')) -and (Test-Path $Keep))
    $script:Deny = $true
    Remove-Folder (Join-Path $Yard 'Target/App')
    Check 'Nothing is deleted if users can change a folder above' (Test-Path $Keep)
    $script:Deny = $false
    $null = New-Item (Join-Path $Yard 'Data/Stay') -ItemType Directory
    & { function Clear-Folder { }; Check 'The log does not say Removed when something is left' ("$(Remove-Folder (Join-Path $Yard 'Data/Stay') 6>&1)" -match 'could not be deleted') }
    if ($env:OS -ne 'Windows_NT') {    # the worst case: a user swaps each folder for a link in the moment just before it is held, and tries again just after
        $null = New-Item (Join-Path $Yard 'Race/App/One/Two'), (Join-Path $Yard 'Race/App/Empty') -ItemType Directory -Force
        [IO.File]::WriteAllText((Join-Path $Yard 'Race/App/One/a.txt'), 'x')
        $script:Before = $script:After = 0
        ${function:Hold} = $Shared['Set-Pin'] -replace '^function Set-Pin\(\$Folder\) \{', 'param($Folder)' -replace '\}\s*$'
        function Swap($At) { try { [IO.Directory]::Delete($At); $null = New-Item $At -ItemType SymbolicLink -Value (Join-Path $Yard 'Target') -ErrorAction Stop; $true } catch { $false } }    # like Windows, only works on an empty folder
        function Set-Pin($At) { if ($At -match 'Empty|Two' -and (Swap $At)) { $script:Before++ }; $Pin = Hold $At; if ($At -match 'App|One' -and -not ([IO.File]::GetAttributes($At) -band 1024) -and (Swap $At)) { $script:After++ }; $Pin }
        Clear-Folder (Join-Path $Yard 'Race/App')
        Check 'A folder swapped for a link while it is being deleted is not followed' ($script:Before -eq 2 -and (Test-Path $Keep) -and -not (Test-Path (Join-Path $Yard 'Race/App')))
        Check 'Once a folder is held it cannot be swapped' ($script:After -eq 0)
    }
    [IO.File]::WriteAllText((Join-Path $Yard 'new.txt'), 'x')
    Copy-ToFolder (Join-Path $Yard 'new.txt') (Join-Path $Yard 'Data/Way/App')
    Copy-ToFolder (Join-Path $Yard 'new.txt') (Join-Path $Yard 'Data/Fine')
    Check 'A copy does not go through a link' ($Linked -and -not (Test-Path (Join-Path $Yard 'Target/App/new.txt')) -and (Test-Path (Join-Path $Yard 'Data/Fine/new.txt')) -and -not (Get-ChildItem $Yard -Recurse -Filter 'MERO-*.tmp'))
}

function Test-Step($Name, $Text) { try { [bool](New-Step ($Jobs | Where-Object { $_.Name -eq $Name }) @{ Text = $Text }) } catch { $false } }
$Folder = $Temp
[IO.File]::WriteAllText((Join-Path $Temp 'MERO-Deploy-Step.ps1'), 'function Remove-Folder')
$null = New-Item (Join-Path $Temp 'Files') -ItemType Directory -Force
$Odd  = Join-Path (Join-Path $Temp 'Files') "a$([char]0x201D);throw 'ran';#`$x.ini"
[IO.File]::WriteAllText($Odd, 'x')
$Line = New-Step ($Jobs | Where-Object { $_.Name -eq 'Copy a config or licence file' }) @{ To = 'C:\App' } $Odd
& { function Copy-ToFolder($From) { $script:Got = $From }; . ([scriptblock]::Create($Line)) }
Check 'A picked file name cannot run as code' ("$script:Got" -like "*Files\a$([char]0x201D);throw 'ran';#`$x.ini")
foreach ($One in 'C:\ProgramData\App', 'C:\Program Files\Vendor\App', 'C:\Program Files\Common Files\Vendor') { Check "Delete step allows $One" (Test-Step 'Delete a leftover folder' $One) }
foreach ($One in 'C:\Windows\System32', 'C:\Windows/System32\x', 'C:\ProgramData\Microsoft\Windows', 'C:\Program Files\WindowsApps', 'C:\Program Files\Windows Defender', 'C:\ProgramData\App/../../Windows', 'C:\Users\Public\Documents', 'C:\PROGRA~1\App', 'C:\Windows.\x', 'C:\Program Files\Common Files\microsoft shared') { Check "Delete step refuses $One" (-not (Test-Step 'Delete a leftover folder' $One)) }
foreach ($One in 'AppData\Local\App', 'AppData\Local\Microsoft\Teams') { Check "Profile step allows $One" (Test-Step 'Delete a folder from every user profile' $One) }
foreach ($One in 'AppData\Local\App/../../..', 'AppData\Roaming\Microsoft\Outlook', 'AppData\Roaming\Microsoft\Signatures', 'AppData\Local\Microsoft', 'Documents') { Check "Profile step refuses $One" (-not (Test-Step 'Delete a folder from every user profile' $One)) }

# The scripts it writes, run against made-up entries
function Test-Made($Text, $Apps) {    # what a generated script writes, and its exit code
    $File = Join-Path $Temp 'Made.ps1'
    [IO.File]::WriteAllText($File, $Text, (New-Object Text.UTF8Encoding $true))
    $global:Listed = $Apps
    function Get-ItemProperty { $global:Listed }    # in here, so it is the one the script finds however the tests were started
    $Said = & $File; "$Said|$LASTEXITCODE"
}
function New-Row($Name, $Version, $Dir) { [pscustomobject]@{ DisplayName = $Name; DisplayVersion = $Version; InstallLocation = $Dir; UninstallString = 'MsiExec.exe /X{11111111-1111-1111-1111-111111111111}'; DisplayIcon = ''; PSPath = $Temp } }
$Text = Get-DetectText 'Microsoft .NET Runtime' '8.0.12' '8.0 x64'
Check 'Detection finds the version' ((Test-Made $Text @(New-Row 'Microsoft .NET Runtime - 8.0.12 (x64)' '8.0.12.34404')) -eq 'confirmed|0')
Check 'Detection is not fooled by another release line' ((Test-Made $Text @(New-Row 'Microsoft .NET Runtime - 9.0.1 (x64)' '9.0.1.3')) -eq '|1')
Check 'Detection treats 3.0 and 3.0.0.0 as the same' ((Test-Made (Get-DetectText 'Contoso' '3.0.0.0' '') @(New-Row 'Contoso' '3.0')) -eq 'confirmed|0')
Check 'Detection works with a curly apostrophe' ((Test-Made (Get-DetectText $Curly '1.0' '') @(New-Row $Curly '1.0')) -eq 'confirmed|0')
$Text = Get-DetectText "Foo @@VERSION@@ @@APP@@');throw 'ran" '1.0' ''
Check 'A placeholder in an app name is only text' ((Test-Made $Text @()) -eq '|1' -and $Text -match '@@VERSION@@')
Check 'Removal detection ignores other apps' ((Test-Made (Get-DetectText 'Contoso' '' '' -Gone) @(New-Row 'Contoso Reader' '1.0')) -eq 'confirmed|0')

$Set = @{ AppName = 'Mozilla Firefox'; Version = '140.0'; Branch = ''; UninstallArgs = '/S'; CloseApps = 'firefox'; NeedNew = 'Yes'; ReportOnly = 'Yes'; Developer = '' }
$Dir = New-OldRemoval $Set (Join-Path $Temp 'Old')
$Find = [IO.File]::ReadAllText((Join-Path $Dir 'Detect.ps1'))
Check 'Remediation leaves Firefox ESR alone' ((Test-Made $Find @((New-Row 'Mozilla Firefox ESR (x64 en-US)' '128.5' 'C:\ESR'), (New-Row 'Mozilla Firefox (x64 en-US)' '140.0' 'C:\FF'))) -like 'No Mozilla*|0')
Check 'Remediation finds a real old version' ((Test-Made $Find @((New-Row 'Mozilla Firefox (x64 en-US)' '120.0' 'C:\Old'), (New-Row 'Mozilla Firefox (x64 en-US)' '140.0' 'C:\FF'))) -like 'Found*|1')
Check 'Remediation leaves it alone if they share a folder' ((Test-Made $Find @((New-Row 'Mozilla Firefox' '120.0' 'C:\FF'), (New-Row 'Mozilla Firefox' '140.0' 'C:\FF'))) -like 'Left alone*|0')
Check 'Remediation leaves it alone if the folder is not known' ((Test-Made $Find @((New-Row 'Mozilla Firefox' '120.0' ''), (New-Row 'Mozilla Firefox' '140.0' 'C:\FF'))) -like 'Left alone*|0')
Check 'Remediation only reports to start with' ((Test-Made ([IO.File]::ReadAllText((Join-Path $Dir 'Remediate.ps1'))) @((New-Row 'Mozilla Firefox' '120.0' 'C:\Old'), (New-Row 'Mozilla Firefox' '140.0' 'C:\FF'))) -like 'REPORT ONLY*|0')

# A whole package, made and checked
function Get-MsiFacts { @{ Cabs = @() } }
function Get-InstallerKind { @{ Name = 'NSIS'; Use = '/S'; Match = '(?-i)(^|\s)/S(\s|$)' } }
$Tampered = ''
function Get-AuthenticodeSignature { param($LiteralPath) if ($Tampered -and "$LiteralPath" -like "*$Tampered") { return [pscustomobject]@{ Status = 'HashMismatch' } }; [pscustomobject]@{ Status = 'Valid'; SignerCertificate = [pscustomobject]@{ Subject = 'CN=Contoso, O=Contoso' } } }
function Unblock-File { }
function Get-ItemProperty { }
$Exe = Join-Path $Temp 'contoso[1].exe'
[IO.File]::WriteAllText($Exe, 'x')
$Set = @{ Vendor = 'Contoso'; AppName = "Contoso $Curly"; Version = '3.0.24'; Branch = ''; Arch = 'x64'; InstallArgs = '/S LICENSEKEY=ABC-123'; UninstallArgs = '/S'; CloseApps = 'contoso.exe, other'; RemoveOld = 'Yes'; Transform = ''; Developer = 'Test' }
$Made   = New-Package $Exe $Set $Temp
$Folder = (Get-Item -LiteralPath $Made).FullName
$Script = Get-ChildItem -LiteralPath $Folder -Filter 'MERO-Deploy-*.ps1'
$Was    = Read-Script $Script.FullName
Check 'New package keeps the settings' ($Was.AppName -eq $Set.AppName -and $Was.Version -eq '3.0.24' -and $Was.CloseApps[1] -eq 'other' -and $Was.RemoveOld)
try { Add-Type -AssemblyName System.Drawing } catch { }
function Get-Check { $Rows.Clear(); $Intune.Clear(); Test-Script $Script; , @($Rows | Where-Object { $env:OS -eq 'Windows_NT' -or $_.Text -notlike '*is not a picture*' }) }    # only Windows can open the logo
$Found = Get-Check
if ($Found.State -contains 'FAIL') { $Found | Where-Object { $_.State -eq 'FAIL' } | ForEach-Object { Write-Host "      $($_.Text)" } }
Check 'A new package passes its own check' ($Found.State -notcontains 'FAIL' -and $Found.Text -contains 'Detect.ps1 matches the script')
Check 'The check warns about a key, and hides it' ("$($Found.Text)" -match 'password or licence key' -and "$($Found.Text)" -notmatch 'ABC-123')
${function:Real-Info} = ${function:Get-InstallerInfo}
function Get-InstallerInfo($File) { $Info = Real-Info $File; $Info.Version = $Info.Named = '3.0.2.4'; $Info.Squashed = '3.0.24'; $Info }
$Lost = Get-Check | ForEach-Object { $_ }
Check 'A version with its dots left out fails the check, and says what to set' ("$(($Lost | Where-Object { $_.State -eq 'FAIL' }).Text)" -match 'version 3\.0\.2\.4 with dots left out' -and "$($Lost.Fix)" -match "Set .Version to '3\.0\.2\.4'")
Check 'It says that the file name and the installer differ' ("$($Lost.Text)" -match 'calls itself 3\.0\.24, but its file name says 3\.0\.2\.4')
${function:Get-InstallerInfo} = ${function:Real-Info}
$Extra = Join-Path (Join-Path $Folder 'Files') 'prereq.exe'
[IO.File]::WriteAllText($Extra, 'x'); $Tampered = 'prereq.exe'
Check 'A prerequisite that was changed after signing fails' ("$((Get-Check | ForEach-Object { $_ } | Where-Object { $_.State -eq 'FAIL' }).Text)" -match 'prereq.exe has been changed')
[IO.File]::Delete($Extra); $Tampered = ''
$null = New-Item (Join-Path $Folder 'Files/Deep') -ItemType Directory
$Extra = Join-Path $Folder 'Files/Deep/lib.dll'; [IO.File]::WriteAllText($Extra, 'x'); $Tampered = 'lib.dll'
Check 'A file in a folder inside Files is checked too' ("$((Get-Check | ForEach-Object { $_ } | Where-Object { $_.State -eq 'FAIL' }).Text)" -match 'lib.dll has been changed')
Remove-Item (Join-Path $Folder 'Files/Deep') -Recurse; $Tampered = ''
$Ini = Join-Path $Temp 'settings.ini'; [IO.File]::WriteAllText($Ini, 'good')
$null = New-Step ($Jobs | Where-Object { $_.Name -eq 'Copy a config or licence file' }) @{ To = 'C:\App' } $Ini
Check 'A file added as a step is remembered' ((Read-Hash (Split-Path $Folder)).Count -eq 1 -and (Get-Check).State -notcontains 'FAIL')
[IO.File]::WriteAllText((Join-Path $Folder 'Files/settings.ini'), 'evil')
Check 'An unsigned file changed later fails' ("$((Get-Check | ForEach-Object { $_ } | Where-Object { $_.State -eq 'FAIL' }).Text)" -match 'settings.ini is not the file that was added')
$Next = Update-Package $Exe @{ Vendor = 'Contoso'; AppName = $Set.AppName; Version = '3.0.26'; Arch = 'x64'; InstallArgs = '/S'; UninstallArgs = '/S'; CloseApps = 'x' }
Check 'An update does not hide that change' ((Read-Hash (Split-Path $Next))['settings.ini'] -eq (Get-FileHash $Ini).Hash)
[IO.File]::Delete((Join-Path $Folder 'Files/settings.ini'))
[IO.File]::WriteAllText((Join-Path (Join-Path $Folder 'Files') 'contoso[1].exe'), 'swapped')
Check 'A swapped installer fails' ("$((Get-Check | ForEach-Object { $_ } | Where-Object { $_.State -eq 'FAIL' }).Text)" -match 'not the one this package was made with')
[IO.File]::WriteAllText((Join-Path (Join-Path $Folder 'Files') 'contoso[1].exe'), 'x')
$Now = [IO.File]::ReadAllText($Script.FullName)
[IO.File]::WriteAllText($Script.FullName, ($Now -replace 'Version:        \d+\.\d+', 'Version:        3.4').Replace('function Test-Open', 'function Test-Opened'))
Check 'An older script without the safety fixes fails' ("$((Get-Check | ForEach-Object { $_ } | Where-Object { $_.State -eq 'FAIL' }).Text)" -match 'older script')
foreach ($Made in '4.3', '4.4') {    # the real scripts that Studio 6.9 to 7.6 made, with this package's settings
    $Past = [IO.File]::ReadAllText((Join-Path $PSScriptRoot "Old/script-$Made.txt"))
    [IO.File]::WriteAllText($Script.FullName, $Past, (New-Object Text.UTF8Encoding $true))
    $Keep = Read-Script (New-Item (Join-Path $Temp 'now.ps1') -ItemType File -Value $Now -Force).FullName
    Write-Script $Script.FullName @{ AppName = Quote $Keep.AppName; Version = Quote $Keep.Version; Branch = Quote $Keep.Branch; Installer = Quote $Keep.Installer; InstallArgs = Quote $Keep.InstallArgs; UninstallArgs = Quote $Keep.UninstallArgs }
    $Past = [IO.File]::ReadAllText($Script.FullName)
    $Said = Get-Check | ForEach-Object { $_ }
    Check "A package made with script $Made is still good" ($Said.State -notcontains 'FAIL' -and "$($Said.Text)" -match 'still safe to use') "$(($Said | Where-Object { $_.State -eq 'FAIL' }).Text)"
}
[IO.File]::WriteAllText($Script.FullName, $Past.Replace('$Full.Length -gt 300', '$Full.Length -gt 900'), (New-Object Text.UTF8Encoding $true))
Check 'One changed by hand is not waved through' ("$((Get-Check | ForEach-Object { $_ } | Where-Object { $_.State -eq 'FAIL' }).Text)" -match 'older script')
[IO.File]::WriteAllText($Script.FullName, $Now, (New-Object Text.UTF8Encoding $true))
${function:Real-Listed} = ${function:Get-ListedApp}
function Get-ListedApp { [pscustomobject]@{ Pattern = 'contoso*.exe'; InstallArgs = '/S /allusers ACCEPT_EULA=1'; Everyone = '/allusers'; Scope = ''; WingetId = 'A.B' } }
Check 'A switch that leaves out all users is a warning' ("$((Get-Check | ForEach-Object { $_ } | Where-Object { $_.State -eq 'WARN' }).Text)" -match 'just for one person or for everyone')
Write-Script $Script.FullName @{ InstallArgs = "'/S /allusers ACCEPT_EULA=1'" }
$Said = Get-Check | ForEach-Object { $_ } | Where-Object { $_.State -eq 'WARN' }
Check 'A switch from winget is marked to be tested first' ("$($Said.Text)" -match "from Microsoft's winget catalogue" -and "$($Said.Fix)" -match 'accepts the licence' -and "$($Said.Text)" -notmatch 'just for one person') "$($Said.Text)"
function Get-ListedApp { [pscustomobject]@{ Pattern = 'contoso*.exe'; InstallArgs = '/S'; Everyone = ''; Scope = 'user'; WingetId = 'A.B' } }
Check 'An installer for one user only is a warning' ("$((Get-Check | ForEach-Object { $_ } | Where-Object { $_.State -eq 'WARN' }).Text)" -match 'only installs for one user')
${function:Get-ListedApp} = ${function:Real-Listed}
${function:Real-Test} = ${function:Get-ItemProperty}
function Get-ItemProperty($Path) { if ("$Path" -match 'HKLM.*Uninstall') { Get-Entry "$($Set.AppName) Studio Edition" '1.0' } }
Check 'A similar name on this PC is a warning' ("$((Get-Check | ForEach-Object { $_ } | Where-Object { $_.State -eq 'WARN' }).Text)" -match 'not matched, because the name has other words')
if (${function:Real-Test}) { ${function:Get-ItemProperty} = ${function:Real-Test} } else { Remove-Item function:Get-ItemProperty }
[IO.File]::WriteAllText($Script.FullName, $Now, (New-Object Text.UTF8Encoding $true))
Write-Script $Script.FullName @{ Version = "'3.0.25'" }
Check 'The check notices when Detect.ps1 is out of step' ("$((Get-Check | ForEach-Object { $_ } | Where-Object { $_.State -eq 'FAIL' }).Text)" -match 'Detect.ps1 does not match the script')
Update-Detection $Set.AppName '3.0.25' ''
Check 'Saving puts Detect.ps1 back in step' ((Get-Check).State -notcontains 'FAIL')
$Kept = [IO.File]::ReadAllText($Script.FullName)
Write-Script $Script.FullName @{ GoBack = '$true' }
$Said = Get-Check | ForEach-Object { $_ }
Check 'Go back is a warning, and Detect.ps1 has to change with it' ("$(($Said | Where-Object { $_.State -eq 'WARN' }).Text)" -match 'Goes back to 3\.0\.25' -and "$(($Said | Where-Object { $_.State -eq 'FAIL' }).Text)" -match 'Detect.ps1 does not match')
Update-Detection $Set.AppName '3.0.25' '' $true
Check 'Saving with Go back ticked puts Detect.ps1 in step' ((Get-Check).State -notcontains 'FAIL') "$((Get-Check | ForEach-Object { $_ } | Where-Object { $_.State -eq 'FAIL' }).Text)"
Update-Detection $Set.AppName '3.0.25' ''
[IO.File]::WriteAllText($Script.FullName, $Kept, (New-Object Text.UTF8Encoding $true))
foreach ($One in @(@('2.0'), $true), @(@('3.0'), $false), @(@('1.0', '2.0'), $true), @(@('2.0', '3.0'), $false), @(@('2.0.0'), $true), @(@(), $false)) {
    $global:Row1 = @($One[0] | ForEach-Object { Get-Entry 'Contoso' $_ })
    $Said = & ([scriptblock]::Create("function Get-ItemProperty { `$global:Row1 }`n" + ((Get-DetectText 'Contoso' '2.0' '' -Exact $true) -replace 'exit \d')))
    Check "Exact detection with '$($One[0])' installed is $($One[1])" ([bool]("$Said" -eq 'confirmed') -eq $One[1]) "$Said"
}
Check 'Going back on Java with no release line is refused' ($(try { Assert-Setting @{ AppName = 'Azul Zulu JDK'; GoBack = 'Yes'; Branch = '' }; $false } catch { "$_" -match 'every newer one' }))
Write-Script $Script.FullName @{ Branch = "'3.0'" }
Update-Detection $Set.AppName '3.0.25' '3.0'
Write-Script $Script.FullName @{ Branch = "''" }
Check 'The check notices a release line left behind in Detect.ps1' ((Get-Check).State -contains 'FAIL')
[IO.File]::WriteAllText($Script.FullName, $Kept, (New-Object Text.UTF8Encoding $true))
Update-Detection $Set.AppName '3.0.25' ''
Check 'A package with no edits by hand loses nothing in an update' ((Get-RawEdit ([IO.File]::ReadAllText($Script.FullName))).Count -eq 0)
foreach ($One in 'SITE=ab12cd34-1111-2222-3333-444455556666', '/S ABCDE-12345-FGHIJ-67890', 'PASSCODE=Hush4', '/auth Hush4me', 'OTP=Hush4', 'TENANT=aZ09aZ09aZ09aZ09aZ09aZ09', '/url=https://bob:Hush4@server/x', 'URL="https://x.net/a?sv=1&sig=Hush4"', 'ENROLLMENT=Hush4', 'CONNECTIONSTRING="Server=x;Pwd=Hush4"') {
    Check "Spotted in the report: $($One.Split('=')[0])" ((Hide-Secret $One) -match '\*\*\*' -and (Hide-Secret $One) -notmatch 'Hush4|ab12|12345|aZ09')
}
foreach ($One in '/x {11111111-1111-1111-1111-111111111111} /qn /norestart', '/i "C:\Program Files\Contoso 2024-1200-3400\app-1.2.3-x64.msi" /l*v "C:\Windows\Logs\Software\App_msi.log"', "SHA-256 $('A1' * 32)", 'INSTALLDIR="C:\Program Files\Contoso Viewer 2024"', 'ADDLOCAL=ALL TRANSFORMS="C:\Files\a.mst"') { Check "Left alone in the report: $($One.Substring(0, 12))" ((Hide-Secret $One) -ceq $One) }
foreach ($One in 'FOO={0}', '/foo {0}', '/foo:{0}', '--foo={0}', '-p{0}', '/p{0}', '{0}', '"{0}"', '"{0} two"', '/v"/qn BAR={0}"', '-sp"/qn {0}"', 'https://bob:{0}@server/x', '/S /D=C:\App {0}', 'INSTALLDIR="C:\App" X={0}', '"{0}', '{0}"x', "'{0}'", '/url=http://x/?k={0}', 'A=1 B="{0}" C=2', '-{0}', '/{0}', '{0}=1', 'yes{0}', 'D{0}=x {0}') {
    foreach ($Word in 'Zq7Hush', 'hunter', '4321', 'correct horse', 'aB/c=d:e') { Check "Never in a log: $($One -f $Word)" ((Hide-Value ($One -f $Word)) -notmatch [regex]::Escape($Word).Replace('\ ', '|')) }
}
foreach ($One in '/S', '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-', '/quiet /norestart', '/exenoui /qn', '--silent', '/s /v"/qn REBOOT=ReallySuppress"', '/x {11111111-1111-1111-1111-111111111111} /qn /norestart', '/i "C:\Pkg\Files\app.msi" TRANSFORMS="C:\Pkg\Files\a.mst" INSTALLLEVEL=3 ADDLOCAL=ALL /qn /norestart /l*v "C:\Windows\Logs\Software\App_msi.log"',
                 '/S /D=C:\Apps\Contoso', '-d"C:\Windows\Temp\FME-installer" -s -sp"/qn /norestart INSTALLLEVEL=3 ENABLE_POST_INSTALL_TASKS=no"', '/S _?=C:\Vendor\App', 'IACCEPTLICENSETERMS=YES ALLUSERS=1', '-runfromtemp -l0x0409 -removeonly', '/install /quiet /norestart', '/passive DESKTOP_SHORTCUT=0 AUTOUPDATE=false', '/LOG="C:\Windows\Temp\x.log" /DIR="C:\Apps\X"') {
    Check "Shown whole in a log: $One" ((Hide-Value $One) -ceq $One)
}
$Step = Hide-Step "Run `"`$PSScriptRoot\Files\pre.exe`" '/install /quiet /key Zq7Hush'  # Zq7Hush`r`nSet-ItemProperty 'HKLM:\SOFTWARE\App' 'Licence' 'Zq7Hush' -Type String`r`nSet-ItemProperty 'HKLM:\SOFTWARE\App' Pin 43219876 -Type DWord`r`n`$Key = `"x Zq7Hush`"; reg.exe add HKLM\SOFTWARE\App /v K /d Zq7Hush /f`r`nCopy-ToFolder `"`$PSScriptRoot\Files\settings.ini`" 'C:\ProgramData\App'`r`nif (`$true) { Start-Sleep 5; Run 'x.exe' `"/S PASSWORD=```"Zq7Hush```"`" }"
Check 'The recipe hides every value in your own steps' ($Step -notmatch 'Zq7Hush|43219876')
Check 'The recipe still shows what the steps do' ($Step -match "Run `"\`$PSScriptRoot\\Files\\pre.exe`" '/install /quiet \*\*\* \*\*\*'" -and $Step -match "Set-ItemProperty 'HKLM:\\SOFTWARE\\App' '\*\*\*' '\*\*\*' -Type String" -and $Step -match "Copy-ToFolder `"\`$PSScriptRoot\\Files\\settings.ini`" 'C:\\ProgramData\\App'" -and $Step -match 'Start-Sleep 5' -and $Step -match "Run 'x.exe' '/S \*\*\*'")
Check 'Ordinary installer settings are not hidden' ((Hide-Secret '/passive /norestart ALLUSERS=1 REBOOT=ReallySuppress IACCEPTLICENSETERMS=YES') -eq '/passive /norestart ALLUSERS=1 REBOOT=ReallySuppress IACCEPTLICENSETERMS=YES')
Check 'An edit by hand is noticed before an update' ("$(Get-RawEdit ([IO.File]::ReadAllText($Script.FullName).Replace('function Get-Open', "Write-Host 'mine'`r`nfunction Get-Open")))" -match 'mine')
$Swap = $Kept.Replace("`$LastCode = 0`r`n`$Until   = `$null", "`$Until   = `$null`r`n`$LastCode = 0")
Check 'Lines in a different order are noticed before an update' ($Swap -ne $Kept -and (Get-RawEdit $Swap).Count -gt 0)
Check 'A hidden character in a setting is refused' ($(try { Assert-Setting @{ AppName = "App`n`$RemoveOld = 1" }; $false } catch { $true }))
$Pack = @{ App = '..\..\x'; Set = @{} }
$Was2 = $Folder; $Folder = Join-Path $Temp 'Loose'
Check 'An app name cannot move the remediation folder' ((Split-Path (Get-RemediationFolder) -Leaf) -eq 'Remediation ....x')
$Folder = $Was2
Check 'A bad version stops before anything is made' ($(try { New-Package $Exe @{ Vendor = 'A'; AppName = 'App'; Version = 'v3.0'; Arch = 'x64' } $Temp; $false } catch { $true }))
$Set  = @{ Vendor = 'Contoso'; AppName = 'TODAY INSTALLER Planner'; Version = '1.0'; Arch = 'x64' }
$Word = [IO.File]::ReadAllText((Get-ChildItem -LiteralPath (New-Package $Exe $Set $Temp) -Filter 'MERO-Deploy-*.ps1').FullName)
Check 'An app name with a placeholder word in it is kept whole' ($Word -match 'MERO Deploy - TODAY INSTALLER Planner')
Move-Item (Join-Path $Lib 'Known apps.csv') (Join-Path $Lib 'Hidden.csv')
Check 'A missing Known apps.csv does not stop Studio' ($(try { (Get-InstallerInfo (Get-Item -LiteralPath $Exe)).Name -eq 'contoso' } catch { $false }))
Move-Item (Join-Path $Lib 'Hidden.csv') (Join-Path $Lib 'Known apps.csv')
$Gone = New-RemovalPackage @{ AppName = 'Microsoft .NET Runtime'; Branch = '6.0'; UninstallArgs = '/quiet'; CloseApps = ''; Developer = '' } $Temp
$Was  = Read-Script (Get-ChildItem -LiteralPath $Gone -Filter 'MERO-Deploy-*.ps1').FullName
$Was3 = $Folder
$Folder = (Get-Item -LiteralPath $Gone).FullName
$Pack   = @{ Script = (Get-ChildItem -LiteralPath $Gone -Filter 'MERO-Deploy-*.ps1').Name; Remove = $true }
Write-Script (Join-Path $Folder $Pack.Script) @{ WarnSeconds = '60'; AfterUninstall = "Write-Host 'mine'" }
$Again = New-RemovalPackage @{ AppName = 'Microsoft .NET Runtime'; Branch = '6.0'; UninstallArgs = '/quiet'; CloseApps = ''; Developer = '' } $Temp
Copy-Custom $Again
$Kept2 = Read-Script (Get-ChildItem -LiteralPath $Again -Filter 'MERO-Deploy-*.ps1').FullName
Check 'A removal package made again keeps your steps and settings' ($Kept2.WarnSeconds -eq 60 -and $Kept2.AfterUninstall -match 'mine')
$Folder = $Was3
Check 'A removal package keeps to its release line' ($Was.RemoveOnly -and $Was.Branch -eq '6.0')

# The Property table of an .msi, and the tick boxes for common jobs
$Keep = ${function:Get-MsiRows}
$Rules = ${function:New-MsiTransform}
$Msi = @{
    Property  = @('AUTOUPDATE', '1'), @('THEME', 'light'), @('InstallDir', 'x'), @('ProductName', 'Contoso'), @('ENABLEUPDATES', 'True'), @('SecureCustomProperties', 'NOUPDATE;OLDER'), @('WIXUI_INSTALLDIR', 'APPROOT')
    Directory = @('TARGETDIR', ''), @('DesktopFolder', 'TARGETDIR'), @('MyDesk', 'DesktopFolder'), @('Menu', 'TARGETDIR'), @('APPROOT', 'TARGETDIR'), @('INSTALLDIR', 'TARGETDIR')
    Shortcut  = @('One', 'DesktopFolder'), @('Two', 'Menu'), @('Three', 'MyDesk')
}
function Get-MsiRows($Path, $Query, $Columns, $Mst) {
    [void]($Query -match 'FROM `(\w+)'); $Table = $Matches[1]
    foreach ($Row in $Msi[$Table]) {
        if ($Mst -and $Table -eq 'Property' -and $Row[0] -ceq 'THEME') { , @('THEME', 'dark'); continue }
        if ($Mst -and (($Table -eq 'Shortcut' -and $Row[1] -ne 'Menu') -or $Row[0] -eq 'ENABLEUPDATES')) { continue }
        , @($Row)
    }
}
$Props = Get-MsiProperty 'a.msi'
Check 'The Property table is read, and names that differ only by capitals stay apart' ($Props.Count -eq 7 -and $Props['InstallDir'] -eq 'x' -and -not $Props.ContainsKey('INSTALLDIR')) "$($Props.Count)"
Check 'Only the desktop shortcuts are found, in folders inside the desktop too' ((@(Get-MsiDesktop 'a.msi') -join ',') -eq 'One,Three') (@(Get-MsiDesktop 'a.msi') -join ',')
$Off = Get-MsiUpdate $Props
Check 'Auto-update settings are found, and turned off the way each one is written' ($Off.Count -eq 3 -and $Off.AUTOUPDATE -eq '0' -and $Off.ENABLEUPDATES -eq 'false' -and $Off.NOUPDATE -eq '1') (($Off.Keys | ForEach-Object { "$_=$($Off[$_])" }) -join ' ')
foreach ($One in 'UPGRADECODE', 'LASTUPDATED', 'UPDATEURL', 'ARPURLUPDATEINFO', 'UPDATESERVER') { Check "$One is not taken for an auto-update setting" (-not (Get-MsiUpdate @{ $One = '1' }).Count) }
foreach ($One in @('DISABLEAUTOUPDATE', '1'), @('AUTO_UPDATE', '0'), @('CHECKFORUPDATES', '0'), @('DISABLE_UPDATES', '1'), @('AUTOUPDATE_ENABLED', '0')) { Check "$($One[0]) is an auto-update setting, off = $($One[1])" ((Get-MsiUpdate @{ $One[0] = '' })[$One[0]] -eq $One[1]) }
Check 'The install folder setting comes from the .msi itself first' ((Get-MsiFolder 'a.msi' $Props) -eq 'APPROOT' -and (Get-MsiFolder 'a.msi' @{}) -eq 'INSTALLDIR')
$Said = @(Get-MstNote 'a.msi' 'b.mst') -join '. '
Check 'The report says what a transform changes, by name only' ($Said -eq 'It sets THEME. It takes out ENABLEUPDATES. It leaves out the desktop shortcut') $Said

$Before = $Folder, $Pack, $File
$Folder = Join-Path (Join-Path $Temp 'Msi_Edit_v1.0_x64_r1') 'Package'
$null = New-Item (Join-Path $Folder 'Files') -ItemType Directory -Force
$null = New-Item (Join-Path (Split-Path $Folder) 'Source') -ItemType Directory -Force
$File = Join-Path $Folder 'MERO-Deploy-Contoso.ps1'
Copy-Item (Join-Path $Template 'MERO-Deploy-App.ps1') $File
[IO.File]::WriteAllText((Join-Path $Folder 'Files/app.msi'), 'x')
Write-Script $File @{ InstallArgs = "'THEME=light INSTALLLEVEL=3 KEY=`"a b`"'"; Installer = "'app.msi'" }
$Pack = @{ App = 'Contoso App'; Script = 'MERO-Deploy-Contoso.ps1'; Installer = Get-Item (Join-Path $Folder 'Files/app.msi'); Set = Read-Script $File }
$Sent = $null
function New-MsiTransform($Path, $Settings, $Mst, $Base, $Change, $Drop) { $script:Sent = @{ Base = $Base; Change = $Change; Drop = $Drop }; [IO.File]::WriteAllText($Mst, 'mst') }
$Made = Save-MsiChange @{ THEME = "It's [x]"; KEY = ''; SiteName = 'A' } @('One')
$Now  = Read-Script $File
Check 'Saved properties go in an .mst that the script applies' ($Made -eq 'ContosoApp.mst' -and $Now.Transform -eq $Made -and $Sent.Change.THEME -eq "It's [x]" -and "$($Sent.Drop)" -eq 'One' -and -not $Sent.Base) "$Made $($Now.Transform)"
Check 'And come out of the install box, which would win. The rest stays there' ($Now.InstallArgs -eq 'INSTALLLEVEL=3') $Now.InstallArgs
Check 'The .mst is on the list of known files' ((Read-Hash (Split-Path $Folder)).ContainsKey('ContosoApp.mst'))
$null = Save-MsiChange @{ THEME = 'dark' }
Check 'A second change is added to the first' ($Sent.Base -like '*ContosoApp.mst') $Sent.Base
foreach ($One in @(@{ ProductCode = 'x' }, 'which app'), @(@{ upgradecode = 'x' }, 'which app'), @(@{ 'BAD NAME' = 'x' }, 'not a name'), @(@{ '1ST' = 'x' }, 'not a name'), @(@{ OK = "a$([char]7)" }, 'hidden character'), @(@{}, 'Nothing has been changed')) {
    $Why = ''; try { $null = Save-MsiChange $One[0] } catch { $Why = "$_" }
    Check "Not saved: $($One[0].Keys) $($One[1])" ($Why -match $One[1]) $Why
}
Remove-Item (Join-Path $Folder 'Files/ContosoApp.mst')
$Why = ''; try { $null = Save-MsiChange @{ THEME = 'x' } } catch { $Why = "$_" }
Check 'If the transform it uses has gone, nothing is saved' ($Why -match 'is not in the Files folder') $Why
${function:Get-MsiRows} = $Keep; ${function:New-MsiTransform} = $Rules
$Folder, $Pack, $File = $Before
Check 'The window for it is well made' $(try { $null = [xml]([regex]::Match($StudioText, "(?s)\`$MsiXaml = @'\r?\n(.*?)\r?\n'@").Groups[1].Value.Replace('%HEAD%', 'xmlns="a" xmlns:x="b"').Replace('%RES%', '')); $true } catch { $false })

# Remediations keep secrets out of what Intune shows
$Set  = @{ AppName = 'Contoso'; Version = '2.0'; Branch = ''; UninstallArgs = '/S PASSWORD=hunter2'; CloseApps = ''; NeedNew = 'Yes'; ReportOnly = 'Yes'; Developer = '' }
$Dir  = New-OldRemoval $Set (Join-Path $Temp 'Secret')
$Rows1 = (New-Row 'Contoso' '1.0' 'C:\Old'), (New-Row 'Contoso' '2.0' 'C:\New')
$Rows1[0].UninstallString = '"C:\Old\unins.exe"'
function Get-Acl { New-Rights 'S-1-5-32-545', 0x1200A9, 'None' }
function Get-Item { [pscustomobject]@{ Attributes = 'Normal' } }
$Said = Test-Made ([IO.File]::ReadAllText((Join-Path $Dir 'Remediate.ps1'))) $Rows1
Remove-Item function:Get-Acl, function:Get-Item
Check 'Report only does not show a password' ($Said -match 'Would run' -and $Said -notmatch 'hunter2') $Said
$Pack = @{ App = 'Contoso'; Script = $Script.Name; Set = @{ UninstallArgs = '/S'; Branch = '' } }
$User = New-UserRemoval
foreach ($One in Get-ChildItem -LiteralPath $User -Filter *.ps1) { $Bad1 = $null; [void][Management.Automation.Language.Parser]::ParseFile($One.FullName, [ref]$null, [ref]$Bad1); Check "Per-user $($One.Name) has no mistakes in it" (-not $Bad1 -and [IO.File]::ReadAllText($One.FullName) -notmatch '@@') }

$Rows1[0].UninstallString = '"C:\Vendor\unins.exe"'
function Get-Acl { New-Rights 'S-1-1-0', 0x1F01FF, 'None' }
$Said = Test-Made ([IO.File]::ReadAllText((Join-Path $Dir 'Remediate.ps1'))) $Rows1
Remove-Item function:Get-Acl
Check 'A remediation leaves an uninstaller that users can change' ($Said -match 'ordinary users may be able to change' -and $Said -notmatch 'Would run')

# Finding and staging packages
$Many = Join-Path $Temp 'Many'
foreach ($One in 'A', 'B/Deep') { $null = New-Item (Join-Path $Many $One) -ItemType Directory -Force; [IO.File]::WriteAllText((Join-Path (Join-Path $Many $One) 'MERO-Deploy-X.ps1'), 'x') }
Check 'Packages are found at any depth' (@(Find-Package $Many).Count -eq 2 -and @(Find-Package (Join-Path $Many 'B')).Count -eq 1)

# ---- Part 3: Scripts and Remediations ----
$OnWindows = $env:OS -eq 'Windows_NT'
if (-not $OnWindows) { function Test-Shared { $false } }    # there are no Windows permissions to look at
$LongScripts = $true    # the longer kind first. The short kind has its own part further down
$Jobs3 = Join-Path $Temp 'Jobs'
$null  = New-Item $Jobs3 -ItemType Directory -Force
if (-not ('FakeKey' -as [type])) { Add-Type -TypeDefinition @'
using System; using System.Linq; using System.Collections.Generic;
public class FakeKey {    // a pretend registry, so the scripts can be run anywhere
  public static Dictionary<string, Dictionary<string, object[]>> All = new Dictionary<string, Dictionary<string, object[]>>(StringComparer.OrdinalIgnoreCase);
  string At; public FakeKey(string at) { At = at; }
  public static FakeKey CurrentUser  { get { return new FakeKey("HKCU"); } }
  public static FakeKey LocalMachine { get { return new FakeKey("HKLM"); } }
  public string[] GetSubKeyNames() { return All.Keys.Where(k => k.StartsWith(At + "\\", StringComparison.OrdinalIgnoreCase)).Select(k => k.Substring(At.Length + 1).Split('\\')[0]).Distinct(StringComparer.OrdinalIgnoreCase).ToArray(); }
  public void DeleteSubKeyTree(string p, bool t) { var k = At + "\\" + p; foreach (var x in All.Keys.Where(y => (y + "\\").StartsWith(k + "\\", StringComparison.OrdinalIgnoreCase)).ToArray()) All.Remove(x); }
  public FakeKey CreateSubKey(string p) { int cut = p.LastIndexOf('\\'); if (cut > 0) CreateSubKey(p.Substring(0, cut)); var k = At + "\\" + p; if (!All.ContainsKey(k)) All[k] = new Dictionary<string, object[]>(StringComparer.OrdinalIgnoreCase); return new FakeKey(k); }
  public FakeKey OpenSubKey(string p) { var k = At + "\\" + p; return All.ContainsKey(k) ? new FakeKey(k) : null; }
  public string[] GetValueNames() { return All[At].Keys.ToArray(); }
  public string GetValueKind(string n) { return (string)All[At][n][1]; }
  public object GetValue(string n) { return All[At][n][0]; }
  public object GetValue(string n, object d, string o) { return All[At].ContainsKey(n) ? All[At][n][0] : d; }
  public void SetValue(string n, object v) { All[At][n] = new object[] { v, "String" }; }
  public void SetValue(string n, object v, string t) { All[At][n] = new object[] { v, t }; }
  public void DeleteValue(string n) { All[At].Remove(n); }
  public void DeleteValue(string n, bool t) { All[At].Remove(n); }
  public void Close() { }
}
'@ }
function Reset-Fake { [FakeKey]::All.Clear() }
function Get-Fake($Key, $Name) { $K = [FakeKey]::All[$Key]; if ($K -and $K.ContainsKey($Name)) { "$($K[$Name][1]):$($K[$Name][0] -join ',')" } else { 'none' } }
function Invoke-Job3($File, [string]$Change) {    # runs a script against the pretend registry
    $Text = [IO.File]::ReadAllText((Join-Path $Task.Folder $File)).Replace('[Microsoft.Win32.Registry]', '[FakeKey]')
    if ($File -eq 'Remediate.ps1' -and -not $Change) { $Text = $Text.Replace('$ReportOnly = $false', '$ReportOnly = $true') }
    $Run  = Join-Path $Temp 'Job.ps1'
    [IO.File]::WriteAllText($Run, $Text, (New-Object Text.UTF8Encoding $true))
    $Old = $env:windir, $env:LOCALAPPDATA, $env:ProgramFiles
    $env:windir = $env:LOCALAPPDATA = $env:ProgramFiles = $Temp
    try { $Said = & $Run 6>&1; "$Said|$LASTEXITCODE" } finally { $env:windir, $env:LOCALAPPDATA, $env:ProgramFiles = $Old }
}
function Test-Refused($Item, $Like) { try { [void](Get-ItemCode $Item); $script:Said3 = 'allowed'; $false } catch { $script:Said3 = "$_"; "$_" -match $Like } }
function New-RegItem($Key, $Name, $Data, $Type = 'Number (DWORD)', $Want = 'Set to this') { @{ Is = 'Registry'; Key = $Key; Name = $Name; Data = "$Data"; Type = $Type; Want = $Want } }
$Tls = 'HKLM\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.0\Client'
$Rc4 = 'HKLM\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Ciphers\RC4 128/128'

New-Task 'Turn off TLS 1.0' 'Pair' $Jobs3 'Kevin'
Check 'A new job has its own folder and no scripts yet' ((Split-Path $Task.Folder -Leaf) -eq 'Turn off TLS 1.0' -and @(Get-ChildItem -LiteralPath $Task.Folder).Name -join ',' -eq 'Studio job.json')
Check 'A job with nothing on the list is something to fix' ((& { Test-Task; $Fails }) -eq 1)
Set-TaskItem -1 (New-RegItem 'HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.0\Client' 'Enabled' 0)
Set-TaskItem -1 (New-RegItem $Rc4 'Enabled' '0xffffffff')
Set-TaskItem -1 (New-RegItem 'HKLM:\SOFTWARE\Policies\App' 'Home' '%SystemRoot%\it''s $here' 'Text with %variables%')
Set-TaskItem -1 (New-RegItem 'HKLM\SOFTWARE\Old\App' 'Leftover' '' 'Text' 'Gone')
Set-TaskItem '-1' (New-RegItem 'HKLM\SOFTWARE\Old\App' 'Other' '' 'Text' 'Gone'); Set-TaskItem '4' $null    # Windows PowerShell hands -1 over as text
Check 'It writes both scripts, the undo and the steps' ((@(Get-ChildItem -LiteralPath $Task.Folder).Name | Sort-Object) -join ',' -eq 'Detect.ps1,How to use in Intune.txt,Remediate.ps1,Studio job.json,Undo.ps1') ((Get-ChildItem -LiteralPath $Task.Folder).Name -join ',')
Reset-Fake
foreach ($One in @($Tls, 'Enabled', 1, 'DWord'), @('HKLM\SOFTWARE\Policies\App', 'Home', 'C:\x', 'String'), @('HKLM\SOFTWARE\Old\App', 'Leftover', [byte[]](1, 2), 'Binary')) { $K = [FakeKey]::LocalMachine.CreateSubKey($One[0].Substring(5)); $K.SetValue($One[1], $One[2], $One[3]) }
$Was3 = "$(Get-Fake $Tls 'Enabled') $(Get-Fake $Rc4 'Enabled') $(Get-Fake 'HKLM\SOFTWARE\Policies\App' 'Home') $(Get-Fake 'HKLM\SOFTWARE\Old\App' 'Leftover')"
$Said = Invoke-Job3 'Detect.ps1'
Check 'Detection finds every value that is wrong, and returns 1' ($Said -like 'Not compliant:*TLS 1.0*RC4 128/128*Home*Leftover*|1') $Said
$Said = Invoke-Job3 'Remediate.ps1'
Check 'Report only says what it would do and changes nothing' ($Said -like 'REPORT ONLY*Would fix: *|0' -and (Get-Fake $Tls 'Enabled') -eq 'DWord:1') $Said
$Said = Invoke-Job3 'Remediate.ps1' 'yes'
Check 'The fix changes them, and returns 0' ($Said -like 'Fixed.*|0' -and (Get-Fake $Tls 'Enabled') -eq 'DWord:0' -and (Get-Fake $Rc4 'Enabled') -eq 'DWord:-1' -and (Get-Fake 'HKLM\SOFTWARE\Policies\App' 'Home') -eq 'ExpandString:%SystemRoot%\it''s $here' -and (Get-Fake 'HKLM\SOFTWARE\Old\App' 'Leftover') -eq 'none') $Said
Check 'Detection then says all is well, and returns 0' ((Invoke-Job3 'Detect.ps1') -eq 'Compliant|0')
Check 'The fix can run twice' ((Invoke-Job3 'Remediate.ps1' 'yes') -eq 'Compliant|0')
[FakeKey]::LocalMachine.CreateSubKey($Tls.Substring(5)).SetValue('Enabled', 7, 'DWord')    # someone changes it again
$null = Invoke-Job3 'Remediate.ps1' 'yes'
$Said = Invoke-Job3 'Undo.ps1'
Check 'Undo puts back what was there at the very start, with the right kind of value' ("$(Get-Fake $Tls 'Enabled') $(Get-Fake $Rc4 'Enabled') $(Get-Fake 'HKLM\SOFTWARE\Policies\App' 'Home') $(Get-Fake 'HKLM\SOFTWARE\Old\App' 'Leftover')" -eq $Was3 -and $Said -like 'Put back 4*|0') "$Said / $(Get-Fake $Tls 'Enabled') $(Get-Fake 'HKLM\SOFTWARE\Old\App' 'Leftover') / $Was3"
Check 'A second undo does nothing' ((Invoke-Job3 'Undo.ps1') -eq 'Put back 0 registry items|0')
$Log3 = @(Get-ChildItem $(if ($OnWindows) { $Temp } else { [IO.Path]::GetTempPath() }) -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '*Turn-off-TLS*.log' })
Check 'The fix writes a log' ($Log3.Count -ge 1)
Test-Task
Check 'What Studio wrote passes its own checks' ($Fails -eq 0 -and -not @($Rows | Where-Object { $_.State -eq 'WARN' -and $_.Text -notlike '*other people*' })) (($Rows | Where-Object { $_.State -in 'FAIL', 'WARN' } | ForEach-Object { $_.Text }) -join ' | ')
Check 'The name of the developer is in the header' ([IO.File]::ReadAllText($Task.Detect) -match '(?m)^ +Developer: +Kevin')
Check 'Intune is told System and 64-bit' (($Intune | Where-Object { $_.Name -like 'Run using*' }).Value -eq 'No' -and ($Intune | Where-Object { $_.Name -like '*64-bit*' }).Value -eq 'Yes')
foreach ($One in Get-ChildItem -LiteralPath $Task.Folder -Filter *.ps1) { $B = [IO.File]::ReadAllBytes($One.FullName); Check "$($One.Name) has no mark in front and Windows line ends" ($B[0] -eq 0x3C -and [IO.File]::ReadAllText($One.FullName) -notmatch '(?<!\r)\n' -and [IO.File]::ReadAllText($One.FullName) -notmatch '@@[A-Z]+@@') }

# Opened again, changed, swapped
$At3 = $Task.Folder; $Id3 = $Task.Id
Read-Task @(Find-Task $At3)[0]
Check 'The list is the same when it is opened again' ($Task.Made -and $Task.Items.Count -eq 4 -and $Task.Id -eq $Id3 -and -not $Task.DetectOnly -and -not @(Get-TaskEdit))
[IO.File]::AppendAllText($Task.Detect, "# mine`r`n")
Test-Task
Check 'A script changed by hand is noticed' (@(Get-TaskEdit) -eq 'Detect.ps1' -and @($Rows | Where-Object { $_.Text -like 'Changed by hand*Detect.ps1*' }).Count -eq 1)
[IO.File]::WriteAllText($Task.Remediate, [IO.File]::ReadAllText($Task.Remediate).Replace("Name = 'Leftover'", "Name = 'Other'"))
Test-Task
Check 'Two lists that differ are something to fix' ($Fails -and @($Rows | Where-Object { $_.Text -like 'The list in Detect.ps1 is not the same*' }).Count -eq 1)
Save-Task; Test-Task
Check 'Writing them again puts that right' (-not $Fails)
$Task.Kind = 'Platform'; Save-Task; Set-TaskScript
Check 'Swapping to a Platform Script writes one script and takes the pair away' ((Test-Path -LiteralPath $Task.Platform) -and -not (Test-Path -LiteralPath (Join-Path $At3 'Detect.ps1')) -and -not (Test-Path -LiteralPath (Join-Path $At3 'Remediate.ps1')))
Reset-Fake
$Said = Invoke-Job3 'Platform-Script.ps1'
Check 'A Platform Script fixes it straight away' ($Said -like 'Fixed.*|0' -and (Get-Fake $Tls 'Enabled') -eq 'DWord:0') $Said
Check 'And can run twice' ((Invoke-Job3 'Platform-Script.ps1') -eq 'Compliant|0')
Test-Task
Check 'It passes its own checks' ($Fails -eq 0) (($Rows | Where-Object { $_.State -eq 'FAIL' } | ForEach-Object { $_.Text }) -join ' | ')
$Num3 = $Task.Items.Count
$Threw = try { Set-TaskItem -1 (New-RegItem 'HKCU\Software\App' 'x' 1); '' } catch { "$_" }
Check 'Things for the user and for the PC cannot be mixed, and the list stays as it was' ($Threw -like 'One script cannot do both*' -and $Task.Items.Count -eq $Num3)
while ($Task.Items.Count) { Set-TaskItem 0 $null }
Check 'With the list empty again, the scripts are gone' ((Get-ChildItem -LiteralPath $At3).Name -eq 'Studio job.json')
$Threw = try { New-Task 'Turn off TLS 1.0' 'Pair' $Jobs3 ''; '' } catch { "$_" }
Check 'It never writes over a folder that is there' ($Threw -like 'There is already a folder*')

# What it refuses
foreach ($One in 'C:\', 'C:\Windows', 'C:\Windows\System32\x', 'C:\Program Files', 'C:\Program Files (x86)', 'C:\ProgramData', 'C:\ProgramData\Microsoft\x', 'C:\Users', 'C:\Users\Bob\Documents', 'C:\Program Files\WindowsApps\x', 'C:\App\..\Windows', 'C:\PROGRA~1\x', 'C:\App\*', '\\server\share\x', 'C:/Windows/Temp/../System32', 'relative\path', 'C:\$Recycle.Bin', 'C:\Windows.', '%USERPROFILE%', '%USERPROFILE%\Documents', '%APPDATA%\Microsoft\Outlook', '%LOCALAPPDATA%', '%LOCALAPPDATA%\..\..') { Check "Will not delete $One" (Test-Refused @{ Is = 'File'; Path = $One; Days = '' } '.') $Said3 }
foreach ($One in 'C:\swsetup', 'C:\ProgramData\App', 'C:\Program Files\Vendor\App', 'D:\Old', 'C:\Users\Public\Desktop\App.lnk', '%LOCALAPPDATA%\App', '%APPDATA%\Vendor\App', '$env:LOCALAPPDATA\App') { Check "Can delete $One" (-not (Test-Refused @{ Is = 'File'; Path = $One; Days = '' } '.')) $Said3 }
Check 'Days must be a whole number' (Test-Refused @{ Is = 'File'; Path = 'C:\swsetup'; Days = '-3' } 'number of days')
Check 'A number that is not one is refused' (Test-Refused (New-RegItem $Tls 'Enabled' 'abc') 'not a number')
Check 'A number too big for a DWORD is refused' (Test-Refused (New-RegItem $Tls 'Enabled' '4294967296') 'not a number')
Check 'A QWORD can be that big' ((Get-ItemCode (New-RegItem $Tls 'x' '4294967296' 'Big number (QWORD)')) -match "\[long\]'4294967296'")
Check 'A whole root key is refused' (Test-Refused (New-RegItem 'HKLM\SOFTWARE' 'x' 1) 'not a full')
Check 'The key with the accounts is refused' (Test-Refused (New-RegItem 'HKLM\SAM\SAM\Domains' 'x' 1) 'accounts')
Check 'A short app name is refused' (Test-Refused @{ Is = 'App'; AppName = 'VL' } 'at least 3')
Check 'A key in a switch is refused' (Test-Refused @{ Is = 'App'; AppName = 'Contoso'; UninstallArgs = '/S PASSWORD=hunter2x' } 'password')
Check 'exit in your own lines is refused' (Test-Refused @{ Is = 'Own'; About = 'x'; Test = 'exit 1'; Fix = '1' } 'exit')
Check 'A mistake in your own lines is refused' (Test-Refused @{ Is = 'Own'; About = 'x'; Test = '$true }; throw "ran"; {'; Fix = '1' } '.')
$Odd3 = "a');throw 'ran';#$([char]0x2019)"
$Code3 = Get-ItemCode (New-RegItem "HKLM\SOFTWARE\$Odd3" $Odd3 $Odd3 'Text')
Check 'What is typed can never run as code' ($(try { $Got3 = & ([scriptblock]::Create($Code3)); $Got3.Name -ceq $Odd3 -and $Got3.Data -ceq $Odd3 } catch { $false })) $Code3

# Apps
New-Task 'No Contoso' 'Pair' $Jobs3 ''
Set-TaskItem -1 @{ Is = 'App'; AppName = 'Contoso'; Branch = ''; UninstallArgs = '/S'; CloseApps = 'contoso.exe, helper'; IfOpen = 'Wait for the next run'; Services = 'ContosoSvc'; Who = 'Everyone on the PC' }
$global:Pc3 = @{ Apps = @(); Ran = @(); Open = $false; Stopped = '' }
function Set-Apps3($List) { $global:Pc3.Apps = @($List); $global:Pc3.Ran = @(); $global:Pc3.Open = $false; $global:Pc3.Stopped = '' }
function New-App3($Name, $Version, $Exe) { $Id = "{$([guid]::NewGuid().ToString().ToUpper())}"; [pscustomobject]@{ DisplayName = $Name; DisplayVersion = $Version; WindowsInstaller = [int](-not $Exe); PSChildName = $Id; UninstallString = $(if ($Exe) { "`"$Exe`"" } else { "MsiExec.exe /X$Id" }); QuietUninstallString = ''; PSPath = "app3:$Id" } }
function Invoke-App3($File, $Change, $Rights = @('S-1-5-32-545', 0x1200A9, 'None')) {
    function Get-ItemProperty { $global:Pc3.Apps }
    function Test-Path($Path, $LiteralPath) { "$LiteralPath" -in @($global:Pc3.Apps | ForEach-Object { $_.PSPath }) }
    function Get-Process { if ($global:Pc3.Open) { [pscustomobject]@{ Name = 'contoso' } } }
    function Stop-Process { $global:Pc3.Open = $false }
    function Stop-Service($Name) { $global:Pc3.Stopped = "$Name" }
    function Start-Sleep { }
    function Get-Item { [pscustomobject]@{ Attributes = 'Normal' } }
    function Get-Acl { New-Rights $Rights }
    function Start-Process($FilePath, $ArgumentList) {
        $global:Pc3.Ran += "$FilePath $ArgumentList"
        if (-not $global:Pc3.Stuck) { $global:Pc3.Apps = @($global:Pc3.Apps | Where-Object { "$FilePath $ArgumentList" -notlike "*$($_.PSChildName)*" -and ($FilePath -eq 'msiexec.exe' -or "$($_.UninstallString)" -notlike "*$FilePath*") }) }
        [pscustomobject]@{ Handle = 1; ExitCode = 0 } | Add-Member ScriptMethod WaitForExit { $true } -PassThru
    }
    Invoke-Job3 $File $Change
}
Set-Apps3 @((New-App3 'Contoso' '1.0'), (New-App3 'Contoso 2.0 (x64)' '2.0'), (New-App3 'Contoso Reader' '9.0'))
Check 'Detection finds every version of the app' ((Invoke-App3 'Detect.ps1') -like 'Not compliant: Contoso is still installed*|1')
$Said = Invoke-App3 'Remediate.ps1'
Check 'Report only removes nothing' ($Said -like 'REPORT ONLY*Would run: msiexec.exe /x*|0' -and -not $Pc3.Ran -and -not $Pc3.Stopped) $Said
$Said = Invoke-App3 'Remediate.ps1' 'yes'
Check 'The fix removes both, stops the service, and leaves the other app' ($Said -like 'Fixed.*|0' -and $Pc3.Ran.Count -eq 2 -and $Pc3.Stopped -eq 'ContosoSvc' -and @($Pc3.Apps).DisplayName -eq 'Contoso Reader') $Said
Check 'Detection then returns 0' ((Invoke-App3 'Detect.ps1') -like '*|0')
Set-Apps3 @(New-App3 'Contoso' '1.0'); $Pc3.Open = $true
$Said = Invoke-App3 'Remediate.ps1' 'yes'
Check 'If it is open it waits for the next run, and says so' ($Said -like 'Still not compliant*open, so it will try again next time*|1' -and -not $Pc3.Ran -and $Pc3.Open) $Said
Set-Apps3 @(New-App3 'Contoso' '1.0'); $Pc3.Stuck = $true
Check 'If the uninstall does not work, it returns 1' ((Invoke-App3 'Remediate.ps1' 'yes') -like 'Still not compliant*exit code 0*|1')
$Pc3.Stuck = $false
Set-Apps3 @(New-App3 'Contoso' '1.0' 'C:\Vendor\unins.exe')
$Said = Invoke-App3 'Remediate.ps1' 'yes' @('S-1-1-0', 0x1F01FF, 'None')
Check 'It never runs an uninstaller that ordinary users can change' ($Said -like '*ordinary users may be able to change*|1' -and -not $Pc3.Ran) $Said
Set-Apps3 @(New-App3 'Contoso' '1.0' 'C:\Vendor\unins.exe')
$Said = Invoke-App3 'Remediate.ps1' 'yes'
Check 'An .exe uninstaller gets the silent switch' ("$($Pc3.Ran)" -eq 'C:\Vendor\unins.exe /S') "$($Pc3.Ran) / $Said"
$Item3 = $Task.Items[0].Clone(); $Item3.IfOpen = 'Close it'; Set-TaskItem 0 $Item3
Set-Apps3 @(New-App3 'Contoso' '1.0'); $Pc3.Open = $true
$Said = Invoke-App3 'Remediate.ps1' 'yes'
Check 'Or it closes the app, if you said so' ($Said -like 'Fixed.*|0' -and -not $Pc3.Open) $Said
Check 'With no registry values there is no undo script' (-not (Test-Path -LiteralPath (Join-Path $Task.Folder 'Undo.ps1')))
Test-Task; Check 'The app scripts pass their own checks' ($Fails -eq 0 -and -not @($Rows | Where-Object { $_.State -eq 'WARN' -and $_.Text -notlike '*other people*' })) (($Rows | Where-Object { $_.State -in 'FAIL', 'WARN' } | ForEach-Object { $_.Text }) -join ' | ')

# Files, as the signed-in user, for real in the Temp folder
New-Task 'Tidy files' 'Pair' $Jobs3 ''
Set-TaskItem -1 @{ Is = 'File'; Path = '%LOCALAPPDATA%\MeroTest'; Days = '30' }
$Home3 = Join-Path $Temp 'Home'; $Dir3 = Join-Path $Home3 'AppData\Local\MeroTest'.Replace('\', [IO.Path]::DirectorySeparatorChar)
function Invoke-File3($File, $Change) {
    $Was = $env:USERPROFILE; $env:USERPROFILE = $Home3
    $Text = [IO.File]::ReadAllText((Join-Path $Task.Folder $File)); if (-not $OnWindows) { [IO.File]::WriteAllText((Join-Path $Task.Folder $File), $Text.Replace('"$env:USERPROFILE\$($One.Path)"', '"$env:USERPROFILE\$($One.Path)".Replace("\", "/")')) }
    try { Invoke-Job3 $File $Change } finally { $env:USERPROFILE = $Was; [IO.File]::WriteAllText((Join-Path $Task.Folder $File), $Text) }
}
Check 'If the folder is not there, there is nothing to do' ((Invoke-File3 'Detect.ps1') -like '*|0')
$null = New-Item (Join-Path $Dir3 'Deep') -ItemType Directory -Force
foreach ($One in 'old.txt', 'new.txt', 'Deep/old2.txt') { [IO.File]::WriteAllText((Join-Path $Dir3 $One), 'x') }
Check 'New files are left alone' ((Invoke-File3 'Detect.ps1') -like '*|0')
foreach ($One in 'old.txt', 'Deep/old2.txt') { $F = Join-Path $Dir3 $One; [IO.File]::SetLastWriteTime($F, (Get-Date).AddDays(-90)); if ($OnWindows) { [IO.File]::SetCreationTime($F, (Get-Date).AddDays(-90)) } }
$Said = Invoke-File3 'Detect.ps1'; Check 'Old files are found' ($Said -like 'Not compliant*|1') $Said
$Said = Invoke-File3 'Remediate.ps1'; Check 'Report only counts them' ($Said -like '*Would delete 2 files*|0' -and (Test-Path (Join-Path $Dir3 'old.txt'))) $Said
$Said = Invoke-File3 'Remediate.ps1' 'yes'
Check 'Only the old files go, at any depth' ($Said -like 'Fixed.*|0' -and -not (Test-Path (Join-Path $Dir3 'old.txt')) -and -not (Test-Path (Join-Path $Dir3 'Deep/old2.txt')) -and (Test-Path (Join-Path $Dir3 'new.txt')) -and (Test-Path (Join-Path $Dir3 'Deep'))) $Said
$Item3 = $Task.Items[0].Clone(); $Item3.Days = ''; Set-TaskItem 0 $Item3
$Said = Invoke-File3 'Remediate.ps1' 'yes'
Check 'With no days, the whole folder goes' ($Said -like 'Fixed.*|0' -and -not (Test-Path $Dir3)) $Said
Test-Task; Check 'As the user, Intune is told to use their credentials' (($Intune | Where-Object { $_.Name -like 'Run using*' }).Value -eq 'Yes' -and $Fails -eq 0) (($Rows | Where-Object { $_.State -eq 'FAIL' } | ForEach-Object { $_.Text }) -join ' | ')

# The same as System: the safe way to delete goes in
New-Task 'Remove swsetup' 'Pair' $Jobs3 ''
Set-TaskItem -1 @{ Is = 'File'; Path = 'C:\swsetup'; Days = '' }; Set-TaskItem -1 @{ Is = 'File'; Path = 'C:\ProgramData\App\Logs'; Days = '14' }
$Text = [IO.File]::ReadAllText($Task.Remediate)
Check 'As System, folders are deleted the safe way' ($Text -match 'function Remove-Folder' -and $Text -match 'function Test-Open' -and $Text -match 'function Clear-OldFile' -and $Text -match '\$Private = ')
Check 'Detection holds nothing that deletes' ([IO.File]::ReadAllText($Task.Detect) -notmatch '::Delete|Remove-')

# Your own lines
New-Task 'My own' 'Pair' $Jobs3 ''
$global:Own3 = 'bad'
Set-TaskItem -1 @{ Is = 'Own'; About = 'Mine is good'; Test = "`$x = 1`r`n`$global:Own3 -eq 'good'"; Fix = "`$global:Own3 = 'good'"; Side = 'System' }
Check 'Your own lines find it' ((Invoke-Job3 'Detect.ps1') -eq 'Not compliant: this is not true yet: Mine is good|1')
Check 'Your own lines are not run in report only' ((Invoke-Job3 'Remediate.ps1') -like 'REPORT ONLY*' -and $Own3 -eq 'bad')
Check 'Your own lines fix it' ((Invoke-Job3 'Remediate.ps1' 'yes') -like 'Fixed.*|0' -and $Own3 -eq 'good')
$Item3 = $Task.Items[0].Clone(); $Item3.Fix = "throw 'broken'"; Set-TaskItem 0 $Item3; $global:Own3 = 'bad'
Check 'If they break, it says so and returns 1' ((Invoke-Job3 'Remediate.ps1' 'yes') -like 'Still not compliant*broken*|1')
$Item3.Test = "throw 'cannot look'"; Set-TaskItem 0 $Item3
$Said = Invoke-Job3 'Remediate.ps1' 'yes'
Check 'What cannot be checked is never touched' ($Said -like '*could not be checked: cannot look*Left alone*|1' -or $Said -like '*Left alone*cannot look*|1') $Said

# The Sandbox test it makes
Read-Task @(Find-Task (Join-Path $Jobs3 'No Contoso'))[0]
$Wsb = New-TaskTest '' '' $false; $Lab3 = Split-Path $Wsb
$Text = [IO.File]::ReadAllText((Join-Path $Lab3 'Test.ps1'))
Check 'The Sandbox test sets up a pretend app, and really fixes it' ($Text -match 'MERO-Test-1' -and $Text -match "Run 'Remediate.ps1'" -and [IO.File]::ReadAllText((Join-Path $Lab3 'Scripts/Remediate.ps1')) -match '\$ReportOnly = \$false')
New-Task 'Undo test' 'Pair' $Jobs3 ''; Set-TaskItem -1 (New-RegItem $Rc4 'Enabled' 0); Set-TaskItem -1 (New-RegItem 'HKLM\SOFTWARE\App' 'Mode' 'on' 'Text'); Set-TaskItem -1 (New-RegItem 'HKLM\SOFTWARE\App' 'Gone' '' 'Text' 'Gone')
$Text = [IO.File]::ReadAllText((Join-Path (Split-Path (New-TaskTest '' '' $false)) 'Test.ps1'))
Check 'It tests the undo too' ($Text -match "Run 'Undo.ps1'" -and ([regex]::Matches($Text, 'Registry\]::GetValue')).Count -eq 3) $Text
$Task.Kind = 'Platform'; Save-Task; Set-TaskScript
Check 'A Platform Script is run twice' (([regex]::Matches([IO.File]::ReadAllText((Join-Path (Split-Path (New-TaskTest '' '' $false)) 'Test.ps1')), "Run 'Platform-Script.ps1'")).Count -eq 2)

# Scripts made anywhere else
$Theirs = Join-Path $Temp 'Theirs'
function Test-Theirs($Name, $Files) {    # checks a folder of scripts, and returns everything it said
    $Dir = Join-Path $Theirs $Name; $null = New-Item $Dir -ItemType Directory -Force
    foreach ($One in $Files.Keys) { [IO.File]::WriteAllText((Join-Path $Dir $One), $Files[$One]) }
    $All = @(Find-Task $Dir -Here); if (-not $All) { return 'nothing found' }
    Read-Task $All[0]; Test-Task
    ($Rows | Where-Object { $_.Text -notlike '*other people*' } | ForEach-Object { "$($_.State) $($_.Text)" }) -join ' | '
}
$GoodD = "`$App = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' | Where-Object { `$_.DisplayName -like 'VLC media player*' }`r`nif (`$App) { Write-Output 'Found'; exit 1 }`r`nWrite-Output 'Fine'`r`nexit 0"
$GoodR = "`$App = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' | Where-Object { `$_.DisplayName -like 'VLC media player*' }`r`ntry { Start-Process 'C:\Program Files\VideoLAN\VLC\uninstall.exe' '/S' -Wait; exit 0 } catch { Write-Output `$_; exit 1 }"
$Said = Test-Theirs 'Good' @{ 'Detect.ps1' = $GoodD; 'Remediate.ps1' = $GoodR }
Check 'A sound pair passes' ($Said -cnotmatch 'FAIL|WARN' -and $Said -match 'Both scripts look for the same things') $Said
$Said = Test-Theirs 'Seven' @{ 'Detect.ps1' = "`$a = 1`r`n`$b = (`$a -eq 1) ? 'x' : 'y'`r`nexit 1"; 'Remediate.ps1' = $GoodR }
Check 'Code for PowerShell 7 is found' ($Said -match 'FAIL Detect.ps1 uses code that only works in PowerShell 7 \(line 2') $Said
$Said = Test-Theirs 'Seven2' @{ 'Detect.ps1' = $GoodD; 'Remediate.ps1' = "Get-Item x && Get-Item y`r`nexit 1" }
Check 'So is && ' ($Said -match 'FAIL Remediate.ps1 uses code that only works in PowerShell 7') $Said
$Said = Test-Theirs 'Never' @{ 'Detect.ps1' = "if (Test-Path 'C:\Java') { Write-Output 'Found Java' } else { Write-Output 'No Java' }`r`nexit 0"; 'Remediate.ps1' = "Remove-Item 'C:\Java' -Recurse`r`nexit 1" }
Check 'A detection that never returns 1 is found' ($Said -match 'FAIL Detect.ps1 never returns 1') $Said
$Said = Test-Theirs 'Mixed' @{ 'Detect.ps1' = $GoodD.Replace('VLC media player', '7-Zip'); 'Remediate.ps1' = "Get-Package 'Chipset Device*' | Uninstall-Package`r`nif (`$?) { exit 0 }`r`nexit 1".Replace("'Chipset Device*'", "-Name 'Chipset Device Software'") }
Check 'Two scripts about different things are found' ($Said -match 'WARN The two scripts do not seem to be about the same thing') $Said
$Said = Test-Theirs 'Asks' @{ 'Detect.ps1' = $GoodD; 'Remediate.ps1' = "Read-Host 'VLC'`r`nRestart-Computer`r`n`$Password = 'hunter2hunter'`r`nexit 1" }
Check 'Waiting, restarting and a password are found' ($Said -match 'waits for someone' -and $Said -match 'FAIL Remediate.ps1 restarts' -and $Said -match 'password or key') $Said
$Said = Test-Theirs 'Always' @{ 'Detect.ps1' = "Write-Output 'x'`r`nexit 1"; 'Remediate.ps1' = $GoodR }
Check 'A detection that always returns 1 is found' ($Said -match 'WARN Detect.ps1 always returns 1') $Said
$Said = Test-Theirs 'Var' @{ 'Detect.ps1' = "`$Code = 0`r`nif (Test-Path 'C:\VLC') { `$Code = 1 }`r`nexit `$Code"; 'Remediate.ps1' = $GoodR }
Check 'An exit code in a variable is accepted' ($Said -notmatch 'never returns 1') $Said
$Said = Test-Theirs 'Half' @{ 'Detect-Foo.ps1' = $GoodD }
Check 'Half a pair says what is missing' ($Said -match 'FAIL There is no remediation script') $Said
$Said = Test-Theirs 'Odd names' @{ 'App_Detection.ps1' = $GoodD; 'Fix it.ps1' = $GoodR }
Check 'One of each is a pair, whatever they are called' ($Said -cnotmatch 'FAIL') $Said
$Said = Test-Theirs 'User' @{ 'Detect.ps1' = "if (Test-Path 'HKCU:\Software\Spotify') { Write-Output 'x'; exit 1 }"; 'Remediate.ps1' = "Remove-Item 'HKCU:\Software\Spotify' -Recurse`r`nif (Test-Path 'HKCU:\Software\Spotify') { exit 1 }" }
Check 'HKCU means the logged-on credentials' (($Intune | Where-Object { $_.Name -like 'Run using*' }).Value -eq 'Yes' -and $Said -match 'signed-in user') $Said
$Said = Test-Theirs 'Single' @{ 'Set-Thing.ps1' = "New-ItemProperty 'HKLM:\SOFTWARE\X' 'Y' -Value 1" }
Check 'One script on its own is checked as a Platform Script' ($Task.Kind -eq 'Platform' -and $Said -match 'never says it failed' -and $Said -match 'safe to run twice') $Said
$Said = Test-Theirs 'Broken' @{ 'Detect.ps1' = "if (`$x) {`r`nexit 1"; 'Remediate.ps1' = $GoodR }
Check 'A mistake gives the line' ($Said -match 'FAIL Detect.ps1 has a mistake on line') $Said
$Two3 = Join-Path $Theirs 'Two in one'; $null = New-Item $Two3 -ItemType Directory
foreach ($One in 'A', 'B') { [IO.File]::WriteAllText((Join-Path $Two3 "Detect-$One.ps1"), $GoodD); [IO.File]::WriteAllText((Join-Path $Two3 "Remediate-$One.ps1"), $GoodR) }
Check 'Two pairs in one folder are kept apart' ((@(Find-Task $Two3 | ForEach-Object { "$(Split-Path $_.Detect -Leaf)+$(Split-Path $_.Remediate -Leaf)" }) -join ' ') -eq 'Detect-A.ps1+Remediate-A.ps1 Detect-B.ps1+Remediate-B.ps1')
$script:WholeTask = $true; Test-AllTask $Theirs
Check 'A whole folder of scripts is checked at once' ($Found.Count -ge 12 -and @($Found | Where-Object { $_.Name -eq 'Never' })[0].Fails -ge 1 -and @($Found | Where-Object { $_.Name -eq 'Good' })[0].Fails -eq 0 -and $Verdict -match 'ready to use' -and $Html -match 'every job') "$Verdict $(($Found | ForEach-Object { "$($_.Name):$($_.Fails)" }) -join ' ')"
$script:WholeTask = $false; $script:Task = $null

# For real, on Windows: a value under HKCU that only this test uses, with Windows PowerShell 5.1 the way Intune runs it
if ($OnWindows) {
    $Real3 = "Software\MERO-Test-$PID"
    New-Task 'Real registry' 'Pair' $Jobs3 ''
    Set-TaskItem -1 (New-RegItem "HKCU\$Real3\a/b" 'Number' '0x80000000'); Set-TaskItem -1 (New-RegItem "HKCU\$Real3\a/b" 'Words' "it's %here%" 'Text with %variables%'); Set-TaskItem -1 (New-RegItem "HKCU\$Real3" 'Extra' '' 'Text' 'Gone'); Set-TaskItem -1 (New-RegItem "HKCU\$Real3" '(default)' 'x' 'Text')
    try {
        $K = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($Real3); $K.SetValue('Extra', [string[]]('a', 'b'), 'MultiString'); $K.Close()
        $Go3 = { param($File) $Said = & "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Task.Folder $File) 2>&1; "$Said|$LASTEXITCODE" }
        $Said = & $Go3 'Detect.ps1';    Check 'Real: detection returns 1' ($Said -like 'Not compliant*|1') $Said
        $Said = & $Go3 'Remediate.ps1'; Check 'Real: the fix works' ($Said -like 'Fixed.*|0') $Said
        $Said = & $Go3 'Detect.ps1';    Check 'Real: detection then returns 0' ($Said -like '*|0') $Said
        $Said = & $Go3 'Undo.ps1'
        $K = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($Real3); $Back3 = "$($K.GetValueKind('Extra')) $($K.GetValue('Extra') -join ',') $($K.GetValueNames() -join ',')"; $K.Close()
        Check 'Real: undo puts it all back' ($Said -like 'Put back 4*|0' -and $Back3 -eq 'MultiString a,b Extra') "$Said / $Back3"
        $Said = & $Go3 'Detect.ps1';    Check 'Real: and detection finds it again' ($Said -like '*|1') $Said
    } finally {
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($Real3, $false)
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree("SOFTWARE\MERO-Deploy\Undo\$($Task.Id)", $false)
        Remove-Item -LiteralPath (Join-Path $env:LOCALAPPDATA "MERO\Logs\$($Task.Id).log") -Force -ErrorAction SilentlyContinue
        $script:Task = $null
    }
}

# A whole registry key, and paths pasted from Registry Editor
New-Task 'Remove Bentley' 'Pair' $Jobs3 ''
$Ben3 = 'HKCU\Software\Bentley'
Set-TaskItem -1 (New-RegItem 'Computer\HKEY_CURRENT_USER\Software\Bentley' '' '' 'String' 'Remove a whole key')
Check 'A path pasted from Registry Editor works, and runs as the signed-in user' ($Task.Side -eq 'User' -and (Get-ItemKey $Task.Items[0]) -eq $Ben3) (Get-ItemKey $Task.Items[0])
foreach ($Way in 'HKEY_CURRENT_USER\Software\Bentley\', 'HKCU:\Software\Bentley', '[HKEY_CURRENT_USER\Software\Bentley]', 'Registry::HKCU\Software\Bentley', ' "Computer\HKCU\Software\Bentley" ') { Check "The key can be written as $Way" ((Get-ItemKey @{ Key = $Way }) -eq $Ben3) (Get-ItemKey @{ Key = $Way }) }
Reset-Fake
$K = [FakeKey]::CurrentUser.CreateSubKey('Software\Bentley'); $K.SetValue('', 'top', 'String'); $K.SetValue('Bin', [byte[]](1, 2), 'Binary')
$K = [FakeKey]::CurrentUser.CreateSubKey('Software\Bentley\ProjectWise\NetworkConfig\Dns'); $K.SetValue('test', 'one', 'String'); $K.SetValue('Num', 7, 'DWord')
$null = [FakeKey]::CurrentUser.CreateSubKey('Software\Bentley\Empty'); $K = [FakeKey]::CurrentUser.CreateSubKey('Software\BentleyOther'); $K.SetValue('x', 1, 'DWord')
function Get-Tree3 { (@([FakeKey]::All.Keys | Where-Object { $_ -like 'HKCU\Software\Bentley*' } | Sort-Object | ForEach-Object { $At = $_; "$At=" + ((@([FakeKey]::All[$At].Keys) | Sort-Object | ForEach-Object { "$($_):$(Get-Fake $At $_)" }) -join ',') }) -join ' ') }
$Was3 = Get-Tree3
$Said = Invoke-Job3 'Detect.ps1'; Check 'It finds the key' ($Said -like 'Not compliant: the key HKCU\Software\Bentley is still there|1') $Said
$Said = Invoke-Job3 'Remediate.ps1'; Check 'Report only leaves the key' ($Said -like 'REPORT ONLY*Would delete HKCU\Software\Bentley and everything in it|0' -and (Get-Tree3) -eq $Was3) $Said
$Said = Invoke-Job3 'Remediate.ps1' 'yes'; Check 'The whole key goes, and one with a similar name stays' ($Said -like 'Fixed. Deleted*|0' -and (Get-Tree3) -eq 'HKCU\Software\BentleyOther=x:DWord:1') "$Said $(Get-Tree3)"
Check 'It can run twice' ((Invoke-Job3 'Remediate.ps1' 'yes') -eq 'Compliant|0' -and (Invoke-Job3 'Detect.ps1') -like '*|0')
$Said = Invoke-Job3 'Undo.ps1'; Check 'Undo brings back the whole key, with empty keys too' ((Get-Tree3) -eq $Was3 -and $Said -like '*|0') "$Said`n$(Get-Tree3)`n$Was3"
Test-Task; Check 'It passes its own checks' ($Fails -eq 0) (($Rows | Where-Object { $_.State -eq 'FAIL' } | ForEach-Object { $_.Text }) -join ' | ')
$Text = [IO.File]::ReadAllText((Join-Path (Split-Path (New-TaskTest '' '' $false)) 'Test.ps1')); Check 'The Sandbox test makes the key first' ($Text -match 'Made the key HKCU\\Software\\Bentley' -and $Text -match "Run 'Undo.ps1'") $Text
$Threw = try { Set-TaskItem -1 (New-RegItem "$Ben3\ProjectWise" 'x' '1' 'String' 'Add or change a value'); '' } catch { "$_" }; Check 'It will not remove a key and set a value in it' ($Threw -like '*could never be right*' -and $Task.Items.Count -eq 1) $Threw
foreach ($No in 'HKLM\SOFTWARE', 'HKCU\Software', 'HKCU\Software\Microsoft', 'HKLM\SOFTWARE\Microsoft\Office', 'HKLM\SOFTWARE\WOW6432Node\Microsoft', 'HKLM\SOFTWARE\WOW6432Node', 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion', 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System', 'HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon', 'HKLM\SYSTEM\CurrentControlSet\Services\Spooler', 'HKCU\Environment', 'HKLM\SOFTWARE\Classes\.txt', 'HKLM\SOFTWARE\Policies', 'HKLM\SOFTWARE\Policies\Microsoft\Windows', 'HKLM\SOFTWARE\MERO-Deploy\Undo') { Check "It will not remove all of $No" (Test-Refused (New-RegItem $No '' '' 'String' 'Remove a whole key') 'too close|only removes whole keys|not a full') $Said3 }
foreach ($Yes in 'HKLM\SOFTWARE\Bentley', 'HKLM\SOFTWARE\WOW6432Node\Bentley', 'HKLM\SOFTWARE\Policies\Google', 'HKLM\SOFTWARE\Policies\Microsoft\Edge', 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{12345678-1234-1234-1234-123456789012}', 'HKCU\Software\Microsoft\Office\15.0') { Check "It can remove all of $Yes" (-not (Test-Refused (New-RegItem $Yes '' '' 'String' 'Remove a whole key') '.')) $Said3 }
Check 'HKEY_CLASSES_ROOT and HKEY_USERS are explained' ((Test-Refused (New-RegItem 'Computer\HKEY_CLASSES_ROOT\App' 'x' '1') 'Classes for everyone') -and (Test-Refused (New-RegItem 'Computer\HKEY_USERS\S-1-5-21\Software\App' 'x' '1') 'HKEY_CURRENT_USER instead'))
Check 'A blank value name points to Remove a whole key' (Test-Refused (New-RegItem $Ben3 '' '' 'String' 'Remove a value') 'pick Remove a whole key') $Said3
Check 'The new names of the types work' ((Get-ItemData @{ Data = 'a'; Type = 'String' })[1] -eq 'String' -and (Get-ItemData @{ Data = '%a%'; Type = 'String with %variables%' })[1] -eq 'ExpandString' -and (Get-ItemData @{ Data = '5'; Type = 'DWORD (number)' })[1] -eq 'DWord' -and (Get-ItemData @{ Data = '5'; Type = 'QWORD (big number)' })[1] -eq 'QWord')
Check 'Each choice means one thing' ((@('Add or change a value', 'Remove a value', 'Remove a whole key', 'Gone', 'Set to this' | ForEach-Object { @(Get-ItemWant @{ Want = $_ }).Count }) -join '') -eq '11111' -and @(Get-ItemTell (New-RegItem $Ben3 '' '' 'String' 'Remove a whole key')).Count -eq 1)
Check 'The form says in words what will happen' ((Get-ItemTell (New-RegItem 'Computer\HKEY_CURRENT_USER\Software\Bentley' '' '' 'String' 'Remove a whole key')) -like 'Removes HKCU\Software\Bentley and everything inside it*' -and (Get-ItemTell (New-RegItem $Ben3 'test' '' 'String' 'Remove a value')) -like 'Removes only the value test*' -and (Get-ItemTell (New-RegItem $Ben3 'test' '1' 'String' 'Add or change a value')) -like 'Sets test to 1 in*')
$script:Task = $null
if ($OnWindows) {    # for real, under HKCU, in a key only this test uses
    $Real4 = "Software\MERO-Test-Key-$PID"
    New-Task 'Real key' 'Pair' $Jobs3 ''; Set-TaskItem -1 (New-RegItem "Computer\HKEY_CURRENT_USER\$Real4" '' '' 'String' 'Remove a whole key')
    try {
        $K = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$Real4\Sub\a/b"); $K.SetValue('test', 'one'); $K.SetValue('Raw', [byte[]](1, 2), 'None'); $K.SetValue('Many', [string[]]('a', 'b'), 'MultiString'); $K.Close(); [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$Real4\Empty").Close()
        $Go4 = { param($File) $Said = & "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Task.Folder $File) 2>&1; "$Said|$LASTEXITCODE" }
        $Said = & $Go4 'Detect.ps1';    Check 'Real key: detection returns 1' ($Said -like 'Not compliant*|1') $Said
        $Said = & $Go4 'Remediate.ps1'; Check 'Real key: it is removed' ($Said -like 'Fixed.*|0' -and -not (Test-Path "HKCU:\$Real4")) $Said
        $Said = & $Go4 'Undo.ps1'
        $K = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$Real4\Sub\a/b"); $Back4 = if ($K) { "$($K.GetValue('test')) $($K.GetValueKind('Raw')) $($K.GetValue('Raw') -join ',') $($K.GetValue('Many') -join ',')"; $K.Close() }
        Check 'Real key: undo puts it all back' ($Said -like '*|0' -and $Back4 -eq 'one None 1,2 a,b' -and (Test-Path "HKCU:\$Real4\Empty")) "$Said / $Back4"
    } finally {
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($Real4, $false)
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree("SOFTWARE\MERO-Deploy\Undo\$($Task.Id)", $false)
        Remove-Item -LiteralPath (Join-Path $env:LOCALAPPDATA "MERO\Logs\$($Task.Id).log") -Force -ErrorAction SilentlyContinue
        $script:Task = $null
    }
}

# Detect only, or detect and remediate
New-Task 'Only look' 'Pair' $Jobs3 '' -DetectOnly
Set-TaskItem -1 (New-RegItem 'HKCU\Software\Bentley' 'Test' '' 'String' 'Remove a value')
$Files3 = { (@(Get-ChildItem -LiteralPath $Task.Folder).Name | Sort-Object) -join ',' }
Check 'Detect only makes the detection and nothing that changes a PC' ((& $Files3) -eq 'Detect.ps1,How to use in Intune.txt,Studio job.json') (& $Files3)
Test-Task
Check 'Detect only passes its checks, and Intune leaves the remediation empty' ($Fails -eq 0 -and ($Intune | Where-Object { $_.Name -like 'Remediation script*' }).Value -eq 'Leave empty') (($Rows | Where-Object { $_.State -eq 'FAIL' } | ForEach-Object { $_.Text }) -join ' | ')
Check 'The steps say the same' ([IO.File]::ReadAllText((Join-Path $Task.Folder 'How to use in Intune.txt')) -match 'Leave empty' -and [IO.File]::ReadAllText((Join-Path $Task.Folder 'How to use in Intune.txt')) -notmatch 'Undo')
Reset-Fake; $K = [FakeKey]::CurrentUser.CreateSubKey('Software\Bentley'); $K.SetValue('Test', 'x', 'String')
$Said = Invoke-Job3 'Detect.ps1'; Check 'Detect only finds it and leaves it' ($Said -like 'Not compliant*|1' -and (Get-Fake 'HKCU\Software\Bentley' 'Test') -eq 'String:x') $Said
$Text = [IO.File]::ReadAllText((Join-Path (Split-Path (New-TaskTest '' '' $false)) 'Test.ps1')); Check 'Its Sandbox test only looks' ($Text -match "Run 'Detect.ps1'" -and $Text -notmatch "Run 'Remediate.ps1'|Run 'Undo.ps1'")
$At3 = $Task.Folder; Read-Task @(Find-Task $At3)[0]; Check 'It is still detect only when it is opened again' ($Task.DetectOnly -and -not $Task.Remediate)
$Task.DetectOnly = $false; Save-Task; Set-TaskScript; Test-Task
Check 'Detect and remediate adds the fix and the undo' ((& $Files3) -eq 'Detect.ps1,How to use in Intune.txt,Remediate.ps1,Studio job.json,Undo.ps1' -and $Fails -eq 0 -and [IO.File]::ReadAllText($Task.Remediate) -match '(?m)^\$ReportOnly = \$false') (& $Files3)
$Said = Invoke-Job3 'Remediate.ps1' 'yes'; Check 'And it really fixes it' ($Said -like 'Fixed.*|0' -and (Get-Fake 'HKCU\Software\Bentley' 'Test') -eq 'none') $Said
$Task.DetectOnly = $true; Save-Task; Set-TaskScript; Check 'Going back to detect only takes the fix away' ((& $Files3) -eq 'Detect.ps1,How to use in Intune.txt,Studio job.json') (& $Files3)
$Job3 = Join-Path $At3 $TaskFile; [IO.File]::WriteAllText($Job3, ([IO.File]::ReadAllText($Job3) -replace '"DetectOnly":\s*true', '"ReportOnly": true')); Read-Task @(Find-Task $At3)[0]
Check 'A job saved with Report only on opens as detect only' ($Task.DetectOnly -eq $true)
[IO.File]::WriteAllText($Job3, ([IO.File]::ReadAllText($Job3) -replace '"ReportOnly":\s*true', '"ReportOnly": false')); Read-Task @(Find-Task $At3)[0]; Check 'And one with it off as detect and remediate' ($Task.DetectOnly -eq $false)
$script:Task = $null

# Short scripts for small registry jobs
$LongScripts = $false
$Read3 = { param($File) [IO.File]::ReadAllText((Join-Path $Task.Folder $File)) }
$Len3  = { param($File) @((& $Read3 $File).Trim() -split "`r`n" | Select-Object -Skip 8 | Where-Object { $_ }).Count }    # lines of code, without the header
New-Task 'Short key' 'Pair' $Jobs3 'Kevin'; Set-TaskItem -1 (New-RegItem $Ben3 '' '' 'String' 'Remove a whole key')
Check 'One key makes a short detection' ((& $Len3 'Detect.ps1') -le 6) (& $Read3 'Detect.ps1')
Check 'And a short fix that keeps a copy first' ((& $Len3 'Remediate.ps1') -le 22 -and (& $Read3 'Remediate.ps1') -match 'reg\.exe "export `"HKCU\\Software\\Bentley`"') (& $Read3 'Remediate.ps1')
Test-Task; Check 'Short scripts pass the checks' ($Fails -eq 0 -and -not @($Rows | Where-Object { $_.State -eq 'WARN' -and $_.Text -notlike '*other people*' })) (($Rows | Where-Object { $_.State -in 'FAIL', 'WARN' } | ForEach-Object { $_.Text }) -join ' | ')
[IO.File]::WriteAllText($Task.Detect, (& $Read3 'Detect.ps1').Replace("HKCU:\Software\Bentley'", "HKCU:\Software\Other'")); Test-Task
Check 'A short script changed by hand no longer matches' ($Fails -and @($Rows | Where-Object { $_.Text -like 'The list in Detect.ps1 is not the same*' }).Count -eq 1)
Save-Task
foreach ($One in @{ N = 'more than three things'; Add = 3 }, @{ N = 'a path with a / in it'; Key = 'HKCU\Software\App\a/b' }) {
    New-Task "Long $($One.N -replace '\W')" 'Pair' $Jobs3 ''
    if ($One.Add) { 0..3 | ForEach-Object { Set-TaskItem -1 (New-RegItem 'HKCU\Software\App' "v$_" '1') } } else { Set-TaskItem -1 (New-RegItem $One.Key '' '' 'String' 'Remove a whole key') }
    Check "The longer script is used for $($One.N)" ((& $Read3 'Detect.ps1') -match '(?m)^\$Items = @\(')
}
New-Task 'Mixed kinds' 'Pair' $Jobs3 ''; Set-TaskItem -1 (New-RegItem 'HKLM\SOFTWARE\App' 'Mode' "it's" 'String')
Check 'One value with an undo has a short detection and the longer fix' ((& $Read3 'Detect.ps1') -match '\$Bad = @\(\)' -and (& $Read3 'Remediate.ps1') -match '\$Items = @\(' -and (& $Read3 'Detect.ps1') -match 'sysnative')
Test-Task; Check 'That passes the checks too' ($Fails -eq 0) (($Rows | Where-Object { $_.State -eq 'FAIL' } | ForEach-Object { $_.Text }) -join ' | ')
$Task.Undo = $false; Save-Task; Check 'Without the undo, both are short' ((& $Read3 'Remediate.ps1') -match "SetValue\('HKEY_LOCAL_MACHINE\\SOFTWARE\\App', 'Mode', 'it''s', 'String'\)") (& $Read3 'Remediate.ps1')
if ($OnWindows) {    # for real, in a key only this test uses
    $Real5 = "Software\MERO-Test-Short-$PID"; $Hk = [Microsoft.Win32.Registry]::CurrentUser
    $Go5 = { param($File) $Said = & "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Task.Folder $File) 2>&1; "$Said|$LASTEXITCODE" }
    try {
        New-Task 'Real short key' 'Pair' $Jobs3 ''; Set-TaskItem -1 (New-RegItem "Computer\HKEY_CURRENT_USER\$Real5\Whole it's" '' '' 'String' 'Remove a whole key')
        $K = $Hk.CreateSubKey("$Real5\Whole it's\Sub"); $K.SetValue('test', 'one'); $K.SetValue('Many', [string[]]('a', 'b'), 'MultiString'); $K.Close()
        $Said = & $Go5 'Detect.ps1';    Check 'Real short: the key is found' ($Said -like 'Not compliant: the key*still there|1') $Said
        $Said = & $Go5 'Remediate.ps1'; Check 'Real short: the key is removed' ($Said -eq 'Fixed|0' -and -not $Hk.OpenSubKey("$Real5\Whole it's")) $Said
        $Said = & $Go5 'Detect.ps1';    Check 'Real short: then it is compliant' ($Said -eq 'Compliant|0') $Said
        $Said = & $Go5 'Remediate.ps1'; Check 'Real short: the fix can run twice' ($Said -eq 'Fixed|0') $Said
        $Said = & $Go5 'Undo.ps1'; $K = $Hk.OpenSubKey("$Real5\Whole it's\Sub"); $Back5 = if ($K) { "$($K.GetValue('test')) $($K.GetValue('Many') -join ',')"; $K.Close() }
        Check 'Real short: undo puts the key back' ($Said -eq 'Put back 1 registry items|0' -and $Back5 -eq 'one a,b') "$Said / $Back5"
        New-Task 'Real short values' 'Pair' $Jobs3 ''; $Task.Undo = $false
        Set-TaskItem -1 (New-RegItem "HKCU\$Real5" 'Number' '0x80000000' 'DWORD (number)' 'Add or change a value'); Set-TaskItem -1 (New-RegItem "HKCU\$Real5" 'Words' "it's" 'String' 'Add or change a value'); Set-TaskItem -1 (New-RegItem "HKCU\$Real5" 'test' '' 'String' 'Remove a value')
        $K = $Hk.CreateSubKey($Real5); $K.SetValue('test', ''); $K.SetValue('Number', '-2147483648'); $K.Close()
        $Said = & $Go5 'Detect.ps1';    Check 'Real short: every wrong value is found, and the wrong type too' ($Said -like 'Not compliant:*Number*Words*test*|1') $Said
        $Said = & $Go5 'Remediate.ps1'; $K = $Hk.OpenSubKey($Real5); $Back5 = "$($K.GetValueKind('Number')) $($K.GetValue('Number')) $($K.GetValue('Words')) $('test' -in $K.GetValueNames())"; $K.Close()
        Check 'Real short: the values are put right' ($Said -eq 'Fixed|0' -and $Back5 -eq "DWord -2147483648 it's False") "$Said / $Back5"
        $Said = & $Go5 'Detect.ps1';    Check 'Real short: the values are then compliant' ($Said -eq 'Compliant|0') $Said
    } finally {
        $Hk.DeleteSubKeyTree($Real5, $false)
        Get-ChildItem (Join-Path $env:LOCALAPPDATA 'MERO\Undo') -Filter 'Real-short-*.reg' -ErrorAction SilentlyContinue | Remove-Item -Force
        foreach ($Left in Get-ChildItem 'HKCU:\Software\MERO-Deploy\Undo' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like 'Real-short-*' }) { Remove-Item -LiteralPath $Left.PSPath -Recurse -Force }
    }
}
$script:Task = $null

# Opened twice
$Cmd3 = [IO.File]::ReadAllText((Join-Path (Split-Path $Template) 'MERO-Deploy-Studio.cmd'))
Check 'A second copy gets its own error file, so it can say Studio is already running' ($Cmd3 -match 'error-%RANDOM%\.txt' -and $StudioText -match "Local\\MERO\.DeployStudio" -and $StudioText -match 'already running')

Remove-Item -LiteralPath $Temp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "`n$script:Good passed, $script:Bad failed"
exit [int]($script:Bad -gt 0)
