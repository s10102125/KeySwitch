param([string]$OutputFolder)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
$src=Join-Path $root 'src'
$version=(Get-Content -LiteralPath (Join-Path $root 'VERSION') -Raw).Trim()
if($version -notmatch '^\d+\.\d+\.\d+$'){throw 'Invalid version'}
if(!$OutputFolder){$OutputFolder=Join-Path $root 'dist'}
$null=New-Item -ItemType Directory -Path $OutputFolder -Force
$OutputFolder=(Resolve-Path -LiteralPath $OutputFolder).Path
$stage=Join-Path ([IO.Path]::GetTempPath()) ('LAYR-build-'+[Guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $stage
$compiler=Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
try{
  $launcher=Join-Path $stage 'KeySwitch.exe'
  & $compiler /nologo /target:winexe /platform:anycpu /optimize+ ("/out:$launcher") ("/win32icon:"+(Join-Path $src 'KeySwitch.ico')) ("/win32manifest:"+(Join-Path $src 'app.manifest')) /reference:System.Windows.Forms.dll (Join-Path $src 'Launcher.cs')
  if($LASTEXITCODE -ne 0){throw 'Launcher compilation failed'}
  if([Reflection.AssemblyName]::GetAssemblyName($launcher).Version.ToString() -ne "$version.0"){throw 'Launcher version mismatch'}
  (Get-FileHash -LiteralPath $launcher -Algorithm SHA256).Hash | Set-Content (Join-Path $stage 'launcher.sha256') -Encoding ASCII
  $files=@('Install.ps1','KeySwitch.ps1','DeviceProbe.cs','InterceptionFilter.cs','TaskbarIdentity.cs','KeySwitch.ico','LAYR-logo.png','DriverSetup.ps1','DriverSetup.cmd','DriverRemove.cmd','Emergency-Recover.cmd')
  foreach($name in $files){Copy-Item -LiteralPath (Join-Path $src $name) -Destination (Join-Path $stage $name)}
  # Use an ASCII resource filename to avoid compiler command-line encoding issues.
  $guide=Get-ChildItem -LiteralPath $src -Filter '*.txt' | Select-Object -First 1
  if(!$guide){throw 'User guide missing'}
  Copy-Item -LiteralPath $guide.FullName -Destination (Join-Path $stage 'Guide.txt')
  $files+=@('Guide.txt','KeySwitch.exe','launcher.sha256')
  $resources=@($files | ForEach-Object {"/resource:"+ (Join-Path $stage $_)+",Payload."+ $_})
  $setup=Join-Path $OutputFolder ("LAYR-Setup-v"+$version+"-x64.exe")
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
  $zip=Join-Path $root ("downloads\LAYR-v"+$version+"-Beta.zip")
  # Verify the fallback ZIP matches the exact versioned source tree and docs.
  # Repository .gitattributes preserves the included source bytes across checkout platforms.
  # Fail publication for missing/extra/duplicate entries, paths outside the package, or stale bytes.
  Add-Type -AssemblyName System.IO.Compression
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $prefix="LAYR-$version/"
  $expected=@{}
  foreach($file in (Get-ChildItem -LiteralPath $src -File)){$expected[$prefix+$file.Name]=$file.FullName}
  foreach($name in @('README.md','CHANGELOG.md','SUPPORT.md','RELEASE-READINESS.md','tests/HP-acceptance.md','docs/assets/layr-icon.png','docs/assets/layr-symbol.png','docs/assets/layr-wordmark.png','docs/assets/layr-wordmark-dark-mode.png')){
    $expected[$prefix+$name]=Join-Path $root $name
  }
  $archive=[IO.Compression.ZipFile]::OpenRead($zip)
  $zipHasher=[Security.Cryptography.SHA256]::Create()
  $seen=@{}
  try{
    foreach($entry in $archive.Entries){
      $name=$entry.FullName
      if(!$expected.ContainsKey($name) -or $seen.ContainsKey($name)){throw "Unexpected or duplicate ZIP member: $name"}
      $seen[$name]=$true
      $source=$expected[$name]
      if($entry.Length -ne (Get-Item -LiteralPath $source).Length){throw "ZIP size mismatch: $name"}
      $stream=$entry.Open()
      try{$actual=[BitConverter]::ToString($zipHasher.ComputeHash($stream)).Replace('-','')}finally{$stream.Dispose()}
      if($actual -ne (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash){throw "ZIP payload mismatch: $name"}
    }
    if($seen.Count -ne $expected.Count){throw 'ZIP member count mismatch'}
  }finally{$zipHasher.Dispose();$archive.Dispose()}
  $zipDigest=(Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
  $zipName=Split-Path $zip -Leaf
  $checksumLines=@(Get-Content -LiteralPath (Join-Path $root 'downloads/SHA256SUMS.txt') | Where-Object {$_ -match ('^[0-9a-fA-F]{64}  '+[regex]::Escape($zipName)+'$')})
  if($checksumLines.Count -ne 1 -or $checksumLines[0].Substring(0,64) -ne $zipDigest){throw 'ZIP checksum manifest mismatch'}
  Copy-Item -LiteralPath $zip -Destination $OutputFolder -Force
  if((Get-FileHash -LiteralPath (Join-Path $OutputFolder $zipName) -Algorithm SHA256).Hash -ne $zipDigest){throw 'Published ZIP copy mismatch'}
  Write-Host "Fallback ZIP verified byte-for-byte ($($seen.Count) members) and checksum matched."
  Get-ChildItem -LiteralPath $OutputFolder -File | Where-Object {$_.Extension -in @('.exe','.zip')} | ForEach-Object {('{0}  {1}' -f (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant(),$_.Name)} | Set-Content (Join-Path $OutputFolder 'SHA256SUMS.txt') -Encoding ASCII
  Write-Host "LAYR installer compiled and all embedded resources verified: $setup"
}finally{
  Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
}
