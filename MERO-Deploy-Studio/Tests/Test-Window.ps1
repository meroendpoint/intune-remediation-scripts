<#
.SYNOPSIS
    Opens every window of MERO Deploy Studio and presses its buttons
.DESCRIPTION
    Runs Studio's real window on Windows PowerShell 5.1, in a copy of Studio so nothing here is changed.
    It opens a package, a folder of packages, the messages, the questions and the script editor, in light and dark,
    presses the buttons the way a person would, tries the awkward cases (unsaved changes, broken and missing
    packages, long and odd names, small windows), and saves a picture of each window to -Pictures.
    Nothing is installed. It only runs on GitHub's Windows machine, or with -Force.
    Exits with 1 if anything failed.
.NOTES
    Company:        MERO Corporation
    Author:         MERO Endpoint
    Version:        2.1
#>
param([string]$Root = (Split-Path $PSScriptRoot), [string]$Pictures = (Join-Path $env:TEMP 'MERO-Pictures'), [switch]$Force)
if ($env:GITHUB_ACTIONS -ne 'true' -and -not $Force) { Write-Host 'This opens windows and presses their buttons by itself. Use -Force.'; exit 1 }
$ErrorActionPreference = 'Continue'
$script:LabBad = $script:LabGood = 0
function Check($Name, $Is, $Saw) { if ($Is) { $script:LabGood++; Write-Host "PASS  $Name" } else { $script:LabBad++; Write-Host "FAIL  $Name" -ForegroundColor Red; if ($Saw) { Write-Host "      Saw: $Saw" } } }
"INFO  PowerShell $($PSVersionTable.PSVersion), $([Threading.Thread]::CurrentThread.GetApartmentState()), session $((Get-Process -Id $PID).SessionId)"

# A copy of Studio whose last line, the one that shows the window and waits, is taken off
$LabDir = Join-Path $env:TEMP "MERO-Window-$PID"
Remove-Item $LabDir, $Pictures -Recurse -Force -ErrorAction SilentlyContinue
$null = New-Item $LabDir, $Pictures, (Join-Path $LabDir 'Packages') -ItemType Directory -Force
Copy-Item (Join-Path $Root 'Template') $LabDir -Recurse
$LabCode = [IO.File]::ReadAllText((Join-Path $LabDir 'Template\MERO-Deploy-Studio.ps1'))
$LabCut  = $LabCode.IndexOf('# ---- Run ----')
Check 'Studio ends by showing its window' ($LabCut -gt 0 -and $LabCode.Substring($LabCut) -match '^# ---- Run ----\s+\[void\]\$UI\.Window\.ShowDialog\(\)\s*$')
$LabFile = Join-Path $LabDir 'Template\Studio-Test.ps1'
[IO.File]::WriteAllText($LabFile, $LabCode.Substring(0, $LabCut))
'{ "Look": "light" }' | Set-Content (Join-Path $LabDir 'Template\Studio.json')
try { . $LabFile } catch { Check 'Studio builds its window' $false "$_ $($_.ScriptStackTrace)"; exit 1 }
Check 'Studio builds its window' ($UI.Window -is [Windows.Window])

function Parts($Top) {    # everything drawn inside a window
    $Top
    for ($Num = 0; $Num -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($Top); $Num++) { Parts ([Windows.Media.VisualTreeHelper]::GetChild($Top, $Num)) }
}
function Words($Top) { (@(Parts $Top | Where-Object { $_ -is [Windows.Controls.TextBlock] -or $_ -is [Windows.Controls.TextBox] } | ForEach-Object { $_.Text }) -join "`n") }
function Has($All, $Some) { ($All -replace '\r').Contains("$Some" -replace '\r') }
function Press($Top, $Text) {    # presses the button with these words, true if there was one that could be pressed
    $One = @(Parts $Top | Where-Object { $_ -is [Windows.Controls.Primitives.ButtonBase] -and "$($_.Content)" -eq $Text -and $_.IsEnabled })[0]
    if ($One) { $One.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))); $true } else { $false }
}
function Hit($Top, $Uid) {    # presses the button that does this, true if there was one that could be pressed
    $One = @(Parts $Top | Where-Object { $_ -is [Windows.Controls.Primitives.ButtonBase] -and $_.Uid -eq $Uid -and $_.IsEnabled })[0]
    if ($One) { Click $One; $true } else { $false }
}
function Click($One) { $One.RaiseEvent((New-Object Windows.RoutedEventArgs ([Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }
function Tint($To) { if ($Look -ne $To) { Click $UI.Theme; Rest } }
function Feet { (@(Parts $UI.Foot | Where-Object { $_ -is [Windows.Controls.Button] } | ForEach-Object { "$($_.Content)$(if (-not $_.IsEnabled) { ' (grey)' })" }) -join ', ') }
function Cut {    # buttons and words that stick out of the window or are squeezed out
    $Wide = $UI.Root.ActualWidth
    foreach ($One in @(Parts $UI.Root) | Where-Object { ($_ -is [Windows.Controls.Button] -or $_ -is [Windows.Controls.RadioButton]) -and $_.IsVisible }) {
        $At = $One.TransformToAncestor($UI.Root).Transform((New-Object Windows.Point 0, 0))
        if ($At.X -lt -0.5 -or $At.X + $One.ActualWidth -gt $Wide + 0.5) { "$($One.Uid)$($One.Content) at $([int]$At.X)+$([int]$One.ActualWidth) of $([int]$Wide)" }
    }
    if ($UI.Title.ActualWidth -gt $UI.Path.TransformToAncestor($UI.Root).Transform((New-Object Windows.Point 0, 0)).X) { 'the title runs over the path' }
}
function Rest($Time = 250) { $Until = (Get-Date).AddMilliseconds($Time); do { Wait-Window; Start-Sleep -Milliseconds 20 } while ((Get-Date) -lt $Until) }
function Snap($Top, $Name) {    # a picture of what is in a window
    $Draw = $Top.Content
    $Draw.UpdateLayout()
    $Wide = $Draw.ActualWidth + $Draw.Margin.Left + $Draw.Margin.Right; $High = $Draw.ActualHeight + $Draw.Margin.Top + $Draw.Margin.Bottom
    $Map = New-Object Windows.Media.Imaging.RenderTargetBitmap ([int]($Wide * 1.5)), ([int]($High * 1.5)), 144, 144, ([Windows.Media.PixelFormats]::Pbgra32)
    $Back = New-Object Windows.Media.DrawingVisual
    $Pen  = $Back.RenderOpen(); $Pen.DrawRectangle($Top.Background, $null, (New-Object Windows.Rect 0, 0, $Wide, $High)); $Pen.Close()
    $Map.Render($Back); $Map.Render($Draw)
    $Png = New-Object Windows.Media.Imaging.PngBitmapEncoder
    $Png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($Map))
    $Out = [IO.File]::Create((Join-Path $Pictures "$Name.png")); $Png.Save($Out); $Out.Close()
}
function Later([scriptblock]$Do) {    # runs $Do on the next window that opens, then makes sure that window is closed
    $script:LabDo = $Do
    $Clock = New-Object Windows.Threading.DispatcherTimer
    $Clock.Interval = [TimeSpan]::FromMilliseconds(700)
    $Clock.Add_Tick({
        $this.Stop()
        $Box = @($Open)[-1]
        if ($Box -eq $UI.Window) { $script:LabBad++; Write-Host 'FAIL  A window was expected and did not open' -ForegroundColor Red; return }
        try { & $LabDo $Box } catch { $script:LabBad++; Write-Host "FAIL  $_ $($_.ScriptStackTrace)" -ForegroundColor Red }
        if ($Box.IsVisible) { $Box.Close() }
        if ($Box.IsVisible) { foreach ($Word in 'No', 'Cancel', 'OK') { if ($Box.IsVisible) { [void](Press $Box $Word) } } }
    })
    $Clock.Start()
}

# If a window is left open for 8 seconds nobody is going to answer it, so say so, close it and carry on
$LabDog = New-Object Windows.Threading.DispatcherTimer
$LabDog.Interval = [TimeSpan]::FromSeconds(1)
$script:LabWait = 0
$LabDog.Add_Tick({
    $Box = @($Open)[-1]
    if ($Box -eq $UI.Window -or $Box -ne $LabBox) { $script:LabBox = $Box; $script:LabWait = 0; return }
    if (++$script:LabWait -lt 8) { return }
    $script:LabBad++; Write-Host "FAIL  A window nobody expected: $((Words $Box) -replace '\s+', ' ')" -ForegroundColor Red
    $script:LabWait = 0
    foreach ($Word in 'No', 'Cancel', 'OK') { if ($Box.IsVisible) { [void](Press $Box $Word) } }
    if ($Box.IsVisible) { $Box.Close() }
})
$LabDog.Start()

# ---- Two packages to look at ----
$LabReal = Join-Path $PSScriptRoot 'Real'
$LabSet = Get-Suggestion (Join-Path $LabReal 'contoso-2.0.0.exe'); foreach ($LabKey in @{ Vendor = 'Contoso'; AppName = 'Contoso'; Version = '2.0.0'; Arch = 'x64' }.GetEnumerator()) { if (-not $LabSet[$LabKey.Key]) { $LabSet[$LabKey.Key] = $LabKey.Value } }
$LabSet.CloseApps = 'contoso'; $LabSet.InstallArgs = '/S /LICENSEKEY=AAAA-BBBB-CCCC-DDDD'
$LabOne = New-Package (Join-Path $LabReal 'contoso-2.0.0.exe') $LabSet (Join-Path $LabDir 'Packages')
$LabSet = Get-Suggestion (Join-Path $LabReal 'fabrikam-2.0.0.msi'); $LabSet.CloseApps = 'fabviewer'
$LabTwo = New-Package (Join-Path $LabReal 'fabrikam-2.0.0.msi') $LabSet (Join-Path $LabDir 'Packages')

# ---- The main window ----
$UI.Window.Show(); Rest 600
$UI.Window.Width = 1280; $UI.Window.Height = 840; Rest
"INFO  The window is $($UI.Window.ActualWidth) x $($UI.Window.ActualHeight), on a screen of $([Windows.SystemParameters]::PrimaryScreenWidth) x $([Windows.SystemParameters]::PrimaryScreenHeight)"
$LabStops = 'Edit', 'Check', 'Test', 'Wrap', 'Intune'
$LabSaw = Words $UI.Window
Check 'It opens on the welcome page' ($LabSaw -match 'Start with an installer' -and $LabSaw -match 'Make a new package' -and $LabSaw -match 'Extract an installer|Check a folder') $LabSaw
Check 'With no package open, no stop can be pressed' (-not @($LabStops | Where-Object { $UI["Stop$_"].IsEnabled }) -and (Feet) -eq '')
Check 'The bottom line says which Studio this is' ($UI.Status.Text -match '^Studio \d+\.\d+\. Nothing is installed') $UI.Status.Text
Check 'Nothing is cut off on the welcome page' (-not (Cut)) ((Cut) -join ' | ')
$LabRows = @(Parts $UI.Body | Where-Object { $_ -is [Windows.Controls.Button] -and $_.Uid -like 'more:*' })
Check 'The jobs that need no package are one card, each with its icon and a line about it' ($LabRows.Count -eq 4 -and -not @($LabRows | Where-Object { @(Parts $_ | Where-Object { $_ -is [Windows.Controls.TextBlock] -and $_.Text }).Count -lt 3 })) $LabRows.Count
Snap $UI.Window '1-welcome-light'; Tint 'dark'; Snap $UI.Window '1-welcome-dark'; Tint 'light'
$UI.Window.Width = 960; $UI.Window.Height = 560; Rest; Snap $UI.Window '1-welcome-small'; $UI.Window.Width = 1280; $UI.Window.Height = 840; Rest

Open-Made $LabOne; Rest 500
$LabSaw = Words $UI.Body
$LabN = @{}; foreach ($LabS in 'PASS', 'WARN', 'FAIL') { $LabN[$LabS] = @($Rows | Where-Object { $_.State -eq $LabS }).Count }
"INFO  $($LabN.PASS) passed, $($LabN.WARN) to review, $($LabN.FAIL) to fix: $(($Rows | Where-Object { $_.State -in 'WARN', 'FAIL' } | ForEach-Object { $_.Text }) -join ' | ')"
Check 'A package opens on its checks, with its name and folder on top' ($Stop -eq 'Check' -and $UI.StopCheck.Tag -eq 'on' -and $UI.Title.Text -eq "$($Pack.App) $($Pack.Version)" -and $UI.Title.Text -like 'contoso*2.0*' -and $UI.Path.Text -eq $Folder -and $Folder -like '*Package') "$Stop / $($UI.Title.Text) / $($UI.Path.Text)"
Check 'The Check stop counts what was found' ($LabN.PASS -gt 3 -and $UI.SubCheck.Text -eq $(if ($LabN.FAIL) { "$($LabN.FAIL) to fix$(if ($LabN.WARN) { ", $($LabN.WARN) to review" })" } else { "$($LabN.WARN) to review, $($LabN.PASS) passed" })) $UI.SubCheck.Text
Check 'Every check is on the page, with how to fix it' (-not @($Rows | Where-Object { -not (Has $LabSaw $_.Text) -or ($_.Fix -and -not (Has $LabSaw $_.Fix)) })) (@($Rows | Where-Object { -not (Has $LabSaw $_.Text) } | ForEach-Object { $_.Text }) -join ' | ')
Check 'It says the package was just made' ($UI.Status.Text -like 'Your package has been made*') $UI.Status.Text
Check 'A warning that names a setting has a button to the editor' (@(Parts $UI.Body | Where-Object { $_ -is [Windows.Controls.Button] -and $_.Uid -like 'edit:*' }).Count -eq @($Rows | Where-Object { $_.State -in 'WARN', 'FAIL' -and $_.Text -match '\$[A-Za-z]' }).Count)
Check 'The licence key is not on any page' (-not @(foreach ($LabS in 'Test', 'Wrap', 'Intune', 'Check') { Open-Stop $LabS; Rest 60; if ((Words $UI.Window) -match 'AAAA-BBBB') { $LabS } }))
Check 'Every stop can be pressed' (-not @($LabStops | Where-Object { -not $UI["Stop$_"].IsEnabled }))
Check 'Nothing is cut off on the checks page' (-not (Cut)) ((Cut) -join ' | ')
Snap $UI.Window '2-check-light'
$LabHit = Hit $UI.Body 'sha'; $LabClip = ''
foreach ($LabTry in 1..10) { try { $LabClip = [Windows.Clipboard]::GetText(); break } catch { Rest 200 } }    # another program can hold the clipboard for a moment
Check 'The SHA-256 can be copied from the signature warning' ($LabHit -and $LabClip -match '^[0-9A-Fa-f]{64}$' -and $LabClip -eq $Pack.Hash) $LabClip

Click $UI.Theme; Rest
Check 'Dark mode changes the colours and is remembered' ($Look -eq 'dark' -and "$($UI.Window.Background.Color)" -eq '#FF121821' -and (Get-Content $LookFile -Raw) -match 'dark' -and $UI.Theme.ToolTip -eq 'Light mode') "$Look $($UI.Window.Background.Color)"
Check 'In dark mode the words are light' ("$(@(Parts $UI.Body | Where-Object { $_ -is [Windows.Controls.TextBox] })[0].Foreground.Color)" -eq '#FFF3F4F6')
Snap $UI.Window '3-check-dark'
Tint 'light'

Click $UI.StopTest; Rest
Check 'The Test stop offers the test and the upgrade test' ((Words $UI.Body) -match 'Install, check, uninstall, check' -and @(Parts $UI.Body | Where-Object { $_.Uid -in 'test', 'upgrade' -and $_.IsEnabled -eq (-not $LabN.FAIL) }).Count -eq 2)
Snap $UI.Window '4-test-light'
Click $UI.StopWrap; Rest
Check 'The Wrap stop names the file it makes' (Has (Words $UI.Body) "$(Get-PackageName).intunewin")
Check 'Wrap can only be pressed when there is nothing to fix' (($(Feet) -match 'Wrap for Intune$') -eq (-not $LabN.FAIL)) (Feet)
Tint 'dark'; Snap $UI.Window '5-wrap-dark'; Tint 'light'
Click $UI.StopIntune; Rest
$LabSaw = Words $UI.Body
Check 'The Intune stop has every setting' ($Intune.Count -ge 5 -and -not @($Intune | Where-Object { -not (Has $LabSaw $_.Value) }) -and $UI.SubIntune.Text -eq "$($Intune.Count) settings to copy")
Check 'Before wrapping it says there is no file, and Output cannot be opened' ($UI.Status.Text -like 'There is no .intunewin*' -and (Feet) -match 'Output folder \(grey\)') "$($UI.Status.Text) / $(Feet)"
[void](Hit $UI.Body 'copy:1')
Check 'One Intune setting can be copied' ($UI.Status.Text -eq "Copied: $($Intune[1].Name)" -and [Windows.Clipboard]::GetText() -eq $Intune[1].Value) "$($UI.Status.Text) / $([Windows.Clipboard]::GetText())"
[void](Hit $UI.Foot 'copyall')
Check 'All of them can be copied' (Has ([Windows.Clipboard]::GetText()) (Get-IntuneText))
Snap $UI.Window '6-intune-light'
Tint 'dark'

# ---- Movement ----
Tint 'light'; "INFO  Animation is $(if ($Motion) { 'on' } else { 'off' }) in Windows"
$LabMoves = $Motion; $Motion = $true
Open-Stop 'Test'; $LabStart = $UI.Body.Opacity; Rest 40; $LabMid = $UI.Body.Opacity; Rest 500
Check 'A new page fades in, and ends fully shown' ($LabMid -lt 1 -and $UI.Body.Opacity -eq 1) "$LabStart $LabMid $($UI.Body.Opacity)"
Show-View; Rest 40; Check 'Drawing the same page again does not fade' ($UI.Body.Opacity -eq 1) $UI.Body.Opacity
Check 'The line is orange as far as the package has got' ($UI.Done.RenderTransform.ScaleX -eq $(if ($Fails) { 0 } elseif ($Wrapped -and -not $Wrapped.Old) { 0.75 } else { 0.25 })) $UI.Done.RenderTransform.ScaleX
$Marks.Clear(); Show-View; Rest 60; $LabMid = $UI.NodeCheck.RenderTransform.ScaleX; Rest 500
Check 'A new result grows into place, and ends at full size' ($LabMid -lt 1 -and $UI.NodeCheck.RenderTransform.ScaleX -eq 1) "$LabMid $($UI.NodeCheck.RenderTransform.ScaleX)"
$Motion = $false; Open-Stop 'Wrap'; Rest 40
Check 'With animation off, nothing moves' ($UI.Body.Opacity -eq 1) $UI.Body.Opacity
$Motion = $LabMoves; Open-Stop 'Check'; Rest

# ---- Messages ----
Later { param($Box) Snap $Box '7-question-dark'; $script:LabText = Words $Box; $Box.Close(); $script:LabStill = $Box.IsVisible; [void](Press $Box 'No') }
$LabGot = Say "Does this installer need the internet?`n`nNo is safer." 'Question' 'YesNo' 'No'
Check 'A yes or no question shows its words, cannot be closed unanswered, and gives the answer' ($LabGot -eq 'No' -and $LabText -match 'No is safer' -and $LabStill) "$LabGot / $LabStill"
Later { param($Box) $script:LabText = Words $Box; [void](Press $Box 'OK') }
Check 'A message gives OK' ((Say 'Done.') -eq 'OK' -and $LabText -match '(?m)^Done\.$')
Later { param($Box) $Box.Close() }
Check 'Closing a three-way question means Cancel' ((Say 'Save first?' 'Question' 'YesNoCancel') -eq 'Cancel')

# ---- A question form ----
Tint 'light'
$LabAns = @{ AppName = 'Contoso'; Notes = "one`r`ntwo" }
Later { param($Box) $Fill = @(Parts $Box | Where-Object { $_ -is [Windows.Controls.TextBox] }); $script:LabText = Words $Box; $Fill[0].Text = '  Contoso Pro '; Snap $Box '8-form-light'; [void](Press $Box 'Make it') }
$LabGot = Show-Question 'A form' @(@('AppName', 'App name'), @('Vendor', 'Vendor  -  NOT FOUND, please type it'), @('Notes', 'Notes', 80)) $LabAns 'Make it' -Logo
Check 'A form shows its labels and what was there, and returns what was typed' ($LabGot -eq $true -and $LabAns.AppName -eq 'Contoso Pro' -and $LabAns.Notes -eq "one`r`ntwo" -and $LabAns.Vendor -eq '' -and $LabText -match 'NOT FOUND' -and $LabText -match 'Best logo') "$LabGot / $($LabAns.AppName) / $LabText"
Later { param($Box) @(Parts $Box | Where-Object { $_ -is [Windows.Controls.TextBox] })[0].Text = 'changed'; $Box.Close() }
$LabAns = @{ AppName = 'Contoso' }
Check 'Closing a form changes nothing' ((Show-Question 'A form' @(, @('AppName', 'App name')) $LabAns 'Go') -eq $false -and $LabAns.AppName -eq 'Contoso')

# ---- The script editor ----
function Get-ScriptSetting { @($EditFields | ForEach-Object { $_ | Select-Object -Skip 1 | ForEach-Object { $_[0] } }) + $Slots }
$LabScript = Join-Path $LabOne $Pack.Script
Click $UI.StopEdit; Rest
$LabTabs = @($UI.Tabs.Children | ForEach-Object { $_.Content }) -join ', '
Check 'The editor shows the settings and a tab for each place a step can go' ($UI.Editor.IsVisible -and -not $UI.Body.IsVisible -and (Words $UI.Editor) -match 'Minutes to warn the user' -and $LabTabs -eq 'Settings, Before install, After install, Before uninstall, After uninstall') $LabTabs
Check 'Every setting in the script has its box' ($Ed.Boxes.Count -eq 22 -and -not @((Get-ScriptSetting) | Where-Object { -not $Ed.Boxes[$_] })) "$($Ed.Boxes.Count): $($Ed.Boxes.Keys -join ', ')"
Check 'Nothing is cut off in the editor' (-not (Cut)) ((Cut) -join ' | ')
Snap $UI.Window '9-edit-light'
foreach ($LabTone in 'dark', 'light') {
    Tint $LabTone
    $LabTab  = $UI.StopEdit.Template.FindName('B', $UI.StopEdit)
    $LabRest = $UI.StopTest.Template.FindName('B', $UI.StopTest)
    Check "The step you are on is marked in $LabTone mode" ("$($LabTab.BorderBrush.Color)" -eq '#FFFF5A1F' -and "$($LabTab.Background.Color)" -eq "#FF$($Looks[$LabTone].TAB.Substring(1))" -and "$($LabRest.BorderBrush.Color)" -ne '#FFFF5A1F') "$($LabTab.BorderBrush.Color) $($LabTab.Background.Color) / $($LabRest.BorderBrush.Color)"
}
$LabWas = $Ed.Boxes.WarnSeconds.Text
$Ed.Boxes.WarnSeconds.Text = '7.5'; $Ed.Boxes.RemoveOld.IsChecked = $true
$Ed.Tabs.AfterInstall.IsChecked = $true; Rest
$Ed.Boxes.AfterInstall.Text = "Write-Log 'Added by the test'"
Check 'A step tab shows one big box' ($Ed.Boxes.AfterInstall.IsVisible -and $Ed.Boxes.AfterInstall.ActualHeight -gt 200 -and -not $Ed.Boxes.WarnSeconds.IsVisible) $Ed.Boxes.AfterInstall.ActualHeight
Tint 'dark'
Check 'Changing the colours keeps what was typed' ($Ed.Boxes.WarnSeconds.Text -eq '7.5' -and $Stop -eq 'Edit')
Snap $UI.Window '10-steps-dark'
$Ed.Tabs.Settings.IsChecked = $true; Rest; Snap $UI.Window '11-edit-dark'; Tint 'light'
[void](Hit $UI.Foot 'save'); Rest
$LabNow = Read-Script $LabScript
Check 'Save writes the settings, the tick and the step into the script' ($LabNow.WarnSeconds -eq 450 -and $LabNow.RemoveOld -eq $true -and $LabNow.AfterInstall -match 'Added by the test') "$LabWas -> $($LabNow.WarnSeconds) / $($LabNow.RemoveOld) / $($LabNow.AfterInstall)"
Check 'It goes back to the checks and says what is different' ($Stop -eq 'Check' -and $UI.Status.Text -match 'Checked at \d\d:\d\d:\d\d\. ') $UI.Status.Text
if (Hit $UI.Body 'edit:InstallArgs') { Rest; Check 'Fix in editor opens the editor at that box, with the warning under it' ($Stop -eq 'Edit' -and $Ed.Boxes.InstallArgs.IsKeyboardFocused -and "$($Ed.Boxes.InstallArgs.BorderBrush.Color)" -in '#FF8A5700', '#FFB3261E') "$Stop $($Ed.Boxes.InstallArgs.IsKeyboardFocused) $($Ed.Boxes.InstallArgs.BorderBrush.Color)" }
Invoke-Press 'go:Edit'; Rest

# ---- Edge cases: changes that are not saved ----
$script:LabAsked = 0
function Answer($Word) { Later ([scriptblock]::Create("param(`$Box) `$script:LabAsked++; `$script:LabText = Words `$Box; [void](Press `$Box '$Word')")) }
Click $UI.StopCheck; Rest 900
Check 'Leaving the editor with nothing changed asks nothing' ($Stop -eq 'Check')
foreach ($LabWay in @('another stop', { Click $UI.StopWrap }), @('F5', { Start-Check }), @('closing the window', { $UI.Window.Close() }), @('Open package', { Click $UI.Open }), @('a tool under More', { Start-More @('Test', 'Pack', { $script:LabRan = $true }) }), @('Open raw .ps1', { [void](Hit $UI.Foot 'raw') })) {
    if ($Stop -ne 'Edit') { Click $UI.StopEdit; Rest }
    $Ed.Boxes.WindowTitle.Text = "Unsaved by $($LabWay[0])"; $script:LabAsked = 0; $script:LabRan = $false
    Answer 'Cancel'; & $LabWay[1]; Rest
    Check "Unsaved changes: Cancel stops $($LabWay[0]) and keeps what was typed" ($LabAsked -eq 1 -and $LabText -match 'Save your changes' -and $Stop -eq 'Edit' -and $UI.Window.IsVisible -and -not $LabRan -and $Ed.Boxes.WindowTitle.Text -eq "Unsaved by $($LabWay[0])") "asked $LabAsked, at $Stop"
}
Answer 'No'; Click $UI.StopCheck; Rest
Check 'No throws the changes away and carries on' ($Stop -eq 'Check' -and (Read-Script $LabScript).WindowTitle -notmatch 'Unsaved')
Click $UI.StopEdit; Rest
Check 'and the editor then shows what is saved' ($Ed.Boxes.WindowTitle.Text -notmatch 'Unsaved')
$Ed.Boxes.WindowTitle.Text = "O'Brien & <Co> `$(1) `"x`""
Answer 'Yes'; Click $UI.StopIntune; Rest
Check 'Yes saves them and carries on, odd characters and all' ($Stop -eq 'Intune' -and (Read-Script $LabScript).WindowTitle -eq "O'Brien & <Co> `$(1) `"x`"") "$Stop / $((Read-Script $LabScript).WindowTitle)"

# ---- Edge cases: things that must be refused ----
Click $UI.StopEdit; Rest
foreach ($LabTry in 'lots', '', '-1', '999999999', '1e99') {
    $Ed.Boxes.WarnSeconds.Text = $LabTry; $LabText = ''
    Answer 'OK'; [void](Hit $UI.Foot 'save'); Rest
    Check "'$LabTry' minutes is refused, and nothing is saved" ($LabText -match 'Not saved' -and $Stop -eq 'Edit' -and $Ed.Boxes.WarnSeconds.Text -eq $LabTry -and (Read-Script $LabScript).WarnSeconds -eq 450) $LabText
}
$LabName = $Ed.Boxes.AppName.Text
$Ed.Boxes.WarnSeconds.Text = '7.5'; $Ed.Boxes.AppName.Text = 'Microsoft .NET Runtime'; $Ed.Boxes.Branch.Text = ''; $Ed.Boxes.RemoveOld.IsChecked = $true; $LabText = ''
Answer 'OK'; [void](Hit $UI.Foot 'save'); Rest
Check 'Removing every .NET version is refused when you save' ($LabText -match 'side by side' -and $Stop -eq 'Edit' -and (Read-Script $LabScript).AppName -eq $LabName) $LabText
$Ed.Boxes.AppName.Text = $LabName
$Ed.Boxes.WarnSeconds.Text = '7.5'; $Ed.Boxes.BeforeInstall.Text = 'if ($true) {'; $LabText = ''
Answer 'OK'; [void](Hit $UI.Foot 'save'); Rest
Check 'A step with a mistake in it is refused' ($LabText -match 'Not saved' -and (Read-Script $LabScript).BeforeInstall -notmatch 'if') $LabText
$Ed.Boxes.BeforeInstall.Text = ''
Set-ItemProperty -LiteralPath $LabScript IsReadOnly $true; $Ed.Boxes.WindowTitle.Text = 'Read only'; $LabText = ''
Answer 'OK'; [void](Hit $UI.Foot 'save'); Rest
Check 'A script that cannot be written says so and keeps what was typed' ($LabText -match 'Not saved' -and $Ed.Boxes.WindowTitle.Text -eq 'Read only') $LabText
Set-ItemProperty -LiteralPath $LabScript IsReadOnly $false
$LabStep = @($Jobs | Where-Object { $_.Name -eq 'Stop a service before installing' })[0]
Later { param($Box) $Box.Close() }
Add-EditStep $LabStep
Later { param($Box) @(Parts $Box | Where-Object { $_ -is [Windows.Controls.TextBox] }) | ForEach-Object { if (-not $_.Text) { $_.Text = 'Contoso' } }; [void](Press $Box 'Add this step') }
$LabWas = $Ed.Boxes[$LabStep.Slot].Text; Add-EditStep $LabStep; Rest
Check 'A common step writes its lines into its own tab' ($Ed.Tabs[$LabStep.Slot].IsChecked -and $Ed.Boxes[$LabStep.Slot].Text.Length -gt $LabWas.Length) $Ed.Boxes[$LabStep.Slot].Text
Answer 'No'; Click $UI.StopCheck; Rest

# ---- Edge cases: a job that is running or goes wrong ----
$script:LabSeen = $null
Busy 'Working...' { Click $UI.StopWrap; Start-Check; $UI.Window.Close(); $script:LabSeen = "$Stop $($UI.Window.IsVisible) $($UI.Status.Text)" }
Check 'While a job runs, nothing else can start and the window stays open' ($LabSeen -eq 'Check True Working...' -and $UI.Root.IsHitTestVisible) $LabSeen
Later { param($Box) $script:LabText = Words $Box; [void](Press $Box 'OK') }
Busy 'Working...' { throw 'This went wrong' }
Check 'When a job fails, the window says what went wrong and carries on' ($LabText -match '(?m)^This went wrong$' -and $UI.Root.IsHitTestVisible -and $UI.Status.Text -notmatch 'Working')

# ---- Edge cases: after wrapping ----
if (-not $Fails) {
    $null = New-Item (Get-OutputFolder) -ItemType Directory -Force
    $LabWrap = Join-Path (Get-OutputFolder) "$(Get-PackageName).intunewin"
    Get-ChildItem -LiteralPath $Folder -Recurse -File | ForEach-Object { $_.LastWriteTime = $_.CreationTime = (Get-Date).AddHours(-2) }
    Set-Content -LiteralPath $LabWrap 'x'; Start-Check; Click $UI.StopWrap; Rest
    Check 'Once wrapped, the Wrap stop says when, and the next step is Intune' ($UI.SubWrap.Text -like 'Made *' -and (Feet) -eq 'Wrap again, Next: add to Intune') "$($UI.SubWrap.Text) / $(Feet)"
    Snap $UI.Window '12-wrapped-light'
    (Get-Item -LiteralPath $LabScript).LastWriteTime = (Get-Date).AddMinutes(5); Start-Check; Click $UI.StopWrap; Rest
    Check 'If the package changes after that, it says to wrap again' ($UI.SubWrap.Text -like 'Changed since*' -and (Words $UI.Body) -match 'has changed since' -and (Feet) -match 'Wrap for Intune$') "$($UI.SubWrap.Text) / $(Feet)"
    (Get-Item -LiteralPath $LabScript).LastWriteTime = (Get-Date).AddHours(-1)
}

# ---- More ----
function Menu { Click $UI.More; Rest 400; $All = @($MoreMenu.Items | Where-Object { $_.Tag } | ForEach-Object { "$($_.Header)=$($_.IsEnabled)" }) -join '; '; $MoreMenu.IsOpen = $false; Rest; $All }
$LabItems = Menu
Check 'More holds every tool' (@($MoreMenu.Items | Where-Object { $_.Tag }).Count -eq $MoreItems.Count -and $MoreItems.Count -eq 17) $LabItems
Check 'For an .exe, the transform tools are greyed and say why' ($LabItems -match 'Add a transform \(\.mst\)\.\.\.=False; Make a transform from the settings \(only for an \.msi\)=False') $LabItems

# ---- Help, About, the app list, and remembering an app ----
$script:LabRan = @(); function Start-Process { $script:LabRan += "$args" }
Start-More @($MoreItems | Where-Object { $_[0] -eq 'Help' })[0]
Check 'Help opens the page that comes with Studio' ("$LabRan" -like '*Template\Help.html' -and (Test-Path (Join-Path $LabDir 'Template\Help.html'))) "$LabRan"
$script:LabRan = @()
Later { param($Box) Snap $Box '20-about-light'; $script:LabText = Words $Box; $script:LabDid = Press $Box 'merodeploystudio.com'; [void](Press $Box 'OK') }
Start-More @($MoreItems | Where-Object { $_[0] -eq 'About' })[0]
Check 'About says the version, who made it and the licence, and its button opens the site' ($LabText -match 'Version \d+\.\d+, \d\d/\d\d/\d{4}' -and $LabText -match 'Beardy Ranks and Blessed Billionaire' -and $LabText -match 'MIT' -and $LabDid -and "$LabRan" -eq 'https://merodeploystudio.com') "$LabText / $LabRan"
Tint 'dark'; Later { param($Box) Snap $Box '21-about-dark'; [void](Press $Box 'OK') }; Show-About; Tint 'light'
function Get-Installed { foreach ($One in @('Fabrikam Viewer 2.0', '2.0', 1), @('Wireshark 4.6.4 x64', '4.6.4', 0), @('Zulu', '1', 0)) { [pscustomobject]@{ DisplayName = $One[0]; DisplayVersion = $One[1]; WindowsInstaller = $One[2]; UninstallString = '"C:\Program Files\Wireshark\uninstall.exe"'; QuietUninstallString = ''; DisplayIcon = 'C:\Program Files\Wireshark\Wireshark.exe'; PSPath = 'x' } } }
Later {
    param($Box)
    $Find = @(Parts $Box | Where-Object { $_ -is [Windows.Controls.TextBox] })[0]
    Snap $Box '22-pick-light'
    $Find.Text = 'wire'; Rest
    $script:LabSeen = @(Parts $Box | Where-Object { $_ -is [Windows.Controls.Button] -and $_.IsVisible } | ForEach-Object { "$($_.Content)" }) -join ', '
    [void](Press $Box 'Wireshark 4.6.4 x64')
}
$LabGot = Show-Installed
Check 'The app list narrows as you type, and pressing one picks it' ($LabSeen -eq 'Wireshark 4.6.4 x64' -and $LabGot.DisplayName -eq 'Wireshark 4.6.4 x64') "$LabSeen / $($LabGot.DisplayName)"
function Show-Installed { @(Get-Installed)[1] }
$LabAns = @{ AppName = ''; Branch = ''; UninstallArgs = ''; CloseApps = '' }
Later { param($Box) [void](Press $Box 'Pick an app on this PC...'); Rest; Snap $Box '23-removal-light'; [void](Press $Box 'Go') }
[void](Show-Question 'Removal package' @(@('AppName', 'App'), @('Branch', 'Line'), @('UninstallArgs', 'Switch'), @('CloseApps', 'Close')) $LabAns 'Go' -Installed)
Check 'Picking an app fills in the removal form' ($LabAns.AppName -eq 'Wireshark' -and $LabAns.CloseApps -eq 'Wireshark') ($LabAns | Out-String)
$LabMine = Join-Path $LabDir 'Template\My apps.csv'
Later { param($Box) $script:LabText = Words $Box; Later { param($Box) $script:LabText += Words $Box; [void](Press $Box 'OK') }; if (-not (Press $Box 'OK')) { [void](Press $Box 'Yes') } }    # the switch looks like a key here, so there are two messages
Start-More @($MoreItems | Where-Object { $_[0] -eq 'Remember this app' })[0]; Rest
$LabRow = @(if (Test-Path $LabMine) { Import-Csv $LabMine })
Check 'Remember this app keeps it, without a licence key' ($LabRow.Count -eq 1 -and $LabRow[0].AppName -eq $Pack.App -and "$($LabRow[0].InstallArgs)" -notmatch 'AAAA-BBBB') "$($LabRow | Out-String) / $LabText"
Remove-Item $LabMine -ErrorAction SilentlyContinue
Click $UI.StopEdit; Rest
Later { param($Box) Snap $Box '24-lookup-light'; $script:LabText = Words $Box; [void](Press $Box 'No') }
Find-EditSwitch
Check 'Look up switch says the switch itself' ($LabText -match 'Silent switch:  \S') $LabText
$Ed.Boxes.GoBack.IsChecked = $true; $Ed.Boxes.GoBack.BringIntoView(); Rest; Snap $UI.Window '25-goback-light'; [void](Hit $UI.Foot 'save'); Rest
Check 'Go back is saved, and Detect.ps1 with it' ((Read-Script (Join-Path $Folder $Pack.Script)).GoBack -eq $true -and [IO.File]::ReadAllText((Join-Path (Split-Path $Folder) 'Detection\Detect.ps1')) -match 'and nothing newer' -and (Words $UI.Body) -match 'Goes back to') (Words $UI.Body)
Click $UI.StopEdit; Rest; $Ed.Boxes.GoBack.IsChecked = $false; [void](Hit $UI.Foot 'save'); Rest
Remove-Item function:Start-Process

# ---- A folder of packages ----
Open-Whole (Join-Path $LabDir 'Packages'); Rest
Check 'A folder of packages lists them all, with no route' ($UI.Title.Text -eq 'Folder check' -and (Words $UI.Body) -match '\d of 2 ready to wrap' -and -not $UI.Route.IsVisible -and @(Parts $UI.Body | Where-Object { $_ -is [Windows.Controls.Button] -and $_.Uid -like 'pack:*' }).Count -eq 2)
Snap $UI.Window '13-folder-light'
$LabLink = @(Parts $UI.Body | Where-Object { $_ -is [Windows.Controls.Button] -and "$($_.Content)" -like '*Fabrikam*' })[0]
Click $LabLink; Rest
Check 'Pressing a name opens that package' ($UI.Route.IsVisible -and $UI.Title.Text -like 'Fabrikam Viewer 2.0*' -and $Folder -like '*Fabrikam_Viewer*\Package' -and $Pack.Installer.Extension -eq '.msi') "$($UI.Title.Text) / $Folder"
$LabItems = Menu
Check 'For an .msi, a transform can be added' ($LabItems -match 'Add a transform \(\.mst\)\.\.\.=True; Make a transform from the settings \(not needed[^=]*=False') $LabItems
Tint 'dark'; Snap $UI.Window '14-msi-dark'; Tint 'light'

# ---- MSI properties: a real .msi, a real .mst, and nothing is installed ----
$LabMsi = Join-Path $LabReal 'northwind-1.0.0.msi'
$LabSet = Get-Suggestion $LabMsi; $LabSet.CloseApps = 'northwind'; $LabSet.InstallArgs = 'THEME=blue INSTALLLEVEL=1'
$LabNotes = New-Package $LabMsi $LabSet (Join-Path $LabDir 'Notes')
Open-Folder $LabNotes; Click $UI.StopEdit; Rest
Check 'For an .msi, Edit script has a button for its properties in place of the switch search' ((Feet) -match 'MSI properties' -and (Feet) -notmatch 'Look up switch') (Feet)
$LabVendor = $Pack.Installer.FullName; $LabHash = (Get-FileHash -LiteralPath $LabVendor).Hash
$LabTemp = @(Get-ChildItem $env:TEMP -Filter 'MERO-*.ms?').Count
function RowBox($Box, $Name) { @(Parts $Box | Where-Object { $_ -is [Windows.Controls.TextBox] -and [Windows.Automation.AutomationProperties]::GetName($_) -eq "Value of $Name" })[0] }
function Seen($Box) { @(Parts $Box | Where-Object { $_ -is [Windows.Controls.TextBox] -and $_.IsVisible } | ForEach-Object { [Windows.Automation.AutomationProperties]::GetName($_) -replace '^Value of ' }) }
$script:Lab = @{}
Later {
    param($Box)
    $Lab.Ok = $Box.FindName('Ok').IsEnabled; $Lab.Seen = Seen $Box; $Lab.Text = Words $Box
    $Lab.Jobs = @('Desk', 'Auto', 'Dir' | ForEach-Object { "$($Box.FindName($_).IsEnabled)" }) -join ' '
    Snap $Box '17-properties-light'
    $All = $Box.FindName('All'); $All.IsChecked = $true; Click $All; Rest 80; $Lab.Every = Seen $Box; $Lab.Lock = (RowBox $Box 'ProductCode').IsReadOnly
    $Box.FindName('Find').Text = 'site'; Rest 80; $Lab.Found = @(Seen $Box | Where-Object { $_ -in $Lab.Every -and $_ -notlike '* *' }) -join ','; $Box.FindName('Find').Text = ''
    (RowBox $Box 'SiteName').Text = "It's [mine] & `"yours`""
    foreach ($One in 'Desk', 'Auto', 'Dir') { $Tick = $Box.FindName($One); $Tick.IsChecked = $true; Click $Tick }
    $Box.FindName('DirText').Text = 'C:\Apps\Notes'
    $Box.FindName('NewName').Text = 'COMPANYNAME'; $Box.FindName('NewValue').Text = 'Contoso'; Click $Box.FindName('Add'); Rest 80
    (RowBox $Box 'ARPNOMODIFY').Text = ''
    $Lab.Count = $Box.FindName('Total').Text; $Lab.Auto = (RowBox $Box 'AUTOUPDATE').Text
    Snap $Box '18-properties-changed-light'
    Later { param($Box) $script:Lab.Done = Words $Box; [void](Press $Box 'OK') }
    Click $Box.FindName('Ok')
}
Invoke-Press 'props'; Rest
Check 'The window lists the properties an install can be given, and Save waits for a change' (-not $Lab.Ok -and 'AUTOUPDATE' -in $Lab.Seen -and 'THEME' -in $Lab.Seen -and 'SiteName' -notin $Lab.Seen -and $Lab.Text -match 'Nothing changed yet') ($Lab.Seen -join ', ')
Check 'Show every property lists the rest too, and the ones that say which app it is are locked' ('SiteName' -in $Lab.Every -and 'ProductCode' -in $Lab.Every -and $Lab.Lock) ($Lab.Every -join ', ')
Check 'Find narrows the list' ($Lab.Found -eq 'SiteName') $Lab.Found
Check 'All three common jobs can be ticked for this .msi' ($Lab.Jobs -eq 'True True True') $Lab.Jobs
Check 'Ticking auto-update fills in its value, and the changes are counted' ($Lab.Auto -eq '0' -and $Lab.Count -eq '6 changes to save') "$($Lab.Auto) / $($Lab.Count)"
$LabMst = Join-Path (Split-Path $LabVendor) "$($Pack.Set.Transform)"
Check 'Save makes the .mst and points the script at it' ($Pack.Set.Transform -like 'Northwind*.mst' -and (Test-Path -LiteralPath $LabMst) -and $Lab.Done -match 'Made Northwind' -and $Stop -eq 'Edit') "$($Pack.Set.Transform) / $($Lab.Done)"
$LabNow = Get-MsiProperty $LabVendor $LabMst
Check 'With the .mst on it, the .msi has every change, quotes and brackets too' ($LabNow['AUTOUPDATE'] -eq '0' -and $LabNow['SiteName'] -ceq "It's [mine] & `"yours`"" -and $LabNow['COMPANYNAME'] -eq 'Contoso' -and $LabNow['INSTALLDIR'] -eq 'C:\Apps\Notes' -and -not $LabNow.ContainsKey('ARPNOMODIFY') -and $LabNow['THEME'] -eq 'light') (($LabNow.Keys | Sort-Object | ForEach-Object { "$_=$($LabNow[$_])" }) -join '; ')
Check 'The desktop shortcut goes and the Start menu one stays' (@(Get-MsiDesktop $LabVendor).Count -eq 1 -and @(Get-MsiDesktop $LabVendor $LabMst).Count -eq 0 -and @(Get-MsiRows $LabVendor 'SELECT `Shortcut` FROM `Shortcut`' 1 $LabMst).Count -eq 1)
Check 'The .mst fits the .msi, and the vendor''s file is the same as before' ((Test-MsiTransform $LabVendor $LabMst) -and (Get-FileHash -LiteralPath $LabVendor).Hash -eq $LabHash)
Check 'Settings it did not change stay in the install box' ($Pack.Set.InstallArgs -eq 'THEME=blue INSTALLLEVEL=1') $Pack.Set.InstallArgs
$LabRow = @($Rows | Where-Object { $_.Text -like 'The transform: *' })[0]
Check 'Check package says what the .mst does, by name, and finds nothing to fix' ($LabRow.Text -match 'sets AUTOUPDATE, COMPANYNAME, INSTALLDIR, SiteName\. It takes out ARPNOMODIFY\. It leaves out the desktop shortcut' -and -not $Fails) "$($LabRow.Text) / $(@($Rows | Where-Object { $_.State -eq 'FAIL' } | ForEach-Object { $_.Text }) -join ' | ')"
Check 'Nothing is left behind in Temp' (@(Get-ChildItem $env:TEMP -Filter 'MERO-*.ms?').Count -eq $LabTemp)

$script:Lab = @{}
Tint 'dark'
Later {
    param($Box)
    $Lab.Text = Words $Box
    $Lab.Desk = "$($Box.FindName('Desk').IsChecked) $($Box.FindName('Desk').IsEnabled)"; $Lab.Auto = $Box.FindName('Auto').IsChecked; $Lab.Dir = $Box.FindName('DirText').Text; $Lab.Ok = $Box.FindName('Ok').IsEnabled
    $Box.Width = 900; $Box.Height = 520; Rest 120; $Lab.Tall = $Box.FindName('Scroll').ActualHeight; Snap $Box '19-properties-dark'
    $Tick = $Box.FindName('Auto'); $Tick.IsChecked = $false; Click $Tick
    (RowBox $Box 'THEME').Text = 'green'
    Later { param($Box) $script:Lab.Done = Words $Box; [void](Press $Box 'OK') }
    Click $Box.FindName('Ok')
}
Invoke-Press 'props'; Rest; Tint 'light'
Check 'Opened again, it shows what the .mst already does' ($Lab.Desk -eq 'True False' -and $Lab.Auto -and $Lab.Dir -eq 'C:\Apps\Notes' -and -not $Lab.Ok -and $Lab.Text -match 'already leaves it out') "$($Lab.Desk) $($Lab.Auto) $($Lab.Dir) $($Lab.Ok)"
$LabNow = Get-MsiProperty $LabVendor $LabMst
Check 'In the smallest window there is still room for the list' ($Lab.Tall -gt 120) $Lab.Tall
Check 'A second save adds to the .mst and keeps the rest' ($LabNow['AUTOUPDATE'] -eq '1' -and $LabNow['THEME'] -eq 'green' -and $LabNow['COMPANYNAME'] -eq 'Contoso' -and @(Get-MsiDesktop $LabVendor $LabMst).Count -eq 0) (($LabNow.Keys | Sort-Object | ForEach-Object { "$_=$($LabNow[$_])" }) -join '; ')
Check 'THEME came out of the install box, because the .mst now sets it' ($Pack.Set.InstallArgs -eq 'INSTALLLEVEL=1') $Pack.Set.InstallArgs
$script:Lab = @{}
Later {
    param($Box)
    (RowBox $Box 'THEME').Text = 'red'
    Later { param($Box) $script:Lab.Ask = Words $Box; [void](Press $Box 'No') }
    $Box.Close(); $Lab.Still = $Box.IsVisible
    Later { param($Box) [void](Press $Box 'Yes') }
    $Box.Close(); $Lab.Gone = -not $Box.IsVisible
}
Invoke-Press 'props'; Rest
Check 'Closing it with changes asks first, and nothing is saved' ($Lab.Ask -match 'without saving' -and $Lab.Still -and $Lab.Gone -and (Get-MsiProperty $LabVendor $LabMst)['THEME'] -eq 'green') "$($Lab.Ask) $($Lab.Still) $($Lab.Gone)"
Later { param($Box) $script:LabText = Words $Box; [void](Press $Box 'OK') }
Invoke-Press "more:$([array]::IndexOf($MoreItems, @($MoreItems | Where-Object { $_[0] -eq 'Make a transform from the settings' })[0]))"; Rest
Check 'Make a transform from the settings still works, and adds to the same .mst' ((Get-MsiProperty $LabVendor $LabMst)['INSTALLLEVEL'] -eq '1' -and (Get-MsiProperty $LabVendor $LabMst)['THEME'] -eq 'green' -and -not $Pack.Set.InstallArgs) "$LabText / $($Pack.Set.InstallArgs)"

# A faulty .msi, where changing one setting wipes another that has the same value. Studio must notice and save nothing
$LabMsi = Join-Path $LabReal 'northwind-faulty.msi'
$LabSet = Get-Suggestion $LabMsi; $LabSet.CloseApps = 'northwind'
Open-Folder (New-Package $LabMsi $LabSet (Join-Path $LabDir 'Faulty')); Rest
$LabText = ''; try { $null = Save-MsiChange @{ AUTOUPDATE = '0'; ARPNOMODIFY = '' } } catch { $LabText = "$_" }
Check 'With a faulty .msi, a change that would spill into another setting is not saved' ($LabText -match 'fault inside it' -and $LabText -match 'ALLUSERS' -and -not @(Get-ChildItem $Pack.Installer.DirectoryName -Filter *.mst).Count -and -not (Read-Script (Join-Path $Folder $Pack.Script)).Transform) $LabText
Open-Folder $LabTwo; Rest

# ---- Edge cases: packages that are broken, missing or oddly named ----
$LabOdd = Join-Path $LabDir "It's [odd] & café #1"
$null = New-Item -ItemType Directory $LabOdd -Force
Copy-Item -LiteralPath (Split-Path $LabTwo) (Join-Path $LabOdd 'One') -Recurse -ErrorAction SilentlyContinue
if ((Split-Path $LabTwo -Leaf) -ne 'Package') { Remove-Item -LiteralPath (Join-Path $LabOdd 'One') -Recurse -Force; Copy-Item -LiteralPath $LabTwo (Join-Path $LabOdd 'One') -Recurse }
Open-Folder $LabOdd; Rest
Check 'A folder with brackets, an apostrophe and accents in its name opens' ($Pack -and -not $Whole -and $Folder -like "*café #1*Package" -and $UI.Path.Text -eq $Folder) "$Folder / $($Pack.App)"
$LabFile = Join-Path $Folder $Pack.Script; $LabCode = [IO.File]::ReadAllText($LabFile)
$LabLong = 'Contoso {Really} Long <Name> & "Quoted" ' + ('Enterprise Endpoint Manager ' * 5)
Click $UI.StopEdit; Rest; $Ed.Boxes.AppName.Text = $LabLong.Trim(); [void](Hit $UI.Foot 'save'); Rest
Check 'A very long name with brackets and quotes is kept and shown' ($Pack.App -eq $LabLong.Trim() -and $UI.Title.Text -like 'Contoso {Really} Long <Name> & "Quoted"*' -and $UI.Title.ToolTip -like '*Manager*') $UI.Title.Text
foreach ($LabSize in @(960, 560), @(1040, 700), @(1280, 840)) {
    $UI.Window.Width = $LabSize[0]; $UI.Window.Height = $LabSize[1]
    foreach ($LabS in $LabStops) { Open-Stop $LabS; Rest $(if ($LabSize[0] -eq 960) { 300 } else { 80 }); $LabBadly = @(Cut); Check "At $($LabSize -join ' x ') nothing is cut off on $LabS" (-not $LabBadly -and $Stop -eq $LabS) "$Stop $($LabBadly -join ' | ')"; if ($LabSize[0] -eq 960 -and $LabS -in 'Edit', 'Check') { Snap $UI.Window "15-small-$LabS-light" } }
}
[IO.File]::WriteAllText($LabFile, $LabCode + "`r`nif (")
$LabText = ''; Answer 'OK'; Open-Stop 'Check'; Click $UI.StopEdit; Rest
Check 'If the raw script was broken by hand, Edit script says it cannot be read' ($LabText -match 'could not be read' -and $Stop -eq 'Check') "$LabText / $Stop"
Start-Check; Rest
Check 'A script with a mistake in it opens on the checks, says so, and the other stops are greyed' ($Fails -and $Stop -eq 'Check' -and (Words $UI.Body) -match 'Not ready|problem|mistake|error') "$Fails fails, $(Feet), Edit $($UI.StopEdit.IsEnabled)"
Check 'It cannot be tested or wrapped, but the raw script can be opened' ((Feet) -eq 'Open raw .ps1, Check again' -and -not $UI.StopTest.IsEnabled -and -not $UI.StopWrap.IsEnabled -and (Get-RawScript) -eq $LabFile -and $UI.Title.Text -eq 'One' -and (Words $UI.Body) -notmatch '0 checks') "$(Feet) / $($UI.Title.Text)"
Snap $UI.Window '16-broken-light'
[IO.File]::WriteAllText($LabFile, $LabCode); Open-Folder $LabOdd; Rest
Copy-Item -LiteralPath $LabFile (Join-Path $Folder 'MERO-Deploy-Second.ps1'); Start-Check; Rest
Check 'Two scripts in one folder is something to fix' ((Words $UI.Body) -match 'There are 2 MERO-Deploy scripts here' -and $UI.SubCheck.Text -match 'to fix') $UI.SubCheck.Text
Remove-Item -LiteralPath (Join-Path $Folder 'MERO-Deploy-Second.ps1'); Start-Check; Rest
Remove-Item -LiteralPath $LabFile
$LabText = ''; Later { param($Box) $script:LabText = Words $Box; [void](Press $Box 'OK') }
Click $UI.StopEdit; Rest
Check 'If the script has been deleted, Edit script says it cannot be read and the window stays on the checks' ($LabText -match 'could not be read' -and $Stop -eq 'Check' -and $UI.Body.IsVisible) "$LabText / $Stop"
Start-Check; Rest
Check 'Check again then says there is no script, and the other stops are greyed' ((Words $UI.Body) -match 'There is no MERO-Deploy script' -and -not $UI.StopEdit.IsEnabled -and -not $UI.StopWrap.IsEnabled -and $UI.StopCheck.IsEnabled)
$LabHere = $Folder; Remove-Item -LiteralPath $LabOdd -Recurse -Force; Start-Check; Rest
Check 'If the whole folder has gone, the window still draws' ($UI.Window.IsVisible -and $UI.Root.IsHitTestVisible -and (Words $UI.Body) -match 'There is no MERO-Deploy script') (Words $UI.Body)
$null = New-Item -ItemType Directory (Join-Path $LabDir 'Empty'); Open-Folder (Join-Path $LabDir 'Empty'); Rest
Check 'An empty folder says there is no script in it' ((Words $UI.Body) -match 'There is no MERO-Deploy script' -and $UI.Title.Text -eq 'Empty')
Open-Whole (Join-Path $LabDir 'Packages'); Rest
Rename-Item -LiteralPath (Split-Path $LabTwo) 'Moved away'
$LabText = ''; Later { param($Box) $script:LabText = Words $Box; [void](Press $Box 'OK') }
$LabGone = @(0, 1 | Where-Object { $Found[$_].Folder -like '*Fabrikam*' })[0]
[void](Hit $UI.Body "pack:$LabGone"); Rest
Check 'A package that moved after a folder check says so and leaves the list up' ($LabText -match 'Cannot find|does not exist' -and $Whole -and -not $UI.Route.IsVisible) "$LabText / $Whole"
Open-Folder $LabOne; Rest

# ---- Scripts and Remediations ----
Open-Folder $LabOne; Rest
$LabJobs = Join-Path $LabDir 'Jobs'; $null = New-Item $LabJobs -ItemType Directory -Force
function Select-Folder { $script:LabPick }
function Fill-In($Box, $Words, $Picks) {    # types into the boxes of a form, in order, and presses the choices
    $Num = 0
    foreach ($One in @(Parts $Box | Where-Object { $_ -is [Windows.Controls.TextBox] })) { if ($Num -lt $Words.Count) { $One.Text = $Words[$Num] }; $Num++ }
    foreach ($Word in $Picks) { $Radio = @(Parts $Box | Where-Object { $_ -is [Windows.Controls.RadioButton] -and "$($_.Content)" -eq $Word })[0]; if ($Radio) { $Radio.IsChecked = $true } }
}
$LabRow = "more:$([array]::IndexOf($MoreItems, @($MoreItems | Where-Object { $_[0] -like 'Scripts and Remediations*' })[0]))"
Invoke-Press $LabRow; Rest 400
Check 'Scripts and Remediations asks which kind first' ((Words $UI.Body) -match 'Proactive Remediation' -and (Words $UI.Body) -match 'Platform Script' -and -not $UI.Route.IsVisible -and (Feet) -eq 'Back') "$(Feet)"
Check 'Nothing is cut off on that page' (-not (Cut)) ((Cut) -join ' | ')
Snap $UI.Window '30-choose-light'; Tint 'dark'; Snap $UI.Window '30-choose-dark'; Tint 'light'
[void](Hit $UI.Foot 'job:back'); Rest
Check 'Back goes back to the package that was open' ($UI.Title.Text -like 'contoso*' -and $UI.Route.IsVisible -and $UI.StopWrap.IsVisible) $UI.Title.Text
Invoke-Press $LabRow; Rest
$script:LabPick = $LabJobs
Later { param($Box) Fill-In $Box @('Turn off TLS 1.0 and 1.1', 'Kevin') @('Detect and remediate'); Snap $Box '31-newjob-light'; [void](Press $Box 'Choose where to save') }
[void](Hit $UI.Body 'job:pair'); Rest 1200
Check 'A new job opens on Build, with four stops and no Wrap' ($Stop -eq 'Edit' -and $UI.Title.Text -eq 'Turn off TLS 1.0 and 1.1' -and -not $UI.StopWrap.IsVisible -and $UI.WordEdit.Text -eq 'Build' -and $UI.Body.IsVisible -and (Words $UI.Body) -match 'Nothing on the list yet') "$Stop $($UI.Title.Text)"
Snap $UI.Window '32-build-empty-light'
$LabKey = 'HKLM\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.0\Client'
Later { param($Box) Snap $Box '33-registry-empty-light'; Fill-In $Box @('Computer\HKEY_CURRENT_USER\Software\Bentley') @('Remove a whole key'); Rest 100; $script:LabKeyForm = "$(Words $Box) / $(@(Parts $Box | Where-Object { $_ -is [Windows.Controls.TextBox] -and $_.IsVisible }).Count)"; Snap $Box '33-registry-key-light'; Fill-In $Box @('Computer\HKEY_CURRENT_USER\Software\Bentley\ProjectWise\NetworkConfig\Dns', 'test') @('Remove a value'); Rest 100; Snap $Box '33-registry-value-light'; Fill-In $Box @($LabKey, 'Enabled', '0') @('Add or change a value', 'DWORD (number)'); Rest 100; Snap $Box '33-registry-light'; [void](Press $Box 'Add to the list') }
[void](Hit $UI.Body 'item:add:Registry'); Rest 1200
Check 'Remove a whole key shows one box, and says what will happen' ($LabKeyForm -match 'Removes HKCU\\Software\\Bentley and everything inside it' -and $LabKeyForm -notmatch 'Removes only' -and $LabKeyForm -like '* / 1') $LabKeyForm
Check 'A registry value is added, and the scripts are written' ((Words $UI.Body) -match 'Enabled is 0' -and (Test-Path (Join-Path $LabJobs 'Turn off TLS 1.0 and 1.1\Detect.ps1')) -and (Test-Path (Join-Path $LabJobs 'Turn off TLS 1.0 and 1.1\Undo.ps1'))) (Words $UI.Body)
Later { param($Box) Fill-In $Box @($LabKey.Replace('TLS 1.0', 'TLS 1.1'), 'Enabled', '0') @('DWORD (number)'); [void](Press $Box 'Add to the list') }
[void](Hit $UI.Body 'item:add:Registry'); Rest 1200
Later { param($Box) Fill-In $Box @('Contoso', '', '/S', 'contoso', 'ContosoSvc') @('Close it'); Rest 100; Snap $Box '34-app-light'; [void](Press $Box 'Add to the list') }
[void](Hit $UI.Body 'item:add:App'); Rest 1200
Later { param($Box) Fill-In $Box @('C:\swsetup', '30'); Rest 100; Snap $Box '35-file-light'; [void](Press $Box 'Add to the list') }
[void](Hit $UI.Body 'item:add:File'); Rest 1200
Later { param($Box) Fill-In $Box @('The spooler runs', "(Get-Service Spooler).Status -eq 'Running'", 'Start-Service Spooler') @('System'); Rest 100; Snap $Box '36-own-light'; [void](Press $Box 'Add to the list') }
[void](Hit $UI.Body 'item:add:Own'); Rest 1200
Check 'All four kinds are on the list, and the choices were kept' ($Task.Items.Count -eq 5 -and $Task.Items[2].IfOpen -eq 'Close it' -and $Task.Items[0].Type -eq 'DWORD (number)' -and $Task.Items[4].Side -eq 'System') "$($Task.Items.Count) $($Task.Items[2].IfOpen)"
Snap $UI.Window '37-build-light'; Tint 'dark'; Snap $UI.Window '37-build-dark'; Tint 'light'
foreach ($LabSize in @(960, 560), @(1280, 840)) {
    $UI.Window.Width = $LabSize[0]; $UI.Window.Height = $LabSize[1]; Rest
    foreach ($LabS in 'Edit', 'Check', 'Test', 'Intune') { Open-Stop $LabS; Rest 300; $LabBadly = @(Cut); Check "Remediation: at $($LabSize -join ' x ') nothing is cut off on $LabS" (-not $LabBadly -and $Stop -eq $LabS) "$Stop $($LabBadly -join ' | ')"; Snap $UI.Window "38-$(if ($LabSize[0] -eq 960) { 'small-' })$LabS-light" }
}
Check 'What Studio wrote passes every check in the window' ($Fails -eq 0 -and $UI.SubCheck.Text -match 'passed') $UI.SubCheck.Text
Open-Stop 'Edit'; Rest
$LabFix = Join-Path $Task.Folder 'Remediate.ps1'; $LabWas = Test-Path -LiteralPath $LabFix
[void](Hit $UI.Body 'job:look'); Rest 500
Check 'Detect only takes the fix away, and says so' ($LabWas -and $Task.DetectOnly -and -not (Test-Path -LiteralPath $LabFix) -and (Words $UI.Body) -match 'Nothing is changed' -and -not (Cut)) (Words $UI.Body)
Snap $UI.Window '38-detect-only-light'; Tint 'dark'; Snap $UI.Window '38-detect-only-dark'; Tint 'light'
Open-Stop 'Intune'; Rest 300; Check 'Intune then says to leave the remediation empty' ((Words $UI.Body) -match 'Leave empty'); Open-Stop 'Edit'; Rest 300
[void](Hit $UI.Body 'job:mend'); Rest 500
Check 'Detect and remediate brings it back' (-not $Task.DetectOnly -and (Test-Path -LiteralPath $LabFix) -and (Words $UI.Body) -match 'and fixes it')
Later { param($Box) Fill-In $Box @('HKCU\Software\App', 'x', '1'); [void](Press $Box 'Add to the list') }
$script:LabSaid = ''
$LabMore = New-Object Windows.Threading.DispatcherTimer; $LabMore.Interval = [TimeSpan]::FromMilliseconds(1700); $script:LabTurn = 0
$LabMore.Add_Tick({ $Box = @($Open)[-1]; if ($Box -eq $UI.Window) { $this.Stop(); return }; if ($script:LabTurn++ -eq 0) { $script:LabSaid = Words $Box; [void](Press $Box 'OK') } else { $this.Stop(); $Box.Close() } }); $LabMore.Start()
[void](Hit $UI.Body 'item:add:Registry'); Rest 300; $LabMore.Stop()
Check 'Mixing the user and the PC is explained, and the form stays open' ($LabSaid -match 'One script cannot do both' -and $Task.Items.Count -eq 5) $LabSaid
[void](Hit $UI.Body 'item:drop:4'); Rest 500
Check 'Take off removes one' ($Task.Items.Count -eq 4 -and (Words $UI.Body) -notmatch 'spooler')
[void](Hit $UI.Body 'job:swap'); Rest 500
Check 'It can be made a Platform Script' ($Task.Kind -eq 'Platform' -and (Test-Path (Join-Path $Task.Folder 'Platform-Script.ps1')) -and -not (Test-Path (Join-Path $Task.Folder 'Detect.ps1')) -and (Words $UI.Body) -notmatch 'What should it do')
Snap $UI.Window '39-platform-light'; Open-Stop 'Intune'; Rest; Snap $UI.Window '39-platform-intune-light'
Check 'Intune shows the Platform scripts path' ((Words $UI.Body) -match 'Platform scripts')
Open-Stop 'Edit'; Rest 400; [void](Hit $UI.Body 'job:swap'); Rest 500
[IO.File]::AppendAllText($Task.Detect, "# mine`r`n"); $script:LabAsked = 0
Answer 'No'; [void](Hit $UI.Body 'job:look'); Rest 1200
Check 'It asks before writing over a change made by hand' ($LabAsked -eq 1 -and $LabText -match 'changed by hand' -and [IO.File]::ReadAllText($Task.Detect) -match '# mine')
$LabAt = $Task.Folder
$LabBroken = Join-Path $LabJobs 'Copied job'; $null = New-Item $LabBroken -ItemType Directory
[IO.File]::WriteAllText((Join-Path $LabBroken 'Detect.ps1'), "`$v = (1 -eq 1) ? 'a' : 'b'`r`nWrite-Output `$v`r`nexit 0"); [IO.File]::WriteAllText((Join-Path $LabBroken 'Remediate.ps1'), "Remove-Item 'C:\Java'`r`nexit 0")
Open-Folder $LabBroken; Rest 500
Check 'Scripts from anywhere open on their checks, and Build is greyed' ($Stop -eq 'Check' -and $Fails -ge 1 -and -not $UI.StopEdit.IsEnabled -and (Words $UI.Body) -match 'only works in PowerShell 7') (Words $UI.Body)
Snap $UI.Window '40-theirs-light'
Open-Folder $LabJobs; Rest 500
Check 'A folder of jobs shows them all' ($Whole -and $Found.Count -eq 2 -and (Words $UI.Body) -match 'every job') "$($Found.Count)"
Snap $UI.Window '41-folder-light'
[void](Hit $UI.Body "pack:$(@(0, 1 | Where-Object { $Found[$_].Folder -eq $LabAt })[0])"); Rest 500
Check 'Pressing one opens it, with its list' ($Task.Folder -eq $LabAt -and $Task.Items.Count -eq 4 -and $UI.StopEdit.IsEnabled)
Open-Folder $LabOne; Rest 500
Check 'Opening a package after that brings the five stops back' (-not $Task -and $UI.StopWrap.IsVisible -and $UI.WordEdit.Text -eq 'Edit script' -and $UI.Rail.Width.Value -eq 8 -and $Pack)

$script:LabStill = $false
$UI.Window.Add_Closed({ $script:LabStill = $true })
$UI.Window.Close()
Check 'With nothing unsaved, the window closes without asking' $LabStill
Remove-Item $LabDir -Recurse -Force -ErrorAction SilentlyContinue
"`n$LabGood passed, $LabBad failed"
exit [int]($LabBad -gt 0)
