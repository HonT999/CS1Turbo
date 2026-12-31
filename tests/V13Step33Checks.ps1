# Offline verification for CS1 Turbo v1.3 Step 3.3 (VehicleLodInstancer):
#   1. Release + RENDER_DIAG builds, exclusion checks, both embedded AssetBundles & SHA256
#   2. Config defaults, ApplyProfile/ApplyVisualPreset resets, SafeMode, FullRollback, XML, BenchRequest
#   3. IL zero-allocation check on ALL VehicleLodInstancer hot methods
#   4. Offline unit tests (16-vehicle overflow consolidation, InfoMode/four-color/outside-window/cam-mismatch/cap, 3-error circuit breaker, idempotent ReleaseAllBuffers)
#   5. SmokeVehicleLodInstancer130 & BenchVehicleLodInstancer130 SelfTests + read-only preflights
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$managed = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities_Data\Managed'
$localMods = "$env:LOCALAPPDATA\Colossal Order\Cities_Skylines\Addons\Mods"
foreach ($name in 'UnityEngine', 'ColossalManaged', 'ICities', 'Assembly-CSharp') {
    [void][Reflection.Assembly]::LoadFrom("$managed\$name.dll")
}
$harmonyDll = Join-Path $localMods 'Harmony\CitiesHarmony.Harmony.dll'
if (Test-Path -LiteralPath $harmonyDll) {
    [void][Reflection.Assembly]::LoadFrom($harmonyDll)
}

function Test-Utf16String([byte[]]$bytes, [string]$needle) {
    $pat = [Text.Encoding]::Unicode.GetBytes($needle)
    $lim = $bytes.Length - $pat.Length
    for ($i = 0; $i -le $lim; $i++) {
        $match = $true
        for ($j = 0; $j -lt $pat.Length; $j++) {
            if ($bytes[$i + $j] -ne $pat[$j]) { $match = $false; break }
        }
        if ($match) { return $true }
    }
    return $false
}

# 1. Build Release + RENDER_DIAG (strictly offline: -NoDeploy -Isolated)
Write-Host '=== 1. Release & RENDER_DIAG builds, exclusion, and dual bundle checks ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -NoDeploy -Isolated
if ($LASTEXITCODE -ne 0) { throw "Release build failed ($LASTEXITCODE)" }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -RenderDiag -Isolated
if ($LASTEXITCODE -ne 0) { throw "RENDER_DIAG build failed ($LASTEXITCODE)" }

$relPath = Join-Path $root 'build\clean-130\off\CS1Turbo.dll'
$diagPath = Join-Path $root 'build\v13-diag\RENDER_DIAG\CS1Turbo.dll'
$relBytes = [IO.File]::ReadAllBytes($relPath)
$relAsm = [Reflection.Assembly]::Load($relBytes)
$diagAsm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($diagPath))

if ($null -ne $relAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $false)) {
    throw 'RenderDiagProfiler leaked into Release DLL!'
}
if ($null -eq $diagAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $false)) {
    throw 'RenderDiagProfiler missing from RENDER_DIAG DLL!'
}
foreach ($trig in 'SET_DAYTIME', 'CAPTURE_PNG', 'vehicle_lod_instancer', 'VLI_BACKEND', 'VLI_PATCHED', 'overflows_eliminated', 'ATLAS DIAG') {
    if (Test-Utf16String $relBytes $trig) {
        throw "Diag string '$trig' leaked into Release DLL!"
    }
}

$treeBundle = Join-Path $root 'assets\bundles\cs1turbo-trees-win.bundle'
$vehBundle = Join-Path $root 'assets\bundles\cs1turbo-vehicles-win.bundle'
if ((Get-FileHash -LiteralPath $treeBundle -Algorithm SHA256).Hash -ne '960799CD4538689F5D4ADEE2F55F442BEB839D1E7172D07D0DEEB608D88E17F8') {
    throw 'Tree bundle SHA256 changed!'
}
if (-not (Test-Path -LiteralPath $vehBundle)) {
    throw "Missing vehicle shader bundle: $vehBundle"
}
foreach ($entry in @(
    @{ Name = 'CS1Turbo.Resources.cs1turbo-trees-win.bundle'; Disk = $treeBundle },
    @{ Name = 'CS1Turbo.Resources.cs1turbo-vehicles-win.bundle'; Disk = $vehBundle }
)) {
    $st = $relAsm.GetManifestResourceStream($entry.Name)
    if ($null -eq $st -or $st.Length -le 0) { throw "Missing embedded resource: $($entry.Name)" }
    $len = $st.Length; $st.Dispose()
    $diskLen = (Get-Item -LiteralPath $entry.Disk).Length
    if ($len -ne $diskLen) { throw "Embedded $($entry.Name) size ($len) != disk ($diskLen)" }
}
$vliSrc = [IO.File]::ReadAllText((Join-Path $root 'src\Optimizations\VehicleLodInstancer.cs'))
if ($vliSrc -notmatch 'LoadAllAssets<Shader>\(\)') { throw 'VehicleLodInstancer.cs must use bundle.LoadAllAssets<Shader>()!' }
if ($vliSrc -match 'LoadAsset<Shader>\(\s*"CS1Turbo/') { throw 'VehicleLodInstancer.cs uses declaration-name LoadAsset<Shader>!' }
Write-Output 'Release/Diag builds, exclusion, and dual embedded bundles: PASS'

# 2. Config defaults, ApplyProfile / ApplyVisualPreset resets, SafeMode, Rollback, XML, BenchRequest
Write-Host '=== 2. Config, SafeMode, FullRollback, XML & BenchRequest checks ==='
$cfgType = $relAsm.GetType('CS1Turbo.TurboConfig', $true)
$rtType = $relAsm.GetType('CS1Turbo.CS1TurboRuntime', $true)
$reqType = $relAsm.GetType('CS1Turbo.BenchRequest', $true)
$visEnum = $relAsm.GetType('CS1Turbo.Optimizations.VisualPreset', $true)
$profEnum = $relAsm.GetType('CS1Turbo.TurboProfile', $true)

$cfg = [Activator]::CreateInstance($cfgType)
if ($cfgType.GetField('EnableVehicleLodInstancer').GetValue($cfg) -ne $false) {
    throw 'EnableVehicleLodInstancer must default to false!'
}

$ops = @{}
[Reflection.Emit.OpCodes].GetFields() | ForEach-Object {
    $op = $_.GetValue($null); $code = [int]$op.Value; if ($code -lt 0) { $code += 65536 }; $ops[$code] = $op
}

# Verify ApplyProfile resets EnableVehicleLodInstancer = false (ldc.i4.0) via IL (Balanced calls SystemInfo ECall)
$apMethod = $cfgType.GetMethod('ApplyProfile')
$apBytes = $apMethod.GetMethodBody().GetILAsByteArray()
$vliStores = @()
$prevOp = $null
for ($i = 0; $i -lt $apBytes.Length;) {
    $key = [int]$apBytes[$i]; $i++
    if ($key -eq 254) { $key = 65024 + [int]$apBytes[$i]; $i++ }
    $op = $ops[$key]
    if (!$op) { throw "Invalid IL opcode at $i in ApplyProfile" }
    if ($op.Name -eq 'stfld') {
        $member = $apMethod.Module.ResolveMember([BitConverter]::ToInt32($apBytes, $i))
        if ($member.Name -eq 'EnableVehicleLodInstancer') { $vliStores += $prevOp }
    }
    $len = switch ($op.OperandType.ToString()) {
        InlineNone { 0 }
        ShortInlineBrTarget { 1 }
        ShortInlineI { 1 }
        ShortInlineVar { 1 }
        InlineVar { 2 }
        InlineI8 { 8 }
        InlineR { 8 }
        InlineSwitch { 4 + 4 * [BitConverter]::ToInt32($apBytes, $i) }
        default { 4 }
    }
    $prevOp = $op.Name
    $i += $len
}
if ($vliStores.Count -ne 1 -or $vliStores[0] -ne 'ldc.i4.0') {
    throw "Expected ApplyProfile to store EnableVehicleLodInstancer=false once at top, got: $($vliStores -join ', ')"
}
foreach ($v in [Enum]::GetValues($visEnum)) {
    $c = [Activator]::CreateInstance($cfgType)
    $cfgType.GetField('EnableVehicleLodInstancer').SetValue($c, $true)
    $cfgType.GetMethod('ApplyVisualPreset').Invoke($c, @($v)) | Out-Null
    if ($cfgType.GetField('EnableVehicleLodInstancer').GetValue($c) -ne $false) {
        throw "ApplyVisualPreset($v) did not reset EnableVehicleLodInstancer to false!"
    }
}

$cfgSafe = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('EnableVehicleLodInstancer').SetValue($cfgSafe, $true)
$cfgType.GetField('SafeMode').SetValue($cfgSafe, $true)
$rtType.GetMethod('EnforceSafetyPolicy', [Reflection.BindingFlags]'Public,NonPublic,Static').Invoke($null, @($cfgSafe)) | Out-Null
if ($cfgType.GetField('EnableVehicleLodInstancer').GetValue($cfgSafe) -ne $false) {
    throw 'SafeMode did not disable EnableVehicleLodInstancer!'
}
$smField = $rtType.GetField('_safeModeActive', [Reflection.BindingFlags]'NonPublic,Static')
if ($null -ne $smField) { $smField.SetValue($null, $false) }

$cfgExp = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('EnableVehicleLodInstancer').SetValue($cfgExp, $true)
$changed = [bool]$rtType.GetMethod('DisableExperimentalOptimizations', [Reflection.BindingFlags]'NonPublic,Static').Invoke($null, @($cfgExp))
if (-not $changed -or $cfgType.GetField('EnableVehicleLodInstancer').GetValue($cfgExp) -ne $false) {
    throw 'DisableExperimentalOptimizations did not disable EnableVehicleLodInstancer!'
}

# Remove duplicate $ops initialization below
function Get-CalledMethods([Reflection.MethodBase]$fn) {
    $bytes = $fn.GetMethodBody().GetILAsByteArray()
    for ($i = 0; $i -lt $bytes.Length;) {
        $key = [int]$bytes[$i]; $i++
        if ($key -eq 254) { $key = 65024 + [int]$bytes[$i]; $i++ }
        $op = $ops[$key]
        if (!$op) { throw "Invalid IL opcode at $i in $($fn.Name)" }
        if ($op.Name -in 'call', 'callvirt') {
            $member = $fn.Module.ResolveMember([BitConverter]::ToInt32($bytes, $i))
            "$($member.DeclaringType.Name).$($member.Name)"
        }
        $len = switch ($op.OperandType.ToString()) {
            InlineNone { 0 }
            ShortInlineBrTarget { 1 }
            ShortInlineI { 1 }
            ShortInlineVar { 1 }
            InlineVar { 2 }
            InlineI8 { 8 }
            InlineR { 8 }
            InlineSwitch { 4 + 4 * [BitConverter]::ToInt32($bytes, $i) }
            default { 4 }
        }
        $i += $len
    }
}
function Get-CalledMethodsWithDelegates([Reflection.MethodBase]$fn) {
    $bytes = $fn.GetMethodBody().GetILAsByteArray()
    for ($i = 0; $i -lt $bytes.Length;) {
        $key = [int]$bytes[$i]; $i++
        if ($key -eq 254) { $key = 65024 + [int]$bytes[$i]; $i++ }
        $op = $ops[$key]
        if (!$op) { throw "Invalid IL opcode at $i in $($fn.Name)" }
        if ($op.Name -in 'call', 'callvirt') {
            $member = $fn.Module.ResolveMember([BitConverter]::ToInt32($bytes, $i))
            "$($member.DeclaringType.Name).$($member.Name)"
        } elseif ($op.Name -eq 'ldftn') {
            $target = $fn.Module.ResolveMethod([BitConverter]::ToInt32($bytes, $i))
            if ($target.DeclaringType -eq $fn.DeclaringType -and $target.Name -like '<OnGameLevelLoaded>*') {
                Get-CalledMethods $target
            }
        }
        $len = switch ($op.OperandType.ToString()) {
            InlineNone { 0 }
            ShortInlineBrTarget { 1 }
            ShortInlineI { 1 }
            ShortInlineVar { 1 }
            InlineVar { 2 }
            InlineI8 { 8 }
            InlineR { 8 }
            InlineSwitch { 4 + 4 * [BitConverter]::ToInt32($bytes, $i) }
            default { 4 }
        }
        $i += $len
    }
}
$rbCalls = @(Get-CalledMethods ($rtType.GetMethod('FullRollbackToVanilla', [Reflection.BindingFlags]'Public,Static')))
foreach ($rc in 'VehicleLodInstancer.UpdateConfig', 'VehicleLodInstancer.ReleaseAllBuffers') {
    if ($rbCalls -notcontains $rc) { throw "FullRollbackToVanilla missing: $rc" }
}
$loadCalls = @(Get-CalledMethodsWithDelegates ($rtType.GetMethod('OnGameLevelLoaded', [Reflection.BindingFlags]'Public,Static')))
if ($loadCalls -notcontains 'VehicleLodInstancer.ReleaseAllBuffers') {
    throw 'OnGameLevelLoaded missing: VehicleLodInstancer.ReleaseAllBuffers'
}

$ser = [System.Xml.Serialization.XmlSerializer]::new($cfgType)
foreach ($val in $true, $false) {
    $src = [Activator]::CreateInstance($cfgType)
    $cfgType.GetField('EnableVehicleLodInstancer').SetValue($src, $val)
    $sw = [System.IO.StringWriter]::new()
    $ser.Serialize($sw, $src)
    $rt = $ser.Deserialize([System.IO.StringReader]::new($sw.ToString()))
    if ($cfgType.GetField('EnableVehicleLodInstancer').GetValue($rt) -ne $val) {
        throw "XML round-trip mismatch for EnableVehicleLodInstancer=$val"
    }
}
$rtLegacy = $ser.Deserialize([System.IO.StringReader]::new('<TurboConfig><Enabled>true</Enabled></TurboConfig>'))
if ($cfgType.GetField('EnableVehicleLodInstancer').GetValue($rtLegacy) -ne $false) {
    throw 'Legacy XML default incorrect for EnableVehicleLodInstancer!'
}

$req = [Activator]::CreateInstance($reqType)
$reqCfg = [Activator]::CreateInstance($cfgType)
$applyOv = $reqType.GetMethod('ApplyPhaseAOverrides')
$reqField = $reqType.GetField('VehicleLodInstancer')
$reqField.SetValue($req, 1); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableVehicleLodInstancer').GetValue($reqCfg) -ne $true) { throw 'vehicleLodInstancer=1 failed' }
$reqField.SetValue($req, 0); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableVehicleLodInstancer').GetValue($reqCfg) -ne $false) { throw 'vehicleLodInstancer=0 failed' }
$reqField.SetValue($req, -1); $cfgType.GetField('EnableVehicleLodInstancer').SetValue($reqCfg, $true); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableVehicleLodInstancer').GetValue($reqCfg) -ne $true) { throw 'vehicleLodInstancer=-1 failed' }
Write-Output 'Config/SafeMode/FullRollback/XML/BenchRequest checks: PASS'

# 3. IL zero-allocation audit on ALL VehicleLodInstancer hot methods
Write-Host '=== 3. VehicleLodInstancer hot-method IL zero-alloc check ==='
$vliType = $relAsm.GetType('CS1Turbo.Optimizations.VehicleLodInstancer', $true)
$hotNames = @(
    'BeginFrameStaging', 'EndRenderingPrefix', 'EndRenderingFinalizer',
    'UpdateNightFactorGlobal', 'ReplayUnflushedToVanilla', 'RenderLodPrefix',
    'IsInfoModeNone', 'TryStageBatch', 'FlushLod', 'DrainRetiredBuffers'
)
$allocs = @()
$bf = [Reflection.BindingFlags]'Public,NonPublic,Static'
foreach ($hn in $hotNames) {
    $mi = $vliType.GetMethod($hn, $bf)
    if ($null -eq $mi) { throw "Missing hot method: $hn" }
    $bytes = $mi.GetMethodBody().GetILAsByteArray()
    for ($i = 0; $i -lt $bytes.Length;) {
        $key = [int]$bytes[$i]; $i++
        if ($key -eq 254) { $key = 65024 + [int]$bytes[$i]; $i++ }
        $op = $ops[$key]
        if (!$op) { throw "Invalid IL opcode at $i in $hn" }
        if ($op.Name -in 'newobj', 'newarr', 'box') {
            $member = $mi.Module.ResolveMember([BitConverter]::ToInt32($bytes, $i))
            $allocs += "$hn $($op.Name) $($member.DeclaringType).$($member.Name)"
        }
        $len = switch ($op.OperandType.ToString()) {
            InlineNone { 0 }
            ShortInlineBrTarget { 1 }
            ShortInlineI { 1 }
            ShortInlineVar { 1 }
            InlineVar { 2 }
            InlineI8 { 8 }
            InlineR { 8 }
            InlineSwitch { 4 + 4 * [BitConverter]::ToInt32($bytes, $i) }
            default { 4 }
        }
        $i += $len
    }
}
if ($allocs.Count -gt 0) {
    throw ("Hot-path IL allocations detected:`n  " + ($allocs -join "`n  "))
}
Write-Output ("IL zero-alloc check: PASS ({0} hot methods, 0 newobj/newarr/box)" -f $hotNames.Count)

# 4. Offline unit tests
Write-Host '=== 4. VehicleLodInstancer offline unit tests ==='
$vliType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$camA = [Activator]::CreateInstance([RenderManager+CameraInfo])
$camB = [Activator]::CreateInstance([RenderManager+CameraInfo])
$infoType = [VehicleInfoBase]
$fakeInfo = [System.Runtime.Serialization.FormatterServices]::GetUninitializedObject($infoType)
$fakeInfo.m_lodTransforms = New-Object 'UnityEngine.Matrix4x4[]' 16
$fakeInfo.m_lodLightStates = New-Object 'UnityEngine.Vector4[]' 16
$fakeInfo.m_lodColors = New-Object 'UnityEngine.Vector4[]' 16
$fakeInfo.m_hasFourColorChannelsLod = $false
$fakeInfo.m_lodMin = New-Object 'UnityEngine.Vector3' (100000, 100000, 100000)
$fakeInfo.m_lodMax = New-Object 'UnityEngine.Vector3' (-100000, -100000, -100000)

$vliType.GetMethod('RegisterTestPrefab', $bf).Invoke($null, @(0, $fakeInfo, $false, 64)) | Out-Null
$vliType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, 1, $true, 0, $camA)) | Out-Null
$renderLodPre = $vliType.GetMethod('RenderLodPrefix', $bf)

# Outside window test
$vliType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, 1, $false, 0, $camA)) | Out-Null
$fakeInfo.m_lodCount = 4
if ([bool]$renderLodPre.Invoke($null, @($camA, $fakeInfo)) -ne $true) { throw 'Outside window must return true (vanilla)' }

# Camera mismatch test
$vliType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, 1, $true, 0, $camA)) | Out-Null
$fakeInfo.m_lodCount = 4
if ([bool]$renderLodPre.Invoke($null, @($camB, $fakeInfo)) -ne $true) { throw 'Camera mismatch must return true (vanilla)' }

# InfoMode != None test
$vliType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, 1, $true, 2, $camA)) | Out-Null
$fakeInfo.m_lodCount = 4
if ([bool]$renderLodPre.Invoke($null, @($camA, $fakeInfo)) -ne $true) { throw 'InfoMode!=None must return true (vanilla)' }

# Four-color LOD test
$vliType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, 1, $true, 0, $camA)) | Out-Null
$fakeInfo.m_hasFourColorChannelsLod = $true
$fakeInfo.m_lodCount = 4
if ([bool]$renderLodPre.Invoke($null, @($camA, $fakeInfo)) -ne $true) { throw 'Four-color LOD must return true (vanilla)' }
$fakeInfo.m_hasFourColorChannelsLod = $false

# 16-vehicle overflow consolidation: 3*16 + 5 = 53 -> 1 batch, 3 overflows eliminated, m_lodCount reset to 0
$vliType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, 1, $true, 0, $camA)) | Out-Null
foreach ($batchSz in @(16, 16, 16, 5)) {
    $fakeInfo.m_lodCount = $batchSz
    for ($k = 0; $k -lt $batchSz; $k++) {
        $fakeInfo.m_lodTransforms[$k] = [UnityEngine.Matrix4x4]::identity
        $fakeInfo.m_lodLightStates[$k] = New-Object 'UnityEngine.Vector4' (5, 0.5, 0, 0)
        $fakeInfo.m_lodColors[$k] = New-Object 'UnityEngine.Vector4' (0.5, 0.2, 0.1, 0)
    }
    $fakeInfo.m_lodMin = New-Object 'UnityEngine.Vector3' (-20, 0, -20)
    $fakeInfo.m_lodMax = New-Object 'UnityEngine.Vector3' (20, 5, 20)
    if ([bool]$renderLodPre.Invoke($null, @($camA, $fakeInfo)) -ne $false) {
        throw "Eligible batch size $batchSz must be intercepted (return false)"
    }
    if ($fakeInfo.m_lodCount -ne 0) { throw "m_lodCount not reset to 0 after staging!" }
    if ($fakeInfo.m_lodMin.x -ne 100000 -or $fakeInfo.m_lodMax.x -ne -100000) { throw 'm_lodMin/m_lodMax not reset!' }
}
# Capacity overflow (53 + 16 = 69 > cap 64 on TestOnly slot) -> fallback to vanilla
$fakeInfo.m_lodCount = 16
if ([bool]$renderLodPre.Invoke($null, @($camA, $fakeInfo)) -ne $true) {
    throw 'Over-capacity batch must fall back to vanilla (return true)'
}

$flushArgs = [object[]]@(0, 0)
$vliType.GetMethod('SimulateFlushForTest', $bf).Invoke($null, $flushArgs) | Out-Null
if ([int]$flushArgs[0] -ne 1 -or [int]$flushArgs[1] -ne 53) {
    throw "Expected 1 consolidated batch / 53 instances, got batches=$($flushArgs[0]) insts=$($flushArgs[1])"
}
$ovElim = [long]$vliType.GetProperty('OverflowsEliminatedLastFrame').GetValue($null, $null)
if ($ovElim -ne 3) { throw "Expected 3 overflows eliminated, got $ovElim" }

# 3-error circuit breaker
$vliType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$simErr = $vliType.GetMethod('SimulateErrorForTest', $bf)
$tripped = $false
for ($e = 1; $e -le 3; $e++) {
    $tripped = [bool]$simErr.Invoke($null, @([Exception]::new("err $e")))
}
if (-not $tripped) { throw '3-error circuit breaker did not trip!' }

# Idempotent ReleaseAllBuffers
$relBuf = $vliType.GetMethod('ReleaseAllBuffers', $bf)
$relBuf.Invoke($null, @()) | Out-Null
$relBuf.Invoke($null, @()) | Out-Null
Write-Output 'Offline unit tests (overflows=3, 53->1 batch, fallbacks, 3-error breaker, idempotent release): PASS'

# 5. Script SelfTests, static protocol checks + read-only preflights
Write-Host '=== 5. Smoke & A/B script SelfTests + protocol checks + preflights ==='
$smokePath = Join-Path $root 'scripts\SmokeVehicleLodInstancer130.ps1'
$benchPath = Join-Path $root 'scripts\BenchVehicleLodInstancer130.ps1'
$forbiddenPatterns = @('SNAP_CAMERA_PATH', '[''"]PAUSE[''"]', '[''"]SPEED1[''"]', 'STOP_EXPORT', '-ProcessId', 'START.*-WaitDone')
$requiredCommon = @('-noWorkshop', '-force-d3d11', 'SET_PAUSED 1', 'SET_SPEED 1', 'SET_PAUSED 0', 'GET_SIM_STATE', 'SNAP_CAMERA ', 'STOP ')
foreach ($sp in $smokePath, $benchPath) {
    $src = [IO.File]::ReadAllText($sp)
    foreach ($pat in $forbiddenPatterns) {
        if ($src -match $pat) { throw "Forbidden token pattern '$pat' found in $sp" }
    }
    foreach ($reqTok in $requiredCommon) {
        if (-not $src.Contains($reqTok)) { throw "Required token '$reqTok' missing from $sp" }
    }
}
$benchSrc = [IO.File]::ReadAllText($benchPath)
foreach ($reqTok in '--v1_metrics', '-OutFile') {
    if (-not $benchSrc.Contains($reqTok)) { throw "Required token '$reqTok' missing from $benchPath" }
}
$smokeSrc = [IO.File]::ReadAllText($smokePath)
if (-not $smokeSrc.Contains('ATLAS DIAG')) { throw "Required token 'ATLAS DIAG' missing from $smokePath" }
Write-Output 'Static trigger/PresentMon/telemetry protocol checks: PASS'

powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$smokePath" -SelfTest
if ($LASTEXITCODE -ne 0) { throw 'SmokeVehicleLodInstancer130 SelfTest failed' }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$smokePath"
if ($LASTEXITCODE -ne 0) { throw 'SmokeVehicleLodInstancer130 preflight failed' }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$benchPath" -SelfTest
if ($LASTEXITCODE -ne 0) { throw 'BenchVehicleLodInstancer130 SelfTest failed' }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$benchPath"
if ($LASTEXITCODE -ne 0) { throw 'BenchVehicleLodInstancer130 preflight failed' }

Write-Host "`nALL Step 3.3 VehicleLodInstancer offline checks PASSED." -ForegroundColor Green
