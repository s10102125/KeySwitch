param([switch]$Install,[switch]$Recover,[switch]$BootRecover,[switch]$AtLogon,[switch]$Uninstall,[int]$WatchPid=0,[string]$WatchToken='')
$ErrorActionPreference='Stop'
$dir=Join-Path $env:ProgramFiles 'KeySwitch'
$main=Join-Path $dir 'KeySwitch.ps1'
$ps=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$pnp=Join-Path $env:SystemRoot 'System32\pnputil.exe'
$config=Join-Path $dir 'settings.json'
$journal=Join-Path $dir 'restore.json'
$pause=Join-Path $dir 'paused.flag'
$fnPause=Join-Path $dir 'function-paused.flag'
$log=Join-Path $dir 'activity.log'
$bootTask='KeySwitch - Boot Recovery'
$loginTask='KeySwitch - Login'
$who=[Security.Principal.WindowsIdentity]::GetCurrent()
$admin=([Security.Principal.WindowsPrincipal]$who).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if(!$admin){
  $arg='-NoProfile -ExecutionPolicy Bypass -File "'+$PSCommandPath+'"'
  if($Install){$arg+=' -Install'} elseif($Recover){$arg+=' -Recover'} elseif($Uninstall){$arg+=' -Uninstall'} else { $arg+=' ' }
  try{if(!$Install -and !$Recover -and !$Uninstall){Start-Process -FilePath $ps -Verb RunAs -WindowStyle Hidden -ArgumentList $arg}else{Start-Process -FilePath $ps -Verb RunAs -ArgumentList $arg}}catch{Write-Host '需要管理員權限。'}
  exit
}
function Notice([string]$message,[string]$kind='Information'){
  Add-Type -AssemblyName System.Windows.Forms
  [Windows.Forms.MessageBox]::Show($message,'KeyRelay','OK',$kind) | Out-Null
}
function Start-MenuLinks {
  $root=[Environment]::GetFolderPath('CommonPrograms')
  $folder=Join-Path $root 'KeySwitch'
  New-Item -ItemType Directory -Path $folder -Force | Out-Null
  $shell=New-Object -ComObject WScript.Shell
  $target=Join-Path $dir 'KeySwitch.exe'
  foreach($item in @(@('KeyRelay',''),@('緊急恢復鍵盤','--recover'),@('移除 KeyRelay','--uninstall'))){
    $link=$shell.CreateShortcut((Join-Path $folder ($item[0]+'.lnk')))
    if(Test-Path -LiteralPath $target){
      $link.TargetPath=$target;$link.Arguments=$item[1];$link.IconLocation=$target+',0'
    }else{
      $fallback=switch($item[1]){'--recover'{' -Recover'} '--uninstall'{' -Uninstall'} default{''}}
      $link.TargetPath=$ps;$link.Arguments=('-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "'+$main+'"'+$fallback)
      $link.IconLocation=(Join-Path $dir 'KeySwitch.ico')+',0'
    }
    $link.WorkingDirectory=$env:SystemRoot;$link.Save()
  }
  foreach($entry in @(@('安裝選用鍵盤驅動','DriverSetup.ps1',''),@('移除選用鍵盤驅動','DriverSetup.ps1',' -Remove'))){
    $path=Join-Path $dir $entry[1]
    if(Test-Path -LiteralPath $path){
      $link=$shell.CreateShortcut((Join-Path $folder ($entry[0]+'.lnk')))
      $link.TargetPath=$ps;$link.Arguments=('-NoProfile -ExecutionPolicy Bypass -File "'+$path+'"'+$entry[2]);$link.WorkingDirectory=$env:SystemRoot;$link.Save()
    }
  }
  foreach($oldName in @('KeySwitch.lnk','移除 KeySwitch.lnk')){Remove-Item -LiteralPath (Join-Path $folder $oldName) -Force -ErrorAction SilentlyContinue}
}
function Log([string]$v){
  try { if((Test-Path $log) -and (Get-Item $log).Length -gt 500000){Clear-Content $log}; Add-Content -LiteralPath $log -Value ("{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date),$v) -Encoding UTF8 } catch {}
}
function Save-Json($path,$obj){
  $tmp="$path.$PID.tmp"
  $obj | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $tmp -Encoding UTF8
  if(Test-Path -LiteralPath $path){$bak="$path.$PID.bak";[IO.File]::Replace($tmp,$path,$bak);Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue}else{[IO.File]::Move($tmp,$path)}
}
function Read-Json($path){if(Test-Path -LiteralPath $path){Get-Content -LiteralPath $path -Raw | ConvertFrom-Json}}
function Safe-Id($id){ return ($id -is [string] -and $id.Length -gt 5 -and $id.Length -lt 1024 -and $id -match '^[A-Za-z0-9_&.{}#\\+\-]+$') }
# Use literal, case-insensitive prefixes instead of fragile escaped regular expressions.
function Test-HpInternal($id){
  if(!(Safe-Id $id)){return $false}
  return ($id.StartsWith('ACPI\HPQ8001\',[System.StringComparison]::OrdinalIgnoreCase) -or $id.StartsWith('ACPI\VEN_HPQ&DEV_8001\',[System.StringComparison]::OrdinalIgnoreCase))
}
function Legacy-Device($id){
  if(!(Safe-Id $id)){return}
  try { $d=Get-PnpDevice -InstanceId $id -ErrorAction Stop; if($d.InstanceId -eq $id){$d} } catch {}
}
function Legacy-Parents($id){
  $result=@(); $seen=@{}
  for($i=0;$i -lt 24;$i++){
    if(!(Safe-Id $id) -or $seen.ContainsKey($id)){break}
    $seen[$id]=$true; $result+= $id
    try{$id=(Get-PnpDeviceProperty -InstanceId $id -KeyName 'DEVPKEY_Device_Parent' -ErrorAction Stop).Data}catch{break}
  }
  return $result
}
function Legacy-Kind($id){
  $d=Legacy-Device $id; if(!$d -or $d.Class -ne 'Keyboard'){return 'Other'}
  $chain=@(Legacy-Parents $id)
  if($chain -match '^(BTH|BTHENUM|BTHLE|BTHLEDEVICE)\\'){return 'Other'}
  if($chain -match '^USB\\VID_[0-9A-F]{4}&PID_[0-9A-F]{4}'){return 'USB'}
  if($chain -match '^USB\\'){return 'Other'}
  if($id -match '^ACPI\\' -or ($id -match '^HID\\' -and $chain -match '^ACPI\\(?!PNP0A|PNP0C02)')){return 'Internal'}
  return 'Other'
}
function Legacy-Present { @(Get-PnpDevice -Class Keyboard -PresentOnly -ErrorAction Stop) }
function Legacy-Problem($id){
  try { $value=(Get-PnpDeviceProperty -InstanceId $id -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop).Data; if($null -eq $value){return -1}; return [int]$value }
  catch { return -1 }
}

# Inventory reads only. Native SetupAPI avoids a WMI query for every parent.
$script:probeReady=$false
try{
  $probeSource=Join-Path $dir 'DeviceProbe.cs'
  if(!(Test-Path -LiteralPath $probeSource)){throw 'DeviceProbe.cs missing'}
  if((Get-Item -LiteralPath $probeSource).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'DeviceProbe is a reparse point'}
  $filterSource=Join-Path $dir 'InterceptionFilter.cs'
  if(!(Test-Path -LiteralPath $filterSource) -or ((Get-Item -LiteralPath $filterSource).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'InterceptionFilter.cs missing or unsafe'}
  Add-Type -Path @($probeSource,$filterSource) -ReferencedAssemblies 'System.dll','System.Core.dll'
  $script:probeReady=$true
}catch{Log "Native device probe unavailable: $_"}
function PresentKeyboards{
  if(!$script:probeReady){throw '原生裝置掃描元件無法載入，已停用自動切換。請重新安裝。'}
  @([KeySwitch22.DeviceProbe]::Snapshot())
}
function Device($id){
  if(!(Safe-Id $id)){return}
  if(!$script:probeReady){return}
  foreach($d in (PresentKeyboards)){if($d.InstanceId -eq $id){return $d}}
}
function Kind($id){
  if(!$script:probeReady){return 'Other'}
  $d=Device $id
  if($d){return $d.Kind}
  return 'Other'
}
function Problem($id){
  if(!$script:probeReady){return -1}
  $d=Device $id
  if($d){return $d.Problem}
  return -1
}
# Emergency recovery remains available even if compilation fails. Legacy queries
# are permitted for re-enabling only, never for selecting or disabling a device.
function Recovery-Kind($id){
  try{if($script:probeReady){$k=Kind $id;if($k -eq 'Internal'){return $k}}}catch{}
  return (Legacy-Kind $id)
}
function Recovery-Problem($id){
  try{if($script:probeReady){$v=Problem $id;if($v -ge 0){return $v}}}catch{}
  return (Legacy-Problem $id)
}

function Pnp-Change($id,[bool]$enable){
  if(!$enable){throw '此測試版不使用 PnP 停用。'}
  $verified=Recovery-Kind $id
  if(!(Safe-Id $id) -or $verified -ne 'Internal'){throw '拒絕操作：不是已驗證的內建鍵盤裝置。'}
  $action='/enable-device'
  $out=& $pnp $action $id 2>&1 | Out-String
  $code=$LASTEXITCODE
  Log "$action $id : exit=$code $out"
  if($code -ne 0){throw "PnPUtil 回報錯誤 $code。未使用強制或重開機參數。"}
  Start-Sleep -Milliseconds 350
  $expected=if($enable){0}else{22}
  $actual=if($enable){Recovery-Problem $id}else{Problem $id}
  if($actual -ne $expected){throw '裝置狀態未達預期；可能不支援即時切換。'}
}
function With-Lock([scriptblock]$work){
  $m=New-Object System.Threading.Mutex($false,'Global\KeySwitch.DeviceChange.v1')
  $held=$false
  try{
    try{$held=$m.WaitOne(30000)}catch [System.Threading.AbandonedMutexException]{$held=$true}
    if(!$held){throw '裝置操作忙碌，請稍後重試。'}
    & $work
  }finally{if($held){$m.ReleaseMutex()};$m.Dispose()}
}
function Restore-Inner([string]$token=''){
  $j=Read-Json $journal
  if(!$j){return}
  if($token -and $j.Token -ne $token){return}
  if((Recovery-Kind $j.Id) -ne 'Internal'){throw '無法確認原內建鍵盤，保留復原紀錄。請使用裝置管理員。'}
  if((Recovery-Problem $j.Id) -ne 0){Pnp-Change $j.Id $true}
  Remove-Item -LiteralPath $journal -Force
  Log "Restored $($j.Id)"
}
function Stop-Auto{
  Set-Content -LiteralPath $pause -Value 'STOP' -Encoding ASCII
  With-Lock {Restore-Inner}
}
function Make-Action([string]$mode){
  New-ScheduledTaskAction -Execute $ps -Argument ('-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "'+$main+'" '+$mode) -WorkingDirectory $dir
}
function Ensure-BootTask{
  $settings=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
  Register-ScheduledTask -TaskName $bootTask -Action (Make-Action '-BootRecover') -Trigger (New-ScheduledTaskTrigger -AtStartup) -User 'SYSTEM' -RunLevel Highest -Settings $settings -Force | Out-Null
}
function Login-Task([bool]$on){
  if($on){
    $settings=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
    $principal=New-ScheduledTaskPrincipal -UserId $who.Name -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $loginTask -Action (Make-Action '-AtLogon') -Trigger (New-ScheduledTaskTrigger -AtLogOn -User $who.Name) -Principal $principal -Settings $settings -Force | Out-Null
  }else{Unregister-ScheduledTask -TaskName $loginTask -Confirm:$false -ErrorAction SilentlyContinue}
}
if($Install){
  try{
    if(!(Test-Path -LiteralPath $dir)){New-Item -ItemType Directory -Path $dir | Out-Null}
    if((Get-Item -LiteralPath $dir).Attributes -band [IO.FileAttributes]::ReparsePoint){throw '安裝路徑為連結，拒絕安裝。'}
    if(Test-Path -LiteralPath $journal){Stop-Auto}
    if($PSCommandPath -ne $main){Copy-Item -LiteralPath $PSCommandPath -Destination $main -Force}
    Ensure-BootTask
    Start-MenuLinks
    Log 'Install completed'
    Start-Process -FilePath $ps -ArgumentList ('-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "'+$main+'"')
  }catch{Notice "安裝失敗：$($_.Exception.Message)" 'Error';exit 1}
  exit
}
if(!(Test-Path -LiteralPath $dir)){Write-Host '請先安裝 KeySwitch。';exit 1}
if($Recover -or $BootRecover){
  try{
    if($Recover){Set-Content -LiteralPath $fnPause -Value 'STOP' -Encoding ASCII; Stop-Auto; Notice '已發出解除屏蔽與功能列反轉復原要求。請等候數秒；若未恢復，退出 KeyRelay 或重新開機。'}
    elseif(Test-Path -LiteralPath $journal){Stop-Auto}
  }catch{Log "Recovery failed: $_"; if($Recover){Notice "恢復未確認：$_" 'Error'};exit 1}
  exit
}
if($Uninstall){
  try{
    Stop-Auto
    $running=New-Object System.Threading.Mutex($false,'Global\KeySwitch.UI.v1')
    $held=$false
    try{try{$held=$running.WaitOne(0)}catch [System.Threading.AbandonedMutexException]{$held=$true}
      if(!$held){throw '請先在系統匣選擇「恢復並離開」，再重新執行移除。'}
    }finally{if($held){$running.ReleaseMutex()};$running.Dispose()}
    Login-Task $false
    Unregister-ScheduledTask -TaskName $bootTask -Confirm:$false -ErrorAction SilentlyContinue
    $folder=Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'KeySwitch'
    foreach($name in @('KeySwitch.lnk','KeyRelay.lnk','緊急恢復鍵盤.lnk','移除 KeySwitch.lnk','移除 KeyRelay.lnk','安裝選用鍵盤驅動.lnk','移除選用鍵盤驅動.lnk')){
      Remove-Item -LiteralPath (Join-Path $folder $name) -Force -ErrorAction SilentlyContinue
    }
    if((Test-Path $folder) -and !(Get-ChildItem -LiteralPath $folder -Force)){Remove-Item -LiteralPath $folder -Force}
    Notice '已停止自動切換、移除開機排程與開始功能表捷徑。第三方 Interception 驅動需使用 DriverRemove.cmd 另外移除。'
    foreach($name in @('KeySwitch.exe','KeySwitch.ico','KeySwitch.ps1','DeviceProbe.cs','InterceptionFilter.cs','settings.json','paused.flag','function-paused.flag','activity.log','DriverSetup.ps1','DriverSetup.cmd','DriverRemove.cmd','Emergency-Recover.cmd','Guide.txt')){
      Remove-Item -LiteralPath (Join-Path $dir $name) -Force -ErrorAction SilentlyContinue
    }
    if((Test-Path $dir) -and !(Get-ChildItem -LiteralPath $dir -Force)){Remove-Item -LiteralPath $dir -Force}
    Remove-Item -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\KeySwitch' -Recurse -Force -ErrorAction SilentlyContinue

  }catch{Notice "移除未完成：$_" 'Error';exit 1}
  exit
}
if($WatchPid -gt 0){
  try{
    $parent=Get-Process -Id $WatchPid -ErrorAction SilentlyContinue
    if($parent){$parent.WaitForExit()}
    With-Lock {
      $j=Read-Json $journal
      if($j -and $j.Token -eq $WatchToken){Set-Content -LiteralPath $pause -Value 'WATCHDOG' -Encoding ASCII;Restore-Inner $WatchToken;Log 'Watchdog recovery'}
    }
  }catch{Log "Watchdog failed: $_"}
  exit
}
# UI starts only in an interactive session.
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$uiMutex=New-Object System.Threading.Mutex($false,'Global\KeySwitch.UI.v1')
try{$uiHeld=$uiMutex.WaitOne(0)}catch [System.Threading.AbandonedMutexException]{$uiHeld=$true}
if(!$uiHeld){exit}
$script:token=[Guid]::NewGuid().ToString('N')
$script:cfg=Read-Json $config
if(!$script:cfg){$script:cfg=[pscustomobject]@{Internal='';External='';Armed=$false;Startup=$false}}
foreach($property in (@{ShotKey=0;ShotOnlyUSB=$false;ShotReceiver=''}).GetEnumerator()){
  if(!$script:cfg.PSObject.Properties[$property.Key]){$script:cfg | Add-Member -NotePropertyName $property.Key -NotePropertyValue $property.Value}
}
if(!$script:cfg.PSObject.Properties['ShortcutRules']){
  $initial=@()
  if([int]$script:cfg.ShotKey -gt 0){
    $initial+= [pscustomobject]@{Key=[int]$script:cfg.ShotKey;Modifiers=0;Action='Clipboard'}
    $initial+= [pscustomobject]@{Key=[int]$script:cfg.ShotKey;Modifiers=8;Action='Save'}
  }
  $script:cfg | Add-Member -NotePropertyName 'ShortcutRules' -NotePropertyValue $initial
}
if(!$script:cfg.PSObject.Properties['FunctionRows']){$script:cfg | Add-Member -NotePropertyName FunctionRows -NotePropertyValue @()}
if(!$script:cfg.PSObject.Properties['FunctionRowsEnabled']){$script:cfg | Add-Member -NotePropertyName FunctionRowsEnabled -NotePropertyValue $false}
if(!$script:cfg.PSObject.Properties['ShortcutsEnabled']){$script:cfg | Add-Member -NotePropertyName ShortcutsEnabled -NotePropertyValue $true}
$script:armed=$false
$script:baseline=$null
$script:filter=$null
$script:filterLast=''
$script:closing=$false
$script:busy=$false
$script:presentCount=0
$f=New-Object Windows.Forms.Form
$f.Text='KeyRelay 3.1.0 Beta | 鍵盤管理'
$f.ClientSize=New-Object Drawing.Size(780,530)
$f.FormBorderStyle='FixedSingle';$f.MaximizeBox=$false
$f.StartPosition='CenterScreen'
$f.Font=New-Object Drawing.Font('Microsoft JhengHei UI',10)
$f.AutoScaleMode=[Windows.Forms.AutoScaleMode]::Dpi
$dark=$false
try{$dark=(Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0}catch{}
$baseColor=if($dark){[Drawing.Color]::FromArgb(24,24,25)}else{[Drawing.Color]::FromArgb(249,248,246)}
$ink=if($dark){[Drawing.Color]::FromArgb(241,240,238)}else{[Drawing.Color]::FromArgb(27,27,29)}
$muted=if($dark){[Drawing.Color]::FromArgb(174,174,175)}else{[Drawing.Color]::FromArgb(104,104,107)}
$surface=if($dark){[Drawing.Color]::FromArgb(41,41,43)}else{[Drawing.Color]::White}
$line=if($dark){[Drawing.Color]::FromArgb(65,65,67)}else{[Drawing.Color]::FromArgb(220,219,216)}
$primary=if($dark){[Drawing.Color]::FromArgb(242,241,239)}else{[Drawing.Color]::FromArgb(29,29,31)}
$primaryText=if($dark){[Drawing.Color]::FromArgb(25,25,26)}else{[Drawing.Color]::White}
$f.BackColor=$baseColor;$f.ForeColor=$ink
function Label($t,$x,$y,$w,$h){
  $c=New-Object Windows.Forms.Label
  $c.Text=$t;$c.Location=New-Object Drawing.Point($x,$y);$c.Size=New-Object Drawing.Size($w,$h);$c.ForeColor=$ink;$f.Controls.Add($c);return $c
}
function Style-Button($c,[bool]$primaryButton=$false){
  $c.FlatStyle='Flat';$c.FlatAppearance.BorderColor=$line;$c.FlatAppearance.BorderSize=1
  $c.BackColor=$surface;$c.ForeColor=$ink
  if($primaryButton){$c.BackColor=$primary;$c.ForeColor=$primaryText;$c.FlatAppearance.BorderSize=0}
}
function Button($t,$x,$y,$w,$h){
  $c=New-Object Windows.Forms.Button
  $c.Text=$t;$c.Location=New-Object Drawing.Point($x,$y);$c.Size=New-Object Drawing.Size($w,$h);Style-Button $c;$f.Controls.Add($c);return $c
}
function Combo($x,$y){
  $c=New-Object Windows.Forms.ComboBox
  $c.DropDownStyle='DropDownList';$c.Location=New-Object Drawing.Point($x,$y);$c.Size=New-Object Drawing.Size(732,30);$c.DropDownWidth=1000;$c.BackColor=$surface;$c.ForeColor=$ink;$f.Controls.Add($c);return $c
}
$brandPicture=New-Object Windows.Forms.PictureBox
$brandPicture.Location=New-Object Drawing.Point(24,21);$brandPicture.Size=New-Object Drawing.Size(50,50)
$brandPicture.SizeMode='Zoom'
try{$brandIcon=New-Object Drawing.Icon((Join-Path $dir 'KeySwitch.ico'),(New-Object Drawing.Size(64,64)));$brandPicture.Image=$brandIcon.ToBitmap();$brandIcon.Dispose()}catch{}
$f.Controls.Add($brandPicture)
$title=Label 'KeyRelay' 88 15 475 41
$title.Font=New-Object Drawing.Font('Segoe UI',24,[Drawing.FontStyle]::Bold)
$sub=Label '鍵盤切換・自訂快捷鍵' 90 57 540 25
$sub.ForeColor=$muted
$ver=Label '3.1.0 Beta' 627 26 125 26
$ver.TextAlign='MiddleRight';$ver.ForeColor=$muted
$status=Label '正在準備…' 24 96 732 43
$status.ForeColor=if($dark){[Drawing.Color]::FromArgb(174,214,191)}else{[Drawing.Color]::FromArgb(32,94,63)}
$scanProgress=New-Object Windows.Forms.ProgressBar
$scanProgress.Location=New-Object Drawing.Point(24,139)
$scanProgress.Size=New-Object Drawing.Size(732,6)
$scanProgress.Style=[Windows.Forms.ProgressBarStyle]::Marquee
$scanProgress.MarqueeAnimationSpeed=30
$scanProgress.Visible=$false
$f.Controls.Add($scanProgress)
$null=Label '內建鍵盤（HPQ8001）' 24 160 460 25
$bBase=Button '斷開後掃描' 586 152 170 34
$in=Combo 24 190
$caption1=Label '先斷開外接 USB／藍牙鍵盤，再掃描內建鍵盤。' 24 225 732 24
$caption1.ForeColor=$muted
$null=Label '外接鍵盤' 24 263 460 25
$bScan=Button '連接後掃描' 586 254 170 34
$ex=Combo 24 292
$caption2=Label '重新連接外接鍵盤並掃描；選擇後用下方欄位測試。' 24 328 732 24
$caption2.ForeColor=$muted
$test=New-Object Windows.Forms.TextBox
$test.Location=New-Object Drawing.Point(24,356);$test.Size=New-Object Drawing.Size(732,30);$test.BackColor=$surface;$test.ForeColor=$ink;$f.Controls.Add($test)
$startup=New-Object Windows.Forms.CheckBox
$startup.Text='登入時啟動（屏蔽仍需手動啟用）';$startup.Location=New-Object Drawing.Point(24,400);$startup.Size=New-Object Drawing.Size(560,28);$startup.Checked=[bool]$script:cfg.Startup;$f.Controls.Add($startup)
$bArm=Button '啟用輸入屏蔽' 24 447 152 42
$bStop=Button '緊急恢復／暫停' 186 447 154 42
$bShot=Button '快捷鍵管理' 350 447 128 42
$bFn=Button '功能列設定' 488 447 128 42
$bHide=Button '縮小至系統匣' 626 447 130 42
Style-Button $bArm $true
$bStop.ForeColor=if($dark){[Drawing.Color]::FromArgb(238,159,159)}else{[Drawing.Color]::FromArgb(151,49,49)}
$footer=Label '主要支援 HP Victus 15（HPQ8001）｜其他型號尚未驗證' 24 500 732 24
$footer.ForeColor=$muted

$tip=New-Object Windows.Forms.NotifyIcon
if(Test-Path (Join-Path $dir 'KeySwitch.ico')){$tip.Icon=New-Object Drawing.Icon((Join-Path $dir 'KeySwitch.ico'))}else{$tip.Icon=[Drawing.SystemIcons]::Application};$f.Icon=$tip.Icon;$tip.Text='KeyRelay 鍵盤管理';$tip.Visible=$true
$menu=New-Object Windows.Forms.ContextMenuStrip
$mOpen=$menu.Items.Add('開啟設定')
$mShot=$menu.Items.Add('快捷鍵管理')
$mFn=$menu.Items.Add('功能列設定')
$mFnOff=$menu.Items.Add('暫停功能列反轉')
$mShotOff=$menu.Items.Add('暫停所有自訂快捷鍵')
$mStop=$menu.Items.Add('緊急恢復／暫停')
$mExit=$menu.Items.Add('恢復並離開')
$tip.ContextMenuStrip=$menu
function State([string]$s){$status.Text=$s;Log $s}
function Show-Window{$f.Show();$f.WindowState='Normal';$f.Activate()}
function Populate($box,$devices,$selected){
  $box.Items.Clear();$box.DisplayMember='Display'
  foreach($d in @($devices)){
    $o=[pscustomobject]@{Id=$d.InstanceId;Kind=$d.Kind;Display=("[$($d.Kind)] $($d.FriendlyName)  |  $($d.InstanceId)")}
    $idx=$box.Items.Add($o)
    if($d.InstanceId -eq $selected){$box.SelectedIndex=$idx}
  }
  if($box.SelectedIndex -lt 0 -and $box.Items.Count -eq 1){$box.SelectedIndex=0}
}

$script:scanTask=$null
$script:scanMode=''
$script:scanStarted=[DateTime]::MinValue
$script:scanTimedOut=$false
function Scan-Buttons([bool]$enabled){
  $bBase.Enabled=$enabled;$bScan.Enabled=$enabled;$bArm.Enabled=$enabled
  $scanProgress.Visible=!$enabled
  if($enabled){$scanProgress.MarqueeAnimationSpeed=0}else{$scanProgress.MarqueeAnimationSpeed=30}
}
function Start-Scan([string]$mode){
  if(!$script:probeReady){$bArm.Enabled=$false;State '原生掃描元件無法載入，請重新安裝。';return}
  if($script:scanTask){State '上一個掃描仍在進行，請稍候。';return}
  $script:scanMode=$mode;$script:scanStarted=Get-Date;$script:scanTimedOut=$false
  Scan-Buttons $false
  $scanText=switch($mode){'baseline'{'正在掃描內建鍵盤…'} 'inserted'{'正在偵測外接 USB／藍牙鍵盤…'} default{'正在讀取鍵盤裝置…'}}
  State $scanText
  try{$script:scanTask=[KeySwitch22.DeviceProbe]::SnapshotAsync()}
  catch{Scan-Buttons $true;State "無法開始掃描：$($_.Exception.Message)"}
}
$scanTimer=New-Object Windows.Forms.Timer
$scanTimer.Interval=150
$scanTimer.Add_Tick({
  if(!$script:scanTask){return}
  if(!$script:scanTask.IsCompleted){
    if(!$script:scanTimedOut -and ((Get-Date)-$script:scanStarted).TotalSeconds -ge 12){
      $script:scanTimedOut=$true
      $scanProgress.Visible=$false;$scanProgress.MarqueeAnimationSpeed=0
      State 'Windows 裝置掃描逾時；視窗仍可操作。請等待或由系統匣恢復並離開。'
      Log 'Background keyboard inventory timed out'
    }
    return
  }
  $task=$script:scanTask;$mode=$script:scanMode;$timedOut=$script:scanTimedOut
  $script:scanTask=$null;Scan-Buttons $true
  try{
    $all=@($task.Result)
    if($timedOut){State '逾時的掃描已結束，請重新按掃描以避免使用過期的裝置結果。';return}
    if($mode -eq 'baseline'){
      $script:baseline=@($all | Where-Object {$_.Kind -ne 'Bluetooth' -or $_.Connected} | ForEach-Object {$_.InstanceId})
      $candidates=@($all | Where-Object {$_.Kind -eq 'Internal' -and (Test-HpInternal $_.InstanceId)})
      Populate $in $candidates $script:cfg.Internal
      $ex.Items.Clear()
      if($candidates.Count -eq 0){State '找不到本測試版支援的 HPQ8001 內建鍵盤。'}
      else{State "已找到 $($candidates.Count) 個內建鍵盤候選，請插回接收器或連接藍牙鍵盤。"}
    }elseif($mode -eq 'inserted'){
      $found=@($all | Where-Object {$_.Connected -and (($_.Kind -eq 'USB' -and $script:baseline -notcontains $_.InstanceId) -or $_.Kind -eq 'Bluetooth')})
      Populate $ex $found $script:cfg.External
      if($found.Count -eq 0){State '找不到已連線的外接鍵盤。藍牙請確認 Windows 顯示已連線，稍候再掃描。'}
      else{State "已找到 $($found.Count) 個可用外接鍵盤介面，請選擇並測試。"}
    }else{
      Populate $in @($all | Where-Object {$_.Kind -eq 'Internal' -and (Test-HpInternal $_.InstanceId)}) $script:cfg.Internal
      Populate $ex @($all | Where-Object {($_.InstanceId -eq $script:cfg.External -or $_.InstanceId -eq $script:cfg.ShotReceiver) -and $_.Kind -in @('USB','Bluetooth')}) $script:cfg.External
      if($script:armed){State '輸入屏蔽模式執行中'}
      else{State '準備完成。第一次使用請依序掃描並選擇鍵盤。'}
    }
  }catch{
    State "掃描失敗：$($_.Exception.Message)"
    Log "Background inventory failed: $_"
  }
})
$scanTimer.Start()

function Save-Config{Save-Json $config $script:cfg}

# Screenshot module: capture only on an explicitly registered hotkey or test click.
# Full desktop is copied or saved locally only in response to the configured shortcut.
$script:shotHelper=$null
$script:deviceWatch=$null
$script:lastDeviceSerial=0
$script:shotWanted=-1
$script:shotTask=$null
$script:shotTaskId=''
$script:shotCheckedId=''
$script:shotLastChecked=[DateTime]::MinValue
$script:shotStarted=[DateTime]::MinValue
$script:shotConnected=$false
$script:shotBluetoothContainer=[Guid]::Empty
$script:shortcutEditing=$false
$script:shortcutActions=[ordered]@{'全螢幕截圖（剪貼簿）'='Clipboard';'全螢幕截圖（儲存 PNG）'='Save';'開啟螢幕剪取'='Snip';'音量增加'='VolumeUp';'音量減少'='VolumeDown';'靜音／取消靜音'='Mute';'播放／暫停'='PlayPause';'上一首'='Previous';'下一首'='Next';'計算機'='Calculator';'檔案總管'='Explorer';'Windows 設定'='Settings';'鎖定電腦'='Lock';'亮度增加（內建螢幕）'='BrightnessUp';'亮度降低（內建螢幕）'='BrightnessDown'}
try{
  Add-Type -ReferencedAssemblies 'System.dll','System.Windows.Forms.dll','System.Drawing.dll','System.Management.dll' -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using System.Management;
namespace KeySwitch21 {
  public sealed class DeviceWatch : NativeWindow, IDisposable {
    const int WM_DEVICECHANGE=0x0219, WM_POWERBROADCAST=0x0218;
    [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)] struct Filter {
      public int Size,Type,Reserved;
      public Guid ClassGuid;
      public char Name;
    }
    [DllImport("user32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern IntPtr RegisterDeviceNotification(IntPtr recipient,ref Filter filter,uint flags);
    [DllImport("user32.dll",SetLastError=true)]
    static extern bool UnregisterDeviceNotification(IntPtr registration);
    IntPtr usb,keyboard;
    int serial;
    public int Serial { get { return serial; } }
    public bool Registered { get { return usb!=IntPtr.Zero||keyboard!=IntPtr.Zero; } }
    public DeviceWatch() {
      CreateHandle(new CreateParams());
      usb=Register(new Guid("A5DCBF10-6530-11D2-901F-00C04FB951ED"));
      keyboard=Register(new Guid("884B96C3-56EF-11D1-BC8C-00A0C91405DD"));
    }
    IntPtr Register(Guid guid) {
      Filter f=new Filter();
      f.Size=Marshal.SizeOf(typeof(Filter));f.Type=5;f.ClassGuid=guid;
      return RegisterDeviceNotification(Handle,ref f,0);
    }
    protected override void WndProc(ref Message m) {
      if(m.Msg==WM_DEVICECHANGE||m.Msg==WM_POWERBROADCAST) {
        int p=m.WParam.ToInt32();
        if((m.Msg==WM_DEVICECHANGE&&(p==7||p==0x8000||p==0x8003||p==0x8004))||
           (m.Msg==WM_POWERBROADCAST&&(p==4||p==7||p==0x12))) {
          unchecked { serial++; }
        }
      }
      base.WndProc(ref m);
    }
    public void Dispose() {
      if(usb!=IntPtr.Zero)UnregisterDeviceNotification(usb);
      if(keyboard!=IntPtr.Zero)UnregisterDeviceNotification(keyboard);
      usb=keyboard=IntPtr.Zero;DestroyHandle();
    }
  }
  public sealed class ShortcutRule {
    public uint Key {get;set;}
    public uint Modifiers {get;set;}
    public string Action {get;set;}
  }
  public sealed class CaptureBox : TextBox {
    [DllImport("user32.dll")] static extern short GetKeyState(int key);
    public uint CapturedKey {get;private set;}
    public uint CapturedModifiers {get;private set;}
    public bool MediaCommand {get;private set;}
    public bool ProbeOnly {get;set;}
    public CaptureBox(){ReadOnly=true;ShortcutsEnabled=false;Text="點一下，再按組合鍵";}
    public void SetCapture(uint key,uint modifiers) {
      CapturedKey=key;CapturedModifiers=modifiers;MediaCommand=false;
      Text=key==0?"點一下，再按組合鍵":HotkeyWindow.Describe(key,modifiers);
    }
    bool Detect(Keys data) {
      uint key=(uint)(data&Keys.KeyCode), mods=0;
      if((data&Keys.Alt)!=0)mods|=1;
      if((data&Keys.Control)!=0)mods|=2;
      if((data&Keys.Shift)!=0)mods|=4;
      if(GetKeyState(91)<0||GetKeyState(92)<0)mods|=8;
      if(key==16||key==17||key==18||key==91||key==92||(key>=160&&key<=165))return true;
      if(!ProbeOnly)SetCapture(key,mods);
      return true;
    }
    protected override bool ProcessCmdKey(ref Message msg,Keys data) {
      return Focused?Detect(data):base.ProcessCmdKey(ref msg,data);
    }
    protected override void OnKeyDown(KeyEventArgs e) {
      if(Focused){Detect(e.KeyData);e.Handled=true;e.SuppressKeyPress=true;return;}
      base.OnKeyDown(e);
    }
    protected override void WndProc(ref Message m) {
      if(Focused && m.Msg==0x0319) {
        int cmd=(int)((m.LParam.ToInt64()>>16)&0xFFF);
        uint key=0;
        switch(cmd){case 8:key=173;break;case 9:key=174;break;case 10:key=175;break;case 11:key=176;break;case 12:key=177;break;case 13:key=178;break;case 14:key=179;break;}
        if(key!=0){
          if(ProbeOnly){if(CapturedKey==0){MediaCommand=true;Text="僅多媒體指令，等待實體按鍵";}}
          else{SetCapture(key,0);MediaCommand=true;Text+="（可能僅為多媒體事件）";}
          m.Result=new IntPtr(1);return;
        }
      }
      base.WndProc(ref m);
    }
  }
  public sealed class FunctionRowRule {
    public uint Key {get;set;}
    public uint ReturnKey {get;set;}
    public string Action {get;set;}
  }
  // Opt-in software Fn inversion. Only the explicitly selected F/media keys are inspected;
  // ordinary text, modifiers and injected events are never collected or stored.
  internal sealed class FunctionRowHook : IDisposable {
    const int WH_KEYBOARD_LL=13;
    const uint WM_QUIT=0x12, WM_FN=0x8041, WM_PROBE=0x8042;
    [StructLayout(LayoutKind.Sequential)] struct KeyData {
      public uint Key, Scan, Flags, Time; public UIntPtr Extra;
    }
    [StructLayout(LayoutKind.Sequential)] struct NativeMessage {
      public IntPtr Hwnd; public uint Message; public UIntPtr WParam; public IntPtr LParam;
      public uint Time; public int X,Y; public uint Private;
    }
    delegate IntPtr HookProc(int code,IntPtr w,IntPtr l);
    [DllImport("user32.dll",SetLastError=true)] static extern IntPtr SetWindowsHookEx(int type,HookProc callback,IntPtr module,uint thread);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hook,int code,IntPtr w,IntPtr l);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll",SetLastError=true)] static extern bool PostMessage(IntPtr hwnd,uint msg,IntPtr w,IntPtr l);
    [DllImport("user32.dll")] static extern bool PeekMessage(out NativeMessage msg,IntPtr hwnd,uint min,uint max,uint remove);
    [DllImport("user32.dll")] static extern int GetMessage(out NativeMessage msg,IntPtr hwnd,uint min,uint max);
    [DllImport("user32.dll")] static extern bool PostThreadMessage(uint tid,uint msg,IntPtr w,IntPtr l);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);
    readonly HashSet<uint> keys=new HashSet<uint>(), held=new HashSet<uint>();
    readonly IntPtr target;
    readonly int generation;
    readonly bool probe;
    readonly HookProc callback;
    readonly System.Threading.ManualResetEvent ready=new System.Threading.ManualResetEvent(false);
    readonly System.Threading.Thread thread;
    volatile bool running=true;
    volatile bool installed;
    long heartbeat=Stopwatch.GetTimestamp();
    internal void Beat(){System.Threading.Interlocked.Exchange(ref heartbeat,Stopwatch.GetTimestamp());}
    bool Fresh(){return Stopwatch.GetTimestamp()-System.Threading.Interlocked.Read(ref heartbeat)<Stopwatch.Frequency*3/2;}
    uint threadId;
    internal FunctionRowHook(FunctionRowRule[] rows,IntPtr target,int generation,bool probe=false) {
      this.target=target;this.generation=generation;this.probe=probe;
      if(probe){for(uint k=112;k<=183;k++)if(IsCandidate(k))keys.Add(k);}
      else foreach(var r in rows){keys.Add(r.Key);keys.Add(r.ReturnKey);}
      callback=Handle;
      thread=new System.Threading.Thread(Loop);thread.IsBackground=true;thread.Start();
    }
    internal bool StartOK(){return ready.WaitOne(1500)&&installed;}
    void Loop() {
      IntPtr hook=IntPtr.Zero;
      try {
        threadId=GetCurrentThreadId();
        NativeMessage msg;PeekMessage(out msg,IntPtr.Zero,0,0,0);
        if(running)hook=SetWindowsHookEx(WH_KEYBOARD_LL,callback,GetModuleHandle(null),0);
        installed=hook!=IntPtr.Zero;ready.Set();
        if(installed&&running)while(GetMessage(out msg,IntPtr.Zero,0,0)>0){}
      } catch {} finally {
        if(hook!=IntPtr.Zero)UnhookWindowsHookEx(hook);
        installed=false;ready.Set();
      }
    }
    internal static bool ModifiersDown() {
      return GetAsyncKeyState(16)<0||GetAsyncKeyState(17)<0||GetAsyncKeyState(18)<0||GetAsyncKeyState(91)<0||GetAsyncKeyState(92)<0;
    }
    internal static bool IsCandidate(uint key){return (key>=112&&key<=135)||(key>=166&&key<=183);}
    internal static bool ShouldIntercept(uint key,uint flags,bool modifier,bool mapped) {
      return mapped&&IsCandidate(key)&&(flags&0x12)==0&&!modifier&&(flags&0x20)==0;
    }
    IntPtr Handle(int code,IntPtr w,IntPtr l) {
      try {
        if(!probe&&!Fresh()){held.Clear();return CallNextHookEx(IntPtr.Zero,code,w,l);}
        if(code>=0&&running) {
          uint key=(uint)Marshal.ReadInt32(l); // never parse non-candidate keys
          if(keys.Contains(key)) {
            KeyData data=(KeyData)Marshal.PtrToStructure(l,typeof(KeyData));
            if((data.Flags&0x12)==0) {
              int msg=w.ToInt32();
              if(msg==0x101||msg==0x105) {
                if(held.Remove(key))return new IntPtr(1);
              } else if(msg==0x100||msg==0x104) {
                if(probe){
                  if(ShouldIntercept(key,data.Flags,ModifiersDown(),true))PostMessage(target,WM_PROBE,new IntPtr((int)key),new IntPtr(generation));
                  return CallNextHookEx(IntPtr.Zero,code,w,l);
                }
                if(held.Contains(key))return new IntPtr(1);
                if(ShouldIntercept(key,data.Flags,ModifiersDown(),true)&&
                  PostMessage(target,WM_FN,new IntPtr((int)key),new IntPtr(generation))) {
                  held.Add(key);return new IntPtr(1);
                }
              }
            }
          }
        }
      }catch{} // fail open
      return CallNextHookEx(IntPtr.Zero,code,w,l);
    }
    public void Dispose() {
      running=false;
      if(threadId!=0)PostThreadMessage(threadId,WM_QUIT,IntPtr.Zero,IntPtr.Zero);
      if(thread.Join(500))ready.Dispose();
    }
  }
  public sealed class HotkeyWindow : NativeWindow, IDisposable {
    const int WM_HOTKEY=0x0312;
    const uint MOD_NOREPEAT=0x4000;
    [DllImport("user32.dll",SetLastError=true)] static extern bool RegisterHotKey(IntPtr hWnd,int id,uint modifiers,uint vk);
    [DllImport("user32.dll",SetLastError=true)] static extern bool UnregisterHotKey(IntPtr hWnd,int id);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll",SetLastError=true)] static extern bool LockWorkStation();
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll",SetLastError=true)] static extern IntPtr SendMessageTimeout(IntPtr hwnd,uint message,IntPtr wparam,IntPtr lparam,uint flags,uint timeout,out IntPtr result);
    [DllImport("shell32.dll")] static extern int SHGetKnownFolderPath(ref Guid folder,uint flags,IntPtr token,out IntPtr path);
    readonly Dictionary<int,ShortcutRule> active=new Dictionary<int,ShortcutRule>();
    public string LastReport {get;private set;}
    public int ActiveCount {get{return active.Count;}}
    public int FailureCount {get;private set;}
    [StructLayout(LayoutKind.Sequential)] struct KeyboardInput {public ushort Vk,Scan;public uint Flags,Time;public UIntPtr Extra;}
    [StructLayout(LayoutKind.Sequential)] struct MouseInput {public int X,Y;public uint Data,Flags,Time;public UIntPtr Extra;}
    [StructLayout(LayoutKind.Explicit)] struct InputUnion {
      [FieldOffset(0)] public KeyboardInput Keyboard;
      [FieldOffset(0)] public MouseInput Mouse;
    }
    [StructLayout(LayoutKind.Sequential)] struct Input {public uint Type;public InputUnion Data;}
    [DllImport("user32.dll",SetLastError=true)] static extern uint SendInput(uint count,Input[] inputs,int size);
    FunctionRowHook fnHook, probeHook;
    [DllImport("user32.dll")] static extern int GetMessageTime();
    public void FunctionHeartbeat(){if(fnHook!=null)fnHook.Beat();}
    CaptureBox probePlain, probeReturn;
    int probeGeneration;
    public bool StartFunctionProbe(CaptureBox plain,CaptureBox other){
      StopFunctionProbe();probePlain=plain;probeReturn=other;
      probeHook=new FunctionRowHook(new FunctionRowRule[0],Handle,probeGeneration,true);
      if(probeHook.StartOK())return true;
      StopFunctionProbe();return false;
    }
    public void StopFunctionProbe(){
      unchecked{probeGeneration++;}
      if(probeHook!=null){probeHook.Dispose();probeHook=null;}
      probePlain=null;probeReturn=null;
    }
    readonly Dictionary<uint,FunctionRowRule> fnRows=new Dictionary<uint,FunctionRowRule>();
    readonly Dictionary<uint,uint> fnReturns=new Dictionary<uint,uint>();
    int fnGeneration;
    public static bool FunctionReturnKey(uint key) {return (key>=124&&key<=135)||(key>=166&&key<=183);}
    public static bool FunctionHookDecision(uint key,uint flags,bool modifier,bool mapped) {
      return FunctionRowHook.ShouldIntercept(key,flags,modifier,mapped);
    }
    public static string ValidateFunctionRows(FunctionRowRule[] rows,ShortcutRule[] shortcuts) {
      if(rows==null||rows.Length>12)return "功能列最多 12 組。";
      var used=new HashSet<uint>();
      foreach(var r in rows) {
        if(r==null||r.Key<112||r.Key>123||!FunctionReturnKey(r.ReturnKey)||!AllowedAction(r.Action))
          return "必須選擇 F1–F12，並辨識不同的 F13–F24 或多媒體實體按鍵與有效動作。";
        if(!used.Add(r.Key)||!used.Add(r.ReturnKey))return "功能列或 Fn 輸出重複；無法安全區分。";
      }
      if(shortcuts!=null)foreach(var r in shortcuts)
        if(r!=null&&r.Modifiers==0&&used.Contains(r.Key))return "與現有單鍵快捷鍵衝突："+Describe(r.Key,0);
      return null;
    }
    public bool ActivateFunctionRows(FunctionRowRule[] rows,ShortcutRule[] shortcuts) {
      StopFunctionRows();
      string error=ValidateFunctionRows(rows,shortcuts);
      if(error!=null){LastReport+="；功能列未套用："+error;return false;}
      if(rows.Length==0)return true;
      foreach(var row in rows){
        fnRows.Add(row.Key,new FunctionRowRule{Key=row.Key,ReturnKey=row.ReturnKey,Action=row.Action});
        fnReturns.Add(row.ReturnKey,row.Key);
      }
      fnHook=new FunctionRowHook(rows,Handle,fnGeneration);
      if(!fnHook.StartOK()){StopFunctionRows();LastReport+="；功能列無法啟用，保留原按鍵。";return false;}
      fnHook.Beat();
      LastReport+="；已啟用 "+rows.Length+" 組功能列反轉";return true;
    }
    public void StopFunctionRows(){
      unchecked{fnGeneration++;}
      if(fnHook!=null){fnHook.Dispose();fnHook=null;}
      fnRows.Clear();fnReturns.Clear();
    }
    static void SendFunction(uint key) {
      Input down=new Input();down.Type=1;down.Data.Keyboard.Vk=(ushort)key;
      Input up=down;up.Data.Keyboard.Flags=2;
      uint sent=SendInput(2,new[]{down,up},Marshal.SizeOf(typeof(Input)));
      if(sent==1)SendInput(1,new[]{up},Marshal.SizeOf(typeof(Input)));
      if(sent!=2)throw new InvalidOperationException("無法送出原 F 鍵；請暫停功能列反轉。");
    }
    public static string LastCaptureError { get; private set; }
    public static string LastSavedPath { get; private set; }
    public HotkeyWindow() { CreateHandle(new CreateParams { Parent = new IntPtr(-3) }); }
    public static string Describe(uint key,uint mods) {
      string name=(key>=48&&key<=57)?((char)key).ToString():((Keys)key).ToString();
      return ((mods&2)!=0?"Ctrl + ":"")+((mods&1)!=0?"Alt + ":"")+((mods&4)!=0?"Shift + ":"")+((mods&8)!=0?"Win + ":"")+name;
    }
    public static bool AllowedAction(string action) {
      return Array.IndexOf(new[]{"Clipboard","Save","Snip","VolumeUp","VolumeDown","Mute","PlayPause","Previous","Next","Calculator","Explorer","Settings","Lock","BrightnessUp","BrightnessDown"},action)>=0;
    }
    public static bool AllowedKey(uint key,uint mods) {
      if(mods>15||key==123)return false; // F12 is reserved by Windows.
      if((key>=112&&key<=135)||key==45||key==36||key==35||key==33||key==34||key==19||key==145||(key>=173&&key<=183)||key==44)return true;
      // Ordinary typing keys may never be swallowed by a bare key or Shift-only binding.
      if((mods&11)==0)return false;
      if(((key>=48&&key<=57)||(key>=65&&key<=90))||(key>=96&&key<=111)||(key>=186&&key<=222))return true;
      return false;
    }
    public static string ValidateRules(ShortcutRule[] rules) {
      if(rules==null||rules.Length>16)return "最多 16 組快捷鍵。";
      var seen=new HashSet<uint>();
      foreach(var r in rules) {
        if(r==null||!AllowedKey(r.Key,r.Modifiers)||!AllowedAction(r.Action))return "無效或受保留的按鍵／功能。單鍵僅允許功能鍵、導覽鍵或多媒體鍵。";
        if(!seen.Add((r.Modifiers<<16)|r.Key))return "快捷鍵重複："+Describe(r.Key,r.Modifiers);
      }
      return null;
    }
    public bool ActivateRules(ShortcutRule[] rules) {
      Stop();LastReport="";FailureCount=0;
      string invalid=ValidateRules(rules);
      if(invalid!=null){LastReport=invalid;return false;}
      int id=0x4B60;
      var bad=new List<string>();
      foreach(var r in rules) {
        if(RegisterHotKey(Handle,id,MOD_NOREPEAT|r.Modifiers,r.Key))active.Add(id,new ShortcutRule{Key=r.Key,Modifiers=r.Modifiers,Action=r.Action});
        else bad.Add(Describe(r.Key,r.Modifiers)+"（"+Marshal.GetLastWin32Error().ToString()+"）");
        id++;
      }
      FailureCount=bad.Count;
      LastReport=bad.Count==0?("已啟用 "+active.Count+" 組快捷鍵"):"已啟用 "+active.Count+" 組；無法註冊："+String.Join("、",bad.ToArray());
      return bad.Count==0;
    }
    public void Stop() {
      StopFunctionRows();StopFunctionProbe();
      foreach(int id in active.Keys)UnregisterHotKey(Handle,id);
      active.Clear();
    }
    static void AppCommand(int command) {
      IntPtr hwnd=GetForegroundWindow(), result;
      if(hwnd==IntPtr.Zero||SendMessageTimeout(hwnd,0x0319,hwnd,new IntPtr(command<<16),2,350,out result)==IntPtr.Zero)
        throw new InvalidOperationException("目前應用程式沒有回應多媒體指令。");
    }
    static int brightnessBusy;
    static void ChangeBrightness(int delta) {
      if(System.Threading.Interlocked.Exchange(ref brightnessBusy,1)!=0)return;
      System.Threading.ThreadPool.QueueUserWorkItem(delegate(object unused) {
        try {
          var scope=new ManagementScope(@"root\WMI");
          var options=new System.Management.EnumerationOptions();options.Timeout=TimeSpan.FromSeconds(3);
          using(var query=new ManagementObjectSearcher(scope,new ObjectQuery("SELECT * FROM WmiMonitorBrightness WHERE Active=TRUE"),options))
          using(var results=query.Get()) {
            bool changed=false;
            foreach(ManagementObject monitor in results) {
              string id=(string)monitor["InstanceName"];
              int value=Math.Max(0,Math.Min(100,Convert.ToInt32(monitor["CurrentBrightness"])+delta));
              using(var methods=new ManagementObjectSearcher(scope,new ObjectQuery("SELECT * FROM WmiMonitorBrightnessMethods WHERE Active=TRUE"),options))
              using(var endpoints=methods.Get()) foreach(ManagementObject endpoint in endpoints) {
                if(!String.Equals(id,(string)endpoint["InstanceName"],StringComparison.OrdinalIgnoreCase))continue;
                using(var args=endpoint.GetMethodParameters("WmiSetBrightness")) {
                  args["Timeout"]=(uint)0;args["Brightness"]=(byte)value;
                  using(var result=endpoint.InvokeMethod("WmiSetBrightness",args,new InvokeMethodOptions(null,TimeSpan.FromSeconds(3)))) {
                    if(result!=null&&Convert.ToUInt32(result["ReturnValue"])==0)changed=true;
                  }
                }
              }
            }
            if(!changed)throw new InvalidOperationException("目前螢幕沒有提供 Windows 亮度控制介面。");
          }
        }catch(Exception e){MessageBox.Show(e.Message,"KeyRelay 亮度");}
        finally{System.Threading.Interlocked.Exchange(ref brightnessBusy,0);}
      });
    }
    static void RunAction(string action) {
      string windows=Environment.GetFolderPath(Environment.SpecialFolder.Windows);
      switch(action) {
        case "Clipboard": if(!Capture())throw new InvalidOperationException(LastCaptureError);break;
        case "Save": if(!SaveCapture())throw new InvalidOperationException(LastCaptureError);break;
        case "Snip": Process.Start("ms-screenclip:");break;
        case "VolumeUp": AppCommand(10);break;
        case "VolumeDown": AppCommand(9);break;
        case "Mute": AppCommand(8);break;
        case "PlayPause": AppCommand(14);break;
        case "Previous": AppCommand(12);break;
        case "Next": AppCommand(11);break;
        case "Calculator": Process.Start(Path.Combine(windows,"System32","calc.exe"));break;
        case "Explorer": Process.Start(Path.Combine(windows,"explorer.exe"));break;
        case "Settings": Process.Start("ms-settings:");break;
        case "BrightnessUp": ChangeBrightness(10);break;
        case "BrightnessDown": ChangeBrightness(-10);break;
        case "Lock": if(!LockWorkStation())throw new InvalidOperationException("無法鎖定電腦。");break;
      }
    }
    static string ScreenshotsFolder() {
      Guid folder=new Guid("B7BEDE81-DF94-4682-A7D8-57A52620B86F");
      IntPtr path=IntPtr.Zero;
      try {
        int result=SHGetKnownFolderPath(ref folder,0x8000,IntPtr.Zero,out path);
        if(result==0 && path!=IntPtr.Zero) {
          string value=Marshal.PtrToStringUni(path);
          if(!String.IsNullOrEmpty(value))return value;
        }
      } finally { if(path!=IntPtr.Zero)Marshal.FreeCoTaskMem(path); }
      string pictures=Environment.GetFolderPath(Environment.SpecialFolder.MyPictures);
      if(String.IsNullOrEmpty(pictures))throw new IOException("找不到 Windows 圖片資料夾。");
      return Path.Combine(pictures,"Screenshots");
    }
    // CreateNew prevents overwriting existing screenshots, including simultaneous captures.
    public static string SavePng(Bitmap image,string folder) {
      Directory.CreateDirectory(folder);
      string prefix="Screenshot_"+DateTime.Now.ToString("yyyy-MM-dd_HH-mm-ss-fff",CultureInfo.InvariantCulture);
      for(int i=0;i<100;i++) {
        string path=Path.Combine(folder,prefix+(i==0?"":"_"+i.ToString(CultureInfo.InvariantCulture))+".png");
        FileStream stream;
        try { stream=new FileStream(path,FileMode.CreateNew,FileAccess.Write,FileShare.None); }
        catch(IOException) { if(File.Exists(path))continue;throw; }
        try { using(stream)image.Save(stream,ImageFormat.Png); }
        catch { try { File.Delete(path); } catch {} throw; }
        return path;
      }
      throw new IOException("無法建立唯一的截圖檔名。");
    }
    public static bool Capture() { return CaptureCore(false); }
    public static bool SaveCapture() { return CaptureCore(true); }
    static bool CaptureCore(bool save) {
      LastCaptureError="";
      if(save)LastSavedPath=null;
      Bitmap image=null;
      IntPtr previous=IntPtr.Zero;
      try {
        try {
          // Physical-pixel bounds, including monitors on the left or above the primary.
          previous=SetThreadDpiAwarenessContext(new IntPtr(-4));
          if(previous==IntPtr.Zero)previous=SetThreadDpiAwarenessContext(new IntPtr(-3));
          int x=GetSystemMetrics(76), y=GetSystemMetrics(77);
          int w=GetSystemMetrics(78), h=GetSystemMetrics(79);
          if(w<=0 || h<=0 || (long)w*h>100000000L)
            throw new InvalidOperationException("無法取得合理的完整螢幕尺寸。");
          image=new Bitmap(w,h,PixelFormat.Format32bppRgb);
          using(Graphics g=Graphics.FromImage(image)) {
            g.CopyFromScreen(x,y,0,0,new Size(w,h),CopyPixelOperation.SourceCopy);
          }
        } finally {
          if(previous!=IntPtr.Zero)SetThreadDpiAwarenessContext(previous);
        }
        // Only a user-triggered action captures the screen. No network transfer.
        if(save) LastSavedPath=SavePng(image,ScreenshotsFolder());
        else Clipboard.SetImage(image);
        return true;
      } catch(Exception e) {
        LastCaptureError=e.Message;
        return false;
      } finally {
        if(image!=null)image.Dispose();
      }
    }
    protected override void WndProc(ref Message m) {
      if(m.Msg==0x8042){
        if(probeHook!=null&&m.LParam.ToInt32()==probeGeneration){
          CaptureBox box=probePlain!=null&&probePlain.Focused?probePlain:probeReturn!=null&&probeReturn.Focused?probeReturn:null;
          if(box!=null){uint key=(uint)m.WParam.ToInt32();box.SetCapture(key,0);box.Text+=String.Format(" (VK {0:X2})",key);}
        }
        return;
      }
      if(m.Msg==0x8041) {
        if(fnHook!=null&&m.LParam.ToInt32()==fnGeneration&&!FunctionRowHook.ModifiersDown()&&unchecked((uint)(Environment.TickCount-GetMessageTime()))<1500) {
          uint key=(uint)m.WParam.ToInt32(), original;
          FunctionRowRule row;
          try{
            if(fnRows.TryGetValue(key,out row))RunAction(row.Action);
            else if(fnReturns.TryGetValue(key,out original))SendFunction(original);
          }catch(Exception e){StopFunctionRows();LastReport="功能列反轉已停止："+e.Message;MessageBox.Show(LastReport,"KeyRelay 功能列");}
        }
        return;
      }
      ShortcutRule r;
      if(m.Msg==WM_HOTKEY && active.TryGetValue(m.WParam.ToInt32(),out r)) {
        long l=m.LParam.ToInt64();
        if(((l>>16)&0xFFFF)==r.Key && (l&15)==r.Modifiers) {
          try{RunAction(r.Action);}catch(Exception e){MessageBox.Show(e.Message,"KeyRelay");}
        }
        return;
      }
      base.WndProc(ref m);
    }
    public void Dispose() { Stop();DestroyHandle(); }
  }
}
'@
  $script:shotHelper=New-Object KeySwitch21.HotkeyWindow
}catch{Log "Screenshot helper unavailable: $_"}
try{
  $script:deviceWatch=New-Object KeySwitch21.DeviceWatch
  if($script:deviceWatch.Registered){Log 'USB/keyboard device notifications registered'}
  else{Log 'Device notifications unavailable; safety polling remains active'}
}catch{Log "Device notification window unavailable: $_"}
$shotForm=New-Object Windows.Forms.Form
$shotForm.Text='KeyRelay | 快捷鍵管理'
$shotForm.ClientSize=New-Object Drawing.Size(700,510)
$shotForm.FormBorderStyle='FixedDialog'
$shotForm.MaximizeBox=$false;$shotForm.MinimizeBox=$false
$shotForm.StartPosition='CenterParent'
$shotForm.Font=$f.Font;$shotForm.BackColor=$f.BackColor;$shotForm.ForeColor=$f.ForeColor
function ShotLabel($text,$x,$y,$w,$h){
  $ctl=New-Object Windows.Forms.Label
  $ctl.Text=$text;$ctl.Location=New-Object Drawing.Point($x,$y);$ctl.Size=New-Object Drawing.Size($w,$h);$shotForm.Controls.Add($ctl);return $ctl
}
function ShotButton($text,$x,$y,$w,$h){
  $ctl=New-Object Windows.Forms.Button
  $ctl.Text=$text;$ctl.Location=New-Object Drawing.Point($x,$y);$ctl.Size=New-Object Drawing.Size($w,$h);Style-Button $ctl;$shotForm.Controls.Add($ctl);return $ctl
}
$shotTitle=ShotLabel '快捷鍵' 24 18 650 32
$shotTitle.Font=New-Object Drawing.Font('Microsoft JhengHei UI',17,[Drawing.FontStyle]::Bold)
$null=ShotLabel '可設定最多 16 組快捷鍵。Fn 組合須由鍵盤傳送可辨識的按鍵；無訊號或系統保留鍵無法重新指定。' 24 57 650 48
$shotList=New-Object Windows.Forms.ListBox
$shotList.Location=New-Object Drawing.Point(24,111);$shotList.Size=New-Object Drawing.Size(652,158)
$shotForm.Controls.Add($shotList)
$null=ShotLabel '按鍵／組合鍵' 24 279 250 23
$null=ShotLabel '執行功能' 322 279 350 23
$shotCapture=$null
if($script:shotHelper){$shotCapture=New-Object KeySwitch21.CaptureBox}
else{$shotCapture=New-Object Windows.Forms.TextBox;$shotCapture.Enabled=$false}
$shotCapture.Location=New-Object Drawing.Point(24,305);$shotCapture.Size=New-Object Drawing.Size(282,30);$shotForm.Controls.Add($shotCapture)
$shotAction=New-Object Windows.Forms.ComboBox
$shotAction.DropDownStyle='DropDownList';$shotAction.Location=New-Object Drawing.Point(322,305);$shotAction.Size=New-Object Drawing.Size(354,30)
foreach($name in $script:shortcutActions.Keys){[void]$shotAction.Items.Add($name)}
$shotAction.SelectedIndex=0;$shotForm.Controls.Add($shotAction)
$shotAdd=ShotButton '新增' 24 345 90 32
$shotEdit=ShotButton '修改選取' 124 345 110 32
$shotDelete=ShotButton '刪除選取' 244 345 110 32
$shotOnly=New-Object Windows.Forms.CheckBox
$shotOnly.Text='只在指定 USB／藍牙鍵盤連線時啟用';$shotOnly.Location=New-Object Drawing.Point(24,387);$shotOnly.Size=New-Object Drawing.Size(450,28);$shotForm.Controls.Add($shotOnly)
$shotEnabled=New-Object Windows.Forms.CheckBox
$shotEnabled.Text='啟用快捷鍵';$shotEnabled.Location=New-Object Drawing.Point(490,387);$shotEnabled.Size=New-Object Drawing.Size(180,28);$shotForm.Controls.Add($shotEnabled)
$shotStatus=ShotLabel '尚未啟用' 24 419 652 42
$shotApply=ShotButton '儲存並套用' 24 462 145 34
Style-Button $shotApply $true
$shotClose=ShotButton '取消／關閉' 531 462 145 34
$shotTest=ShotButton '測試截圖' 181 462 110 34
$shotSave=ShotButton '測試儲存' 303 462 110 34
$script:editableRules=@()
function Get-ShortcutRules($source){
  $result=New-Object 'System.Collections.Generic.List[KeySwitch21.ShortcutRule]'
  foreach($entry in @($source)){
    if($null -eq $entry){continue}
    $r=New-Object KeySwitch21.ShortcutRule
    $r.Key=[uint32]$entry.Key;$r.Modifiers=[uint32]$entry.Modifiers;$r.Action=[string]$entry.Action
    $result.Add($r)
  }
  return $result.ToArray()
}
function Action-Name([string]$action){
  foreach($name in $script:shortcutActions.Keys){if($script:shortcutActions[$name] -eq $action){return $name}}
  return $action
}
function Render-Rules{
  $shotList.Items.Clear()
  foreach($r in $script:editableRules){[void]$shotList.Items.Add( ('{0}    →    {1}' -f [KeySwitch21.HotkeyWindow]::Describe($r.Key,$r.Modifiers),(Action-Name $r.Action)) )}
}
function Update-Shot([switch]$Force){
  if(!$script:shotHelper){$shotStatus.Text='快捷鍵元件不可用。';return}
  if($script:shortcutEditing){return}
  try{
    [KeySwitch21.ShortcutRule[]]$rules=@(Get-ShortcutRules $script:cfg.ShortcutRules)
    if(!$script:cfg.ShortcutsEnabled){[KeySwitch21.ShortcutRule[]]$rules=@()}
    [KeySwitch21.FunctionRowRule[]]$fnRules=@()
    if($script:cfg.FunctionRowsEnabled -and (Test-Path -LiteralPath $fnPause)){
      $script:cfg.FunctionRowsEnabled=$false;$script:shotWanted=-1;Save-Config
    }
    if($script:cfg.FunctionRowsEnabled){$fnRules=@(Get-FunctionRows $script:cfg.FunctionRows)}
    $requested=($rules.Count -gt 0 -or $fnRules.Count -gt 0)
    $waiting=$false
    if($requested -and $script:cfg.ShotOnlyUSB){
      $id=[string]$script:cfg.ShotReceiver
      if($Force -or $script:shotCheckedId -ne $id){
        $script:shotConnected=$false;$script:shotBluetoothContainer=[Guid]::Empty;$script:shotLastChecked=[DateTime]::MinValue
      }
      if($script:shotTask -and $script:shotTask.IsCompleted){
        $task=$script:shotTask;$script:shotTask=$null
        if($script:shotTaskId -eq $id -and ((Get-Date)-$script:shotStarted).TotalMilliseconds -le 2500){
          $found=@($task.Result | Where-Object {$_.InstanceId -eq $id -and $_.Kind -in @('USB','Bluetooth') -and $_.Connected})
          $script:shotConnected=$found.Count -eq 1
          $script:shotBluetoothContainer=[Guid]::Empty
          if($script:shotConnected -and $found[0].Kind -eq 'Bluetooth'){$script:shotBluetoothContainer=$found[0].ContainerId}
          $script:shotCheckedId=$id;$script:shotLastChecked=Get-Date
        }
      }
      $age=((Get-Date)-$script:shotLastChecked).TotalMilliseconds
      if((Safe-Id $id) -and !$script:shotTask -and ($age -ge 1200 -or $script:shotCheckedId -ne $id)){
        $script:shotTaskId=$id;$script:shotStarted=Get-Date
        $script:shotTask=[KeySwitch22.DeviceProbe]::SnapshotAsync()
      }
      if($script:shotBluetoothContainer -ne [Guid]::Empty -and ![KeySwitch22.DeviceProbe]::BluetoothConnected($script:shotBluetoothContainer)){$script:shotConnected=$false}
      if(!(Safe-Id $id) -or !$script:shotConnected -or $age -gt 2500){$requested=$false;$waiting=$true}
    }
    $wanted=if($requested){1}elseif($waiting){2}else{0}
    if(!$Force -and $script:shotWanted -eq $wanted){if($requested){$script:shotHelper.FunctionHeartbeat()};return}
    $script:shotWanted=$wanted
    if(!$requested){$script:shotHelper.Stop();$shotStatus.Text=if($waiting){'指定外接鍵盤未連接，快捷鍵已暫停。'}else{'快捷鍵已關閉。'};return}
    [void]$script:shotHelper.ActivateRules($rules)
    if($fnRules.Count -gt 0){[void]$script:shotHelper.ActivateFunctionRows($fnRules,$rules)}
    $shotStatus.Text=$script:shotHelper.LastReport
  }catch{
    $script:shotHelper.Stop();$script:shotWanted=-1
    $shotStatus.Text='無法確認快捷鍵或外接鍵盤狀態，已暫停快捷鍵。'
  }
}
function Open-Shot{
  if(!$script:shotHelper){State '快捷鍵模組無法載入，請重新安裝。';return}
  $script:shortcutEditing=$true
  $script:shotHelper.Stop()
  try{
    $script:editableRules=@(Get-ShortcutRules $script:cfg.ShortcutRules)
    Render-Rules
    $shotCapture.SetCapture(0,0)
    $shotOnly.Checked=[bool]$script:cfg.ShotOnlyUSB
    $shotEnabled.Checked=[bool]$script:cfg.ShortcutsEnabled
    $shotStatus.Text='編輯時暫停快捷鍵，以便偵測按鍵。'
    $shotForm.DialogResult=[Windows.Forms.DialogResult]::None
    [void]$shotForm.ShowDialog($f)
  }finally{
    $script:shortcutEditing=$false
    Update-Shot -Force
    State $shotStatus.Text
  }
}
function Edit-Rule([bool]$replace){
  try{
    if(!$shotCapture.CapturedKey){throw '請先點選按鍵欄，再按下要設定的按鍵或 Fn 組合。'}
    if($replace -and $shotList.SelectedIndex -lt 0){throw '請先選擇要修改的規則。'}
    $rule=New-Object KeySwitch21.ShortcutRule
    $rule.Key=$shotCapture.CapturedKey;$rule.Modifiers=$shotCapture.CapturedModifiers;$rule.Action=$script:shortcutActions[[string]$shotAction.SelectedItem]
    $new=@($script:editableRules)
    if($replace){$new[$shotList.SelectedIndex]=$rule}else{$new+= $rule}
    [KeySwitch21.ShortcutRule[]]$typed=@($new)
    $issue=[KeySwitch21.HotkeyWindow]::ValidateRules($typed)
    if($issue){throw $issue}
    $script:editableRules=$new
    Render-Rules
    $shotCapture.SetCapture(0,0)
    $shotStatus.Text='已修改清單。按「儲存並套用」生效。'
  }catch{$shotStatus.Text=$_.Exception.Message}
}
$shotList.Add_SelectedIndexChanged({
  if($shotList.SelectedIndex -lt 0){return}
  $r=$script:editableRules[$shotList.SelectedIndex]
  $shotCapture.SetCapture($r.Key,$r.Modifiers)
  $shotAction.SelectedItem=Action-Name $r.Action
})
$shotAdd.Add_Click({Edit-Rule $false})
$shotEdit.Add_Click({Edit-Rule $true})
$shotDelete.Add_Click({
  $idx=$shotList.SelectedIndex
  if($idx -lt 0){return}
  $next=@()
  for($i=0;$i -lt $script:editableRules.Count;$i++){if($i -ne $idx){$next+= $script:editableRules[$i]}}
  $script:editableRules=$next;Render-Rules;$shotCapture.SetCapture(0,0)
})
$shotApply.Add_Click({
  try{
    [KeySwitch21.ShortcutRule[]]$rules=@($script:editableRules)
    $issue=[KeySwitch21.HotkeyWindow]::ValidateRules($rules)
    if($issue){throw $issue}
    if($shotEnabled.Checked -and $script:cfg.FunctionRowsEnabled){
      $issue=[KeySwitch21.HotkeyWindow]::ValidateFunctionRows([KeySwitch21.FunctionRowRule[]]@(Get-FunctionRows $script:cfg.FunctionRows),$rules)
      if($issue){throw $issue}
    }
    $id=[string]$script:cfg.ShotReceiver
    if((($rules.Count -gt 0 -and $shotEnabled.Checked) -or $script:cfg.FunctionRowsEnabled) -and $shotOnly.Checked){
      if($ex.SelectedItem -and (Safe-Id $ex.SelectedItem.Id)){$id=$ex.SelectedItem.Id}
      elseif(Safe-Id $script:cfg.External){$id=$script:cfg.External}
      if(!(Safe-Id $id)){throw '請先選擇外接 USB／藍牙鍵盤，或取消連線限定。'}
    }
    $script:cfg.ShortcutRules=@($rules);$script:cfg.ShortcutsEnabled=$shotEnabled.Checked
    $script:cfg.ShotOnlyUSB=$shotOnly.Checked;$script:cfg.ShotReceiver=$id
    Save-Config
    $shotForm.DialogResult=[Windows.Forms.DialogResult]::OK
  }catch{$shotStatus.Text=$_.Exception.Message}
})
$shotTest.Add_Click({
  if([KeySwitch21.HotkeyWindow]::Capture()){$shotStatus.Text='已複製完整螢幕到剪貼簿。'}else{$shotStatus.Text=[KeySwitch21.HotkeyWindow]::LastCaptureError}
})
$shotSave.Add_Click({
  if([KeySwitch21.HotkeyWindow]::SaveCapture()){$shotStatus.Text="已儲存：$([KeySwitch21.HotkeyWindow]::LastSavedPath)"}else{$shotStatus.Text=[KeySwitch21.HotkeyWindow]::LastCaptureError}
})
$shotClose.Add_Click({$shotForm.DialogResult=[Windows.Forms.DialogResult]::Cancel})
$bShot.Add_Click({Open-Shot})
$mShot.Add_Click({Open-Shot})
$mShotOff.Add_Click({
  try{$script:cfg.ShortcutsEnabled=$false;$script:cfg.FunctionRowsEnabled=$false;Update-Shot -Force;Save-Config;State '自訂快捷鍵與功能列已暫停；規則仍保留。'}catch{State "無法儲存快捷鍵設定：$_"}
})
foreach($c in $shotForm.Controls){
  if($c -isnot [Windows.Forms.Button]){$c.ForeColor=$ink}
  if($c -is [Windows.Forms.ComboBox] -or $c -is [Windows.Forms.TextBox] -or $c -is [Windows.Forms.ListBox]){$c.BackColor=$surface}
}

# Function-row configuration: explicit two-key calibration, opt-in, no driver.
$fnForm=New-Object Windows.Forms.Form
$fnForm.Text='KeyRelay | 功能列反轉（Fn Lock Beta）'
$fnForm.ClientSize=New-Object Drawing.Size(730,550)
$fnForm.FormBorderStyle='FixedDialog';$fnForm.MaximizeBox=$false;$fnForm.MinimizeBox=$false
$fnForm.StartPosition='CenterParent';$fnForm.AutoScaleMode='Dpi'
$fnForm.Font=$f.Font;$fnForm.BackColor=$baseColor;$fnForm.ForeColor=$ink
function FnLabel($text,$x,$y,$w,$h){
  $ctl=New-Object Windows.Forms.Label
  $ctl.Text=$text;$ctl.Location=New-Object Drawing.Point($x,$y);$ctl.Size=New-Object Drawing.Size($w,$h);$fnForm.Controls.Add($ctl);return $ctl
}
function FnButton($text,$x,$y,$w,$h){
  $ctl=New-Object Windows.Forms.Button
  $ctl.Text=$text;$ctl.Location=New-Object Drawing.Point($x,$y);$ctl.Size=New-Object Drawing.Size($w,$h);Style-Button $ctl;$fnForm.Controls.Add($ctl);return $ctl
}
$fnTitle=FnLabel '功能列反轉' 24 18 680 35
$fnTitle.Font=New-Object Drawing.Font('Microsoft JhengHei UI',17,[Drawing.FontStyle]::Bold)
$null=FnLabel '單按 F1–F12 執行指定功能；Fn + F 鍵還原原 F 鍵。逐組辨識，僅在兩種實體事件皆可辨識時套用。' 24 59 680 44
$fnList=New-Object Windows.Forms.ListView
$fnList.Location=New-Object Drawing.Point(24,111);$fnList.Size=New-Object Drawing.Size(682,156)
$fnList.View='Details';$fnList.FullRowSelect=$true;$fnList.MultiSelect=$false;$fnList.HideSelection=$false
$fnList.BackColor=$surface;$fnList.ForeColor=$ink
[void]$fnList.Columns.Add('單按 F 鍵',113);[void]$fnList.Columns.Add('執行功能',273);[void]$fnList.Columns.Add('Fn 組合送出原 F 鍵',275)
$fnForm.Controls.Add($fnList)
$null=FnLabel '① 單按 F1–F12' 24 279 210 25
$null=FnLabel '② 按 Fn + 同一個 F 鍵' 254 279 238 25
$null=FnLabel '③ 選擇執行動作' 498 279 210 25
if($script:shotHelper){
  $fnPlain=New-Object KeySwitch21.CaptureBox
  $fnReturn=New-Object KeySwitch21.CaptureBox
  $fnPlain.ProbeOnly=$true;$fnReturn.ProbeOnly=$true
}else{
  $fnPlain=New-Object Windows.Forms.TextBox;$fnReturn=New-Object Windows.Forms.TextBox
  $fnPlain.Enabled=$false;$fnReturn.Enabled=$false
}
$fnPlain.Location=New-Object Drawing.Point(24,306);$fnPlain.Size=New-Object Drawing.Size(214,30)
$fnReturn.Location=New-Object Drawing.Point(254,306);$fnReturn.Size=New-Object Drawing.Size(228,30)
foreach($ctl in @($fnPlain,$fnReturn)){$ctl.BackColor=$surface;$ctl.ForeColor=$ink;$fnForm.Controls.Add($ctl)}
$fnAction=New-Object Windows.Forms.ComboBox
$fnAction.DropDownStyle='DropDownList';$fnAction.Location=New-Object Drawing.Point(498,306);$fnAction.Size=New-Object Drawing.Size(208,30)
$fnAction.BackColor=$surface;$fnAction.ForeColor=$ink
foreach($name in $script:shortcutActions.Keys){[void]$fnAction.Items.Add($name)}
$fnAction.SelectedIndex=0;$fnForm.Controls.Add($fnAction)
$fnAdd=FnButton '加入／更新此 F 鍵' 24 348 194 33
$fnDelete=FnButton '刪除選取' 230 348 120 33
$fnReset=FnButton '清除辨識欄' 362 348 132 33
$fnEnabled=New-Object Windows.Forms.CheckBox
$fnEnabled.Text='啟用功能列反轉（全域；包含其他鍵盤）';$fnEnabled.Location=New-Object Drawing.Point(24,390);$fnEnabled.Size=New-Object Drawing.Size(682,26);$fnForm.Controls.Add($fnEnabled)
$fnOnly=New-Object Windows.Forms.CheckBox
$fnOnly.Text='只在指定 USB／藍牙鍵盤連線時啟用（與快捷鍵共用）';$fnOnly.Location=New-Object Drawing.Point(24,419);$fnOnly.Size=New-Object Drawing.Size(682,26);$fnForm.Controls.Add($fnOnly)
$fnStatus=FnLabel '辨識時暫停重映射，請確認兩欄為不同按鍵。若無訊號或只有多媒體指令，就無法反轉。' 24 450 682 48
$fnApply=FnButton '儲存並套用' 24 509 165 33
Style-Button $fnApply $true
$fnCancel=FnButton '取消／關閉' 541 509 165 33
$script:editFn=@()
function Get-FunctionRows($source){
  $result=New-Object 'System.Collections.Generic.List[KeySwitch21.FunctionRowRule]'
  foreach($entry in @($source)){
    if($null -eq $entry){continue}
    $r=New-Object KeySwitch21.FunctionRowRule
    $r.Key=[uint32]$entry.Key;$r.ReturnKey=[uint32]$entry.ReturnKey;$r.Action=[string]$entry.Action
    $result.Add($r)
  }
  return $result.ToArray()
}
function Render-FunctionRows{
  $fnList.Items.Clear()
  foreach($r in $script:editFn){
    $item=New-Object Windows.Forms.ListViewItem([KeySwitch21.HotkeyWindow]::Describe($r.Key,0))
    [void]$item.SubItems.Add((Action-Name $r.Action))
    [void]$item.SubItems.Add(('{0} → {1}' -f [KeySwitch21.HotkeyWindow]::Describe($r.ReturnKey,0),[KeySwitch21.HotkeyWindow]::Describe($r.Key,0)))
    $item.Tag=$r;[void]$fnList.Items.Add($item)
  }
}
function Active-OrdinaryRules{
  if($script:cfg.ShortcutsEnabled){Get-ShortcutRules $script:cfg.ShortcutRules}
}
function Open-FunctionRows{
  if(!$script:shotHelper){State '功能列模組無法載入，請重新安裝。';return}
  $script:shortcutEditing=$true
  $script:shotHelper.Stop()
  try{
    $script:editFn=@(Get-FunctionRows $script:cfg.FunctionRows)
    Render-FunctionRows
    $fnPlain.SetCapture(0,0);$fnReturn.SetCapture(0,0)
    $fnEnabled.Checked=[bool]$script:cfg.FunctionRowsEnabled
    $fnOnly.Checked=[bool]$script:cfg.ShotOnlyUSB
    $fnStatus.Text='用同一把鍵盤測試兩欄；無訊號或兩欄相同時不支援反轉。辨識時原功能仍可能觸發。'
    if(!$script:shotHelper.StartFunctionProbe($fnPlain,$fnReturn)){$fnStatus.Text='Windows 按鍵辨識元件無法啟用；無法新增規則。'}
    $fnForm.DialogResult=[Windows.Forms.DialogResult]::None
    [void]$fnForm.ShowDialog($f)
  }finally{
    $script:shotHelper.StopFunctionProbe()
    $script:shortcutEditing=$false
    Update-Shot -Force
    State $shotStatus.Text
  }
}
$fnList.Add_SelectedIndexChanged({
  if($fnList.SelectedItems.Count -ne 1){return}
  $r=$fnList.SelectedItems[0].Tag
  $fnAction.SelectedItem=Action-Name $r.Action
  # Recalibrate actual key output before editing a saved row.
  $fnPlain.SetCapture(0,0);$fnReturn.SetCapture(0,0)
  $fnStatus.Text='請重新辨識選取的 F 鍵及 Fn 組合，再加入／更新。'
})
$fnReset.Add_Click({$fnPlain.SetCapture(0,0);$fnReturn.SetCapture(0,0);$fnStatus.Text='已清除辨識欄，原有規則未變。'})
$fnAdd.Add_Click({
  try{
    if($fnPlain.CapturedKey -lt 112 -or $fnPlain.CapturedKey -gt 123 -or $fnPlain.CapturedModifiers -ne 0 -or $fnPlain.MediaCommand){throw '第一欄必須實際送出 F1–F12；若單按已是多媒體鍵，可能已啟用硬體 Fn Lock。'}
    if($fnReturn.CapturedModifiers -ne 0 -or $fnReturn.MediaCommand -or ![KeySwitch21.HotkeyWindow]::FunctionReturnKey($fnReturn.CapturedKey)){throw '第二欄必須送出可攔截的 F13–F24 或獨立多媒體／瀏覽器按鍵；相同 F 鍵、無訊號或只有 WM_APPCOMMAND 不支援。'}
    $r=New-Object KeySwitch21.FunctionRowRule
    $r.Key=$fnPlain.CapturedKey;$r.ReturnKey=$fnReturn.CapturedKey;$r.Action=$script:shortcutActions[[string]$fnAction.SelectedItem]
    $next=@($script:editFn | Where-Object {$_.Key -ne $r.Key});$next+= $r
    [KeySwitch21.FunctionRowRule[]]$typed=@($next)
    $issue=[KeySwitch21.HotkeyWindow]::ValidateFunctionRows($typed,[KeySwitch21.ShortcutRule[]]@(Active-OrdinaryRules))
    if($issue){throw $issue}
    $script:editFn=@($next | Sort-Object Key);Render-FunctionRows
    $fnStatus.Text=('已辨識 {0} / {1}（VK {2:X2} / {3:X2}）。儲存才生效。' -f [KeySwitch21.HotkeyWindow]::Describe($r.Key,0),[KeySwitch21.HotkeyWindow]::Describe($r.ReturnKey,0),$r.Key,$r.ReturnKey)
    $fnPlain.SetCapture(0,0);$fnReturn.SetCapture(0,0)
  }catch{$fnStatus.Text=$_.Exception.Message}
})
$fnDelete.Add_Click({
  if($fnList.SelectedItems.Count -ne 1){return}
  $key=$fnList.SelectedItems[0].Tag.Key
  $script:editFn=@($script:editFn | Where-Object {$_.Key -ne $key});Render-FunctionRows
  $fnStatus.Text='已移除選取的規則，儲存才生效。'
})
$fnApply.Add_Click({
  try{
    [KeySwitch21.FunctionRowRule[]]$rows=@($script:editFn)
    $issue=[KeySwitch21.HotkeyWindow]::ValidateFunctionRows($rows,[KeySwitch21.ShortcutRule[]]@(Active-OrdinaryRules))
    if($issue){throw $issue}
    if($fnEnabled.Checked -and $rows.Count -eq 0){throw '請先辨識至少一組不同的 F 鍵與 Fn 組合。'}
    $id=[string]$script:cfg.ShotReceiver
    if($fnOnly.Checked -and ($fnEnabled.Checked -or ($script:cfg.ShortcutsEnabled -and @($script:cfg.ShortcutRules).Count -gt 0))){
      if($ex.SelectedItem -and (Safe-Id $ex.SelectedItem.Id)){$id=$ex.SelectedItem.Id}
      elseif(Safe-Id $script:cfg.External){$id=$script:cfg.External}
      if(!(Safe-Id $id)){throw '請至主畫面選擇外接 USB／藍牙鍵盤，或取消連線限定。'}
    }
    if($fnEnabled.Checked -and (Test-Path -LiteralPath $fnPause)){Remove-Item -LiteralPath $fnPause -Force}
    $script:cfg.FunctionRows=@($rows);$script:cfg.FunctionRowsEnabled=$fnEnabled.Checked
    $script:cfg.ShotOnlyUSB=$fnOnly.Checked;$script:cfg.ShotReceiver=$id
    Save-Config
    $fnForm.DialogResult=[Windows.Forms.DialogResult]::OK
  }catch{$fnStatus.Text=$_.Exception.Message}
})
$fnCancel.Add_Click({$fnForm.DialogResult=[Windows.Forms.DialogResult]::Cancel})
$bFn.Add_Click({Open-FunctionRows})
$mFn.Add_Click({Open-FunctionRows})
$mFnOff.Add_Click({
  try{$script:cfg.FunctionRowsEnabled=$false;Update-Shot -Force;Save-Config;State '功能列反轉已暫停，原按鍵恢復。'}catch{State "無法儲存功能列設定：$_"}
})

# Bluetooth connection proof. A paired device is not necessarily connected.
# Query both protocols without initiating a connection or pairing. UI stays non-blocking.
$script:btAvailable=$false
$script:btPending=$null
$script:btStarted=0L
$script:btNext=0L
$script:btExpired=$false
function Initialize-BluetoothQuery{
  Add-Type -AssemblyName System.Runtime.WindowsRuntime
  $script:btInfo=[Windows.Devices.Enumeration.DeviceInformation,Windows.Devices.Enumeration,ContentType=WindowsRuntime]
  $script:btCollection=[Windows.Devices.Enumeration.DeviceInformationCollection,Windows.Devices.Enumeration,ContentType=WindowsRuntime]
  $script:btKind=[Windows.Devices.Enumeration.DeviceInformationKind,Windows.Devices.Enumeration,ContentType=WindowsRuntime]::AssociationEndpoint
  $classic=[Windows.Devices.Bluetooth.BluetoothDevice,Windows.Devices.Bluetooth,ContentType=WindowsRuntime]
  $le=[Windows.Devices.Bluetooth.BluetoothLEDevice,Windows.Devices.Bluetooth,ContentType=WindowsRuntime]
  $script:btSelectors=@($classic::GetDeviceSelectorFromPairingState($true),$le::GetDeviceSelectorFromPairingState($true))
  $method=[System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and $_.GetGenericArguments().Length -eq 1 -and
    $_.GetParameters().Length -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
  } | Select-Object -First 1
  if(!$method){throw 'WinRT AsTask 不可用。'}
  $script:btAsTask=$method.MakeGenericMethod($script:btCollection)
  $script:btProperties=[string[]]@('System.Devices.Aep.ContainerId','System.Devices.Aep.IsConnected','System.Devices.Aep.IsPaired')
}
function Start-BluetoothQuery{
  $tasks=@()
  foreach($selector in $script:btSelectors){
    try{
      $operation=$script:btInfo::FindAllAsync([string]$selector,$script:btProperties,$script:btKind)
      $tasks+=($script:btAsTask.Invoke($null,@($operation)))
    }catch{Log "Bluetooth protocol query unavailable: $($_.Exception.Message)"}
  }
  if($tasks.Count -eq 0){throw '無法查詢任何藍牙協定。'}
  return $tasks
}
function Read-BluetoothQuery($tasks){
  # Missing properties or failed protocol queries cannot be interpreted as connected.
  $ids=New-Object 'System.Collections.Generic.HashSet[Guid]'
  foreach($task in $tasks){
    if($task.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion){continue}
    foreach($device in $task.Result){
      try{
        $properties=$device.Properties
        $connected=$properties['System.Devices.Aep.IsConnected']
        $paired=$properties['System.Devices.Aep.IsPaired']
        $id=$properties['System.Devices.Aep.ContainerId']
        if($connected -is [bool] -and $connected -and $paired -is [bool] -and $paired -and $id -is [Guid]){
          if([KeySwitch22.DeviceProbe]::ValidContainer($id)){[void]$ids.Add($id)}
        }
      }catch{}
    }
  }
  return [Guid[]]@($ids)
}
try{
  if($script:probeReady){Initialize-BluetoothQuery;$script:btAvailable=$true}
}catch{Log "Bluetooth live status unavailable: $($_.Exception.Message)"}
function Clear-BluetoothStatus{
  [void][KeySwitch22.DeviceProbe]::PublishBluetooth([Guid[]]@(),-1)
}
function Invalidate-Bluetooth{
  Clear-BluetoothStatus
  if($script:btPending){$script:btExpired=$true}
  $script:btNext=0L
}
$btTimer=New-Object Windows.Forms.Timer
$btTimer.Interval=250
$btTimer.Add_Tick({
  if(!$script:btAvailable){return}
  $now=[Diagnostics.Stopwatch]::GetTimestamp()
  $freq=[Diagnostics.Stopwatch]::Frequency
  try{
    if($script:btPending){
      if(@($script:btPending | Where-Object {!$_.IsCompleted}).Count -eq 0){
        if(!$script:btExpired -and ($now-$script:btStarted) -le 2*$freq){
          [Guid[]]$ids=@(Read-BluetoothQuery $script:btPending)
          [void][KeySwitch22.DeviceProbe]::PublishBluetooth($ids,$script:btStarted)
        }else{Clear-BluetoothStatus}
        $script:btPending=$null;$script:btExpired=$false
        $script:btNext=$now+[long]($freq*0.65)
      }elseif(($now-$script:btStarted) -gt 2*$freq){
        # Do not start another operation until the old one completes.
        Clear-BluetoothStatus;$script:btExpired=$true
      }
    }elseif($now -ge $script:btNext){
      $script:btStarted=$now;$script:btExpired=$false
      $script:btPending=@(Start-BluetoothQuery)
    }
  }catch{
    Clear-BluetoothStatus;$script:btPending=$null;$script:btNext=$now+3*$freq
    Log "Bluetooth live status query failed: $($_.Exception.Message)"
  }
})
$btTimer.Start()

$shotTimer=New-Object Windows.Forms.Timer
$shotTimer.Interval=250
$shotTimer.Add_Tick({Update-Shot})
$shotTimer.Start()
Update-Shot -Force


function Pause-UI([switch]$All){
  if($All -and $script:cfg.FunctionRowsEnabled){
    $script:cfg.FunctionRowsEnabled=$false
    if($script:shotHelper){$script:shotHelper.StopFunctionRows()}
    $script:shotWanted=-1
  }
  $script:armed=$false;$script:cfg.Armed=$false
  if($script:filter){$script:filter.RequestStop()}
  try{
    Set-Content -LiteralPath $pause -Value 'STOP' -Encoding ASCII
    if(Test-Path -LiteralPath $journal){Stop-Auto}
    Save-Config
    if($All){State '已要求解除輸入屏蔽，功能列反轉已暫停。'}else{State '已要求解除輸入屏蔽。'}
  }catch{State "恢復未確認：$($_.Exception.Message)";Show-Window}
}
$timer=New-Object Windows.Forms.Timer
$timer.Interval=120
$timer.Add_Tick({
  if($script:deviceWatch -and $script:deviceWatch.Serial -ne $script:lastDeviceSerial){
    $script:lastDeviceSerial=$script:deviceWatch.Serial
    if($script:btAvailable){Invalidate-Bluetooth}
    if($script:cfg.ShotOnlyUSB){
      $script:shotConnected=$false;$script:shotLastChecked=[DateTime]::MinValue
      $script:shotTaskId=''
      if($script:shotHelper){$script:shotHelper.Stop();$script:shotWanted=-1}
    }
    if($script:filter){$script:filter.NotifyDeviceChange()}
  }
  if(!$script:filter){return}
  $message=$script:filter.Status
  if($message -ne $script:filterLast){
    $script:filterLast=$message;State $message
    if($script:filter.IsAwaitingProof -and $message -like "*15 秒*"){Show-Window;[void]$test.Focus()}
  }
  if(!$script:filter.IsRunning){
    $script:armed=$false;$script:cfg.Armed=$false
    $script:filter=$null
    try{Save-Config}catch{}
  }
})

$bBase.Add_Click({
  if($script:scanTask){return}
  Pause-UI
  if(Test-Path -LiteralPath $journal){return}
  $script:baseline=$null
  Start-Scan 'baseline'
})
$bScan.Add_Click({
  if($script:scanTask){return}
  if($null -eq $script:baseline){State '請先斷開外接鍵盤並完成第一步。';return}
  Start-Scan 'inserted'
})


$bArm.Add_Click({
  try{
    if(!$script:probeReady){throw '裝置掃描元件無法使用，請重新安裝。'}
    if($script:filter -and $script:filter.IsRunning){State '已在執行或解除屏蔽中。';return}
    if(!$in.SelectedItem -or !$ex.SelectedItem){throw '請先選擇兩個鍵盤。'}
    if([string]::IsNullOrWhiteSpace($test.Text)){throw '請使用外接鍵盤在測試欄輸入幾個字。'}
    $a=$in.SelectedItem.Id;$b=$ex.SelectedItem.Id;$kind=$ex.SelectedItem.Kind
    # The background service independently verifies both device IDs and their current status.
    # Do not synchronously enumerate the PnP tree on the UI thread.
    if($a -eq $b -or !(Safe-Id $a) -or !(Safe-Id $b) -or !(Test-HpInternal $a) -or $kind -notin @('USB','Bluetooth') -or ($kind -eq 'USB' -and $b -notmatch 'VID_[0-9A-F]{4}&PID_[0-9A-F]{4}')){throw '裝置安全檢查未通過。'}
    if(Test-Path -LiteralPath $journal){throw '舊版仍有未完成的復原，請先按緊急恢復。'}
    $lib=Join-Path $dir 'interception.dll'
    if(!(Test-Path -LiteralPath $lib)){throw '尚未安裝驅動，請先執行安裝包中的 DriverSetup.cmd 並重新開機。'}
    $answer=[Windows.Forms.MessageBox]::Show("測試版只屏蔽 HPQ8001 內建鍵盤輸入，不停用裝置。所選模式：$kind。請確定外接鍵盤、滑鼠或觸控板可用。藍牙只有即時連線確認且驅動辨識相符時才啟用。Interception 舊版驅動可能使裝置失效至重開機或影響遊戲反作弊。是否開始測試？",'安全確認','YesNo','Warning')
    if($answer -ne 'Yes'){return}
    $session=New-Object KeySwitch23.HpInputFilter($lib,$a,$b,$kind,$pause)
    $script:cfg.Internal=$a;$script:cfg.External=$b;$script:cfg.Armed=$false
    Save-Config
    Remove-Item -LiteralPath $pause -Force -ErrorAction SilentlyContinue
    if(Test-Path -LiteralPath $pause){throw '無法解除暫停旗標。'}
    $script:filter=$session;$script:filterLast=''
    $session.Start();$script:armed=$true
    $test.Clear()
    State '正在檢查過濾驅動及指定鍵盤…'
  }catch{State "無法啟用：$($_.Exception.Message)"}
})

$startup.Add_CheckedChanged({
  try{Login-Task $startup.Checked;$script:cfg.Startup=$startup.Checked;Save-Config;State '已更新登入啟動設定。'}
  catch{State "登入啟動設定未完成：$_"}
})
$bStop.Add_Click({Pause-UI -All})
$mStop.Add_Click({Pause-UI -All})
$bHide.Add_Click({$f.Hide()})
$mOpen.Add_Click({Show-Window})
$tip.Add_DoubleClick({Show-Window})
$mExit.Add_Click({
  Pause-UI
  if(Test-Path -LiteralPath $journal){return}
  $script:closing=$true;$f.Close()
})
$f.Add_FormClosing({
  param($sender,$e)
  if(!$script:closing -and $e.CloseReason -eq 'UserClosing'){$e.Cancel=$true;$f.Hide();return}
  $timer.Stop()
  if($script:filter){$script:filter.RequestStop();[void]$script:filter.WaitStopped(1000)}
  try{With-Lock {Restore-Inner}}catch{Log "Close recovery error: $_"}
})
try{
  if(Test-Path -LiteralPath $journal){Stop-Auto}
  Start-Scan 'saved'
}catch{State "初始化不完整：$($_.Exception.Message)"}
$timer.Start()
try{
  # A tray-only context starts hidden if login auto-start was requested.
  $f.Add_Shown({if($AtLogon -and ($script:armed -or [bool]$script:cfg.FunctionRowsEnabled -or ([bool]$script:cfg.ShortcutsEnabled -and @($script:cfg.ShortcutRules).Count -gt 0))){$f.Hide()}})
  [Windows.Forms.Application]::Run($f)
}finally{
  if($script:filter){$script:filter.RequestStop();[void]$script:filter.WaitStopped(1000)}
  $timer.Stop();$scanTimer.Stop();$scanTimer.Dispose();$tip.Visible=$false;$tip.Dispose()
  $btTimer.Stop();$btTimer.Dispose();if($script:probeReady){Clear-BluetoothStatus}
  $shotTimer.Stop();$shotTimer.Dispose();if($script:shotHelper){$script:shotHelper.Dispose()}
  $shotForm.Dispose();$fnForm.Dispose()
  if($brandPicture.Image){$brandPicture.Image.Dispose()}
  if($script:deviceWatch){$script:deviceWatch.Dispose()}
  try{With-Lock {Restore-Inner}}catch{Log "Final recovery error: $_"}
  $uiMutex.ReleaseMutex();$uiMutex.Dispose()
}
