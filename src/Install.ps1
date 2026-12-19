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
function Info($message,$kind='Information'){[Windows.Forms.MessageBox]::Show($message,'LAYR 3.8.1','OK',$kind) | Out-Null}
try{
  if([Windows.Forms.MessageBox]::Show('安裝／更新 LAYR 3.8.1？保留舊版設定；第三方鍵盤驅動不會自動安裝。','LAYR 3.8.1','YesNo','Question') -ne 'Yes'){exit}
  try{
    $running=[Threading.Mutex]::OpenExisting('Global\KeySwitch.UI.v1')
    $running.Dispose()
    throw '請先由系統匣選擇「恢復並離開」，再重新執行安裝。'
  }catch [Threading.WaitHandleCannotBeOpenedException]{}
  $dir=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'KeySwitch'
  if(!(Test-Path -LiteralPath $dir)){New-Item -ItemType Directory -Path $dir | Out-Null}
  if((Get-Item -LiteralPath $dir).Attributes -band [IO.FileAttributes]::ReparsePoint){throw '安裝資料夾為連結，已停止。'}
  foreach($name in @('KeySwitch.exe','KeySwitch.ps1','KeySwitch.ico','LAYR-logo.png','DeviceProbe.cs','InterceptionFilter.cs','DriverSetup.ps1','DriverSetup.cmd','DriverRemove.cmd','Emergency-Recover.cmd','Guide.txt')){
    $target=Join-Path $dir $name
    if((Test-Path -LiteralPath $target) -and ((Get-Item -LiteralPath $target).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw "安裝檔案為連結：$name"}
  }
  $null=Backup-ExistingSettings $dir
  # Compile into an administrator-protected folder. Never launch the earlier custom PE.
  $candidates=@(
    (Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:SystemRoot 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
  )
  $compiler=$candidates | Where-Object {Test-Path -LiteralPath $_} | Select-Object -First 1
  $stage=Join-Path $dir ('KeySwitch-'+[Guid]::NewGuid().ToString('N')+'.exe')
  $compiled=$false
  if($Bundled){
    $programFiles=[Environment]::GetFolderPath('ProgramFiles')
    $parent=Split-Path $PSScriptRoot -Parent
    $leaf=Split-Path $PSScriptRoot -Leaf
    if($parent -ne $programFiles -or $leaf -notmatch '^KeySwitch\.Setup-[0-9a-f]{32}$' -or ((Get-Item -LiteralPath $PSScriptRoot).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw '拒絕不安全的安裝暫存路徑。'}
    $bundledExe=Join-Path $PSScriptRoot 'KeySwitch.exe'
    $hashFile=Join-Path $PSScriptRoot 'launcher.sha256'
    if((Get-FileHash -LiteralPath $bundledExe -Algorithm SHA256).Hash -ne (Get-Content -LiteralPath $hashFile -Raw).Trim()){throw '內嵌啟動程式驗證失敗。'}
    Copy-Item -LiteralPath $bundledExe -Destination $stage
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
    if($name.Version.ToString() -ne '3.8.1.0'){throw '編譯後版本檢查失敗。'}
    Move-Item -LiteralPath $stage -Destination (Join-Path $dir 'KeySwitch.exe') -Force
  }else{
    if(Test-Path -LiteralPath $stage){Remove-Item -LiteralPath $stage -Force}
    # No compatible compiler: still install the existing WinForms application via Windows shortcuts.
    $old=Join-Path $dir 'KeySwitch.exe'
    if(Test-Path -LiteralPath $old){Remove-Item -LiteralPath $old -Force}
    Info '找不到可用的 .NET 編譯器，暫時改用 Windows 開始功能表捷徑開啟桌面工具。鍵盤切換與截圖功能不變。' 'Warning'
  }
  Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'InterceptionFilter.cs') -Destination (Join-Path $dir 'InterceptionFilter.cs') -Force
  Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'DeviceProbe.cs') -Destination (Join-Path $dir 'DeviceProbe.cs') -Force
  Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'KeySwitch.ps1') -Destination (Join-Path $dir 'KeySwitch.ps1') -Force
  Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'KeySwitch.ico') -Destination (Join-Path $dir 'KeySwitch.ico') -Force
  Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'LAYR-logo.png') -Destination (Join-Path $dir 'LAYR-logo.png') -Force
  foreach($name in @('DriverSetup.ps1','DriverSetup.cmd','DriverRemove.cmd','Emergency-Recover.cmd')){
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination (Join-Path $dir $name) -Force
  }
  $guide=if($Bundled){Join-Path $PSScriptRoot 'Guide.txt'}else{Join-Path $PSScriptRoot '使用說明.txt'}
  Copy-Item -LiteralPath $guide -Destination (Join-Path $dir 'Guide.txt') -Force
  & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dir 'KeySwitch.ps1') -Install
  if($LASTEXITCODE -ne 0){throw '鍵盤管理元件安裝未完成，請依錯誤提示重試。'}
  $uninstall='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\KeySwitch'
  $null=New-Item -Path $uninstall -Force
  $uninstallCommand=if($compiled){'"'+(Join-Path $dir 'KeySwitch.exe')+'" --uninstall'}else{'"'+$ps+'" -NoProfile -ExecutionPolicy Bypass -File "'+(Join-Path $dir 'KeySwitch.ps1')+'" -Uninstall'}
  foreach($property in @{DisplayName='LAYR';DisplayVersion='3.8.1 Beta';Publisher='LAYR project';InstallLocation=$dir;DisplayIcon=(Join-Path $dir 'KeySwitch.ico');UninstallString=$uninstallCommand}.GetEnumerator()){
    $null=New-ItemProperty -Path $uninstall -Name $property.Key -Value $property.Value -PropertyType String -Force
  }
  $null=New-ItemProperty -Path $uninstall -Name 'NoModify' -Value 1 -PropertyType DWord -Force
  $null=New-ItemProperty -Path $uninstall -Name 'NoRepair' -Value 1 -PropertyType DWord -Force
}catch{Info "安裝未完成：$($_.Exception.Message)" 'Error';exit 1}
