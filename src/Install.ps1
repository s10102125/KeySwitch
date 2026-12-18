$ErrorActionPreference='Stop'
$ps=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$identity=[Security.Principal.WindowsIdentity]::GetCurrent()
if(!([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){
  try{Start-Process -FilePath $ps -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "'+$PSCommandPath+'"')}
  catch{Write-Host '安裝需要管理員權限。';exit 1}
  exit
}
Add-Type -AssemblyName System.Windows.Forms
function Info($message,$kind='Information'){[Windows.Forms.MessageBox]::Show($message,'KeySwitch 2.5.0','OK',$kind) | Out-Null}
try{
  if([Windows.Forms.MessageBox]::Show('安裝／更新 KeySwitch 2.5.0？此版本會使用 Windows 自帶的 .NET 編譯器建立正常的 Windows 桌面執行檔。','KeySwitch 2.5.0','YesNo','Question') -ne 'Yes'){exit}
  try{
    $running=[Threading.Mutex]::OpenExisting('Global\KeySwitch.UI.v1')
    $running.Dispose()
    throw '請先由系統匣選擇「恢復並離開」，再重新執行安裝。'
  }catch [Threading.WaitHandleCannotBeOpenedException]{}
  $dir=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'KeySwitch'
  if(!(Test-Path -LiteralPath $dir)){New-Item -ItemType Directory -Path $dir | Out-Null}
  if((Get-Item -LiteralPath $dir).Attributes -band [IO.FileAttributes]::ReparsePoint){throw '安裝資料夾為連結，已停止。'}
  foreach($name in @('KeySwitch.exe','KeySwitch.ps1','KeySwitch.ico','DeviceProbe.cs','InterceptionFilter.cs')){
    $target=Join-Path $dir $name
    if((Test-Path -LiteralPath $target) -and ((Get-Item -LiteralPath $target).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw "安裝檔案為連結：$name"}
  }
  # Compile into an administrator-protected folder. Never launch the earlier custom PE.
  $candidates=@(
    (Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:SystemRoot 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
  )
  $compiler=$candidates | Where-Object {Test-Path -LiteralPath $_} | Select-Object -First 1
  $stage=Join-Path $dir ('KeySwitch-'+[Guid]::NewGuid().ToString('N')+'.exe')
  $compiled=$false
  if($compiler){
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
    if($name.Version.ToString() -ne '2.5.0.0'){throw '編譯後版本檢查失敗。'}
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
  & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dir 'KeySwitch.ps1') -Install
  if($LASTEXITCODE -ne 0){throw '鍵盤管理元件安裝未完成，請依錯誤提示重試。'}
}catch{Info "安裝未完成：$($_.Exception.Message)" 'Error';exit 1}
