param([switch]$Bundled)
$ErrorActionPreference='Stop'
$ps=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
if(!([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){
  try{Start-Process -FilePath $ps -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "'+$PSCommandPath+'"')}
  catch{Write-Host '安裝需要管理員權限。';exit 1}
  exit
}
Add-Type -AssemblyName System.Windows.Forms
# Upgrade backup is byte-for-byte, written before any program files are replaced.
function Backup-ExistingSettings([string]$directory){
  $source=Join-Path $directory 'settings.json'
  if(!(Test-Path -LiteralPath $source)){return}
  if((Get-Item -LiteralPath $source -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw '設定檔為連結，已停止更新。'}
  $folder=Join-Path $directory 'settings-backups'
  if(!(Test-Path -LiteralPath $folder)){[void](New-Item -ItemType Directory -Path $folder)}
  if((Get-Item -LiteralPath $folder -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw '備份資料夾為連結，已停止更新。'}
  $target=Join-Path $folder ('settings-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'-'+[Guid]::NewGuid().ToString('N')+'.json')
  [IO.File]::Copy($source,$target,$false)
  if((Get-FileHash -LiteralPath $source).Hash -ne (Get-FileHash -LiteralPath $target).Hash){throw '升級備份驗證失敗，舊設定保留。'}
  return $target
}
# Hold the UI lifetime mutex from before the backup through registration.
function Enter-InstallLock([string]$name='Global\KeySwitch.UI.v1'){
  $mutex=New-Object System.Threading.Mutex($false,$name)
  $held=$false
  try{
    try{$held=$mutex.WaitOne(0)}catch [System.Threading.AbandonedMutexException]{$held=$true}
    if(!$held){throw 'LAYR 正在運作或另有安裝程序。請先從系統匣選擇「恢復並離開」，並等候復原完成後再試。'}
    return $mutex
  }finally{if(!$held){$mutex.Dispose()}}
}
# Program files only: settings, logs, pause flags and third-party drivers are never rolled back.
function Program-FileNames{
  @('KeySwitch.ps1','DeviceProbe.cs','InterceptionFilter.cs','TaskbarIdentity.cs','KeySwitch.ico','LAYR-logo.png','DriverSetup.ps1','DriverSetup.cmd','DriverRemove.cmd','Emergency-Recover.cmd','Guide.txt','KeySwitch.exe')
}
function Assert-RegularFile([string]$path,[switch]$Optional){
  if(!(Test-Path -LiteralPath $path)){if($Optional){return};throw "Missing file: $path"}
  $item=Get-Item -LiteralPath $path -Force
  if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw "Unsafe file: $path"}
}
function Copy-VerifiedFile([string]$source,[string]$target){
  Assert-RegularFile $source
  [IO.File]::Copy($source,$target,$false)
  if((Get-FileHash -LiteralPath $source).Hash -ne (Get-FileHash -LiteralPath $target).Hash){throw "File verification failed: $source"}
}
function Replace-ProgramFile([string]$source,[string]$target,[string]$stage){
  Assert-RegularFile $target -Optional
  if(!(Test-Path -LiteralPath $source)){
    # An absent executable is permitted only for the compiler-free fallback.
    if((Split-Path $target -Leaf) -ne 'KeySwitch.exe'){throw "Missing staged file: $source"}
    if(Test-Path -LiteralPath $target){[IO.File]::Delete($target)}
    return
  }
  $swap=Join-Path $stage ('swap-'+[Guid]::NewGuid().ToString('N'))
  $replaced=Join-Path $stage ('replaced-'+[Guid]::NewGuid().ToString('N'))
  try{
    Copy-VerifiedFile $source $swap
    if(Test-Path -LiteralPath $target){[IO.File]::Replace($swap,$target,$replaced)}
    else{[IO.File]::Move($swap,$target)}
    if((Get-FileHash -LiteralPath $target).Hash -ne (Get-FileHash -LiteralPath $source).Hash){throw "Installed file verification failed: $target"}
  }finally{foreach($temporary in @($swap,$replaced)){if(Test-Path -LiteralPath $temporary){Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue}}}
}
function Restore-ProgramFiles([string]$directory,[string]$stage){
  $previous=Join-Path $stage 'previous'
  $names=@(Program-FileNames);[array]::Reverse($names)
  foreach($name in $names){
    # Restore the main script last so its incomplete-install gate stays in place until the rest is restored.
    $old=Join-Path $previous $name;$target=Join-Path $directory $name
    Assert-RegularFile $target -Optional
    if(Test-Path -LiteralPath $old){
      Assert-RegularFile $old
      if((Test-Path -LiteralPath $target) -and ((Get-FileHash -LiteralPath $old).Hash -eq (Get-FileHash -LiteralPath $target).Hash)){continue}
      # Use the same verified atomic replacement for an existing old file.
      Replace-ProgramFile $old $target $stage
    }elseif(Test-Path -LiteralPath $target){[IO.File]::Delete($target)}
  }
}
function Publish-ProgramFiles([string]$directory,[string]$stage){
  $marker=Join-Path $directory 'install-in-progress.flag'
  $payload=Join-Path $stage 'payload';$previous=Join-Path $stage 'previous'
  $alreadyIncomplete=Test-Path -LiteralPath $marker
  Assert-RegularFile $marker -Optional
  # Preflight every staged source and preserve the previous bytes before changing anything.
  foreach($name in (Program-FileNames)){
    $source=Join-Path $payload $name;$target=Join-Path $directory $name
    if($name -eq 'KeySwitch.exe'){Assert-RegularFile $source -Optional}else{Assert-RegularFile $source}
    Assert-RegularFile $target -Optional
    if(Test-Path -LiteralPath $target){Copy-VerifiedFile $target (Join-Path $previous $name)}
  }
  if(!$alreadyIncomplete){
    $handle=[IO.File]::Open($marker,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::Read)
    $handle.Dispose()
  }
  try{
    foreach($name in (Program-FileNames)){Replace-ProgramFile (Join-Path $payload $name) (Join-Path $directory $name) $stage}
  }catch{
    $failure=$_.Exception.Message
    try{
      Restore-ProgramFiles $directory $stage
      if(!$alreadyIncomplete){Remove-Item -LiteralPath $marker -Force}
    }catch{throw "更新中斷且無法確認回復。請重新執行安裝程式。舊檔保留在 $stage。$($_.Exception.Message)"}
    throw "程式檔案更新失敗，已還原先前檔案。$failure"
  }
}
function Info($message,$kind='Information'){[Windows.Forms.MessageBox]::Show($message,'LAYR 4.0.9','OK',$kind) | Out-Null}
$installLock=$null;$installed=$false;$stageRoot=$null;$marker=$null
try{
  if([Windows.Forms.MessageBox]::Show('安裝／更新 LAYR 4.0.9？保留舊版設定；第三方鍵盤驅動不會自動安裝。','LAYR 4.0.9','YesNo','Question') -ne 'Yes'){exit}
  $installLock=Enter-InstallLock
  $dir=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'KeySwitch'
  if(!(Test-Path -LiteralPath $dir)){New-Item -ItemType Directory -Path $dir | Out-Null}
  if((Get-Item -LiteralPath $dir).Attributes -band [IO.FileAttributes]::ReparsePoint){throw '安裝資料夾為連結，已停止。'}
  $marker=Join-Path $dir 'install-in-progress.flag'
  Assert-RegularFile $marker -Optional
  foreach($name in (Program-FileNames)){Assert-RegularFile (Join-Path $dir $name) -Optional}
  $null=Backup-ExistingSettings $dir
  # Stage every file under the protected installed folder before changing the installed program.
  $stageRoot=Join-Path $dir ('install-stage-'+[Guid]::NewGuid().ToString('N'))
  $null=New-Item -ItemType Directory -Path $stageRoot
  $payload=Join-Path $stageRoot 'payload';$previous=Join-Path $stageRoot 'previous'
  $null=New-Item -ItemType Directory -Path $payload
  $null=New-Item -ItemType Directory -Path $previous
  # Compile into an administrator-protected folder. Never launch the earlier custom PE.
  $candidates=@(
    (Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:SystemRoot 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
  )
  $compiler=$candidates | Where-Object {Test-Path -LiteralPath $_} | Select-Object -First 1
  $stage=Join-Path $payload 'KeySwitch.exe'
  $compiled=$false
  if($Bundled){
    $programFiles=[Environment]::GetFolderPath('ProgramFiles')
    $parent=Split-Path $PSScriptRoot -Parent
    $leaf=Split-Path $PSScriptRoot -Leaf
    if($parent -ne $programFiles -or $leaf -notmatch '^KeySwitch\.Setup-[0-9a-f]{32}$' -or ((Get-Item -LiteralPath $PSScriptRoot).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw '拒絕不安全的安裝暫存路徑。'}
    $bundledExe=Join-Path $PSScriptRoot 'KeySwitch.exe'
    $hashFile=Join-Path $PSScriptRoot 'launcher.sha256'
    if((Get-FileHash -LiteralPath $bundledExe -Algorithm SHA256).Hash -ne (Get-Content -LiteralPath $hashFile -Raw).Trim()){throw '內嵌啟動程式驗證失敗。'}
    Copy-VerifiedFile $bundledExe $stage
    $compiled=$true
  }elseif($compiler){
    $src=Join-Path $PSScriptRoot 'Launcher.cs'
    $ico=Join-Path $PSScriptRoot 'KeySwitch.ico'
    $manifest=Join-Path $PSScriptRoot 'app.manifest'
    $output=& $compiler '/nologo' '/target:winexe' '/platform:anycpu' '/optimize+' ('/out:'+$stage) ('/win32icon:'+$ico) ('/win32manifest:'+$manifest) '/reference:System.Windows.Forms.dll' $src 2>&1 | Out-String
    $compiled=($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $stage))
    if(!$compiled){Write-Host $output}
  }
  if($compiled){
    # Check the compiled file is a managed .NET assembly before installing it.
    $name=[Reflection.AssemblyName]::GetAssemblyName($stage)
    if($name.Version.ToString() -ne '4.0.9.0'){throw '編譯後版本檢查失敗。'}
  }else{
    if(Test-Path -LiteralPath $stage){Remove-Item -LiteralPath $stage -Force}
    Info '找不到可用的 .NET 編譯器，暫時改用 Windows 開始功能表捷徑開啟桌面工具。鍵盤切換與截圖功能不變。' 'Warning'
  }
  foreach($name in (Program-FileNames)){
    if($name -eq 'KeySwitch.exe'){continue}
    $source=if($name -eq 'Guide.txt' -and !$Bundled){Join-Path $PSScriptRoot '使用說明.txt'}else{Join-Path $PSScriptRoot $name}
    Copy-VerifiedFile $source (Join-Path $payload $name)
  }
  Publish-ProgramFiles $dir $stageRoot
  & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dir 'KeySwitch.ps1') -Install
  if($LASTEXITCODE -ne 0){throw '鍵盤管理元件安裝未完成，請依錯誤提示重試。'}
  $uninstall='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\KeySwitch'
  $null=New-Item -Path $uninstall -Force
  $uninstallCommand=if($compiled){'"'+(Join-Path $dir 'KeySwitch.exe')+'" --uninstall'}else{'"'+$ps+'" -NoProfile -ExecutionPolicy Bypass -File "'+(Join-Path $dir 'KeySwitch.ps1')+'" -Uninstall'}
  foreach($property in @{DisplayName='LAYR';DisplayVersion='4.0.9 Beta';Publisher='LAYR project';InstallLocation=$dir;DisplayIcon=(Join-Path $dir 'KeySwitch.ico');UninstallString=$uninstallCommand}.GetEnumerator()){
    $null=New-ItemProperty -Path $uninstall -Name $property.Key -Value $property.Value -PropertyType String -Force
  }
  $null=New-ItemProperty -Path $uninstall -Name 'NoModify' -Value 1 -PropertyType DWord -Force
  $null=New-ItemProperty -Path $uninstall -Name 'NoRepair' -Value 1 -PropertyType DWord -Force
  Remove-Item -LiteralPath $marker -Force
  $installed=$true
}catch{Info "安裝未完成：$($_.Exception.Message)
如 LAYR 提示安裝中斷，請重新執行官方安裝程式。原設定備份保留。" 'Error';exit 1}
finally{
  # Keep the verified previous bytes on an incomplete installation; never delete settings or driver files.
  if($stageRoot -and (!$marker -or !(Test-Path -LiteralPath $marker))){
    Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
  if($installLock){$installLock.ReleaseMutex();$installLock.Dispose()}
}
# Start only after successful registration and lock release.
if($installed){
  try{Start-Process -FilePath $ps -ArgumentList ('-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "'+(Join-Path $dir 'KeySwitch.ps1')+'"')}
  catch{Info '安裝已完成，但未能自動啟動。請從開始功能表開啟 LAYR。' 'Warning'}
}
