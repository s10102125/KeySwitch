param([switch]$Install,[switch]$Recover,[switch]$BootRecover,[switch]$AtLogon,[switch]$Uninstall,[int]$WatchPid=0,[string]$WatchToken='')
$ErrorActionPreference='Stop'
$dir=Join-Path $env:ProgramFiles 'KeySwitch'
$main=Join-Path $dir 'KeySwitch.ps1'
$ps=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$pnp=Join-Path $env:SystemRoot 'System32\pnputil.exe'
$config=Join-Path $dir 'settings.json'
$journal=Join-Path $dir 'restore.json'
$pause=Join-Path $dir 'paused.flag'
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
  [Windows.Forms.MessageBox]::Show($message,'KeySwitch','OK',$kind) | Out-Null
}
function Start-MenuLinks {
  $root=[Environment]::GetFolderPath('CommonPrograms')
  $folder=Join-Path $root 'KeySwitch'
  New-Item -ItemType Directory -Path $folder -Force | Out-Null
  $shell=New-Object -ComObject WScript.Shell
  $target=Join-Path $dir 'KeySwitch.exe'
  foreach($item in @(@('KeySwitch',''),@('緊急恢復鍵盤','--recover'),@('移除 KeySwitch','--uninstall'))){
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
    if($Recover){Stop-Auto; Notice '已發出解除屏蔽與復原要求。請等候數秒；若未恢復，退出 KeySwitch 或重新開機。'}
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
    foreach($name in @('KeySwitch.lnk','緊急恢復鍵盤.lnk','移除 KeySwitch.lnk')){
      Remove-Item -LiteralPath (Join-Path $folder $name) -Force -ErrorAction SilentlyContinue
    }
    if((Test-Path $folder) -and !(Get-ChildItem -LiteralPath $folder -Force)){Remove-Item -LiteralPath $folder -Force}
    Notice '已停止自動切換、移除開機排程與開始功能表捷徑。第三方 Interception 驅動需使用 DriverRemove.cmd 另外移除。'
    foreach($name in @('KeySwitch.exe','KeySwitch.ico','KeySwitch.ps1','DeviceProbe.cs','InterceptionFilter.cs','settings.json','paused.flag','activity.log')){
      Remove-Item -LiteralPath (Join-Path $dir $name) -Force -ErrorAction SilentlyContinue
    }
    if((Test-Path $dir) -and !(Get-ChildItem -LiteralPath $dir -Force)){Remove-Item -LiteralPath $dir -Force}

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
$script:armed=$false
$script:baseline=$null
$script:filter=$null
$script:filterLast=''
$script:closing=$false
$script:busy=$false
$script:presentCount=0
$f=New-Object Windows.Forms.Form
$f.Text='KeySwitch 2.6.0 Beta | 鍵盤自動切換'
$f.ClientSize=New-Object Drawing.Size(760,510)
$f.MinimumSize=New-Object Drawing.Size(776,549)
$f.StartPosition='CenterScreen'
$f.Font=New-Object Drawing.Font('Microsoft JhengHei UI',10)
$f.AutoScaleMode=[Windows.Forms.AutoScaleMode]::Dpi
$f.BackColor=[Drawing.Color]::FromArgb(246,247,249)
function Label($t,$x,$y,$w,$h){
  $c=New-Object Windows.Forms.Label
  $c.Text=$t;$c.Location=New-Object Drawing.Point($x,$y);$c.Size=New-Object Drawing.Size($w,$h);$f.Controls.Add($c);return $c
}
function Button($t,$x,$y,$w,$h){
  $c=New-Object Windows.Forms.Button
  $c.Text=$t;$c.Location=New-Object Drawing.Point($x,$y);$c.Size=New-Object Drawing.Size($w,$h);$f.Controls.Add($c);return $c
}
function Combo($x,$y){
  $c=New-Object Windows.Forms.ComboBox
  $c.DropDownStyle='DropDownList';$c.Location=New-Object Drawing.Point($x,$y);$c.Size=New-Object Drawing.Size(710,30);$c.DropDownWidth=1000;$f.Controls.Add($c);return $c
}
$title=Label 'KeySwitch' 24 15 690 35
$title.Font=New-Object Drawing.Font('Segoe UI',20,[Drawing.FontStyle]::Bold)
$title.ForeColor=[Drawing.Color]::FromArgb(30,32,35)
$status=Label '正在準備…' 24 57 710 34
$scanProgress=New-Object Windows.Forms.ProgressBar
$scanProgress.Location=New-Object Drawing.Point(24,94)
$scanProgress.Size=New-Object Drawing.Size(710,8)
$scanProgress.Style=[Windows.Forms.ProgressBarStyle]::Marquee
$scanProgress.MarqueeAnimationSpeed=30
$scanProgress.Visible=$false
$f.Controls.Add($scanProgress)
$status.ForeColor=[Drawing.Color]::FromArgb(28,88,70)
$null=Label '1. 拔除 USB 接收器或中斷藍牙鍵盤，再按「斷開後掃描」。' 24 104 710 24
$bBase=Button '斷開後掃描' 24 132 170 32
$null=Label '2. 選擇 HPQ8001 內建鍵盤（測試版僅支援此機型）。' 24 177 710 24
$in=Combo 24 204
$null=Label '3. 插回接收器或連接藍牙鍵盤，按「連接後掃描」並選擇。' 24 246 710 24
$bScan=Button '連接後掃描' 24 272 170 32
$ex=Combo 24 310
$null=Label '確認外接鍵盤能輸入文字（僅為人工測試，不會記錄）。' 24 350 710 24
$test=New-Object Windows.Forms.TextBox
$test.Location=New-Object Drawing.Point(24,377);$test.Size=New-Object Drawing.Size(710,30);$f.Controls.Add($test)
$startup=New-Object Windows.Forms.CheckBox
$startup.Text='登入時啟動程式（屏蔽須手動啟用）';$startup.Location=New-Object Drawing.Point(24,414);$startup.Size=New-Object Drawing.Size(560,26);$startup.Checked=[bool]$script:cfg.Startup;$f.Controls.Add($startup)
$bArm=Button '啟用輸入屏蔽' 24 455 200 38
$bStop=Button '緊急恢復／暫停' 232 455 200 38
$bHide=Button '縮小至系統匣' 440 455 170 38
$bShot=Button '截圖設定' 616 455 118 38
$bStop.ForeColor=[Drawing.Color]::DarkRed
$bArm.FlatStyle='Flat'
$bArm.BackColor=[Drawing.Color]::FromArgb(32,35,39)
$bArm.ForeColor=[Drawing.Color]::White
$bArm.FlatAppearance.BorderSize=0
try{
  $dark=(Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0
  if($dark){
    $f.BackColor=[Drawing.Color]::FromArgb(26,27,30)
    $f.ForeColor=[Drawing.Color]::FromArgb(232,234,236)
    foreach($control in $f.Controls){
      $control.ForeColor=$f.ForeColor
      if($control -is [Windows.Forms.Button] -or $control -is [Windows.Forms.ComboBox] -or $control -is [Windows.Forms.TextBox]){
        $control.BackColor=[Drawing.Color]::FromArgb(44,46,50)
        if($control -is [Windows.Forms.ComboBox]){$control.BackColor=[Drawing.Color]::White;$control.ForeColor=[Drawing.Color]::FromArgb(30,32,35)}
      }
    }
    $title.ForeColor=$f.ForeColor;$status.ForeColor=[Drawing.Color]::FromArgb(142,218,176)
    $bStop.ForeColor=[Drawing.Color]::FromArgb(255,170,170)
    $bArm.BackColor=[Drawing.Color]::FromArgb(232,234,236)
    $bArm.ForeColor=[Drawing.Color]::FromArgb(26,27,30)
  }
}catch{}

$tip=New-Object Windows.Forms.NotifyIcon
if(Test-Path (Join-Path $dir 'KeySwitch.ico')){$tip.Icon=New-Object Drawing.Icon((Join-Path $dir 'KeySwitch.ico'))}else{$tip.Icon=[Drawing.SystemIcons]::Application};$f.Icon=$tip.Icon;$tip.Text='KeySwitch 鍵盤切換';$tip.Visible=$true
$menu=New-Object Windows.Forms.ContextMenuStrip
$mOpen=$menu.Items.Add('開啟設定')
$mShot=$menu.Items.Add('截圖快捷鍵設定')
$mShotOff=$menu.Items.Add('關閉截圖快捷鍵')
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
$script:shotChoices=[ordered]@{'關閉（原按鍵）'=0;'F8'=119;'F9'=120;'F10'=121;'F11'=122;'Insert'=45;'Home'=36;'End'=35;'Page Up'=33;'Page Down'=34;'Pause'=19;'Scroll Lock'=145}
try{
  Add-Type -ReferencedAssemblies 'System.dll','System.Windows.Forms.dll','System.Drawing.dll' -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Windows.Forms;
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
  public sealed class HotkeyWindow : NativeWindow, IDisposable {
    const int WM_HOTKEY=0x0312, ID=0x4B53, SAVE_ID=0x4B54;
    const uint MOD_NOREPEAT=0x4000, MOD_WIN=0x0008;
    [DllImport("user32.dll",SetLastError=true)] static extern bool RegisterHotKey(IntPtr hWnd,int id,uint modifiers,uint vk);
    [DllImport("user32.dll",SetLastError=true)] static extern bool UnregisterHotKey(IntPtr hWnd,int id);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int index);
    [DllImport("shell32.dll")] static extern int SHGetKnownFolderPath(ref Guid folder,uint flags,IntPtr token,out IntPtr path);
    public uint ActiveKey { get; private set; }
    public bool SaveActive { get; private set; }
    public int LastError { get; private set; }
    public int LastSaveError { get; private set; }
    public static string LastCaptureError { get; private set; }
    public static string LastSavedPath { get; private set; }
    public HotkeyWindow() { CreateHandle(new CreateParams { Parent = new IntPtr(-3) }); }
    public bool Activate(uint vk) {
      if(vk!=ActiveKey) {
        Stop();
        if(vk==0) return true;
        if(!RegisterHotKey(Handle,ID,MOD_NOREPEAT,vk)) { LastError=Marshal.GetLastWin32Error();return false; }
        ActiveKey=vk;LastError=0;
      }
      if(vk!=0 && !SaveActive) {
        SaveActive=RegisterHotKey(Handle,SAVE_ID,MOD_NOREPEAT|MOD_WIN,vk);
        LastSaveError=SaveActive?0:Marshal.GetLastWin32Error();
      }
      // Keep the original clipboard shortcut even if the Win combination is reserved.
      return true;
    }
    public void Stop() {
      if(SaveActive) UnregisterHotKey(Handle,SAVE_ID);
      if(ActiveKey!=0) UnregisterHotKey(Handle,ID);
      SaveActive=false;ActiveKey=0;LastSaveError=0;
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
      if(m.Msg==WM_HOTKEY && ActiveKey!=0 && ((m.LParam.ToInt64()>>16)&0xFFFF)==ActiveKey) {
        int id=m.WParam.ToInt32();
        if(id==ID || (id==SAVE_ID && SaveActive)) {
          bool ok=id==SAVE_ID?SaveCapture():Capture();
          if(!ok) MessageBox.Show("截圖失敗："+LastCaptureError,"KeySwitch");
          return;
        }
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
$shotForm.Text='截圖快捷鍵'
$shotForm.ClientSize=New-Object Drawing.Size(530,286)
$shotForm.FormBorderStyle='FixedDialog'
$shotForm.MaximizeBox=$false;$shotForm.MinimizeBox=$false
$shotForm.StartPosition='CenterScreen'
$shotForm.Font=$f.Font;$shotForm.BackColor=$f.BackColor;$shotForm.ForeColor=$f.ForeColor
function ShotLabel($text,$x,$y,$w,$h){
  $ctl=New-Object Windows.Forms.Label
  $ctl.Text=$text;$ctl.Location=New-Object Drawing.Point($x,$y);$ctl.Size=New-Object Drawing.Size($w,$h);$shotForm.Controls.Add($ctl);return $ctl
}
function ShotButton($text,$x,$y,$w,$h){
  $ctl=New-Object Windows.Forms.Button
  $ctl.Text=$text;$ctl.Location=New-Object Drawing.Point($x,$y);$ctl.Size=New-Object Drawing.Size($w,$h);$shotForm.Controls.Add($ctl);return $ctl
}
$null=ShotLabel "單按選定的按鍵：全螢幕截圖到剪貼簿（Ctrl + V）。`nWin + 同一按鍵：全螢幕 PNG 儲存至圖片／螢幕擷取畫面。" 20 18 490 44
$shotSelect=New-Object Windows.Forms.ComboBox
$shotSelect.DropDownStyle='DropDownList';$shotSelect.Location=New-Object Drawing.Point(20,67);$shotSelect.Size=New-Object Drawing.Size(490,30)
foreach($name in $script:shotChoices.Keys){[void]$shotSelect.Items.Add($name)}
$shotForm.Controls.Add($shotSelect)
$shotOnly=New-Object Windows.Forms.CheckBox
$shotOnly.Text='只在指定外接鍵盤連接時啟用（USB／藍牙）';$shotOnly.Location=New-Object Drawing.Point(20,105);$shotOnly.Size=New-Object Drawing.Size(490,30);$shotForm.Controls.Add($shotOnly)
$shotStatus=ShotLabel '尚未啟用' 20 141 490 74
$shotApply=ShotButton '套用設定' 20 225 115 36
$shotTest=ShotButton '測試複製' 145 225 115 36
$shotSave=ShotButton '測試儲存' 270 225 115 36
$shotClose=ShotButton '關閉視窗' 395 225 115 36
if($dark){
  foreach($c in $shotForm.Controls){
    $c.ForeColor=[Drawing.Color]::FromArgb(232,234,236)
    if($c -is [Windows.Forms.Button] -or $c -is [Windows.Forms.ComboBox]){$c.BackColor=[Drawing.Color]::FromArgb(44,46,50)}
  }
}
function Shot-Name([int]$key){
  foreach($name in $script:shotChoices.Keys){if([int]$script:shotChoices[$name] -eq $key){return $name}}
  return '關閉（原按鍵）'
}
function Update-Shot([switch]$Force){
  if(!$script:shotHelper){$shotStatus.Text='截圖快捷鍵元件不可用。可暫用 Win + Print Screen。';return}
  try{
    $key=[int]$script:cfg.ShotKey
    if($script:shotChoices.Values -notcontains $key){$key=0}
    $waiting=$false
    if($key -ne 0 -and $script:cfg.ShotOnlyUSB){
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
      if(!(Safe-Id $id) -or !$script:shotConnected -or $age -gt 2500){$key=0;$waiting=$true}
    }
    if(!$Force -and $script:shotWanted -eq $key){return}
    $script:shotWanted=$key
    if(!$script:shotHelper.Activate([uint32]$key)){
      $shotStatus.Text="快捷鍵被其他程式占用或無法註冊（$($script:shotHelper.LastError)）。請換一個按鍵。"
    }elseif($waiting){$shotStatus.Text='指定外接鍵盤未連接，原按鍵功能已恢復。'}
    elseif($key -eq 0){$shotStatus.Text='截圖快捷鍵已關閉，原按鍵功能已恢復。'}
    elseif($script:shotHelper.SaveActive){$shotStatus.Text="已啟用：$(Shot-Name $key) → 剪貼簿；Win + $(Shot-Name $key) → 圖片／螢幕擷取畫面。"}
    else{$shotStatus.Text="$(Shot-Name $key) 複製截圖已啟用；Win + $(Shot-Name $key) 無法註冊（$($script:shotHelper.LastSaveError)）。請換按鍵或關閉衝突的程式。"}
  }catch{
    $script:shotHelper.Stop();$script:shotWanted=-1
    $shotStatus.Text='無法確認外接鍵盤狀態，已暫停截圖快捷鍵。'
  }
}
function Open-Shot{
  $shotForm.DialogResult=[Windows.Forms.DialogResult]::None
  $shotSelect.SelectedItem=Shot-Name ([int]$script:cfg.ShotKey)
  $shotOnly.Checked=[bool]$script:cfg.ShotOnlyUSB
  Update-Shot -Force
  $shotForm.ShowDialog() | Out-Null
}
$shotApply.Add_Click({
  try{
    if(!$shotSelect.SelectedItem){throw '請選擇按鍵。'}
    $key=[int]$script:shotChoices[[string]$shotSelect.SelectedItem]
    $id=[string]$script:cfg.ShotReceiver
    if($key -ne 0 -and $shotOnly.Checked){
      if($ex.SelectedItem -and (Safe-Id $ex.SelectedItem.Id)){$id=$ex.SelectedItem.Id}
      elseif(Safe-Id $script:cfg.External){$id=$script:cfg.External}
      if(!(Safe-Id $id)){throw '請先在主視窗完成斷開／連接掃描並選擇外接鍵盤，或取消只限接收器。'}
    }
    $script:cfg.ShotKey=$key;$script:cfg.ShotOnlyUSB=$shotOnly.Checked;$script:cfg.ShotReceiver=$id
    Save-Config
    Update-Shot -Force
  }catch{$shotStatus.Text=$_.Exception.Message}
})
$shotTest.Add_Click({
  if(!$script:shotHelper){$shotStatus.Text='截圖元件不可用。';return}
  if([KeySwitch21.HotkeyWindow]::Capture()){$shotStatus.Text='完整螢幕已複製到剪貼簿，請按 Ctrl + V 貼上。'}else{$shotStatus.Text="截圖失敗：$([KeySwitch21.HotkeyWindow]::LastCaptureError)"}
})
$shotSave.Add_Click({
  if(!$script:shotHelper){$shotStatus.Text='截圖元件不可用。';return}
  if([KeySwitch21.HotkeyWindow]::SaveCapture()){$shotStatus.Text="已儲存：$([KeySwitch21.HotkeyWindow]::LastSavedPath)"}else{$shotStatus.Text="截圖失敗：$([KeySwitch21.HotkeyWindow]::LastCaptureError)"}
})
$shotClose.Add_Click({$shotForm.DialogResult=[Windows.Forms.DialogResult]::Cancel})
$bShot.Add_Click({Open-Shot})
$mShot.Add_Click({Open-Shot})
$mShotOff.Add_Click({
  try{$script:cfg.ShotKey=0;Update-Shot -Force;Save-Config;State '截圖快捷鍵已關閉。'}catch{State "無法儲存快捷鍵設定：$_"}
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
$shotTimer.Add_Tick({if(!$script:scanTask){Update-Shot}})
$shotTimer.Start()
Update-Shot -Force


function Pause-UI{
  $script:armed=$false;$script:cfg.Armed=$false
  if($script:filter){$script:filter.RequestStop()}
  try{
    Set-Content -LiteralPath $pause -Value 'STOP' -Encoding ASCII
    if(Test-Path -LiteralPath $journal){Stop-Auto}
    Save-Config
    State '已要求解除輸入屏蔽。'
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
$bStop.Add_Click({Pause-UI})
$mStop.Add_Click({Pause-UI})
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
  $f.Add_Shown({if($AtLogon -and ($script:armed -or [int]$script:cfg.ShotKey -gt 0)){$f.Hide()}})
  [Windows.Forms.Application]::Run($f)
}finally{
  if($script:filter){$script:filter.RequestStop();[void]$script:filter.WaitStopped(1000)}
  $timer.Stop();$scanTimer.Stop();$scanTimer.Dispose();$tip.Visible=$false;$tip.Dispose()
  $btTimer.Stop();$btTimer.Dispose();if($script:probeReady){Clear-BluetoothStatus}
  $shotTimer.Stop();$shotTimer.Dispose();if($script:shotHelper){$script:shotHelper.Dispose()}
  $shotForm.Dispose()
  if($script:deviceWatch){$script:deviceWatch.Dispose()}
  try{With-Lock {Restore-Inner}}catch{Log "Final recovery error: $_"}
  $uiMutex.ReleaseMutex();$uiMutex.Dispose()
}
