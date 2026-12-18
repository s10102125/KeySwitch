$ErrorActionPreference = 'Stop'
$src = Join-Path (Split-Path $PSScriptRoot -Parent) 'src'

# Parse every PowerShell script without executing it.
foreach ($file in (Get-ChildItem -LiteralPath $src -Filter *.ps1)) {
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
Add-Type -TypeDefinition $m.Groups[1].Value -ReferencedAssemblies 'System.dll','System.Windows.Forms.dll','System.Drawing.dll'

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
