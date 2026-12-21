param([switch]$Install,[switch]$Recover,[switch]$BootRecover,[switch]$AtLogon,[switch]$Uninstall,[int]$WatchPid=0,[string]$WatchToken='')
$ErrorActionPreference='Stop'
$dir=Join-Path $env:ProgramFiles 'KeySwitch'
$main=Join-Path $dir 'KeySwitch.ps1'
$ps=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$pnp=Join-Path $env:SystemRoot 'System32\pnputil.exe'
$config=Join-Path $dir 'settings.json'
$journal=Join-Path $dir 'restore.json'
$pause=Join-Path $dir 'paused.flag'
$filterSessionFlag=Join-Path $dir 'filter-session.flag'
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
  [Windows.Forms.MessageBox]::Show($message,'LAYR','OK',$kind) | Out-Null
}
function Initialize-TaskbarIdentity{
  try{
    if(!('LayrShell.TaskbarIdentity' -as [type])){
      $source=Join-Path $dir 'TaskbarIdentity.cs'
      if(!(Test-Path -LiteralPath $source) -or ((Get-Item -LiteralPath $source).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Taskbar identity source unavailable'}
      Add-Type -Path $source -ReferencedAssemblies 'System.dll','System.Core.dll'
    }
    return $true
  }catch{Log "Taskbar identity unavailable: $_";return $false}
}
function Start-MenuLinks {
  $root=[Environment]::GetFolderPath('CommonPrograms')
  $folder=Join-Path $root 'KeySwitch'
  New-Item -ItemType Directory -Path $folder -Force | Out-Null
  $shell=New-Object -ComObject WScript.Shell
  $target=Join-Path $dir 'KeySwitch.exe'
  $identityReady=Initialize-TaskbarIdentity
  foreach($item in @(@('LAYR',''),@('緊急恢復鍵盤','--recover'),@('移除 LAYR','--uninstall'))){
    $link=$shell.CreateShortcut((Join-Path $folder ($item[0]+'.lnk')))
    if(Test-Path -LiteralPath $target){
      $link.TargetPath=$target;$link.Arguments=$item[1];$link.IconLocation=$target+',0'
    }else{
      $fallback=switch($item[1]){'--recover'{' -Recover'} '--uninstall'{' -Uninstall'} default{''}}
      $link.TargetPath=$ps;$link.Arguments=('-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "'+$main+'"'+$fallback)
      $link.IconLocation=(Join-Path $dir 'KeySwitch.ico')+',0'
    }
    $link.WorkingDirectory=$env:SystemRoot;$link.Save()
    if($identityReady -and $item[0] -eq 'LAYR'){
      try{[LayrShell.TaskbarIdentity]::ApplyShortcut((Join-Path $folder 'LAYR.lnk'))}catch{Log "Shortcut identity unavailable: $_"}
    }
  }
  foreach($entry in @(@('安裝選用鍵盤驅動','DriverSetup.ps1',''),@('移除選用鍵盤驅動','DriverSetup.ps1',' -Remove'))){
    $path=Join-Path $dir $entry[1]
    if(Test-Path -LiteralPath $path){
      $link=$shell.CreateShortcut((Join-Path $folder ($entry[0]+'.lnk')))
      $link.TargetPath=$ps;$link.Arguments=('-NoProfile -ExecutionPolicy Bypass -File "'+$path+'"'+$entry[2]);$link.WorkingDirectory=$env:SystemRoot;$link.Save()
    }
  }
  foreach($oldName in @('KeySwitch.lnk','KeyRelay.lnk','移除 KeySwitch.lnk','移除 KeyRelay.lnk')){Remove-Item -LiteralPath (Join-Path $folder $oldName) -Force -ErrorAction SilentlyContinue}
}
function Log([string]$v){
  try { if((Test-Path $log) -and (Get-Item $log).Length -gt 500000){Clear-Content $log}; Add-Content -LiteralPath $log -Value ("{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date),$v) -Encoding UTF8 } catch {}
}
function Save-Json($path,$obj){
  $tmp="$path.$PID.tmp"
  $obj | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $tmp -Encoding UTF8
  if(Test-Path -LiteralPath $path){$bak="$path.$PID.bak";[IO.File]::Replace($tmp,$path,$bak);Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue}else{[IO.File]::Move($tmp,$path)}
}
function Read-Json($path){if(Test-Path -LiteralPath $path){Get-Content -LiteralPath $path -Raw | ConvertFrom-Json}}
function Read-StartupConfig([string]$path){
  if(!(Test-Path -LiteralPath $path)){return}
  $info=Get-Item -LiteralPath $path -Force
  if($info.PSIsContainer -or ($info.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $info.Length -gt 1048576){throw 'Invalid or unsafe settings file.'}
  $raw=Get-Content -LiteralPath $path -Raw -Encoding UTF8
  if(!$raw -or !$raw.TrimStart().StartsWith('{')){throw 'Settings must be a JSON object.'}
  $data=ConvertFrom-Json -InputObject $raw -ErrorAction Stop
  if($data -isnot [pscustomobject]){throw 'Invalid settings object.'}
  return $data
}
function Safe-Id($id){ return ($id -is [string] -and $id.Length -gt 5 -and $id.Length -lt 1024 -and $id -match '^[A-Za-z0-9_&.{}#\\+\-]+$') }
# Use literal, case-insensitive prefixes instead of fragile escaped regular expressions.
function Test-HpInternal($id){
  if(!(Safe-Id $id)){return $false}
  return ($id.StartsWith('ACPI\HPQ8001\',[System.StringComparison]::OrdinalIgnoreCase) -or $id.StartsWith('ACPI\VEN_HPQ&DEV_8001\',[System.StringComparison]::OrdinalIgnoreCase))
}
# Auto consent is bound to the exact locally verified pair, never a wildcard.
function Test-ApprovedShieldPair($settings){
  $a=[string]$settings.Internal;$b=[string]$settings.External;$kind=[string]$settings.ExternalKind
  return ($settings.AutoShield -is [bool] -and $settings.AutoShield -and
    (Test-HpInternal $a) -and (Safe-Id $b) -and $a -ne $b -and
    $kind -in @('USB','Bluetooth') -and ($kind -ne 'USB' -or $b -match 'VID_[0-9A-F]{4}&PID_[0-9A-F]{4}') -and
    $a -eq $settings.AutoShieldInternal -and $b -eq $settings.AutoShieldExternal -and $kind -eq $settings.AutoShieldKind)
}
function Auto-ShieldDecision($settings,[bool]$paused,[bool]$recovery,[bool]$unclean,[bool]$ready){
  if($settings.AutoShield -isnot [bool] -or !$settings.AutoShield){return 'Off'}
  if($paused){return 'Paused'}
  if($recovery -or $unclean){return 'Recovery'}
  if(!(Test-ApprovedShieldPair $settings)){return 'Approval'}
  if(!$ready){return 'Unavailable'}
  return 'Ready'
}
# Pure view decision: an allocated filter session is not necessarily shielding.
function Shield-UiDecision([bool]$session,[bool]$running,[bool]$stopping,[bool]$proof,[bool]$blocked,[bool]$recoveryFailed,[bool]$scanning,[bool]$probeReady,[string]$workerStatus){
  if($recoveryFailed){return 'RecoveryFailed'}
  if($session){
    if(!$running -or $stopping){return 'Stopping'}
    if($proof){return 'Proof'}
    if($blocked){return 'Blocked'}
    if($workerStatus -like '等候指定外接鍵盤*'){return 'Waiting'}
    return 'Checking'
  }
  if($scanning){return 'Scanning'}
  if(!$probeReady){return 'Unavailable'}
  return 'Ready'
}
# Read-only candidate selection. Never substitute a new device for a remembered one.
function Resolve-SetupPair($devices,$settings){
  $internal=@($devices | Where-Object {$_.Kind -eq 'Internal' -and $_.Problem -eq 0 -and (Test-HpInternal $_.InstanceId)} | Sort-Object InstanceId -Unique)
  $external=@($devices | Where-Object {$_.Connected -and (Safe-Id $_.InstanceId) -and (($_.Kind -eq 'USB' -and $_.InstanceId -match 'VID_[0-9A-F]{4}&PID_[0-9A-F]{4}') -or $_.Kind -eq 'Bluetooth')} | Sort-Object InstanceId -Unique)
  $a='';$b='';$state='Missing'
  if($internal.Count -eq 1 -and (!$settings.Internal -or $settings.Internal -eq $internal[0].InstanceId)){$a=$internal[0].InstanceId}
  if($settings.External){
    $match=@($external | Where-Object {$_.InstanceId -eq $settings.External -and (!$settings.ExternalKind -or $_.Kind -eq $settings.ExternalKind)})
    if($match.Count -eq 1){$b=$match[0].InstanceId}
  }elseif($external.Count -eq 1){$b=$external[0].InstanceId}
  if($internal.Count -eq 0){$state='Unsupported'}
  elseif($internal.Count -gt 1 -or (!$b -and $external.Count -gt 1)){$state='Ambiguous'}
  elseif(($settings.Internal -and !$a) -or ($settings.External -and !$b)){$state='SavedMissing'}
  elseif($a -and $b){$state='Ready'}
  [pscustomobject]@{Internal=$internal;External=$external;InternalId=$a;ExternalId=$b;State=$state}
}
function Home-Action([string]$view,[bool]$hasInternal,[bool]$hasExternal,[bool]$driver,[string]$scanState){
  if($view -ne 'Ready'){return 'Wait'}
  if($hasInternal -and $hasExternal){if($driver){return 'Enable'}else{return 'Driver'}}
  if($scanState -eq 'Ambiguous' -or $scanState -eq 'SavedMissing' -or $scanState -eq 'Manual'){return 'Choose'}
  return 'Scan'
}
function Can-RememberShield($session,[bool]$paused){
  return ($null -ne $session -and $session.IsRunning -and !$session.IsStopping -and !$session.ReleaseFailed -and !$paused -and ($session.IsBlocked -or $session.IsAwaitingProof))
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

# Acquire the same lifetime lock as the installer before reading installed program files.
# Recovery and boot tasks must remain independently accessible.
if(!$Install -and !$Recover -and !$BootRecover -and !$Uninstall -and $WatchPid -le 0){
  $uiMutex=New-Object System.Threading.Mutex($false,'Global\KeySwitch.UI.v1')
  try{$uiHeld=$uiMutex.WaitOne(0)}catch [System.Threading.AbandonedMutexException]{$uiHeld=$true}
  if(!$uiHeld){$uiMutex.Dispose();exit}
  if(Test-Path -LiteralPath (Join-Path $dir 'install-in-progress.flag')){
    Notice 'LAYR 更新尚未完成。為防止不完整元件執行，暫不啟動快捷鍵及屏蔽。請重新執行官方安裝程式；緊急恢復仍可由開始功能表開啟。' 'Warning'
    $uiMutex.ReleaseMutex();$uiMutex.Dispose();exit 1
  }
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
# Attempt each independent recovery action even when another action fails.
# Report partial failure instead of claiming the keyboard has recovered.
function Invoke-RecoverySteps([scriptblock[]]$steps){
  $issues=@()
  foreach($step in $steps){
    try{& $step}catch{$issues+= $_.Exception.Message}
  }
  if($issues.Count){throw ('部分復原步驟未完成：'+($issues -join '；'))}
}
function Stop-Auto{
  Invoke-RecoverySteps @(
    {Set-Content -LiteralPath $pause -Value 'STOP' -Encoding ASCII -ErrorAction Stop},
    {With-Lock {Restore-Inner}}
  )
}
function Request-EmergencyRecovery{
  Invoke-RecoverySteps @(
    {Set-Content -LiteralPath $fnPause -Value 'STOP' -Encoding ASCII -ErrorAction Stop},
    {Stop-Auto}
  )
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
    # Install.ps1 starts the application only after releasing the installation lock.
  }catch{Notice "安裝失敗：$($_.Exception.Message)" 'Error';exit 1}
  exit
}
if(!(Test-Path -LiteralPath $dir)){Write-Host '請先安裝 LAYR。';exit 1}
if($Recover -or $BootRecover){
  try{
    if($Recover){Request-EmergencyRecovery; Notice '已發出解除屏蔽及所有自訂快捷鍵的復原要求。請等候數秒；若未恢復，退出 LAYR 或重新開機。'}
    elseif(Test-Path -LiteralPath $journal){Stop-Auto}
  }catch{Log "Recovery failed: $_"; if($Recover){Notice "恢復未確認：$_" 'Error'};exit 1}
  exit
}
if($Uninstall){
  $running=$null;$held=$false
  try{
    $running=New-Object System.Threading.Mutex($false,'Global\KeySwitch.UI.v1')
    try{$held=$running.WaitOne(0)}catch [System.Threading.AbandonedMutexException]{$held=$true}
    if(!$held){throw '請先在系統匣選擇「恢復並離開」，並等候其他安裝程序完成，再重新執行移除。'}
    Stop-Auto
    Login-Task $false
    Unregister-ScheduledTask -TaskName $bootTask -Confirm:$false -ErrorAction SilentlyContinue
    $folder=Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'KeySwitch'
    foreach($name in @('KeySwitch.lnk','KeyRelay.lnk','LAYR.lnk','緊急恢復鍵盤.lnk','移除 KeySwitch.lnk','移除 KeyRelay.lnk','移除 LAYR.lnk','安裝選用鍵盤驅動.lnk','移除選用鍵盤驅動.lnk')){
      Remove-Item -LiteralPath (Join-Path $folder $name) -Force -ErrorAction SilentlyContinue
    }
    if((Test-Path $folder) -and !(Get-ChildItem -LiteralPath $folder -Force)){Remove-Item -LiteralPath $folder -Force}
    Notice '已停止自動切換、移除開機排程與開始功能表捷徑。第三方 Interception 驅動需使用 DriverRemove.cmd 另外移除。'
    foreach($name in @('KeySwitch.exe','KeySwitch.ico','LAYR-logo.png','KeySwitch.ps1','DeviceProbe.cs','InterceptionFilter.cs','TaskbarIdentity.cs','settings.json','paused.flag','function-paused.flag','filter-session.flag','install-in-progress.flag','activity.log','DriverSetup.ps1','DriverSetup.cmd','DriverRemove.cmd','Emergency-Recover.cmd','Guide.txt')){
      Remove-Item -LiteralPath (Join-Path $dir $name) -Force -ErrorAction SilentlyContinue
    }
    if((Test-Path $dir) -and !(Get-ChildItem -LiteralPath $dir -Force)){Remove-Item -LiteralPath $dir -Force}
    Remove-Item -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\KeySwitch' -Recurse -Force -ErrorAction SilentlyContinue

  }catch{Notice "移除未完成：$_" 'Error';exit 1}
  finally{if($running){if($held){$running.ReleaseMutex()};$running.Dispose()}}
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
$script:taskbarIdentityReady=Initialize-TaskbarIdentity
if($script:taskbarIdentityReady){try{[LayrShell.TaskbarIdentity]::ApplyProcess()}catch{Log "Process taskbar identity unavailable: $_"}}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$script:token=[Guid]::NewGuid().ToString('N')
$script:firstLaunch=!(Test-Path -LiteralPath $config)
try{$script:cfg=Read-StartupConfig $config}catch{
  Log "Settings could not be read; original retained: $($_.Exception.Message)"
  try{if(Test-Path -LiteralPath $journal){Stop-Auto}}catch{Log "Settings error recovery failed: $_"}
  Notice "設定檔無法讀取，LAYR 未啟動任何快捷鍵或屏蔽，原檔未修改。請先使用開始功能表的緊急恢復（如有需要），將損壞的 settings.json 移到其他位置後重新開啟 LAYR，再透過系統匣的安全還原功能選取 $dir\settings-backups 中有效的完整備份。勿直接刪除原檔。" 'Error'
  $uiMutex.ReleaseMutex();$uiMutex.Dispose();exit 1
}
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
foreach($property in (@{ExternalKind='';AutoShield=$false;AutoShieldInternal='';AutoShieldExternal='';AutoShieldKind='';AdvancedRules=@();AdvancedEnabled=$false;Profiles=@();ActiveProfile='';DefaultProfile='';AutoProfile=$false;Theme='System';Language='zh-TW';AutoUpdate=$true;CaptureNotices=$true;ConnectionNotices=$true;CaptureFolder='';OnboardingSeen=(!$script:firstLaunch)}).GetEnumerator()){
  if(!$script:cfg.PSObject.Properties[$property.Key]){$script:cfg | Add-Member -NotePropertyName $property.Key -NotePropertyValue $property.Value}
}
if(Test-Path -LiteralPath $fnPause){
  $script:cfg.ShortcutsEnabled=$false;$script:cfg.FunctionRowsEnabled=$false;$script:cfg.AdvancedEnabled=$false;$script:cfg.AutoProfile=$false
}
$script:armed=$false
$script:baseline=$null
$script:filter=$null
$script:filterLast=''
$script:autoStartAttempted=$false
$script:autoShieldSync=$false
$script:autoShieldSession=$false
$script:filterNoticeQueue=New-Object 'System.Collections.Generic.Queue[object]'
$script:filterNoticeNext=0L
$script:closing=$false
$script:exitWatch=$null
$script:filterRecoveryFailed=$false
$script:busy=$false
$script:presentCount=0
# Keep the original fixed control geometry, but allow every window to scroll and
# fit within the current monitor's usable area, including negative monitor coordinates.
function Get-FittedBounds([Drawing.Rectangle]$bounds,[Drawing.Rectangle]$work){
  if($work.Width -le 0 -or $work.Height -le 0){return $bounds}
  $w=[Math]::Min($bounds.Width,$work.Width);$h=[Math]::Min($bounds.Height,$work.Height)
  $x=[Math]::Max($work.Left,[Math]::Min($bounds.X,$work.Right-$w))
  $y=[Math]::Max($work.Top,[Math]::Min($bounds.Y,$work.Bottom-$h))
  return [Drawing.Rectangle]::new($x,$y,$w,$h)
}
function Fit-VisibleWindow($window){
  if(!$window.Visible -or $window.WindowState -ne 'Normal'){return}
  try{
    $work=[Windows.Forms.Screen]::FromControl($window).WorkingArea
    $fit=Get-FittedBounds $window.Bounds $work
    if(!$fit.Equals($window.Bounds)){$window.Bounds=$fit}
  }catch{} # Window-management failure must not interfere with input recovery.
}
function Enable-WindowFit($window){
  $window.AutoScroll=$true;$window.MinimumSize=[Drawing.Size]::Empty
  $window.FormBorderStyle='Sizable';$window.MaximizeBox=$false
  $window.Add_Shown({param($sender,$e) Fit-VisibleWindow $sender})
  $window.Add_Activated({param($sender,$e) Fit-VisibleWindow $sender})
}
function Name-Control($control,[string]$zh,[string]$en){
  $control.AccessibleName=if($script:cfg.Language -eq 'en-US'){$en}else{$zh}
}
$f=New-Object Windows.Forms.Form
$f.Text='LAYR 4.1.1 Beta | 鍵盤管理'
$f.ClientSize=New-Object Drawing.Size(650,534)
$f.FormBorderStyle='FixedSingle';$f.MaximizeBox=$false
$f.StartPosition='CenterScreen'
$f.Font=New-Object Drawing.Font('Microsoft JhengHei UI',10)
$f.AutoScaleMode=[Windows.Forms.AutoScaleMode]::Dpi
Enable-WindowFit $f
$dark=$false
try{$dark=(Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0}catch{}
if($script:cfg.Theme -eq 'Dark'){$dark=$true}elseif($script:cfg.Theme -eq 'Light'){$dark=$false}
$baseColor=if($dark){[Drawing.Color]::FromArgb(24,24,25)}else{[Drawing.Color]::FromArgb(249,248,246)}
$ink=if($dark){[Drawing.Color]::FromArgb(241,240,238)}else{[Drawing.Color]::FromArgb(27,27,29)}
$muted=if($dark){[Drawing.Color]::FromArgb(174,174,175)}else{[Drawing.Color]::FromArgb(104,104,107)}
$surface=if($dark){[Drawing.Color]::FromArgb(41,41,43)}else{[Drawing.Color]::White}
$line=if($dark){[Drawing.Color]::FromArgb(65,65,67)}else{[Drawing.Color]::FromArgb(220,219,216)}
$primary=if($dark){[Drawing.Color]::FromArgb(242,241,239)}else{[Drawing.Color]::FromArgb(29,29,31)}
$primaryText=if($dark){[Drawing.Color]::FromArgb(25,25,26)}else{[Drawing.Color]::White}
$highContrast=[Windows.Forms.SystemInformation]::HighContrast
if($highContrast){
  $baseColor=[Drawing.SystemColors]::Control;$ink=[Drawing.SystemColors]::ControlText;$muted=$ink
  $surface=[Drawing.SystemColors]::Window;$line=[Drawing.SystemColors]::WindowText
  $primary=[Drawing.SystemColors]::Highlight;$primaryText=[Drawing.SystemColors]::HighlightText
}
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
function Load-BrandImage([string]$path){
  $source=[Drawing.Image]::FromFile($path)
  try{return [Drawing.Bitmap]::new($source)}finally{$source.Dispose()}
}
try{$brandPicture.Image=Load-BrandImage (Join-Path $dir 'LAYR-logo.png')}catch{Log 'Brand PNG unavailable';$brandPicture.Image=$null}
$f.Controls.Add($brandPicture)
$title=Label 'LAYR' 83 14 380 44
$title.Font=New-Object Drawing.Font('Segoe UI',25,[Drawing.FontStyle]::Bold)
$sub=Label '鍵盤與快捷鍵' 85 58 370 23
$sub.ForeColor=$muted
$ver=Label '4.1.1 Beta' 500 29 126 26
$ver.TextAlign='MiddleRight';$ver.ForeColor=$muted
# The dashboard has one primary action, a live status card and a permanent escape route.
$homeCard=New-Object Windows.Forms.Panel
$homeCard.Location=New-Object Drawing.Point(24,95);$homeCard.Size=New-Object Drawing.Size(602,222)
$homeCard.BackColor=$surface;$f.Controls.Add($homeCard)
function Home-Label($text,$x,$y,$w,$h){
  $ctl=Label $text $x $y $w $h;$homeCard.Controls.Add($ctl);$ctl.BackColor=$surface;return $ctl
}
$shieldBadge=Home-Label '準備中' 18 14 565 43
$shieldBadge.Font=New-Object Drawing.Font('Microsoft JhengHei UI',19,[Drawing.FontStyle]::Bold)
Name-Control $shieldBadge '目前輸入屏蔽狀態' 'Current input blocking status'
$status=Home-Label '正在準備…' 18 62 565 45
$status.ForeColor=$muted
$scanProgress=New-Object Windows.Forms.ProgressBar
$scanProgress.Location=New-Object Drawing.Point(18,113);$scanProgress.Size=New-Object Drawing.Size(565,5)
$scanProgress.Style=[Windows.Forms.ProgressBarStyle]::Marquee;$scanProgress.MarqueeAnimationSpeed=30;$scanProgress.Visible=$false
$homeCard.Controls.Add($scanProgress)
$null=Home-Label '內建鍵盤' 18 132 113 25
$homeInternal=Home-Label '尚未辨識' 135 132 448 25;$homeInternal.AutoEllipsis=$true
$null=Home-Label '外接鍵盤' 18 166 113 25
$homeExternal=Home-Label '尚未辨識' 135 166 448 25;$homeExternal.AutoEllipsis=$true
$nextStep=Label '請稍候，正在準備。' 24 327 602 46
Name-Control $nextStep '下一步操作' 'Next step'
$bArm=Button '自動辨識鍵盤' 24 380 285 47
$bPauseShield=Button '暫停屏蔽' 321 380 148 47
$bStop=Button '緊急恢復' 481 380 145 47
Style-Button $bArm $true
$bStop.ForeColor=if($highContrast){$ink}elseif($dark){[Drawing.Color]::FromArgb(238,159,159)}else{[Drawing.Color]::FromArgb(151,49,49)}
$bStudio=Button '快捷鍵與設定' 24 441 291 42
$bOptions=Button '裝置與偏好' 327 441 299 42
$footer=Label 'HP Victus 15（HPQ8001）｜其他品牌屏蔽功能尚未驗證' 24 494 602 28
$footer.ForeColor=$muted
# Advanced device controls are kept in a separate window; normal use never needs the IDs.
$deviceOptions=New-Object Windows.Forms.Form
$deviceOptions.Text='LAYR | 裝置與偏好';$deviceOptions.ClientSize=New-Object Drawing.Size(780,465)
$deviceOptions.StartPosition='CenterParent';$deviceOptions.Font=$f.Font;$deviceOptions.BackColor=$baseColor;$deviceOptions.ForeColor=$ink
$deviceOptions.AutoScaleMode='Dpi';Enable-WindowFit $deviceOptions
function Option-Label($text,$x,$y,$w,$h){$c=Label $text $x $y $w $h;$deviceOptions.Controls.Add($c);return $c}
function Option-Button($text,$x,$y,$w,$h){$c=Button $text $x $y $w $h;$deviceOptions.Controls.Add($c);return $c}
$null=Option-Label '指定裝置（只有辨識不明確時才需要手動選擇）' 24 15 570 28
$bIdentify=Option-Button '重新自動辨識' 582 12 174 35
$null=Option-Label '內建鍵盤（HPQ8001）' 24 63 460 25
$bBase=Option-Button '斷開後掃描' 582 58 174 34
$in=Combo 24 98;$deviceOptions.Controls.Add($in)
$null=Option-Label '外接鍵盤' 24 151 460 25
$bScan=Option-Button '連接後掃描' 582 146 174 34
$ex=Combo 24 185;$deviceOptions.Controls.Add($ex)
$startup=New-Object Windows.Forms.CheckBox
$startup.Text='登入 Windows 時啟動';$startup.Location=New-Object Drawing.Point(24,236);$startup.Size=New-Object Drawing.Size(340,30);$startup.Checked=[bool]$script:cfg.Startup;$deviceOptions.Controls.Add($startup)
$autoShield=New-Object Windows.Forms.CheckBox
$autoShield.Text='啟動 LAYR 時自動屏蔽';$autoShield.Location=New-Object Drawing.Point(24,274);$autoShield.Size=New-Object Drawing.Size(600,30);$autoShield.Checked=(Test-ApprovedShieldPair $script:cfg);$deviceOptions.Controls.Add($autoShield)
$autoShield.AccessibleDescription='僅記住明確核准且通過安全檢查的裝置組合。'
$bShot=Option-Button '快捷鍵管理' 24 327 170 38
$bFn=Option-Button '功能列與 Fn' 207 327 170 38
$bGuide=Option-Button '使用引導' 390 327 170 38
$bHide=Option-Button '縮小至系統匣' 573 327 183 38
$optionStatus=Option-Label '可先使用自動辨識；若多個候選，請手動選擇。' 24 376 732 36
$optionStatus.ForeColor=$muted
$bOptionsClose=Option-Button '完成' 582 416 174 34
$deviceOptions.CancelButton=$bOptionsClose
Name-Control $in '內建鍵盤裝置' 'Internal keyboard device'
Name-Control $ex '外接鍵盤裝置' 'External keyboard device'
Name-Control $status '鍵盤切換狀態' 'Keyboard switching status'
Name-Control $scanProgress '裝置掃描進度' 'Device scan progress'
$bStop.AccessibleDescription='解除內建鍵盤屏蔽並暫停所有快捷鍵，規則仍保留。'
$i=0;foreach($ctl in @($bArm,$bPauseShield,$bStop,$bStudio,$bOptions)){$ctl.TabIndex=$i;$i++}
$i=0;foreach($ctl in @($bIdentify,$bBase,$in,$bScan,$ex,$startup,$autoShield,$bShot,$bFn,$bGuide,$bHide,$bOptionsClose)){$ctl.TabIndex=$i;$i++}
# No default button is permitted to arm a filter by pressing Enter in another field.
$f.AcceptButton=$null

$tip=New-Object Windows.Forms.NotifyIcon
if(Test-Path (Join-Path $dir 'KeySwitch.ico')){$tip.Icon=New-Object Drawing.Icon((Join-Path $dir 'KeySwitch.ico'))}else{$tip.Icon=[Drawing.SystemIcons]::Application};$f.Icon=$tip.Icon;$tip.Text='LAYR 鍵盤管理';$tip.Visible=$true
if($script:taskbarIdentityReady){
  try{
    $launcher=Join-Path $dir 'KeySwitch.exe'
    $launchCommand=if(Test-Path -LiteralPath $launcher){'"'+$launcher+'"'}else{'"'+$ps+'" -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "'+$main+'"'}
    [LayrShell.TaskbarIdentity]::ApplyWindow($f.Handle,(Join-Path $dir 'KeySwitch.ico'),$launchCommand)
  }catch{Log "Window taskbar identity unavailable: $_"}
}

$menu=New-Object Windows.Forms.ContextMenuStrip
$mOpen=$menu.Items.Add('開啟設定')
$mGuide=$menu.Items.Add('首次使用引導')
$mShot=$menu.Items.Add('快捷鍵管理')
$mScreenshots=$menu.Items.Add('開啟截圖資料夾')
$mStudio=$menu.Items.Add('Keyboard Studio')
$mProfiles=$menu.Items.Add('切換設定檔')
$mFn=$menu.Items.Add('功能列設定')
$mFnOff=$menu.Items.Add('暫停功能列反轉')
$mShotOff=$menu.Items.Add('暫停所有自訂快捷鍵')
$mShieldOnly=$menu.Items.Add('只暫停輸入屏蔽（保留快捷鍵）')
$mStop=$menu.Items.Add('緊急恢復／一鍵暫停全部')
$mBackup=$menu.Items.Add('匯出完整設定備份…')
$mBackups=$menu.Items.Add('開啟升級備份資料夾')
$mRestore=$menu.Items.Add('安全還原設定備份…')
$mExit=$menu.Items.Add('恢復並離開')
$tip.ContextMenuStrip=$menu
function State([string]$s){$status.Text=$s;if($optionStatus){$optionStatus.Text=$s};Log $s}
function Show-Window{$f.Show();$f.WindowState='Normal';Fit-VisibleWindow $f;$f.Activate()}
function Populate($box,$devices,$selected){
  $box.Items.Clear();$box.DisplayMember='Display'
  foreach($d in @($devices)){
    $o=[pscustomobject]@{Id=$d.InstanceId;Kind=$d.Kind;FriendlyName=$d.FriendlyName;Display=("[$($d.Kind)] $($d.FriendlyName)  |  $($d.InstanceId)")}
    $idx=$box.Items.Add($o)
    if($d.InstanceId -eq $selected){$box.SelectedIndex=$idx}
  }
  if($box.SelectedIndex -lt 0 -and $box.Items.Count -eq 1){$box.SelectedIndex=0}
}

$script:scanTask=$null
$script:scanMode=''
$script:scanStarted=[DateTime]::MinValue
$script:scanTimedOut=$false
$script:homeScanState='None';$script:homeRescanAt=0L;$script:pendingHomeApproval=$null;$script:driverInstallRequested=$false
function Read-ShieldUiState{
  $session=$script:filter
  $running=$false;$stopping=$false;$proof=$false;$blocked=$false;$releaseFailed=$script:filterRecoveryFailed;$workerStatus=''
  if($session){
    $running=$session.IsRunning;$stopping=$session.IsStopping;$proof=$session.IsAwaitingProof;$blocked=$session.IsBlocked
    $releaseFailed=$releaseFailed -or $session.ReleaseFailed;$workerStatus=$session.Status
  }
  Shield-UiDecision ($null -ne $session) $running $stopping $proof $blocked $releaseFailed ($null -ne $script:scanTask) ([bool]$script:probeReady) $workerStatus
}
function Refresh-ShieldUi{
  $view=Read-ShieldUiState
  $english=$script:cfg.Language -eq 'en-US'
  $driver=Test-Path -LiteralPath (Join-Path $dir 'interception.dll')
  $action=Home-Action $view ([bool]$in.SelectedItem) ([bool]$ex.SelectedItem) $driver $script:homeScanState
  $badgeText=switch($view){
    'Ready'{if($english){'Blocking: off'}else{'內建鍵盤可使用'}}
    'Proof'{if($english){'Verification pending'}else{'自動監控・尚未確認'}}
    'Blocked'{if($english){'Blocking active'}else{'已啟用屏蔽'}}
    'Waiting'{if($english){'Awaiting keyboard'}else{'等待外接鍵盤'}}
    'Checking'{if($english){'Checking…'}else{'正在安全確認…'}}
    'Stopping'{if($english){'Restoring…'}else{'正在解除屏蔽…'}}
    'RecoveryFailed'{if($english){'Restart required'}else{'請重新開機'}}
    'Scanning'{if($english){'Scanning…'}else{'裝置辨識中…'}}
    default{if($english){'Unavailable'}else{'掃描元件不可用'}}
  }
  $buttonText=switch($action){
    'Enable'{if($english){'Start automatic switching'}else{'開始自動切換'}}
    'Driver'{if($english){'Install keyboard support'}else{'安裝鍵盤支援'}}
    'Choose'{if($english){'Choose keyboards'}else{'選擇鍵盤'}}
    'Scan'{if($english){'Detect keyboards'}else{'自動辨識鍵盤'}}
    default{$badgeText}
  }
  $instruction=switch($view){
    'Ready'{switch($action){
      'Enable'{if($english){'Ready. Start automatic switching; no typing test.'}else{'裝置已辨識，直接開始自動切換，不需要打字測試。'}}
      'Driver'{if($english){'Install optional keyboard support, then restart Windows.'}else{'已辨識鍵盤；首次需安裝選用鍵盤支援，完成後重新開機。'}}
      'Choose'{if($english){'Select the intended keyboards. No new device is assumed.'}else{'有多個候選或已記住的鍵盤不在。請選擇指定裝置。'}}
      default{if($script:homeScanState -eq 'Unsupported'){if($english){'This internal keyboard is not supported. Shortcuts still work.'}else{'目前筆電尚不支援內建屏蔽；仍可使用快捷鍵。'}}else{if($english){'Connect an external keyboard, then detect.'}else{'接上外接鍵盤，再按自動辨識。'}}}
    }}
    'Proof'{if($english){'No action needed. Monitoring; blocking not yet confirmed.'}else{'不需操作：背景持續確認屏蔽，尚未取得成功證據。'}}
    'Blocked'{if($english){'Use your external keyboard. Disconnect it to restore.'}else{'可使用外接鍵盤；拔除或斷線時會要求恢復內建鍵盤。'}}
    'Waiting'{if($english){'Reconnect the selected external keyboard.'}else{'接上指定外接鍵盤即可，不必再按啟用。'}}
    'Checking'{if($english){'Checking the selected devices and driver.'}else{'正在安全檢查，不需額外操作。'}}
    'Stopping'{if($english){'Wait for the internal keyboard to be restored.'}else{'請稍候：先等候完成內建鍵盤解除屏蔽。'}}
    'RecoveryFailed'{if($english){'Use the mouse to restart Windows.'}else{'用滑鼠重新開機；不要再次嘗試屏蔽。'}}
    'Scanning'{if($english){'Detecting keyboards in the background.'}else{'正在背景辨識鍵盤，不需操作。'}}
    default{if($english){'Reinstall LAYR to restore device scanning.'}else{'請重新安裝 LAYR，修復裝置掃描元件。'}}
  }
  if($nextStep.Text -ne $instruction){$nextStep.Text=$instruction}
  if($bArm.Text -ne $buttonText){$bArm.Text=$buttonText}
  if($shieldBadge.Text -ne $badgeText){$shieldBadge.Text=$badgeText}
  $bArm.Enabled=($action -ne 'Wait' -and !$script:scanTask)
  if($homeInternal){
    $a=if($in.SelectedItem){[string]$in.SelectedItem.FriendlyName}elseif($script:cfg.Internal){if($english){'Remembered (not detected)'}else{'已記住・尚未辨識'}}else{if($english){'Not detected'}else{'尚未辨識'}}
    $b=if($ex.SelectedItem){[string]$ex.SelectedItem.FriendlyName+' · '+[string]$ex.SelectedItem.Kind}elseif($script:cfg.External){if($english){'Remembered (not detected)'}else{'已記住・尚未辨識'}}else{if($english){'Not detected'}else{'尚未辨識'}}
    if($homeInternal.Text -ne $a){$homeInternal.Text=$a};if($homeExternal.Text -ne $b){$homeExternal.Text=$b}
    $bPauseShield.Enabled=($view -in @('Proof','Blocked','Waiting','Checking') -and [bool]$script:filter)
    $canSelect=(!$script:filter -and !$script:scanTask)
    foreach($ctl in @($in,$ex,$bBase,$bScan,$bIdentify)){$ctl.Enabled=$canSelect}
  }
}
function Scan-Buttons([bool]$enabled){
  foreach($ctl in @($bBase,$bScan,$bIdentify)){$ctl.Enabled=($enabled -and !$script:filter)}
  $bArm.Enabled=($enabled -and !$script:filter -and !$script:filterRecoveryFailed -and $script:probeReady)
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
      $script:homeScanState='Manual'
      $script:baseline=@($all | Where-Object {$_.Kind -ne 'Bluetooth' -or $_.Connected} | ForEach-Object {$_.InstanceId})
      $candidates=@($all | Where-Object {$_.Kind -eq 'Internal' -and (Test-HpInternal $_.InstanceId)})
      Populate $in $candidates $script:cfg.Internal
      $ex.Items.Clear()
      if($candidates.Count -eq 0){State '找不到本測試版支援的 HPQ8001 內建鍵盤。'}
      else{State "已找到 $($candidates.Count) 個內建鍵盤候選，請插回接收器或連接藍牙鍵盤。"}
    }elseif($mode -eq 'inserted'){
      $script:homeScanState='Manual'
      $found=@($all | Where-Object {$_.Connected -and (($_.Kind -eq 'USB' -and $script:baseline -notcontains $_.InstanceId) -or $_.Kind -eq 'Bluetooth')})
      Populate $ex $found $script:cfg.External
      if($found.Count -eq 0){State '找不到已連線的外接鍵盤。藍牙請確認 Windows 顯示已連線，稍候再掃描。'}
      else{State "已找到 $($found.Count) 個可用外接鍵盤介面，請選擇後啟用。"}
    }else{
      $pair=Resolve-SetupPair $all $script:cfg
      Populate $in $pair.Internal $pair.InternalId
      Populate $ex $pair.External $pair.ExternalId
      if(!$pair.InternalId){$in.SelectedIndex=-1};if(!$pair.ExternalId){$ex.SelectedIndex=-1}
      $script:homeScanState=$pair.State
      if($script:armed){State '輸入屏蔽模式執行中'}
      elseif($pair.State -eq 'Ready'){State '已自動辨識指定內建與外接鍵盤。'}
      elseif($pair.State -eq 'Unsupported'){State '此機型尚未支援屏蔽；快捷鍵仍可使用。'}
      elseif($pair.State -eq 'Ambiguous' -or $pair.State -eq 'SavedMissing'){State '請選擇指定鍵盤，不會自動更換已記住的裝置。'}
      else{State '請接上外接鍵盤，LAYR 會重新辨識。'}
    }
    Refresh-ShieldUi
  }catch{
    State "掃描失敗：$($_.Exception.Message)"
    Log "Background inventory failed: $_"
  }
})
$scanTimer.Start()

function Save-Config{if(Get-Command Store-ActiveProfile -ErrorAction SilentlyContinue){Store-ActiveProfile};Save-Json $config $script:cfg}

# Screenshot module: capture only on an explicitly registered hotkey or test click.
# Full desktop is copied or saved locally only in response to the configured shortcut.
$script:shotHelper=$null
$script:deviceWatch=$null
$script:lastDeviceSerial=0
$script:lastHardDeviceSerial=0
$script:lastPowerSerial=0
$script:lastShortcutWarning=''
$script:lastAdvancedWarning=''
$script:shotActivationFailed=$false
$script:shotWanted=-1
$script:shotTask=$null
$script:shotTaskId=''
$script:shotRefresh=$false
$script:shotCheckedId=''
$script:shotLastChecked=0L
$script:shotStarted=0L
$script:shotConnected=$false
$script:shotBluetoothContainer=[Guid]::Empty
$script:shortcutEditing=$false
$script:shortcutActions=[ordered]@{'全螢幕截圖（剪貼簿）'='Clipboard';'全螢幕截圖（儲存 PNG）'='Save';'開啟螢幕剪取'='Snip';'音量增加'='VolumeUp';'音量減少'='VolumeDown';'靜音／取消靜音'='Mute';'播放／暫停'='PlayPause';'上一首'='Previous';'下一首'='Next';'計算機'='Calculator';'檔案總管'='Explorer';'Windows 設定'='Settings';'鎖定電腦'='Lock';'亮度增加（內建螢幕）'='BrightnessUp';'亮度降低（內建螢幕）'='BrightnessDown'}
if($script:cfg.Language -eq 'en-US'){
  $script:shortcutActions=[ordered]@{'Full screen → clipboard'='Clipboard';'Full screen → PNG file'='Save';'Snipping Tool'='Snip';'Volume up'='VolumeUp';'Volume down'='VolumeDown';'Mute'='Mute';'Play / pause'='PlayPause';'Previous track'='Previous';'Next track'='Next';'Calculator'='Calculator';'File Explorer'='Explorer';'Windows Settings'='Settings';'Lock screen'='Lock';'Brightness up (internal)'='BrightnessUp';'Brightness down (internal)'='BrightnessDown'}
}

try{
  Add-Type -ReferencedAssemblies 'System.dll','System.Windows.Forms.dll','System.Drawing.dll','System.Management.dll','System.Web.Extensions.dll','Microsoft.CSharp.dll','System.Core.dll' -TypeDefinition @'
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
    int serial,powerSerial,hardSerial;
    public int HardSerial {get{return hardSerial;}}
    public static int DeviceChangeKind(int message,int code){
      if(message==WM_POWERBROADCAST&&(code==4||code==7||code==0x12))return 2;
      if(message!=WM_DEVICECHANGE)return 0;
      if(code==0x8003||code==0x8004)return 2;
      if(code==7||code==0x8000)return 1;
      return 0;
    }
    public int PowerSerial { get { return powerSerial; } }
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
        int kind=DeviceChangeKind(m.Msg,p);
        if(kind!=0) {
          unchecked { serial++;if(kind==2)hardSerial++;if(m.Msg==WM_POWERBROADCAST)powerSerial++; }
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
  public sealed class InstalledAppInfo {
    public string Name {get;set;}
    public string Id {get;set;}
    public override string ToString(){return Name;}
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
    public CaptureBox(){ReadOnly=true;ShortcutsEnabled=false;Text="點一下，再按組合鍵";AccessibleDescription="Tab moves forward; Shift+Tab moves backward. Other keys are inspected only while focused.";}
    // Tab is not a supported programmable shortcut in LAYR; never trap keyboard navigation.
    public static int NavigationDirection(Keys data){
      if(data==Keys.Tab)return 1;
      if(data==(Keys.Tab|Keys.Shift))return -1;
      return 0;
    }
    bool Navigate(Keys data){
      int dir=NavigationDirection(data);
      if(dir==0)return false;
      Form form=FindForm();
      if(form!=null)form.SelectNextControl(this,dir>0,true,true,true);
      else if(Parent!=null)Parent.SelectNextControl(this,dir>0,true,true,true);
      return true;
    }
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
      if(Focused){if(Navigate(data))return true;return Detect(data);}
      return base.ProcessCmdKey(ref msg,data);
    }
    protected override bool ProcessDialogKey(Keys data){
      if(Focused && Navigate(data))return true;
      return base.ProcessDialogKey(data);
    }
    protected override void OnKeyDown(KeyEventArgs e) {
      if(Focused){if(!Navigate(e.KeyData))Detect(e.KeyData);e.Handled=true;e.SuppressKeyPress=true;return;}
      base.OnKeyDown(e);
    }
    protected override void WndProc(ref Message m) {
      if(Focused && m.Msg==0x0319) {
        int cmd=(int)((m.LParam.ToInt64()>>16)&0xFFF);
        uint key=0;
        switch(cmd){case 8:key=173;break;case 9:key=174;break;case 10:key=175;break;case 11:key=176;break;case 12:key=177;break;case 13:key=178;break;case 14:key=179;break;case 15:key=180;break;case 16:key=181;break;case 17:key=182;break;case 18:key=183;break;}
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
    public bool MediaFirst {get;set;}
    public string Action {get;set;}
    public string Payload {get;set;}
    public string AppName {get;set;}
  }
  // Opt-in software Fn inversion. Only the explicitly selected F/media keys are inspected;
  // ordinary text, modifiers and injected events are never collected or stored.
  internal sealed class FunctionRowHook : IDisposable {
    const int WH_KEYBOARD_LL=13;
    const uint WM_QUIT=0x12, WM_FN=0x8041, WM_PROBE=0x8042, WM_SCREENSHOT=0x8043;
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
    readonly bool screenshotPair, screenshotClipboard, screenshotSnip;
    readonly HookProc callback;
    readonly System.Threading.ManualResetEvent ready=new System.Threading.ManualResetEvent(false);
    readonly System.Threading.Thread thread;
    volatile bool running=true;
    volatile bool installed;
    long heartbeat=Stopwatch.GetTimestamp();
    internal void Beat(){System.Threading.Interlocked.Exchange(ref heartbeat,Stopwatch.GetTimestamp());}
    bool Fresh(){return Stopwatch.GetTimestamp()-System.Threading.Interlocked.Read(ref heartbeat)<Stopwatch.Frequency*3/2;}
    uint threadId;
    internal FunctionRowHook(FunctionRowRule[] rows,IntPtr target,int generation,bool probe=false,bool screenshotPair=false,bool screenshotClipboard=false,bool screenshotSnip=false) {
      this.target=target;this.generation=generation;this.probe=probe;this.screenshotPair=screenshotPair;this.screenshotClipboard=screenshotClipboard;this.screenshotSnip=screenshotSnip;
      if(screenshotPair)keys.Add(45);
      else if(probe){for(uint k=112;k<=183;k++)if(IsCandidate(k))keys.Add(k);}
      else foreach(var r in rows){foreach(uint key in HotkeyWindow.FunctionInterceptKeys(r))keys.Add(key);}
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
    internal static uint ExactModifiers(){
      uint mods=0;
      if(GetAsyncKeyState(18)<0)mods|=1;
      if(GetAsyncKeyState(17)<0)mods|=2;
      if(GetAsyncKeyState(16)<0)mods|=4;
      if(GetAsyncKeyState(91)<0||GetAsyncKeyState(92)<0)mods|=8;
      return mods;
    }
    internal static int ScreenshotAction(uint key,uint mods,uint flags,bool clipboard,bool save,bool snip=false){
      if(key!=45||(flags&0x32)!=0)return 0; // Ignore injected/Alt events.
      if(mods==8&&save)return 2;
      if(mods==0&&clipboard)return 1;
      if(mods==0&&snip)return 3;
      return 0;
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
                // Only the configured Insert screenshot pair bypasses MOD_WIN registration.
                // Preserve all unrelated key combinations, do not inspect characters or intercept Win itself.
                if(screenshotPair){
                  uint mods=ExactModifiers();
                  int action=ScreenshotAction(key,mods,data.Flags,screenshotClipboard,true,screenshotSnip);
                  if(action!=0&&PostMessage(target,WM_SCREENSHOT,new IntPtr(action),new IntPtr(generation))){
                    held.Add(key);
                    if(action==2)HotkeyWindow.TryMaskScreenshotStartMenu(key,mods,data.Flags);
                    return new IntPtr(1);
                  }
                  return CallNextHookEx(IntPtr.Zero,code,w,l);
                }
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
  public sealed class AdvancedRule {
    public uint Key {get;set;}
    public uint Modifiers {get;set;}
    public string Gesture {get;set;}
    public string Action {get;set;}
    public string Payload {get;set;}
    public string Scope {get;set;}
    public string AppName {get;set;}
  }
  public sealed class GestureState {
    public const int DoubleMs=420, HoldMs=650;
    long first=-1;
    bool waiting, fired;
    // Deterministic timing independent of hooks; milliseconds must be monotonic.
    public bool Press(string kind,long now) {
      if(kind=="Press")return true;
      if(kind=="Double") {
        if(first>=0&&now-first<=DoubleMs){first=-1;return true;}
        first=now;return false;
      }
      if(kind=="Hold"){first=now;waiting=true;fired=false;}
      return false;
    }
    public bool Tick(string kind,long now,bool held) {
      if(kind=="Double"&&first>=0&&now-first>DoubleMs)first=-1;
      if(kind!="Hold"||!waiting)return false;
      if(!held){waiting=false;first=-1;return false;}
      if(!fired&&now-first>=HoldMs){fired=true;waiting=false;return true;}
      return false;
    }
  }
  public sealed class ReleaseCheckResult {
    public string Version {get;set;}
    public string Error {get;set;}
    public string DownloadUrl {get;set;}
    public string FileName {get;set;}
    public string Sha256 {get;set;}
    public long Size {get;set;}
  }
  public static class ReleaseCheck {
    public static string ParseLatest(string json) {
      if(String.IsNullOrEmpty(json)||json.Length>1048576)throw new InvalidDataException("Invalid release data.");
      var parser=new System.Web.Script.Serialization.JavaScriptSerializer();parser.MaxJsonLength=1048576;
      object[] items=parser.DeserializeObject(json) as object[];
      if(items==null)throw new InvalidDataException("Invalid release list.");
      Version best=null;string tag=null;
      foreach(object item in items) {
        var row=item as Dictionary<string,object>;object value,draft;
        if(row==null||!row.TryGetValue("draft",out draft)||!(draft is bool)||(bool)draft||!row.TryGetValue("tag_name",out value))continue;
        string candidate=value as string;
        if(candidate==null||!System.Text.RegularExpressions.Regex.IsMatch(candidate,@"^v\d+\.\d+\.\d+(-beta)?$"))continue;
        Version version;
        if(Version.TryParse(candidate.Substring(1).Replace("-beta",""),out version)&&(best==null||version>best)){best=version;tag=candidate;}
      }
      return tag;
    }
    // Exact repository, tag, asset name and SHA-256 must agree. Never execute a downloaded asset.
    public static ReleaseCheckResult ParseRelease(string json) {
      string tag=ParseLatest(json);
      var result=new ReleaseCheckResult{Version=tag};
      if(tag==null)return result;
      string name="LAYR-Setup-v"+tag.Substring(1).Replace("-beta","")+"-x64.exe";
      string canonical="https://github.com/s10102125/LAYR/releases/download/"+tag+"/"+name;
      var parser=new System.Web.Script.Serialization.JavaScriptSerializer();parser.MaxJsonLength=1048576;
      foreach(object item in (object[])parser.DeserializeObject(json)){
        var row=item as Dictionary<string,object>;object tagValue,assets,draft;
        if(row==null||!row.TryGetValue("tag_name",out tagValue)||!String.Equals(tagValue as string,tag,StringComparison.Ordinal)||!row.TryGetValue("draft",out draft)||!(draft is bool)||(bool)draft||!row.TryGetValue("assets",out assets))continue;
        var list=assets as object[];if(list==null)continue;
        foreach(object asset in list){
          var a=asset as Dictionary<string,object>;object n,u,d,size,state;
          if(a==null||!a.TryGetValue("name",out n)||!String.Equals(n as string,name,StringComparison.Ordinal)||!a.TryGetValue("browser_download_url",out u)||!String.Equals(u as string,canonical,StringComparison.Ordinal)||!a.TryGetValue("digest",out d)||!a.TryGetValue("size",out size)||!a.TryGetValue("state",out state)||!String.Equals(state as string,"uploaded",StringComparison.Ordinal))continue;
          string digest=d as string;long length;
          if(digest==null||!System.Text.RegularExpressions.Regex.IsMatch(digest,@"^sha256:[a-fA-F0-9]{64}$")||!Int64.TryParse(Convert.ToString(size,System.Globalization.CultureInfo.InvariantCulture),out length)||length<1||length>32*1024*1024)continue;
          if(result.DownloadUrl!=null)throw new InvalidDataException("Duplicate setup asset.");
          result.DownloadUrl=canonical;result.FileName=name;result.Sha256=digest.Substring(7).ToLowerInvariant();result.Size=length;
        }
      }
      return result;
    }
    public static bool VerifyFile(string path,long size,string digest) {
      if(size<1||size>32*1024*1024||String.IsNullOrEmpty(digest)||!System.Text.RegularExpressions.Regex.IsMatch(digest,@"^[a-fA-F0-9]{64}$"))return false;
      using(var stream=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read)){
        if(stream.Length!=size)return false;
        using(var hash=System.Security.Cryptography.SHA256.Create()){
          string actual=BitConverter.ToString(hash.ComputeHash(stream)).Replace("-","");
          return String.Equals(actual,digest,StringComparison.OrdinalIgnoreCase);
        }
      }
    }
    public static System.Threading.Tasks.Task<ReleaseCheckResult> Start() {
      return System.Threading.Tasks.Task.Factory.StartNew(delegate {
        try{
          var request=(System.Net.HttpWebRequest)System.Net.WebRequest.Create("https://api.github.com/repos/s10102125/LAYR/releases?per_page=10");
          request.UserAgent="LAYR-UpdateCheck";request.Accept="application/vnd.github+json";request.Timeout=8000;request.ReadWriteTimeout=8000;request.AllowAutoRedirect=false;
          using(var response=request.GetResponse())using(var stream=response.GetResponseStream())using(var reader=new StreamReader(stream)){
            char[] buffer=new char[4096];var output=new System.Text.StringBuilder();int n;
            while((n=reader.Read(buffer,0,buffer.Length))>0){output.Append(buffer,0,n);if(output.Length>1048576)throw new IOException("Response too large.");}
            return ParseRelease(output.ToString());
          }
        }catch(Exception e){return new ReleaseCheckResult{Error=e.GetType().Name};}
      });
    }
  }
  // Lightweight no-focus screenshot feedback. Only shown after an explicit capture.
  public sealed class ScreenshotToast : Form {
    readonly Label mark,heading,detail;
    readonly Button folder,edit,close;
    readonly System.Windows.Forms.Timer timer;
    string output;
    Bitmap editorImage;
    bool opening;
    Action openStatus, recoverStatus;
    public ScreenshotToast(){
      FormBorderStyle=FormBorderStyle.None;ShowInTaskbar=false;TopMost=true;
      StartPosition=FormStartPosition.Manual;ClientSize=new Size(360,116);AutoScaleMode=AutoScaleMode.Dpi;
      BackColor=Color.FromArgb(30,30,32);ForeColor=Color.White;
      Font=new Font("Microsoft JhengHei UI",9F);
      mark=new Label{Text="LAYR  /  截圖",ForeColor=Color.FromArgb(180,180,183),Location=new Point(17,8),Size=new Size(285,18)};
      heading=new Label{Location=new Point(17,29),Size=new Size(306,25),Font=new Font("Microsoft JhengHei UI",12F,FontStyle.Bold)};
      detail=new Label{Location=new Point(17,58),Size=new Size(326,27),AutoEllipsis=true,ForeColor=Color.FromArgb(221,220,218)};
      folder=new Button{Text="開啟資料夾",Location=new Point(17,86),Size=new Size(113,24),FlatStyle=FlatStyle.Flat,BackColor=Color.FromArgb(55,55,58),ForeColor=Color.White};
      folder.FlatAppearance.BorderSize=0;
      edit=new Button{Text="在剪取工具中編輯",Location=new Point(17,86),Size=new Size(142,24),FlatStyle=FlatStyle.Flat,BackColor=Color.FromArgb(55,55,58),ForeColor=Color.White};
      edit.FlatAppearance.BorderSize=0; edit.Click+=delegate{ActivatePrimary();};
      folder.Location=new Point(167,86);
      foreach(Control area in new Control[]{this,mark,heading,detail})area.Click+=delegate{ActivatePrimary();};
      close=new Button{Text="×",Location=new Point(320,4),Size=new Size(32,28),FlatStyle=FlatStyle.Flat,BackColor=BackColor,ForeColor=Color.White};
      close.FlatAppearance.BorderSize=0;
      close.Click+=delegate{Dismiss();};
      folder.Click+=delegate{if(recoverStatus!=null){ActivateRecovery();return;}try{if(!String.IsNullOrEmpty(output)){string dir=Path.GetDirectoryName(output);if(Directory.Exists(dir))Process.Start(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),"explorer.exe"),"\""+dir+"\"");}}catch{}Dismiss();};
      Controls.AddRange(new Control[]{mark,heading,detail,edit,folder,close});
      timer=new System.Windows.Forms.Timer();timer.Tick+=delegate{Dismiss();};
    }
    protected override bool ShowWithoutActivation{get{return true;}}
    protected override CreateParams CreateParams{get{var p=base.CreateParams;p.ExStyle|=0x08000000|0x80;return p;}}
    void ClearEditor(){if(editorImage!=null){editorImage.Dispose();editorImage=null;}Cursor=Cursors.Default;mark.Cursor=heading.Cursor=detail.Cursor=Cursors.Default;}
    void ClearStatusActions(){openStatus=null;recoverStatus=null;}
    public void Dismiss(){timer.Stop();Hide();ClearEditor();ClearStatusActions();}
    public void ActivatePrimary(){
      Action action=openStatus;
      if(action!=null){Dismiss();action();return;}
      OpenEditor();
    }
    public void ActivateRecovery(){
      Action action=recoverStatus;
      if(action!=null){Dismiss();action();}
    }
    void OpenEditor(){
      if(editorImage==null||opening)return;
      opening=true;Bitmap snapshot=editorImage;editorImage=null;Dismiss();
      HotkeyWindow.OpenCaptureEditor(snapshot,delegate(string error){
        try{if(!IsDisposed&&IsHandleCreated)BeginInvoke(new Action(delegate{
          opening=false;
          if(!String.IsNullOrEmpty(error))HotkeyWindow.ShowDeviceFeedback("剪取工具","開啟編輯器未確認",error);
        }));}catch{}
      });
    }
    public void Present(bool ok,bool save,string path,string error,Bitmap image){
      ClearEditor();ClearStatusActions();
      edit.Text="在剪取工具中編輯";folder.Text="開啟資料夾";
      mark.Text="LAYR  /  截圖";
      output=ok&&save?path:null;
      if(ok&&image!=null){try{editorImage=(Bitmap)image.Clone();}catch{}}
      bool canEdit=editorImage!=null;
      Cursor=mark.Cursor=heading.Cursor=detail.Cursor=canEdit?Cursors.Hand:Cursors.Default;
      heading.Text=ok?(save?"截圖已儲存":"已複製到剪貼簿"):"截圖失敗";
      detail.Text=ok?(canEdit?(save?"點通知開啟剪取工具；也可開啟存檔資料夾":"點通知開啟剪取工具，或按 Ctrl + V 貼上"):(save?(path??""):"可使用 Ctrl + V 貼上圖片")):(error??"");
      bool canOpen=ok&&save;folder.Visible=canOpen;edit.Visible=canEdit;
      folder.Location=new Point(canEdit?167:17,86);
      heightAdjust(canOpen||canEdit);
      ShowAtCorner(ok?8000:7500);
    }
    public int BottomOffset {get;set;}
    public void PresentStatus(string category,string title,string message){PresentStatus(category,title,message,null,null);}
    public void PresentStatus(string category,string title,string message,Action open,Action recover){
      ClearEditor();ClearStatusActions();openStatus=open;recoverStatus=recover;
      mark.Text="LAYR  /  "+category;output=null;heading.Text=title;detail.Text=message;
      Cursor=mark.Cursor=heading.Cursor=detail.Cursor=open!=null?Cursors.Hand:Cursors.Default;
      edit.Text="開啟 LAYR";edit.Visible=open!=null;folder.Text="恢復內建鍵盤";folder.Visible=recover!=null;
      edit.Location=new Point(17,86);folder.Location=new Point(167,86);
      ClientSize=new Size(360,open!=null||recover!=null?116:98);ShowAtCorner(recover!=null?12000:8000);
    }
    void ShowAtCorner(int duration){
      Rectangle area=Screen.FromPoint(System.Windows.Forms.Cursor.Position).WorkingArea;
      Location=new Point(Math.Max(area.Left,area.Right-Width-12),Math.Max(area.Top,area.Bottom-Height-12-BottomOffset));
      if(!Visible)Show();
      timer.Stop();timer.Interval=duration;timer.Start();
    }
    void heightAdjust(bool saved){ClientSize=new Size(360,saved?116:92);}
    protected override void Dispose(bool disposing){if(disposing){ClearEditor();timer.Dispose();}base.Dispose(disposing);}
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
    public int ActiveCount {get{return active.Count+screenshotCount;}}
    public int FailureCount {get;private set;}
    [StructLayout(LayoutKind.Sequential)] struct KeyboardInput {public ushort Vk,Scan;public uint Flags,Time;public UIntPtr Extra;}
    [StructLayout(LayoutKind.Sequential)] struct MouseInput {public int X,Y;public uint Data,Flags,Time;public UIntPtr Extra;}
    [StructLayout(LayoutKind.Explicit)] struct InputUnion {
      [FieldOffset(0)] public KeyboardInput Keyboard;
      [FieldOffset(0)] public MouseInput Mouse;
    }
    [StructLayout(LayoutKind.Sequential)] struct Input {public uint Type;public InputUnion Data;}
    [DllImport("user32.dll",SetLastError=true)] static extern uint SendInput(uint count,Input[] inputs,int size);
    FunctionRowHook fnHook, probeHook, screenshotHook;
    int screenshotGeneration, screenshotCount;
    public static int ScreenshotHookAction(uint key,uint mods,uint flags,bool clipboard,bool save){return FunctionRowHook.ScreenshotAction(key,mods,flags,clipboard,save);}
    public static int SnippingHookAction(uint key,uint mods,uint flags,bool snip,bool save){return FunctionRowHook.ScreenshotAction(key,mods,flags,false,save,snip);}
    // When a low-level hook eats Insert, Windows otherwise sees a lone Win key.
    // The unassigned VK E8 down/up pair marks this one accepted Win+Insert chord.
    // No synthetic Windows-key events and no interception of the physical Win key.
    public static ushort[] ScreenshotStartMaskKeys(uint key,uint mods,uint flags,bool save,bool posted){
      if(!posted||FunctionRowHook.ScreenshotAction(key,mods,flags,false,save)!=2)return new ushort[0];
      return new ushort[]{0xE8,0xE8};
    }
    internal static void TryMaskScreenshotStartMenu(uint key,uint mods,uint flags){
      try{
        ushort[] keys=ScreenshotStartMaskKeys(key,mods,flags,true,true);
        if(keys.Length!=2||FunctionRowHook.ExactModifiers()!=8||GetAsyncKeyState(0xE8)<0)return;
        Input down=SnipKey(keys[0],false),up=SnipKey(keys[1],true);
        uint sent=SendInput(2,new[]{down,up},Marshal.SizeOf(typeof(Input)));
        if(sent==1)SendInput(1,new[]{up},Marshal.SizeOf(typeof(Input)));
      }catch{} // Masking is best-effort; a successful capture must still be delivered.
    }
    [DllImport("user32.dll")] static extern int GetMessageTime();
    public void FunctionHeartbeat(){if(fnHook!=null)fnHook.Beat();if(screenshotHook!=null)screenshotHook.Beat();advancedHeartbeat=Stopwatch.GetTimestamp();}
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
    public static FunctionRowRule CalibrateFunctionRow(uint plain,uint fn,string action){
      return CalibrateFunctionRow(plain,fn,action,"");
    }
    public static bool ValidFunctionAction(string action,string payload){
      return action=="LaunchApp"?ValidAppId(payload):AllowedAction(action)&&String.IsNullOrEmpty(payload);
    }
    public static FunctionRowRule CalibrateFunctionRow(uint plain,uint fn,string action,string payload){
      if(!ValidFunctionAction(action,payload))return null;
      if(plain>=112&&plain<=123&&FunctionReturnKey(fn))return new FunctionRowRule{Key=plain,ReturnKey=fn,Action=action,Payload=payload,MediaFirst=false};
      if(fn>=112&&fn<=123&&FunctionReturnKey(plain))return new FunctionRowRule{Key=fn,ReturnKey=plain,Action=action,Payload=payload,MediaFirst=true};
      return null;
    }
    public static uint[] FunctionInterceptKeys(FunctionRowRule row){
      return row.MediaFirst?new uint[]{row.ReturnKey}:new uint[]{row.Key,row.ReturnKey};
    }
    public static uint FunctionActionKey(FunctionRowRule row){return row.MediaFirst?row.ReturnKey:row.Key;}
    public static bool FunctionHookDecision(uint key,uint flags,bool modifier,bool mapped) {
      return FunctionRowHook.ShouldIntercept(key,flags,modifier,mapped);
    }
    public static string ValidateFunctionRows(FunctionRowRule[] rows,ShortcutRule[] shortcuts) {
      if(rows==null||rows.Length>12)return "功能列最多 12 組。";
      var used=new HashSet<uint>();
      foreach(var r in rows) {
        if(r==null||r.Key<112||r.Key>123||!FunctionReturnKey(r.ReturnKey)||!ValidFunctionAction(r.Action,r.Payload))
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
        fnRows.Add(FunctionActionKey(row),new FunctionRowRule{Key=row.Key,ReturnKey=row.ReturnKey,Action=row.Action,Payload=row.Payload,MediaFirst=row.MediaFirst});
        if(!row.MediaFirst)fnReturns.Add(row.ReturnKey,row.Key);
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
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] static extern IntPtr GetShellWindow();
    [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr OpenProcess(uint access,bool inherit,uint pid);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool OpenProcessToken(IntPtr process,uint access,out IntPtr token);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool GetTokenInformation(IntPtr token,int kind,out int elevation,int size,out int returned);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
    sealed class ActiveGesture {
      public AdvancedRule Rule;
      public GestureState State=new GestureState();
      public IntPtr Target;
    }
    readonly Dictionary<int,ActiveGesture> advancedActive=new Dictionary<int,ActiveGesture>();
    AdvancedRule[] advancedRules=new AdvancedRule[0];
    readonly System.Windows.Forms.Timer gestureTimer;
    string activeScope="";
    IntPtr currentScopeWindow;
    string advancedSignature="";
    long advancedHeartbeat=Stopwatch.GetTimestamp();
    public string AdvancedReport{get;private set;}
    public bool AdvancedRegistrationFailed{get;private set;}
    public int AdvancedCount{get{return advancedActive.Count;}}
    const int AdvancedBase=0x5200;
    static long ClockMs(){return (long)(Stopwatch.GetTimestamp()*1000.0/Stopwatch.Frequency);}
    static bool ValidScope(string scope){
      return String.IsNullOrEmpty(scope)||System.Text.RegularExpressions.Regex.IsMatch(scope,@"^[A-Za-z0-9_. -]{1,80}\.exe$",System.Text.RegularExpressions.RegexOptions.IgnoreCase);
    }
    public static bool ValidLaunchPath(string payload){
      if(String.IsNullOrEmpty(payload)||payload.Length>260||!System.Text.RegularExpressions.Regex.IsMatch(payload,@"^[A-Za-z]:\\[^\r\n]+\.exe$",System.Text.RegularExpressions.RegexOptions.IgnoreCase)||payload.IndexOfAny(new[]{'"','|','<','>','*','?'})>=0||payload.Substring(2).Contains(":"))return false;
      try{return String.Equals(Path.GetFullPath(payload),payload,StringComparison.OrdinalIgnoreCase)&&!payload.StartsWith(@"\\");}catch{return false;}
    }
    public static bool ValidAppId(string id){
      // Opaque AppsFolder identity, never a URI, file path, argument or shell expression.
      return !String.IsNullOrEmpty(id)&&id.Length<=260&&id==id.Trim()&&
        System.Text.RegularExpressions.Regex.IsMatch(id,@"\A[A-Za-z0-9_{][A-Za-z0-9_.!{}+\- ]{0,259}\z");
    }
    public static InstalledAppInfo[] FilterInstalledApps(InstalledAppInfo[] source,string query){
      var apps=new List<InstalledAppInfo>();var ids=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
      query=(query??"").Trim();
      if(source!=null)foreach(var item in source){
        if(item==null||String.IsNullOrWhiteSpace(item.Name)||!ValidAppId(item.Id)||!ids.Add(item.Id))continue;
        if(item.Name.IndexOf(query,StringComparison.CurrentCultureIgnoreCase)>=0||item.Id.IndexOf(query,StringComparison.OrdinalIgnoreCase)>=0)apps.Add(item);
      }
      apps.Sort(delegate(InstalledAppInfo a,InstalledAppInfo b){int c=StringComparer.CurrentCultureIgnoreCase.Compare(a.Name,b.Name);return c!=0?c:StringComparer.OrdinalIgnoreCase.Compare(a.Id,b.Id);});
      return apps.ToArray();
    }
    const string AppsFolderName="shell:::{4234d49b-0245-4df3-b780-3893943456e1}";
    public static System.Threading.Tasks.Task<InstalledAppInfo[]> ScanInstalledAppsAsync(){
      var result=new System.Threading.Tasks.TaskCompletionSource<InstalledAppInfo[]>();
      var thread=new System.Threading.Thread(delegate(){
        try{
          dynamic shell=Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application"));
          dynamic folder=shell.NameSpace(AppsFolderName);
          if(folder==null)throw new InvalidOperationException("Windows AppsFolder unavailable.");
          var items=new List<InstalledAppInfo>();
          foreach(dynamic item in folder.Items()){
            if(items.Count>=4096)break;
            try{
              string id=(string)item.Path,name=(string)item.Name;
              if(ValidAppId(id)&&!String.IsNullOrWhiteSpace(name))items.Add(new InstalledAppInfo{Name=name,Id=id});
            }catch{}
          }
          result.TrySetResult(FilterInstalledApps(items.ToArray(),""));
        }catch(Exception e){result.TrySetException(e.GetBaseException());}
      });
      thread.IsBackground=true;thread.SetApartmentState(System.Threading.ApartmentState.STA);thread.Start();
      return result.Task;
    }
    public static string ValidateAdvanced(AdvancedRule[] rows,ShortcutRule[] shortcuts,FunctionRowRule[] fn){
      if(rows==null||rows.Length>24)return "最多 24 組進階快捷鍵 / maximum 24 advanced rules.";
      for(int i=0;i<rows.Length;i++){
        var r=rows[i];
        if(r==null||!AllowedKey(r.Key,r.Modifiers)||Array.IndexOf(new[]{"Press","Double","Hold"},r.Gesture)<0||!ValidScope(r.Scope))return "Invalid advanced key, trigger or app scope.";
        string payload=r.Payload??"";
        if(r.Action=="Text"){if(payload.Length<1||payload.Length>500||payload.IndexOf('\0')>=0)return "Text must be 1–500 characters.";}
        else if(r.Action=="Launch"){if(!ValidLaunchPath(payload))return "Choose a local .exe path (no arguments).";}
        else if(r.Action=="LaunchApp"){if(!ValidAppId(payload))return "Choose an installed application from the app picker.";}
        else if(r.Action=="Macro"){
          var steps=payload.Split(';');
          if(steps.Length<1||steps.Length>5)return "Macro must contain 1–5 built-in actions.";
          foreach(string step in steps)if(!AllowedAction(step)||step=="Lock"||step=="Snip"||step=="Settings")return "Macro contains an unsupported action.";
        }else if(!AllowedAction(r.Action)||payload.Length!=0)return "Invalid action or unexpected payload.";
        if(shortcuts!=null)foreach(var x in shortcuts)if(x!=null&&x.Key==r.Key&&x.Modifiers==r.Modifiers)return "Advanced rule conflicts with ordinary shortcut: "+Describe(r.Key,r.Modifiers);
        if(fn!=null&&r.Modifiers==0)foreach(var x in fn)if(x!=null&&(x.Key==r.Key||x.ReturnKey==r.Key))return "Advanced rule conflicts with Fn mapping: "+Describe(r.Key,0);
        for(int j=0;j<i;j++){var x=rows[j];if(x.Key==r.Key&&x.Modifiers==r.Modifiers&&(String.IsNullOrEmpty(x.Scope)||String.IsNullOrEmpty(r.Scope)||String.Equals(x.Scope,r.Scope,StringComparison.OrdinalIgnoreCase)))return "Overlapping advanced shortcuts: "+Describe(r.Key,r.Modifiers);}
      }
      return null;
    }
    public static bool ScopeMatches(string scope,string foreground){return String.IsNullOrEmpty(scope)||String.Equals(scope,foreground,StringComparison.OrdinalIgnoreCase);}
    static string ForegroundExe(IntPtr hwnd){
      try{uint pid;GetWindowThreadProcessId(hwnd,out pid);if(pid==0)return "";using(Process p=Process.GetProcessById((int)pid))return p.ProcessName+".exe";}catch{return "";}
    }
    void ClearAdvancedRegistration(){
      foreach(int id in advancedActive.Keys)UnregisterHotKey(Handle,id);
      advancedActive.Clear();pendingAction=null;advancedSignature="";
    }
    void StopAdvanced(){
      ClearAdvancedRegistration();advancedRules=new AdvancedRule[0];AdvancedReport="";AdvancedRegistrationFailed=false;currentScopeWindow=IntPtr.Zero;activeScope="";
      if(gestureTimer!=null)gestureTimer.Stop();
    }
    public bool ActivateAdvanced(AdvancedRule[] rows,ShortcutRule[] shortcuts,FunctionRowRule[] fn){
      StopAdvanced();
      string issue=ValidateAdvanced(rows,shortcuts,fn);
      if(issue!=null){AdvancedReport=issue;LastReport+="; "+issue;return false;}
      advancedRules=rows;
      if(rows.Length==0)return true;
      advancedHeartbeat=Stopwatch.GetTimestamp();
      RefreshAdvanced();gestureTimer.Start();LastReport+="; "+AdvancedReport;return !AdvancedRegistrationFailed;
    }
    void RefreshAdvanced(){
      if(advancedRules.Length==0)return;
      IntPtr fore=GetForegroundWindow();
      if(fore!=currentScopeWindow){currentScopeWindow=fore;activeScope=ForegroundExe(fore);}
      List<int> picked=new List<int>();
      if(fore!=IntPtr.Zero)for(int i=0;i<advancedRules.Length;i++)if(ScopeMatches(advancedRules[i].Scope,activeScope))picked.Add(i);
      string signature=String.Join(",",picked.ConvertAll(i=>i.ToString(CultureInfo.InvariantCulture)).ToArray());
      if(signature==advancedSignature)return;
      ClearAdvancedRegistration();advancedSignature=signature;
      var failures=new List<string>();
      foreach(int i in picked){
        var r=advancedRules[i];int id=AdvancedBase+i;
        if(RegisterHotKey(Handle,id,MOD_NOREPEAT|r.Modifiers,r.Key))advancedActive.Add(id,new ActiveGesture{Rule=r});
        else failures.Add(Describe(r.Key,r.Modifiers));
      }
      AdvancedRegistrationFailed=failures.Count>0;
      // A scope is a complete set. On collision release every registration in that scope.
      // Keep the signature to avoid re-registering every 50 ms; a new scope or explicit reapply can retry.
      if(AdvancedRegistrationFailed){ClearAdvancedRegistration();advancedSignature=signature;}
      AdvancedReport=String.Format("Advanced: {0} active, {1} unavailable",advancedActive.Count,failures.Count);
      if(AdvancedRegistrationFailed)AdvancedReport+="; scope paused: "+String.Join(", ",failures.ToArray());
    }
    static bool Held(uint key,uint mods){
      if(GetAsyncKeyState((int)key)>=0)return false;
      if((mods&1)!=0&&GetAsyncKeyState(18)>=0)return false;
      if((mods&2)!=0&&GetAsyncKeyState(17)>=0)return false;
      if((mods&4)!=0&&GetAsyncKeyState(16)>=0)return false;
      if((mods&8)!=0&&GetAsyncKeyState(91)>=0&&GetAsyncKeyState(92)>=0)return false;
      return true;
    }
    AdvancedRule pendingAction;
    IntPtr pendingTarget;
    long pendingAt;
    bool FreshAdvanced(){return Stopwatch.GetTimestamp()-advancedHeartbeat<Stopwatch.Frequency*3/2;}
    void QueueAdvanced(AdvancedRule rule,IntPtr hwnd){
      if(pendingAction!=null)return;
      pendingAction=rule;pendingTarget=hwnd;pendingAt=ClockMs();
    }
    void GestureTick(){
      if(!FreshAdvanced()){ClearAdvancedRegistration();return;}
      RefreshAdvanced();
      IntPtr fore=GetForegroundWindow();long now=ClockMs();
      foreach(var state in advancedActive.Values){
        if(state.Target!=fore){state.State=new GestureState();state.Target=IntPtr.Zero;continue;}
        if(state.State.Tick(state.Rule.Gesture,now,Held(state.Rule.Key,state.Rule.Modifiers)))QueueAdvanced(state.Rule,fore);
      }
      if(pendingAction!=null){
        if(pendingTarget!=fore||now-pendingAt>2000){pendingAction=null;return;}
        if(FunctionRowHook.ModifiersDown())return;
        var rule=pendingAction;pendingAction=null;
        try{RunAdvanced(rule);}catch(Exception e){AdvancedReport=e.Message;MessageBox.Show(e.Message,"LAYR");}
      }
    }
    static void SendText(string value){
      var list=new List<Input>();
      foreach(char c in value){
        Input down=new Input();down.Type=1;down.Data.Keyboard.Scan=c;down.Data.Keyboard.Flags=4;
        Input up=down;up.Data.Keyboard.Flags=6;list.Add(down);list.Add(up);
      }
      var inputs=list.ToArray();
      if(SendInput((uint)inputs.Length,inputs,Marshal.SizeOf(typeof(Input)))!=inputs.Length)throw new InvalidOperationException("Text input was blocked by Windows.");
    }
    static dynamic VerifiedDesktopApplication(){
      // Refuse to launch an application from the elevated LAYR process.
      // Use the existing non-elevated Explorer desktop shell, never Process.Start as fallback.
      uint pid;IntPtr desktop=GetShellWindow();GetWindowThreadProcessId(desktop,out pid);
      if(desktop==IntPtr.Zero||pid==0)throw new InvalidOperationException("Desktop shell unavailable.");
      using(Process p=Process.GetProcessById((int)pid))if(!String.Equals(p.ProcessName,"explorer",StringComparison.OrdinalIgnoreCase))throw new InvalidOperationException("Explorer desktop unavailable.");
      IntPtr process=OpenProcess(0x1000,false,pid),token=IntPtr.Zero;
      if(process==IntPtr.Zero)throw new InvalidOperationException("Cannot verify desktop shell.");
      try{
        int elevation,returned;
        if(!OpenProcessToken(process,8,out token)||!GetTokenInformation(token,20,out elevation,4,out returned)||elevation!=0)throw new InvalidOperationException("Desktop shell is elevated or unverifiable; launch refused.");
      }finally{if(token!=IntPtr.Zero)CloseHandle(token);CloseHandle(process);}
      dynamic shell=Activator.CreateInstance(Type.GetTypeFromProgID("Shell.Application"));
      dynamic windows=shell.Windows();object location=0,root=0;int shellHwnd=0;
      dynamic view=windows.FindWindowSW(ref location,ref root,8,out shellHwnd,1);
      if(view==null)throw new InvalidOperationException("Cannot obtain desktop shell.");
      uint actualPid;GetWindowThreadProcessId(new IntPtr(shellHwnd),out actualPid);
      if(actualPid!=pid)throw new InvalidOperationException("Desktop shell identity changed.");
      return view.Document.Application;
    }
    static void LaunchAsDesktopUser(string path){
      if(!ValidLaunchPath(path)||!File.Exists(path))throw new InvalidOperationException("Application file not found or invalid.");
      dynamic application=VerifiedDesktopApplication();
      application.ShellExecute(path,"",Path.GetDirectoryName(path),"open",1);
    }
    static void LaunchInstalledAppAsDesktopUser(string id){
      if(!ValidAppId(id))throw new InvalidOperationException("Invalid installed application identity.");
      dynamic application=VerifiedDesktopApplication();
      dynamic folder=application.NameSpace(AppsFolderName);
      if(folder==null)throw new InvalidOperationException("Windows AppsFolder unavailable.");
      // Resolve only an existing AppsFolder item; no arbitrary path, URL, or elevated fallback.
      dynamic match=null;
      try{match=folder.ParseName(id);}catch{}
      string actual=null;
      if(match!=null){try{actual=(string)match.Path;}catch{}}
      if(!String.Equals(actual,id,StringComparison.OrdinalIgnoreCase)){
        actual=null;int count=0;
        foreach(dynamic item in folder.Items()){
          if(++count>4096)break;
          string candidate=null;try{candidate=(string)item.Path;}catch{}
          if(String.Equals(candidate,id,StringComparison.OrdinalIgnoreCase)){actual=candidate;break;}
        }
      }
      if(!ValidAppId(actual)||!String.Equals(actual,id,StringComparison.OrdinalIgnoreCase))
        throw new InvalidOperationException("找不到已安裝的應用程式／Application not found. Please select it again.");
      application.ShellExecute(@"shell:AppsFolder\"+actual,"","","open",1);
    }
    static void RunAdvanced(AdvancedRule r){
      if(r.Action=="Text"){SendText(r.Payload);return;}
      if(r.Action=="Launch"){LaunchAsDesktopUser(r.Payload);return;}
      if(r.Action=="LaunchApp"){LaunchInstalledAppAsDesktopUser(r.Payload);return;}
      if(r.Action=="Macro"){foreach(string step in r.Payload.Split(';'))RunAction(step);return;}
      RunAction(r.Action);
    }
    public static string LastCaptureError { get; private set; }
    public static string LastSavedPath { get; private set; }
    public HotkeyWindow() { CreateHandle(new CreateParams { Parent = new IntPtr(-3) });gestureTimer=new System.Windows.Forms.Timer();gestureTimer.Interval=50;gestureTimer.Tick+=delegate {GestureTick();}; }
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
      bool pairSave=false,pairClipboard=false,pairSnip=false;
      foreach(var r in rules){
        if(r.Key==45&&r.Modifiers==8&&r.Action=="Save")pairSave=true;
        if(r.Key==45&&r.Modifiers==0&&r.Action=="Clipboard")pairClipboard=true;
        if(r.Key==45&&r.Modifiers==0&&r.Action=="Snip")pairSnip=true;
      }
      if(pairSave){
        screenshotHook=new FunctionRowHook(new FunctionRowRule[0],Handle,screenshotGeneration,false,true,pairClipboard,pairSnip);
        if(screenshotHook.StartOK()){screenshotCount=(pairClipboard||pairSnip)?2:1;screenshotHook.Beat();}
        else {StopScreenshotPair();} // Native registration remains a best-effort fallback.
      }
      foreach(var r in rules) {
        if(screenshotHook!=null&&r.Key==45&&((r.Modifiers==8&&r.Action=="Save")||(pairClipboard&&r.Modifiers==0&&r.Action=="Clipboard")||(pairSnip&&r.Modifiers==0&&r.Action=="Snip")))continue;
        if(RegisterHotKey(Handle,id,MOD_NOREPEAT|r.Modifiers,r.Key))active.Add(id,new ShortcutRule{Key=r.Key,Modifiers=r.Modifiers,Action=r.Action});
        else bad.Add(Describe(r.Key,r.Modifiers)+"（"+Marshal.GetLastWin32Error().ToString()+"）");
        id++;
      }
      FailureCount=bad.Count;
      LastReport=bad.Count==0?("已啟用 "+ActiveCount+" 組快捷鍵"):"已啟用 "+ActiveCount+" 組；無法註冊："+String.Join("、",bad.ToArray());
      if(pairSave)LastReport+=screenshotHook!=null?"；Ins 截圖組合已啟用":"；Ins 專用辨識不可用，已改用一般熱鍵註冊";
      return bad.Count==0;
    }
    void StopScreenshotPair(){
      unchecked{screenshotGeneration++;}
      if(screenshotHook!=null){screenshotHook.Dispose();screenshotHook=null;}
      screenshotCount=0;
    }
    public void Stop() {
      CancelSnippingTool();StopScreenshotPair();StopFunctionRows();StopFunctionProbe();StopAdvanced();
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
        }catch(Exception e){MessageBox.Show(e.Message,"LAYR 亮度");}
        finally{System.Threading.Interlocked.Exchange(ref brightnessBusy,0);}
      });
    }
    static void RunAction(string action) {
      string windows=Environment.GetFolderPath(Environment.SpecialFolder.Windows);
      switch(action) {
        case "Clipboard": if(!Capture())throw new InvalidOperationException(LastCaptureError);break;
        case "Save": if(!SaveCapture())throw new InvalidOperationException(LastCaptureError);break;
        case "Snip": QueueSnippingTool();break;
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
    public static string ScreenshotsFolder() {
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
    // A custom destination is explicitly selected on this device. No fallback on errors,
    // UNC/device/relative paths, network drives, or junctions/symlinks in its ancestry.
    public static string CustomCaptureFolder="";
    public static string ValidateCustomCaptureFolder(string requested) {
      if(String.IsNullOrEmpty(requested))return "";
      if(requested.Length<4||requested.Length>240||!Char.IsLetter(requested[0])||requested[1]!=':'||requested[2]!='\\'||
         requested.IndexOf(':',2)>=0||requested.IndexOfAny(new char[]{'/', '"', '<', '>', '|', '*', '?'})>=0)
        throw new IOException("請選擇現有的本機資料夾，不支援網路、裝置或相對路徑。");
      foreach(string segment in requested.Substring(3).Split('\\')) {
        if(segment=="."||segment==".."||segment.EndsWith(".")||segment.EndsWith(" "))
          throw new IOException("資料夾路徑含有不支援的名稱。");
      }
      string full=Path.GetFullPath(requested).TrimEnd('\\');
      string root=Path.GetPathRoot(full);
      if(String.IsNullOrEmpty(root)||full.Length<=root.Length||!Directory.Exists(full))
        throw new IOException("指定的截圖資料夾不存在或已拔除。");
      DriveType kind=new DriveInfo(root).DriveType;
      if(kind!=DriveType.Fixed && kind!=DriveType.Removable)
        throw new IOException("只支援本機固定或卸除式磁碟。");
      for(DirectoryInfo entry=new DirectoryInfo(full);entry!=null;entry=entry.Parent) {
        if((entry.Attributes & FileAttributes.ReparsePoint)!=0)throw new IOException("不支援符號連結、接合點或其他重新解析路徑。");
      }
      return full;
    }
    public static string ConfiguredScreenshotsFolder() {
      return String.IsNullOrEmpty(CustomCaptureFolder)?ScreenshotsFolder():ValidateCustomCaptureFolder(CustomCaptureFolder);
    }
    public static string SaveConfiguredPng(Bitmap image) {
      bool useDefault=String.IsNullOrEmpty(CustomCaptureFolder);
      return SavePngCore(image,ConfiguredScreenshotsFolder(),useDefault);
    }
    // CreateNew prevents overwriting existing screenshots, including simultaneous captures.
    public static string SavePng(Bitmap image,string folder) {return SavePngCore(image,folder,true);}
    static string SavePngCore(Bitmap image,string folder,bool createFolder) {
      if(createFolder)Directory.CreateDirectory(folder);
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
    // Invoke the documented Windows Win+Shift+S shortcut, not an unsupported clipboard callback.
    // Wait until physical modifiers are released, then send only this fixed six-event sequence.
    static System.Windows.Forms.Timer snipTimer;
    static long snipRequested;
    static IntPtr snipTarget;
    static Input SnipKey(ushort vk,bool up){
      Input input=new Input();input.Type=1;input.Data.Keyboard.Vk=vk;
      input.Data.Keyboard.Flags=(up?2u:0u)|(vk==91?1u:0u);return input;
    }
    public static ushort[] NativeSnipKeys(){return new ushort[]{91,16,83,83,16,91};}
    static void CancelSnippingTool(){if(snipTimer!=null)snipTimer.Stop();snipTarget=IntPtr.Zero;}
    static void QueueSnippingTool(){
      HideCaptureFeedback();snipRequested=ClockMs();snipTarget=GetForegroundWindow();
      if(snipTimer==null){
        snipTimer=new System.Windows.Forms.Timer();snipTimer.Interval=40;
        snipTimer.Tick+=delegate{
          if(snipTarget==IntPtr.Zero||GetForegroundWindow()!=snipTarget||ClockMs()-snipRequested>1800){
            CancelSnippingTool();ShowDeviceFeedback("剪取工具","未啟動","請放開修飾鍵後重試。");return;
          }
          if(FunctionRowHook.ModifiersDown()||GetAsyncKeyState(83)<0||GetAsyncKeyState(45)<0)return;
          CancelSnippingTool();HideCaptureFeedback();
          try{
            var keys=NativeSnipKeys();
            var inputs=new Input[keys.Length];
            for(int i=0;i<keys.Length;i++)inputs[i]=SnipKey(keys[i],i>=3);
            uint sent=SendInput((uint)inputs.Length,inputs,Marshal.SizeOf(typeof(Input)));
            if(sent!=(uint)inputs.Length){
              // Release only the modifiers pressed by this attempted injection.
              if(sent>=3&&sent<4)SendInput(1,new[]{SnipKey(83,true)},Marshal.SizeOf(typeof(Input)));
              if(sent>=2&&sent<5)SendInput(1,new[]{SnipKey(16,true)},Marshal.SizeOf(typeof(Input)));
              if(sent>=1&&sent<6)SendInput(1,new[]{SnipKey(91,true)},Marshal.SizeOf(typeof(Input)));
              throw new InvalidOperationException("Windows 未接受剪取工具快捷鍵。");
            }
          }catch(Exception e){ShowDeviceFeedback("剪取工具","啟動未確認",e.Message);}
          // Native Snipping Tool handles capture, notification, editing and its automatic save setting.
        };
      }
      snipTimer.Start();
    }
    // Pass a WinRT shared-file token, never a URL/filePath supplied by a user or a remote location.
    // Clipboard captures remain in memory unless the user explicitly clicks Edit.
    public static string SnippingEditorUri(string token){
      if(String.IsNullOrWhiteSpace(token)||token.Length>2048)throw new ArgumentException("無效的剪取工具共用權杖。");
      return "ms-screensketch:edit?source=LAYR&isTemporary=true&sharedAccessToken="+Uri.EscapeDataString(token);
    }
    public static bool IsEditorCacheFile(string name){
      return !String.IsNullOrEmpty(name)&&System.Text.RegularExpressions.Regex.IsMatch(name,@"^LAYR-Editor-[0-9a-f]{32}\.png$",System.Text.RegularExpressions.RegexOptions.CultureInvariant);
    }
    static string SaveEditorImage(Bitmap image){
      string parent=Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
      if(String.IsNullOrEmpty(parent))throw new IOException("找不到本機使用者暫存位置。");
      parent=ValidateCustomCaptureFolder(parent);
      string folder=Path.Combine(parent,"LAYR-EditorCache");
      Directory.CreateDirectory(folder);
      folder=ValidateCustomCaptureFolder(folder);
      foreach(string path in Directory.GetFiles(folder,"LAYR-Editor-*.png")){
        try{if(IsEditorCacheFile(Path.GetFileName(path))&&(File.GetAttributes(path)&FileAttributes.ReparsePoint)==0&&File.GetLastWriteTimeUtc(path)<DateTime.UtcNow.AddDays(-1))File.Delete(path);}catch{}
      }
      string output=Path.Combine(folder,"LAYR-Editor-"+Guid.NewGuid().ToString("N")+".png");
      var stream=new FileStream(output,FileMode.CreateNew,FileAccess.Write,FileShare.None);
      try{using(stream)image.Save(stream,ImageFormat.Png);}
      catch{try{File.Delete(output);}catch{}throw;}
      return output;
    }
    static object AwaitWinRt(object operation,Type resultType){
      var assembly=System.Reflection.Assembly.Load("System.Runtime.WindowsRuntime, Version=4.0.0.0, Culture=neutral, PublicKeyToken=b77a5c561934e089");
      Type extensions=assembly.GetType("System.WindowsRuntimeSystemExtensions",true);
      foreach(var method in extensions.GetMethods()){
        var args=method.GetParameters();
        if(method.Name!="AsTask"||!method.IsGenericMethodDefinition||method.GetGenericArguments().Length!=1||args.Length!=1||args[0].ParameterType.Name!="IAsyncOperation`1")continue;
        var task=(System.Threading.Tasks.Task)method.MakeGenericMethod(resultType).Invoke(null,new[]{operation});
        if(!task.Wait(5000))throw new TimeoutException("剪取工具存取等待逾時。");
        return task.GetType().GetProperty("Result").GetValue(task,null);
      }
      throw new InvalidOperationException("Windows 共用檔案元件不可用。");
    }
    internal static void OpenCaptureEditor(Bitmap image,Action<string> completed){
      System.Threading.Tasks.Task.Factory.StartNew(delegate{
        string path=null,token=null,error=null;
        Type manager=null;
        try{
          path=SaveEditorImage(image);
          Type storage=Type.GetType("Windows.Storage.StorageFile, Windows.Storage, ContentType=WindowsRuntime",true);
          object operation=storage.GetMethod("GetFileFromPathAsync",new[]{typeof(string)}).Invoke(null,new object[]{path});
          object file=AwaitWinRt(operation,storage);
          manager=Type.GetType("Windows.ApplicationModel.DataTransfer.SharedStorageAccessManager, Windows.ApplicationModel.DataTransfer, ContentType=WindowsRuntime",true);
          token=(string)manager.GetMethod("AddFile",new[]{storage}).Invoke(null,new[]{file});
          var info=new ProcessStartInfo(SnippingEditorUri(token)){UseShellExecute=true};
          Process.Start(info);
        }catch(Exception e){
          error="無法開啟原生剪取工具："+e.GetBaseException().Message+"；原本的剪貼簿或 PNG 仍保留。";
          if(manager!=null&&!String.IsNullOrEmpty(token)){try{manager.GetMethod("RemoveFile",new[]{typeof(string)}).Invoke(null,new object[]{token});}catch{}}
          if(path!=null){try{File.Delete(path);}catch{}}
        }finally{image.Dispose();if(completed!=null)completed(error);}
      },System.Threading.CancellationToken.None,System.Threading.Tasks.TaskCreationOptions.None,System.Threading.Tasks.TaskScheduler.Default);
    }
    static ScreenshotToast feedback, keyboardFeedback;
    [DllImport("dwmapi.dll")] static extern int DwmFlush();
    static void HideCaptureFeedback(){
      if(feedback!=null&&feedback.Visible){try{feedback.Dismiss();DwmFlush();}catch{}}
    }
    public static bool CaptureNoticesEnabled=true;
    public static bool ShouldNotify(bool success,bool enabled){return !success||enabled;}
    static void ShowCaptureFeedback(bool ok,bool save,Bitmap image){
      if(!ShouldNotify(ok,CaptureNoticesEnabled))return;
      try{
        if(feedback==null||feedback.IsDisposed)feedback=new ScreenshotToast();
        feedback.Present(ok,save,LastSavedPath,LastCaptureError,image);
      }catch{} // Notification failure must never turn a successful capture into an error.
    }
    public static bool ShowDeviceFeedback(string category,string title,string message){return ShowDeviceFeedback(category,title,message,null,null);}
    public static bool ShowDeviceFeedback(string category,string title,string message,Action open,Action recover){
      try{
        if(category=="鍵盤切換"){
          if(keyboardFeedback==null||keyboardFeedback.IsDisposed)keyboardFeedback=new ScreenshotToast{BottomOffset=126};
          keyboardFeedback.PresentStatus(category,title,message,open,recover);return true;
        }
        if(feedback==null||feedback.IsDisposed)feedback=new ScreenshotToast();
        feedback.PresentStatus(category,title,message);return true;
      }catch{return false;}
    }
    // Shared delivery path for actual screenshots and isolated synthetic-image tests.
    public static string DeliverCapture(Bitmap image,bool save,string folder) {
      if(save)return SavePng(image,folder);
      for(int i=0;;i++){
        try { Clipboard.SetImage(image);return null; }
        catch(ExternalException){if(i>=3)throw;System.Threading.Thread.Sleep(35);}
      }
    }
    public static bool Capture() { return CaptureCore(false); }
    public static bool SaveCapture() { return CaptureCore(true); }
    static bool CaptureCore(bool save) {
      HideCaptureFeedback();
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
        string path=save?SaveConfiguredPng(image):DeliverCapture(image,false,null);
        if(save)LastSavedPath=path;
        ShowCaptureFeedback(true,save,image);
        return true;
      } catch(Exception e) {
        LastCaptureError=e.Message;
        ShowCaptureFeedback(false,save,null);
        return false;
      } finally {
        if(image!=null)image.Dispose();
      }
    }
    protected override void WndProc(ref Message m) {
      if(m.Msg==0x8043){
        if(screenshotHook!=null&&m.LParam.ToInt32()==screenshotGeneration&&unchecked((uint)(Environment.TickCount-GetMessageTime()))<1500){
          int action=m.WParam.ToInt32();
          if(action==1)Capture();
          else if(action==2)SaveCapture();
          else if(action==3)QueueSnippingTool();
        }
        return;
      }
      if(m.Msg==0x8042){
        if(probeHook!=null&&m.LParam.ToInt32()==probeGeneration){
          CaptureBox box=probePlain!=null&&probePlain.Focused?probePlain:probeReturn!=null&&probeReturn.Focused?probeReturn:null;
          if(box!=null){uint key=(uint)m.WParam.ToInt32();box.SetCapture(key,0);}
        }
        return;
      }
      if(m.Msg==0x8041) {
        if(fnHook!=null&&m.LParam.ToInt32()==fnGeneration&&!FunctionRowHook.ModifiersDown()&&unchecked((uint)(Environment.TickCount-GetMessageTime()))<1500) {
          uint key=(uint)m.WParam.ToInt32(), original;
          FunctionRowRule row;
          try{
            if(fnRows.TryGetValue(key,out row)){if(row.Action=="LaunchApp")LaunchInstalledAppAsDesktopUser(row.Payload);else RunAction(row.Action);}
            else if(fnReturns.TryGetValue(key,out original))SendFunction(original);
          }catch(Exception e){StopFunctionRows();LastReport="功能列反轉已停止："+e.Message;MessageBox.Show(LastReport,"LAYR 功能列");}
        }
        return;
      }
      ActiveGesture g;
      if(m.Msg==WM_HOTKEY&&advancedActive.TryGetValue(m.WParam.ToInt32(),out g)){
        long l=m.LParam.ToInt64();IntPtr fore=GetForegroundWindow();
        if(FreshAdvanced()&&unchecked((uint)(Environment.TickCount-GetMessageTime()))<1000&&fore!=IntPtr.Zero&&ScopeMatches(g.Rule.Scope,ForegroundExe(fore))&&((l>>16)&0xFFFF)==g.Rule.Key&&(l&15)==g.Rule.Modifiers){
          if(g.Target!=fore){g.State=new GestureState();g.Target=fore;}
          if(g.State.Press(g.Rule.Gesture,ClockMs()))QueueAdvanced(g.Rule,fore);
        }
        return;
      }
      ShortcutRule r;
      if(m.Msg==WM_HOTKEY && active.TryGetValue(m.WParam.ToInt32(),out r)) {
        long l=m.LParam.ToInt64();
        if(((l>>16)&0xFFFF)==r.Key && (l&15)==r.Modifiers) {
          try{RunAction(r.Action);}catch(Exception e){MessageBox.Show(e.Message,"LAYR");}
        }
        return;
      }
      base.WndProc(ref m);
    }
    public void Dispose() { Stop();gestureTimer.Dispose();if(snipTimer!=null){snipTimer.Dispose();snipTimer=null;}if(feedback!=null){feedback.Dispose();feedback=null;}if(keyboardFeedback!=null){keyboardFeedback.Dispose();keyboardFeedback=null;}DestroyHandle(); }
  }
}
'@
  $script:shotHelper=New-Object KeySwitch21.HotkeyWindow
  [KeySwitch21.HotkeyWindow]::CaptureNoticesEnabled=[bool]$script:cfg.CaptureNotices
  [KeySwitch21.HotkeyWindow]::CustomCaptureFolder=if($script:cfg.CaptureFolder -is [string]){$script:cfg.CaptureFolder}else{'<invalid>'}
}catch{Log "Screenshot helper unavailable: $_"}
try{
  $script:deviceWatch=New-Object KeySwitch21.DeviceWatch
  if($script:deviceWatch.Registered){Log 'USB/keyboard device notifications registered'}
  else{Log 'Device notifications unavailable; safety polling remains active'}
}catch{Log "Device notification window unavailable: $_"}
$shotForm=New-Object Windows.Forms.Form
$shotForm.Text='LAYR | 快捷鍵管理'
$shotForm.ClientSize=New-Object Drawing.Size(700,510)
$shotForm.FormBorderStyle='FixedDialog'
$shotForm.MaximizeBox=$false;$shotForm.MinimizeBox=$false
$shotForm.StartPosition='CenterParent'
$shotForm.Font=$f.Font;$shotForm.BackColor=$f.BackColor;$shotForm.ForeColor=$f.ForeColor;$shotForm.AutoScaleMode='Dpi'
Enable-WindowFit $shotForm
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
Name-Control $shotCapture '辨識按鍵或組合鍵，Tab 離開' 'Capture shortcut; Tab to leave'
Name-Control $shotAction '快捷鍵動作' 'Shortcut action'
Name-Control $shotList '已設定快捷鍵' 'Configured shortcuts'
Name-Control $shotStatus '快捷鍵狀態' 'Shortcut status'
$shotForm.CancelButton=$shotClose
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
# Monotonic timestamps measure the age of the actual observation, not when a delayed scan is read.
function Observation-AgeMs([long]$observed,[long]$now){
  if($observed -le 0 -or $now -lt $observed){return [double]::PositiveInfinity}
  return (($now-$observed)*1000.0/[Diagnostics.Stopwatch]::Frequency)
}
function Invalidate-ShotProof{
  $script:shotConnected=$false;$script:shotLastChecked=0L
  $script:shotBluetoothContainer=[Guid]::Empty;$script:shotTaskId=''
}
# Treat initial activation as one transaction; do not silently leave half a configuration intercepting input.
function Activate-ShortcutSet($helper,$normal,$rows,$advanced){
  try{
    $ok=$helper.ActivateRules($normal)
    if($ok -and @($rows).Count -gt 0){$ok=$helper.ActivateFunctionRows($rows,$normal)}
    if($ok -and @($advanced).Count -gt 0){$ok=$helper.ActivateAdvanced($advanced,$normal,$rows)}
    $report=[string]$helper.LastReport
    if(!$ok){$helper.Stop();return [pscustomobject]@{OK=$false;Report=('快捷鍵整組已暫停：'+$report+'；請排除衝突後重新套用。')}}
    return [pscustomobject]@{OK=$true;Report=$report}
  }catch{
    $helper.Stop()
    return [pscustomobject]@{OK=$false;Report=('快捷鍵整組已暫停：'+$_.Exception.Message)}
  }
}
function Update-Shot([switch]$Force){
  if(!$script:shotHelper){$shotStatus.Text='快捷鍵元件不可用。';return}
  try{
    # The standalone emergency command must stop ALL custom input, even during editing.
    if(Test-Path -LiteralPath $fnPause){
      if($script:shotWanted -ne -2){$script:shotHelper.Stop();$script:shotWanted=-2}
      if($script:cfg.ShortcutsEnabled -or $script:cfg.FunctionRowsEnabled -or $script:cfg.AdvancedEnabled -or $script:cfg.AutoProfile){
        $script:cfg.ShortcutsEnabled=$false;$script:cfg.FunctionRowsEnabled=$false;$script:cfg.AdvancedEnabled=$false;$script:cfg.AutoProfile=$false
        Save-Config
      }
      $shotStatus.Text='所有自訂快捷鍵已安全暫停；規則仍保留。'
      return
    }
    if($script:shortcutEditing){return}
    # Do not re-arm on a device/power notification before the main timer invalidates its scans.
    if($script:deviceWatch -and (($script:cfg.AutoProfile -and $script:deviceWatch.Serial -ne $script:lastDeviceSerial) -or ($script:cfg.ShotOnlyUSB -and $script:deviceWatch.HardSerial -ne $script:lastHardDeviceSerial))){
      Invalidate-ShotProof
      if($script:shotWanted -ne -1){$script:shotHelper.Stop();$script:shotWanted=-1}
      return
    }
    if($script:cfg.AutoProfile -and !(Test-ProfileGate)){
      if($script:shotWanted -ne 3){$script:shotHelper.Stop();$script:shotWanted=3}
      $shotStatus.Text='自動設定檔等待唯一、安全且最新的裝置確認；快捷鍵暫停。'
      return
    }
    [KeySwitch21.ShortcutRule[]]$rules=@(Get-ShortcutRules $script:cfg.ShortcutRules)
    if(!$script:cfg.ShortcutsEnabled){[KeySwitch21.ShortcutRule[]]$rules=@()}
    [KeySwitch21.FunctionRowRule[]]$fnRules=@()
    if($script:cfg.FunctionRowsEnabled){$fnRules=@(Get-FunctionRows $script:cfg.FunctionRows)}
    [KeySwitch21.AdvancedRule[]]$advRules=@()
    if($script:cfg.AdvancedEnabled){$advRules=@(Get-AdvancedRules $script:cfg.AdvancedRules)}
    $boundProfile=Find-Profile $script:cfg.ActiveProfile
    if($boundProfile -and $boundProfile.DeviceId){$script:cfg.ShotOnlyUSB=$true;$script:cfg.ShotReceiver=$boundProfile.DeviceId}
    $requested=($rules.Count -gt 0 -or $fnRules.Count -gt 0 -or $advRules.Count -gt 0)
    $waiting=$false
    if($requested -and $script:cfg.ShotOnlyUSB){
      $id=[string]$script:cfg.ShotReceiver
      if($Force -or ($script:shotTaskId -and $script:shotTaskId -ne $id)){Invalidate-ShotProof}
      if($script:shotCheckedId -ne $id){
        $script:shotConnected=$false;$script:shotBluetoothContainer=[Guid]::Empty;$script:shotLastChecked=0L
      }
      $now=[Diagnostics.Stopwatch]::GetTimestamp()
      if($script:shotTask -and $script:shotTask.IsCompleted){
        $task=$script:shotTask;$script:shotTask=$null
        if($task.IsFaulted){Log "Selected keyboard scan failed: $($task.Exception.GetBaseException().Message)"}
        if($task.Status -eq [Threading.Tasks.TaskStatus]::RanToCompletion -and $script:shotTaskId -eq $id -and (Observation-AgeMs $script:shotStarted $now) -le 2500){
          $found=@($task.Result | Where-Object {$_.InstanceId -eq $id -and $_.Kind -in @('USB','Bluetooth') -and $_.Connected})
          $script:shotConnected=$found.Count -eq 1
          $script:shotBluetoothContainer=[Guid]::Empty
          if($script:shotConnected -and $found[0].Kind -eq 'Bluetooth'){$script:shotBluetoothContainer=$found[0].ContainerId}
          $script:shotCheckedId=$id;$script:shotLastChecked=$script:shotStarted
        }else{$script:shotConnected=$false;$script:shotLastChecked=0L}
      }
      $age=Observation-AgeMs $script:shotLastChecked $now
      if((Safe-Id $id) -and !$script:shotTask -and ($script:shotRefresh -or $age -ge 1200 -or $script:shotCheckedId -ne $id)){
        $script:shotTaskId=$id;$script:shotStarted=$now;$script:shotRefresh=$false
        $script:shotTask=[KeySwitch22.DeviceProbe]::SnapshotSelectedAsync([string[]]@($id))
      }
      if($script:shotBluetoothContainer -ne [Guid]::Empty -and ![KeySwitch22.DeviceProbe]::BluetoothConnected($script:shotBluetoothContainer)){$script:shotConnected=$false}
      if(!(Safe-Id $id) -or !$script:shotConnected -or $age -gt 2500){$requested=$false;$waiting=$true}
    }
    $wanted=if($requested){1}elseif($waiting){2}else{0}
    if(!$Force -and $script:shotWanted -eq $wanted){
      if($requested -and !$script:shotActivationFailed){
        $script:shotHelper.FunctionHeartbeat()
        if($script:shotHelper.AdvancedRegistrationFailed){
          $scopeReport=[string]$script:shotHelper.AdvancedReport
          $shotStatus.Text='目前應用程式的進階快捷鍵已暫停：'+$scopeReport
          if($script:lastAdvancedWarning -ne $scopeReport){
            $script:lastAdvancedWarning=$scopeReport
            $tip.ShowBalloonTip(5000,'LAYR 進階快捷鍵衝突',$shotStatus.Text,[Windows.Forms.ToolTipIcon]::Warning)
          }
        }elseif($shotStatus.Text -like '目前應用程式的進階快捷鍵已暫停：*'){
          $shotStatus.Text='一般快捷鍵及功能列依設定啟用；'+$script:shotHelper.AdvancedReport
        }
      }
      return
    }
    $script:shotWanted=$wanted
    if(!$requested){$script:shotHelper.Stop();$shotStatus.Text=if($waiting){'指定外接鍵盤連線未確認，快捷鍵暫停；請檢查連線或重新選擇裝置。'}else{'快捷鍵已關閉。'};return}
    $activation=Activate-ShortcutSet $script:shotHelper $rules $fnRules $advRules
    $script:shotActivationFailed=!$activation.OK
    $script:lastAdvancedWarning=''
    $shotStatus.Text=$activation.Report
    if(!$activation.OK){
      if($script:lastShortcutWarning -ne $shotStatus.Text){
        $script:lastShortcutWarning=$shotStatus.Text
        $tip.ShowBalloonTip(5000,'LAYR 快捷鍵衝突或啟用失敗',$shotStatus.Text,[Windows.Forms.ToolTipIcon]::Warning)
      }
    }else{$script:lastShortcutWarning='' }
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
    [void]$shotForm.ShowDialog($(if($deviceOptions.Visible){$deviceOptions}else{$f}))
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
    if($script:cfg.AdvancedEnabled -and $shotEnabled.Checked){
      $issue=[KeySwitch21.HotkeyWindow]::ValidateAdvanced([KeySwitch21.AdvancedRule[]]@(Get-AdvancedRules $script:cfg.AdvancedRules),$rules,[KeySwitch21.FunctionRowRule[]]@())
      if($issue){throw $issue}
    }
    $id=[string]$script:cfg.ShotReceiver
    if((($rules.Count -gt 0 -and $shotEnabled.Checked) -or $script:cfg.FunctionRowsEnabled) -and $shotOnly.Checked){
      if($ex.SelectedItem -and (Safe-Id $ex.SelectedItem.Id)){$id=$ex.SelectedItem.Id}
      elseif(Safe-Id $script:cfg.External){$id=$script:cfg.External}
      if(!(Safe-Id $id)){throw '請先選擇外接 USB／藍牙鍵盤，或取消連線限定。'}
    }
    if($shotEnabled.Checked -and (Test-Path -LiteralPath $fnPause)){Remove-Item -LiteralPath $fnPause -Force}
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
$bShot.Add_Click({Open-Studio})
$mShot.Add_Click({Open-Studio})
function Open-CaptureFolder{
  $folder=[KeySwitch21.HotkeyWindow]::ConfiguredScreenshotsFolder()
  if(![KeySwitch21.HotkeyWindow]::CustomCaptureFolder){[void][IO.Directory]::CreateDirectory($folder)}
  Start-Process -FilePath (Join-Path $env:SystemRoot 'explorer.exe') -ArgumentList ('"'+$folder+'"')
}
$mScreenshots.Add_Click({try{Open-CaptureFolder}catch{Notice "無法開啟截圖資料夾：$($_.Exception.Message)" 'Error'}})
$mShotOff.Add_Click({
  try{Set-Content -LiteralPath $fnPause -Value 'STOP' -Encoding ASCII;$script:cfg.ShortcutsEnabled=$false;$script:cfg.FunctionRowsEnabled=$false;$script:cfg.AdvancedEnabled=$false;$script:cfg.AutoProfile=$false;Update-Shot -Force;Save-Config;State '自訂快捷鍵與功能列已暫停；規則仍保留。'}catch{State "無法儲存快捷鍵設定：$_"}
})
foreach($c in $shotForm.Controls){
  if($c -isnot [Windows.Forms.Button]){$c.ForeColor=$ink}
  if($c -is [Windows.Forms.ComboBox] -or $c -is [Windows.Forms.TextBox] -or $c -is [Windows.Forms.ListBox]){$c.BackColor=$surface}
}

# Function-row configuration: explicit two-key calibration, opt-in, no driver.
$fnForm=New-Object Windows.Forms.Form
$fnForm.Text='LAYR | 功能列反轉（Fn Lock Beta）'
$fnForm.ClientSize=New-Object Drawing.Size(730,550)
$fnForm.FormBorderStyle='FixedDialog';$fnForm.MaximizeBox=$false;$fnForm.MinimizeBox=$false
$fnForm.StartPosition='CenterParent';$fnForm.AutoScaleMode='Dpi'
$fnForm.Font=$f.Font;$fnForm.BackColor=$baseColor;$fnForm.ForeColor=$ink
Enable-WindowFit $fnForm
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
$null=FnLabel '依序按同一顆 F 鍵的兩種按法，再選動作、加入並儲存。支援單按為多媒體鍵或一般 F 鍵的兩種鍵盤。' 24 59 680 44
$fnList=New-Object Windows.Forms.ListView
$fnList.Location=New-Object Drawing.Point(24,111);$fnList.Size=New-Object Drawing.Size(682,156)
$fnList.View='Details';$fnList.FullRowSelect=$true;$fnList.MultiSelect=$false;$fnList.HideSelection=$false
$fnList.BackColor=$surface;$fnList.ForeColor=$ink
[void]$fnList.Columns.Add('單按 F 鍵',113);[void]$fnList.Columns.Add('執行功能',273);[void]$fnList.Columns.Add('Fn 組合送出原 F 鍵',275)
$fnForm.Controls.Add($fnList)
Name-Control $fnList '功能列規則' 'Function row rules'
$null=FnLabel '① 單按這顆鍵' 24 279 210 25
$null=FnLabel '② Fn + 同一顆鍵' 254 279 238 25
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
$fnStatus=FnLabel '例如單按 F1 → 音量降低，Fn + F1 → 原 F1。兩欄必須有不同可辨識訊號；若不支援，可保留停用。' 24 450 682 48
$fnApply=FnButton '儲存並套用' 24 509 165 33
Style-Button $fnApply $true
$fnCancel=FnButton '取消／關閉' 541 509 165 33
Name-Control $fnPlain '單按 F 鍵辨識，Tab 離開' 'Plain F-key capture; Tab to leave'
Name-Control $fnReturn 'Fn 組合鍵辨識，Tab 離開' 'Fn combination capture; Tab to leave'
Name-Control $fnAction '功能列動作' 'Function-row action'
Name-Control $fnStatus '功能列狀態' 'Function-row status'
$fnForm.CancelButton=$fnCancel
$script:editFn=@()
function Clean-AppLabel($name){
  if($name -isnot [string]){return ''}
  return (($name -replace '[\p{C}]',' ').Trim().Substring(0,[Math]::Min(100,($name -replace '[\p{C}]',' ').Trim().Length)))
}
function Get-FunctionRows($source){
  $result=New-Object 'System.Collections.Generic.List[KeySwitch21.FunctionRowRule]'
  foreach($entry in @($source)){
    if($null -eq $entry){continue}
    $r=New-Object KeySwitch21.FunctionRowRule
    $r.Key=[uint32]$entry.Key;$r.ReturnKey=[uint32]$entry.ReturnKey;$r.Action=[string]$entry.Action
    if($entry.PSObject.Properties['MediaFirst'] -and $entry.MediaFirst -isnot [bool]){throw '功能列方向不合法。'}
    $r.MediaFirst=($entry.MediaFirst -is [bool] -and $entry.MediaFirst)
    if($entry.PSObject.Properties['Payload'] -and $null -ne $entry.Payload -and $entry.Payload -isnot [string]){throw '無效的功能列應用程式。'}
    $r.Payload=[string]$entry.Payload;$r.AppName=Clean-AppLabel $entry.AppName
    $result.Add($r)
  }
  return $result.ToArray()
}
function Render-FunctionRows{
  $fnList.Items.Clear()
  foreach($r in $script:editFn){
    $item=New-Object Windows.Forms.ListViewItem([KeySwitch21.HotkeyWindow]::Describe([KeySwitch21.HotkeyWindow]::FunctionActionKey($r),0))
    [void]$item.SubItems.Add((Action-Name $r.Action))
    [void]$item.SubItems.Add($(if($r.MediaFirst){[KeySwitch21.HotkeyWindow]::Describe($r.Key,0)+' (原樣保留)'}else{('{0} → {1}' -f [KeySwitch21.HotkeyWindow]::Describe($r.ReturnKey,0),[KeySwitch21.HotkeyWindow]::Describe($r.Key,0))}))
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
    $fnStatus.Text='先按單鍵，再按 Fn＋同一鍵；兩種方向都支援。若單按已是多媒體鍵，Fn 送出的原 F 鍵會保持不變。'
    if(!$script:shotHelper.StartFunctionProbe($fnPlain,$fnReturn)){$fnStatus.Text='Windows 按鍵辨識元件無法啟用；無法新增規則。'}
    $fnForm.DialogResult=[Windows.Forms.DialogResult]::None
    [void]$fnForm.ShowDialog($(if($deviceOptions.Visible){$deviceOptions}elseif($studio -and $studio.Visible){$studio}else{$f}))
  }finally{
    $script:shotHelper.StopFunctionProbe()
    $script:shortcutEditing=($studio -and $studio.Visible)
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
    if($fnPlain.CapturedModifiers -ne 0 -or $fnReturn.CapturedModifiers -ne 0 -or $fnPlain.MediaCommand -or $fnReturn.MediaCommand){throw 'Windows 沒有收到可攔截的獨立按鍵訊號，不能反轉。'}
    $r=[KeySwitch21.HotkeyWindow]::CalibrateFunctionRow($fnPlain.CapturedKey,$fnReturn.CapturedKey,$script:shortcutActions[[string]$fnAction.SelectedItem])
    if(!$r){throw '需要一個 F1–F12 與一個不同的多媒體／F13–F24 訊號。兩欄相同或無訊號時，無法用軟體反轉。'}
    $next=@($script:editFn | Where-Object {$_.Key -ne $r.Key});$next+= $r
    [KeySwitch21.FunctionRowRule[]]$typed=@($next)
    $issue=[KeySwitch21.HotkeyWindow]::ValidateFunctionRows($typed,[KeySwitch21.ShortcutRule[]]@(Active-OrdinaryRules))
    if($issue){throw $issue}
    $script:editFn=@($next | Sort-Object Key);Render-FunctionRows;$fnEnabled.Checked=$true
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
    if($script:cfg.AdvancedEnabled -and $fnEnabled.Checked){
      $issue=[KeySwitch21.HotkeyWindow]::ValidateAdvanced([KeySwitch21.AdvancedRule[]]@(Get-AdvancedRules $script:cfg.AdvancedRules),[KeySwitch21.ShortcutRule[]]@(Active-OrdinaryRules),$rows)
      if($issue){throw $issue}
    }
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
$bFn.Add_Click({Open-QuickEditor 'Fn' $null})
$mFn.Add_Click({Open-QuickEditor 'Fn' $null})
$mFnOff.Add_Click({
  try{$script:cfg.FunctionRowsEnabled=$false;Update-Shot -Force;Save-Config;State '功能列反轉已暫停，原按鍵恢復。'}catch{State "無法儲存功能列設定：$_"}
})

# Keyboard Studio: profile state, visual bindings, advanced shortcuts, preferences and diagnostics.
function L([string]$zh,[string]$en){if($script:cfg.Language -eq 'en-US'){$en}else{$zh}}
function Get-AdvancedRules($source){
  $result=New-Object 'System.Collections.Generic.List[KeySwitch21.AdvancedRule]'
  foreach($entry in @($source)){
    if($null -eq $entry){continue}
    $r=New-Object KeySwitch21.AdvancedRule
    $r.Key=[uint32]$entry.Key;$r.Modifiers=[uint32]$entry.Modifiers
    $r.Gesture=[string]$entry.Gesture;$r.Action=[string]$entry.Action;$r.Payload=[string]$entry.Payload;$r.Scope=[string]$entry.Scope;$r.AppName=Clean-AppLabel $entry.AppName
    $result.Add($r)
  }
  return $result.ToArray()
}
function Copy-Rules($source){
  # Clone data rather than retaining references to editable UI objects.
  return @($source | ForEach-Object {if($null -ne $_){($_ | ConvertTo-Json -Depth 6 -Compress | ConvertFrom-Json)}})
}
function New-Profile([string]$name,[bool]$clone){
  $p=[pscustomobject]@{Id=[Guid]::NewGuid().ToString('N');Name=$name;DeviceId='';ShortcutRules=@();FunctionRows=@();AdvancedRules=@();ShortcutsEnabled=$false;FunctionRowsEnabled=$false;AdvancedEnabled=$false;ShotOnlyUSB=$false;ShotReceiver=''}
  if($clone){
    foreach($key in @('ShortcutRules','FunctionRows','AdvancedRules')){$p.$key=@(Copy-Rules $script:cfg.$key)}
    foreach($key in @('ShortcutsEnabled','FunctionRowsEnabled','AdvancedEnabled','ShotOnlyUSB','ShotReceiver')){$p.$key=$script:cfg.$key}
  }
  return $p
}
function Find-Profile($id){@($script:cfg.Profiles | Where-Object {$_.Id -eq $id}) | Select-Object -First 1}
function Store-ActiveProfile{
  $p=Find-Profile $script:cfg.ActiveProfile
  if(!$p){return}
  foreach($key in @('ShortcutRules','FunctionRows','AdvancedRules')){$p.$key=@(Copy-Rules $script:cfg.$key)}
  foreach($key in @('ShortcutsEnabled','FunctionRowsEnabled','AdvancedEnabled','ShotOnlyUSB','ShotReceiver')){$p.$key=$script:cfg.$key}
}
function Profile-Name($id){$p=Find-Profile $id;if($p){$p.Name}else{'Default'}}
function Validate-ProfileName([string]$name){
  if([string]::IsNullOrWhiteSpace($name) -or $name.Length -gt 40 -or $name -match '[\r\n\x00-\x1f]'){throw 'Profile name: 1–40 characters.'}
  if(@($script:cfg.Profiles | Where-Object {$_.Name -eq $name}).Count){throw 'Profile name already exists.'}
  if(@($script:cfg.Profiles).Count -ge 20){throw 'Maximum 20 profiles.'}
}
function Switch-Profile([string]$id){
  $p=Find-Profile $id
  if(!$p -or $id -eq $script:cfg.ActiveProfile){return}
  Store-ActiveProfile
  foreach($key in @('ShortcutRules','FunctionRows','AdvancedRules')){$script:cfg.$key=@(Copy-Rules $p.$key)}
  foreach($key in @('ShortcutsEnabled','FunctionRowsEnabled','AdvancedEnabled','ShotOnlyUSB','ShotReceiver')){$script:cfg.$key=$p.$key}
  $script:cfg.ActiveProfile=$id
  Save-Config;Update-Shot -Force
  $bStudio.Text=('Keyboard Studio  ·  '+$p.Name)
}
if($script:shotHelper -and (!$script:cfg.Profiles -or !(Find-Profile $script:cfg.ActiveProfile))){
  $initialProfile=New-Profile 'Default' $true
  $script:cfg.Profiles=@($initialProfile);$script:cfg.ActiveProfile=$initialProfile.Id;$script:cfg.DefaultProfile=$initialProfile.Id
  Save-Config
}
if(!(Find-Profile $script:cfg.DefaultProfile)){$script:cfg.DefaultProfile=$script:cfg.ActiveProfile}
$bStudio.Text=('Keyboard Studio  ·  '+(Profile-Name $script:cfg.ActiveProfile))

# English preview for primary controls (legacy device error/driver strings remain Traditional Chinese).
if($script:cfg.Language -eq 'en-US'){
  $translations=@{'鍵盤與快捷鍵'='Keyboards and shortcuts';'裝置與偏好'='Devices and preferences';'快捷鍵與設定'='Shortcuts and settings';'內建鍵盤'='Internal keyboard';'緊急恢復'='Emergency restore';'暫停屏蔽'='Pause blocking';'功能列與 Fn'='Function keys and Fn';'重新自動辨識'='Detect again';'完成'='Done';'使用引導'='Getting started';'鍵盤切換・自訂快捷鍵'='Keyboard switching and shortcuts';'內建鍵盤（HPQ8001）'='Internal keyboard (HPQ8001)';'外接鍵盤'='External keyboard';'先斷開外接 USB／藍牙鍵盤，再掃描內建鍵盤。'='Disconnect the external keyboard, then scan.';'重新連接外接鍵盤並掃描；選擇指定外接鍵盤。'='Reconnect, scan and select the external keyboard.';'斷開後掃描'='Scan disconnected';'連接後掃描'='Scan connected';'登入 Windows 時啟動'='Launch at sign-in';'啟動 LAYR 時自動屏蔽'='Auto-block on launch';'選好兩把鍵盤後直接啟用；LAYR 會自動確認，不需要輸入測試文字。'='Select both keyboards and enable. LAYR verifies automatically; no typing test.';'啟用輸入屏蔽'='Enable blocking';'緊急恢復／暫停'='Emergency pause';'快捷鍵管理'='Shortcuts';'功能列設定'='Function row';'縮小至系統匣'='Minimize to tray';'主要支援 HP Victus 15（HPQ8001）｜其他型號尚未驗證'='Primary target: HP Victus 15 (HPQ8001); other models unverified';'開啟設定'='Open settings';'暫停功能列反轉'='Pause function row';'暫停所有自訂快捷鍵'='Pause all shortcuts';'恢復並離開'='Restore and exit'}
  foreach($ctl in @($f.Controls)+@($homeCard.Controls)+@($deviceOptions.Controls)){if($ctl -and $translations.ContainsKey($ctl.Text)){$ctl.Text=$translations[$ctl.Text]}}
  foreach($ctl in $menu.Items){if($translations.ContainsKey($ctl.Text)){$ctl.Text=$translations[$ctl.Text]}}
}
$studio=New-Object Windows.Forms.Form
$studio.Text='LAYR | Keyboard Studio'
$studio.ClientSize=New-Object Drawing.Size(880,650);$studio.MinimumSize=New-Object Drawing.Size(896,688)
$studio.StartPosition='CenterScreen';$studio.Font=$f.Font;$studio.BackColor=$baseColor;$studio.ForeColor=$ink;$studio.AutoScaleMode='Dpi';$studio.FormBorderStyle='FixedDialog';$studio.MaximizeBox=$false;$studio.MinimizeBox=$false
Enable-WindowFit $studio
$tabs=New-Object Windows.Forms.TabControl;$tabs.Location=New-Object Drawing.Point(12,12);$tabs.Size=New-Object Drawing.Size(856,592);$studio.Controls.Add($tabs)
function Studio-Tab($txt){
  $p=New-Object Windows.Forms.TabPage;$p.Text=$txt;$p.BackColor=$baseColor;$p.ForeColor=$ink;[void]$tabs.TabPages.Add($p);$p
}
function Studio-Label($parent,$txt,$x,$y,$w,$h){
  $o=New-Object Windows.Forms.Label;$o.Text=$txt;$o.Location=New-Object Drawing.Point($x,$y);$o.Size=New-Object Drawing.Size($w,$h);$o.ForeColor=$ink;$parent.Controls.Add($o);$o
}
function Studio-Button($parent,$txt,$x,$y,$w,$h){
  $o=New-Object Windows.Forms.Button;$o.Text=$txt;$o.Location=New-Object Drawing.Point($x,$y);$o.Size=New-Object Drawing.Size($w,$h);Style-Button $o;$parent.Controls.Add($o);$o
}
function Studio-Text($parent,$x,$y,$w,$h,[bool]$multi=$false){
  $o=New-Object Windows.Forms.TextBox;$o.Multiline=$multi;$o.Location=New-Object Drawing.Point($x,$y);$o.Size=New-Object Drawing.Size($w,$h);$o.BackColor=$surface;$o.ForeColor=$ink;if($multi){$o.ScrollBars='Vertical'};$parent.Controls.Add($o);$o
}
function Studio-Combo($parent,$x,$y,$w,$items){
  $o=New-Object Windows.Forms.ComboBox;$o.DropDownStyle='DropDownList';$o.Location=New-Object Drawing.Point($x,$y);$o.Size=New-Object Drawing.Size($w,30);$o.BackColor=$surface;$o.ForeColor=$ink
  foreach($item in $items){[void]$o.Items.Add($item)}
  if($o.Items.Count){$o.SelectedIndex=0};$parent.Controls.Add($o);$o
}
function Studio-Check($parent,$txt,$x,$y,$w){
  $o=New-Object Windows.Forms.CheckBox;$o.Text=$txt;$o.Location=New-Object Drawing.Point($x,$y);$o.Size=New-Object Drawing.Size($w,28);$o.ForeColor=$ink;$parent.Controls.Add($o);$o
}
function Studio-List($parent,$x,$y,$w,$h){
  $o=New-Object Windows.Forms.ListBox;$o.Location=New-Object Drawing.Point($x,$y);$o.Size=New-Object Drawing.Size($w,$h);$o.BackColor=$surface;$o.ForeColor=$ink;$parent.Controls.Add($o);$o
}
function Studio-Capture($parent,$x,$y,$w){
  if($script:shotHelper){$o=New-Object KeySwitch21.CaptureBox}else{$o=New-Object Windows.Forms.TextBox;$o.Enabled=$false}
  $o.Location=New-Object Drawing.Point($x,$y);$o.Size=New-Object Drawing.Size($w,30);$o.BackColor=$surface;$o.ForeColor=$ink;$parent.Controls.Add($o);$o
}
$quickTab=Studio-Tab (L '快速設定' 'Quick setup')
$visualTab=Studio-Tab (L '鍵盤配置' 'Keyboard')
$profileTab=Studio-Tab (L '設定檔' 'Profiles')
$advancedTab=Studio-Tab (L '進階快捷鍵' 'Advanced')
$testTab=Studio-Tab (L '按鍵測試' 'Key test')
$overviewTab=Studio-Tab (L '總覽與截圖' 'Overview & capture')
$settingsTab=Studio-Tab (L '設定與診斷' 'Settings')
$studioStatus=Studio-Label $studio '' 18 612 694 32
$studioClose=Studio-Button $studio (L '完成' 'Done') 734 611 132 32
$studioClose.Add_Click({$studio.Close()})
$studio.CancelButton=$studioClose
Name-Control $tabs '鍵盤工作室分頁' 'Keyboard Studio tabs'
Name-Control $studioStatus '工作室狀態' 'Studio status'
$visualTitle=Studio-Label $visualTab (L '點選按鍵，設定你想執行的功能' 'Select a key and choose an action') 18 14 806 30
$visualTitle.Font=New-Object Drawing.Font('Microsoft JhengHei UI',15,[Drawing.FontStyle]::Bold)
$null=Studio-Label $visualTab (L '反白為已設定按鍵。方向鍵移動鍵盤焦點，Enter 選取；Tab 離開辨識欄。' 'Highlighted keys are configured. Arrows navigate, Enter selects, Tab leaves capture.') 18 48 808 23
$script:keyButtons=@{};$script:visualKeyGrid=@{}
function Set-VisualGridTabStop($button){
  foreach($key in $script:visualKeyGrid.Values){$key.TabStop=($key -eq $button)}
}
function Get-AdjacentVisualKey($button,[Windows.Forms.Keys]$direction){
  if(!($button.Name -match '^visualKey_(\d+)_(\d+)$')){return $button}
  $row=[int]$Matches[1];$col=[int]$Matches[2]
  switch($direction.ToString()){
    'Left' {$col--}
    'Right' {$col++}
    'Up' {$row--}
    'Down' {$row++}
    default {return $button}
  }
  # Rows can have different lengths, so clamp vertical moves to their last key.
  if($direction -in @([Windows.Forms.Keys]::Up,[Windows.Forms.Keys]::Down)){
    while($col -gt 0 -and !$script:visualKeyGrid.ContainsKey("$row,$col")){$col--}
  }
  if($script:visualKeyGrid.ContainsKey("$row,$col")){return $script:visualKeyGrid["$row,$col"]}
  return $button
}
$layout=@(
  @('Esc:27','F1:112','F2:113','F3:114','F4:115','F5:116','F6:117','F7:118','F8:119','F9:120','F10:121','F11:122','F12:123','PrtSc:44','Ins:45'),
  @('~:192','1:49','2:50','3:51','4:52','5:53','6:54','7:55','8:56','9:57','0:48','-:189','=:187','Bksp:8','Del:46'),
  @('Tab:9','Q:81','W:87','E:69','R:82','T:84','Y:89','U:85','I:73','O:79','P:80','[:219',']:221','Home:36','PgUp:33'),
  @('Caps:20','A:65','S:83','D:68','F:70','G:71','H:72','J:74','K:75','L:76',';:186','Quote:222','Enter:13','End:35','PgDn:34'),
  @('Shift:16','Z:90','X:88','C:67','V:86','B:66','N:78','M:77',',:188','.:190','/:191','↑:38','←:37','↓:40','→:39'),
  @('Ctrl:17','Win:91','Alt:18','Space:32','Mute:173','Vol−:174','Vol+:175','Prev:177','Play:179','Next:176','Stop:178')
)
for($row=0;$row -lt $layout.Count;$row++){
  for($col=0;$col -lt $layout[$row].Count;$col++){
    $part=$layout[$row][$col].Split(':');$key=[uint32]$part[1]
    $btn=Studio-Button $visualTab $part[0] (18+$col*54) (78+$row*38) 50 34
    $btn.Tag=$key;$script:keyButtons[[int]$key]=$btn
    $btn.Name="visualKey_${row}_${col}";$script:visualKeyGrid["$row,$col"]=$btn
    $btn.TabStop=($row -eq 0 -and $col -eq 0)
    Name-Control $btn ('按鍵 '+$part[0]) ('Key '+$part[0])
    $btn.AccessibleDescription=(L '方向鍵移動，Enter 或空白鍵選取，Tab 離開。' 'Arrows move; Enter or Space selects; Tab leaves.')
    $btn.Add_Enter({param($sender,$e) Set-VisualGridTabStop $sender})
    $btn.Add_PreviewKeyDown({param($sender,$e) if($e.KeyCode.ToString() -in @('Left','Right','Up','Down')){$e.IsInputKey=$true}})
    $btn.Add_KeyDown({
      param($sender,$e)
      if($e.KeyCode.ToString() -in @('Left','Right','Up','Down')){
        $next=Get-AdjacentVisualKey $sender $e.KeyCode
        Set-VisualGridTabStop $next;[void]$next.Focus();$e.Handled=$true;$e.SuppressKeyPress=$true
      }
    })
    $btn.Add_Click({
      param($sender,$eventArgs)
      $key=[uint32]$sender.Tag
      if($key -in @(16,17,18,91)){
        switch($key){16{$vShift.Checked=!$vShift.Checked}17{$vCtrl.Checked=!$vCtrl.Checked}18{$vAlt.Checked=!$vAlt.Checked}91{$vWin.Checked=!$vWin.Checked}};return
      }
      $mods=0;if($vCtrl.Checked){$mods+=2};if($vAlt.Checked){$mods+=1};if($vShift.Checked){$mods+=4};if($vWin.Checked){$mods+=8}
      if($script:shotHelper){$vCapture.SetCapture($key,$mods)}
      $studioStatus.Text=(L '已選擇：' 'Selected: ')+[KeySwitch21.HotkeyWindow]::Describe($key,$mods)
    })
  }
}
$vCtrl=Studio-Check $visualTab 'Ctrl' 18 310 70
$vAlt=Studio-Check $visualTab 'Alt' 94 310 70
$vShift=Studio-Check $visualTab 'Shift' 170 310 78
$vWin=Studio-Check $visualTab 'Win' 254 310 70
$vCapture=Studio-Capture $visualTab 18 343 336
$vActions=Studio-Combo $visualTab 366 343 270 @($script:shortcutActions.Keys)
$vSave=Studio-Button $visualTab (L '套用規則' 'Apply') 646 342 180 34
Style-Button $vSave $true
$null=Studio-Label $visualTab (L '搜尋規則' 'Find rules') 18 388 98 25
$vSearch=Studio-Text $visualTab 120 383 540 30
$vCount=Studio-Label $visualTab '' 674 388 152 25
$vList=Studio-List $visualTab 18 420 808 82
$vRemove=Studio-Button $visualTab (L '移除選取' 'Remove selected') 18 512 148 32
$vDuplicate=Studio-Button $visualTab (L '複製動作' 'Copy action') 174 512 146 32
$vUndo=Studio-Button $visualTab (L '復原修改' 'Undo change') 328 512 146 32
$vEnabled=Studio-Check $visualTab (L '啟用一般快捷鍵' 'Enable ordinary shortcuts') 350 310 300
$vPair=Studio-Button $visualTab (L 'Ins 截圖組合' 'Ins capture pair') 482 512 164 32
$vFn=Studio-Button $visualTab (L 'Fn 反轉設定' 'Fn calibration') 654 512 172 32
Name-Control $vSearch '搜尋一般快捷鍵' 'Search ordinary shortcuts'
$script:visualUndo=$null;$script:visibleVisualRules=@()
function Test-RuleSearch([string]$summary,[string]$query){
  # Literal words, case insensitive; never interpret user input as a wildcard/regex.
  foreach($word in ($query.Trim() -split '\s+')){
    if($word -and $summary.IndexOf($word,[StringComparison]::OrdinalIgnoreCase) -lt 0){return $false}
  }
  return $true
}
function Normal-RuleSignature($source){
  return (ConvertTo-Json -InputObject @(Get-ShortcutRules $source) -Depth 4 -Compress)
}
function Test-VisualUndo{
  return ($null -ne $script:visualUndo -and $script:visualUndo.Profile -eq $script:cfg.ActiveProfile -and $script:visualUndo.Expected -ceq (Normal-RuleSignature $script:cfg.ShortcutRules))
}
function Refresh-VisualList{
  $vList.Items.Clear();$script:visibleVisualRules=@()
  $rules=@(Get-ShortcutRules $script:cfg.ShortcutRules)
  foreach($r in $rules){
    $label=[KeySwitch21.HotkeyWindow]::Describe($r.Key,$r.Modifiers)+' → '+(Action-Name $r.Action)
    if(Test-RuleSearch ($label+' '+$r.Action) $vSearch.Text){[void]$vList.Items.Add($label);$script:visibleVisualRules+= $r}
  }
  $vCount.Text=('{0} / {1}' -f $vList.Items.Count,$rules.Count)
  $vRemove.Enabled=$false;$vDuplicate.Enabled=$false;$vUndo.Enabled=Test-VisualUndo
}
function Get-SelectedVisualRule{
  $i=$vList.SelectedIndex
  if($i -lt 0 -or $i -ge $script:visibleVisualRules.Count){return}
  $selected=$script:visibleVisualRules[$i]
  # Confirm the row still represents the exact current rule.
  $current=@(Get-ShortcutRules $script:cfg.ShortcutRules | Where-Object {$_.Key -eq $selected.Key -and $_.Modifiers -eq $selected.Modifiers -and $_.Action -ceq $selected.Action})
  if($current.Count -eq 1){return $current[0]}
}
$vSearch.Add_TextChanged({Refresh-VisualList})
Name-Control $vCapture '快捷鍵辨識，Tab 離開' 'Shortcut capture; Tab to leave'
Name-Control $vActions '要執行的動作' 'Action to perform'
Name-Control $vList '一般快捷鍵列表' 'Ordinary shortcut list' 
function Refresh-Visual{
  Refresh-VisualList
  $rules=@(Get-ShortcutRules $script:cfg.ShortcutRules)
  foreach($key in @($script:keyButtons.Keys)){
    $button=$script:keyButtons[$key];$configured=@($rules | Where-Object {$_.Key -eq $key}).Count -gt 0
    Style-Button $button $configured
    $button.AccessibleDescription=if($configured){(L '已設定快捷鍵；方向鍵移動，Enter 選取。' 'Configured shortcut; arrows move, Enter selects.')}else{(L '尚未設定；方向鍵移動，Enter 選取。' 'Not configured; arrows move, Enter selects.')}
  }
  $vEnabled.Checked=[bool]$script:cfg.ShortcutsEnabled
}
$vCapture.Add_TextChanged({
  if(!$script:shotHelper){return}
  $k=[int]$vCapture.CapturedKey
  if($k -gt 0){$studioStatus.Text=(L '目前按鍵：' 'Detected: ')+$vCapture.Text}
  if($script:keyButtons.ContainsKey($k)){
    $script:keyButtons[$k].BackColor=if($highContrast){[Drawing.SystemColors]::Highlight}else{[Drawing.Color]::FromArgb(91,141,121)}
    $script:keyButtons[$k].ForeColor=if($highContrast){[Drawing.SystemColors]::HighlightText}else{[Drawing.Color]::White}
  }
})
function Validate-ProfileRules($normal,$fnrows,$advanced){
  $issue=[KeySwitch21.HotkeyWindow]::ValidateRules([KeySwitch21.ShortcutRule[]]@($normal));if($issue){throw $issue}
  $issue=[KeySwitch21.HotkeyWindow]::ValidateFunctionRows([KeySwitch21.FunctionRowRule[]]@($fnrows),[KeySwitch21.ShortcutRule[]]@($normal));if($issue){throw $issue}
  $issue=[KeySwitch21.HotkeyWindow]::ValidateAdvanced([KeySwitch21.AdvancedRule[]]@($advanced),[KeySwitch21.ShortcutRule[]]@($normal),[KeySwitch21.FunctionRowRule[]]@($fnrows));if($issue){throw $issue}
}
# One-step undo for saved ordinary rules, in memory only. It cannot turn on any engine.
function Save-VisualRules($next,[bool]$enabled,[bool]$remember=$true){
  $next=@(Get-ShortcutRules $next)
  Validate-ProfileRules $next @(Get-FunctionRows $script:cfg.FunctionRows) @(Get-AdvancedRules $script:cfg.AdvancedRules)
  $before=@(Get-ShortcutRules $script:cfg.ShortcutRules);$oldEnabled=[bool]$script:cfg.ShortcutsEnabled
  $beforeSig=Normal-RuleSignature $before;$afterSig=Normal-RuleSignature $next
  try{$script:cfg.ShortcutRules=$next;$script:cfg.ShortcutsEnabled=$enabled;Save-Config}
  catch{$script:cfg.ShortcutRules=$before;$script:cfg.ShortcutsEnabled=$oldEnabled;Store-ActiveProfile;throw}
  if($remember -and $beforeSig -cne $afterSig){$script:visualUndo=[pscustomobject]@{Profile=$script:cfg.ActiveProfile;Before=$before;Expected=$afterSig}}
  elseif(!$remember){$script:visualUndo=$null}
  Refresh-Visual
}
function Undo-VisualRules{
  if(!(Test-VisualUndo)){throw (L '沒有可復原的修改，或設定檔已變更。' 'No available undo, or profile changed.')}
  Save-VisualRules $script:visualUndo.Before ([bool]$script:cfg.ShortcutsEnabled) $false
  $studioStatus.Text=(L '已復原規則；原啟用／暫停狀態不變。' 'Rules restored; enable and pause states unchanged.')
}
function Remove-VisualRule{
  $r=Get-SelectedVisualRule;if(!$r){return}
  $next=@(Get-ShortcutRules $script:cfg.ShortcutRules | Where-Object {!($_.Key -eq $r.Key -and $_.Modifiers -eq $r.Modifiers)})
  Save-VisualRules $next ([bool]$script:cfg.ShortcutsEnabled)
  $studioStatus.Text=(L '已移除規則，可復原。' 'Rule removed. Undo is available.')
}
function Copy-VisualDraft{
  $r=Get-SelectedVisualRule;if(!$r){return}
  $vList.ClearSelected();$vCapture.SetCapture(0,0);$vActions.SelectedItem=Action-Name $r.Action
  foreach($c in @($vCtrl,$vAlt,$vShift,$vWin)){$c.Checked=$false}
  [void]$vCapture.Focus();$studioStatus.Text=(L '動作已帶入，請指定新按鍵後套用。' 'Action copied. Choose a new shortcut and apply.')
}
# Restore only known fields. A backup is data, never executable code or authority to arm filters.
function Read-RestoreRules($record){
  foreach($entry in @(@{Name='ShortcutRules';Max=16;Keys=@('Key','Modifiers','Action')},@{Name='FunctionRows';Max=12;Keys=@('Key','ReturnKey','Action')},@{Name='AdvancedRules';Max=24;Keys=@('Key','Modifiers','Gesture','Action','Payload','Scope')})){
    $value=$record.($entry.Name)
    if(!$record.PSObject.Properties[$entry.Name] -or $value -isnot [array] -or $value.Count -gt $entry.Max){throw "Invalid backup rule list: $($entry.Name)"}
    foreach($r in $value){
      if($r -isnot [pscustomobject]){throw 'Invalid rule object.'}
      foreach($key in $entry.Keys){
        if(!$r.PSObject.Properties[$key]){throw "Missing rule field: $key"}
        if($key -in @('Key','Modifiers','ReturnKey')){
          if(($r.$key -isnot [int] -and $r.$key -isnot [long] -and $r.$key -isnot [uint32]) -or $r.$key -lt 0 -or $r.$key -gt 255){throw "Invalid numeric rule field: $key"}
        }elseif($r.$key -isnot [string]){throw "Invalid text rule field: $key"}
      }
    }
  }
  $normal=@(Get-ShortcutRules $record.ShortcutRules);$rows=@(Get-FunctionRows $record.FunctionRows);$advanced=@(Get-AdvancedRules $record.AdvancedRules)
  Validate-ProfileRules $normal $rows $advanced
  [pscustomobject]@{ShortcutRules=$normal;FunctionRows=$rows;AdvancedRules=$advanced}
}
function Convert-RestoreSettings($data,$current){
  if($data -isnot [pscustomobject] -or $data.Profiles -isnot [array] -or $data.Profiles.Count -lt 1 -or $data.Profiles.Count -gt 20){throw 'Choose a complete LAYR 3.5+ settings backup (1–20 profiles), not a portable profile.'}
  $ids=@{};$names=@{};$bindings=@{};$profiles=@()
  foreach($p in $data.Profiles){
    if($p -isnot [pscustomobject] -or $p.Id -isnot [string] -or $p.Id -notmatch '^[0-9a-fA-F]{32}$' -or $ids.ContainsKey($p.Id)){throw 'Invalid or duplicate profile ID.'}
    if($p.Name -isnot [string] -or [string]::IsNullOrWhiteSpace($p.Name) -or $p.Name.Length -gt 40 -or $p.Name -match '[\r\n\x00-\x1f]' -or $names.ContainsKey($p.Name)){throw 'Invalid or duplicate profile name.'}
    $ids[$p.Id]=$true;$names[$p.Name]=$true
    $device=if($p.DeviceId){if(!(Safe-Id $p.DeviceId)){throw 'Invalid profile device ID.'};[string]$p.DeviceId}else{''}
    $receiver=if($p.ShotReceiver){if(!(Safe-Id $p.ShotReceiver)){throw 'Invalid shortcut device ID.'};[string]$p.ShotReceiver}else{''}
    if($device){if($bindings.ContainsKey($device)){throw 'Duplicate bound device.'};$bindings[$device]=$true}
    $typed=Read-RestoreRules $p
    $profiles+= [pscustomobject]@{Id=$p.Id;Name=$p.Name;DeviceId=$device;ShortcutRules=@($typed.ShortcutRules);FunctionRows=@($typed.FunctionRows);AdvancedRules=@($typed.AdvancedRules);ShortcutsEnabled=$false;FunctionRowsEnabled=$false;AdvancedEnabled=$false;ShotOnlyUSB=(($p.ShotOnlyUSB -is [bool] -and $p.ShotOnlyUSB) -or [bool]$device);ShotReceiver=$receiver}
  }
  if($data.ActiveProfile -isnot [string] -or !$ids.ContainsKey($data.ActiveProfile) -or $data.DefaultProfile -isnot [string] -or !$ids.ContainsKey($data.DefaultProfile)){throw 'Invalid active/default profile reference.'}
  if(@($profiles | Where-Object {$_.Id -eq $data.DefaultProfile -and $_.DeviceId}).Count){throw 'Default profile cannot be bound to a device.'}
  $active=@($profiles | Where-Object {$_.Id -eq $data.ActiveProfile})[0]
  if($active.DeviceId){$active.ShotReceiver=$active.DeviceId}
  # Keep this PC's current hardware selection, login scheduling and safety state.
  $result=[pscustomobject]@{Internal=[string]$current.Internal;External=[string]$current.External;ExternalKind=[string]$current.ExternalKind;Startup=[bool]$current.Startup;Armed=$false;AutoShield=$false;AutoShieldInternal='';AutoShieldExternal='';AutoShieldKind='';AutoProfile=$false;ShotKey=0;Profiles=$profiles;ActiveProfile=$active.Id;DefaultProfile=$data.DefaultProfile;ShortcutsEnabled=$false;FunctionRowsEnabled=$false;AdvancedEnabled=$false;ShortcutRules=@($active.ShortcutRules);FunctionRows=@($active.FunctionRows);AdvancedRules=@($active.AdvancedRules);ShotOnlyUSB=$active.ShotOnlyUSB;ShotReceiver=$active.ShotReceiver;Theme='System';Language='zh-TW';AutoUpdate=$true;CaptureNotices=$true;ConnectionNotices=$true;CaptureFolder='';OnboardingSeen=$true}
  # Destination is machine-specific and must never be redirected by an imported backup.
  if($current.CaptureFolder -is [string]){$result.CaptureFolder=$current.CaptureFolder}
  if($data.Theme -in @('System','Light','Dark')){$result.Theme=[string]$data.Theme}
  if($data.Language -in @('zh-TW','en-US')){$result.Language=[string]$data.Language}
  foreach($key in @('AutoUpdate','CaptureNotices','ConnectionNotices')){if($data.$key -is [bool]){$result.$key=$data.$key}}
  return $result
}
function Backup-BeforeRestore([string]$directory){
  $source=Join-Path $directory 'settings.json'
  if(!(Test-Path -LiteralPath $source)){throw 'Current settings file unavailable.'}
  if((Get-Item -LiteralPath $source -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Current settings is a link.'}
  $folder=Join-Path $directory 'settings-backups'
  if(!(Test-Path -LiteralPath $folder)){[void](New-Item -ItemType Directory -Path $folder)}
  if((Get-Item -LiteralPath $folder -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Backup directory is a link.'}
  $target=Join-Path $folder ('before-restore-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'-'+[Guid]::NewGuid().ToString('N')+'.json')
  [IO.File]::Copy($source,$target,$false)
  if((Get-FileHash -LiteralPath $source).Hash -ne (Get-FileHash -LiteralPath $target).Hash){throw 'Pre-restore backup verification failed.'}
  return $target
}
function Get-KeyTestSummary([uint32]$key,[uint32]$mods,$settings){
  if(!$key){return '點選按鍵欄後，按下想測試的組合鍵。'}
  $matches=@()
  $matches+=('Windows: '+[KeySwitch21.HotkeyWindow]::Describe($key,$mods)+'  (VK '+$key+')')
  if(![KeySwitch21.HotkeyWindow]::AllowedKey($key,$mods)){$matches+='此組合不適合一般全域快捷鍵。'}
  foreach($r in @(Get-ShortcutRules $settings.ShortcutRules)){
    if($r.Key -eq $key -and $r.Modifiers -eq $mods){$matches+=('一般：'+(Action-Name $r.Action)+$(if(!$settings.ShortcutsEnabled){'（已停用）'}))}
  }
  if($mods -eq 0){foreach($r in @(Get-FunctionRows $settings.FunctionRows)){
    if([KeySwitch21.HotkeyWindow]::FunctionActionKey($r) -eq $key){$matches+=('功能列：'+(Action-Name $r.Action)+$(if(!$settings.FunctionRowsEnabled){'（已停用）'}))}
    if(!$r.MediaFirst -and $r.ReturnKey -eq $key){$matches+=('Fn 返回原始 '+[KeySwitch21.HotkeyWindow]::Describe($r.Key,0)+$(if(!$settings.FunctionRowsEnabled){'（已停用）'}))}
  }}
  foreach($r in @(Get-AdvancedRules $settings.AdvancedRules)){
    if($r.Key -eq $key -and $r.Modifiers -eq $mods){$matches+=('進階：'+$r.Gesture+' / '+$r.Action+$(if($r.Scope){' / '+$r.Scope})+$(if(!$settings.AdvancedEnabled){'（已停用）'}))}
  }
  if($matches.Count -eq 1 -or ($matches.Count -eq 2 -and ![KeySwitch21.HotkeyWindow]::AllowedKey($key,$mods))){$matches+='目前設定檔未配置此組合。'}
  return ($matches -join [Environment]::NewLine)
}
function New-CapturePair($source,[string]$mode='Clipboard'){
  if($mode -notin @('Clipboard','Snip')){throw 'Unsupported capture preset.'}
  $rest=@(Get-ShortcutRules $source | Where-Object {!($_.Key -eq 45 -and $_.Modifiers -in @(0,8))})
  $copy=New-Object KeySwitch21.ShortcutRule;$copy.Key=45;$copy.Modifiers=0;$copy.Action=$mode
  $save=New-Object KeySwitch21.ShortcutRule;$save.Key=45;$save.Modifiers=8;$save.Action='Save'
  @($rest)+@($copy,$save)
}
function Apply-CapturePair([string]$mode){
  try{
    $normal=@(Get-ShortcutRules $script:cfg.ShortcutRules)
    $conflicts=@($normal | Where-Object {$_.Key -eq 45 -and (($_.Modifiers -eq 0 -and $_.Action -ne $mode) -or ($_.Modifiers -eq 8 -and $_.Action -ne 'Save'))})
    if($conflicts.Count -gt 0 -and [Windows.Forms.MessageBox]::Show('要替換既有 Ins 或 Win + Ins 規則嗎？其餘規則會保留。','LAYR','YesNo','Question') -ne 'Yes'){return}
    $next=@(New-CapturePair $normal $mode)
    Validate-ProfileRules $next @(Get-FunctionRows $script:cfg.FunctionRows) @(Get-AdvancedRules $script:cfg.AdvancedRules)
    Save-VisualRules $next $true
    if(Test-Path -LiteralPath $fnPause){Remove-Item -LiteralPath $fnPause -Force}
    $studioStatus.Text=if($mode -eq 'Snip'){L 'Ins 開啟剪取工具／Win + Ins 儲存全螢幕；完成後生效。' 'Ins opens Snipping Tool; Win + Ins saves full screen.'}else{L '已設定 Ins 複製／Win + Ins 儲存；完成後生效。' 'Ins copies; Win + Ins saves. Close Studio to apply.'}
  }catch{$studioStatus.Text=$_.Exception.Message}
}
$pairMenu=New-Object Windows.Forms.ContextMenuStrip
$nativePair=$pairMenu.Items.Add((L 'Ins 剪取工具／Win + Ins 直接存檔' 'Ins Snipping Tool / Win + Ins save'))
$directPair=$pairMenu.Items.Add((L 'Ins 全螢幕複製／Win + Ins 直接存檔' 'Ins copy full screen / Win + Ins save'))
$nativePair.Add_Click({Apply-CapturePair 'Snip';Refresh-Quick})
$directPair.Add_Click({Apply-CapturePair 'Clipboard';Refresh-Quick})
$vPair.Add_Click({$pairMenu.Show($vPair,(New-Object Drawing.Point(0,$vPair.Height)))})
$vSave.Add_Click({
  try{
    if(!$vCapture.CapturedKey){throw 'Select or capture a key first.'}
    $r=New-Object KeySwitch21.ShortcutRule;$r.Key=$vCapture.CapturedKey;$r.Modifiers=$vCapture.CapturedModifiers;$r.Action=$script:shortcutActions[[string]$vActions.SelectedItem]
    $old=@(Get-ShortcutRules $script:cfg.ShortcutRules | Where-Object {$_.Key -eq $r.Key -and $_.Modifiers -eq $r.Modifiers})
    if($old.Count -gt 0 -and $old[0].Action -ne $r.Action -and [Windows.Forms.MessageBox]::Show((L '此組合已配對其他功能，確定替換？' 'This combination already has an action. Replace it?'),'LAYR','YesNo','Question') -ne 'Yes'){return}
    $next=@(Get-ShortcutRules $script:cfg.ShortcutRules | Where-Object {!($_.Key -eq $r.Key -and $_.Modifiers -eq $r.Modifiers)});$next+=$r
    Validate-ProfileRules $next @(Get-FunctionRows $script:cfg.FunctionRows) @(Get-AdvancedRules $script:cfg.AdvancedRules)
    Save-VisualRules $next $vEnabled.Checked
    if($vEnabled.Checked -and (Test-Path -LiteralPath $fnPause)){Remove-Item -LiteralPath $fnPause -Force}
    $studioStatus.Text=(L '已儲存，關閉工作室後生效。' 'Saved. Applies when Studio closes.')
  }catch{$studioStatus.Text=$_.Exception.Message}
})
$vList.Add_SelectedIndexChanged({
  $r=Get-SelectedVisualRule;$vRemove.Enabled=[bool]$r;$vDuplicate.Enabled=[bool]$r
  if(!$r){return}
  $vCapture.SetCapture($r.Key,$r.Modifiers);$vActions.SelectedItem=Action-Name $r.Action
})
$vRemove.Add_Click({try{Remove-VisualRule}catch{$studioStatus.Text=$_.Exception.Message}})
$vDuplicate.Add_Click({Copy-VisualDraft})
$vUndo.Add_Click({try{Undo-VisualRules}catch{$studioStatus.Text=$_.Exception.Message}})
$vEnabled.Add_Click({
  try{if($vEnabled.Checked -and (Test-Path -LiteralPath $fnPause)){Remove-Item -LiteralPath $fnPause -Force};$script:cfg.ShortcutsEnabled=$vEnabled.Checked;Save-Config}catch{$studioStatus.Text=$_.Exception.Message}
})
$vFn.Add_Click({
  # Keep Studio's editing boundary across the nested modal.
  try{Open-QuickEditor 'Fn' $null}finally{$script:shortcutEditing=$true;if($script:shotHelper){$script:shotHelper.Stop()};Refresh-Visual}
})
# Profiles
$null=Studio-Label $profileTab (L '鍵盤設定檔' 'Keyboard profiles') 18 18 790 34
$pList=Studio-List $profileTab 18 62 808 153
$pDevice=Studio-Combo $profileTab 18 226 576 @()
$pDevice.DisplayMember='Display';$pDevice.DropDownWidth=1000
$pScan=Studio-Button $profileTab (L '掃描已連線鍵盤' 'Scan connected keyboards') 606 225 220 32
$pDeviceStatus=Studio-Label $profileTab (L '選擇已連線 USB／藍牙裝置，再綁定至設定檔。' 'Select a connected USB/Bluetooth device to bind.') 18 263 808 24
$null=Studio-Label $profileTab (L '新設定檔名稱' 'New profile name') 18 290 800 23
$pName=Studio-Text $profileTab 18 318 405 30
Name-Control $pList '鍵盤設定檔列表' 'Keyboard profile list'
Name-Control $pDevice '要綁定的外接鍵盤' 'External keyboard to bind'
Name-Control $pName '新設定檔名稱' 'New profile name'
$pNew=Studio-Button $profileTab (L '新增空白' 'New blank') 435 316 185 34
$pClone=Studio-Button $profileTab (L '複製目前' 'Clone active') 632 316 194 34
$pUse=Studio-Button $profileTab (L '切換選取' 'Activate') 18 364 185 34
$pBind=Studio-Button $profileTab (L '綁定選取的鍵盤' 'Bind selected device') 215 364 239 34
$pUnbind=Studio-Button $profileTab (L '解除綁定' 'Unbind') 466 364 168 34
$pDelete=Studio-Button $profileTab (L '刪除設定檔' 'Delete profile') 646 364 180 34
$pImport=Studio-Button $profileTab (L '匯入 JSON' 'Import JSON') 18 411 185 34
$pExport=Studio-Button $profileTab (L '匯出目前 JSON' 'Export active JSON') 215 411 239 34
$pTemplate=Studio-Button $profileTab (L '從範本建立…' 'Create from template…') 466 411 360 34
$pAuto=Studio-Check $profileTab (L '依鍵盤自動切換（無匹配回 Default，多把匹配時暫停）' 'Auto-switch: one match; fallback Default; multiple matches pause') 18 461 808
$null=Studio-Label $profileTab (L '設定檔只變更全域快捷鍵，不區分哪把鍵盤的按鍵；不會啟用 HP 屏蔽。多把已綁定鍵盤同時連線時暫停，自行切換可退出自動模式。' 'Profiles change global shortcuts, not per-device input; never arm HP blocking. Multiple matches pause; manual selection exits auto mode.') 18 501 808 48
# Resolve all relevant endpoints by exact instance ID, never by friendly name.
function Resolve-ProfileRoute($profiles,$devices,[string]$defaultId,[bool]$bluetoothFresh){
  $bound=@($profiles | Where-Object {$_.DeviceId})
  if(@($profiles | Where-Object {$_.Id -eq $defaultId -and !$_.DeviceId}).Count -ne 1){return [pscustomobject]@{State='Unknown';Id='';Bluetooth=$false}}
  $matches=@()
  foreach($p in $bound){
    if(!(Safe-Id $p.DeviceId)){return [pscustomobject]@{State='Unknown';Id='';Bluetooth=$false}}
    $exact=@($devices | Where-Object {$_.InstanceId -eq $p.DeviceId -and $_.Kind -in @('USB','Bluetooth')})
    if($exact.Count -gt 1){return [pscustomobject]@{State='Ambiguous';Id='';Bluetooth=$false}}
    if($exact.Count -eq 1){
      if($exact[0].Kind -eq 'Bluetooth' -and !$bluetoothFresh){return [pscustomobject]@{State='Unknown';Id='';Bluetooth=$true}}
      if($exact[0].Connected){$matches+= [pscustomobject]@{Id=$p.Id;Bluetooth=($exact[0].Kind -eq 'Bluetooth')}}
    }
  }
  if($matches.Count -gt 1){return [pscustomobject]@{State='Ambiguous';Id='';Bluetooth=$false}}
  if($matches.Count -eq 1){return [pscustomobject]@{State='Bound';Id=$matches[0].Id;Bluetooth=$matches[0].Bluetooth}}
  return [pscustomobject]@{State='Default';Id=$defaultId;Bluetooth=$false}
}
function Test-ProfileGate{
  if(!$script:cfg.AutoProfile){return $true}
  $age=Observation-AgeMs $script:profileProofAt ([Diagnostics.Stopwatch]::GetTimestamp())
  $wasConfirmed=$script:profileGate
  if(!$script:profileGate -or $script:profileConfirmedId -ne $script:cfg.ActiveProfile -or $age -lt 0 -or $age -gt 3000 -or ($script:profileBluetooth -and ![KeySwitch22.DeviceProbe]::BluetoothStatusFresh())){
    $script:profileGate=$false
    if($wasConfirmed){$script:profileCandidate='';$script:profileCandidateAt=0L}
    return $false
  }
  return $true
}
function Invalidate-ProfileRoute{
  $script:profileRevision++;$script:profileGate=$false;$script:profileCandidate='';$script:profileProofAt=0L;$script:profileCandidateAt=0L
  $script:profileLast=0L
}
function Refresh-Profiles{
  $pList.Items.Clear()
  foreach($p in @($script:cfg.Profiles)){
    $mark=if($p.Id -eq $script:cfg.ActiveProfile){'● '}else{'○ '}
    $bound=if($p.DeviceId){
      $live=@($pDevice.Items | Where-Object {$_.Id -eq $p.DeviceId})
      if($live.Count -eq 1){'  ·  '+$live[0].Display}else{'  ·  '+(L '已綁定（尚未確認連線）' 'Bound (not verified connected)')}
    }else{''}
    [void]$pList.Items.Add($mark+$p.Name+$bound)
    if($p.Id -eq $script:cfg.ActiveProfile){$pList.SelectedIndex=$pList.Items.Count-1}
  }
  $pAuto.Checked=[bool]$script:cfg.AutoProfile
}
function Selected-Profile{if($pList.SelectedIndex -lt 0){throw 'Select a profile.'};@($script:cfg.Profiles)[$pList.SelectedIndex]}
function New-TemplateProfile([string]$name,[string]$template){
  Validate-ProfileName $name
  $data=switch($template){
    'Capture' {@(@{Key=45;Modifiers=0;Action='Clipboard'},@{Key=45;Modifiers=8;Action='Save'});break}
    'Snip' {@(@{Key=45;Modifiers=0;Action='Snip'},@{Key=45;Modifiers=8;Action='Save'});break}
    'Media' {@(@{Key=118;Modifiers=3;Action='VolumeDown'},@{Key=119;Modifiers=3;Action='VolumeUp'},@{Key=120;Modifiers=3;Action='Mute'},@{Key=121;Modifiers=3;Action='PlayPause'});break}
    'Work' {@(@{Key=116;Modifiers=3;Action='Calculator'},@{Key=117;Modifiers=3;Action='Explorer'},@{Key=118;Modifiers=3;Action='Settings'});break}
    default {throw 'Unknown template.'}
  }
  $p=New-Profile $name $false
  $p.ShortcutRules=@(Get-ShortcutRules $data)
  Validate-ProfileRules $p.ShortcutRules @() @()
  return $p
}
function Add-TemplateProfile([string]$template,[string]$suggested){
  $name=$pName.Text.Trim()
  if(!$name){
    $name=$suggested;$n=2
    while(@($script:cfg.Profiles | Where-Object {$_.Name -eq $name}).Count){$name=$suggested+' '+$n;$n++}
  }
  $p=New-TemplateProfile $name $template
  $before=@($script:cfg.Profiles)
  try{$script:cfg.Profiles=@($before)+@($p);Save-Config}
  catch{$script:cfg.Profiles=$before;throw}
  Refresh-Profiles
  for($i=0;$i -lt $script:cfg.Profiles.Count;$i++){if($script:cfg.Profiles[$i].Id -eq $p.Id){$pList.SelectedIndex=$i;break}}
  $pName.Clear()
  $studioStatus.Text=(L '已建立停用的範本設定檔；檢查後切換並手動啟用。' 'Template created disabled; review, activate profile, then enable manually.')
}
$templateMenu=New-Object Windows.Forms.ContextMenuStrip
foreach($spec in @(
  [pscustomobject]@{Id='Capture';Name=(L '全螢幕截圖' 'Full-screen capture');Label=(L '全螢幕截圖：Ins / Win+Ins' 'Full-screen capture: Ins / Win+Ins')},
  [pscustomobject]@{Id='Snip';Name=(L '原生剪取' 'Snipping Tool');Label=(L '原生剪取：Ins / Win+Ins' 'Snipping Tool: Ins / Win+Ins')},
  [pscustomobject]@{Id='Media';Name=(L '媒體控制' 'Media control');Label=(L '媒體控制：Ctrl+Alt+F7–F10' 'Media control: Ctrl+Alt+F7–F10')},
  [pscustomobject]@{Id='Work';Name=(L '日常工作' 'Everyday work');Label=(L '日常工作：Ctrl+Alt+F5–F7' 'Everyday work: Ctrl+Alt+F5–F7')}
)){
  $item=$templateMenu.Items.Add($spec.Label);$item.Tag=$spec
  $item.Add_Click({param($sender,$e) try{Add-TemplateProfile $sender.Tag.Id $sender.Tag.Name}catch{$studioStatus.Text=$_.Exception.Message}})
}
$pTemplate.Add_Click({$templateMenu.Show($pTemplate,(New-Object Drawing.Point(0,$pTemplate.Height)))})
function Add-NewProfile([bool]$clone){
  try{$name=$pName.Text.Trim();Validate-ProfileName $name;Store-ActiveProfile;$p=New-Profile $name $clone;$script:cfg.Profiles=@($script:cfg.Profiles)+@($p);$script:cfg.AutoProfile=$false;Switch-Profile $p.Id;Refresh-Studio;$pName.Clear()}catch{$studioStatus.Text=$_.Exception.Message}
}
$pNew.Add_Click({Add-NewProfile $false});$pClone.Add_Click({Add-NewProfile $true})
$pUse.Add_Click({try{$p=Selected-Profile;$script:cfg.AutoProfile=$false;Switch-Profile $p.Id;Save-Config;Refresh-Studio}catch{$studioStatus.Text=$_.Exception.Message}})
$pBind.Add_Click({
  try{
    $p=Selected-Profile
    if($p.Id -eq $script:cfg.DefaultProfile){throw 'Default is the unbound fallback. Create another profile first.'}
    $choice=$pDevice.SelectedItem
    if(!$choice -or $choice.Kind -notin @('USB','Bluetooth') -or !(Safe-Id $choice.Id) -or ((Get-Date)-$script:profileDeviceChecked).TotalSeconds -gt 15 -or ((Get-Date)-$script:profileDeviceChecked).TotalSeconds -lt 0){throw '請重新掃描並選擇已連線的 USB／藍牙鍵盤。'}
    if($choice.Kind -eq 'Bluetooth' -and ![KeySwitch22.DeviceProbe]::BluetoothConnected($choice.ContainerId)){throw '藍牙連線已無法確認，請重新掃描。'}
    $id=$choice.Id
    if(@($script:cfg.Profiles | Where-Object {$_.Id -ne $p.Id -and $_.DeviceId -eq $id}).Count){throw 'This device is already assigned.'}
    $p.DeviceId=$id;$p.ShotReceiver=$id;$p.ShotOnlyUSB=$true
    if($p.Id -eq $script:cfg.ActiveProfile){$script:cfg.ShotReceiver=$id;$script:cfg.ShotOnlyUSB=$true}
    Invalidate-ProfileRoute;Save-Config;Refresh-Profiles
  }catch{$studioStatus.Text=$_.Exception.Message}
})
$pUnbind.Add_Click({
  try{Invalidate-ProfileRoute;$p=Selected-Profile;$p.DeviceId='';$p.ShotReceiver='';$p.ShotOnlyUSB=$false;if($p.Id -eq $script:cfg.ActiveProfile){$script:cfg.ShotReceiver='';$script:cfg.ShotOnlyUSB=$false};Save-Config;Refresh-Profiles}catch{$studioStatus.Text=$_.Exception.Message}
})
$pDelete.Add_Click({
  try{
    $p=Selected-Profile;if($p.Id -eq $script:cfg.DefaultProfile){throw 'Default profile cannot be deleted.'}
    if([Windows.Forms.MessageBox]::Show((L '刪除此設定檔？' 'Delete this profile?'),'LAYR','YesNo','Question') -ne 'Yes'){return}
    if($p.Id -eq $script:cfg.ActiveProfile){Switch-Profile $script:cfg.DefaultProfile}
    $script:cfg.Profiles=@($script:cfg.Profiles | Where-Object {$_.Id -ne $p.Id});Invalidate-ProfileRoute;Save-Config;Refresh-Studio
  }catch{$studioStatus.Text=$_.Exception.Message}
})
$pAuto.Add_Click({
  Invalidate-ProfileRoute
  try{if($pAuto.Checked -and @($script:cfg.Profiles | Where-Object {$_.DeviceId}).Count -eq 0){$pAuto.Checked=$false;throw 'Bind at least one non-default profile first.'};if($pAuto.Checked -and (Test-Path -LiteralPath $fnPause)){Remove-Item -LiteralPath $fnPause -Force};$script:cfg.AutoProfile=$pAuto.Checked;Save-Config}catch{$studioStatus.Text=$_.Exception.Message}
})
$script:profileDeviceTask=$null;$script:profileDeviceStarted=[DateTime]::MinValue;$script:profileDeviceChecked=[DateTime]::MinValue
$pDeviceTimer=New-Object Windows.Forms.Timer;$pDeviceTimer.Interval=200
$pScan.Add_Click({
  if(!$script:probeReady -or $script:profileDeviceTask){return}
  $pDevice.Items.Clear();$pDeviceStatus.Text='正在掃描已連線鍵盤…';$pScan.Enabled=$false
  $script:profileDeviceStarted=Get-Date;$script:profileDeviceRevision=$script:profileRevision
  try{$script:profileDeviceTask=[KeySwitch22.DeviceProbe]::SnapshotAsync()}catch{$pScan.Enabled=$true;$pDeviceStatus.Text=$_.Exception.Message}
})
$pDeviceTimer.Add_Tick({
  if(!$script:profileDeviceTask){return}
  $age=((Get-Date)-$script:profileDeviceStarted).TotalMilliseconds
  if(!$script:profileDeviceTask.IsCompleted){
    if($age -gt 3000){$pDeviceStatus.Text='掃描逾時；等待背景掃描結束後可重試。'}
    return
  }
  $task=$script:profileDeviceTask;$script:profileDeviceTask=$null;$pScan.Enabled=$true
  try{
    $pDevice.Items.Clear()
    if($age -lt 0 -or $age -gt 3000 -or $script:profileDeviceRevision -ne $script:profileRevision){throw '掃描過期或裝置已變更，請重試。'}
    foreach($d in @($task.Result | Where-Object {$_.Kind -in @('USB','Bluetooth') -and $_.Connected -and (Safe-Id $_.InstanceId)})){
      [void]$pDevice.Items.Add([pscustomobject]@{Id=$d.InstanceId;Kind=$d.Kind;ContainerId=$d.ContainerId;Display=("[$($d.Kind)] $($d.FriendlyName) · $($d.InstanceId)")})
    }
    $script:profileDeviceChecked=Get-Date
    if($pDevice.Items.Count -eq 1){$pDevice.SelectedIndex=0}
    $pDeviceStatus.Text="已找到 $($pDevice.Items.Count) 個鍵盤介面；選擇後綁定。"
    Refresh-Profiles
  }catch{$pDeviceStatus.Text=$_.Exception.Message}
})
$pDeviceTimer.Start()
$pExport.Add_Click({
  $dlg=New-Object Windows.Forms.SaveFileDialog;$dlg.Filter='JSON (*.json)|*.json';$dlg.FileName='LAYR-profile.json'
  try{
    if($dlg.ShowDialog($studio) -eq 'OK'){
      Store-ActiveProfile;$p=Find-Profile $script:cfg.ActiveProfile
      # Exclude attached device identities, enable flags and local paths/quick text from portable files by default.
      $portable=@($p.AdvancedRules | Where-Object {$_.Action -notin @('Launch','LaunchApp','Text')})
      $out=[pscustomobject]@{Schema='KeyRelay.Profile.1';Name=$p.Name;ShortcutRules=@($p.ShortcutRules);FunctionRows=@($p.FunctionRows | Where-Object {$_.Action -ne 'LaunchApp'});AdvancedRules=$portable}
      $out | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $dlg.FileName -Encoding UTF8
      $studioStatus.Text=(L '已匯出（排除啟動路徑與快捷文字）。' 'Exported (launch paths and quick text excluded).')
    }
  }catch{$studioStatus.Text=$_.Exception.Message}finally{$dlg.Dispose()}
})
$pImport.Add_Click({
  $dlg=New-Object Windows.Forms.OpenFileDialog;$dlg.Filter='JSON (*.json)|*.json'
  try{
    if($dlg.ShowDialog($studio) -ne 'OK'){return}
    if((Get-Item -LiteralPath $dlg.FileName).Length -gt 262144){throw 'Profile file too large.'}
    $data=Get-Content -LiteralPath $dlg.FileName -Raw -Encoding UTF8 | ConvertFrom-Json
    if($data.Schema -ne 'KeyRelay.Profile.1'){throw 'Unsupported profile schema.'}
    $name=([string]$data.Name).Trim();if(@($script:cfg.Profiles | Where-Object {$_.Name -eq $name}).Count){$name=($name.Substring(0,[Math]::Min(25,$name.Length))+' imported '+(Get-Date -Format 'HHmmss'))}
    Validate-ProfileName $name
    $normal=@(Get-ShortcutRules $data.ShortcutRules);$fnrows=@(Get-FunctionRows @($data.FunctionRows | Where-Object {$_.Action -ne 'LaunchApp'}))
    $adv=@(Get-AdvancedRules @($data.AdvancedRules | Where-Object {$_.Action -notin @('Launch','LaunchApp','Text')}))
    Validate-ProfileRules $normal $fnrows $adv
    $p=New-Profile $name $false;$p.ShortcutRules=$normal;$p.FunctionRows=$fnrows;$p.AdvancedRules=$adv
    $script:cfg.Profiles=@($script:cfg.Profiles)+@($p);Save-Config;Refresh-Profiles;$studioStatus.Text=(L '匯入完成；所有規則停用，請檢查後手動啟用。' 'Imported disabled. Review before enabling.')
  }catch{$studioStatus.Text=$_.Exception.Message}finally{$dlg.Dispose()}
})
# Advanced hotkeys editor
$null=Studio-Label $advancedTab (L '雙擊、長按及依應用程式啟用的快捷鍵' 'Double press, long press and application-scoped shortcuts') 18 12 808 32
$null=Studio-Label $advancedTab (L '搜尋規則' 'Find rules') 18 54 98 25
$aSearch=Studio-Text $advancedTab 120 50 540 30
$aCount=Studio-Label $advancedTab '' 674 54 152 25
$aList=Studio-List $advancedTab 18 86 808 96
Name-Control $aSearch '搜尋進階快捷鍵' 'Search advanced shortcuts'
$null=Studio-Label $advancedTab (L '按鍵／組合鍵' 'Key / chord') 18 193 250 22
$null=Studio-Label $advancedTab (L '觸發方式' 'Trigger') 292 193 165 22
$null=Studio-Label $advancedTab (L '動作' 'Action') 478 193 348 22
$aCapture=Studio-Capture $advancedTab 18 217 260
$aGesture=Studio-Combo $advancedTab 292 217 172 @('Press','Double','Hold')
$script:advActions=[ordered]@{}
foreach($name in $script:shortcutActions.Keys){$script:advActions[$name]=$script:shortcutActions[$name]}
$script:advActions[(L '啟動已安裝的應用程式' 'Launch installed app')]='LaunchApp'
$script:advActions[(L '啟動應用程式（選擇 EXE）' 'Launch app (EXE)')]='Launch'
$script:advActions[(L '輸入快捷文字' 'Insert text')]='Text'
$script:advActions[(L '執行動作序列' 'Action sequence')]='Macro'
$aAction=Studio-Combo $advancedTab 478 217 348 @($script:advActions.Keys)
$null=Studio-Label $advancedTab (L '限定前景應用程式（例如 notepad.exe；留白為全域）' 'Foreground app (e.g. notepad.exe; blank = global)') 18 260 808 23
$aScope=Studio-Text $advancedTab 18 285 808 30
$null=Studio-Label $advancedTab (L '動作參數：點「選擇應用程式」，或設定 EXE／文字／巨集（最多 5 步）' 'Payload: pick an app, or set an EXE / text / macro (max 5 steps)') 18 325 808 25
$aPayload=Studio-Text $advancedTab 18 351 650 75 $true
$aPick=Studio-Button $advancedTab (L '選擇應用程式' 'Choose app') 680 351 146 25
$aBrowse=Studio-Button $advancedTab (L '選擇 EXE' 'Browse EXE') 680 377 146 25
$aMacro=Studio-Button $advancedTab (L '巨集範例' 'Macro sample') 680 403 146 25
$null=Studio-Label $advancedTab (L 'Double：420ms 內按兩次；Hold：650ms。未達條件時快捷鍵仍被保留，不傳出原按鍵。' 'Double: 420ms; Hold: 650ms. A reserved advanced shortcut does not pass through if the gesture fails.') 18 432 808 38
$aAdd=Studio-Button $advancedTab (L '新增規則' 'Add rule') 18 472 150 32
$aEdit=Studio-Button $advancedTab (L '更新選取' 'Update selected') 176 472 150 32
$aDel=Studio-Button $advancedTab (L '移除選取' 'Remove selected') 334 472 150 32
$aDuplicate=Studio-Button $advancedTab (L '複製草稿' 'Copy draft') 492 472 158 32
$aUndo=Studio-Button $advancedTab (L '復原草稿' 'Undo draft') 658 472 168 32
$aEnabled=Studio-Check $advancedTab (L '啟用進階快捷鍵' 'Enable advanced shortcuts') 18 515 300
$aApply=Studio-Button $advancedTab (L '儲存並套用' 'Save and apply') 646 510 180 34
Name-Control $aList '進階快捷鍵列表' 'Advanced shortcut list'
Name-Control $aCapture '進階組合鍵辨識，Tab 離開' 'Advanced shortcut capture; Tab to leave'
Name-Control $aGesture '進階觸發方式' 'Gesture'
Name-Control $aAction '進階動作' 'Advanced action'
Name-Control $aScope '限定前景應用程式' 'Foreground application scope'
Name-Control $aPayload '進階動作參數' 'Action parameters' 
Style-Button $aApply $true
$script:editAdv=@();$script:visibleAdvancedIndexes=@();$script:advancedUndo=$null
function Advanced-Name($id){foreach($name in $script:advActions.Keys){if($script:advActions[$name] -eq $id){return $name}};return $id}
function Render-Advanced{
  $aList.Items.Clear();$script:visibleAdvancedIndexes=@()
  for($i=0;$i -lt $script:editAdv.Count;$i++){
    $r=$script:editAdv[$i]
    $scope=if($r.Scope){$r.Scope}else{'Global'}
    $label=('{0} · {1} → {2}  [{3}]' -f [KeySwitch21.HotkeyWindow]::Describe($r.Key,$r.Modifiers),$r.Gesture,(Advanced-Name $r.Action),$scope)
    # Do not include private payloads (quick text, paths or macros) in the search.
    if(Test-RuleSearch ($label+' '+$r.Action) $aSearch.Text){[void]$aList.Items.Add($label);$script:visibleAdvancedIndexes+=$i}
  }
  $aCount.Text=('{0} / {1}' -f $aList.Items.Count,$script:editAdv.Count)
  $aEdit.Enabled=$false;$aDel.Enabled=$false;$aDuplicate.Enabled=$false;$aUndo.Enabled=($null -ne $script:advancedUndo)
}
function Get-SelectedAdvancedIndex{
  $idx=$aList.SelectedIndex
  if($idx -lt 0 -or $idx -ge $script:visibleAdvancedIndexes.Count){return -1}
  return [int]$script:visibleAdvancedIndexes[$idx]
}
function Set-AdvancedDraft($next){
  $script:advancedUndo=[pscustomobject]@{Profile=$script:cfg.ActiveProfile;Before=@(Get-AdvancedRules $script:editAdv)}
  $script:editAdv=@(Get-AdvancedRules $next);Render-Advanced
}
function Undo-AdvancedDraft{
  if($null -eq $script:advancedUndo -or $script:advancedUndo.Profile -ne $script:cfg.ActiveProfile){return}
  $script:editAdv=@(Get-AdvancedRules $script:advancedUndo.Before);$script:advancedUndo=$null;Render-Advanced
  $studioStatus.Text=(L '草稿已復原；尚未儲存。' 'Draft restored; not saved.')
}
function Copy-AdvancedDraft{
  $idx=Get-SelectedAdvancedIndex;if($idx -lt 0){return}
  $r=$script:editAdv[$idx];$aList.ClearSelected();$aCapture.SetCapture(0,0);$aGesture.SelectedItem=$r.Gesture;$aAction.SelectedItem=Advanced-Name $r.Action;$aScope.Text=$r.Scope;$aPayload.Text=$r.Payload
  [void]$aCapture.Focus();$studioStatus.Text=(L '草稿已帶入；指定新按鍵、按新增規則，再儲存套用。' 'Draft copied. Choose a new key, add, then save.')
}
function Remove-AdvancedDraft{
  $idx=Get-SelectedAdvancedIndex;if($idx -lt 0){return}
  Set-AdvancedDraft @(for($i=0;$i -lt $script:editAdv.Count;$i++){if($i -ne $idx){$script:editAdv[$i]}})
}
$aSearch.Add_TextChanged({Render-Advanced})
function Load-Advanced{
  $script:advancedUndo=$null;$script:editAdv=@(Get-AdvancedRules $script:cfg.AdvancedRules);Render-Advanced;$aEnabled.Checked=[bool]$script:cfg.AdvancedEnabled
  $aCapture.SetCapture(0,0);$aScope.Clear();$aPayload.Clear()
}
function Edit-Advanced([bool]$replace){
  try{
    if(!$aCapture.CapturedKey){throw 'Capture a shortcut first.'}
    $r=New-Object KeySwitch21.AdvancedRule
    $r.Key=$aCapture.CapturedKey;$r.Modifiers=$aCapture.CapturedModifiers;$r.Gesture=[string]$aGesture.SelectedItem;$r.Action=$script:advActions[[string]$aAction.SelectedItem];$r.Scope=$aScope.Text.Trim()
    $r.Payload=if($r.Action -in @('Launch','LaunchApp','Macro')){$aPayload.Text.Trim()}elseif($r.Action -eq 'Text'){$aPayload.Text}else{''}
    $next=@(Get-AdvancedRules $script:editAdv)
    if($replace){$idx=Get-SelectedAdvancedIndex;if($idx -lt 0){throw 'Select a rule to update.'};$next[$idx]=$r}else{$next+=$r}
    Validate-ProfileRules @(Get-ShortcutRules $script:cfg.ShortcutRules) @(Get-FunctionRows $script:cfg.FunctionRows) $next
    if($r.Action -eq 'Launch' -and !(Test-Path -LiteralPath $r.Payload -PathType Leaf)){throw 'Application file does not exist.'}
    Set-AdvancedDraft $next;$studioStatus.Text=(L '規則已加入；請按儲存並套用。' 'Rule edited. Save to apply.')
  }catch{$studioStatus.Text=$_.Exception.Message}
}
$aAdd.Add_Click({Edit-Advanced $false});$aEdit.Add_Click({Edit-Advanced $true})
$aDel.Add_Click({Remove-AdvancedDraft})
$aDuplicate.Add_Click({Copy-AdvancedDraft})
$aUndo.Add_Click({Undo-AdvancedDraft})
$aList.Add_SelectedIndexChanged({
  $idx=Get-SelectedAdvancedIndex;$aEdit.Enabled=($idx -ge 0);$aDel.Enabled=($idx -ge 0);$aDuplicate.Enabled=($idx -ge 0)
  if($idx -ge 0){$r=$script:editAdv[$idx];$aCapture.SetCapture($r.Key,$r.Modifiers);$aGesture.SelectedItem=$r.Gesture;$aAction.SelectedItem=Advanced-Name $r.Action;$aScope.Text=$r.Scope;$aPayload.Text=$r.Payload}
})
$script:appScanTask=$null
function Open-InstalledAppPicker($owner=$studio){
  $dlg=New-Object Windows.Forms.Form
  $dlg.Text=(L 'LAYR｜選擇已安裝的應用程式' 'LAYR | Choose installed app')
  $dlg.ClientSize=New-Object Drawing.Size(540,440);$dlg.StartPosition='CenterParent'
  $dlg.Font=$f.Font;$dlg.BackColor=$baseColor;$dlg.ForeColor=$ink;$dlg.AutoScaleMode='Dpi';$dlg.MinimizeBox=$false
  Enable-WindowFit $dlg
  $null=Studio-Label $dlg (L '搜尋名稱，例如 Spotify、Chrome、Discord' 'Search by name, e.g. Spotify, Chrome, Discord') 18 14 504 26
  $find=Studio-Text $dlg 18 43 504 30
  $list=Studio-List $dlg 18 85 504 285
  $info=Studio-Label $dlg (L '正在讀取 Windows 應用程式清單…' 'Loading Windows apps…') 18 373 504 23
  $ok=Studio-Button $dlg (L '選擇' 'Choose') 18 400 118 30
  $cancel=Studio-Button $dlg (L '取消' 'Cancel') 404 400 118 30
  $ok.Enabled=$false;$ok.DialogResult='OK';$cancel.DialogResult='Cancel';$dlg.AcceptButton=$ok;$dlg.CancelButton=$cancel
  Name-Control $find '搜尋應用程式' 'Search installed apps'
  Name-Control $list '已安裝的應用程式' 'Installed applications'
  $model=[pscustomobject]@{Apps=@();Started=[DateTime]::UtcNow}
  $refresh={
    $list.BeginUpdate()
    try{
      $list.Items.Clear()
      foreach($app in [KeySwitch21.HotkeyWindow]::FilterInstalledApps([KeySwitch21.InstalledAppInfo[]]$model.Apps,$find.Text)){[void]$list.Items.Add($app)}
      $ok.Enabled=$false
      $info.Text=("{0} / {1}" -f $list.Items.Count,$model.Apps.Count)
    }finally{$list.EndUpdate()}
  }.GetNewClosure()
  $find.Add_TextChanged($refresh)
  $list.Add_SelectedIndexChanged({$ok.Enabled=($null -ne $list.SelectedItem)}.GetNewClosure())
  $list.Add_DoubleClick({if($list.SelectedItem){$dlg.DialogResult='OK';$dlg.Close()}}.GetNewClosure())
  $clock=New-Object Windows.Forms.Timer;$clock.Interval=120
  try{
    # Reuse unfinished scans after cancellation; no unbounded background retries.
    if(!$script:appScanTask -or $script:appScanTask.IsCompleted){$script:appScanTask=[KeySwitch21.HotkeyWindow]::ScanInstalledAppsAsync()}
    $task=$script:appScanTask
    $clock.Add_Tick({
      if($task.IsCompleted){
        $clock.Stop()
        try{$model.Apps=@($task.GetAwaiter().GetResult());& $refresh}
        catch{$info.Text='Windows app list unavailable / 無法讀取應用程式清單';$ok.Enabled=$false}
      }elseif(([DateTime]::UtcNow-$model.Started).TotalSeconds -ge 12){
        $clock.Stop();$info.Text='讀取逾時，可取消並使用 EXE / Scan timed out';$ok.Enabled=$false
      }
    }.GetNewClosure())
    $clock.Start()
    if($dlg.ShowDialog($owner) -eq 'OK' -and $list.SelectedItem){return $list.SelectedItem}
  }finally{$clock.Stop();$clock.Dispose();$dlg.Dispose()}
}
$aAction.Add_SelectedIndexChanged({
  $installed=($script:advActions[[string]$aAction.SelectedItem] -eq 'LaunchApp')
  $aPayload.ReadOnly=$installed
  if($installed){$aPayload.Clear();$studioStatus.Text=(L '請點「選擇應用程式」從 Windows 清單挑選。' 'Click Choose app to select from the Windows list.')}
})
$aPick.Add_Click({
  try{
    $app=Open-InstalledAppPicker
    if($app){$aAction.SelectedItem=Advanced-Name 'LaunchApp';$aPayload.Text=$app.Id;$studioStatus.Text=((L '已選取：' 'Selected: ')+$app.Name+(L '；新增規則後再儲存並套用。' '; add the rule and save.'))}
  }catch{$studioStatus.Text=$_.Exception.Message}
})
$aBrowse.Add_Click({
  $dlg=New-Object Windows.Forms.OpenFileDialog;$dlg.Filter='Windows application (*.exe)|*.exe'
  try{if($dlg.ShowDialog($studio) -eq 'OK'){$aPayload.Text=$dlg.FileName;$aAction.SelectedItem=Advanced-Name 'Launch'}}finally{$dlg.Dispose()}
})
$aMacro.Add_Click({$aAction.SelectedItem=Advanced-Name 'Macro';$aPayload.Text='VolumeDown;Save';$studioStatus.Text='Built-in codes: Clipboard, Save, VolumeUp, VolumeDown, Mute, PlayPause, Previous, Next, Calculator, Explorer, BrightnessUp, BrightnessDown'})
$aApply.Add_Click({
  try{
    Validate-ProfileRules @(Get-ShortcutRules $script:cfg.ShortcutRules) @(Get-FunctionRows $script:cfg.FunctionRows) $script:editAdv
    if($aEnabled.Checked -and @($script:editAdv | Where-Object {$_.Action -in @('Launch','LaunchApp','Text','Macro')}).Count -gt 0){
      if([Windows.Forms.MessageBox]::Show((L '進階動作可能啟動程式、輸入文字或截圖。請確認所有規則皆由你設定；快捷文字以本機明文儲存，請勿存放密碼。' 'Advanced actions may launch apps, type text or capture screens. Review every rule. Text is stored locally in plain text; do not store passwords.'),'LAYR','YesNo','Warning') -ne 'Yes'){return}
    }
    if($aEnabled.Checked -and (Test-Path -LiteralPath $fnPause)){Remove-Item -LiteralPath $fnPause -Force}
    $script:cfg.AdvancedRules=@($script:editAdv);$script:cfg.AdvancedEnabled=$aEnabled.Checked;Save-Config;$script:advancedUndo=$null;$aUndo.Enabled=$false
    $studioStatus.Text=(L '已儲存，關閉工作室後生效。' 'Saved. Applies when Studio closes.')
  }catch{$studioStatus.Text=$_.Exception.Message}
})
# Everyday setup: one editor, one save, no manual VK codes or redundant enable button.
$quickHeading=Studio-Label $quickTab (L '讓鍵盤照你的方式運作' 'Make your keyboard work your way') 18 16 808 36
$quickHeading.Font=New-Object Drawing.Font('Microsoft JhengHei UI',16,[Drawing.FontStyle]::Bold)
$null=Studio-Label $quickTab (L '選擇想做的事，設定一次即可。' 'Choose what you want to do. Set it up once.') 18 57 808 27
$qAdd=Studio-Button $quickTab (L '＋ 新增快捷鍵' '+ Add shortcut') 18 94 258 52
$qFn=Studio-Button $quickTab (L '設定 F1–F12 功能' 'Set F1–F12 functions') 290 94 260 52
$qPair=Studio-Button $quickTab (L '快速設定截圖鍵' 'Set screenshot keys') 564 94 262 52
Style-Button $qAdd $true
$null=Studio-Label $quickTab (L '已設定的快捷鍵' 'Your shortcuts') 18 168 808 26
$qList=New-Object Windows.Forms.ListView
$qList.View='Details';$qList.FullRowSelect=$true;$qList.MultiSelect=$false;$qList.HideSelection=$false
$qList.Location=New-Object Drawing.Point(18,200);$qList.Size=New-Object Drawing.Size(808,248);$qList.BackColor=$surface;$qList.ForeColor=$ink
[void]$qList.Columns.Add((L '按鍵' 'Key'),190);[void]$qList.Columns.Add((L '功能' 'Action'),372);[void]$qList.Columns.Add((L '狀態' 'Status'),220)
$quickTab.Controls.Add($qList);Name-Control $qList '已設定快捷鍵及功能鍵' 'Configured shortcuts and function keys'
$qEdit=Studio-Button $quickTab (L '修改選取的功能' 'Change selected action') 18 462 245 40
$qRemove=Studio-Button $quickTab (L '移除選取' 'Remove selected') 275 462 160 40
$qScope=Studio-Label $quickTab '' 18 514 808 38
function Quick-ActionName($r){
  if($r.Action -eq 'LaunchApp'){return ((L '開啟應用程式：' 'Open app: ')+$(if($r.AppName){$r.AppName}else{$r.Payload}))}
  return (Action-Name $r.Action)
}
function Refresh-Quick{
  if(!$qList){return}
  $qList.Items.Clear()
  $paused=Test-Path -LiteralPath $fnPause
  foreach($type in @('Shortcut','Fn','App')){
    $rules=switch($type){
      'Shortcut'{Get-ShortcutRules $script:cfg.ShortcutRules}
      'Fn'{Get-FunctionRows $script:cfg.FunctionRows}
      'App'{Get-AdvancedRules $script:cfg.AdvancedRules | Where-Object {$_.Gesture -eq 'Press' -and !$_.Scope -and $_.Action -eq 'LaunchApp'}}
    }
    $enabled=switch($type){'Shortcut'{$script:cfg.ShortcutsEnabled};'Fn'{$script:cfg.FunctionRowsEnabled};'App'{$script:cfg.AdvancedEnabled}}
    foreach($r in @($rules)){
      if(!$r){continue}
      $key=if($type -eq 'Fn'){[KeySwitch21.HotkeyWindow]::Describe($r.Key,0)}else{[KeySwitch21.HotkeyWindow]::Describe($r.Key,$r.Modifiers)}
      $item=New-Object Windows.Forms.ListViewItem($key)
      [void]$item.SubItems.Add((Quick-ActionName $r))
      $status=if($paused -or !$enabled){L '已暫停' 'Paused'}else{L '已儲存' 'Saved'}
      if($type -eq 'Fn'){$status+=' · Fn + '+$key}
      [void]$item.SubItems.Add($status)
      $item.Tag=[pscustomobject]@{Kind=$type;Rule=$r}
      [void]$qList.Items.Add($item)
    }
  }
  $qEdit.Enabled=$false;$qRemove.Enabled=$false
  $qScope.Text=if($script:cfg.ShotOnlyUSB){L '依既有設定，只在指定外接鍵盤連線時啟用。' 'Uses your existing external-keyboard connection restriction.'}else{L '設定適用於所有連線鍵盤。關閉工作室後生效。' 'Applies to all connected keyboards. Takes effect after closing Studio.'}
}
function Get-QuickSelection{
  if($qList.SelectedItems.Count -eq 1){return $qList.SelectedItems[0].Tag}
}
# Build a complete candidate configuration, without changing any saved preference.
# Only simple rows may be replaced; double/hold/scoped rules remain in Advanced.
function New-QuickPlan($settings,[string]$kind,[uint32]$key,[uint32]$mods,[uint32]$other,[string]$action,[string]$payload,[string]$appName=''){
  $normal=@(Get-ShortcutRules $settings.ShortcutRules)
  $fn=@(Get-FunctionRows $settings.FunctionRows)
  $adv=@(Get-AdvancedRules $settings.AdvancedRules)
  $normalOn=[bool]$settings.ShortcutsEnabled;$fnOn=[bool]$settings.FunctionRowsEnabled;$advOn=[bool]$settings.AdvancedEnabled
  $replace=$false
  if($kind -eq 'Fn'){
    if($mods){throw '功能鍵請不要另外按 Ctrl、Alt、Shift 或 Win。'}
    $r=[KeySwitch21.HotkeyWindow]::CalibrateFunctionRow($key,$other,$action,$payload)
    if(!$r){throw '沒有辨識到兩種不同訊號。請使用同一顆 F1–F12，分別單按及 Fn 加該鍵；若仍相同或沒反應，這把鍵盤不支援軟體反轉。'}
    $replace=@($fn | Where-Object {$_.Key -eq $r.Key}).Count -gt 0
    $r.AppName=if($action -eq 'LaunchApp'){Clean-AppLabel $appName}else{''}
    $fn=@($fn | Where-Object {$_.Key -ne $r.Key})+@($r);$fnOn=$true
  }elseif($kind -eq 'Shortcut'){
    if(![KeySwitch21.HotkeyWindow]::AllowedKey($key,$mods)){throw '這個按鍵不適合全域快捷鍵。請選功能鍵、Ins、多媒體鍵，或搭配 Ctrl、Alt、Win 的組合。'}
    $matching=@($normal | Where-Object {$_.Key -eq $key -and $_.Modifiers -eq $mods})
    $apps=@($adv | Where-Object {$_.Key -eq $key -and $_.Modifiers -eq $mods -and $_.Gesture -eq 'Press' -and !$_.Scope -and $_.Action -eq 'LaunchApp'})
    $replace=($matching.Count+$apps.Count -gt 0)
    $normal=@($normal | Where-Object {!($_.Key -eq $key -and $_.Modifiers -eq $mods)})
    $adv=@($adv | Where-Object {!($_.Key -eq $key -and $_.Modifiers -eq $mods -and $_.Gesture -eq 'Press' -and !$_.Scope -and $_.Action -eq 'LaunchApp')})
    if($action -eq 'LaunchApp'){
      $r=New-Object KeySwitch21.AdvancedRule;$r.Key=$key;$r.Modifiers=$mods;$r.Gesture='Press';$r.Action='LaunchApp';$r.Payload=$payload;$r.Scope='';$r.AppName=Clean-AppLabel $appName
      $adv+= $r;$advOn=$true
    }else{
      if($payload){throw 'Unexpected shortcut payload.'}
      $r=New-Object KeySwitch21.ShortcutRule;$r.Key=$key;$r.Modifiers=$mods;$r.Action=$action
      $normal+= $r;$normalOn=$true
    }
  }else{throw 'Unknown shortcut type.'}
  Validate-ProfileRules $normal $fn $adv
  [pscustomobject]@{ShortcutRules=$normal;FunctionRows=$fn;AdvancedRules=$adv;ShortcutsEnabled=$normalOn;FunctionRowsEnabled=$fnOn;AdvancedEnabled=$advOn;Replace=$replace}
}
function Save-QuickPlan($plan){
  # Snapshot all edited properties for atomic in-memory rollback on persistence failure.
  $keys=@('ShortcutRules','FunctionRows','AdvancedRules','ShortcutsEnabled','FunctionRowsEnabled','AdvancedEnabled')
  $previous=@{};foreach($key in $keys){$previous[$key]=$script:cfg.$key}
  try{foreach($key in $keys){$script:cfg.$key=$plan.$key};Save-Config}
  catch{foreach($key in $keys){$script:cfg.$key=$previous[$key]};Store-ActiveProfile;throw}
  $script:visualUndo=$null;$script:advancedUndo=$null
}
function Remove-QuickSelection($entry){
  if(!$entry){return}
  $r=$entry.Rule;$plan=[pscustomobject]@{
    ShortcutRules=@(Get-ShortcutRules $script:cfg.ShortcutRules);FunctionRows=@(Get-FunctionRows $script:cfg.FunctionRows);AdvancedRules=@(Get-AdvancedRules $script:cfg.AdvancedRules)
    ShortcutsEnabled=$script:cfg.ShortcutsEnabled;FunctionRowsEnabled=$script:cfg.FunctionRowsEnabled;AdvancedEnabled=$script:cfg.AdvancedEnabled
  }
  switch($entry.Kind){
    'Shortcut'{$plan.ShortcutRules=@($plan.ShortcutRules | Where-Object {!($_.Key -eq $r.Key -and $_.Modifiers -eq $r.Modifiers -and $_.Action -eq $r.Action)})}
    'Fn'{$plan.FunctionRows=@($plan.FunctionRows | Where-Object {!($_.Key -eq $r.Key -and $_.ReturnKey -eq $r.ReturnKey -and $_.MediaFirst -eq $r.MediaFirst -and $_.Action -eq $r.Action -and $_.Payload -eq $r.Payload)})}
    'App'{$plan.AdvancedRules=@($plan.AdvancedRules | Where-Object {!($_.Key -eq $r.Key -and $_.Modifiers -eq $r.Modifiers -and $_.Gesture -eq 'Press' -and !$_.Scope -and $_.Action -eq 'LaunchApp' -and $_.Payload -eq $r.Payload)})}
    default{throw 'Unknown shortcut type.'}
  }
  Save-QuickPlan $plan
}
# Stable modal controls; capture and app picker run only in this explicit editing session.
$quickForm=New-Object Windows.Forms.Form
$quickForm.Text='LAYR | 快速設定';$quickForm.ClientSize=New-Object Drawing.Size(610,484)
$quickForm.StartPosition='CenterParent';$quickForm.Font=$f.Font;$quickForm.BackColor=$baseColor;$quickForm.ForeColor=$ink;$quickForm.AutoScaleMode='Dpi';$quickForm.MinimizeBox=$false
Enable-WindowFit $quickForm
$qeTitle=Studio-Label $quickForm '' 24 18 562 36
$qeTitle.Font=New-Object Drawing.Font('Microsoft JhengHei UI',16,[Drawing.FontStyle]::Bold)
$qeHelp=Studio-Label $quickForm '' 24 58 562 47
$qeKeyLabel=Studio-Label $quickForm '' 24 111 562 25
$qeKey=Studio-Capture $quickForm 24 140 562
$qeOtherLabel=Studio-Label $quickForm (L '② 按住 Fn，再按剛剛同一顆鍵' '② Hold Fn and press the same key') 24 182 562 25
$qeOther=Studio-Capture $quickForm 24 211 562
$qeActionLabel=Studio-Label $quickForm '' 24 251 562 25
$qeActions=@($script:shortcutActions.Keys)+@((L '開啟應用程式…' 'Open an app…'))
$qeAction=Studio-Combo $quickForm 24 280 388 $qeActions
$qePick=Studio-Button $quickForm (L '選擇應用程式' 'Choose app') 424 278 162 34
$qePreview=Studio-Label $quickForm '' 24 326 562 52
$qeStatus=Studio-Label $quickForm '' 24 383 562 43
$qeSave=Studio-Button $quickForm (L '儲存' 'Save') 24 436 268 36
Style-Button $qeSave $true
$qeCancel=Studio-Button $quickForm (L '取消' 'Cancel') 440 436 146 36
$quickForm.CancelButton=$qeCancel
Name-Control $qeKey '按下想設定的快捷鍵' 'Press the shortcut you want'
Name-Control $qeOther '按住 Fn 再按同一顆鍵' 'Hold Fn and press the same key'
$script:qeKind='Shortcut';$script:qeApp='';$script:qeAppName='';$script:qeSelected=$null;$script:qeInitializing=$false;$script:qeProbeOk=$false;$script:qePauseAtOpen=0L
function Get-QuickAction{
  if($qeAction.SelectedIndex -lt 0){return $null}
  if($qeAction.SelectedIndex -eq ($qeActions.Count-1)){return 'LaunchApp'}
  return $script:shortcutActions[[string]$qeAction.SelectedItem]
}
function Refresh-QuickEditor{
  if($script:qeInitializing -or !$script:shotHelper){return}
  $fn=$script:qeKind -eq 'Fn';$action=Get-QuickAction
  $qePick.Enabled=$action -eq 'LaunchApp'
  $qeSave.Enabled=$false
  $label=if(!$action){L '請選擇功能' 'Choose an action'}elseif($action -eq 'LaunchApp'){if($script:qeApp){(L '開啟 ' 'Open ')+$script:qeAppName}else{L '尚未選擇應用程式' 'Choose an app'}}else{Action-Name $action}
  if(!$qeKey.CapturedKey){$qePreview.Text=(L '請先點上方欄位，按下想設定的鍵。' 'Click the first field and press your key.');return}
  if($fn -and !$qeOther.CapturedKey){$qePreview.Text=(L '已辨識單按。接著點第二欄，按住 Fn 再按同一顆鍵。' 'First signal detected. Click the second field, hold Fn and press the same key.');return}
  if($fn){
    if(!$script:qeProbeOk -or $qeKey.MediaCommand -or $qeOther.MediaCommand -or $qeKey.CapturedModifiers -or $qeOther.CapturedModifiers){$qePreview.Text=L '未收到可攔截的實體按鍵訊號，無法安全設定。' 'No interceptable physical key signal; cannot safely configure.';return}
    $row=[KeySwitch21.HotkeyWindow]::CalibrateFunctionRow($qeKey.CapturedKey,$qeOther.CapturedKey,'Mute')
    if(!$row){$qePreview.Text=L '兩種訊號相同或不支援。請重新按同一顆 F 鍵；若仍相同，無法反轉。' 'The signals are identical or unsupported. Try the same F key again; firmware may not support inversion.';return}
    $name=[KeySwitch21.HotkeyWindow]::Describe($row.Key,0)
    $qePreview.Text="$name → $label"+[Environment]::NewLine+"Fn + $name → $name"
  }else{
    if(![KeySwitch21.HotkeyWindow]::AllowedKey($qeKey.CapturedKey,$qeKey.CapturedModifiers)){$qePreview.Text=L '請選擇功能鍵、Ins 或 Ctrl／Alt／Win 組合鍵。' 'Choose a function key, Insert or a Ctrl/Alt/Win chord.';return}
    $qePreview.Text=[KeySwitch21.HotkeyWindow]::Describe($qeKey.CapturedKey,$qeKey.CapturedModifiers)+' → '+$label
  }
  if($action -eq 'LaunchApp' -and !$script:qeApp){return}
  $qeSave.Enabled=[bool]$action
}
$qeKey.Add_TextChanged({Refresh-QuickEditor});$qeOther.Add_TextChanged({Refresh-QuickEditor})
$qeAction.Add_SelectedIndexChanged({Refresh-QuickEditor})
$qePick.Add_Click({
  try{$app=Open-InstalledAppPicker $quickForm;if($app){$script:qeApp=$app.Id;$script:qeAppName=$app.Name;Refresh-QuickEditor}}
  catch{$qeStatus.Text=$_.Exception.Message}
})
$qeCancel.Add_Click({$quickForm.DialogResult='Cancel'})
$qeSave.Add_Click({
  try{
    Refresh-QuickEditor;if(!$qeSave.Enabled){return}
    $action=Get-QuickAction;$payload=if($action -eq 'LaunchApp'){$script:qeApp}else{''}
    $other=if($script:qeKind -eq 'Fn'){$qeOther.CapturedKey}else{0}
    $plan=New-QuickPlan $script:cfg $script:qeKind $qeKey.CapturedKey $qeKey.CapturedModifiers $other $action $payload $script:qeAppName
    if($plan.Replace -and !$script:qeSelected -and [Windows.Forms.MessageBox]::Show((L '此按鍵已設定功能，是否替換？其他規則保持原樣。' 'This key already has an action. Replace it? Other rules stay unchanged.'),'LAYR','YesNo','Question') -ne 'Yes'){return}
    # Never override a new emergency request during editing; explicit resume on the existing pause marker only.
    $resume=$false
    if(Test-Path -LiteralPath $fnPause){
      $marker=(Get-Item -LiteralPath $fnPause).LastWriteTimeUtc.Ticks
      if($script:qePauseAtOpen -ne $marker){$qeStatus.Text=L '設定期間收到緊急暫停要求。請取消後再重新開啟設定。' 'Emergency pause was requested during editing. Cancel and reopen settings.';return}
      if([Windows.Forms.MessageBox]::Show((L '目前所有快捷鍵已安全暫停。確定儲存並重新啟用這類快捷鍵？' 'All shortcuts are paused. Save and resume this group?'),'LAYR','YesNo','Question') -ne 'Yes'){return}
      $resume=$true
    }
    Save-QuickPlan $plan
    if($resume -and (Test-Path -LiteralPath $fnPause) -and (Get-Item -LiteralPath $fnPause).LastWriteTimeUtc.Ticks -eq $script:qePauseAtOpen){Remove-Item -LiteralPath $fnPause -Force -ErrorAction Stop}
    $quickForm.DialogResult='OK'
  }catch{$qeStatus.Text=((L '未儲存：' 'Not saved: ')+$_.Exception.Message)}
})
function Open-QuickEditor([string]$kind,$selection){
  if(!$script:shotHelper){State '快捷鍵元件不可用，請重新安裝。';return}
  $wasEditing=[bool]$script:shortcutEditing;$script:shortcutEditing=$true;$script:shotHelper.Stop()
  try{
    $script:qePauseAtOpen=if(Test-Path -LiteralPath $fnPause){(Get-Item -LiteralPath $fnPause).LastWriteTimeUtc.Ticks}else{0L}
    $script:qeInitializing=$true;$script:qeKind=$kind;$script:qeSelected=$selection;$script:qeApp='';$script:qeAppName='';$script:qeProbeOk=$false
    $fn=$kind -eq 'Fn'
    $qeTitle.Text=if($fn){L '設定功能鍵（F1–F12）' 'Customize F1–F12'}else{L '設定快捷鍵' 'Customize a shortcut'}
    $qeHelp.Text=if($fn){L '單按執行你想要的功能；Fn 加同一鍵，保留原本 F1–F12。只需首次辨識。' 'Plain press runs your action. Fn plus the same key keeps original F1–F12. Identify once.'}else{L '按下想修改的鍵或組合鍵，再選擇功能。' 'Press the key or chord you want to change, then choose its action.'}
    $qeKeyLabel.Text=if($fn){L '① 單按想設定的 F 鍵' '① Press the function key normally'}else{L '① 按下快捷鍵（例如 Ins、Ctrl + F2）' '① Press a shortcut (e.g. Insert, Ctrl + F2)'}
    $qeActionLabel.Text=if($fn){L '③ 單按時要執行什麼？' '③ What should a plain press do?'}else{L '② 選擇功能' '② Choose an action'}
    $qeOther.Visible=$fn;$qeOtherLabel.Visible=$fn
    $offset=if($fn){0}else{-69}
    $qeActionLabel.Top=251+$offset;$qeAction.Top=280+$offset;$qePick.Top=278+$offset;$qePreview.Top=326+$offset;$qeStatus.Top=383+$offset;$qeSave.Top=436+$offset;$qeCancel.Top=436+$offset
    $quickForm.ClientSize=New-Object Drawing.Size(610,(484+$offset))
    $qeKey.Enabled=(!$selection);$qeOther.Enabled=($fn -and !$selection)
    $qeKey.ProbeOnly=$fn;$qeOther.ProbeOnly=$fn
    $qeKey.SetCapture(0,0);$qeOther.SetCapture(0,0);$qeAction.SelectedIndex=-1;$qeStatus.Text=''
    if($selection){
      $r=$selection.Rule
      if($fn){$qeKey.SetCapture([KeySwitch21.HotkeyWindow]::FunctionActionKey($r),0);$qeOther.SetCapture($(if($r.MediaFirst){$r.Key}else{$r.ReturnKey}),0)}
      else{$qeKey.SetCapture($r.Key,$r.Modifiers)}
      if($r.Action -eq 'LaunchApp'){$qeAction.SelectedIndex=($qeActions.Count-1);$script:qeApp=$r.Payload;$script:qeAppName=if($r.AppName){$r.AppName}else{$r.Payload}}
      else{$qeAction.SelectedItem=Action-Name $r.Action}
      # Stored validated pair is safe to change the action without another typing test.
      $script:qeProbeOk=$true
    }elseif($fn){
      $script:qeProbeOk=$script:shotHelper.StartFunctionProbe($qeKey,$qeOther)
      if(!$script:qeProbeOk){$qeStatus.Text=L '無法啟動按鍵辨識，請取消後重開 LAYR。' 'Key detection unavailable. Cancel and reopen LAYR.'}
    }
    $script:qeInitializing=$false;Refresh-QuickEditor
    $quickForm.DialogResult='None'
    $owner=if($studio.Visible){$studio}elseif($deviceOptions.Visible){$deviceOptions}else{$f}
    $result=$quickForm.ShowDialog($owner)
  }finally{
    $script:qeInitializing=$false;$script:shotHelper.StopFunctionProbe()
    $script:shortcutEditing=$wasEditing
    if($studio.Visible){Refresh-Quick;Refresh-Visual;Load-Advanced;Refresh-Overview;if($result -eq 'OK'){$studioStatus.Text=L '已儲存。按「完成」返回並啟用。' 'Saved. Choose Done to return and activate.'}}
    else{Update-Shot -Force;State $shotStatus.Text}
  }
}
$qAdd.Add_Click({Open-QuickEditor 'Shortcut' $null})
$qFn.Add_Click({Open-QuickEditor 'Fn' $null})
$qPair.Add_Click({$pairMenu.Show($qPair,(New-Object Drawing.Point(0,$qPair.Height)))})
$qList.Add_SelectedIndexChanged({$selected=Get-QuickSelection;$qEdit.Enabled=[bool]$selected;$qRemove.Enabled=[bool]$selected})
$qEdit.Add_Click({$selected=Get-QuickSelection;if($selected){Open-QuickEditor $(if($selected.Kind -eq 'Fn'){'Fn'}else{'Shortcut'}) $selected}})
$qList.Add_DoubleClick({$selected=Get-QuickSelection;if($selected){Open-QuickEditor $(if($selected.Kind -eq 'Fn'){'Fn'}else{'Shortcut'}) $selected}})
$tabs.Add_SelectedIndexChanged({if($tabs.SelectedTab -eq $quickTab){Refresh-Quick}})
$qRemove.Add_Click({
  try{$selected=Get-QuickSelection;if($selected -and [Windows.Forms.MessageBox]::Show((L '移除這一組設定並恢復原按鍵？' 'Remove this rule and restore the original key?'),'LAYR','YesNo','Question') -eq 'Yes'){Remove-QuickSelection $selected;Refresh-Quick;Refresh-Visual;Load-Advanced;Refresh-Overview}}
  catch{$studioStatus.Text=$_.Exception.Message}
})

# Local focused-key preview. No global hooks, key logs or action execution.
$null=Studio-Label $testTab (L '按鍵測試' 'Key test') 18 18 808 32
$null=Studio-Label $testTab (L '點選下方欄位，按 Ins、Win + Ins 或其他組合。只顯示目前設定檔配對的功能，不執行。' 'Focus the field and press a combination. Shows matching rules without executing them.') 18 56 808 47
$testCapture=Studio-Capture $testTab 18 117 650
$testClear=Studio-Button $testTab (L '清除' 'Clear') 683 116 143 32
$testOutput=Studio-Text $testTab 18 170 808 270 $true;$testOutput.ReadOnly=$true
Name-Control $testCapture '按鍵測試，Tab 或 Shift+Tab 離開' 'Key test; Tab or Shift+Tab to leave'
Name-Control $testOutput '按鍵測試結果' 'Key test result' 
$null=Studio-Label $testTab (L 'Fn 若由鍵盤韌體處理，Windows 可能看不到；系統保留快捷鍵也可能直接被 Windows 接管。此功能不是全域按鍵紀錄器。' 'Firmware Fn and Windows-reserved shortcuts may not be visible. This is not a global key logger.') 18 454 808 72
$testCapture.Add_TextChanged({
  if($script:shotHelper){
    $testOutput.Text=Get-KeyTestSummary $testCapture.CapturedKey $testCapture.CapturedModifiers $script:cfg
    if($testCapture.MediaCommand){$testOutput.AppendText([Environment]::NewLine+'可能僅為多媒體事件，不能證明實體 Fn 訊號。')}
  }
})
$testClear.Add_Click({if($script:shotHelper){$testCapture.SetCapture(0,0);$testCapture.Focus()}})
# Read-only overview of the active profile; configured state is not a hook/driver status.
$null=Studio-Label $overviewTab (L '目前設定檔的快捷鍵' 'Current profile shortcuts') 18 12 808 30
$oStatus=Studio-Label $overviewTab '' 18 46 808 26
$null=Studio-Label $overviewTab (L '搜尋規則' 'Find rules') 18 84 98 25
$oSearch=Studio-Text $overviewTab 120 80 538 30
$oCount=Studio-Label $overviewTab '' 674 84 152 26
Name-Control $oSearch '搜尋全部快捷鍵' 'Search all shortcuts'
$oRules=Studio-List $overviewTab 18 121 808 224;$oRules.HorizontalScrollbar=$true
Name-Control $oRules '已儲存的快捷鍵總覽' 'Saved shortcut overview'
$null=Studio-Label $overviewTab (L '僅顯示已儲存規則及啟用偏好，並非熱鍵註冊或硬體狀態。進階草稿須先儲存。' 'Saved rules and enable preferences only, not runtime registration or driver state.') 18 352 808 35
$null=Studio-Label $overviewTab (L 'LAYR 全螢幕 PNG 儲存位置' 'LAYR full-screen PNG destination') 18 391 808 26
$oFolder=Studio-Text $overviewTab 18 420 808 30;$oFolder.ReadOnly=$true
Name-Control $oFolder '目前截圖儲存資料夾' 'Current screenshot destination'
$oChoose=Studio-Button $overviewTab (L '選擇資料夾…' 'Choose folder…') 18 459 223 34
$oDefault=Studio-Button $overviewTab (L '使用 Windows 預設' 'Use Windows default') 253 459 279 34
$oOpen=Studio-Button $overviewTab (L '開啟資料夾' 'Open folder') 544 459 282 34
$oFolderStatus=Studio-Label $overviewTab (L '僅影響 LAYR 存檔；Windows 剪取工具的儲存位置由 Windows 設定。' 'Affects LAYR saves only. Windows Snipping Tool manages its own location.') 18 500 808 45
function Get-SavedShortcutOverview($settings,[bool]$paused){
  $rows=@()
  $state={param($enabled) if($paused){L '安全暫停' 'Paused'}elseif($enabled){L '偏好已啟用' 'Enabled preference'}else{L '已停用' 'Disabled'}}
  foreach($r in @(Get-ShortcutRules $settings.ShortcutRules)){
    $rows+=((L '一般' 'Ordinary')+' · '+[KeySwitch21.HotkeyWindow]::Describe($r.Key,$r.Modifiers)+' → '+(Action-Name $r.Action)+' ['+(& $state $settings.ShortcutsEnabled)+']')
  }
  foreach($r in @(Get-FunctionRows $settings.FunctionRows)){
    $rows+=('Fn · '+[KeySwitch21.HotkeyWindow]::Describe([KeySwitch21.HotkeyWindow]::FunctionActionKey($r),0)+' → '+(Quick-ActionName $r)+' / Fn: '+[KeySwitch21.HotkeyWindow]::Describe($r.Key,0)+' ['+(& $state $settings.FunctionRowsEnabled)+']')
  }
  foreach($r in @(Get-AdvancedRules $settings.AdvancedRules)){
    $scope=if($r.Scope){$r.Scope}else{'Global'}
    $rows+=((L '進階' 'Advanced')+' · '+[KeySwitch21.HotkeyWindow]::Describe($r.Key,$r.Modifiers)+' · '+$r.Gesture+' → '+(Advanced-Name $r.Action)+' ['+$scope+'] ['+(& $state $settings.AdvancedEnabled)+']')
  }
  return $rows
}
function Refresh-Overview{
  $paused=Test-Path -LiteralPath $fnPause;$script:overviewPaused=$paused
  $rows=@(Get-SavedShortcutOverview $script:cfg $paused)
  $oStatus.Text=(L '目前設定檔：' 'Active profile: ')+(Profile-Name $script:cfg.ActiveProfile)
  $oRules.Items.Clear()
  foreach($line in $rows){if(Test-RuleSearch $line $oSearch.Text){[void]$oRules.Items.Add($line)}}
  $oCount.Text=('{0} / {1}' -f $oRules.Items.Count,$rows.Count)
}
function Refresh-CaptureFolder{
  try{
    $custom=[KeySwitch21.HotkeyWindow]::CustomCaptureFolder
    $oFolder.Text=[KeySwitch21.HotkeyWindow]::ConfiguredScreenshotsFolder()
  }catch{$oFolder.Text=[string]$script:cfg.CaptureFolder;$oFolderStatus.Text=(L '指定位置不可用，存檔將失敗；不會改存其他位置。' 'Destination unavailable; saves fail without fallback.');return}
  $oFolderStatus.Text=(L '僅影響 LAYR 存檔。Windows 剪取工具由 Windows 管理；不支援網路或連結資料夾。' 'LAYR saves only. Snipping Tool is managed by Windows. Network and link folders are unsupported.')
}
function Set-CaptureFolder([string]$requested){
  $value=[KeySwitch21.HotkeyWindow]::ValidateCustomCaptureFolder($requested)
  $before=$script:cfg.CaptureFolder
  try{$script:cfg.CaptureFolder=$value;Save-Config}
  catch{$script:cfg.CaptureFolder=$before;throw}
  [KeySwitch21.HotkeyWindow]::CustomCaptureFolder=$value
  Refresh-CaptureFolder
}
$oSearch.Add_TextChanged({Refresh-Overview})
$oChoose.Add_Click({
  $dialog=New-Object Windows.Forms.FolderBrowserDialog;$dialog.ShowNewFolderButton=$false
  $dialog.Description=(L '選擇現有本機資料夾；LAYR 全螢幕 PNG 將存於此處。' 'Choose an existing local folder for LAYR full-screen PNG files.')
  try{if($dialog.ShowDialog($studio) -eq 'OK'){Set-CaptureFolder $dialog.SelectedPath;$studioStatus.Text=(L '已儲存截圖位置。' 'Capture destination saved.')}}
  catch{$studioStatus.Text=$_.Exception.Message}finally{$dialog.Dispose()}
})
$oDefault.Add_Click({try{Set-CaptureFolder '';$studioStatus.Text=(L '已恢復 Windows 預設位置。' 'Windows default restored.')}catch{$studioStatus.Text=$_.Exception.Message}})
$oOpen.Add_Click({try{Open-CaptureFolder}catch{$studioStatus.Text=$_.Exception.Message}})
$tabs.Add_SelectedIndexChanged({if($tabs.SelectedTab -eq $overviewTab){Refresh-Overview;Refresh-CaptureFolder}})
# Settings and privacy-respecting diagnostics
$null=Studio-Label $settingsTab (L '外觀與語言' 'Appearance and language') 18 18 808 34
$null=Studio-Label $settingsTab (L '主題' 'Theme') 18 65 160 23
$sTheme=Studio-Combo $settingsTab 18 92 235 @('System','Light','Dark')
$null=Studio-Label $settingsTab (L '語言（英文預覽）' 'Language (English preview)') 275 65 245 23
$sLanguage=Studio-Combo $settingsTab 275 92 235 @('zh-TW','en-US')
$sSave=Studio-Button $settingsTab (L '儲存偏好' 'Save preferences') 532 91 180 34
$null=Studio-Label $settingsTab (L '變更主題／語言後，下次重新開啟程式時套用。舊版驅動警示維持繁中。' 'Theme/language apply after restart. Legacy driver warnings remain in Traditional Chinese.') 18 132 808 32
$noticeCapture=Studio-Check $settingsTab (L '截圖成功通知' 'Capture success notices') 18 170 270
$noticeConnection=Studio-Check $settingsTab (L '屏蔽啟用／解除通知' 'Blocking / recovery notices') 295 170 400
$null=Studio-Label $settingsTab (L '失敗及安全警告仍會顯示。' 'Failure and safety warnings remain visible.') 18 200 808 25
$null=Studio-Label $settingsTab (L '版本更新' 'Software updates') 18 231 808 28
$sAuto=Studio-Check $settingsTab (L '啟動時向 GitHub 查詢新版（不自動下載）' 'Check GitHub on startup; never auto-download') 18 261 808
$sCheck=Studio-Button $settingsTab (L '立即檢查更新' 'Check now') 18 296 190 33
$sOpen=Studio-Button $settingsTab (L '下載偵測到的新版' 'Download detected version') 220 296 278 33
$sVerify=Studio-Button $settingsTab (L '核對下載檔 SHA-256' 'Verify downloaded file') 510 296 316 33
$sVerify.Enabled=$false
$sUpdateStatus=Studio-Label $settingsTab 'LAYR 4.1.1 Beta' 18 335 808 28
$null=Studio-Label $settingsTab (L '診斷與相容性' 'Diagnostics and compatibility') 18 368 808 24
$sDiag=Studio-Text $settingsTab 18 394 808 121 $true;$sDiag.ReadOnly=$true
Name-Control $sDiag '安全診斷報告' 'Safe diagnostic report'
Name-Control $sTheme '主題' 'Theme'
Name-Control $sLanguage '語言' 'Language'
$sRefresh=Studio-Button $settingsTab (L '唯讀相容性掃描' 'Scan compatibility') 18 524 206 32
$sCopy=Studio-Button $settingsTab (L '複製診斷' 'Copy report') 236 524 184 32
$sExport=Studio-Button $settingsTab (L '匯出 TXT' 'Save report TXT') 432 524 184 32
$sHelp=Studio-Button $settingsTab (L '問題回報' 'Report an issue') 628 524 198 32
# Build a strictly allowlisted report from counts and fixed status strings.
# Device names, IDs, paths, settings values, raw errors and clipboard contents never enter it.
function Get-InventorySummary($devices,[bool]$bluetoothFresh){
  $hp=0;$healthyHp=0;$usb=0;$bt=0;$btLive=0;$internal=0;$other=0
  foreach($device in @($devices)){
    if(!$device){continue}
    switch([string]$device.Kind){
      'Internal' {$internal++;if(Test-HpInternal $device.InstanceId){$hp++;if($device.Problem -eq 0){$healthyHp++}}}
      'USB' {if($device.Problem -eq 0){$usb++}}
      'Bluetooth' {$bt++;if($device.Connected){$btLive++}}
      default {$other++}
    }
  }
  $eligibility=if($hp -eq 0){'No supported HPQ8001 candidate; blocking unavailable'}elseif($hp -ne 1 -or $healthyHp -ne 1){'HPQ8001 ambiguous or not healthy; do not block'}else{'One healthy HPQ8001 candidate; physical safety checks still required'}
  $btEvidence=if($bluetoothFresh){'fresh, complete'}else{'unknown/incomplete; do not infer absence'}
  @("Inventory (keyboard device entries, not physical keyboards): internal=$internal; other=$other",
    "HPQ8001 candidates: $hp healthy: $healthyHp",
    "Blocking eligibility: $eligibility",
    "Healthy USB entries: $usb | Bluetooth entries: $bt | positively connected BT entries: $btLive",
    "Bluetooth evidence: $btEvidence") -join [Environment]::NewLine
}
$script:diagTask=$null;$script:diagStarted=0L;$script:diagSerial=0;$script:diagResultAt=0L;$script:diagExpired=$false
$script:diagInventory='Inventory: not scanned (read-only scan available).'
function Diagnostic-Serial{if($script:deviceWatch){return [int]$script:deviceWatch.Serial};return -1}
function Refresh-Diagnostics{
  if($script:diagResultAt -gt 0 -and ((Observation-AgeMs $script:diagResultAt ([Diagnostics.Stopwatch]::GetTimestamp())) -gt 60000 -or $script:diagSerial -ne (Diagnostic-Serial))){
    $script:diagResultAt=0L;$script:diagInventory='Inventory: previous observation expired. Scan again.'
  }
  $build=[Environment]::OSVersion.Version.Build
  $hp=$false
  if($in.SelectedItem){$hp=Test-HpInternal $in.SelectedItem.Id}
  $externalKind='None'
  if($ex.SelectedItem -and $ex.SelectedItem.Kind -in @('USB','Bluetooth')){$externalKind=[string]$ex.SelectedItem.Kind}
  $scopeMode=if($script:cfg.AutoProfile){'Automatic profile'}elseif($script:cfg.ShotOnlyUSB){'External connection required'}else{'Global'}
  $filterState=if($script:filterRecoveryFailed){'Release failed; reboot recommended'}elseif($script:filter -and $script:filter.ReleaseFailed){'Release not confirmed'}elseif($script:filter -and $script:filter.IsBlocked){'Reported blocked; physical confirmation required'}elseif($script:filter -and $script:filter.IsRunning){'Checking or releasing'}else{'Not active'}
  $shortcutState=if(Test-Path -LiteralPath $fnPause){'Emergency paused'}elseif($script:shotActivationFailed){'Activation conflict; paused'}elseif($script:shortcutEditing){'Editing; engines temporarily paused'}else{'See shortcut status'}
  $sDiag.Text=(@(
    'LAYR 4.1.1 Beta'
    ("Windows build: $build | 64-bit OS: "+[Environment]::Is64BitOperatingSystem)
    ("HPQ8001 selected: $hp | External type: $externalKind | Native probe: "+[bool]$script:probeReady)
    ("Driver DLL present (not proof loaded): "+(Test-Path -LiteralPath (Join-Path $dir 'interception.dll'))+" | Bluetooth query available: "+[bool]$script:btAvailable)
    "Blocking: $filterState | Shortcut mode: $scopeMode | Shortcut state: $shortcutState"
    ("Profiles: "+@($script:cfg.Profiles).Count+" | Normal: "+@($script:cfg.ShortcutRules).Count+" | Fn: "+@($script:cfg.FunctionRows).Count+" | Advanced: "+@($script:cfg.AdvancedRules).Count)
    $script:diagInventory
    'No device IDs, names, raw logs, paths, screenshots, typed text or macro payloads included. Review before sharing.'
  ) -join [Environment]::NewLine)
}
function Start-DiagnosticScan{
  if($script:diagTask){return}
  if(!$script:probeReady){$script:diagInventory='Inventory: native probe unavailable; status unknown.';Refresh-Diagnostics;return}
  try{
    $script:diagStarted=[Diagnostics.Stopwatch]::GetTimestamp();$script:diagSerial=Diagnostic-Serial;$script:diagResultAt=0L;$script:diagExpired=$false
    $script:diagTask=[KeySwitch22.DeviceProbe]::SnapshotAsync()
    $script:diagInventory='Inventory: scanning (read-only)…';$sRefresh.Enabled=$false;Refresh-Diagnostics
  }catch{$script:diagTask=$null;$sRefresh.Enabled=$true;$script:diagInventory='Inventory: scan unavailable; status unknown.';Refresh-Diagnostics}
}
$diagTimer=New-Object Windows.Forms.Timer;$diagTimer.Interval=250
$diagTimer.Add_Tick({
  if($studio.Visible -and $tabs.SelectedTab -eq $overviewTab -and $script:overviewPaused -ne (Test-Path -LiteralPath $fnPause)){Refresh-Overview}
  if(!$script:diagTask){return}
  $now=[Diagnostics.Stopwatch]::GetTimestamp()
  if(!$script:diagExpired -and ((Observation-AgeMs $script:diagStarted $now) -gt 2500 -or $script:diagSerial -ne (Diagnostic-Serial))){
    $script:diagExpired=$true;$script:diagInventory='Inventory: timed out or devices changed. Result discarded; waiting for scan to finish.';Refresh-Diagnostics
  }
  if(!$script:diagTask.IsCompleted){return}
  $task=$script:diagTask;$script:diagTask=$null;$sRefresh.Enabled=$true
  try{
    if($script:diagExpired){$script:diagInventory='Inventory: outdated result discarded; scan again.'}
    else{
      $fresh=[KeySwitch22.DeviceProbe]::BluetoothStatusFresh()
      $script:diagInventory=Get-InventorySummary @($task.Result) $fresh
      $script:diagResultAt=$script:diagStarted
    }
  }catch{$script:diagInventory='Inventory: scan failed; status unknown.';$script:diagResultAt=0L}
  Refresh-Diagnostics
})
$diagTimer.Start()
$script:updateTask=$null;$script:availableRelease=$null
function Start-ReleaseCheck{
  if($script:updateTask){return}
  if(!$script:shotHelper){$sUpdateStatus.Text='Update component unavailable.';return}
  $script:availableRelease=$null;$sVerify.Enabled=$false
  $sUpdateStatus.Text=(L '正在檢查更新…' 'Checking for updates…');$sCheck.Enabled=$false
  $script:updateTask=[KeySwitch21.ReleaseCheck]::Start()
}
$sCheck.Add_Click({Start-ReleaseCheck})
$sOpen.Add_Click({
  try{
    if($script:availableRelease -and $script:availableRelease.DownloadUrl){
      Start-Process $script:availableRelease.DownloadUrl
      $sUpdateStatus.Text='已請求瀏覽器下載；完成後可核對 SHA-256，再恢復並離開 LAYR 後手動安裝。'
    }else{Start-Process 'https://s10102125.github.io/LAYR/'}
  }catch{$sUpdateStatus.Text=$_.Exception.Message}
})
$sVerify.Add_Click({
  if(!$script:availableRelease -or !$script:availableRelease.Sha256){return}
  $dlg=New-Object Windows.Forms.OpenFileDialog;$dlg.Filter='LAYR Setup (*.exe)|*.exe';$dlg.FileName=$script:availableRelease.FileName
  try{
    if($dlg.ShowDialog($studio) -ne 'OK'){return}
    if([KeySwitch21.ReleaseCheck]::VerifyFile($dlg.FileName,$script:availableRelease.Size,$script:availableRelease.Sha256)){
      $sUpdateStatus.Text='檔案大小與 SHA-256 相符。先恢復並離開，再手動執行安裝。'
      Notice '下載檔與 GitHub Release 的 SHA-256 相符。這不代表程式碼具有數位簽章。請先恢復並離開 LAYR，再手動安裝。'
    }else{$sUpdateStatus.Text='SHA-256 或大小不符，請勿執行；請重新下載。';Notice '檔案驗證失敗，請勿安裝。' 'Warning'}
  }catch{$sUpdateStatus.Text=$_.Exception.Message}finally{$dlg.Dispose()}
})
$sHelp.Add_Click({try{Start-Process 'https://github.com/s10102125/LAYR/issues/new/choose'}catch{$studioStatus.Text=(L '無法開啟問題回報網頁。' 'Could not open issue page.')}})
$sRefresh.Add_Click({Start-DiagnosticScan})
$sCopy.Add_Click({try{Refresh-Diagnostics;[Windows.Forms.Clipboard]::SetText($sDiag.Text);$studioStatus.Text=(L '已複製安全診斷，分享前請先檢查。' 'Diagnostics copied. Review before sharing.')}catch{$studioStatus.Text=(L '無法複製，請重試。' 'Copy failed. Try again.')}})
$sExport.Add_Click({
  $dialog=New-Object Windows.Forms.SaveFileDialog
  $dialog.Filter='Text report (*.txt)|*.txt';$dialog.FileName='LAYR-diagnostics.txt';$dialog.DefaultExt='txt';$dialog.AddExtension=$true;$dialog.OverwritePrompt=$true
  try{Refresh-Diagnostics;if($dialog.ShowDialog($studio) -eq 'OK'){[IO.File]::WriteAllText($dialog.FileName,$sDiag.Text,[Text.Encoding]::UTF8);$studioStatus.Text=(L '已匯出診斷。' 'Report saved.')}}
  catch{$studioStatus.Text=(L '匯出失敗，請選擇其他位置。' 'Save failed. Choose another location.')}
  finally{$dialog.Dispose()}
})
$sSave.Add_Click({
  $script:cfg.Theme=[string]$sTheme.SelectedItem;$script:cfg.Language=[string]$sLanguage.SelectedItem;$script:cfg.AutoUpdate=$sAuto.Checked;$script:cfg.CaptureNotices=$noticeCapture.Checked;$script:cfg.ConnectionNotices=$noticeConnection.Checked;[KeySwitch21.HotkeyWindow]::CaptureNoticesEnabled=$noticeCapture.Checked;Save-Config
  $studioStatus.Text=(L '已儲存偏好，請重新開啟 LAYR。' 'Preferences saved. Restart LAYR.')
})
$releaseTimer=New-Object Windows.Forms.Timer;$releaseTimer.Interval=250
$releaseTimer.Add_Tick({
  if(!$script:updateTask -or !$script:updateTask.IsCompleted){return}
  $task=$script:updateTask;$script:updateTask=$null;$sCheck.Enabled=$true
  try{
    $result=$task.Result
    if($result.Error -or !$result.Version){$sUpdateStatus.Text=(L '暫時無法查詢版本。' 'Update check unavailable.');return}
    $latest=[version]($result.Version.Substring(1).Replace('-beta',''))
    if($latest -gt [version]'4.1.1'){
      $script:availableRelease=$result;$sVerify.Enabled=[bool]$result.Sha256
      $sUpdateStatus.Text=(L '已有新版：' 'Update available: ')+$result.Version+$(if(!$result.DownloadUrl){'（請至官網下載）'})
      $tip.ShowBalloonTip(4000,'LAYR',$sUpdateStatus.Text,[Windows.Forms.ToolTipIcon]::Info)
    }
    else{$sUpdateStatus.Text=(L '目前已是最新版本：' 'Up to date: ')+$result.Version}
  }catch{$sUpdateStatus.Text='Update check failed.'}
})
$releaseTimer.Start()
function Refresh-Studio{
  $script:visualUndo=$null;$vSearch.Clear();$aSearch.Clear()
  Refresh-Visual;Refresh-Profiles;Load-Advanced;Refresh-Diagnostics;Refresh-Overview;Refresh-CaptureFolder;Refresh-Quick
  $sTheme.SelectedItem=[string]$script:cfg.Theme;$sLanguage.SelectedItem=[string]$script:cfg.Language;$sAuto.Checked=[bool]$script:cfg.AutoUpdate
  $noticeCapture.Checked=[bool]$script:cfg.CaptureNotices;$noticeConnection.Checked=[bool]$script:cfg.ConnectionNotices
  if($script:shotHelper){$testCapture.SetCapture(0,0);$testOutput.Text=Get-KeyTestSummary 0 0 $script:cfg}
  $studioStatus.Text=(L '目前設定檔：' 'Active profile: ')+(Profile-Name $script:cfg.ActiveProfile)
}
function Open-Studio{
  if(!$script:shotHelper){State 'Keyboard Studio unavailable; reinstall.';return}
  Invalidate-ProfileRoute;$script:shortcutEditing=$true;$script:shotHelper.Stop()
  try{Refresh-Studio;$tabs.SelectedTab=$quickTab;$studio.DialogResult=[Windows.Forms.DialogResult]::None;[void]$studio.ShowDialog($f)}
  finally{$script:shortcutEditing=$false;Update-Shot -Force;State $shotStatus.Text}
}
$bStudio.Add_Click({Open-Studio});$mStudio.Add_Click({Open-Studio})
function New-GettingStartedDialog{
  $guide=New-Object Windows.Forms.Form
  $guide.Text='LAYR | '+(L '首次使用引導' 'Getting started');$guide.ClientSize=New-Object Drawing.Size(640,410);$guide.StartPosition='CenterParent';$guide.Font=$f.Font;$guide.BackColor=$baseColor;$guide.ForeColor=$ink;$guide.FormBorderStyle='FixedDialog';$guide.MaximizeBox=$false;$guide.MinimizeBox=$false
  $null=Studio-Label $guide (L '你想用 LAYR 做什麼？' 'What would you like to do?') 20 18 600 34
  $null=Studio-Label $guide (L '一般快捷鍵不需要任何第三方驅動，可在所有 Windows 11 x64 電腦試用。' 'Shortcuts do not require a third-party driver. Try on Windows 11 x64.') 20 56 600 40
  $gCopy=Studio-Button $guide (L 'Ins 全螢幕複製 / Win + Ins 儲存' 'Ins copies / Win+Ins saves') 20 103 600 38
  $gSnip=Studio-Button $guide (L 'Ins 原生剪取工具 / Win + Ins 儲存' 'Ins opens Snipping Tool / Win+Ins saves') 20 151 600 38
  $gStudio=Studio-Button $guide (L '建立其他快捷鍵與多鍵盤設定檔' 'Create shortcuts and keyboard profiles') 20 199 600 38
  $gHp=Studio-Button $guide (L 'HP Victus 15 專用：內建鍵盤屏蔽引導' 'HP Victus 15: internal keyboard setup') 20 247 600 38
  $null=Studio-Label $guide (L 'HP 屏蔽需要另外安裝選用驅動，僅限已確認的 HPQ8001；此引導不會安裝驅動、停用鍵盤或自動啟用屏蔽。' 'HP blocking requires an optional driver and confirmed HPQ8001. This guide never installs drivers or arms blocking.') 20 296 600 59
  $gLater=Studio-Button $guide (L '稍後再設定' 'Set up later') 440 363 180 32
  $gCopy.Tag='Clipboard';$gSnip.Tag='Snip';$gStudio.Tag='Studio';$gHp.Tag='HP';$gLater.Tag='Later'
  foreach($button in @($gCopy,$gSnip,$gStudio,$gHp,$gLater)){$button.Add_Click({param($sender,$e) $owner=$sender.FindForm();$owner.Tag=$sender.Tag;$owner.Close()})}
  $guide.AutoScaleMode='Dpi';Enable-WindowFit $guide
  $guide.CancelButton=$gLater
  return $guide
}
function Open-GettingStarted{
  $guide=New-GettingStartedDialog
  try{
    [void]$guide.ShowDialog($(if($deviceOptions.Visible){$deviceOptions}else{$f}))
    $selection=[string]$guide.Tag
  }finally{$guide.Dispose()}
  if(!$selection){return}
  $script:cfg.OnboardingSeen=$true;Save-Config
  if($selection -in @('Clipboard','Snip')){
    if(!$script:shotHelper){State '快捷鍵元件不可用。';return}
    if([Windows.Forms.MessageBox]::Show('要將所選截圖組合套用至目前設定檔？其他快捷鍵會保留；不會啟用 HP 屏蔽。','LAYR','YesNo','Question') -eq 'Yes'){
      Apply-CapturePair $selection;Update-Shot -Force;State $studioStatus.Text
    }
  }elseif($selection -eq 'Studio'){Open-Studio}
  elseif($selection -eq 'HP'){Show-Window;if(!$script:filter -and !$script:scanTask){Start-Scan 'simple'}}
}

# Auto profile selection uses the same read-only, async device snapshot and Bluetooth live proof.
$script:profileTask=$null;$script:profileStarted=0L;$script:profileLast=0L
$script:profileRevision=0;$script:profileTaskRevision=-1;$script:profileGate=$false;$script:profileCandidate='';$script:profileConfirmedId='';$script:profileProofAt=0L;$script:profileCandidateAt=0L;$script:profileBluetooth=$false
$profileTimer=New-Object Windows.Forms.Timer;$profileTimer.Interval=400
$profileTimer.Add_Tick({
  if(!$script:cfg.AutoProfile -or $script:shortcutEditing -or !$script:probeReady){return}
  if(Test-Path -LiteralPath $fnPause){$script:cfg.AutoProfile=$false;Save-Config;return}
  try{
    $now=[Diagnostics.Stopwatch]::GetTimestamp()
    if($script:profileTask -and $script:profileTask.IsCompleted){
      $task=$script:profileTask;$script:profileTask=$null;$script:profileLast=$now
      $age=Observation-AgeMs $script:profileStarted $now
      if($age -ge 0 -and $age -le 2500 -and $script:profileTaskRevision -eq $script:profileRevision){
        $route=Resolve-ProfileRoute $script:cfg.Profiles @($task.Result) $script:cfg.DefaultProfile ([KeySwitch22.DeviceProbe]::BluetoothStatusFresh())
        if($route.State -in @('Bound','Default')){
          if($route.Id -eq $script:profileCandidate -and (Observation-AgeMs $script:profileCandidateAt $now) -le 5000){
            $script:profileGate=$true;$script:profileConfirmedId=$route.Id;$script:profileProofAt=$script:profileStarted;$script:profileCandidateAt=$script:profileStarted;$script:profileBluetooth=$route.Bluetooth
            Switch-Profile $route.Id
          }else{$script:profileGate=$false;$script:profileCandidate=$route.Id;$script:profileCandidateAt=$script:profileStarted}
        }else{$script:profileGate=$false;$script:profileCandidate=''}
      }else{$script:profileGate=$false;$script:profileCandidate=''}
    }
    if($script:profileTask -and (Observation-AgeMs $script:profileStarted $now) -gt 2500){$script:profileGate=$false;$script:profileCandidate=''}
    if(!$script:profileTask -and (Observation-AgeMs $script:profileLast $now) -ge 800){
      $script:profileStarted=$now;$script:profileTaskRevision=$script:profileRevision;$script:profileTask=[KeySwitch22.DeviceProbe]::SnapshotAsync()
    }
  }catch{$script:profileGate=$false;$script:profileCandidate='';$script:profileLast=[Diagnostics.Stopwatch]::GetTimestamp()}
})
$profileTimer.Start()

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
          $complete=(@($script:btPending).Count -eq @($script:btSelectors).Count -and @($script:btPending | Where-Object {$_.Status -ne [Threading.Tasks.TaskStatus]::RanToCompletion}).Count -eq 0)
          $changed=[KeySwitch22.DeviceProbe]::PublishBluetooth($ids,$script:btStarted,$complete)
          if($changed -and $script:cfg.AutoProfile){Invalidate-ProfileRoute}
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


function Sync-AutoShieldCheckbox{
  $script:autoShieldSync=$true
  try{$autoShield.Checked=(Test-ApprovedShieldPair $script:cfg)}finally{$script:autoShieldSync=$false}
}
function Disable-AutoShield{
  $script:pendingHomeApproval=$null
  $script:cfg.AutoShield=$false;$script:cfg.AutoShieldInternal='';$script:cfg.AutoShieldExternal='';$script:cfg.AutoShieldKind=''
  Sync-AutoShieldCheckbox
}
function Clear-CompletedFilterSession($session){
  if($session -and !$session.IsRunning -and !$session.ReleaseFailed){
    try{if(Test-Path -LiteralPath $filterSessionFlag){Remove-Item -LiteralPath $filterSessionFlag -Force -ErrorAction Stop}}catch{Log "Filter session marker retained: $_"}
  }
}
function Pause-UI([switch]$All,[switch]$ForExit){
  # In-memory stop requests precede disk writes and continue independently.
  $steps=@({if($script:filter){$script:filter.RequestStop()}})
  $script:armed=$false;$script:cfg.Armed=$false
  $script:autoStartAttempted=$true
  if(!$ForExit -and $script:cfg.PSObject.Properties['AutoShield']){Disable-AutoShield}
  if($All){
    $script:cfg.AdvancedEnabled=$false;$script:cfg.AutoProfile=$false
    $script:cfg.ShortcutsEnabled=$false;$script:cfg.FunctionRowsEnabled=$false
    $script:shotWanted=-1
    $steps+= {if($script:shotHelper){$script:shotHelper.Stop()}}
    $steps+= {Set-Content -LiteralPath $fnPause -Value 'STOP' -Encoding ASCII -ErrorAction Stop}
  }
  # A normal exit with previously approved auto mode does not create a pause marker.
  # Emergency, rescan and existing recovery still do; never remove a marker on exit.
  if(!$ForExit -or !(Test-ApprovedShieldPair $script:cfg) -or $script:filterRecoveryFailed -or (Test-Path -LiteralPath $journal)){
    $steps+= {if(Test-Path -LiteralPath $journal){Stop-Auto}else{Set-Content -LiteralPath $pause -Value 'STOP' -Encoding ASCII -ErrorAction Stop}}
  }
  $steps+= {Save-Config}
  try{
    Invoke-RecoverySteps $steps
    if($All){
      State '已要求解除輸入屏蔽；全部自訂快捷鍵已暫停，規則仍保留。'
      if(!$script:filter){
        if($script:filterRecoveryFailed){Queue-KeyboardNotice ([pscustomobject]@{Title='內建鍵盤恢復未確認';Detail='請使用緊急恢復或重新開機。';IsFailure=$true})}
        else{Queue-KeyboardNotice ([pscustomobject]@{Title='已取消鍵盤屏蔽';Detail='屏蔽已暫停；請確認內建鍵盤可用。';IsFailure=$false})}
      }
    }else{State '已要求解除輸入屏蔽。'}
  }catch{
    State ("恢復未確認：$($_.Exception.Message)");Show-Window
    if($All -and !$script:filter){Queue-KeyboardNotice ([pscustomobject]@{Title='恢復未確認';Detail=$_.Exception.Message;IsFailure=$true})}
  }
}
# No UI blocking while a normal exit waits for the driver worker.
function Exit-RecoveryDecision([bool]$running,[bool]$failed,[long]$elapsed){
  if(!$running){if($failed){return 'Warn'};return 'Close'}
  if($elapsed -ge 5000){return 'Timeout'}
  return 'Wait'
}
function Queue-KeyboardNotice($notice){
  if(!$notice){return}
  if(!$notice.IsFailure -and !$script:cfg.ConnectionNotices){return}
  if($notice.IsFailure){
    # A terminal safety warning must not wait behind or be followed by stale successes.
    $script:filterNoticeQueue.Clear();$script:filterNoticeNext=0L
  }
  if($script:filterNoticeQueue.Count -ge 32){[void]$script:filterNoticeQueue.Dequeue()}
  $script:filterNoticeQueue.Enqueue($notice)
}
function Open-KeyboardNotice{
  Show-Window;Refresh-ShieldUi
  if($script:filter){State ([string]$script:filter.Status)}
}
function Recover-KeyboardNotice{
  # Explicit click only: do not re-arm a failed driver or change shortcut rules.
  Show-Window
  Pause-UI
  Refresh-ShieldUi
  if($script:filterRecoveryFailed -or ($script:filter -and $script:filter.ReleaseFailed)){
    State '恢復未確認：請用滑鼠重新開機。'
  }
}
function Show-FilterNotice{
  if($script:filter){foreach($notice in $script:filter.DrainNotifications()){Queue-KeyboardNotice $notice}}
  if(!$script:filterNoticeQueue.Count){return}
  $now=[Diagnostics.Stopwatch]::GetTimestamp()
  if($now -lt $script:filterNoticeNext){return}
  $notice=$script:filterNoticeQueue.Dequeue()
  if(!$notice.IsFailure -and !$script:cfg.ConnectionNotices){return}
  $shown=$false
  if($script:shotHelper){
    $open=[Action]{Open-KeyboardNotice}
    $recover=if($notice.IsFailure){[Action]{Recover-KeyboardNotice}}else{$null}
    $shown=[KeySwitch21.HotkeyWindow]::ShowDeviceFeedback('鍵盤切換',$notice.Title,$notice.Detail,$open,$recover)
  }
  if(!$shown){$icon=if($notice.IsFailure){[Windows.Forms.ToolTipIcon]::Warning}else{[Windows.Forms.ToolTipIcon]::Info};$tip.ShowBalloonTip(5000,$notice.Title,$notice.Detail,$icon)}
  $script:filterNoticeNext=$now+([Diagnostics.Stopwatch]::Frequency*2)
}
$timer=New-Object Windows.Forms.Timer
$timer.Interval=120
$timer.Add_Tick({
  if($script:deviceWatch -and $script:deviceWatch.PowerSerial -ne $script:lastPowerSerial){
    $script:lastPowerSerial=$script:deviceWatch.PowerSerial
    if($script:filter){$script:filter.RequestPowerPause();$script:armed=$false;$script:cfg.Armed=$false}
  }
  if($script:deviceWatch -and $script:deviceWatch.Serial -ne $script:lastDeviceSerial){
    $script:lastDeviceSerial=$script:deviceWatch.Serial
    $hard=($script:deviceWatch.HardSerial -ne $script:lastHardDeviceSerial)
    $script:lastHardDeviceSerial=$script:deviceWatch.HardSerial
    Invalidate-ProfileRoute;$pDevice.Items.Clear();$script:profileDeviceChecked=[DateTime]::MinValue
    if($script:cfg.AutoProfile -and $script:shotHelper){$script:shotHelper.Stop();$script:shotWanted=-1}
    if($script:btAvailable){if($hard){Invalidate-Bluetooth}else{$script:btNext=0L}}
    if($script:cfg.ShotOnlyUSB){
      if($hard -or $script:cfg.AutoProfile){
        Invalidate-ShotProof
        if($script:shotHelper){$script:shotHelper.Stop();$script:shotWanted=-1}
      }else{
        # Refresh the selected keyboard without treating generic USB arrivals as disconnects.
        $script:shotRefresh=$true
        if(!$script:shotConnected){$script:shotTaskId=''}
      }
    }
    if($script:filter){if($hard){$script:filter.NotifyDeviceChange()}else{$script:filter.NotifyTopologyChange()}}else{$script:homeRescanAt=[Diagnostics.Stopwatch]::GetTimestamp()+[Diagnostics.Stopwatch]::Frequency}
  }
  if($script:filter){$script:homeRescanAt=0L}
  if($script:homeRescanAt -gt 0 -and [Diagnostics.Stopwatch]::GetTimestamp() -ge $script:homeRescanAt -and !$script:filter -and !$script:scanTask -and !$deviceOptions.Visible -and !$script:closing){$script:homeRescanAt=0L;Start-Scan 'simple'}
  if(!$script:filter -and !$script:autoStartAttempted -and !$script:scanTask -and !$script:exitWatch -and !$script:closing){Try-AutoShield}
  if($script:pendingHomeApproval -and $script:filter -eq $script:pendingHomeApproval -and (Can-RememberShield $script:filter (Test-Path -LiteralPath $pause))){
    $script:pendingHomeApproval=$null
    try{
      $script:cfg.AutoShieldInternal=$script:cfg.Internal;$script:cfg.AutoShieldExternal=$script:cfg.External;$script:cfg.AutoShieldKind=$script:cfg.ExternalKind;$script:cfg.AutoShield=$true
      if(!(Test-ApprovedShieldPair $script:cfg)){throw 'Auto approval pair mismatch'}
      Save-Config;Sync-AutoShieldCheckbox
    }catch{Disable-AutoShield;State "無法記住自動切換偏好：$_"}
  }
  Refresh-ShieldUi
  Show-FilterNotice
  if(!$script:filter){return}
  $message=$script:filter.Status
  if($message -ne $script:filterLast){
    $script:filterLast=$message;State $message
  }
  if($script:exitWatch){
    $decision=Exit-RecoveryDecision $script:filter.IsRunning $script:filter.ReleaseFailed $script:exitWatch.ElapsedMilliseconds
    if($decision -eq 'Timeout'){
      $script:exitWatch=$null
      State '解除屏蔽等待逾時，未自動退出；請用滑鼠執行緊急恢復或重新開機。'
      Show-Window
      $tip.ShowBalloonTip(5000,'LAYR 解除屏蔽逾時','LAYR 保持開啟等待復原；若鍵盤仍無法使用，請用滑鼠重新開機。',[Windows.Forms.ToolTipIcon]::Warning)
      return
    }
  }
  if(!$script:filter.IsRunning){
    Show-FilterNotice
    $script:filterRecoveryFailed=$script:filter.ReleaseFailed
    $script:armed=$false;$script:cfg.Armed=$false
    # Unexpected termination (including power pause) requires deliberate manual rearm.
    # Keep the session marker if the pause marker cannot be written.
    $canClear=$true
    if(!$script:exitWatch -and (Test-ApprovedShieldPair $script:cfg)){
      try{Set-Content -LiteralPath $pause -Value 'STOP' -Encoding ASCII -ErrorAction Stop}
      catch{$canClear=$false;Log "Unable to persist safety pause: $_"}
      State ($message+'；自動屏蔽暫停，請手動重新啟用。')
    }
    if($canClear){Clear-CompletedFilterSession $script:filter}
    $script:filter=$null;$script:pendingHomeApproval=$null
    Refresh-ShieldUi
    try{Save-Config}catch{}
    if($script:exitWatch){
      $script:exitWatch=$null
      if($script:filterRecoveryFailed){
        Show-Window
        Notice '驅動未確認釋放。請用滑鼠重新開機；本次工作階段不再啟用屏蔽。' 'Warning'
      }else{
        $script:closing=$true;$f.Close()
      }
    }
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


function Start-ShieldSession([string]$a,[string]$b,[string]$kind,[switch]$Automatic,[switch]$Remember){
  if($script:exitWatch){throw '正在等待安全退出，請稍候。'}
  if($script:filterRecoveryFailed){throw '本次工作階段曾發生解除失敗，請先重新開機。'}
  if(!$script:probeReady){throw '裝置掃描元件無法使用，請重新安裝。'}
  if($script:filter){throw '已在執行或解除屏蔽中。'}
  if($a -eq $b -or !(Safe-Id $a) -or !(Safe-Id $b) -or !(Test-HpInternal $a) -or $kind -notin @('USB','Bluetooth') -or ($kind -eq 'USB' -and $b -notmatch 'VID_[0-9A-F]{4}&PID_[0-9A-F]{4}')){throw '裝置安全檢查未通過。'}
  if(Test-Path -LiteralPath $journal){throw '舊版仍有未完成的復原，請先按緊急恢復。'}
  $lib=Join-Path $dir 'interception.dll'
  if(!(Test-Path -LiteralPath $lib)){throw '尚未安裝驅動，請先執行安裝包中的 DriverSetup.cmd 並重新開機。'}
  if($Automatic){
    if((Auto-ShieldDecision $script:cfg (Test-Path -LiteralPath $pause) (Test-Path -LiteralPath $journal) (Test-Path -LiteralPath $filterSessionFlag) $true) -ne 'Ready'){throw '自動屏蔽安全檢查未通過。'}
  }else{
    $script:autoStartAttempted=$true
    $extra=if(Test-Path -LiteralPath $filterSessionFlag){"上次屏蔽工作階段未確認正常結束。請先重新開機並確認兩把鍵盤、滑鼠可用，再繼續。"+[Environment]::NewLine}else{''}
    $rememberText=if($Remember){"本次通過裝置安全檢查後，會記住此組合，下次開啟 LAYR 自動切換。"+[Environment]::NewLine}else{''}
    $answer=[Windows.Forms.MessageBox]::Show(($extra+$rememberText+"測試版只屏蔽 HPQ8001 內建鍵盤輸入，不停用裝置。所選模式：$kind。請確定外接鍵盤、滑鼠或觸控板可用。藍牙只有即時連線確認且驅動辨識相符時才啟用。Interception 舊版驅動可能使裝置失效至重開機或影響遊戲反作弊。是否啟用自動安全確認？"),'安全確認','YesNo','Warning')
    if($answer -ne 'Yes'){return}
    $script:cfg.Internal=$a;$script:cfg.External=$b;$script:cfg.ExternalKind=$kind;$script:cfg.Armed=$false
    if(!(Test-ApprovedShieldPair $script:cfg)){Disable-AutoShield}
    Save-Config
    Remove-Item -LiteralPath $pause -Force -ErrorAction SilentlyContinue
    if(Test-Path -LiteralPath $pause){throw '無法解除暫停旗標。'}
  }
  $session=New-Object KeySwitch23.HpInputFilter($lib,$a,$b,$kind,$pause)
  # Written before Start; left behind on crash or uncertain release.
  Set-Content -LiteralPath $filterSessionFlag -Value $PID -Encoding ASCII -ErrorAction Stop
  $script:filter=$session;$script:filterLast=''
  $script:autoShieldSession=[bool]$Automatic;$script:autoStartAttempted=$true
  $session.Start();$script:armed=$true
  if($Remember -and !$Automatic){$script:pendingHomeApproval=$session}
  Refresh-ShieldUi
  State '正在檢查過濾驅動及指定鍵盤…'
}
function Try-AutoShield{
  # One attempt per run. The existing driver worker watches disconnection/reconnection.
  $script:autoStartAttempted=$true
  $ready=$script:probeReady -and !$script:filterRecoveryFailed -and (Test-Path -LiteralPath (Join-Path $dir 'interception.dll'))
  $decision=Auto-ShieldDecision $script:cfg (Test-Path -LiteralPath $pause) (Test-Path -LiteralPath $journal) (Test-Path -LiteralPath $filterSessionFlag) $ready
  if($decision -eq 'Off'){return}
  if($decision -ne 'Ready'){State '自動屏蔽未啟用：請手動確認安全狀態與裝置後重新啟用。';Show-Window;return}
  try{Start-ShieldSession ([string]$script:cfg.Internal) ([string]$script:cfg.External) ([string]$script:cfg.ExternalKind) -Automatic}
  catch{State "自動屏蔽未啟用：$($_.Exception.Message)";Show-Window;Queue-KeyboardNotice ([pscustomobject]@{Title='自動屏蔽未啟用';Detail=$_.Exception.Message;IsFailure=$true})}
}
function Show-DeviceOptions{
  if($deviceOptions.Visible){$deviceOptions.Activate();return}
  $deviceOptions.DialogResult=[Windows.Forms.DialogResult]::None
  [void]$deviceOptions.ShowDialog($f);Refresh-ShieldUi
}
$bOptions.Add_Click({Show-DeviceOptions})
$bOptionsClose.Add_Click({$deviceOptions.DialogResult=[Windows.Forms.DialogResult]::OK})
$bIdentify.Add_Click({if(!$script:filter -and !$script:scanTask){Start-Scan 'simple'}})
$bPauseShield.Add_Click({Pause-UI;Refresh-ShieldUi})
$bArm.Add_Click({
  if($script:filter -or $script:scanTask -or $script:closing){Refresh-ShieldUi;return}
  try{
    $action=Home-Action (Read-ShieldUiState) ([bool]$in.SelectedItem) ([bool]$ex.SelectedItem) (Test-Path -LiteralPath (Join-Path $dir 'interception.dll')) $script:homeScanState
    switch($action){
      'Scan'{Start-Scan 'simple'}
      'Choose'{Show-DeviceOptions}
      'Driver'{
        if([Windows.Forms.MessageBox]::Show('LAYR 將先安全關閉，再開啟選用鍵盤驅動安裝程式。此第三方驅動可能與 Windows 11 不相容；完成後須重新開機。快捷鍵不需要此驅動。是否繼續？','鍵盤支援','YesNo','Warning') -eq 'Yes'){
          $script:driverInstallRequested=$true;$script:closing=$true;$f.Close()
        }
      }
      'Enable'{Start-ShieldSession $in.SelectedItem.Id $ex.SelectedItem.Id $ex.SelectedItem.Kind -Remember}
    }
  }catch{State "無法啟用：$($_.Exception.Message)";Queue-KeyboardNotice ([pscustomobject]@{Title='無法啟用屏蔽';Detail=$_.Exception.Message;IsFailure=$true})}
})
$autoShield.Add_CheckedChanged({
  if($script:autoShieldSync){return}
  try{
    if(!$autoShield.Checked){Disable-AutoShield;Save-Config;State '下次啟動不會自動屏蔽；目前工作階段不受影響。';return}
    if(!$script:filter -or !$script:filter.IsRunning -or $script:filter.IsStopping -or !($script:filter.IsBlocked -or $script:filter.IsAwaitingProof) -or $script:filter.ReleaseFailed -or (Test-Path -LiteralPath $pause)){throw '請先啟用屏蔽，等候指定鍵盤通過自動安全確認。'}
    $answer=[Windows.Forms.MessageBox]::Show('僅記住目前通過裝置安全確認的內外接鍵盤組合。USB 接收器存在不代表無線鍵盤已開機；請保留滑鼠／觸控板可用。如果驅動回讀為 0x0000，背景監控會繼續，尚無實際證據時不顯示成功。睡眠、異常停止及緊急暫停後須手動重新啟用。是否允許下次開啟 LAYR 自動檢查並屏蔽？','自動屏蔽安全確認','YesNo','Warning')
    if($answer -ne 'Yes'){Disable-AutoShield;Save-Config;return}
    if(!$script:filter -or !$script:filter.IsRunning -or $script:filter.IsStopping -or !($script:filter.IsBlocked -or $script:filter.IsAwaitingProof) -or $script:filter.ReleaseFailed -or (Test-Path -LiteralPath $pause)){throw '目前屏蔽已變更，請重新確認。'}
    $script:cfg.AutoShieldInternal=$script:cfg.Internal;$script:cfg.AutoShieldExternal=$script:cfg.External;$script:cfg.AutoShieldKind=$script:cfg.ExternalKind;$script:cfg.AutoShield=$true
    if(!(Test-ApprovedShieldPair $script:cfg)){throw '裝置組合未通過安全檢查。'}
    Save-Config;State '已允許下次啟動自動屏蔽；仍會重新驗證指定鍵盤。'
  }catch{Disable-AutoShield;try{Save-Config}catch{};State "未啟用自動屏蔽：$($_.Exception.Message)";Notice $_.Exception.Message 'Warning'}
})

$startup.Add_CheckedChanged({
  try{Login-Task $startup.Checked;$script:cfg.Startup=$startup.Checked;Save-Config;State '已更新登入啟動設定。'}
  catch{State "登入啟動設定未完成：$_"}
})
$bStop.Add_Click({Pause-UI -All})
$mStop.Add_Click({Pause-UI -All})
$mShieldOnly.Add_Click({Pause-UI;Refresh-ShieldUi})
$bHide.Add_Click({$deviceOptions.DialogResult=[Windows.Forms.DialogResult]::OK;$f.Hide()})
$mOpen.Add_Click({Show-Window;Refresh-ShieldUi;if($script:filter){State ([string]$script:filter.Status)}})
$mBackups.Add_Click({
  try{
    $backupFolder=Join-Path $dir 'settings-backups'
    if(!(Test-Path -LiteralPath $backupFolder)){Notice '尚無升級備份。首次覆蓋更新時會建立。';return}
    Start-Process -FilePath (Join-Path $env:SystemRoot 'explorer.exe') -ArgumentList ('"'+$backupFolder+'"')
  }catch{Notice "無法開啟備份資料夾：$($_.Exception.Message)" 'Error'}
})
$mBackup.Add_Click({
  $dialog=New-Object Windows.Forms.SaveFileDialog
  try{
    $dialog.Title='匯出完整設定（含裝置識別、快捷文字及路徑；請勿公開分享）'
    $dialog.Filter='JSON (*.json)|*.json';$dialog.FileName=('LAYR-settings-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'.json')
    if($dialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK){return}
    if([IO.Path]::GetFullPath($dialog.FileName) -eq [IO.Path]::GetFullPath($config)){throw '請選擇設定檔以外的位置。'}
    Save-Config
    [IO.File]::Copy($config,$dialog.FileName,$true)
    if((Get-FileHash -LiteralPath $config).Hash -ne (Get-FileHash -LiteralPath $dialog.FileName).Hash){throw '備份驗證失敗。'}
    Notice '完整設定已匯出並核對。請妥善保存，勿公開分享。'
  }catch{Notice "匯出失敗：$($_.Exception.Message)" 'Error'}finally{$dialog.Dispose()}
})
$mRestore.Add_Click({
  if($script:filter -and $script:filter.IsRunning){Notice '請先使用緊急恢復／一鍵暫停全部，等候解除屏蔽完成，再還原設定。' 'Warning';return}
  if($script:shortcutEditing){return}
  $dialog=New-Object Windows.Forms.OpenFileDialog
  $dialog.Title='選擇完整 LAYR 設定備份';$dialog.Filter='JSON (*.json)|*.json';$dialog.CheckFileExists=$true
  try{
    if($dialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK){return}
    if((Get-Item -LiteralPath $dialog.FileName).Length -gt 1048576){throw 'Settings backup exceeds 1 MB.'}
    $data=Get-Content -LiteralPath $dialog.FileName -Raw -Encoding UTF8 | ConvertFrom-Json
    $next=Convert-RestoreSettings $data $script:cfg
    $count=@($next.Profiles).Count
    $answer=[Windows.Forms.MessageBox]::Show("還原 $count 個設定檔及其規則、偏好？會先備份目前設定。還原後所有快捷鍵、Fn、進階規則、自動設定檔切換與屏蔽皆停用。保留本機內建／外接裝置選擇及登入啟動設定；請檢查還原的裝置綁定、快捷文字和執行路徑，再手動啟用。",'安全還原設定','YesNo','Warning')
    if($answer -ne 'Yes'){return}
    if($script:filter -and $script:filter.IsRunning){throw '請先完成屏蔽解除。'}
    Save-Config
    $null=Backup-BeforeRestore $dir
    if($script:shotHelper){$script:shotHelper.Stop()}
    Set-Content -LiteralPath $fnPause -Value STOP -Encoding ASCII
    Set-Content -LiteralPath $pause -Value STOP -Encoding ASCII
    # Atomic settings write. Only after successful disk commit replace the in-memory config.
    Save-Json $config $next
    $script:cfg=$next;$script:shotWanted=-1;$script:armed=$false;$script:autoStartAttempted=$true;Sync-AutoShieldCheckbox
    Invalidate-ProfileRoute;Invalidate-ShotProof
    if($script:shotHelper){[KeySwitch21.HotkeyWindow]::CaptureNoticesEnabled=[bool]$script:cfg.CaptureNotices;[KeySwitch21.HotkeyWindow]::CustomCaptureFolder=if($script:cfg.CaptureFolder -is [string]){$script:cfg.CaptureFolder}else{'<invalid>'}}
    $bStudio.Text=('Keyboard Studio  ·  '+(Profile-Name $script:cfg.ActiveProfile))
    Refresh-Studio;Update-Shot -Force
    Notice '還原完成，原設定已備份。所有自訂輸入維持暫停；請檢查規則後手動啟用。外觀／語言於下次啟動套用。'
  }catch{Notice "還原未完成：$($_.Exception.Message)" 'Warning'}finally{$dialog.Dispose()}
})
$mProfiles.Add_DropDownOpening({
  $mProfiles.DropDownItems.Clear()
  foreach($profile in @($script:cfg.Profiles)){
    $item=$mProfiles.DropDownItems.Add([string]$profile.Name)
    $item.Tag=$profile.Id;$item.Checked=($profile.Id -eq $script:cfg.ActiveProfile)
    $item.Enabled=(!$script:shortcutEditing -and !$script:exitWatch)
    $item.Add_Click({
      param($sender,$e)
      try{
        if($script:shortcutEditing -or $script:exitWatch){return}
        $script:cfg.AutoProfile=$false;Invalidate-ProfileRoute
        Switch-Profile ([string]$sender.Tag);Save-Config;Update-Shot -Force
        State ('已手動切換設定檔：'+(Profile-Name $script:cfg.ActiveProfile))
      }catch{State "設定檔切換失敗：$_"}
    })
  }
})
$bGuide.Add_Click({Open-GettingStarted});$mGuide.Add_Click({Show-Window;Open-GettingStarted})
$tip.Add_DoubleClick({Show-Window})
$tip.Add_BalloonTipClicked({Open-KeyboardNotice})
$mExit.Add_Click({
  if($script:exitWatch){return}
  Pause-UI -ForExit
  if(Test-Path -LiteralPath $journal){return}
  if($script:filter -and $script:filter.IsRunning){
    $script:exitWatch=[Diagnostics.Stopwatch]::StartNew()
    State '正在等待驅動釋放內建鍵盤，完成後會自動離開。'
    return
  }
  if($script:filterRecoveryFailed -or ($script:filter -and $script:filter.ReleaseFailed)){
    if([Windows.Forms.MessageBox]::Show('解除屏蔽未確認。建議先重新開機。確定仍要離開 LAYR？','LAYR','YesNo','Warning') -ne 'Yes'){return}
  }
  $script:closing=$true;$f.Close()
})
$f.Add_FormClosing({
  param($sender,$e)
  if(!$script:closing -and $e.CloseReason -eq 'UserClosing'){$e.Cancel=$true;$f.Hide();return}
  $timer.Stop()
  if($script:filter){$script:filter.RequestStop();[void]$script:filter.WaitStopped(1000);if($script:closing -or $e.CloseReason -eq 'WindowsShutDown'){Clear-CompletedFilterSession $script:filter}}
  try{With-Lock {Restore-Inner}}catch{Log "Close recovery error: $_"}
  if($script:taskbarIdentityReady -and $f.IsHandleCreated){try{[LayrShell.TaskbarIdentity]::ClearWindow($f.Handle)}catch{Log "Taskbar cleanup: $_"}}
})
try{
  if(Test-Path -LiteralPath $journal){Stop-Auto}
  Start-Scan 'simple'
}catch{State "初始化不完整：$($_.Exception.Message)"}
$timer.Start()
try{
  # A tray-only context starts hidden if login auto-start was requested.
  $f.Add_Shown({if($AtLogon -and ($script:armed -or (Test-ApprovedShieldPair $script:cfg) -or [bool]$script:cfg.AdvancedEnabled -or [bool]$script:cfg.FunctionRowsEnabled -or ([bool]$script:cfg.ShortcutsEnabled -and @($script:cfg.ShortcutRules).Count -gt 0))){$f.Hide()}elseif(!$AtLogon -and !$script:cfg.OnboardingSeen){$script:cfg.OnboardingSeen=$true;try{Save-Config}catch{}}})
  if($script:cfg.AutoUpdate){Start-ReleaseCheck}
  [Windows.Forms.Application]::Run($f)
}finally{
  if($script:filter){$script:filter.RequestStop();[void]$script:filter.WaitStopped(1000);if($script:closing){Clear-CompletedFilterSession $script:filter}}
  $timer.Stop();$scanTimer.Stop();$scanTimer.Dispose();$tip.Visible=$false;$tip.Dispose()
  $btTimer.Stop();$btTimer.Dispose();if($script:probeReady){Clear-BluetoothStatus}
  $shotTimer.Stop();$shotTimer.Dispose();if($script:shotHelper){$script:shotHelper.Dispose()}
  $profileTimer.Stop();$profileTimer.Dispose();$pDeviceTimer.Stop();$pDeviceTimer.Dispose();$releaseTimer.Stop();$releaseTimer.Dispose();$diagTimer.Stop();$diagTimer.Dispose();$studio.Dispose()
  $shotForm.Dispose();$fnForm.Dispose();$quickForm.Dispose();$deviceOptions.Dispose();$pairMenu.Dispose();$templateMenu.Dispose()
  if($brandPicture.Image){$brandPicture.Image.Dispose()}
  if($script:deviceWatch){$script:deviceWatch.Dispose()}
  try{With-Lock {Restore-Inner}}catch{Log "Final recovery error: $_"}
  $uiMutex.ReleaseMutex();$uiMutex.Dispose()
}

if($script:driverInstallRequested){
  try{
    $driverSetup=Join-Path $dir 'DriverSetup.ps1'
    if(!(Test-Path -LiteralPath $driverSetup) -or ((Get-Item -LiteralPath $driverSetup).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Driver setup unavailable'}
    Start-Process -FilePath $ps -ArgumentList ('-NoProfile -STA -ExecutionPolicy Bypass -File "'+$driverSetup+'"')
  }catch{Notice "無法開啟鍵盤支援安裝：$_" 'Error'}
}
