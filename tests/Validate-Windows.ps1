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
        foreach ($name in @('Safe-Id','Test-HpInternal')) {
            $fn = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
            if (!$fn) { throw "Missing function $name" }
            . ([scriptblock]::Create($fn.Extent.Text))
        }
        if (!(Test-HpInternal 'ACPI\HPQ8001\test') -or
            !(Test-HpInternal 'acpi\ven_hpq&dev_8001\test') -or
            (Test-HpInternal 'USB\VID_1234&PID_5678\test') -or
            (Test-HpInternal 'ACPI\HPQ80010\test')) { throw 'HP device identification regression' }
    }
    Write-Host "Syntax and literal regex checks OK: $($file.Name)"
}

# Compile the same C# modules used by the real app, but do not call driver APIs.
Add-Type -Path @((Join-Path $src 'DeviceProbe.cs'), (Join-Path $src 'InterceptionFilter.cs')) -ReferencedAssemblies 'System.dll','System.Core.dll'
$code = Get-Content -LiteralPath (Join-Path $src 'KeySwitch.ps1') -Raw
$m = [regex]::Match($code, "(?ms)-TypeDefinition @'\r?\n(.*?)\r?\n'@")
if (!$m.Success) { throw 'Embedded WinForms source not found' }
Add-Type -TypeDefinition $m.Groups[1].Value -ReferencedAssemblies 'System.dll','System.Windows.Forms.dll','System.Drawing.dll','System.Management.dll'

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
Write-Host 'Function row calibration, collision and injection safety checks passed (no hooks installed).'


# Bluetooth classification must take precedence over its host USB radio.
if ([KeySwitch22.DeviceProbe]::Classify('HID\Example', [string[]]@('BTHENUM\Dev_001122334455\A','USB\VID_1234&PID_5678'), $true) -ne 'Bluetooth') { throw 'Classic Bluetooth classified as USB' }
if ([KeySwitch22.DeviceProbe]::Classify('HID\Example', [string[]]@('BTHLEDEVICE\Example','USB\VID_1234&PID_5678'), $true) -ne 'Bluetooth') { throw 'Bluetooth LE classified as USB' }
if ([KeySwitch22.DeviceProbe]::Classify('HID\Example', [string[]]@('USB\VID_1234&PID_5678'), $true) -ne 'USB') { throw 'USB classification regression' }
$container = [Guid]::NewGuid()
$other = [Guid]::NewGuid()
$clock = [Diagnostics.Stopwatch]::GetTimestamp()
[void][KeySwitch22.DeviceProbe]::PublishBluetooth([Guid[]]@($container),$clock)
if (![KeySwitch22.DeviceProbe]::BluetoothConnected($container) -or [KeySwitch22.DeviceProbe]::BluetoothConnected($other)) { throw 'Bluetooth identity gate failed' }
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
    $first = [KeySwitch21.HotkeyWindow]::SavePng($bitmap,$folder)
    $second = [KeySwitch21.HotkeyWindow]::SavePng($bitmap,$folder)
    if ($first -eq $second -or !(Test-Path -LiteralPath $first) -or !(Test-Path -LiteralPath $second)) { throw 'Screenshot files missing or overwritten' }
    $check = [System.Drawing.Image]::FromFile($first)
    try {
        if ($check.Width -ne 8 -or $check.Height -ne 6 -or $check.RawFormat.Guid -ne [System.Drawing.Imaging.ImageFormat]::Png.Guid) { throw 'Invalid PNG output' }
    } finally { $check.Dispose() }
    Write-Host 'PNG save test passed.'
} finally {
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
    Write-Host "Managed launcher verified: $($assembly.Version)"
    Write-Host 'Windows compile checks passed. No drivers loaded or installed.'
} finally {
    Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue
}
