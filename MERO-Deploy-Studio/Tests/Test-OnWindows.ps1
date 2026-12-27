<#
.SYNOPSIS
    Real tests for MERO Deploy Studio, on a Windows PC you can throw away
.DESCRIPTION
    Unlike Test-Studio.ps1, nothing here is made up. It really installs, upgrades and removes two small made-up
    apps (Tests\Real), changes permissions, and writes to the registry and to C:\Windows\Logs\Software.
    So it only runs on GitHub's Windows machine, or with -Force in Windows Sandbox or a test PC. Run as administrator.
    Exits with 1 if anything failed. Lines that start INFO are for reading, and do not count.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Version:        1.0
#>
param([string]$Root = (Split-Path $PSScriptRoot), [switch]$Force)
if ($env:GITHUB_ACTIONS -ne 'true' -and -not $Force) { Write-Host 'This really installs and removes apps. Use -Force, and only on a PC you can throw away.'; exit 1 }
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Drawing    # Studio loads it when it starts, to check the logo
$script:Bad = $script:Good = 0
function Check($Name, $Is, $Saw) { if ($Is) { $script:Good++; Write-Host "PASS  $Name" } else { $script:Bad++; Write-Host "FAIL  $Name" -ForegroundColor Red; if ($Saw) { Write-Host "      Saw: $Saw" } } }
"INFO  PowerShell $($PSVersionTable.PSVersion), $([Environment]::OSVersion.VersionString), as $([Security.Principal.WindowsIdentity]::GetCurrent().Name), session $((Get-Process -Id $PID).SessionId)"

# Studio's own functions, loaded the way Test-Studio.ps1 does
$T    = Join-Path $Root 'Template'
$Need = '$Shared', '$Matching', '$OldCommon', '$OldRemoval', '$UserRemoval', '$Detect', '$DetectGone', '$SandboxTest', '$Slots', '$Jobs', '$Own', '$Junk', '$NameFormat', '$RunFile', '$Rows', '$Intune', '$Main', '$MsiTrouble'
$Tree = [Management.Automation.Language.Parser]::ParseFile((Join-Path $T 'MERO-Deploy-Studio.ps1'), [ref]$null, [ref]$null).EndBlock.Statements
$Load = foreach ($Part in $Tree) {
    if ($Part.Extent.Text -match '^# ---- Start') { break }
    if ($Part -is [Management.Automation.Language.FunctionDefinitionAst] -or "$($Part.Left)" -in $Need -or $Part.Extent.Text -match '^(foreach \(\$Part in|\. \(\[scriptblock\])') { $Part.Extent.Text }
}
$W = Join-Path $env:SystemDrive 'MERO-Real'
Remove-Item $W -Recurse -Force -ErrorAction SilentlyContinue; $null = New-Item $W -ItemType Directory
$PSScriptRootWas = $PSScriptRoot
$Functions = Join-Path $T 'Functions.ps1'    # beside the template, so $PSScriptRoot in it is right
[IO.File]::WriteAllText($Functions, ($Load -join "`r`n"))
. $Functions
Remove-Item $Functions
$In   = Join-Path $PSScriptRootWas 'Real'
$Logs = "$env:windir\Logs\Software"
$Word = 'Zq7Hush'    # stands in for a password
function Go($Pack, $Mode = 'Install', $Edit, [switch]$Loud) {
    $File = (Get-ChildItem -LiteralPath $Pack -Filter 'MERO-Deploy-*.ps1').FullName
    if ($Edit) { Write-Script $File $Edit }
    $global:LASTEXITCODE = $null
    $More = @{ Mode = $Mode }; if (-not $Loud) { $More.Silent = $true }
    $Out = (& $File @More *>&1 | ForEach-Object { "$_" }) -join "`n"
    [pscustomobject]@{ Exit = $LASTEXITCODE; Text = $Out }
}
function Det($Pack) { $global:LASTEXITCODE = $null; $Out = & (Join-Path (Split-Path $Pack) 'Detection\Detect.ps1'); "$Out|$LASTEXITCODE" }
function Fails { (@($Rows | Where-Object { $_.State -eq 'FAIL' } | ForEach-Object { $_.Text }) -join ' | ') }

# ---- An .msi ----
$Msi1 = Join-Path $In 'fabrikam-1.0.0.msi'; $Msi2 = Join-Path $In 'fabrikam-2.0.0.msi'
$M1 = Get-Suggestion $Msi1
Check 'The .msi is read: name, version and vendor' ($M1.AppName -eq 'Fabrikam Viewer' -and "$($M1.Version)" -like '1.0*' -and $M1.Vendor -eq 'Fabrikam') "$($M1.AppName) / $($M1.Version) / $($M1.Vendor)"
$Again = foreach ($Time in 1..20) { (Get-Suggestion $Msi1).Vendor }
Check 'The .msi can be read 20 times in a row, with nothing hidden' (@($Again | Where-Object { $_ -eq 'Fabrikam' }).Count -eq 20 -and -not $MsiTrouble) "$($Again -join ',') / $MsiTrouble"
$M1.CloseApps = 'fabviewer'; $M1.UninstallArgs = '/S'
$P1 = New-Package $Msi1 $M1 $W
$M2 = Get-Suggestion $Msi2; $M2.CloseApps = 'fabviewer'; $M2.UninstallArgs = '/S'
$P2 = New-Package $Msi2 $M2 $W
$Folder = $P1; $Rows.Clear(); Test-Script (Get-ChildItem -LiteralPath $P1 -Filter 'MERO-Deploy-*.ps1')
Check 'A new .msi package passes Check package' (-not (Fails)) (Fails)
$R = Go $P1
Check 'The .msi 1.0 installs' ($R.Exit -eq 0 -and (Det $P1) -eq 'confirmed|0') "$($R.Exit) $(Det $P1) $($R.Text)"
Check 'Detection for 2.0 says not yet' ((Det $P2) -eq '|1') (Det $P2)
$R = Go $P2
Check 'The .msi 2.0 replaces 1.0' ($R.Exit -eq 0 -and (Det $P2) -eq 'confirmed|0' -and @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' | Where-Object { $_.DisplayName -eq 'Fabrikam Viewer' }).Count -eq 1) "$($R.Exit) $($R.Text)"
$R = Go $P1
Check 'The .msi 1.0 does not go back over 2.0' ($R.Exit -eq 0 -and (Det $P2) -eq 'confirmed|0') "$($R.Exit) $($R.Text)"
$Full = Join-Path $Logs 'Fabrikam_Viewer_msi.log'
Check 'With ordinary settings there is a full .msi log' ((Test-Path $Full) -and (Get-Item $Full).Length -gt 1000)
$R = Go $P2 Uninstall
Check 'The .msi uninstalls' ($R.Exit -eq 0 -and (Det $P2) -eq '|1') "$($R.Exit) $($R.Text)"

# ---- A transform, and a setting that has to stay out of the logs ----
$Mst = Join-Path $W 'dark.mst'
try { New-MsiTransform $Msi1 "THEME=$Word" $Mst } catch { "INFO  $_" }
Check 'A transform is made' (Test-Path $Mst)
Check 'The transform fits the .msi' ([bool](Test-MsiTransform $Msi1 $Mst))
$M3 = Get-Suggestion $Msi1; $M3.CloseApps = 'fabviewer'; $M3.InstallArgs = "THEME=$Word INSTALLLEVEL=1"
$P3 = New-Package $Msi1 $M3 (Join-Path $W 'Secret')
Remove-Item $Full -Force -ErrorAction SilentlyContinue
$R = Go $P3
Check 'An .msi with a setting it does not know installs, and the setting arrives' ($R.Exit -eq 0 -and (Get-ItemProperty 'HKLM:\SOFTWARE\Fabrikam\Viewer' -ErrorAction SilentlyContinue).Theme -eq $Word) "$($R.Exit) $($R.Text)"
Check 'Then there is no .msi log, and the setting shows as ***' (-not (Test-Path $Full) -and $R.Text -match 'No \.msi log' -and $R.Text -match '\*\*\*' -and $R.Text -notmatch $Word) $R.Text
$Folder = $P3; $Rows.Clear(); Test-Script (Get-ChildItem -LiteralPath $P3 -Filter 'MERO-Deploy-*.ps1')
Check 'Check package does not show it either' (-not (Fails) -and "$($Rows.Text)" -notmatch $Word -and "$($Rows.Text)" -match '\*\*\*') (Fails)
$null = Go $P3 Uninstall

# ---- An .exe ----
$Key  = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Contoso'
$Exe1 = Join-Path $W 'contoso[1].exe'; Copy-Item -LiteralPath (Join-Path $In 'contoso-1.0.0.exe') -Destination $Exe1
$E = Get-Suggestion $Exe1
Check 'The .exe is recognised as NSIS, with /S' ($E.InstallArgs -eq '/S') "$($E.InstallArgs)"
$E.AppName = 'Contoso'; $E.Vendor = 'Contoso'; $E.Version = '1.0.0'; $E.CloseApps = 'nosuchapp'; $E.UninstallArgs = '/S'; $E.InstallArgs = "/S /p $Word -p$Word SITE=$Word"
$X1 = New-Package $Exe1 $E $W
$R = Go $X1
Check 'An .exe with [1] in its name, and a password on its command line, installs' ($R.Exit -eq 0 -and (Get-ItemProperty $Key -ErrorAction SilentlyContinue).DisplayVersion -eq '1.0.0') "$($R.Exit) $($R.Text)"
$Dir = "$env:ProgramFiles\Contoso"
icacls $Dir /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null
$R = Go $X1 Uninstall
Check 'An uninstaller that ordinary users can change is not run' ($R.Exit -ne 0 -and $R.Text -match 'Not run' -and (Test-Path $Key)) "$($R.Exit) $($R.Text)"
icacls $Dir /remove:g '*S-1-5-32-545' | Out-Null
$E2 = @{} + $E; $E2.Version = '2.0.0'; $E2.InstallArgs = '/S'
$X2 = New-Package (Join-Path $In 'contoso-2.0.0.exe') $E2 $W
$R = Go $X2
Check 'The .exe 2.0 removes 1.0 first, with its own uninstaller' ($R.Exit -eq 0 -and $R.Text -match 'Removing: Contoso \[1\.0\.0\]' -and (Get-ItemProperty $Key).DisplayVersion -eq '2.0.0') "$($R.Exit) $($R.Text)"
$R = Go $X2 Uninstall
Check 'The .exe uninstalls' ($R.Exit -eq 0 -and -not (Test-Path $Key)) "$($R.Exit) $($R.Text)"

# ---- The logs ----
$All = @(Get-ChildItem $Logs -File)
$Hit = @($All | Where-Object { [IO.File]::ReadAllText($_.FullName) -match $Word })
Check 'The password is in no log file' ($All.Count -ge 2 -and -not $Hit) "$($All.Name -join ', ') / in: $($Hit.Name -join ', ')"
$Who = @($All | ForEach-Object { (Get-Acl -LiteralPath $_.FullName).Access | ForEach-Object { "$($_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]))" } } | Sort-Object -Unique)
Check 'Only Windows and administrators can read the logs' ($Who -and -not ($Who | Where-Object { $_ -notin 'S-1-5-18', 'S-1-5-32-544' })) ($Who -join ', ')

# ---- Deleting folders, with real permissions and links ----
$Text = [IO.File]::ReadAllText((Join-Path $T 'MERO-Deploy-App.ps1'))
$AppName = 'Contoso'; $TrustOpenFolder = $false; $CloseApps = 'PING'
. ([scriptblock]::Create($Text.Substring($Text.IndexOf('function Test-Open('), $Text.IndexOf('function Remove-App(') - $Text.IndexOf('function Test-Open(')) + $Text.Substring($Text.IndexOf('# ---- For every user on the PC'), $Text.IndexOf('$Window = @') - $Text.IndexOf('# ---- For every user on the PC'))))
$Y = "$env:ProgramData\MERO-Real"; $Victim = "$Y\Victim"
$null = New-Item "$Y\App\sub", "$Y\App\empty", $Victim -ItemType Directory -Force
[IO.File]::WriteAllText("$Victim\keep.txt", 'keep'); [IO.File]::WriteAllText("$Y\App\sub\ro.txt", 'x'); [IO.File]::SetAttributes("$Y\App\sub\ro.txt", 'ReadOnly,Hidden')
$null = New-Item "$Y\App\jump" -ItemType Junction -Value $Victim
$Deep = "\\?\$Y\App\$('d' * 120)\$('e' * 120)\$('f' * 60)"; [void][IO.Directory]::CreateDirectory($Deep); [IO.File]::WriteAllText("$Deep\x.txt", 'x')
$Out = (Remove-Folder "$Y\App" *>&1 | ForEach-Object { "$_" }) -join ' '
Check 'A folder with a link, a read-only file and a very long path goes, and what the link points to stays' (-not (Test-Path "$Y\App") -and (Test-Path "$Victim\keep.txt") -and $Out -like 'Removed*') $Out
$null = New-Item "$Y\Trap" -ItemType Junction -Value $Victim
$Out = (Remove-Folder "$Y\Trap" *>&1 | ForEach-Object { "$_" }) -join ' '
Check 'If the folder is itself a link, only the link goes' (-not (Test-Path "$Y\Trap") -and (Test-Path "$Victim\keep.txt")) $Out
Check 'Nothing is left in the hidden folder' (-not (Get-ChildItem $Private -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^[0-9a-f]{8}-' })) ((Get-ChildItem $Private -Force).Name -join ', ')
$null = New-Item "$Y\Open\App" -ItemType Directory -Force; [IO.File]::WriteAllText("$Y\Open\App\a.txt", 'x')
icacls "$Y\Open" /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null
$Out = (Remove-Folder "$Y\Open\App" *>&1 | ForEach-Object { "$_" }) -join ' '
Check 'A folder is not deleted if ordinary users can change the folder above it' ((Test-Path "$Y\Open\App\a.txt") -and $Out -like 'WARNING*') $Out
$null = New-Item "$Y\Pin" -ItemType Directory; $Pin = Set-Pin "$Y\Pin"
$Moved = try { [IO.Directory]::Move("$Y\Pin", "$Y\Pin2"); $true } catch { $false }
$Gone  = try { [IO.File]::Delete($Pin.Name); -not (Test-Path $Pin.Name) } catch { $false }
Check 'A held folder cannot be moved, and its file cannot be deleted' ($Pin -and -not $Moved -and -not $Gone)
$Pin.Dispose()
Check 'It is let go afterwards' (-not (Get-ChildItem "$Y\Pin" -Force))

# ---- Every user: copy, remove, registry ----
$Src = Join-Path $W 'src dir'; $null = New-Item "$Src\sub" -ItemType Directory -Force; [IO.File]::WriteAllText("$Src\sub\s.ini", 'v1'); [IO.File]::WriteAllText("$Src\top.ini", 'v1')
$Out = (Copy-ToUsers $Src 'AppData\Roaming\App One' *>&1 | ForEach-Object { "$_" }) -join ' '
$Stub = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\MERO-Contoso-Copy-*' -ErrorAction SilentlyContinue).StubPath
if ($Stub) { cmd.exe /d /c "$Stub" | Out-Null }
Check 'A copy for every user lands in the profile at sign-in' ((Test-Path "$env:USERPROFILE\AppData\Roaming\App One\src dir\sub\s.ini") -or (Test-Path "$env:USERPROFILE\AppData\Roaming\App One\sub\s.ini")) "$Out / $Stub / $((Get-ChildItem "$env:USERPROFILE\AppData\Roaming\App One" -Recurse -ErrorAction SilentlyContinue).FullName -join ', ')"
$Out = (Remove-FromUsers 'AppData\Roaming\App One' *>&1 | ForEach-Object { "$_" }) -join ' '
$Stub = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\MERO-Contoso-Remove-*' -ErrorAction SilentlyContinue).StubPath
if ($Stub) { cmd.exe /d /c "$Stub" | Out-Null }
Check 'A removal for every user takes it out of the profile' (-not (Test-Path "$env:USERPROFILE\AppData\Roaming\App One")) "$Out / $Stub"
$Out = (Set-UserReg 'Software\Con"t' 'A\' 'say "hi"\' *>&1 | ForEach-Object { "$_" }) -join ' '
$Stub = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\MERO-Contoso-SoftwareCon*' -ErrorAction SilentlyContinue).StubPath
if ($Stub) { cmd.exe /d /c "$Stub" | Out-Null }
$Got = (Get-ItemProperty 'HKCU:\Software\Con"t' -ErrorAction SilentlyContinue).'A\'
Check 'A registry value for every user, with quotes and backslashes in it, arrives whole' ($Got -eq 'say "hi"\') "$Got / $Out / $Stub"
$Tasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'MERO-*' })
"INFO  Scheduled tasks left behind: $(if ($Tasks) { $Tasks.TaskName -join ', ' } else { 'none' })"

# ---- The warning: a real window, opened by a real scheduled task, with something standing in for the person ----
$Me = "$([Security.Principal.WindowsIdentity]::GetCurrent().User)"
function Watch([switch]$Press) {    # looks on from another process: who may read the warning and what it was told, and answers Defer if asked to
    Start-Job -ArgumentList $Private, $Press.IsPresent {
        param($Private, $Press)
        $Seen = @{ Answers = @(); Folder = @(); File = @(); Task = ''; Pressed = $false; Left = '' }
        $End  = (Get-Date).AddSeconds(70)
        while ((Get-Date) -lt $End) {
            $Dir = Get-ChildItem $Private -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path "$($_.FullName)\Warning.ps1" } | Select-Object -First 1
            if (-not $Dir) { if ($Seen.Answers -contains 'S') { break }; Start-Sleep -Milliseconds 300; continue }
            $Now = try { "$(Get-Content "$($Dir.FullName)\Answer.txt" -ErrorAction Stop)".Trim() } catch { '' }
            if ($Now -and $Seen.Answers -notcontains $Now) { $Seen.Answers += $Now }
            if (-not $Seen.Folder) {
                $Seen.Folder = @((Get-Acl $Dir.FullName).Access | ForEach-Object { "$($_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]))" } | Sort-Object -Unique)
                $Seen.File   = @((Get-Acl "$($Dir.FullName)\Answer.txt").Access | Where-Object { $_.FileSystemRights -match 'Write|Modify|FullControl' } | ForEach-Object { "$($_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]))" } | Sort-Object -Unique)
            }
            if (-not $Seen.Task) {    # the task is made a moment after the folder
                $Task = Get-ScheduledTask "MERO-Deploy-Warning-$($Dir.Name)" -ErrorAction SilentlyContinue
                if ($Task) { $Seen.Task = "$($Task.Principal.UserId)|$($Task.Principal.LogonType)|$($Task.Principal.GroupId)" }
            }
            if (-not $Seen.Left) { $Seen.Left = "$((Get-Content "$($Dir.FullName)\Config.json" -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json).DefersLeft)" }
            if ($Now -eq 'S' -and $Press -and -not $Seen.Pressed) { Set-Content "$($Dir.FullName)\Answer.txt" 1; $Seen.Pressed = $true }    # what the Defer button writes. The window is on that person's desktop, where this test cannot click
            Start-Sleep -Milliseconds 300
        }
        $Seen
    }
}
function Ping { Start-Process ping.exe '-n 300 127.0.0.1' -WindowStyle Hidden -PassThru }
$Ping = Ping; Start-Sleep 2
$Open = @(Get-Owner)
Check 'The person who has the app open is found' ($Open.Count -eq 1 -and $Open[0] -eq $Me) "$($Open -join ', ') / me: $Me / session $((Get-Process -Id $PID).SessionId)"
$E3 = @{} + $E; $E3.CloseApps = 'PING'; $E3.InstallArgs = '/S'
$X3 = New-Package (Join-Path $In 'contoso-1.0.0.exe') $E3 (Join-Path $W 'Warn')
Remove-Item 'HKLM:\SOFTWARE\MERO-Deploy\Contoso' -Recurse -Force -ErrorAction SilentlyContinue

$Job = Watch -Press
$R = Go $X3 Install @{ WarnSeconds = '40'; MaxDefers = '3'; DoneSeconds = '5' } -Loud
$Saw = $Job | Wait-Job -Timeout 90 | Receive-Job
"INFO  First warning. Answer file went: $($Saw.Answers -join ' > '). Deferrals offered: $($Saw.Left). Task runs as: $($Saw.Task). May open the folder: $($Saw.Folder -join ', '). May write the answer: $($Saw.File -join ', ')"
$R.Text -split "`n" | Where-Object { $_ -notmatch '^\*+$|ranscript' } | Select-Object -Last 8 | ForEach-Object { "INFO      $_" }
Check 'The warning window really opens on the desktop of the person with the app open' ($Saw.Answers -contains 'S' -and $Saw.Left -eq '3') "$($Saw.Answers -join '>') / $($Saw.Left)"
Check 'Its task runs as that person alone, and only while they are signed in' ($Saw.Task -eq "$env:USERNAME|Interactive|") $Saw.Task
Check 'Only that person, Windows and administrators can open it or answer it' ($Saw.Folder -and -not (@($Saw.Folder) + @($Saw.File) | Where-Object { $_ -notin 'S-1-5-18', 'S-1-5-32-544', $Me })) "$($Saw.Folder -join ', ') / $($Saw.File -join ', ')"
Check 'An answer of Defer leaves the app open, installs nothing and is counted' ($Saw.Pressed -and -not $Ping.HasExited -and -not (Test-Path $Key) -and $R.Text -match 'The user deferred \(1 of 3\)' -and (Get-ItemProperty 'HKLM:\SOFTWARE\MERO-Deploy\Contoso' -ErrorAction SilentlyContinue).Defers -eq 1) "$($R.Exit) pressed: $($Saw.Pressed) $($R.Text)"

$Job = Watch
$R = Go $X3 Install @{ WarnSeconds = '15'; MaxDefers = '3'; DoneSeconds = '5' } -Loud
$Saw = $Job | Wait-Job -Timeout 90 | Receive-Job
"INFO  Second warning. Answer file went: $($Saw.Answers -join ' > '). Deferrals offered: $($Saw.Left)"
Check 'The second warning offers 2 deferrals' ($Saw.Left -eq '2') $Saw.Left
Check 'When the countdown ends the app is closed and the install goes on' ($Saw.Answers -contains 'C' -and $Ping.HasExited -and $R.Exit -eq 0 -and (Get-ItemProperty $Key -ErrorAction SilentlyContinue).DisplayVersion -eq '1.0.0') "$($R.Exit) $($Saw.Answers -join '>') $($R.Text)"
Check 'Afterwards the count is cleared, and no task or file is left behind' (-not (Test-Path 'HKLM:\SOFTWARE\MERO-Deploy\Contoso') -and -not (Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'MERO-Deploy-Warning-*' }) -and -not (Get-ChildItem $Private -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path "$($_.FullName)\Warning.ps1" })) ((Get-ScheduledTask | Where-Object { $_.TaskName -like 'MERO*' }).TaskName -join ', ')
Stop-Process -Id $Ping.Id -Force -ErrorAction SilentlyContinue
$null = Go $X3 Uninstall
Get-Job | Remove-Job -Force

# ---- Who can change the package folder ----
"INFO  Other people can change $W : $(Test-Shared (Join-Path $W 'x.ps1'))"
$Lock = Join-Path $W 'Locked'; $null = New-Item $Lock -ItemType Directory
icacls $Lock /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
icacls $W /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null
Check 'A folder that ordinary users can change is noticed' (Test-Shared (Join-Path $W 'x.ps1'))

Remove-Item $W, $Y -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "`n$script:Good passed, $script:Bad failed"
exit [int]($script:Bad -gt 0)
