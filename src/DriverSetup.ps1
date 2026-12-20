param([switch]$Remove)
$ErrorActionPreference='Stop'
$ps=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$who=[Security.Principal.WindowsIdentity]::GetCurrent()
if(!([Security.Principal.WindowsPrincipal]$who).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){
  $argsLine='-NoProfile -ExecutionPolicy Bypass -File "'+$PSCommandPath+'"'
  if($Remove){$argsLine+=' -Remove'}
  try{Start-Process -FilePath $ps -Verb RunAs -ArgumentList $argsLine}catch{Write-Host '需要管理員權限。';exit 1}
  exit
}
Add-Type -AssemblyName System.Windows.Forms
function Notice($msg,$kind='Information'){[Windows.Forms.MessageBox]::Show($msg,'LAYR 驅動管理','OK',$kind)|Out-Null}
function Confirm($msg){return [Windows.Forms.MessageBox]::Show($msg,'LAYR 驅動管理','YesNo','Warning') -eq 'Yes'}
function Sha($p){(Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash}
function Verify($path,$expected){
  if(!(Test-Path -LiteralPath $path)){throw "檔案不存在：$path"}
  if((Get-Item -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint){throw '拒絕使用連結檔案。'}
  if((Sha $path) -ne $expected){throw '雜湊驗證失敗，拒絕執行或載入驅動檔案。'}
}
$archiveHash='AD038963D6413055765128B0B931F6E765147C9916DBA79E65D872B261F9AF10'
$dllHash='AB88164C11B1B48488772D4C3BFAA4509D5B0AE9DBC5A691DC4F96F0260443C8'
$installerHash='E137863A79DA797F08E7A137280FF2A123809044A888FD75CE9C973198915ABE'
$dir=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'KeySwitch'
$destInstaller=Join-Path $dir 'InterceptionInstaller.exe'
$destDll=Join-Path $dir 'interception.dll'
$temp=$null;$driverLock=$null;$driverHeld=$false
try{
  # Never change memory integrity, Secure Boot, test signing, or antivirus.
  if(!(Test-Path -LiteralPath $dir)){throw '請先安裝 LAYR 4.0.1。'}
  if((Get-Item -LiteralPath $dir).Attributes -band [IO.FileAttributes]::ReparsePoint){throw '不安全的安裝目錄。'}
  $driverLock=New-Object System.Threading.Mutex($false,'Global\KeySwitch.UI.v1')
  try{$driverHeld=$driverLock.WaitOne(0)}catch [System.Threading.AbandonedMutexException]{$driverHeld=$true}
  if(!$driverHeld){throw '請先用系統匣「恢復並離開」退出 LAYR，並等候其他安裝程序完成。'}
  if(!$Remove -and (Test-Path -LiteralPath (Join-Path $dir 'install-in-progress.flag'))){throw '請先完成 LAYR 安裝，再選擇是否安裝驅動。'}
  foreach($file in @($destInstaller,$destDll)){
    if((Test-Path -LiteralPath $file) -and ((Get-Item -LiteralPath $file).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw '安裝檔案為連結，拒絕操作。'}
  }
  if($Remove){
    if(!(Confirm '確定移除第三方 Interception 驅動？如果其他工具也使用 Interception，它們可能受到影響。完成後需要重新開機。')){exit}
    Verify $destInstaller $installerHash
    $p=Start-Process -FilePath $destInstaller -ArgumentList '/uninstall' -Wait -PassThru
    if($p.ExitCode -ne 0){throw "驅動移除程式傳回 $($p.ExitCode)。請參考其輸出。"}
    Remove-Item -LiteralPath $destDll -Force -ErrorAction SilentlyContinue
    Notice '已執行 Interception 官方移除程式，請儲存工作後手動重新開機。'
    exit
  }
  if(!$env:PROCESSOR_ARCHITECTURE -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64'){throw '此測試版僅支援 Windows x64。'}
  if(!(Confirm '此處將下載及安裝第三方 Interception 1.0.1 核心驅動。原作者未正式驗證 Windows 11；頻繁拔插裝置可能造成鍵盤或滑鼠失效至重開機，也可能被遊戲反作弊軟體拒絕。請先保存工作、準備可用的滑鼠與外接鍵盤。是否繼續？')){exit}
  $temp=Join-Path $dir ('DriverDownload-'+[guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $temp | Out-Null
  $zip=Join-Path $temp 'Interception.zip'
  $extract=Join-Path $temp 'unpacked'
  Write-Host '正在下載官方 Interception 1.0.1 發行包…'
  try{
    [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/oblitum/Interception/releases/download/v1.0.1/Interception.zip' -OutFile $zip
  }catch{
    Notice '下載失敗。請從官方 GitHub 發行頁下載 Interception.zip，再選擇該檔案。' 'Warning'
    $picker=New-Object Windows.Forms.OpenFileDialog
    $picker.Title='選擇官方 Interception 1.0.1 ZIP'
    $picker.Filter='ZIP (*.zip)|*.zip';$picker.InitialDirectory=Join-Path $env:USERPROFILE 'Downloads'
    if($picker.ShowDialog() -ne 'OK'){exit}
    Copy-Item -LiteralPath $picker.FileName -Destination $zip -Force
  }
  Verify $zip $archiveHash
  Expand-Archive -LiteralPath $zip -DestinationPath $extract -Force
  $installer=@(Get-ChildItem -LiteralPath $extract -Filter 'install-interception.exe' -File -Recurse)
  $dll=@(Get-ChildItem -LiteralPath $extract -Filter 'interception.dll' -File -Recurse | Where-Object {$_.FullName -match '\\x64\\interception\.dll$'})
  if($installer.Count -ne 1 -or $dll.Count -ne 1){throw '發行包結構不符合預期。'}
  Verify ($installer[0].FullName) $installerHash
  Verify ($dll[0].FullName) $dllHash
  Copy-Item -LiteralPath ($installer[0].FullName) -Destination $destInstaller -Force
  Copy-Item -LiteralPath ($dll[0].FullName) -Destination $destDll -Force
  # Restore point attempt. Existing Windows recovery configuration is not modified.
  try{Checkpoint-Computer -Description 'Before KeySwitch Interception driver' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop;Write-Host '已嘗試建立系統還原點。'}
  catch{if(!(Confirm '無法確認建立系統還原點（可能未啟用系統保護）。驅動仍有相容性風險。是否仍要安裝？')){exit}}
  Write-Host '執行官方驅動安裝程式…'
  $p=Start-Process -FilePath $destInstaller -ArgumentList '/install' -Wait -PassThru
  if($p.ExitCode -ne 0){throw "官方安裝程式傳回 $($p.ExitCode)。若有部分安裝，請使用 DriverRemove.cmd。"}
  Notice '已執行官方驅動安裝程式。請確認沒有錯誤後儲存工作、手動重新開機。重新開機後才開啟 LAYR 測試。'
}catch{Notice "驅動操作停止：$($_.Exception.Message)" 'Error';exit 1}
finally{
  if($temp -and (Test-Path -LiteralPath $temp)){Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue}
  if($driverLock){if($driverHeld){$driverLock.ReleaseMutex()};$driverLock.Dispose()}
}
