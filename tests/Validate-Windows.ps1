$ErrorActionPreference = 'Stop'
$src = Join-Path (Split-Path $PSScriptRoot -Parent) 'src'

# Parse every PowerShell script without executing it.
$scripts=@(Get-ChildItem -LiteralPath $src -Filter *.ps1)+@(Get-ChildItem -LiteralPath (Join-Path (Split-Path $src -Parent) 'installer') -Filter *.ps1)
foreach ($file in $scripts) {
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw ("PowerShell parser failure in {0}: {1}" -f $file.Name, ($errors | Out-String)) }
    $literalMatches = $ast.FindAll({ param($node)
        $node -is [System.Management.Automation.Language.BinaryExpressionAst] -and
        $node.Operator.ToString() -in @('IMatch','CMatch','INotMatch','CNotMatch') -and
        $node.Right -is [System.Management.Automation.Language.StringConstantExpressionAst]
    }, $true)
    foreach ($match in $literalMatches) { $null = [regex]::new($match.Right.Value) }
    if ($file.Name -eq 'KeySwitch.ps1') {
        foreach ($name in @('Safe-Id','Test-HpInternal','Test-ApprovedShieldPair','Auto-ShieldDecision','Shield-UiDecision')) {
            $fn = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
            if (!$fn) { throw "Missing function $name" }
            . ([scriptblock]::Create($fn.Extent.Text))
        }
        if (!(Test-HpInternal 'ACPI\HPQ8001\test') -or
            !(Test-HpInternal 'acpi\ven_hpq&dev_8001\test') -or
            (Test-HpInternal 'USB\VID_1234&PID_5678\test') -or
            (Test-HpInternal 'ACPI\HPQ80010\test')) { throw 'HP device identification regression' }
        $approved=[pscustomobject]@{Internal='ACPI\HPQ8001\test';External='HID\VID_1234&PID_5678\test';ExternalKind='USB';AutoShield=$true;AutoShieldInternal='ACPI\HPQ8001\test';AutoShieldExternal='HID\VID_1234&PID_5678\test';AutoShieldKind='USB'}
        if((Auto-ShieldDecision $approved $false $false $false $true) -ne 'Ready' -or
           (Auto-ShieldDecision $approved $true $false $false $true) -ne 'Paused' -or
           (Auto-ShieldDecision $approved $false $true $false $true) -ne 'Recovery' -or
           (Auto-ShieldDecision $approved $false $false $true $true) -ne 'Recovery' -or
           (Auto-ShieldDecision $approved $false $false $false $false) -ne 'Unavailable'){throw 'Automatic shielding safety gate regression'}
        $approved.External='HID\VID_1234&PID_5678\changed'
        if((Auto-ShieldDecision $approved $false $false $false $true) -ne 'Approval'){throw 'Auto shielding accepted unapproved device'}
        $approved.External=$approved.AutoShieldExternal;$approved.ExternalKind='Bluetooth'
        if(Test-ApprovedShieldPair $approved){throw 'Auto shielding accepted changed connection type'}
        $approved.ExternalKind='USB';$approved.AutoShield='true'
        if((Auto-ShieldDecision $approved $false $false $false $true) -ne 'Off'){throw 'Auto shielding accepted non-boolean opt-in'}
        $approved.AutoShield=$false
        if((Auto-ShieldDecision $approved $false $false $false $true) -ne 'Off'){throw 'Auto shielding is not opt-in'}
        Write-Host 'Automatic shielding exact-pair approval, pause, crash, recovery and readiness gates passed.'
        if((Shield-UiDecision $false $false $false $false $false $false $false $true '') -ne 'Ready' -or
           (Shield-UiDecision $false $false $false $false $false $false $true $true '') -ne 'Scanning' -or
           (Shield-UiDecision $false $false $false $false $false $false $false $false '') -ne 'Unavailable' -or
           (Shield-UiDecision $true $true $false $false $false $false $false $true '正在確認') -ne 'Checking' -or
           (Shield-UiDecision $true $true $false $false $false $false $false $true '等候指定外接鍵盤・內建鍵盤未屏蔽') -ne 'Waiting' -or
           (Shield-UiDecision $true $true $false $true $false $false $false $true '') -ne 'Proof' -or
           (Shield-UiDecision $true $true $false $true $true $false $false $true '') -ne 'Proof' -or
           (Shield-UiDecision $true $true $false $false $true $false $false $true '') -ne 'Blocked' -or
           (Shield-UiDecision $true $true $true $false $true $false $false $true '') -ne 'Stopping' -or
           (Shield-UiDecision $true $false $false $false $false $false $false $true '') -ne 'Stopping' -or
           (Shield-UiDecision $true $true $false $false $true $true $false $true '') -ne 'RecoveryFailed' -or
           (Shield-UiDecision $false $false $false $false $false $true $false $true '') -ne 'RecoveryFailed'){throw 'Shield UI status or arm eligibility regression'}
        Write-Host 'Shield UI state: ready, checking, waiting, automatic proof, blocked, stopping and recovery-failure passed.'

    }
    Write-Host "Syntax and literal regex checks OK: $($file.Name)"
}

# Compile the same C# modules used by the real app, but do not call driver APIs.
Add-Type -Path @((Join-Path $src 'DeviceProbe.cs'), (Join-Path $src 'InterceptionFilter.cs')) -ReferencedAssemblies 'System.dll','System.Core.dll'
# Observe actual worker stop flags without loading the driver or starting a session.
$uiPause=Join-Path ([IO.Path]::GetTempPath()) ('LAYR-state-'+[Guid]::NewGuid().ToString('N')+'.flag')
try{
    $unstarted=New-Object KeySwitch23.HpInputFilter('unused.dll','ACPI\HPQ8001\test','HID\VID_1234&PID_5678\test','USB',$uiPause)
    if($unstarted.IsRunning -or $unstarted.IsStopping -or $unstarted.IsBlocked){throw 'Unstarted worker status regression'}
    Set-Content -LiteralPath $uiPause -Value STOP -Encoding ASCII
    if(!$unstarted.IsStopping){throw 'Independent emergency marker not reflected in UI state'}
    Remove-Item -LiteralPath $uiPause -Force
    $unstarted.RequestStop()
    if(!$unstarted.IsStopping){throw 'Manual stop not reflected in UI state'}
}finally{Remove-Item -LiteralPath $uiPause -Force -ErrorAction SilentlyContinue}
Write-Host 'Worker stop status follows emergency marker and manual stop (no driver loaded).'
# Zero readback cannot be called confirmed. Repeated idle observations do not
# require a user action; later readback or a natural physical pair confirms.
$autoProof=New-Object KeySwitch23.AutomaticProof
for($i=0;$i -lt 1000;$i++){
    if($autoProof.ObserveMask(0) -ne 'proof' -or $autoProof.Confirmed){throw 'Idle verification incorrectly confirmed'}
}
if($autoProof.ObserveMask(127) -ne 'confirmed' -or !$autoProof.Confirmed){throw 'Delayed readback did not confirm automatically'}
if($autoProof.ObserveMask(0) -ne 'proof' -or $autoProof.Confirmed){throw 'Lost mask was incorrectly confirmed'}
if($autoProof.ObservePacket(30,0,$false) -or $autoProof.ObservePacket(30,1,$true)){throw 'Unverified packet accepted'}
if($autoProof.ObservePacket(48,0,$true) -or !$autoProof.ObservePacket(48,1,$true) -or $autoProof.ObserveMask(0) -ne 'confirmed'){throw 'Natural physical confirmation failed'}
if($autoProof.ObserveMask(7) -ne 'partial' -or $autoProof.Confirmed -or $autoProof.ObserveMask(0) -ne 'proof'){throw 'Partial mask was incorrectly accepted'}
$autoProof.Reset()
if($autoProof.Confirmed -or $autoProof.ObserveMask(0) -ne 'proof' -or $autoProof.ObservePacket(48,1,$true)){throw 'New context retained previous proof'}
for($i=0;$i -lt 64;$i++){
    $actual=[KeySwitch23.AutomaticProof]::Safe([bool]($i -band 1),[bool]($i -band 2),[bool]($i -band 4),[bool]($i -band 8),[bool]($i -band 16),[bool]($i -band 32))
    if($actual -ne ($i -eq 47)){throw "Continuous automatic safety gate regression: $i"}
}
Write-Host 'Automatic verification: idle, delayed readback, natural input, no false success, partial-mask rejection, context reset and all 64 safety combinations passed (no driver loaded).'
$code = Get-Content -LiteralPath (Join-Path $src 'KeySwitch.ps1') -Raw
if($code -match 'ProofGuide|ProofRetry|請按下並放開筆電內建 A|\$test\.Text'){throw 'Manual shielding test UI was reintroduced'}
# Run production shield UI rendering with real WinForms controls and a synthetic worker.
Add-Type -AssemblyName System.Windows.Forms
# Real Windows Shell property round trip on a disposable form and shortcut.
Add-Type -Path (Join-Path $src 'TaskbarIdentity.cs') -ReferencedAssemblies 'System.dll','System.Core.dll'
[LayrShell.TaskbarIdentity]::ApplyProcess()
if([LayrShell.TaskbarIdentity]::ReadProcess() -ne [LayrShell.TaskbarIdentity]::AppId){throw 'Process AppUserModelID mismatch'}
$identityForm=New-Object Windows.Forms.Form
$identityIcon=Join-Path $src 'KeySwitch.ico'
$identityShortcut=Join-Path ([IO.Path]::GetTempPath()) ('LAYR-identity-'+[Guid]::NewGuid().ToString('N')+'.lnk')
try{
    [LayrShell.TaskbarIdentity]::ApplyWindow($identityForm.Handle,$identityIcon,'notepad.exe')
    if([LayrShell.TaskbarIdentity]::ReadWindowId($identityForm.Handle) -ne [LayrShell.TaskbarIdentity]::AppId -or [LayrShell.TaskbarIdentity]::ReadWindowIcon($identityForm.Handle) -ne ($identityIcon+',0')){throw 'Window AppUserModelID or icon mismatch'}
    $identityShell=New-Object -ComObject WScript.Shell
    $identityLink=$identityShell.CreateShortcut($identityShortcut)
    $identityLink.TargetPath=Join-Path $env:SystemRoot 'System32\notepad.exe'
    $identityLink.IconLocation=$identityIcon+',0';$identityLink.Save()
    [LayrShell.TaskbarIdentity]::ApplyShortcut($identityShortcut)
    if([LayrShell.TaskbarIdentity]::ReadShortcut($identityShortcut) -ne [LayrShell.TaskbarIdentity]::AppId){throw 'Shortcut AppUserModelID mismatch'}
    [LayrShell.TaskbarIdentity]::ClearWindow($identityForm.Handle)
    if([LayrShell.TaskbarIdentity]::ReadWindowId($identityForm.Handle)){throw 'Window identity cleanup failed'}
}finally{
    $identityForm.Dispose();Remove-Item -LiteralPath $identityShortcut -Force -ErrorAction SilentlyContinue
}
Write-Host 'Real Windows Shell process/window/shortcut AppUserModelID and relaunch icon properties verified (no taskbar pin modification).'
& {
    $tokens=$null;$errors=$null
    $appAst=[System.Management.Automation.Language.Parser]::ParseInput($code,[ref]$tokens,[ref]$errors)
    foreach($name in @('Safe-Id','Test-HpInternal','Test-ApprovedShieldPair','Shield-UiDecision','Resolve-SetupPair','Home-Action','Can-RememberShield','Read-ShieldUiState','Refresh-ShieldUi','Get-FittedBounds','Fit-VisibleWindow','Enable-WindowFit','Name-Control')){
        $fn=$appAst.Find({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
        . ([scriptblock]::Create($fn.Extent.Text))
    }
    $script:cfg=[pscustomobject]@{Language='zh-TW';Theme='Light';Startup=$false;AutoShield=$false;Internal='';External='';ExternalKind=''}
    $script:scanTask=$null;$script:probeReady=$true;$script:filterRecoveryFailed=$false;$script:homeScanState='Ready'
    $hp=[pscustomobject]@{Kind='Internal';Problem=0;InstanceId='ACPI\HPQ8001\test';Connected=$false;FriendlyName='HP keyboard'}
    $usb=[pscustomobject]@{Kind='USB';Problem=0;InstanceId='HID\VID_1234&PID_5678\test';Connected=$true;FriendlyName='USB keyboard'}
    $other=[pscustomobject]@{Kind='USB';Problem=0;InstanceId='HID\VID_1234&PID_9876\test';Connected=$true;FriendlyName='Other keyboard'}
    $result=Resolve-SetupPair @($hp,$usb) $script:cfg
    if($result.State -ne 'Ready' -or $result.ExternalId -ne $usb.InstanceId -or $result.InternalId -ne $hp.InstanceId){throw 'Unique device auto-detection failed'}
    $result=Resolve-SetupPair @($hp,$usb,$other) $script:cfg
    if($result.State -ne 'Ambiguous' -or $result.ExternalId){throw 'Ambiguous external was guessed'}
    $script:cfg.External=$usb.InstanceId;$script:cfg.ExternalKind='USB'
    $result=Resolve-SetupPair @($hp,$other) $script:cfg
    if($result.State -ne 'SavedMissing' -or $result.ExternalId){throw 'Disconnected saved keyboard was silently replaced'}
    $result=Resolve-SetupPair @($hp,$usb,$other) $script:cfg
    if($result.State -ne 'Ready' -or $result.ExternalId -ne $usb.InstanceId){throw 'Stored keyboard was not preferred'}
    $usb.Connected=$false
    if((Resolve-SetupPair @($hp,$usb) $script:cfg).ExternalId){throw 'Disconnected keyboard accepted'}
    $usb.Connected=$true
    if((Resolve-SetupPair @($usb) $script:cfg).State -ne 'Unsupported'){throw 'Unsupported laptop incorrectly accepted'}
    if((Home-Action Ready $true $true $false Ready) -ne 'Driver' -or (Home-Action Ready $true $true $true Ready) -ne 'Enable' -or (Home-Action Ready $true $false $true Ambiguous) -ne 'Choose' -or (Home-Action Blocked $true $true $true Ready) -ne 'Wait'){throw 'Dashboard action regression'}
    $dir=$src;function Log{}
    $section=[regex]::Match($code,'(?ms)^\$f=New-Object Windows.Forms.Form.*?(?=^# No default button)')
    if(!$section.Success){throw 'Dashboard layout missing'}
    . ([scriptblock]::Create($section.Value))
    $mockDir=Join-Path ([IO.Path]::GetTempPath()) ('LAYR-home-'+[Guid]::NewGuid().ToString('N'))
    $null=New-Item -ItemType Directory -Path $mockDir
    $dir=$mockDir
    try{
        if($f.ClientSize.Width -ne 650 -or $in.Parent -ne $deviceOptions -or $ex.Parent -ne $deviceOptions -or $bArm.Parent -ne $f -or $bStop.Parent -ne $f){throw 'Dashboard/advanced separation failed'}
        foreach($ctl in @($bArm,$bPauseShield,$bStop,$bStudio,$bOptions,$homeCard,$nextStep)){
            if(!$f.ClientRectangle.Contains($ctl.Bounds)){throw 'Dashboard control out of bounds'}
        }
        $null=$in.Items.Add([pscustomobject]@{FriendlyName='HP keyboard';Id=$hp.InstanceId})
        $null=$ex.Items.Add([pscustomobject]@{FriendlyName='USB keyboard';Id=$usb.InstanceId;Kind='USB'})
        $in.SelectedIndex=0;$ex.SelectedIndex=0
        $script:filter=$null;Refresh-ShieldUi
        if(!$bArm.Enabled -or $bArm.Text -ne '安裝鍵盤支援'){throw 'First-time driver action missing'}
        New-Item -ItemType File -Path (Join-Path $mockDir 'interception.dll') | Out-Null
        Refresh-ShieldUi
        if(!$bArm.Enabled -or $nextStep.Text -notmatch '不需要打字測試'){throw 'Ready UI still requires typing'}
        $script:filter=[pscustomobject]@{IsRunning=$true;IsStopping=$false;IsAwaitingProof=$true;IsBlocked=$false;ReleaseFailed=$false;Status='自動確認中'}
        Refresh-ShieldUi
        if($bArm.Enabled -or $shieldBadge.Text -notmatch '尚未確認' -or $nextStep.Text -notmatch '不需操作' -or !$bPauseShield.Enabled){throw 'Pending UI incorrectly reported success or required interaction'}
        if(!(Can-RememberShield $script:filter $false) -or (Can-RememberShield $script:filter $true)){throw 'Pending approval safety gate failed'}
        $script:filter.IsAwaitingProof=$false;$script:filter.IsBlocked=$true;Refresh-ShieldUi
        if($bArm.Enabled -or $shieldBadge.Text -notmatch '已啟用屏蔽'){throw 'Confirmed UI regression'}
        $script:filter.IsBlocked=$false;$script:filter.Status='等候指定外接鍵盤・內建鍵盤未屏蔽';Refresh-ShieldUi
        if($bArm.Enabled -or $nextStep.Text -notmatch '不必再按啟用' -or (Can-RememberShield $script:filter $false)){throw 'Reconnect UI regression'}
        $script:filter.IsStopping=$true;Refresh-ShieldUi
        if($bArm.Enabled -or $nextStep.Text -notmatch '解除屏蔽' -or (Can-RememberShield $script:filter $false)){throw 'Stopping UI regression'}
    }finally{
        $script:filter=$null;$script:cfg=$null
        $deviceOptions.Dispose();$f.Dispose();Remove-Item -LiteralPath $mockDir -Force -Recurse
    }
}
Write-Host 'Actual dashboard controls, automatic identification, ambiguous and remembered device safety, one-consent gate, no typing test and recovery states passed.'
$m = [regex]::Match($code, "(?ms)-TypeDefinition @'\r?\n(.*?)\r?\n'@")
if (!$m.Success) { throw 'Embedded WinForms source not found' }
Add-Type -TypeDefinition $m.Groups[1].Value -ReferencedAssemblies 'System.dll','System.Windows.Forms.dll','System.Drawing.dll','System.Management.dll','System.Web.Extensions.dll','Microsoft.CSharp.dll','System.Core.dll'

# Shortcut rules: preserve Insert / Win+Insert, reject unsafe bare text keys, duplicates and unknown actions.
function Rule([uint32]$key,[uint32]$mods,[string]$action){
    $r=New-Object KeySwitch21.ShortcutRule
    $r.Key=$key;$r.Modifiers=$mods;$r.Action=$action
    return $r
}
[KeySwitch21.ShortcutRule[]]$normal=@((Rule 45 0 'Clipboard'),(Rule 45 8 'Save'),(Rule 65 2 'Calculator'))
if([KeySwitch21.HotkeyWindow]::ValidateRules($normal)){throw 'Normal shortcut rules incorrectly rejected'}
if(![KeySwitch21.HotkeyWindow]::ValidateRules([KeySwitch21.ShortcutRule[]]@((Rule 65 0 'Save')))){throw 'Bare letter accepted'}
if(![KeySwitch21.HotkeyWindow]::ValidateRules([KeySwitch21.ShortcutRule[]]@((Rule 65 4 'Save')))){throw 'Shift-only letter accepted'}
if(![KeySwitch21.HotkeyWindow]::ValidateRules([KeySwitch21.ShortcutRule[]]@((Rule 123 0 'Save')))){throw 'F12 accepted'}
if(![KeySwitch21.HotkeyWindow]::ValidateRules([KeySwitch21.ShortcutRule[]]@((Rule 45 0 'Save'),(Rule 45 0 'Clipboard')))){throw 'Duplicate rule accepted'}
if(![KeySwitch21.HotkeyWindow]::ValidateRules([KeySwitch21.ShortcutRule[]]@((Rule 45 0 'Unknown')))){throw 'Unknown action accepted'}
if([KeySwitch21.HotkeyWindow]::Describe(45,8) -ne 'Win + Insert'){throw 'Shortcut description regression'}
Write-Host 'Shortcut rule validation passed (no global hotkeys registered).'
# Test dedicated Insert routing without installing a hook or invoking screenshot capture.
if([KeySwitch21.HotkeyWindow]::ScreenshotHookAction(45,0,0,$true,$true) -ne 1 -or
   [KeySwitch21.HotkeyWindow]::ScreenshotHookAction(45,8,0,$true,$true) -ne 2){throw 'Insert screenshot routing regression'}
foreach($mods in @(1,2,4,3,9,10,12,15)){
    if([KeySwitch21.HotkeyWindow]::ScreenshotHookAction(45,$mods,0,$true,$true) -ne 0){throw 'Other Insert combination intercepted'}
}
if([KeySwitch21.HotkeyWindow]::ScreenshotHookAction(65,8,0,$true,$true) -ne 0 -or
   [KeySwitch21.HotkeyWindow]::ScreenshotHookAction(45,8,16,$true,$true) -ne 0 -or
   [KeySwitch21.HotkeyWindow]::ScreenshotHookAction(45,8,2,$true,$true) -ne 0 -or
   [KeySwitch21.HotkeyWindow]::ScreenshotHookAction(45,8,32,$true,$true) -ne 0 -or
   [KeySwitch21.HotkeyWindow]::ScreenshotHookAction(45,0,0,$false,$true) -ne 0 -or
   [KeySwitch21.HotkeyWindow]::ScreenshotHookAction(45,8,0,$true,$false) -ne 0){throw 'Screenshot routing safety gate regression'}
Write-Host 'Exact Insert / Win+Insert routing passed (synthetic input, no hooks installed).'
if(([KeySwitch21.HotkeyWindow]::ScreenshotStartMaskKeys(45,8,0,$true,$true) -join ',') -ne '232,232'){throw 'Missing Win+Insert Start-menu mask plan'}
foreach($mods in @(0,1,2,4,3,9,10,12,15)){
    if(@([KeySwitch21.HotkeyWindow]::ScreenshotStartMaskKeys(45,$mods,0,$true,$true)).Count){throw 'Unrelated chord masked'}
}
foreach($key in @(91,92,65)){
    if(@([KeySwitch21.HotkeyWindow]::ScreenshotStartMaskKeys($key,8,0,$true,$true)).Count){throw 'Non-Insert key masked'}
}
if(@([KeySwitch21.HotkeyWindow]::ScreenshotStartMaskKeys(45,8,16,$true,$true)).Count -or
   @([KeySwitch21.HotkeyWindow]::ScreenshotStartMaskKeys(45,8,2,$true,$true)).Count -or
   @([KeySwitch21.HotkeyWindow]::ScreenshotStartMaskKeys(45,8,0,$false,$true)).Count -or
   @([KeySwitch21.HotkeyWindow]::ScreenshotStartMaskKeys(45,8,0,$true,$false)).Count){throw 'Menu mask should be gated'}
Write-Host 'Win+Insert Start-menu mask plan passed (synthetic inputs, no key injection).'
$editUri=[KeySwitch21.HotkeyWindow]::SnippingEditorUri('a&filePath=x#y')
if($editUri -ne 'ms-screensketch:edit?source=LAYR&isTemporary=true&sharedAccessToken=a%26filePath%3Dx%23y' -or $editUri -match '[?&]filePath='){throw 'Snipping Tool URI must contain only a safely encoded shared token'}
if(![KeySwitch21.HotkeyWindow]::IsEditorCacheFile('LAYR-Editor-0123456789abcdef0123456789abcdef.png') -or
   [KeySwitch21.HotkeyWindow]::IsEditorCacheFile('Screenshot_1.png') -or
   [KeySwitch21.HotkeyWindow]::IsEditorCacheFile('..\LAYR-Editor-0123456789abcdef0123456789abcdef.png')){throw 'Editor-cache cleanup name guard regression'}
Write-Host 'Snipping Tool shared-token URI and cache-name checks passed (no editor launched).'
if([KeySwitch21.DeviceWatch]::DeviceChangeKind(0x219,7) -ne 1 -or
   [KeySwitch21.DeviceWatch]::DeviceChangeKind(0x219,0x8000) -ne 1 -or
   [KeySwitch21.DeviceWatch]::DeviceChangeKind(0x219,0x8003) -ne 2 -or
   [KeySwitch21.DeviceWatch]::DeviceChangeKind(0x219,0x8004) -ne 2 -or
   [KeySwitch21.DeviceWatch]::DeviceChangeKind(0x218,4) -ne 2 -or
   [KeySwitch21.DeviceWatch]::DeviceChangeKind(0x218,7) -ne 2 -or
   [KeySwitch21.DeviceWatch]::DeviceChangeKind(0x219,0) -ne 0){throw 'Device notification safety classification regression'}
$selected=[string[]]@('ACPI\HPQ8001\A','HID\VID_1111&PID_2222\A')
if(![KeySwitch22.DeviceProbe]::SelectedInstance('hid\vid_1111&pid_2222\a',$selected) -or
   [KeySwitch22.DeviceProbe]::SelectedInstance('HID\VID_1111&PID_2222\B',$selected) -or
   [KeySwitch22.DeviceProbe]::SelectedInstance('',$selected)){throw 'Selected-device scan identity regression'}
$retry=[KeySwitch23.HpInputFilter]::RecoveryMessage(1,'check-retry',$true)
if($retry.IsFailure -or !$retry.Title -or !$retry.Detail){throw 'Retry recovery notice regression'}
Write-Host 'Generic topology versus hard removal safety classification and exact selected-device filtering passed.'


if([KeySwitch21.HotkeyWindow]::SnippingHookAction(45,0,0,$true,$true) -ne 3 -or
   [KeySwitch21.HotkeyWindow]::SnippingHookAction(45,8,0,$true,$true) -ne 2 -or
   [KeySwitch21.HotkeyWindow]::SnippingHookAction(45,1,0,$true,$true) -ne 0 -or
   [KeySwitch21.HotkeyWindow]::SnippingHookAction(45,0,16,$true,$true) -ne 0 -or
   [KeySwitch21.HotkeyWindow]::SnippingHookAction(45,0,0,$false,$true) -ne 0){throw 'Native snip routing regression'}
if(([KeySwitch21.HotkeyWindow]::NativeSnipKeys() -join ',') -ne '91,16,83,83,16,91'){throw 'Native Snipping Tool shortcut regression'}
$usbNotice=[KeySwitch23.HpInputFilter]::RecoveryMessage(1,'usb-missing',$true)
$btNotice=[KeySwitch23.HpInputFilter]::RecoveryMessage(2,'bluetooth-unconfirmed',$true)
$failureNotice=[KeySwitch23.HpInputFilter]::RecoveryMessage(3,'failure',$false)
if($usbNotice.Serial -ne 1 -or $btNotice.Serial -ne 2 -or $failureNotice.Serial -ne 3 -or $usbNotice.Title -eq $btNotice.Title -or $usbNotice.Detail -eq $failureNotice.Detail -or $failureNotice.Title -eq $usbNotice.Title){throw 'Recovery notification safety message regression'}
if(!$failureNotice.IsFailure -or $usbNotice.IsFailure -or $btNotice.IsFailure){throw 'Incorrect recovery warning severity'}
if(![KeySwitch21.HotkeyWindow]::ShouldNotify($false,$false) -or [KeySwitch21.HotkeyWindow]::ShouldNotify($true,$false) -or ![KeySwitch21.HotkeyWindow]::ShouldNotify($true,$true)){throw 'Notification preference hides errors or ignores success setting'}
Write-Host 'Native Snipping Tool routing, fixed shortcut and distinct recovery/failure notice construction passed; failure notices cannot be disabled.'
# Pure recovery notification transitions, including flapping, duplicate scans and clock gaps.
$tracker=New-Object KeySwitch23.ConnectionNoticeTracker
if($tracker.Protected(0) -or !$tracker.Disconnected() -or $tracker.Disconnected()){throw 'Duplicate disconnect notice'}
if($tracker.Protected(100) -or $tracker.Protected(1500)){throw 'Premature reconnect'}
$tracker.Uncertain()
if($tracker.Protected(1600) -or $tracker.Disconnected() -or $tracker.Protected(2000) -or $tracker.Protected(3499) -or !$tracker.Protected(3500) -or $tracker.Protected(8000)){throw 'Reconnect debounce regression'}
if(!$tracker.Disconnected()){throw 'New disconnect was suppressed'}
if([KeySwitch23.ConnectionNoticeTracker]::PowerGap(0,50000000) -or ![KeySwitch23.ConnectionNoticeTracker]::PowerGap(0,50000001) -or ![KeySwitch23.ConnectionNoticeTracker]::PowerGap(10,0)){throw 'Power/time gap detection regression'}
Write-Host 'Recovery/reconnect deduplication, flapping and power gap checks passed (synthetic state).'
$initialTracker=New-Object KeySwitch23.ConnectionNoticeTracker
if($initialTracker.ProtectionConfirmed(0) -ne 'initial' -or $initialTracker.ProtectionConfirmed(1)){throw 'First protection notification missing or repeated'}
if(!$initialTracker.Disconnected() -or $initialTracker.Disconnected()){throw 'Recovery not deduplicated'}
if($initialTracker.ProtectionConfirmed(100) -or $initialTracker.ProtectionConfirmed(1599) -or $initialTracker.ProtectionConfirmed(1600) -ne 'reconnected' -or $initialTracker.ProtectionConfirmed(1601)){throw 'Reconnection notice timing regression'}
$initial=[KeySwitch23.HpInputFilter]::ProtectionMessage(1,'initial')
$manual=[KeySwitch23.HpInputFilter]::RecoveryMessage(2,'pause',$true)
$reconnected=[KeySwitch23.HpInputFilter]::ProtectionMessage(3,'reconnected')
$errorNotice=[KeySwitch23.HpInputFilter]::SessionEndMessage(4,'auto-error','test error')
if($initial.IsFailure -or $manual.IsFailure -or $reconnected.IsFailure -or !$errorNotice.IsFailure -or $manual.Title -eq $initial.Title -or $initial.Title -eq $reconnected.Title){throw 'Incorrect lifecycle message classification'}
$queue=New-Object KeySwitch23.FilterNoticeQueue
foreach($event in @($initial,$manual,$reconnected,$errorNotice)){$queue.Publish($event)}
if($queue.Latest.Serial -ne 4 -or ((@($queue.Drain())|ForEach-Object {$_.Serial}) -join ',') -ne '1,2,3,4' -or @($queue.Drain()).Count){throw 'Notification FIFO regression'}
$queue.Clear()
if($queue.Latest){throw 'Notification reset regression'}
Write-Host 'Blocking notification lifecycle, initial/reconnect deduplication and FIFO passed (synthetic state).'


if(![KeySwitch23.ConnectionNoticeTracker]::FreshObservation(100,1600,1500) -or [KeySwitch23.ConnectionNoticeTracker]::FreshObservation(100,1601,1500) -or [KeySwitch23.ConnectionNoticeTracker]::FreshObservation(100,99,1500) -or [KeySwitch23.ConnectionNoticeTracker]::FreshObservation(-1,0,1500)){throw 'Driver observation freshness regression'}
if(![KeySwitch23.HpInputFilter]::IsClearedFilter(0) -or [KeySwitch23.HpInputFilter]::IsClearedFilter(1) -or [KeySwitch23.HpInputFilter]::IsClearedFilter(65535)){throw 'Driver clear-mask verification regression'}
Write-Host 'Driver observation start-age and clear-mask checks passed (synthetic values, no driver).'
$maskType=[KeySwitch23.HpInputFilter]
if(![KeySwitch23.HpInputFilter]::RequiresDefinedMaskRetry(0) -or ![KeySwitch23.HpInputFilter]::RequiresDefinedMaskRetry(1) -or [KeySwitch23.HpInputFilter]::RequiresDefinedMaskRetry(15) -or [KeySwitch23.HpInputFilter]::RequiresDefinedMaskRetry(65535)){throw 'Defined keyboard-mask fallback classification regression'}
if([KeySwitch23.HpInputFilter]::ClassifyFilterMask(0) -ne 'proof' -or [KeySwitch23.HpInputFilter]::ClassifyFilterMask(7) -ne 'partial' -or [KeySwitch23.HpInputFilter]::ClassifyFilterMask(127) -ne 'confirmed'){throw 'Zero/partial/confirmed mask classification regression'}
$p=New-Object KeySwitch23.PhysicalProof
if($p.Observe(30,1) -or $p.Observe(30,8) -or $p.Observe(0,0) -or $p.Observe(30,0) -or $p.Observe(48,0) -or !$p.Observe(30,1)){throw 'Physical down/up pairing regression'}
$p.Reset()
if($p.Observe(30,0) -or $p.Observe(30,3) -or !$p.Observe(30,1)){throw 'Extended-key identity regression'}
$p.Reset()
if($p.Observe(30,0) -or $p.Observe(30,0) -or !$p.Observe(30,1)){throw 'Repeat down proof regression'}
$p.Reset()
if($p.Packets -ne 0 -or $p.DownSeen -or $p.UpSeen){throw 'Proof reset regression'}
Write-Host 'Zero-mask fallback, bounded physical proof matching and reset passed (synthetic values, no driver).'


# Exercise the actual independent recovery functions using disposable paths, no PnP.
& {
    $tokens=$null;$errors=$null
    $appAst=[System.Management.Automation.Language.Parser]::ParseInput($code,[ref]$tokens,[ref]$errors)
    foreach($name in @('Invoke-RecoverySteps','Stop-Auto','Request-EmergencyRecovery','Pause-UI')){
        $definition=$appAst.Find({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
        . ([scriptblock]::Create($definition.Extent.Text))
    }
    $recoveryDir=Join-Path ([IO.Path]::GetTempPath()) ('LAYR-recovery-'+[Guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $recoveryDir)
    function With-Lock([scriptblock]$work){& $work}
    function Restore-Inner{$script:legacyCalled++;if($script:legacyFail){throw 'mock legacy restore failure'}}
    function Save-Config{$script:savedCalled++}
    function State([string]$message){$script:recoveryState=$message}
    function Show-Window{$script:recoveryShown=$true}
    try{
        foreach($case in @('ok','shortcut-marker','filter-marker','both-markers','legacy')){
            $caseDir=Join-Path $recoveryDir $case;[void](New-Item -ItemType Directory -Path $caseDir)
            $fnPause=Join-Path $caseDir 'function-paused.flag';$pause=Join-Path $caseDir 'paused.flag'
            if($case -in @('shortcut-marker','both-markers')){[void](New-Item -ItemType Directory -Path $fnPause)}
            if($case -in @('filter-marker','both-markers')){[void](New-Item -ItemType Directory -Path $pause)}
            $script:legacyCalled=0;$script:legacyFail=($case -eq 'legacy');$failed=$false
            try{Request-EmergencyRecovery}catch{$failed=$true}
            if($script:legacyCalled -ne 1 -or $failed -ne ($case -ne 'ok')){throw "Recovery stopped after independent failure: $case"}
            if($case -notin @('shortcut-marker','both-markers') -and !(Test-Path -LiteralPath $fnPause -PathType Leaf)){throw 'Shortcut pause step not attempted'}
            if($case -notin @('filter-marker','both-markers') -and !(Test-Path -LiteralPath $pause -PathType Leaf)){throw 'Blocking pause step not attempted'}
        }
        # In-process emergency pause must still save the disabled preferences if marker creation fails.
        $ui=Join-Path $recoveryDir 'ui';[void](New-Item -ItemType Directory -Path $ui)
        $fnPause=Join-Path $ui 'function-paused.flag';[void](New-Item -ItemType Directory -Path $fnPause)
        $pause=Join-Path $ui 'paused.flag';$journal=Join-Path $ui 'restore.json'
        $script:filter=[pscustomobject]@{Stopped=0};$script:filter|Add-Member ScriptMethod RequestStop {$this.Stopped++}
        $script:shotHelper=[pscustomobject]@{Stopped=0};$script:shotHelper|Add-Member ScriptMethod Stop {$this.Stopped++}
        $script:cfg=[pscustomobject]@{Armed=$true;ShortcutsEnabled=$true;FunctionRowsEnabled=$true;AdvancedEnabled=$true;AutoProfile=$true;ShortcutRules=@((Rule 45 0 'Clipboard'))}
        $script:savedCalled=0;$script:recoveryShown=$false
        Pause-UI -All
        if($script:filter.Stopped -ne 1 -or $script:shotHelper.Stopped -ne 1 -or $script:savedCalled -ne 1 -or $script:cfg.Armed -or $script:cfg.ShortcutsEnabled -or $script:cfg.FunctionRowsEnabled -or $script:cfg.AdvancedEnabled -or $script:cfg.AutoProfile -or $script:cfg.ShortcutRules.Count -ne 1 -or !(Test-Path -LiteralPath $pause -PathType Leaf) -or !$script:recoveryShown){throw 'In-process recovery partial-failure regression'}
        Write-Host 'Independent emergency recovery and partial-failure reporting passed (mocked legacy/UI, real disposable marker files).'
    }finally{$script:filter=$null;$script:shotHelper=$null;$script:legacyFail=$false;Remove-Item -LiteralPath $recoveryDir -Recurse -Force}
}

# Execute the actual emergency marker branch, including the modal editor case.
& {
    $tokens=$null;$errors=$null
    $appAst=[System.Management.Automation.Language.Parser]::ParseInput($code,[ref]$tokens,[ref]$errors)
    foreach($name in @('Update-Shot','Exit-RecoveryDecision')){
        $definition=$appAst.Find({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
        . ([scriptblock]::Create($definition.Extent.Text))
    }
    if((Exit-RecoveryDecision $true $false 4999) -ne 'Wait' -or (Exit-RecoveryDecision $true $false 5000) -ne 'Timeout' -or (Exit-RecoveryDecision $false $false 0) -ne 'Close' -or (Exit-RecoveryDecision $false $true 0) -ne 'Warn'){throw 'Graceful exit safety regression'}
    $fnPause=Join-Path ([IO.Path]::GetTempPath()) ('LAYR-emergency-'+[Guid]::NewGuid().ToString('N'))
    $script:shotHelper=[pscustomobject]@{Count=0}
    $script:shotHelper | Add-Member ScriptMethod Stop {$this.Count++}
    $script:cfg=[pscustomobject]@{ShortcutsEnabled=$true;FunctionRowsEnabled=$true;AdvancedEnabled=$true;AutoProfile=$true;ShortcutRules=@((Rule 45 0 'Clipboard'),(Rule 45 8 'Save'))}
    $script:shortcutEditing=$true;$script:shotWanted=1
    $shotStatus=[pscustomobject]@{Text=''}
    function Save-Config{}
    try{
        Set-Content -LiteralPath $fnPause -Value STOP -Encoding ASCII
        Update-Shot;Update-Shot
        if($script:shotHelper.Count -ne 1 -or $script:cfg.ShortcutsEnabled -or $script:cfg.FunctionRowsEnabled -or $script:cfg.AdvancedEnabled -or $script:cfg.AutoProfile -or $script:cfg.ShortcutRules.Count -ne 2){throw 'Emergency marker did not stop all shortcut engines while retaining the two rules'}
        Write-Host 'Graceful exit decisions and emergency pause of all shortcut engines passed (mocked UI).'
    }finally{Remove-Item -LiteralPath $fnPause -Force;$script:shotHelper=$null;$script:shortcutEditing=$false}
}

# Exercise the real installer backup function against a realistic v3.5.4 configuration.
$installTokens=$null;$installErrors=$null
$installAst=[System.Management.Automation.Language.Parser]::ParseFile((Join-Path $src 'Install.ps1'),[ref]$installTokens,[ref]$installErrors)
$backupFn=$installAst.Find({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Backup-ExistingSettings'},$true)
. ([scriptblock]::Create($backupFn.Extent.Text))
$upgradeDir=Join-Path ([IO.Path]::GetTempPath()) ('LAYR-upgrade-'+[Guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $upgradeDir
try{
    if(Backup-ExistingSettings $upgradeDir){throw 'Clean installation unexpectedly created backup'}
    $old=Join-Path $upgradeDir 'settings.json'
    $sample='{"Internal":"ACPI","External":"USB","ShortcutsEnabled":true,"ShortcutRules":[{"Key":45,"Modifiers":0,"Action":"Clipboard"},{"Key":45,"Modifiers":8,"Action":"Save"}],"ActiveProfile":"p","Profiles":[{"Id":"p","Name":"Personal"}],"Theme":"Dark","Startup":true}'
    [IO.File]::WriteAllText($old,$sample,[Text.Encoding]::UTF8)
    $original=(Get-FileHash -LiteralPath $old).Hash
    $backup1=Backup-ExistingSettings $upgradeDir
    $backup2=Backup-ExistingSettings $upgradeDir
    if($backup1 -eq $backup2 -or (Get-FileHash -LiteralPath $backup1).Hash -ne $original -or (Get-FileHash -LiteralPath $backup2).Hash -ne $original -or (Get-FileHash -LiteralPath $old).Hash -ne $original){throw 'Upgrade changed settings or backup bytes'}
    Write-Host 'Upgrade backup test passed: byte-for-byte original settings preserved, distinct backups.'
}finally{Remove-Item -LiteralPath $upgradeDir -Recurse -Force}


# Verify the actual installation mutex against a competing PowerShell runspace.
$lockFn=$installAst.Find({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Enter-InstallLock'},$true)
. ([scriptblock]::Create($lockFn.Extent.Text))
$lockName='Local\LAYR-test-'+[Guid]::NewGuid().ToString('N')
$lock=Enter-InstallLock $lockName
try{
    # A separate Windows process has independent mutex ownership. Exit 42 only for the expected contention error.
    $child=$lockFn.Extent.Text+"`n"+'$ErrorActionPreference="Stop";try{$m=Enter-InstallLock "'+$lockName+'";$m.ReleaseMutex();$m.Dispose();exit 2}catch{if($_.Exception.Message -like "LAYR *"){exit 42};Write-Host $_.Exception.Message;exit 3}'
    $encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($child))
    $powershellExe=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    & $powershellExe -NoProfile -NonInteractive -EncodedCommand $encoded
    if($LASTEXITCODE -ne 42){throw "Concurrent installer was not rejected as expected (child exit $LASTEXITCODE)"}
}finally{$lock.ReleaseMutex();$lock.Dispose()}
$after=Enter-InstallLock $lockName
$after.ReleaseMutex();$after.Dispose()
Write-Host 'Installation mutual exclusion and release passed (isolated named mutex, no files installed).'

# Exercise real staged publication and rollback against a disposable directory, never Program Files.
& {
    foreach($name in @('Program-FileNames','Assert-RegularFile','Copy-VerifiedFile','Replace-ProgramFile','Restore-ProgramFiles','Publish-ProgramFiles')){
        $definition=$installAst.Find({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
        . ([scriptblock]::Create($definition.Extent.Text))
    }
    $root=Join-Path ([IO.Path]::GetTempPath()) ('LAYR-publish-'+[Guid]::NewGuid().ToString('N'))
    $null=New-Item -ItemType Directory -Path $root
    try{
        $names=@(Program-FileNames)
        foreach($name in $names){[IO.File]::WriteAllText((Join-Path $root $name),"old:$name")}
        $settings=Join-Path $root 'settings.json';$driver=Join-Path $root 'interception.dll'
        [IO.File]::WriteAllText($settings,'settings-preserved');[IO.File]::WriteAllText($driver,'driver-preserved')
        $marker=Join-Path $root 'install-in-progress.flag'
        foreach($scenario in @('missing','locked','success')){
            $stage=Join-Path $root ('stage-'+$scenario);$null=New-Item -ItemType Directory -Path $stage
            $payload=Join-Path $stage 'payload';$null=New-Item -ItemType Directory -Path $payload
            $null=New-Item -ItemType Directory -Path (Join-Path $stage 'previous')
            foreach($name in $names){[IO.File]::WriteAllText((Join-Path $payload $name),"new:$name")}
            $locked=$null;$failed=$false;$expected='old'
            try{
                if($scenario -eq 'missing'){Remove-Item -LiteralPath (Join-Path $payload 'Guide.txt')}
                if($scenario -eq 'locked'){
                    # The main script is published first; the next file is readable but cannot be replaced.
                    $locked=[IO.File]::Open((Join-Path $root 'DeviceProbe.cs'),[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
                }
                try{Publish-ProgramFiles $root $stage}catch{$failed=$true;if($scenario -eq 'success'){throw};if($scenario -eq 'locked' -and $_.Exception.Message -notmatch '已還原'){throw 'File lock did not exercise verified rollback'}}
                if($scenario -eq 'success'){
                    if($failed -or !(Test-Path -LiteralPath $marker)){throw 'Successful publication did not hold incomplete-install marker through registration'}
                    $expected='new';Remove-Item -LiteralPath $marker
                }elseif(!$failed -or (Test-Path -LiteralPath $marker)){throw 'Failed publication did not restore previous program files safely'}
            }finally{if($locked){$locked.Dispose()}}
            foreach($name in $names){if([IO.File]::ReadAllText((Join-Path $root $name)) -ne "${expected}:$name"){throw "Rollback/publication mismatch: $scenario $name"}}
            if([IO.File]::ReadAllText($settings) -ne 'settings-preserved' -or [IO.File]::ReadAllText($driver) -ne 'driver-preserved'){throw 'Program publication changed settings or driver'}
        }
        Write-Host 'Staged file publication, missing payload rejection, locked file rollback and settings/driver isolation passed.'
    }finally{Remove-Item -LiteralPath $root -Recurse -Force}
}

# Check the actual all-or-nothing activation orchestrator and a real temporary OS registration collision.
& {
    $appAst=[System.Management.Automation.Language.Parser]::ParseInput($code,[ref]$tokens,[ref]$errors)
    $definition=$appAst.Find({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Activate-ShortcutSet'},$true)
    . ([scriptblock]::Create($definition.Extent.Text))
    foreach($phase in @('normal','function','advanced','none')){
        $helper=[pscustomobject]@{Fail=$phase;Normal=0;Fn=0;Adv=0;Stopped=0;LastReport='mock failure'}
        $helper|Add-Member ScriptMethod ActivateRules {param($r) $this.Normal++;return $this.Fail -ne 'normal'}
        $helper|Add-Member ScriptMethod ActivateFunctionRows {param($r,$n) $this.Fn++;return $this.Fail -ne 'function'}
        $helper|Add-Member ScriptMethod ActivateAdvanced {param($r,$n,$f) $this.Adv++;return $this.Fail -ne 'advanced'}
        $helper|Add-Member ScriptMethod Stop {$this.Stopped++}
        $outcome=Activate-ShortcutSet $helper @(1) @(2) @(3)
        if($phase -eq 'none'){if(!$outcome.OK -or $helper.Stopped -ne 0 -or $helper.Adv -ne 1){throw 'Successful activation stopped rules'}}
        elseif($outcome.OK -or $helper.Stopped -ne 1 -or ($phase -eq 'normal' -and $helper.Fn -ne 0) -or ($phase -eq 'function' -and $helper.Adv -ne 0)){throw "Partial shortcut activation: $phase"}
    }
    $owner=New-Object KeySwitch21.HotkeyWindow;$attempt=New-Object KeySwitch21.HotkeyWindow
    try{
        # Reserved only briefly on the isolated CI desktop, no hook or action invocation.
        $held=Rule 119 15 'Mute';$free=Rule 118 15 'Mute'
        if(!$owner.ActivateRules([KeySwitch21.ShortcutRule[]]@($held))){throw 'Temporary conflict fixture could not register'}
        $outcome=Activate-ShortcutSet $attempt ([KeySwitch21.ShortcutRule[]]@($free,$held)) @() @()
        if($outcome.OK -or $attempt.ActiveCount -ne 0){throw 'A partially registered global hotkey was left active'}
        if(!$attempt.ActivateRules([KeySwitch21.ShortcutRule[]]@($free))){throw 'Released hotkey remained registered'}
        Write-Host 'Shortcut activation rollback passed (mocked failures plus real temporary OS hotkey collision; no hooks or actions).'
    }finally{$attempt.Dispose();$owner.Dispose()}
}

# Verify unreadable settings never get replaced silently and that stale scans cannot re-arm.
& {
    $appAst=[System.Management.Automation.Language.Parser]::ParseInput($code,[ref]$tokens,[ref]$errors)
    foreach($name in @('Read-StartupConfig','Observation-AgeMs','Invalidate-ShotProof','Update-Shot')){
        $definition=$appAst.Find({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
        . ([scriptblock]::Create($definition.Extent.Text))
    }
    $file=Join-Path ([IO.Path]::GetTempPath()) ('LAYR-settings-'+[Guid]::NewGuid().ToString('N')+'.json')
    try{
        if(Read-StartupConfig $file){throw 'Missing settings should be first launch'}
        [IO.File]::WriteAllText($file,'{"ShortcutsEnabled":true,"ShortcutRules":[]}')
        $data=Read-StartupConfig $file
        if(!$data.ShortcutsEnabled){throw 'Valid settings rejected'}
        foreach($bad in @('','null','[]','[{"ok":true}]','{"x":','"text"')){
            [IO.File]::WriteAllText($file,$bad)
            $hash=(Get-FileHash -LiteralPath $file).Hash;$rejected=$false
            try{$null=Read-StartupConfig $file}catch{$rejected=$true}
            if(!$rejected -or (Get-FileHash -LiteralPath $file).Hash -ne $hash){throw 'Invalid settings accepted or overwritten'}
        }
        [IO.File]::WriteAllText($file,(' '*1048577))
        $rejected=$false;try{$null=Read-StartupConfig $file}catch{$rejected=$true}
        if(!$rejected){throw 'Oversized settings accepted'}
        $frequency=[Diagnostics.Stopwatch]::Frequency
        if((Observation-AgeMs $frequency (3*$frequency)) -ne 2000 -or
           ![double]::IsPositiveInfinity((Observation-AgeMs 0 $frequency)) -or
           ![double]::IsPositiveInfinity((Observation-AgeMs (2*$frequency) $frequency))){throw 'Monotonic observation age regression'}
        $script:shotTask=[pscustomobject]@{IsCompleted=$false}
        $script:shotTaskId='old';$script:shotConnected=$true;$script:shotLastChecked=$frequency
        $script:shotBluetoothContainer=[Guid]::NewGuid()
        $script:shotHelper=[pscustomobject]@{Count=0}
        $script:shotHelper|Add-Member ScriptMethod Stop {$this.Count++}
        $script:cfg=[pscustomobject]@{AutoProfile=$true;ShotOnlyUSB=$true}
        $script:deviceWatch=[pscustomobject]@{Serial=2}
        $script:lastDeviceSerial=1;$script:shotWanted=1;$script:shortcutEditing=$false
        $fnPause=$file+'.not-present'
        Update-Shot
        if($script:shotTaskId -or $script:shotConnected -or $script:shotLastChecked -ne 0 -or
           $script:shotBluetoothContainer -ne [Guid]::Empty -or !$script:shotTask -or $script:shotHelper.Count -ne 1){throw 'Device change did not invalidate prior proof before rearming'}
        Write-Host 'Malformed/oversized settings preserved, monotonic scan freshness and pending device-change safety gate passed.'
    }finally{Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue;$script:shotHelper=$null;$script:shotTask=$null;$script:deviceWatch=$null}
}

# Function-row calibration validation. No native keyboard hooks are installed by these tests.
function FnRule([uint32]$key,[uint32]$returnKey,[string]$action){
    $r=New-Object KeySwitch21.FunctionRowRule
    $r.Key=$key;$r.ReturnKey=$returnKey;$r.Action=$action
    return $r
}
[KeySwitch21.FunctionRowRule[]]$fnRowsTest=@((FnRule 112 173 'Mute'),(FnRule 113 174 'VolumeDown'),(FnRule 123 135 'BrightnessUp'))
if([KeySwitch21.HotkeyWindow]::ValidateFunctionRows($fnRowsTest,$normal)){throw 'Valid calibrated function rows rejected'}
if(![KeySwitch21.HotkeyWindow]::ValidateFunctionRows([KeySwitch21.FunctionRowRule[]]@((FnRule 112 112 'Mute')),$normal)){throw 'Identical physical and Fn output accepted'}
if(![KeySwitch21.HotkeyWindow]::ValidateFunctionRows([KeySwitch21.FunctionRowRule[]]@((FnRule 112 65 'Mute')),$normal)){throw 'Typing key accepted as return key'}
if(![KeySwitch21.HotkeyWindow]::ValidateFunctionRows([KeySwitch21.FunctionRowRule[]]@((FnRule 112 173 'Mute'),(FnRule 113 173 'VolumeDown')),$normal)){throw 'Duplicate return key accepted'}
if(![KeySwitch21.HotkeyWindow]::ValidateFunctionRows([KeySwitch21.FunctionRowRule[]]@((FnRule 112 173 'Mute'),(FnRule 112 174 'VolumeDown')),$normal)){throw 'Duplicate F key accepted'}
if(![KeySwitch21.HotkeyWindow]::ValidateFunctionRows($fnRowsTest,[KeySwitch21.ShortcutRule[]]@((Rule 173 0 'Mute')))){throw 'Ordinary media rule collision accepted'}
if(![KeySwitch21.HotkeyWindow]::ValidateFunctionRows($fnRowsTest,[KeySwitch21.ShortcutRule[]]@((Rule 112 0 'Save')))){throw 'Ordinary F key collision accepted'}
if([KeySwitch21.HotkeyWindow]::ValidateFunctionRows($fnRowsTest,[KeySwitch21.ShortcutRule[]]@((Rule 112 2 'Save')))){throw 'Modified F key incorrectly rejected'}
if(![KeySwitch21.HotkeyWindow]::FunctionHookDecision(112,0,$false,$true)){throw 'Physical mapped F key not recognized'}
if([KeySwitch21.HotkeyWindow]::FunctionHookDecision(112,16,$false,$true) -or [KeySwitch21.HotkeyWindow]::FunctionHookDecision(112,2,$false,$true) -or
   [KeySwitch21.HotkeyWindow]::FunctionHookDecision(112,32,$false,$true) -or [KeySwitch21.HotkeyWindow]::FunctionHookDecision(112,0,$true,$true) -or
   [KeySwitch21.HotkeyWindow]::FunctionHookDecision(65,0,$false,$true) -or [KeySwitch21.HotkeyWindow]::FunctionHookDecision(112,0,$false,$false)){throw 'Function hook safety gate regression'}
$normalFirst=[KeySwitch21.HotkeyWindow]::CalibrateFunctionRow(112,181,'Mute')
$mediaFirst=[KeySwitch21.HotkeyWindow]::CalibrateFunctionRow(181,112,'Mute')
if(!$normalFirst -or $normalFirst.MediaFirst -or !$mediaFirst -or !$mediaFirst.MediaFirst -or $mediaFirst.Key -ne 112 -or $mediaFirst.ReturnKey -ne 181){throw 'Fn direction calibration failed'}
if((([KeySwitch21.HotkeyWindow]::FunctionInterceptKeys($mediaFirst)) -join ',') -ne '181' -or [KeySwitch21.HotkeyWindow]::FunctionActionKey($mediaFirst) -ne 181){throw 'Media-first calibration must leave genuine F1 untouched'}
if((([KeySwitch21.HotkeyWindow]::FunctionInterceptKeys($normalFirst)) -join ',') -ne '112,181'){throw 'Legacy Fn inversion routing changed'}
if([KeySwitch21.HotkeyWindow]::CalibrateFunctionRow(112,112,'Mute') -or [KeySwitch21.HotkeyWindow]::CalibrateFunctionRow(0,112,'Mute') -or [KeySwitch21.HotkeyWindow]::CalibrateFunctionRow(181,182,'Mute')){throw 'Ambiguous Fn output incorrectly accepted'}
Write-Host 'Both Fn keyboard directions, media-first true F-key passthrough, collision and injection safety checks passed (no hooks installed).'
$fnApp=[KeySwitch21.HotkeyWindow]::CalibrateFunctionRow(181,112,'LaunchApp','SpotifyAB.SpotifyMusic_zpdnekdrzrea0!Spotify')
if(!$fnApp -or !$fnApp.MediaFirst -or $fnApp.Payload -notmatch 'Spotify' -or [KeySwitch21.HotkeyWindow]::ValidateFunctionRows([KeySwitch21.FunctionRowRule[]]@($fnApp),$normal)){throw 'Fn installed-app action rejected'}
if([KeySwitch21.HotkeyWindow]::CalibrateFunctionRow(112,181,'LaunchApp','https://example.com') -or [KeySwitch21.HotkeyWindow]::CalibrateFunctionRow(112,181,'Mute','cmd.exe')){throw 'Fn app action accepted unsafe identity or unexpected payload'}




# Advanced gestures and app scope: no hooks, actual hotkeys or process launches.
function AdvancedRuleTest([uint32]$key,[uint32]$mods,[string]$gesture,[string]$action,[string]$payload,[string]$scope){
    $r=New-Object KeySwitch21.AdvancedRule
    $r.Key=$key;$r.Modifiers=$mods;$r.Gesture=$gesture;$r.Action=$action;$r.Payload=$payload;$r.Scope=$scope;return $r
}
[KeySwitch21.AdvancedRule[]]$arules=@((AdvancedRuleTest 114 0 'Double' 'VolumeUp' '' 'notepad.exe'),(AdvancedRuleTest 114 0 'Hold' 'Text' 'hello' 'calc.exe'))
if([KeySwitch21.HotkeyWindow]::ValidateAdvanced($arules,$normal,$fnRowsTest)){throw 'Disjoint app scopes rejected'}
if(![KeySwitch21.HotkeyWindow]::ValidateAdvanced([KeySwitch21.AdvancedRule[]]@((AdvancedRuleTest 65 0 'Press' 'Save' '' '')),$normal,$fnRowsTest)){throw 'Bare typing key accepted'}
if(![KeySwitch21.HotkeyWindow]::ValidateAdvanced([KeySwitch21.AdvancedRule[]]@((AdvancedRuleTest 45 0 'Double' 'Save' '' '')),$normal,$fnRowsTest)){throw 'Ordinary hotkey collision accepted'}
if(![KeySwitch21.HotkeyWindow]::ValidateAdvanced([KeySwitch21.AdvancedRule[]]@((AdvancedRuleTest 112 0 'Hold' 'Save' '' '')),$normal,$fnRowsTest)){throw 'Fn collision accepted'}
if(![KeySwitch21.HotkeyWindow]::ValidateAdvanced([KeySwitch21.AdvancedRule[]]@((AdvancedRuleTest 114 0 'Press' 'Macro' 'Save;cmd.exe' '')),$normal,$fnRowsTest)){throw 'Arbitrary macro command accepted'}
if(![KeySwitch21.HotkeyWindow]::ValidateAdvanced([KeySwitch21.AdvancedRule[]]@((AdvancedRuleTest 114 0 'Press' 'Launch' 'https://example.com' '')),$normal,$fnRowsTest)){throw 'Remote launch accepted'}
if(![KeySwitch21.HotkeyWindow]::ValidLaunchPath('C:\Program Files\Valid App\app.exe')){throw 'Local launch path rejected'}
# Installed apps use opaque AppsFolder IDs, not arbitrary executable paths or commands.
$spotifyId='SpotifyAB.SpotifyMusic_zpdnekdrzrea0!Spotify'
if(![KeySwitch21.HotkeyWindow]::ValidAppId($spotifyId) -or ![KeySwitch21.HotkeyWindow]::ValidAppId('Microsoft.AutoGenerated.{01234567-89AB-CDEF-0123-456789ABCDEF}')){throw 'Installed app ID rejected'}
foreach($badId in @('https://example.com','shell:AppsFolder\anything','C:\Windows\cmd.exe','app;cmd.exe','app & calc',' app',('app' + [char]10))){
  if([KeySwitch21.HotkeyWindow]::ValidAppId($badId)){throw 'Unsafe installed app ID accepted'}
}
if([KeySwitch21.HotkeyWindow]::ValidateAdvanced([KeySwitch21.AdvancedRule[]]@((AdvancedRuleTest 181 0 'Press' 'LaunchApp' $spotifyId '')),$normal,$fnRowsTest)){throw 'Media key installed app rule rejected'}
if(![KeySwitch21.HotkeyWindow]::ValidateAdvanced([KeySwitch21.AdvancedRule[]]@((AdvancedRuleTest 181 0 'Press' 'LaunchApp' 'https://example.com' '')),$normal,$fnRowsTest)){throw 'Unsafe app rule accepted'}
$apps=@()
foreach($record in @(@('Spotify',$spotifyId),@('Spotify duplicate',$spotifyId),@('Chrome','Chrome'),@('Invalid','https://example.com'))){
  $item=New-Object KeySwitch21.InstalledAppInfo;$item.Name=$record[0];$item.Id=$record[1];$apps+=$item
}
$filtered=@([KeySwitch21.HotkeyWindow]::FilterInstalledApps([KeySwitch21.InstalledAppInfo[]]$apps,'spot'))
if($filtered.Count -ne 1 -or $filtered[0].Id -ne $spotifyId -or @([KeySwitch21.HotkeyWindow]::FilterInstalledApps([KeySwitch21.InstalledAppInfo[]]$apps,'')).Count -ne 2){throw 'Installed app search, deduplication or safety regression'}
Write-Host 'Installed application search, opaque identity and media key rule checks passed (synthetic; no app launch).'

if([KeySwitch21.HotkeyWindow]::ValidLaunchPath('C:\Windows\..\app.exe')){throw 'Non-canonical launch path accepted'}
if(![KeySwitch21.HotkeyWindow]::ScopeMatches('notepad.exe','NOTEPAD.EXE') -or [KeySwitch21.HotkeyWindow]::ScopeMatches('notepad.exe','calc.exe')){throw 'Foreground matching regression'}
$gestureTest=New-Object KeySwitch21.GestureState
if($gestureTest.Press('Double',0) -or !$gestureTest.Press('Double',400) -or $gestureTest.Press('Double',600)){throw 'Double trigger regression'}
$gestureTest=New-Object KeySwitch21.GestureState
if($gestureTest.Press('Hold',0) -or $gestureTest.Tick('Hold',649,$true) -or !$gestureTest.Tick('Hold',650,$true) -or $gestureTest.Tick('Hold',850,$true)){throw 'Hold trigger regression'}
$gestureTest=New-Object KeySwitch21.GestureState
[void]$gestureTest.Press('Hold',0);[void]$gestureTest.Tick('Hold',100,$false)
if($gestureTest.Tick('Hold',750,$true)){throw 'Released hold triggered'}
$json='[{"tag_name":"v3.1.0-beta","draft":false},{"tag_name":"v3.5.0-beta","draft":false},{"tag_name":"v9.0.0","draft":true},{"tag_name":"nonsense","draft":false}]'
if([KeySwitch21.ReleaseCheck]::ParseLatest($json) -ne 'v3.5.0-beta'){throw 'Update parser regression'}
# Exact trusted update asset, digest, size; no download or executable launch.
$digest=('a'*64)
$asset=[pscustomobject]@{name='LAYR-Setup-v9.1.2-x64.exe';browser_download_url='https://github.com/s10102125/LAYR/releases/download/v9.1.2-beta/LAYR-Setup-v9.1.2-x64.exe';digest=('sha256:'+$digest);size=12345;state='uploaded'}
$release=[pscustomobject]@{tag_name='v9.1.2-beta';draft=$false;assets=@($asset)}
$releaseJson=@($release) | ConvertTo-Json -Depth 8 -Compress
# Pipeline serialization collapses a singleton; force release-list JSON.
$releaseJson='['+($release | ConvertTo-Json -Depth 8 -Compress)+']'
$parsed=[KeySwitch21.ReleaseCheck]::ParseRelease($releaseJson)
if($parsed.Version -ne $release.tag_name -or $parsed.DownloadUrl -ne $asset.browser_download_url -or $parsed.Sha256 -ne $digest -or $parsed.Size -ne 12345){throw 'Official update asset incorrectly rejected'}
foreach($mode in @('url','digest','state','size','name')){
    $bad=$releaseJson | ConvertFrom-Json
    switch($mode){
        'url' {$bad.assets[0].browser_download_url='https://example.invalid/Setup.exe'}
        'digest' {$bad.assets[0].digest='sha256:bad'}
        'state' {$bad.assets[0].state='new'}
        'size' {$bad.assets[0].size=999999999}
        'name' {$bad.assets[0].name='other.exe'}
    }
    $badJson='['+($bad | ConvertTo-Json -Depth 8 -Compress)+']'
    if([KeySwitch21.ReleaseCheck]::ParseRelease($badJson).DownloadUrl){throw "Unsafe update asset accepted: $mode"}
}
$hashFile=Join-Path ([IO.Path]::GetTempPath()) ('LAYR-update-test-'+[Guid]::NewGuid().ToString('N'))
try{
    [IO.File]::WriteAllBytes($hashFile,[byte[]]@(1,3,5,7))
    $actual=(Get-FileHash -LiteralPath $hashFile -Algorithm SHA256).Hash
    if(![KeySwitch21.ReleaseCheck]::VerifyFile($hashFile,4,$actual) -or [KeySwitch21.ReleaseCheck]::VerifyFile($hashFile,3,$actual) -or [KeySwitch21.ReleaseCheck]::VerifyFile($hashFile,4,$digest)){throw 'Download hash/size verifier regression'}
    [IO.File]::WriteAllBytes($hashFile,[byte[]]@(1,3,5,8))
    if([KeySwitch21.ReleaseCheck]::VerifyFile($hashFile,4,$actual)){throw 'Tampered file accepted'}
}finally{Remove-Item -LiteralPath $hashFile -Force}
Write-Host 'Advanced rules, gesture timing, application scope, update asset allowlist and local SHA-256 verification passed.' 
 
# Build the actual Studio controls without running the application or installing any hook.
# Isolate variables by executing in a child script scope.
& {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $f=New-Object Windows.Forms.Form;$f.Font=New-Object Drawing.Font('Segoe UI',10)
    $menu=New-Object Windows.Forms.ContextMenuStrip;$mStudio=$menu.Items.Add('Studio')
    $bStudio=New-Object Windows.Forms.Button
    $in=New-Object Windows.Forms.ComboBox;$ex=New-Object Windows.Forms.ComboBox
    $dir=[IO.Path]::GetTempPath();$fnPause=Join-Path $dir ('KeyRelay-test-'+[Guid]::NewGuid().ToString('N'))
    $baseColor=[Drawing.Color]::White;$surface=[Drawing.Color]::White;$ink=[Drawing.Color]::Black
    $script:shotHelper=$true;$script:probeReady=$false;$script:btAvailable=$false
    $script:cfg=[pscustomobject]@{ShortcutRules=@((Rule 45 0 'Clipboard'));FunctionRows=@();AdvancedRules=@();ShortcutsEnabled=$true;FunctionRowsEnabled=$false;AdvancedEnabled=$false;ShotOnlyUSB=$false;ShotReceiver='';Profiles=@();ActiveProfile='';DefaultProfile='';AutoProfile=$false;Theme='System';Language='en-US';AutoUpdate=$false;CaptureNotices=$true;ConnectionNotices=$true;CaptureFolder='';OnboardingSeen=$true}
    $script:shortcutActions=[ordered]@{'Screenshot'='Clipboard';'Save PNG'='Save'}
    function Save-Config{if(Get-Command Store-ActiveProfile -ErrorAction SilentlyContinue){Store-ActiveProfile}}
    function Update-Shot{}
    function Style-Button($control,[bool]$configured=$false){$control.FlatStyle='Flat'}
    function State{}
    $studioTokens=$null;$studioErrors=$null
    $astStudio=[System.Management.Automation.Language.Parser]::ParseInput($code,[ref]$studioTokens,[ref]$studioErrors)
    foreach($name in @('Get-ShortcutRules','Clean-AppLabel','Get-FunctionRows','Action-Name','Observation-AgeMs','Get-FittedBounds','Fit-VisibleWindow','Enable-WindowFit','Name-Control')){
      $definition=$astStudio.Find({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
      . ([scriptblock]::Create($definition.Extent.Text))
    }
    $section=[regex]::Match($code,'(?ms)^# Keyboard Studio:.*?(?=^# Bluetooth connection proof\.)')
    if(!$section.Success){throw 'Studio section missing'}
    try{
      . ([scriptblock]::Create($section.Value))
      Refresh-Studio
      if(!$aPick -or !($script:advActions.Values -contains 'LaunchApp')){throw 'Installed app picker UI missing'}
      $aAction.SelectedItem=Advanced-Name 'LaunchApp'
      if(!$aPayload.ReadOnly){throw 'Installed app identity is not read-only'}
      $aAction.SelectedItem=Advanced-Name 'Launch'
      if($aPayload.ReadOnly){throw 'Manual EXE selection unavailable'}
      if(!$studio.AutoScroll -or $studio.FormBorderStyle -ne 'Sizable' -or !$studio.MinimumSize.Equals([Drawing.Size]::Empty)){throw 'Studio window fitting not enabled'}
      $work=[Drawing.Rectangle]::new(-1920,0,1280,680)
      $oversize=[Drawing.Rectangle]::new(-2000,-40,1760,1100)
      if(!(Get-FittedBounds $oversize $work).Equals($work)){throw 'Oversized window not clamped to negative monitor'}
      $small=[Drawing.Rectangle]::new(-1800,30,800,600)
      if(!(Get-FittedBounds $small $work).Equals($small)){throw 'Visible window needlessly changed'}
      $offset=[Drawing.Rectangle]::new(-700,650,800,600)
      if(!(Get-FittedBounds $offset $work).Equals([Drawing.Rectangle]::new(-1440,80,800,600))){throw 'Offscreen window position not clamped'}
      $tab=[Windows.Forms.Keys]::Tab
      if([KeySwitch21.CaptureBox]::NavigationDirection($tab) -ne 1 -or [KeySwitch21.CaptureBox]::NavigationDirection(($tab -bor [Windows.Forms.Keys]::Shift)) -ne -1 -or [KeySwitch21.CaptureBox]::NavigationDirection(($tab -bor [Windows.Forms.Keys]::Control)) -ne 0 -or [KeySwitch21.CaptureBox]::NavigationDirection([Windows.Forms.Keys]::Insert) -ne 0){throw 'Capture Tab navigation classification failed'}
      if(@($script:visualKeyGrid.Values | Where-Object {$_.TabStop}).Count -ne 1){throw 'Visual keyboard initial tab stop count'}
      $first=$script:visualKeyGrid['0,0'];$next=Get-AdjacentVisualKey $first ([Windows.Forms.Keys]::Right)
      if($next.Name -ne 'visualKey_0_1'){throw 'Visual keyboard right navigation failed'}
      $lower=Get-AdjacentVisualKey $script:visualKeyGrid['4,14'] ([Windows.Forms.Keys]::Down)
      if($lower.Name -ne 'visualKey_5_10'){throw 'Visual keyboard shorter row navigation failed'}
      Set-VisualGridTabStop $next
      if(!$next.TabStop -or @($script:visualKeyGrid.Values | Where-Object {$_.TabStop}).Count -ne 1 -or !$testCapture.AccessibleName -or !$pList.AccessibleName){throw 'Visual keyboard focus or accessible labels missing'}
      Write-Host 'Accessible focus navigation, visual keyboard roving tab stop and monitor work-area fitting passed (synthetic geometry/UI controls).'
      $preset=@(New-CapturePair @(Rule 45 0 'Mute';Rule 45 8 'Clipboard';Rule 114 2 'Calculator'))
      if($preset.Count -ne 3 -or @($preset | Where-Object {$_.Key -eq 45 -and $_.Modifiers -eq 0 -and $_.Action -eq 'Clipboard'}).Count -ne 1 -or @($preset | Where-Object {$_.Key -eq 45 -and $_.Modifiers -eq 8 -and $_.Action -eq 'Save'}).Count -ne 1 -or @($preset | Where-Object {$_.Key -eq 114 -and $_.Modifiers -eq 2 -and $_.Action -eq 'Calculator'}).Count -ne 1){throw 'Capture pair preset changed unrelated rules'}
      if([KeySwitch21.HotkeyWindow]::ValidateRules([KeySwitch21.ShortcutRule[]]$preset)){throw 'Capture preset invalid'}
      $nativePreset=@(New-CapturePair $preset 'Snip')
      if($nativePreset.Count -ne 3 -or @($nativePreset | Where-Object {$_.Key -eq 45 -and $_.Modifiers -eq 0 -and $_.Action -eq 'Snip'}).Count -ne 1 -or @($nativePreset | Where-Object {$_.Key -eq 45 -and $_.Modifiers -eq 8 -and $_.Action -eq 'Save'}).Count -ne 1 -or @($nativePreset | Where-Object {$_.Key -eq 114 -and $_.Modifiers -eq 2 -and $_.Action -eq 'Calculator'}).Count -ne 1){throw 'Native capture preset changed unrelated rules'}
      if($pairMenu.Items.Count -ne 2){throw 'Capture modes menu missing'}

      $toast=New-Object KeySwitch21.ScreenshotToast
      try{
          if($toast.ClientSize.Width -lt 320 -or $toast.Controls.Count -lt 5){throw 'Screenshot toast layout failure'}
          $script:toastOpened=0;$script:toastRecovered=0
          $openAction=[Action]{$script:toastOpened++};$recoverAction=[Action]{$script:toastRecovered++}
          $toast.PresentStatus('鍵盤切換','已確認','成功',$openAction,$null)
          $openButton=@($toast.Controls | Where-Object {$_.Text -eq '開啟 LAYR'})[0]
          if(!$openButton.Visible){throw 'Status open action missing'}
          $openButton.PerformClick()
          if($script:toastOpened -ne 1 -or $script:toastRecovered -ne 0){throw 'Status open action did not route'}
          $toast.PresentStatus('鍵盤切換','恢復未確認','警告',$openAction,$recoverAction)
          $recoverButton=@($toast.Controls | Where-Object {$_.Text -eq '恢復內建鍵盤'})[0]
          if(!$recoverButton.Visible){throw 'Status recovery action missing'}
          $recoverButton.PerformClick()
          if($script:toastRecovered -ne 1 -or $script:toastOpened -ne 1){throw 'Recovery action did not route'}
          $toast.ActivateRecovery();$toast.ActivatePrimary()
          if($script:toastRecovered -ne 1 -or $script:toastOpened -ne 1){throw 'Dismissed action survived'}
          $toast.PresentStatus('鍵盤切換','已確認','成功',$openAction,$null)
          $toast.ActivatePrimary()
          if($script:toastOpened -ne 2 -or $script:toastRecovered -ne 1){throw 'Notification body routing failed'}
          $toast.Present($false,$false,$null,'test',$null)
          $toast.ActivateRecovery();$toast.ActivatePrimary()
          if($script:toastRecovered -ne 1 -or $script:toastOpened -ne 2){throw 'Screenshot reused keyboard actions'}
      }finally{$toast.Dispose()}
      Write-Host 'Keyboard notice actual open/recover button and body callbacks, one-shot dismissal and screenshot isolation passed.'
      Write-Host 'Screenshot preset and non-activating toast controls verified.'
      if($tabs.TabPages.Count -ne 7 -or $script:keyButtons.Count -lt 75 -or $vList.Items.Count -ne 1 -or $pList.Items.Count -ne 1){throw 'Studio layout or migration failed'}
      if($tabs.TabPages[0] -ne $quickTab -or !$qAdd -or !$qFn -or !$qPair -or !$qeSave -or $qList.Items.Count -ne 1){throw 'Quick setup landing missing'}
      $quickStart=[pscustomobject]@{ShortcutRules=@((Rule 45 0 'Clipboard'),(Rule 45 8 'Save'));FunctionRows=@();AdvancedRules=@();ShortcutsEnabled=$true;FunctionRowsEnabled=$false;AdvancedEnabled=$false}
      $quickApp=New-QuickPlan $quickStart 'Shortcut' 181 0 0 'LaunchApp' 'SpotifyAB.SpotifyMusic_zpdnekdrzrea0!Spotify' 'Spotify'
      if(!$quickApp.AdvancedEnabled -or $quickApp.AdvancedRules.Count -ne 1 -or $quickApp.AdvancedRules[0].AppName -ne 'Spotify' -or $quickApp.ShortcutRules.Count -ne 2 -or $quickStart.AdvancedRules.Count){throw 'Quick app mapping mutated original or lost screenshot pair'}
      $quickFn=New-QuickPlan $quickStart 'Fn' 181 0 112 'LaunchApp' 'SpotifyAB.SpotifyMusic_zpdnekdrzrea0!Spotify' 'Spotify'
      if(!$quickFn.FunctionRowsEnabled -or !$quickFn.FunctionRows[0].MediaFirst -or $quickFn.FunctionRows[0].Key -ne 112 -or $quickFn.FunctionRows[0].AppName -ne 'Spotify' -or $quickStart.FunctionRows.Count){throw 'Quick Fn media-first/app plan regression'}
      $quickReedit=New-QuickPlan $quickFn 'Fn' 181 0 112 'Mute' ''
      if(!$quickReedit.Replace -or $quickReedit.FunctionRows.Count -ne 1 -or $quickReedit.FunctionRows[0].Action -ne 'Mute' -or $quickFn.FunctionRows[0].Action -ne 'LaunchApp'){throw 'Quick Fn edit needed recalibration or mutated original'}
      $quickReplace=New-QuickPlan $quickStart 'Shortcut' 45 0 0 'Snip' ''
      if(!$quickReplace.Replace -or $quickReplace.ShortcutRules.Count -ne 2 -or $quickReplace.ShortcutRules[0].Modifiers -ne 8){throw 'Quick normal replacement lost companion screenshot rule'}
      foreach($case in @('badKey','sameFn','conflict','badApp')){
        $rejected=$false
        try{switch($case){
          'badKey'{$null=New-QuickPlan $quickStart 'Shortcut' 65 0 0 'Mute' ''}
          'sameFn'{$null=New-QuickPlan $quickStart 'Fn' 112 0 112 'Mute' ''}
          'conflict'{$null=New-QuickPlan $quickApp 'Fn' 181 0 112 'Mute' ''}
          'badApp'{$null=New-QuickPlan $quickStart 'Shortcut' 181 0 0 'LaunchApp' 'https://example.com'}
        }}catch{$rejected=$true}
        if(!$rejected){throw "Quick invalid plan accepted: $case"}
      }
      $qsBefore=Normal-RuleSignature $script:cfg.ShortcutRules
      $script:qeInitializing=$true;$script:qeKind='Fn';$script:qeProbeOk=$true;$qeKey.SetCapture(181,0);$qeOther.SetCapture(112,0);$qeAction.SelectedIndex=0;$script:qeInitializing=$false
      Refresh-QuickEditor
      if(!$qeSave.Enabled -or $qePreview.Text -notmatch 'Fn \+ F1' -or (Normal-RuleSignature $script:cfg.ShortcutRules) -cne $qsBefore){throw 'Quick Fn live preview incorrect or mutated original'}
      $qeOther.SetCapture(181,0);Refresh-QuickEditor
      if($qeSave.Enabled){throw 'Quick editor enabled Save without different Fn outputs'}
      Write-Host 'Quick setup controls, app selection plan, saved Fn action edit, screenshot pair preservation, conflict/ambiguity gates and non-mutating preview passed (no hooks or app launch).'
      # Search is literal; filtered list mutations target original identities, not row numbers.
      if(!(Test-RuleSearch 'Win + Insert Save PNG' 'win ins save') -or (Test-RuleSearch 'Win + Insert' '*')){throw 'Literal shortcut search failed'}
      $initialRules=@(Get-ShortcutRules $script:cfg.ShortcutRules)
      Save-VisualRules @((Rule 45 0 'Clipboard'),(Rule 45 8 'Save'),(Rule 114 0 'Clipboard')) $false
      $vSearch.Text='win ins'
      if($vList.Items.Count -ne 1 -or $vCount.Text -ne '1 / 3'){throw 'Ordinary filter count incorrect'}
      $vList.SelectedIndex=0
      if((Get-SelectedVisualRule).Modifiers -ne 8){throw 'Filtered ordinary selection mapped to wrong chord'}
      Copy-VisualDraft
      if($vCapture.CapturedKey -ne 0 -or $vActions.SelectedItem -ne 'Save PNG' -or $script:cfg.ShortcutRules.Count -ne 3){throw 'Ordinary duplication saved an unwanted change'}
      $vList.SelectedIndex=0;Remove-VisualRule
      if($script:cfg.ShortcutRules.Count -ne 2 -or @($script:cfg.ShortcutRules | Where-Object {$_.Modifiers -eq 8}).Count -ne 0 -or !$vUndo.Enabled){throw 'Filtered ordinary removal targeted wrong rule or undo unavailable'}
      try{
        Set-Content -LiteralPath $fnPause -Value 'STOP' -Encoding ASCII
        Undo-VisualRules
        if($script:cfg.ShortcutRules.Count -ne 3 -or $script:cfg.ShortcutsEnabled -or !(Test-Path -LiteralPath $fnPause) -or $vUndo.Enabled){throw 'Ordinary undo altered pause or failed to restore'}
      }finally{Remove-Item -LiteralPath $fnPause -ErrorAction SilentlyContinue}
      $vList.SelectedIndex=0;Remove-VisualRule
      $previousProfile=$script:cfg.ActiveProfile
      try{$script:cfg.ActiveProfile='other-profile';if(Test-VisualUndo){throw 'Cross-profile undo accepted'}}finally{$script:cfg.ActiveProfile=$previousProfile}
      # A newly introduced rule collision must reject reinstating the deleted rule.
      $script:cfg.AdvancedRules=@((AdvancedRuleTest 45 8 'Press' 'Save' '' ''))
      $rejected=$false;try{Undo-VisualRules}catch{$rejected=$true}
      if(!$rejected -or $script:cfg.ShortcutRules.Count -ne 2){throw 'Undo accepted a newly conflicting rule'}
      $script:cfg.AdvancedRules=@()
      Save-VisualRules $initialRules $true $false
      $vSearch.Clear()
      $script:editAdv=@((AdvancedRuleTest 114 0 'Double' 'Save' '' 'notepad.exe'),(AdvancedRuleTest 115 0 'Press' 'Text' 'private example' 'calc.exe'))
      Render-Advanced;$aSearch.Text='private example'
      if($aList.Items.Count -ne 0){throw 'Advanced search exposes private payload'}
      $aSearch.Text='CALC press'
      if($aList.Items.Count -ne 1 -or $aCount.Text -ne '1 / 2'){throw 'Advanced filter count incorrect'}
      $aList.SelectedIndex=0
      if((Get-SelectedAdvancedIndex) -ne 1){throw 'Filtered advanced selection mapped to wrong rule'}
      Copy-AdvancedDraft
      if($aCapture.CapturedKey -ne 0 -or $aPayload.Text -ne 'private example' -or $script:editAdv.Count -ne 2 -or $script:cfg.AdvancedRules.Count -ne 0){throw 'Advanced copy mutated rules'}
      $aList.SelectedIndex=0;$aCapture.SetCapture(116,0);Edit-Advanced $true
      if($script:editAdv[0].Key -ne 114 -or $script:editAdv[1].Key -ne 116 -or !$aUndo.Enabled){throw 'Filtered advanced edit modified wrong rule'}
      Undo-AdvancedDraft
      if($script:editAdv[1].Key -ne 115 -or $aUndo.Enabled){throw 'Advanced undo failed to restore prior draft'}
      $aList.SelectedIndex=0;Remove-AdvancedDraft
      if($script:editAdv.Count -ne 1 -or $script:editAdv[0].Key -ne 114){throw 'Filtered advanced removal targeted wrong rule'}
      Undo-AdvancedDraft
      if($script:editAdv.Count -ne 2 -or $script:cfg.AdvancedRules.Count -ne 0 -or $script:cfg.AdvancedEnabled){throw 'Advanced draft undo persisted or enabled rules'}
      Refresh-Studio
      if($vSearch.Text -or $aSearch.Text -or $vUndo.Enabled -or $aUndo.Enabled){throw 'Rule editor retained stale search/undo on reload'}
      Write-Host 'Filtered rule selection, deletion, editing, copy drafts and isolated one-step undo passed (mocked settings, no hotkeys/actions).'
      # Templates are valid, disabled and never carry device authority.
      foreach($kind in @('Capture','Snip','Media','Work')){
        $template=New-TemplateProfile ('test '+$kind) $kind
        $expected=@{Capture=2;Snip=2;Media=4;Work=3}[$kind]
        if($template.ShortcutRules.Count -ne $expected -or $template.ShortcutsEnabled -or $template.AdvancedEnabled -or $template.FunctionRowsEnabled -or $template.DeviceId -or $template.ShotOnlyUSB -or $template.ShotReceiver){throw "Template unsafe or incomplete: $kind"}
        if([KeySwitch21.HotkeyWindow]::ValidateRules([KeySwitch21.ShortcutRule[]]$template.ShortcutRules)){throw "Template has invalid rule: $kind"}
        if($kind -eq 'Capture' -and ($template.ShortcutRules[0].Action -ne 'Clipboard' -or $template.ShortcutRules[1].Action -ne 'Save')){throw 'Capture template actions incorrect'}
        if($kind -eq 'Snip' -and $template.ShortcutRules[0].Action -ne 'Snip'){throw 'Snip template action incorrect'}
      }
      $profilesBefore=@($script:cfg.Profiles);$activeBefore=$script:cfg.ActiveProfile;$rulesBefore=Normal-RuleSignature $script:cfg.ShortcutRules
      try {
        Set-Content -LiteralPath $fnPause -Value 'STOP' -Encoding ASCII
        Add-TemplateProfile 'Capture' 'Capture template'
        Add-TemplateProfile 'Capture' 'Capture template'
        if($script:cfg.Profiles.Count -ne ($profilesBefore.Count+2) -or $script:cfg.ActiveProfile -ne $activeBefore -or (Normal-RuleSignature $script:cfg.ShortcutRules) -cne $rulesBefore -or !(Test-Path -LiteralPath $fnPause)){throw 'Template changed active rules or emergency state'}
        if($script:cfg.Profiles[-1].Name -ne 'Capture template 2' -or $script:cfg.Profiles[-1].ShortcutsEnabled){throw 'Template collision or enable state regression'}
        Refresh-Overview
        if($oRules.Items.Count -ne 1 -or [string]$oRules.Items[0] -notmatch 'Paused'){throw 'Overview failed to show saved rules and pause flag'}
      }finally{$script:cfg.Profiles=$profilesBefore;Remove-Item -LiteralPath $fnPause -ErrorAction SilentlyContinue;Refresh-Studio}
      $overviewFixture=[pscustomobject]@{ShortcutRules=@((Rule 45 8 'Save'));FunctionRows=@([pscustomobject]@{Key=112;ReturnKey=173;Action='Mute'});AdvancedRules=@((AdvancedRuleTest 114 0 'Press' 'Text' 'PRIVATEPAYLOAD' 'notepad.exe'));ShortcutsEnabled=$true;FunctionRowsEnabled=$false;AdvancedEnabled=$false}
      $overview=@(Get-SavedShortcutOverview $overviewFixture $false)
      if($overview.Count -ne 3 -or ($overview -join ' ') -notmatch 'Win \+ Insert' -or ($overview -join ' ') -notmatch 'Fn' -or ($overview -join ' ') -match 'PRIVATEPAYLOAD'){throw 'Overview missing rule or exposed private payload'}
      $oSearch.Text='no matching rule'
      if($oRules.Items.Count -ne 0 -or $oCount.Text -ne '0 / 1'){throw 'Overview filtering incorrect'}
      $oSearch.Clear()
      # Save/reset preference through the real control logic with a mocked config store.
      $captureTemp=Join-Path ([IO.Path]::GetTempPath()) ('LAYR-location-'+[Guid]::NewGuid().ToString('N'))
      [void](New-Item -ItemType Directory -Path $captureTemp)
      try{
        Set-CaptureFolder $captureTemp
        if($script:cfg.CaptureFolder -ne $captureTemp -or [KeySwitch21.HotkeyWindow]::CustomCaptureFolder -ne $captureTemp -or $oFolder.Text -ne $captureTemp){throw 'Capture preference not applied'}
        $rejected=$false;try{Set-CaptureFolder '..\wrong'}catch{$rejected=$true}
        if(!$rejected -or $script:cfg.CaptureFolder -ne $captureTemp){throw 'Invalid capture preference overwrote current path'}
        Set-CaptureFolder ''
        if($script:cfg.CaptureFolder -or [KeySwitch21.HotkeyWindow]::CustomCaptureFolder){throw 'Capture reset failed'}
      }finally{[KeySwitch21.HotkeyWindow]::CustomCaptureFolder='';Remove-Item -LiteralPath $captureTemp -Recurse -Force}
      Write-Host 'Validated disabled templates, profile isolation, overview filtering/privacy and custom destination preferences.'
      $defaultId=$script:cfg.ActiveProfile
      $profileTest=New-Profile 'Work' $true;$script:cfg.Profiles=@($script:cfg.Profiles)+@($profileTest)
      Switch-Profile $profileTest.Id
      if($script:cfg.ActiveProfile -ne $profileTest.Id -or @($script:cfg.ShortcutRules).Count -ne 1){throw 'Profile clone/switch failed'}
      $script:cfg.ShortcutRules=@();Save-Config;Switch-Profile $defaultId
      if(@($script:cfg.ShortcutRules).Count -ne 1){throw 'Profile data leaked into fallback'}
      if($sDiag.Text -match 'hello|notepad.exe'){throw 'Diagnostic privacy regression'}
      # A report contains only fixed categories and counts, never hardware identifiers or names.
      $inventory=@(
        [pscustomobject]@{Kind='Internal';Problem=0;InstanceId='ACPI\HPQ8001\secretSerial';FriendlyName='SecretName'},
        [pscustomobject]@{Kind='USB';Problem=0;InstanceId='USB\VID_1234&PID_5678\privateUSB';FriendlyName='USBPrivate'},
        [pscustomobject]@{Kind='Bluetooth';Problem=0;Connected=$true;InstanceId='HID\privateBT';FriendlyName='BluetoothPrivate'},
        [pscustomobject]@{Kind='Bluetooth';Problem=0;Connected=$false;InstanceId='HID\oldBT';FriendlyName='OldBluetooth'}
      )
      $report=Get-InventorySummary $inventory $false
      if($report -notmatch 'HPQ8001 candidates: 1 healthy: 1' -or $report -notmatch 'Healthy USB entries: 1' -or $report -notmatch 'positively connected BT entries: 1' -or $report -notmatch 'unknown/incomplete' -or $report -match 'secretSerial|SecretName|privateUSB|USBPrivate|privateBT|BluetoothPrivate|oldBT|ACPI\\|VID_'){throw 'Inventory counts, Bluetooth caveat or privacy regression'}
      if((Get-InventorySummary @() $true) -notmatch 'No supported HPQ8001 candidate' -or (Get-InventorySummary @($inventory[0],$inventory[0]) $true) -notmatch 'ambiguous'){throw 'Inventory unsupported or ambiguous result mislabeled'}
      $script:diagInventory=$report;$script:diagResultAt=[Diagnostics.Stopwatch]::GetTimestamp();$script:diagSerial=Diagnostic-Serial
      Refresh-Diagnostics
      if($sDiag.Text -notmatch 'physical safety checks still required' -or $sDiag.Text -match 'secretSerial|privateUSB|privateBT'){throw 'Report assembly regression'}
      $script:diagSerial=12345;Refresh-Diagnostics
      if($sDiag.Text -notmatch 'previous observation expired' -or $sDiag.Text -match 'HPQ8001 candidates: 1'){throw 'Diagnostic stale data not discarded'}
      Start-DiagnosticScan
      if($script:diagTask -or $sDiag.Text -notmatch 'native probe unavailable' -or !$sExport.Enabled){throw 'Diagnostic unavailable-probe fallback or export UI regression'}
      Write-Host 'Read-only diagnostic compatibility counts, unknown Bluetooth, stale reports, export control and privacy passed.'

      # Execute the same complete backup validator and key preview used by the actual Studio.
      $fixture=[pscustomobject]@{Internal='ACPI\HPQ8001\old';External='USB\VID_1234&PID_5678\old';Startup=$true;Armed=$true;AutoShield=$true;AutoShieldInternal='ACPI\HPQ8001\old';AutoShieldExternal='USB\VID_1234&PID_5678\old';AutoShieldKind='USB';AutoProfile=$true;Profiles=@($script:cfg.Profiles);ActiveProfile=$defaultId;DefaultProfile=$defaultId;Theme='Dark';Language='zh-TW';AutoUpdate=$false;CaptureNotices=$false;ConnectionNotices=$false;CaptureFolder='C:\imported-location'}
      $fixture.Profiles[0].ShortcutRules=@((Rule 45 0 'Clipboard'),(Rule 45 8 'Save'))
      $fixture.Profiles[0].ShortcutsEnabled=$true
      $fixture.Profiles[0].AdvancedRules=@((AdvancedRuleTest 114 0 'Press' 'Text' 'private example' 'notepad.exe'))
      $fixture.Profiles[0].AdvancedEnabled=$true
      # The source shape is exactly a serialized JSON backup, not a typed live object.
      $serialized=$fixture | ConvertTo-Json -Depth 12 -Compress
      $data=$serialized | ConvertFrom-Json
      $machine=[pscustomobject]@{Internal='ACPI\HPQ8001\local';External='USB\VID_1234&PID_5678\local';Startup=$false;CaptureFolder='C:\local-capture'}
      $restored=Convert-RestoreSettings $data $machine
      if($restored.Profiles.Count -ne 2 -or $restored.ShortcutRules.Count -ne 2 -or $restored.AdvancedRules.Count -ne 1 -or $restored.Armed -or $restored.AutoShield -or $restored.AutoShieldInternal -or $restored.AutoShieldExternal -or $restored.AutoProfile -or $restored.ShortcutsEnabled -or $restored.AdvancedEnabled -or $restored.FunctionRowsEnabled -or $restored.Startup -or $restored.Internal -ne $machine.Internal -or $restored.External -ne $machine.External -or $restored.Theme -ne 'Dark' -or $restored.CaptureNotices -or $restored.ConnectionNotices -or $restored.CaptureFolder -ne $machine.CaptureFolder){throw 'Safe backup restoration changed local hardware settings or enabled rules'}
      if(@($restored.Profiles | Where-Object {$_.ShortcutsEnabled -or $_.AdvancedEnabled -or $_.FunctionRowsEnabled}).Count){throw 'Inactive profile restored enabled'}
      $summary=Get-KeyTestSummary 45 8 $restored
      if($summary -notmatch 'Win \+ Insert' -or $summary -notmatch 'Save PNG' -or $summary -notmatch '已停用'){throw 'Key test preview did not match Win+Insert'}
      $textSummary=Get-KeyTestSummary 114 0 $restored
      if($textSummary -match 'private example' -or $textSummary -notmatch 'Text'){throw 'Key test leaks payload or does not show action'}
      $testCapture.SetCapture(45,8);if($testCapture.CapturedModifiers -ne 8){throw 'Focused key-test control regression'}
      foreach($variant in @('duplicate','bad-key','bad-payload','bad-profile','bad-ref')){
        $bad=$serialized | ConvertFrom-Json
        switch($variant){
          'duplicate' {$bad.Profiles[0].ShortcutRules=@($bad.Profiles[0].ShortcutRules[0],$bad.Profiles[0].ShortcutRules[0])}
          'bad-key' {$bad.Profiles[0].ShortcutRules[0].Key=45.5}
          'bad-payload' {$bad.Profiles[0].AdvancedRules[0].Action='Macro';$bad.Profiles[0].AdvancedRules[0].Payload='cmd.exe'}
          'bad-profile' {$bad.Profiles[1].Id=$bad.Profiles[0].Id}
          'bad-ref' {$bad.ActiveProfile='missing'}
        }
        $rejected=$false
        try{$null=Convert-RestoreSettings $bad $machine}catch{$rejected=$true}
        if(!$rejected){throw "Unsafe restore accepted: $variant"}
      }
      $backupDir=Join-Path ([IO.Path]::GetTempPath()) ('LAYR-restore-'+[Guid]::NewGuid().ToString('N'))
      $null=New-Item -ItemType Directory -Path $backupDir
      try{
        $original=Join-Path $backupDir 'settings.json'
        [IO.File]::WriteAllText($original,$serialized,[Text.Encoding]::UTF8)
        $hash=(Get-FileHash -LiteralPath $original).Hash
        $backup=Backup-BeforeRestore $backupDir
        if((Get-FileHash -LiteralPath $backup).Hash -ne $hash -or (Get-FileHash -LiteralPath $original).Hash -ne $hash){throw 'Pre-restore backup modified original or copied incorrectly'}
      }finally{Remove-Item -LiteralPath $backupDir -Recurse -Force}
      $profilesTest=@([pscustomobject]@{Id='default';DeviceId=''},[pscustomobject]@{Id='usb';DeviceId='USB\VID_1111&PID_1111\A'},[pscustomobject]@{Id='bt';DeviceId='HID\VID_2222&PID_2222\B'})
      $usb=[pscustomobject]@{InstanceId=$profilesTest[1].DeviceId;Kind='USB';Connected=$true}
      $bt=[pscustomobject]@{InstanceId=$profilesTest[2].DeviceId;Kind='Bluetooth';Connected=$true}
      $btDown=[pscustomobject]@{InstanceId=$profilesTest[2].DeviceId;Kind='Bluetooth';Connected=$false}
      if((Resolve-ProfileRoute $profilesTest @($usb) 'default' $true).Id -ne 'usb' -or (Resolve-ProfileRoute $profilesTest @($bt) 'default' $true).Id -ne 'bt' -or (Resolve-ProfileRoute $profilesTest @() 'default' $true).Id -ne 'default'){throw 'Profile routing single or fallback regression'}
      if((Resolve-ProfileRoute $profilesTest @($usb,$bt) 'default' $true).State -ne 'Ambiguous' -or (Resolve-ProfileRoute $profilesTest @($usb,$usb) 'default' $true).State -ne 'Ambiguous' -or (Resolve-ProfileRoute $profilesTest @($usb,$btDown) 'default' $false).State -ne 'Unknown'){throw 'Ambiguous or stale device route accepted'}
      $script:cfg.AutoProfile=$true;$script:profileGate=$true;$script:profileConfirmedId=$script:cfg.ActiveProfile;$script:profileProofAt=[Diagnostics.Stopwatch]::GetTimestamp();$script:profileBluetooth=$false
      if(!(Test-ProfileGate)){throw 'Fresh auto-profile gate rejected'}
      # Simulate the 250ms shortcut timer between the first and second device snapshots.
      $script:profileGate=$false;$script:profileCandidate='usb';$script:profileProofAt=0L
      if((Test-ProfileGate) -or (Test-ProfileGate) -or $script:profileCandidate -ne 'usb'){throw 'Waiting gate prematurely erased the first matching snapshot'}
      $script:profileGate=$true;$script:profileCandidate=$script:cfg.ActiveProfile;$script:profileProofAt=[Diagnostics.Stopwatch]::GetTimestamp()
      if(!(Test-ProfileGate)){throw 'Second confirmation did not open the gate'}
      $script:profileProofAt=[Diagnostics.Stopwatch]::GetTimestamp()-4*[Diagnostics.Stopwatch]::Frequency
      if((Test-ProfileGate) -or $script:profileCandidate){throw 'Stale confirmed gate was accepted or retained its candidate'}
      $script:cfg.AutoProfile=$false
      if(!(Test-ProfileGate)){throw 'Manual profile gate incorrectly blocked'}
      $guide=New-GettingStartedDialog
      try{
        if(!$guide.AutoScroll -or $guide.FormBorderStyle -ne 'Sizable'){throw 'Getting-started window fitting missing'}
        $actions=@($guide.Controls | Where-Object {$_.Tag} | ForEach-Object {$_.Tag})
        if($actions.Count -ne 5 -or 'Clipboard' -notin $actions -or 'Snip' -notin $actions -or 'HP' -notin $actions -or 'Later' -notin $actions){throw 'Getting-started options missing'}
      }finally{$guide.Dispose()}
      Write-Host 'Getting-started dialog, multi-device routing, stale/ambiguous pause and manual profile gates passed.'
      Write-Host 'Safe full-backup restore, rejected malformed backups, byte-exact pre-restore backup, focused key preview and privacy passed.' 
      Write-Host 'Studio controls, legacy migration, profile cloning/isolation and diagnostics passed (no hooks or app launches).'
    }finally{
      if($profileTimer){$profileTimer.Stop();$profileTimer.Dispose()}
      if($diagTimer){$diagTimer.Stop();$diagTimer.Dispose()}
      if($pDeviceTimer){$pDeviceTimer.Stop();$pDeviceTimer.Dispose()}
      if($releaseTimer){$releaseTimer.Stop();$releaseTimer.Dispose()}
      if($quickForm){$quickForm.Dispose()};if($studio){$studio.Dispose()};$f.Dispose();$menu.Dispose();$bStudio.Dispose();$in.Dispose();$ex.Dispose()
      $script:shotHelper=$null
    }
}

# Bluetooth classification must take precedence over its host USB radio.
if ([KeySwitch22.DeviceProbe]::Classify('HID\Example', [string[]]@('BTHENUM\Dev_001122334455\A','USB\VID_1234&PID_5678'), $true) -ne 'Bluetooth') { throw 'Classic Bluetooth classified as USB' }
if ([KeySwitch22.DeviceProbe]::Classify('HID\Example', [string[]]@('BTHLEDEVICE\Example','USB\VID_1234&PID_5678'), $true) -ne 'Bluetooth') { throw 'Bluetooth LE classified as USB' }
if ([KeySwitch22.DeviceProbe]::Classify('HID\Example', [string[]]@('USB\VID_1234&PID_5678'), $true) -ne 'USB') { throw 'USB classification regression' }
$container = [Guid]::NewGuid()
$other = [Guid]::NewGuid()
$clock = [Diagnostics.Stopwatch]::GetTimestamp()
[void][KeySwitch22.DeviceProbe]::PublishBluetooth([Guid[]]@($container),$clock)
if (![KeySwitch22.DeviceProbe]::BluetoothConnected($container) -or [KeySwitch22.DeviceProbe]::BluetoothConnected($other)) { throw 'Bluetooth identity gate failed' }
if(![KeySwitch22.DeviceProbe]::BluetoothStatusFresh()){throw 'Fresh Bluetooth query not recognized'}
[void][KeySwitch22.DeviceProbe]::PublishBluetooth([Guid[]]@($container),[Diagnostics.Stopwatch]::GetTimestamp(),$false)
if([KeySwitch22.DeviceProbe]::BluetoothStatusFresh() -or ![KeySwitch22.DeviceProbe]::BluetoothConnected($container)){throw 'Partial Bluetooth scan unsafe or lost positive proof'}
[void][KeySwitch22.DeviceProbe]::PublishBluetooth([Guid[]]@($container),($clock-4*[Diagnostics.Stopwatch]::Frequency))
if ([KeySwitch22.DeviceProbe]::BluetoothConnected($container)) { throw 'Stale Bluetooth status accepted' }
[void][KeySwitch22.DeviceProbe]::PublishBluetooth([Guid[]]@($container),([Diagnostics.Stopwatch]::GetTimestamp()))
[void][KeySwitch22.DeviceProbe]::PublishBluetooth([Guid[]]@(),-1)
if ([KeySwitch22.DeviceProbe]::BluetoothConnected($container)) { throw 'Disconnected Bluetooth status accepted' }
$hardware = 'HID\VID&00021234_PID&5678'
if (![KeySwitch23.HpInputFilter]::BluetoothHardwareMatch($hardware,[string[]]@($hardware)) -or
    [KeySwitch23.HpInputFilter]::BluetoothHardwareMatch('HID_DEVICE_SYSTEM_KEYBOARD',[string[]]@('HID_DEVICE_SYSTEM_KEYBOARD')) -or
    [KeySwitch23.HpInputFilter]::BluetoothHardwareMatch('HID\VID&00021234_PID&ABCD',[string[]]@($hardware))) { throw 'Bluetooth hardware matching safety regression' }

# Test the PowerShell status interpretation with synthetic endpoints, including paired-but-off.
$tokens=$null; $errors=$null
$btAst=[System.Management.Automation.Language.Parser]::ParseFile((Join-Path $src 'KeySwitch.ps1'),[ref]$tokens,[ref]$errors)
foreach($name in @('Initialize-BluetoothQuery','Start-BluetoothQuery','Read-BluetoothQuery')){
    $fn=$btAst.Find({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name},$true)
    if(!$fn){throw "Missing Bluetooth query function $name"}
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Endpoint($id,$connected,$paired){
    [pscustomobject]@{Properties=@{'System.Devices.Aep.ContainerId'=$id;'System.Devices.Aep.IsConnected'=$connected;'System.Devices.Aep.IsPaired'=$paired}}
}
$mock=[pscustomobject]@{Status=[Threading.Tasks.TaskStatus]::RanToCompletion;Result=@((Endpoint $container $true $true),(Endpoint $other $false $true),(Endpoint ([Guid]::NewGuid()) $true $false),(Endpoint ([Guid]::NewGuid()) 'True' $true))}
$result=@(Read-BluetoothQuery @($mock))
if($result.Count -ne 1 -or $result[0] -ne $container){throw 'Bluetooth paired/connected distinction failed'}
Write-Host 'Bluetooth safety checks passed.'
# Verify WinRT type projection and method binding without pairing or starting a connection.
Initialize-BluetoothQuery
if($script:btSelectors.Count -ne 2 -or !$script:btAsTask){throw 'Bluetooth WinRT API binding failed'}
Write-Host 'Bluetooth WinRT API binding passed (physical connection not tested).'

# Verify the PNG writer using a synthetic bitmap: no real screen capture, hotkeys or driver.
$folder = Join-Path ([IO.Path]::GetTempPath()) ('KeySwitch-ci-png-' + [Guid]::NewGuid().ToString('N'))
$bitmap = New-Object System.Drawing.Bitmap(8,6)
try {
    $bitmap.SetPixel(0,0,[System.Drawing.Color]::Red)
    $first = [KeySwitch21.HotkeyWindow]::DeliverCapture($bitmap,$true,$folder)
    $second = [KeySwitch21.HotkeyWindow]::DeliverCapture($bitmap,$true,$folder)
    if ($first -eq $second -or !(Test-Path -LiteralPath $first) -or !(Test-Path -LiteralPath $second)) { throw 'Screenshot files missing or overwritten' }
    $check = New-Object System.Drawing.Bitmap($first)
    try {
        if ($check.Width -ne 8 -or $check.Height -ne 6 -or $check.RawFormat.Guid -ne [System.Drawing.Imaging.ImageFormat]::Png.Guid -or $check.GetPixel(0,0).ToArgb() -ne [System.Drawing.Color]::Red.ToArgb()) { throw 'Invalid PNG output' }
    } finally { $check.Dispose() }
    Write-Host 'PNG delivery and decoded pixel test passed.'
    # Exercise the same destination resolver/writer as a live Win+Insert capture.
    [KeySwitch21.HotkeyWindow]::CustomCaptureFolder=$folder
    $configured=[KeySwitch21.HotkeyWindow]::SaveConfiguredPng($bitmap)
    if([IO.Path]::GetDirectoryName($configured) -ne $folder -or !(Test-Path -LiteralPath $configured)){throw 'Configured screenshot writer used the wrong folder'}
    $missing=Join-Path $folder 'missing'
    foreach($invalid in @($missing,'relative','C:relative','\\server.invalid\share','\\?\C:\Windows','C:\Windows:stream',([IO.Path]::GetPathRoot($folder)))){
      [KeySwitch21.HotkeyWindow]::CustomCaptureFolder=$invalid
      $rejected=$false;try{[void][KeySwitch21.HotkeyWindow]::SaveConfiguredPng($bitmap)}catch{$rejected=$true}
      if(!$rejected){throw "Invalid capture destination accepted: $invalid"}
    }
    if(Test-Path -LiteralPath $missing){throw 'Missing custom folder recreated'}
    [KeySwitch21.HotkeyWindow]::CustomCaptureFolder=''
    if([KeySwitch21.HotkeyWindow]::ConfiguredScreenshotsFolder() -ne [KeySwitch21.HotkeyWindow]::ScreenshotsFolder()){throw 'Default capture folder route changed'}
    Write-Host 'Custom PNG destination, invalid path rejection, no fallback/recreation and Windows default passed.'
    # The CI runner is isolated; test the same clipboard writer used by real captures.
    # Non-interactive hosts may have no accessible clipboard; distinguish that explicitly.
    if([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA'){
        Write-Host 'SKIP: clipboard test requires STA desktop.'
    }else{
        $clipboardAvailable=$true
        try{[void][Windows.Forms.Clipboard]::GetDataObject()}catch [Runtime.InteropServices.ExternalException]{$clipboardAvailable=$false}
        if(!$clipboardAvailable){Write-Host 'SKIP: runner clipboard inaccessible.'}
        else{
            try{
                [void][KeySwitch21.HotkeyWindow]::DeliverCapture($bitmap,$false,$null)
                $image=[Windows.Forms.Clipboard]::GetImage()
                if(!$image){throw 'Clipboard image missing'}
                try{
                    $copy=New-Object Drawing.Bitmap($image)
                    try{if($copy.Width -ne 8 -or $copy.Height -ne 6 -or $copy.GetPixel(0,0).ToArgb() -ne [Drawing.Color]::Red.ToArgb()){throw 'Clipboard bitmap differs'}}finally{$copy.Dispose()}
                }finally{$image.Dispose()}
                Write-Host 'Windows clipboard delivery/readback passed (synthetic image).'
            }catch [Runtime.InteropServices.ExternalException]{Write-Host "SKIP: runner clipboard access denied/busy: $($_.Exception.Message)"}
            finally{try{[Windows.Forms.Clipboard]::Clear()}catch{}}
        }
    }
} finally {
    [KeySwitch21.HotkeyWindow]::CustomCaptureFolder=''
    $bitmap.Dispose()
    Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
}

$compiler = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (!(Test-Path -LiteralPath $compiler)) { throw 'Windows .NET Framework compiler not found' }
$target = Join-Path ([IO.Path]::GetTempPath()) ('KeySwitch-ci-' + [Guid]::NewGuid().ToString('N') + '.exe')
try {
    & $compiler /nologo /target:winexe /platform:anycpu /optimize+ ("/out:$target") ("/win32icon:" + (Join-Path $src 'KeySwitch.ico')) ("/win32manifest:" + (Join-Path $src 'app.manifest')) /reference:System.Windows.Forms.dll (Join-Path $src 'Launcher.cs')
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $target)) { throw 'Launcher compilation failed' }
    $assembly = [Reflection.AssemblyName]::GetAssemblyName($target)
    $version=(Get-Content -LiteralPath (Join-Path (Split-Path $src -Parent) 'VERSION') -Raw).Trim()
    if($assembly.Version.ToString() -ne "$version.0"){throw 'Launcher version mismatch'}
    $info=[Diagnostics.FileVersionInfo]::GetVersionInfo($target)
    if($info.ProductName -ne 'LAYR'){throw 'Launcher product brand mismatch'}
    # Exercise the same PNG loading function used by the actual main window.
    $brandTokens=$null;$brandErrors=$null
    $brandAst=[System.Management.Automation.Language.Parser]::ParseInput($code,[ref]$brandTokens,[ref]$brandErrors)
    $definition=$brandAst.Find({param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Load-BrandImage'},$true)
    if(!$definition){throw 'Missing actual main-window logo loader'}
    . ([scriptblock]::Create($definition.Extent.Text))
    $reference=Load-BrandImage (Join-Path $src 'LAYR-logo.png')
    try{
      if($reference.Width -ne 512 -or $reference.Height -ne 512){throw 'Logo PNG dimensions changed'}
      $black=$reference.GetPixel(300,190);$white=$reference.GetPixel(256,70)
      if($black.R -gt 45 -or $black.G -gt 45 -or $black.B -gt 45 -or $white.R -lt 225 -or $white.G -lt 225 -or $white.B -lt 225){throw 'Main logo bitmap corrupted'}
      foreach($n in @(16,32,64)){
        $icon=New-Object Drawing.Icon((Join-Path $src 'KeySwitch.ico'),(New-Object Drawing.Size($n,$n)))
        try{
          if($icon.Width -ne $n -or $icon.Height -ne $n){throw "Icon size unavailable: $n"}
          $decoded=$icon.ToBitmap()
          try{
            $samples=0;$mismatches=0
            for($y=2;$y -lt $n-2;$y++){
              for($x=2;$x -lt $n-2;$x++){
                $rx=[int][Math]::Floor(($x+0.5)*512/$n);$ry=[int][Math]::Floor(($y+0.5)*512/$n)
                $ref=$reference.GetPixel($rx,$ry)
                if($ref.A -lt 250 -or ($ref.R -gt 35 -and $ref.R -lt 235)){continue}
                $samples++
                $actual=$decoded.GetPixel($x,$y)
                if([Math]::Abs([int]$ref.R-[int]$actual.R) -gt 95 -or [Math]::Abs([int]$ref.G-[int]$actual.G) -gt 95 -or [Math]::Abs([int]$ref.B-[int]$actual.B) -gt 95){$mismatches++}
              }
            }
            if($samples -lt 30 -or $mismatches -gt $samples*0.20){throw "Icon decoded pixel corruption at $n px ($mismatches/$samples)"}
            Write-Host "Icon visual pixel verification passed: $n px ($mismatches/$samples differing edge samples)"
          }finally{$decoded.Dispose()}
        }finally{$icon.Dispose()}
      }
    }finally{$reference.Dispose()}
    Write-Host "Managed launcher verified: $($assembly.Version) | $($info.ProductName)"
    Write-Host 'Windows compile checks passed. No drivers loaded or installed.'
} finally {
    Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue
}
