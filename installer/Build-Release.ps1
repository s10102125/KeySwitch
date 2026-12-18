param([string]$OutputFolder)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
$src=Join-Path $root 'src'
$version=(Get-Content -LiteralPath (Join-Path $root 'VERSION') -Raw).Trim()
if($version -notmatch '^\d+\.\d+\.\d+$'){throw 'Invalid version'}
if(!$OutputFolder){$OutputFolder=Join-Path $root 'dist'}
$null=New-Item -ItemType Directory -Path $OutputFolder -Force
$OutputFolder=(Resolve-Path -LiteralPath $OutputFolder).Path
$stage=Join-Path ([IO.Path]::GetTempPath()) ('KeyRelay-build-'+[Guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $stage
$compiler=Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
try{
  $launcher=Join-Path $stage 'KeySwitch.exe'
  & $compiler /nologo /target:winexe /platform:anycpu /optimize+ ("/out:$launcher") ("/win32icon:"+(Join-Path $src 'KeySwitch.ico')) ("/win32manifest:"+(Join-Path $src 'app.manifest')) /reference:System.Windows.Forms.dll (Join-Path $src 'Launcher.cs')
  if($LASTEXITCODE -ne 0){throw 'Launcher compilation failed'}
  if([Reflection.AssemblyName]::GetAssemblyName($launcher).Version.ToString() -ne "$version.0"){throw 'Launcher version mismatch'}
  (Get-FileHash -LiteralPath $launcher -Algorithm SHA256).Hash | Set-Content (Join-Path $stage 'launcher.sha256') -Encoding ASCII
  $files=@('Install.ps1','KeySwitch.ps1','DeviceProbe.cs','InterceptionFilter.cs','KeySwitch.ico','DriverSetup.ps1','DriverSetup.cmd','DriverRemove.cmd','Emergency-Recover.cmd')
  foreach($name in $files){Copy-Item -LiteralPath (Join-Path $src $name) -Destination (Join-Path $stage $name)}
  # Use an ASCII resource filename to avoid compiler command-line encoding issues.
  $guide=Get-ChildItem -LiteralPath $src -Filter '*.txt' | Select-Object -First 1
  if(!$guide){throw 'User guide missing'}
  Copy-Item -LiteralPath $guide.FullName -Destination (Join-Path $stage 'Guide.txt')
  $files+=@('Guide.txt','KeySwitch.exe','launcher.sha256')
  $resources=@($files | ForEach-Object {"/resource:"+ (Join-Path $stage $_)+",Payload."+ $_})
  $setup=Join-Path $OutputFolder ("KeyRelay-Setup-v"+$version+"-x64.exe")
  & $compiler /nologo /target:winexe /platform:x64 /optimize+ ("/out:$setup") ("/win32icon:"+(Join-Path $src 'KeySwitch.ico')) ("/win32manifest:"+(Join-Path $src 'app.manifest')) /reference:System.Windows.Forms.dll @resources (Join-Path $PSScriptRoot 'Setup.cs')
  if($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $setup)){throw 'Setup compilation failed'}
  if([Reflection.AssemblyName]::GetAssemblyName($setup).Version.ToString() -ne "$version.0"){throw 'Setup version mismatch'}
  # Compare every embedded resource byte-for-byte without running the installer.
  $assembly=[Reflection.Assembly]::LoadFile($setup)
  $sha=[Security.Cryptography.SHA256]::Create()
  try{
    foreach($name in $files){
      $stream=$assembly.GetManifestResourceStream("Payload.$name")
      if(!$stream){throw "Missing payload: $name"}
      try{$actual=[BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','')}finally{$stream.Dispose()}
      if($actual -ne (Get-FileHash -LiteralPath (Join-Path $stage $name) -Algorithm SHA256).Hash){throw "Payload hash mismatch: $name"}
    }
  }finally{$sha.Dispose()}
  $zip=Join-Path $root ("downloads\KeyRelay-v"+$version+"-Beta.zip")
  Copy-Item -LiteralPath $zip -Destination $OutputFolder -Force
  Get-ChildItem -LiteralPath $OutputFolder -File | Where-Object {$_.Extension -in @('.exe','.zip')} | ForEach-Object {('{0}  {1}' -f (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant(),$_.Name)} | Set-Content (Join-Path $OutputFolder 'SHA256SUMS.txt') -Encoding ASCII
  Write-Host "KeyRelay installer compiled and all embedded resources verified: $setup"
}finally{
  Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
}
