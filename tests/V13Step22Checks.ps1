# Offline verification for CS1 Turbo v1.3 Step 2.2 (TreeInstancer + Wave 4 LoadAllAssets fix, invariants, fail-fast).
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

# 1. Build standard release DLL & verify RenderDiagProfiler excluded + tree bundle embedded + LoadAllAssets fix
Write-Host '=== 1. Standard release build, exclusion, bundle & LoadAllAssets check ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -NoDeploy -Isolated
if ($LASTEXITCODE -ne 0) { throw "Release build failed ($LASTEXITCODE)" }
$relPath = Join-Path $root 'build\clean-130\off\CS1Turbo.dll'
$relAsm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($relPath))
if ($null -ne $relAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $false)) {
    throw 'RenderDiagProfiler leaked into standard release DLL!'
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
$relBytes = [IO.File]::ReadAllBytes($relPath)
foreach ($trig in 'SET_DAYTIME', 'RESTORE_DAYTIME', 'CAPTURE_PNG', 'fallbacks_by_reason', 'camera_mismatch', 'near_staged_before_tree_mgr', 'all_sources_enabled') {
    if (Test-Utf16String $relBytes $trig) {
        throw "RenderDiag trigger/telemetry string '$trig' leaked into standard release DLL!"
    }
}
$resName = 'CS1Turbo.Resources.cs1turbo-trees-win.bundle'
$resStream = $relAsm.GetManifestResourceStream($resName)
if ($null -eq $resStream -or $resStream.Length -le 0) {
    throw "Missing or empty embedded resource: $resName"
}
$expectedBundle = Join-Path $root 'assets\bundles\cs1turbo-trees-win.bundle'
$bundleLen = $resStream.Length
$resStream.Dispose()
if ((Test-Path -LiteralPath $expectedBundle) -and $bundleLen -ne (Get-Item -LiteralPath $expectedBundle).Length) {
    throw "Embedded bundle size ($bundleLen) != disk bundle size ($((Get-Item -LiteralPath $expectedBundle).Length))"
}
# Source check: must use LoadAllAssets<Shader>() and NOT declaration-name LoadAsset<Shader>("CS1Turbo/...")
$tiSrc = [IO.File]::ReadAllText((Join-Path $root 'src\Optimizations\TreeInstancer.cs'))
if ($tiSrc -notmatch 'LoadAllAssets<Shader>\(\)') {
    throw 'TreeInstancer.cs must load shaders via bundle.LoadAllAssets<Shader>()!'
}
if ($tiSrc -match 'LoadAsset<Shader>\(\s*"CS1Turbo/') {
    throw 'TreeInstancer.cs still contains declaration-name LoadAsset<Shader>("CS1Turbo/...")!'
}
if ($tiSrc -notmatch '_XYCAMap' -or $tiSrc -notmatch '_HasXycaMap') {
    throw 'TreeInstancer.cs must bind _XYCAMap and _HasXycaMap for CS1 tree cutout alpha!'
}
Write-Output "Release exclusion, bundle & LoadAllAssets: PASS ($resName = $bundleLen bytes, RenderDiagProfiler & triggers absent)"

# 2. Config defaults, SafeMode / FullRollback / Vanilla, XML round-trip & BenchRequest overrides
Write-Host '=== 2. Config, SafeMode, Rollback, XML & BenchRequest checks ==='
$cfgType = $relAsm.GetType('CS1Turbo.TurboConfig', $true)
$runtimeType = $relAsm.GetType('CS1Turbo.CS1TurboRuntime', $true)
$reqType = $relAsm.GetType('CS1Turbo.BenchRequest', $true)

$cfg = [Activator]::CreateInstance($cfgType)
if ($cfgType.GetField('EnableTreeInstancer').GetValue($cfg) -ne $false) {
    throw 'EnableTreeInstancer must default to false!'
}
if ($cfgType.GetField('EnableTreeInstancerAllSources').GetValue($cfg) -ne $false) {
    throw 'EnableTreeInstancerAllSources must default to false!'
}
if ($cfgType.GetField('EnableTreeInstancerLod').GetValue($cfg) -ne $true) {
    throw 'EnableTreeInstancerLod must default to true!'
}
if ($cfgType.GetField('EnableBuildingPropsCache').GetValue($cfg) -ne $false) {
    throw 'EnableBuildingPropsCache must remain default false!'
}

$ops = @{}
[Reflection.Emit.OpCodes].GetFields() | ForEach-Object {
    $op = $_.GetValue($null); $code = [int]$op.Value; if ($code -lt 0) { $code += 65536 }; $ops[$code] = $op
}
$applyProfile = $cfgType.GetMethod('ApplyProfile')
$apBytes = $applyProfile.GetMethodBody().GetILAsByteArray()
$tiStores = @()
$tiAllStores = @()
$prevOp = $null
for ($i = 0; $i -lt $apBytes.Length;) {
    $key = [int]$apBytes[$i]; $i++
    if ($key -eq 254) { $key = 65024 + [int]$apBytes[$i]; $i++ }
    $op = $ops[$key]
    if (!$op) { throw "Invalid IL opcode at $i in ApplyProfile" }
    if ($op.Name -eq 'stfld') {
        $member = $applyProfile.Module.ResolveMember([BitConverter]::ToInt32($apBytes, $i))
        if ($member.Name -eq 'EnableTreeInstancer') { $tiStores += $prevOp }
        if ($member.Name -eq 'EnableTreeInstancerAllSources') { $tiAllStores += $prevOp }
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
if ($tiStores.Count -ne 1 -or $tiStores[0] -ne 'ldc.i4.0') {
    throw "Expected ApplyProfile to store EnableTreeInstancer=false only once (Vanilla), got: $($tiStores -join ', ')"
}
if ($tiAllStores.Count -ne 1 -or $tiAllStores[0] -ne 'ldc.i4.0') {
    throw "Expected ApplyProfile to store EnableTreeInstancerAllSources=false only once (Vanilla), got: $($tiAllStores -join ', ')"
}

$cfgSafe = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('EnableTreeInstancer').SetValue($cfgSafe, $true)
$cfgType.GetField('EnableTreeInstancerAllSources').SetValue($cfgSafe, $true)
$cfgType.GetField('SafeMode').SetValue($cfgSafe, $true)
$runtimeType.GetMethod('EnforceSafetyPolicy', [Reflection.BindingFlags]'Public,NonPublic,Static').Invoke($null, @($cfgSafe)) | Out-Null
if ($cfgType.GetField('EnableTreeInstancer').GetValue($cfgSafe) -ne $false -or $cfgType.GetField('EnableTreeInstancerAllSources').GetValue($cfgSafe) -ne $false) {
    throw 'SafeMode did not disable EnableTreeInstancer / EnableTreeInstancerAllSources!'
}
$smField = $runtimeType.GetField('_safeModeActive', [Reflection.BindingFlags]'NonPublic,Static')
if ($null -ne $smField) { $smField.SetValue($null, $false) }

$cfgExp = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('EnableTreeInstancer').SetValue($cfgExp, $true)
$cfgType.GetField('EnableTreeInstancerAllSources').SetValue($cfgExp, $true)
$changed = [bool]$runtimeType.GetMethod('DisableExperimentalOptimizations', [Reflection.BindingFlags]'NonPublic,Static').Invoke($null, @($cfgExp))
if (-not $changed -or $cfgType.GetField('EnableTreeInstancer').GetValue($cfgExp) -ne $false -or $cfgType.GetField('EnableTreeInstancerAllSources').GetValue($cfgExp) -ne $false) {
    throw 'DisableExperimentalOptimizations did not disable EnableTreeInstancer / EnableTreeInstancerAllSources!'
}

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
$rbCalls = @(Get-CalledMethods ($runtimeType.GetMethod('FullRollbackToVanilla', [Reflection.BindingFlags]'Public,Static')))
foreach ($reqCall in 'CS1TurboRuntime.DisableExperimentalOptimizations', 'TreeInstancer.UpdateConfig', 'TreeInstancer.ReleaseAllBuffers') {
    if ($rbCalls -notcontains $reqCall) { throw "FullRollbackToVanilla missing expected call: $reqCall" }
}

$ser = [System.Xml.Serialization.XmlSerializer]::new($cfgType)
foreach ($val in $true, $false) {
    $src = [Activator]::CreateInstance($cfgType)
    $cfgType.GetField('EnableTreeInstancer').SetValue($src, $val)
    $cfgType.GetField('EnableTreeInstancerAllSources').SetValue($src, $val)
    $cfgType.GetField('EnableTreeInstancerLod').SetValue($src, (-not $val))
    $sw = [System.IO.StringWriter]::new()
    $ser.Serialize($sw, $src)
    $rt = $ser.Deserialize([System.IO.StringReader]::new($sw.ToString()))
    if ($cfgType.GetField('EnableTreeInstancer').GetValue($rt) -ne $val -or $cfgType.GetField('EnableTreeInstancerAllSources').GetValue($rt) -ne $val -or $cfgType.GetField('EnableTreeInstancerLod').GetValue($rt) -ne (-not $val)) {
        throw "XML round-trip mismatch for EnableTreeInstancer=$val"
    }
}
$rtLegacy = $ser.Deserialize([System.IO.StringReader]::new('<TurboConfig><Enabled>true</Enabled></TurboConfig>'))
if ($cfgType.GetField('EnableTreeInstancer').GetValue($rtLegacy) -ne $false -or $cfgType.GetField('EnableTreeInstancerAllSources').GetValue($rtLegacy) -ne $false -or $cfgType.GetField('EnableTreeInstancerLod').GetValue($rtLegacy) -ne $true) {
    throw 'Legacy XML defaults incorrect for TreeInstancer flags!'
}

$req = [Activator]::CreateInstance($reqType)
$reqCfg = [Activator]::CreateInstance($cfgType)
$applyOv = $reqType.GetMethod('ApplyPhaseAOverrides')
$tiReqField = $reqType.GetField('TreeInstancer')
$tiAllReqField = $reqType.GetField('TreeInstancerAllSources')
$tiReqField.SetValue($req, 2); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableTreeInstancer').GetValue($reqCfg) -ne $true -or $cfgType.GetField('EnableTreeInstancerLod').GetValue($reqCfg) -ne $true) { throw 'treeInstancer=2 failed' }
$tiReqField.SetValue($req, 1); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableTreeInstancer').GetValue($reqCfg) -ne $true -or $cfgType.GetField('EnableTreeInstancerLod').GetValue($reqCfg) -ne $false) { throw 'treeInstancer=1 failed' }
$tiReqField.SetValue($req, 0); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableTreeInstancer').GetValue($reqCfg) -ne $false) { throw 'treeInstancer=0 failed' }
$tiReqField.SetValue($req, -1); $cfgType.GetField('EnableTreeInstancer').SetValue($reqCfg, $true); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableTreeInstancer').GetValue($reqCfg) -ne $true) { throw 'treeInstancer=-1 failed' }
$tiAllReqField.SetValue($req, 1); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableTreeInstancerAllSources').GetValue($reqCfg) -ne $true) { throw 'treeInstancerAllSources=1 failed' }
$tiAllReqField.SetValue($req, 0); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableTreeInstancerAllSources').GetValue($reqCfg) -ne $false) { throw 'treeInstancerAllSources=0 failed' }
$tiAllReqField.SetValue($req, -1); $cfgType.GetField('EnableTreeInstancerAllSources').SetValue($reqCfg, $true); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableTreeInstancerAllSources').GetValue($reqCfg) -ne $true) { throw 'treeInstancerAllSources=-1 failed' }
Write-Output 'Config/SafeMode/FullRollback/Vanilla/XML/BenchRequest checks: PASS'

# 3. IL zero-allocation check on ALL 10 TreeInstancer hot methods
Write-Host '=== 3. TreeInstancer hot-method IL zero-alloc check ==='
$tiType = $relAsm.GetType('CS1Turbo.Optimizations.TreeInstancer', $true)
function Get-Allocs([Reflection.MethodInfo]$fn) {
    $bytes = $fn.GetMethodBody().GetILAsByteArray()
    for ($i = 0; $i -lt $bytes.Length;) {
        $key = [int]$bytes[$i]; $i++
        if ($key -eq 254) { $key = 65024 + [int]$bytes[$i]; $i++ }
        $op = $ops[$key]
        if (!$op) { throw "Invalid IL opcode at $i in $($fn.Name)" }
        if ($op.Name -in 'newobj', 'newarr', 'box') {
            $member = $fn.Module.ResolveMember([BitConverter]::ToInt32($bytes, $i))
            "$($fn.Name) $($op.Name) $($member.DeclaringType).$($member.Name)"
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
$hotFlags = [Reflection.BindingFlags]'Public,NonPublic,Static'
$hotNames = @(
    'BeginFrameStaging', 'BeginRenderingPostfix', 'IsAssetEditorActive',
    'EndRenderingPrefix', 'EndRenderingFinalizer', 'RenderInstancePrefix',
    'IsInfoModeNone', 'TryStageInstance', 'FlushNear', 'FlushLod',
    'SyncLodMaterialProperties', 'ReplayUnflushedToVanilla', 'GammaToLinear',
    'DrainRetiredBuffers'
)
$allocs = @()
foreach ($n in $hotNames) {
    $m = $tiType.GetMethod($n, $hotFlags)
    if ($null -eq $m) { throw "Missing TreeInstancer method: $n" }
    $allocs += @(Get-Allocs $m)
}
if ($allocs.Count -ne 0) {
    throw "Allocations found in TreeInstancer hot methods: $($allocs -join '; ')"
}
Write-Output "TreeInstancer hot-method IL check: PASS ($($hotNames.Count) methods, 0 newobj/newarr/box)"

# 4. Functional unit tests + _isPatched/_runtimeEnabled invariants
Write-Host '=== 4. TreeInstancer functional unit & state invariant tests ==='
function Get-Prop([string]$name) { $tiType.GetProperty($name, $hotFlags).GetValue($null, $null) }
$resetFn = $tiType.GetMethod('ResetTestState', $hotFlags)
$cfgFn = $tiType.GetMethod('ConfigureForTest', $hotFlags)
$setPatchedFn = $tiType.GetMethod('SetPatchedStateForTest', $hotFlags)
$updateCfgFn = $tiType.GetMethod('UpdateConfig', $hotFlags)
$regFn = $tiType.GetMethod('RegisterTestPrefab', $hotFlags)
$stageFn = $tiType.GetMethod('SimulateStageForTest', $hotFlags)
$flushFn = $tiType.GetMethod('SimulateFlushForTest', $hotFlags)
$relFn = $tiType.GetMethod('ReleaseAllBuffers', $hotFlags)
$errFn = $tiType.GetMethod('SimulateErrorForTest', $hotFlags)
$extFn = $tiType.GetMethod('GetExtendedStatsSnapshot', $hotFlags)

# 4.0 _isPatched / _backend / _runtimeEnabled invariants (all 4 combinations)
$onCfg = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('Enabled').SetValue($onCfg, $true)
$cfgType.GetField('EnableTreeInstancer').SetValue($onCfg, $true)
$cfgType.GetField('EnableTreeInstancerLod').SetValue($onCfg, $true)
foreach ($case in @(
    @{ P = $false; B = 0; Expect = $false },
    @{ P = $true;  B = 0; Expect = $false },
    @{ P = $false; B = 1; Expect = $false },
    @{ P = $true;  B = 1; Expect = $true  }
)) {
    $resetFn.Invoke($null, @()) | Out-Null
    $setPatchedFn.Invoke($null, [object[]]@($case.P, $case.B)) | Out-Null
    $updateCfgFn.Invoke($null, @($onCfg)) | Out-Null
    if ((Get-Prop 'IsRuntimeEnabled') -ne $case.Expect) {
        throw "State invariant failed for patched=$($case.P) backend=$($case.B): got $(Get-Prop 'IsRuntimeEnabled') expected $($case.Expect)"
    }
}

$vPos = [UnityEngine.Vector3]::new(10, 5, 20)
$vIdx = [UnityEngine.Vector4]::new(1, 0, 0, 0)
function Do-Stage([int]$slot, [bool]$isLod) {
    [bool]$stageFn.Invoke($null, [object[]]@($slot, $isLod, $vPos, [single]1.0, [single]1.0, $vIdx, $false))
}
function Do-Flush {
    $a = [object[]]@([int]0, [int]0, [int]0, [int]0)
    $flushFn.Invoke($null, $a) | Out-Null
    [pscustomobject]@{ NearBatches = $a[0]; LodBatches = $a[1]; NearInsts = $a[2]; LodInsts = $a[3] }
}

$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $true, 1, $false, 0)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 8, 8)) | Out-Null
if (Do-Stage 0 $false) { throw 'Should bypass when _inTreeEndRendering == false' }
if (Do-Stage 0 $true) { throw 'Should bypass LOD when _inTreeEndRendering == false' }
$f = Do-Flush
if ($f.NearInsts -ne 0 -or $f.LodInsts -ne 0 -or (Get-Prop 'VanillaFallbacksLastFrame') -ne 2) { throw 'Outside-EndRendering counts invalid' }
$fbSnapFn = $tiType.GetMethod('GetFallbackTelemetrySnapshot', $hotFlags)
if ($null -eq $fbSnapFn) { throw 'Missing GetFallbackTelemetrySnapshot' }
function Get-FbSnap {
    $a = [object[]]@([long]0,[long]0,[long]0,[long]0,[long]0,[long]0,[long]0,[long]0,[long]0,[int]0,[int]0,[int]0,[int]0)
    $fbSnapFn.Invoke($null, $a) | Out-Null
    [pscustomobject]@{
        OutsideWindow = $a[0]; NullArg = $a[1]; InfoMode = $a[2]; PrefabRejected = $a[3]
        LodDisabled = $a[4]; NotEligible = $a[5]; Capacity = $a[6]; Exception = $a[7]; FlushReplay = $a[8]
        RegPrefabs = $a[9]; NearElig = $a[10]; LodElig = $a[11]; RejPrefabs = $a[12]
    }
}
$fb1 = Get-FbSnap
if ($fb1.OutsideWindow -ne 2 -or $fb1.RegPrefabs -ne 1 -or $fb1.NearElig -ne 1 -or $fb1.LodElig -ne 1) {
    throw "Outside-EndRendering fallback telemetry mismatch: $($fb1 | ConvertTo-Json -Compress)"
}

$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $true, 1, $true, 3)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 8, 8)) | Out-Null
if (Do-Stage 0 $false) { throw 'Should bypass when InfoMode != None' }
$null = Do-Flush
$fb2 = Get-FbSnap
if ($fb2.InfoMode -ne 1 -or (Get-Prop 'VanillaFallbacksLastFrame') -ne 1) {
    throw "InfoMode fallback telemetry mismatch: $($fb2 | ConvertTo-Json -Compress)"
}

$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $true, 1, $true, 0)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 3, 4)) | Out-Null
$regFn.Invoke($null, [object[]]@(1, $false, $false, 0, 0)) | Out-Null
$staged = 0; $fellBack = 0
for ($i = 0; $i -lt 5; $i++) { if (Do-Stage 0 $false) { $staged++ } else { $fellBack++ } }
for ($i = 0; $i -lt 6; $i++) { if (Do-Stage 0 $true)  { $staged++ } else { $fellBack++ } }
for ($i = 0; $i -lt 2; $i++) { if (Do-Stage 1 $false) { $staged++ } else { $fellBack++ } }
$f = Do-Flush
$fbCount = [long](Get-Prop 'VanillaFallbacksLastFrame')
if ($f.NearInsts -ne 3 -or $f.LodInsts -ne 4 -or ($f.NearInsts + $f.LodInsts + $fbCount) -ne 13 -or $fbCount -ne $fellBack) {
    throw 'Overflow / zero-loss parity check failed'
}
$fb3 = Get-FbSnap
$fb3Sum = $fb3.NullArg + $fb3.InfoMode + $fb3.PrefabRejected + $fb3.LodDisabled + $fb3.NotEligible + $fb3.Capacity + $fb3.Exception + $fb3.FlushReplay
if ($fb3.Capacity -ne 4 -or $fb3.NotEligible -ne 2 -or $fb3Sum -ne $fbCount -or $fb3.OutsideWindow -ne 0) {
    throw "Overflow fallback telemetry mismatch (sum=$fb3Sum fbCount=$fbCount): $($fb3 | ConvertTo-Json -Compress)"
}

$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $false, 1, $true, 0)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 10, 10)) | Out-Null
if (-not (Do-Stage 0 $false) -or (Do-Stage 0 $true)) { throw 'Near-only gating failed' }
$null = Do-Flush
$fb4 = Get-FbSnap
$fb4Sum = $fb4.NullArg + $fb4.InfoMode + $fb4.PrefabRejected + $fb4.LodDisabled + $fb4.NotEligible + $fb4.Capacity + $fb4.Exception + $fb4.FlushReplay
if ($fb4.LodDisabled -ne 1 -or $fb4Sum -ne (Get-Prop 'VanillaFallbacksLastFrame')) {
    throw "Near-only LodDisabled telemetry mismatch: $($fb4 | ConvertTo-Json -Compress)"
}

$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $true, 2, $true, 0)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 1250, 10)) | Out-Null
for ($i = 0; $i -lt 1200; $i++) { if (-not (Do-Stage 0 $false)) { throw "DMI stage failed at $i" } }
if (Do-Stage 0 $true) { throw 'DMI fallback must bypass Indirect LOD' }
$f = Do-Flush
if ($f.NearInsts -ne 1200 -or $f.NearBatches -ne 3) { throw 'DMI 500-instance chunking failed' }

# Extended stats snapshot sanity
$extArgs = [object[]]@($false, $false, $false, '', $false, 0, '', 0, 0, 0, 0, [long]0, [long]0, $false)
$extFn.Invoke($null, $extArgs) | Out-Null
if ($extArgs[9] -ne 1200 -or $extArgs[7] -ne 3) { throw "GetExtendedStatsSnapshot mismatch: nearInsts=$($extArgs[9]) nearBatches=$($extArgs[7])" }

$relFn.Invoke($null, @()) | Out-Null
$relFn.Invoke($null, @()) | Out-Null

$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $true, 1, $true, 0)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 8, 8)) | Out-Null
$ex = [InvalidOperationException]::new('Simulated TreeInstancer error')
$t1 = [bool]$errFn.Invoke($null, @($ex))
$t2 = [bool]$errFn.Invoke($null, @($ex))
$t3 = [bool]$errFn.Invoke($null, @($ex))
if ($t1 -or $t2 -or (-not $t3) -or (Do-Stage 0 $false)) { throw '3-error trip check failed' }
$resetFn.Invoke($null, @()) | Out-Null

# 4.1 All-sources capture window, camera isolation, AssetEditor guard, aborted-frame reset & mod compatibility IL checks
$cfgAllFn = $tiType.GetMethod('ConfigureAllSourcesForTest', $hotFlags)
$stageCamFn = $tiType.GetMethod('SimulateStageWithCameraForTest', $hotFlags)
$beginPostFn = $tiType.GetMethod('BeginRenderingPostfix', $hotFlags)
$endPreFn = $tiType.GetMethod('EndRenderingPrefix', $hotFlags)
$srcSnapFn = $tiType.GetMethod('GetSourceTelemetrySnapshot', $hotFlags)
$camMain = [Runtime.Serialization.FormatterServices]::GetUninitializedObject([RenderManager+CameraInfo])
$camOther = [Runtime.Serialization.FormatterServices]::GetUninitializedObject([RenderManager+CameraInfo])
function Do-StageCam($cam, [int]$slot, [bool]$isLod) {
    [bool]$stageCamFn.Invoke($null, [object[]]@($cam, $slot, $isLod, $vPos, [single]1.0, [single]1.0, $vIdx, $false))
}
function Get-SrcSnap {
    $a = [object[]]@($false, [int]0, [int]0, [int]0, [int]0, [long]0)
    $srcSnapFn.Invoke($null, $a) | Out-Null
    [pscustomobject]@{ AllSources = $a[0]; NearPreTm = $a[1]; NearInTm = $a[2]; LodPreTm = $a[3]; LodInTm = $a[4]; CamMismatch = $a[5] }
}

# 4.1a Standalone-only (allSources=false): BeginRenderingPostfix MUST NOT open window
$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $false, 1, $false, 0)) | Out-Null
$cfgAllFn.Invoke($null, [object[]]@($false, $false)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 16, 16)) | Out-Null
$beginPostFn.Invoke($null, @($camMain)) | Out-Null
if (Do-StageCam $camMain 0 $false) { throw 'Standalone-only mode must NOT stage before TreeManager.EndRenderingImpl!' }
$endPreFn.Invoke($null, @($camMain)) | Out-Null
if (-not (Do-StageCam $camMain 0 $false)) { throw 'Standalone-only mode failed inside EndRenderingImpl' }
$fSa = Do-Flush
$fbSa = Get-FbSnap
$srcSa = Get-SrcSnap
if ($fSa.NearInsts -ne 1 -or $fbSa.OutsideWindow -ne 1 -or $srcSa.NearPreTm -ne 0 -or $srcSa.NearInTm -ne 1) {
    throw "Standalone-only telemetry mismatch: near=$($fSa.NearInsts) out=$($fbSa.OutsideWindow) pre=$($srcSa.NearPreTm) in=$($srcSa.NearInTm)"
}

# 4.1b All-sources (allSources=true): 5 pre-TreeMgr + 1 camera_mismatch + 1 null_arg + EndRenderingPrefix preserves + 3 in-TreeMgr = 8 near / 1 batch
$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $false, 1, $false, 0)) | Out-Null
$cfgAllFn.Invoke($null, [object[]]@($true, $false)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 16, 16)) | Out-Null
$beginPostFn.Invoke($null, @($camMain)) | Out-Null
for ($i = 0; $i -lt 5; $i++) { if (-not (Do-StageCam $camMain 0 $false)) { throw "AllSources pre-TM stage failed at $i" } }
if (Do-StageCam $camOther 0 $false) { throw 'Secondary camera MUST be rejected as camera_mismatch!' }
if (Do-StageCam $null 0 $false) { throw 'Null camera (TreeTool/DefaultTool) MUST be rejected as null_arg!' }
$endPreFn.Invoke($null, @($camMain)) | Out-Null
for ($i = 0; $i -lt 3; $i++) { if (-not (Do-StageCam $camMain 0 $false)) { throw "AllSources in-TM stage failed at $i" } }
$fAll = Do-Flush
$fbAll = Get-FbSnap
$srcAll = Get-SrcSnap
$fbTotAll = [long](Get-Prop 'VanillaFallbacksLastFrame')
$inWinSum = $fbAll.NullArg + $srcAll.CamMismatch + $fbAll.InfoMode + $fbAll.PrefabRejected + $fbAll.LodDisabled + $fbAll.NotEligible + $fbAll.Capacity + $fbAll.Exception + $fbAll.FlushReplay
if ($fAll.NearInsts -ne 8 -or $fAll.NearBatches -ne 1 -or $srcAll.NearPreTm -ne 5 -or $srcAll.NearInTm -ne 3 -or $srcAll.CamMismatch -ne 1 -or $fbAll.NullArg -ne 1 -or $fbAll.OutsideWindow -ne 0 -or $fbTotAll -ne 2 -or $inWinSum -ne $fbTotAll) {
    throw "AllSources flow mismatch: near=$($fAll.NearInsts)/$($fAll.NearBatches) pre=$($srcAll.NearPreTm) in=$($srcAll.NearInTm) camMis=$($srcAll.CamMismatch) null=$($fbAll.NullArg) out=$($fbAll.OutsideWindow) fb=$fbTotAll sum=$inWinSum"
}
# Post-flush call MUST hit outside_window
if (Do-StageCam $camMain 0 $false) { throw 'Post-flush call must NOT stage outside window!' }
$endPreFn.Invoke($null, @($camMain)) | Out-Null
$null = Do-Flush
$fbPost = Get-FbSnap
if ($fbPost.OutsideWindow -ne 1) { throw "Expected post-flush OutsideWindow=1, got $($fbPost.OutsideWindow)" }

# 4.1c Asset Editor guard: BeginRenderingPostfix stays closed
$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $false, 1, $false, 0)) | Out-Null
$cfgAllFn.Invoke($null, [object[]]@($true, $true)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 16, 16)) | Out-Null
$beginPostFn.Invoke($null, @($camMain)) | Out-Null
if (Do-StageCam $camMain 0 $false) { throw 'AssetEditor mode must NOT open all-sources window!' }
$endPreFn.Invoke($null, @($camMain)) | Out-Null
$null = Do-Flush
if ((Get-FbSnap).OutsideWindow -ne 1) { throw 'Expected AssetEditor bypass to increment OutsideWindow' }

# 4.1d Aborted-frame reset: second BeginRenderingPostfix clears stale staged instances (no duplication/leak)
$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $false, 1, $false, 0)) | Out-Null
$cfgAllFn.Invoke($null, [object[]]@($true, $false)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 16, 16)) | Out-Null
$beginPostFn.Invoke($null, @($camMain)) | Out-Null
for ($i = 0; $i -lt 4; $i++) { if (-not (Do-StageCam $camMain 0 $false)) { throw 'Aborted frame initial stage failed' } }
$beginPostFn.Invoke($null, @($camMain)) | Out-Null
for ($i = 0; $i -lt 2; $i++) { if (-not (Do-StageCam $camMain 0 $false)) { throw 'Recovered frame stage failed' } }
$endPreFn.Invoke($null, @($camMain)) | Out-Null
$fRec = Do-Flush
$srcRec = Get-SrcSnap
if ($fRec.NearInsts -ne 2 -or $srcRec.NearPreTm -ne 2) { throw "Aborted frame leaked stale instances: near=$($fRec.NearInsts) pre=$($srcRec.NearPreTm)" }

# 4.1e Compatibility IL checks: BuildingPropsCache composes cleanly; TreeInstancer does NOT patch BuildingAI/BuildingManager/NetLane/NetManager
$bpcType = $relAsm.GetType('CS1Turbo.Optimizations.BuildingPropsCache', $true)
$bpcCalls = @(Get-CalledMethods ($bpcType.GetMethod('RenderSlice', $hotFlags)))
if ($bpcCalls -notcontains 'TreeInstance.RenderInstance') {
    throw 'BuildingPropsCache.RenderSlice must route trees through TreeInstance.RenderInstance!'
}
function Get-ReferencedTypes([Reflection.MethodBase]$fn) {
    $bytes = $fn.GetMethodBody().GetILAsByteArray()
    for ($i = 0; $i -lt $bytes.Length;) {
        $key = [int]$bytes[$i]; $i++
        if ($key -eq 254) { $key = 65024 + [int]$bytes[$i]; $i++ }
        $op = $ops[$key]
        if (!$op) { throw "Invalid IL opcode at $i in $($fn.Name)" }
        if ($op.Name -in 'ldtoken', 'call', 'callvirt') {
            try {
                $member = $fn.Module.ResolveMember([BitConverter]::ToInt32($bytes, $i))
                if ($member -is [Type]) { $member.Name }
                elseif ($member.DeclaringType) { $member.DeclaringType.Name }
            } catch {}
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
$tiInstall = $tiType.GetMethod('InstallPatches', $hotFlags)
$tiInstallRefs = @(Get-ReferencedTypes $tiInstall)
foreach ($nested in $tiType.GetNestedTypes([Reflection.BindingFlags]'Public,NonPublic')) {
    foreach ($nm in $nested.GetMethods([Reflection.BindingFlags]'Instance,Static,Public,NonPublic,DeclaredOnly')) {
        if ($nm.GetMethodBody()) { $tiInstallRefs += @(Get-ReferencedTypes $nm) }
    }
}
foreach ($forbidden in 'BuildingAI', 'BuildingManager', 'NetLane', 'NetManager') {
    if ($tiInstallRefs -contains $forbidden) {
        throw "TreeInstancer.InstallPatches must NOT reference/patch $forbidden (keeps Network Anarchy & BuildingPropsCache orthogonal)!"
    }
}

if ($null -ne $tiType.GetMethod('LogLodAtlasDiagnosticsOnce', $hotFlags)) {
    throw 'LogLodAtlasDiagnosticsOnce leaked into standard release DLL!'
}
$g2lFn = $tiType.GetMethod('GammaToLinear', $hotFlags)
foreach ($gc in @(@{ X = [single]0.0; E = 0.0 }, @{ X = [single]0.5; E = 0.21404 }, @{ X = [single]0.73; E = 0.49102 }, @{ X = [single]1.0; E = 1.0 })) {
    $gv = [double]$g2lFn.Invoke($null, [object[]]@($gc.X))
    if ([Math]::Abs($gv - $gc.E) -gt 0.002) {
        throw "GammaToLinear($($gc.X))=$gv deviated from expected $($gc.E) by > 0.002"
    }
}
$lodShPath = Join-Path $root 'unity-lab\Assets\Shaders\CS1Turbo_TreeLodIndirect.shader'
$lodShTxt = [IO.File]::ReadAllText($lodShPath)
foreach ($tok in 'PREPASSBASE', 'PREPASSFINAL', 'DEFERRED', 'FORWARDBASE', 'SHADOWCASTER', 'multi_compile_prepassfinal', 'UNITY_HDR_ON', '_HasXycaMap', '_HasShadowAMap', 'centerOffsetY') {
    if ($lodShTxt -notmatch [regex]::Escape($tok)) {
        throw "CS1Turbo_TreeLodIndirect.shader missing required token: $tok"
    }
}
$lodShCode = (($lodShTxt -split "`r?`n") | Where-Object { $_ -notmatch '^\s*//' }) -join "`n"
if ($lodShCode -match '_ShadowMatrix') {
    throw 'CS1Turbo_TreeLodIndirect.shader must NOT reference _ShadowMatrix (not bound on CS1 m_lodMaterial)!'
}
if ($lodShCode -match '1\.0\s*-\s*xyca\.b') {
    throw 'CS1Turbo_TreeLodIndirect.shader must use straight colorMask = xyca.b (not 1.0 - xyca.b)!'
}
if ($lodShCode -notmatch 'backPush') {
    throw 'CS1Turbo_TreeLodIndirect.shader SHADOWCASTER must include backPush offset to avoid flat-quad self-shadowing!'
}
$resetFn.Invoke($null, @()) | Out-Null
Write-Output 'TreeInstancer unit & invariant tests: PASS (4 state invariants, bypass/overflow/zero-loss, Near-only, DMI 500-chunk, AllSources pre/in-TM + camera isolation + AssetEditor + aborted-frame reset, BPC/NetAnarchy IL compat, GammaToLinear cubic parity, LOD shader contract, ext stats, idempotent release, 3-error trip)'

# 5. -RenderDiag build + Toolhelp32 + triggers + tree_instancer export
Write-Host '=== 5. -RenderDiag build, Toolhelp32, triggers & export check ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -RenderDiag
if ($LASTEXITCODE -ne 0) { throw "RenderDiag build failed ($LASTEXITCODE)" }
$diagPath = Join-Path $root 'build\v13-diag\RENDER_DIAG\CS1Turbo.dll'
$diagAsm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($diagPath))
$rdType = $diagAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $true)
$osArgs = [object[]]@([int]0, [double]0.0, [int]0)
$osOk = [bool]$rdType.GetMethod('CaptureOsThreadDiffForTest', $hotFlags).Invoke($null, $osArgs)
$osMethod = [string]$rdType.GetProperty('LastOsThreadMethod', $hotFlags).GetValue($null, $null)
if (-not $osOk -or $osArgs[0] -le 0 -or $osMethod -notlike 'Toolhelp32+GetThreadTimes*') {
    throw "Toolhelp32 OS-thread check failed: ok=$osOk method=$osMethod threads=$($osArgs[0])"
}
if ($null -eq $rdType.GetMethod('WriteTreeInstancerJson', $hotFlags)) { throw 'Missing WriteTreeInstancerJson' }
$diagBytes = [IO.File]::ReadAllBytes($diagPath)
$diagTiType = $diagAsm.GetType('CS1Turbo.Optimizations.TreeInstancer', $true)
if ($null -eq $diagTiType.GetMethod('LogLodAtlasDiagnosticsOnce', $hotFlags)) {
    throw 'Missing LogLodAtlasDiagnosticsOnce in -RenderDiag DLL'
}
foreach ($trig in 'SET_DAYTIME', 'RESTORE_DAYTIME', 'CAPTURE_PNG', 'SET_OPT ', 'gc_collections', 'top_frame_spikes', 'building_props_cache', 'fallbacks_by_reason', 'camera_mismatch', 'near_staged_before_tree_mgr') {
    if (-not (Test-Utf16String $diagBytes $trig)) { throw "Missing RenderDiag trigger/telemetry $trig in -RenderDiag DLL" }
}
$diagRes = $diagAsm.GetManifestResourceStream($resName)
if ($null -eq $diagRes -or $diagRes.Length -ne $bundleLen) { throw 'Bundle missing/mismatched in -RenderDiag DLL' }
$diagRes.Dispose()
Write-Output "RenderDiag Toolhelp32, triggers & export: PASS (method=$osMethod, threads=$($osArgs[0]), bundle=$bundleLen B)"

# 6. Smoke & Bench self-tests, preflights & negative fail-fast tests (backend=None MUST exit non-zero)
Write-Host '=== 6. Smoke & Bench self-tests, preflights & negative fail-fast ==='
function Invoke-ScriptCapture([string[]]$scriptArgs) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = (& powershell.exe -NoProfile -ExecutionPolicy RemoteSigned @scriptArgs 2>&1 | Out-String)
        return [pscustomobject]@{ Code = $LASTEXITCODE; Output = $out }
    } finally {
        $ErrorActionPreference = $prev
    }
}

$rSmokeSelf = Invoke-ScriptCapture @('-File', "$root\scripts\SmokeTreeInstancer130.ps1", '-SelfTest')
if ($rSmokeSelf.Code -ne 0) { throw "SmokeTreeInstancer130 -SelfTest failed ($($rSmokeSelf.Code)): $($rSmokeSelf.Output)" }
Write-Output 'SmokeTreeInstancer130 synthetic self-test: PASS'

$hostBusy = $null -ne (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue)
$rSmokePre = Invoke-ScriptCapture @('-File', "$root\scripts\SmokeTreeInstancer130.ps1", '-NearOnly', '-AllSources')
if ($hostBusy) {
    if ($rSmokePre.Code -eq 0 -or $rSmokePre.Output -notmatch 'Close Cities and Lossless Scaling') {
        throw "SmokeTreeInstancer130 preflight should block when host busy! exit=$($rSmokePre.Code) out=$($rSmokePre.Output)"
    }
    Write-Output 'SmokeTreeInstancer130 preflight (-NearOnly -AllSources): PASS (correctly blocked while LosslessScaling/Cities running)'
} elseif ($rSmokePre.Code -ne 0) {
    throw "SmokeTreeInstancer130 preflight failed ($($rSmokePre.Code)): $($rSmokePre.Output)"
} else {
    if ($rSmokePre.Output -notmatch 'AllSources=True') {
        throw "SmokeTreeInstancer130 preflight did not report AllSources=True: $($rSmokePre.Output)"
    }
    Write-Output 'SmokeTreeInstancer130 preflight (-NearOnly -AllSources): PASS'
}

$rBenchSelf = Invoke-ScriptCapture @('-File', "$root\scripts\BenchTreeInstancer130.ps1", '-SelfTest')
if ($rBenchSelf.Code -ne 0) { throw "BenchTreeInstancer130 -SelfTest failed ($($rBenchSelf.Code)): $($rBenchSelf.Output)" }
Write-Output 'BenchTreeInstancer130 synthetic self-test: PASS'

$rBenchPre = Invoke-ScriptCapture @('-File', "$root\scripts\BenchTreeInstancer130.ps1", '-NearOnly', '-AllSources')
if ($hostBusy) {
    if ($rBenchPre.Code -eq 0 -or $rBenchPre.Output -notmatch 'Close Cities and Lossless Scaling') {
        throw "BenchTreeInstancer130 preflight should block when host busy! exit=$($rBenchPre.Code) out=$($rBenchPre.Output)"
    }
    Write-Output 'BenchTreeInstancer130 preflight (-NearOnly -AllSources): PASS (correctly blocked while LosslessScaling/Cities running)'
} elseif ($rBenchPre.Code -ne 0) {
    throw "BenchTreeInstancer130 preflight failed ($($rBenchPre.Code)): $($rBenchPre.Output)"
} else {
    if ($rBenchPre.Output -notmatch 'AllSources=True') {
        throw "BenchTreeInstancer130 preflight did not report AllSources=True: $($rBenchPre.Output)"
    }
    Write-Output 'BenchTreeInstancer130 preflight (-NearOnly -AllSources): PASS'
}

# Negative fail-fast test 1: SmokeTreeInstancer130.ps1 MUST reject synthetic TI_ON JSON with backend=None
$tmpBad = Join-Path $env:TEMP ("ti_bad_" + [guid]::NewGuid().ToString('N') + '.json')
try {
    '{"tree_instancer":{"enabled":true,"patched":false,"backend":"None","near_batches":0,"lod_batches":0,"near_instances":0,"lod_instances":0,"flush_errors":0,"tripped":false},"draw_call_data_snapshot":{"managers":[{"name":"TreeManager","default":98,"lod":172,"real_submissions":270}]}}' | Set-Content -LiteralPath $tmpBad -Encoding UTF8
    $rSmokeNeg = Invoke-ScriptCapture @('-File', "$root\scripts\SmokeTreeInstancer130.ps1", '-ValidateJson', $tmpBad)
    if ($rSmokeNeg.Code -eq 0 -or $rSmokeNeg.Output -notmatch 'INVALID') {
        throw "SmokeTreeInstancer130 failed to reject backend=None! exit=$($rSmokeNeg.Code) out=$($rSmokeNeg.Output)"
    }
    Write-Output "Smoke fail-fast negative test: PASS (exit=$($rSmokeNeg.Code), rejected backend=None)"
} finally {
    if (Test-Path -LiteralPath $tmpBad) { Remove-Item -LiteralPath $tmpBad -Force -ErrorAction SilentlyContinue }
}

# Negative fail-fast test 2: BenchTreeInstancer130.ps1 -ReprocessDir MUST reject 0502ec105cbb (backend=None)
$badRunDir = Join-Path $root 'benchmarks\backup\TreeInstancerAB\0502ec105cbb'
if (Test-Path -LiteralPath $badRunDir) {
    $rBenchNeg = Invoke-ScriptCapture @('-File', "$root\scripts\BenchTreeInstancer130.ps1", '-ReprocessDir', $badRunDir)
    if ($rBenchNeg.Code -eq 0 -or $rBenchNeg.Output -notmatch 'INVALID') {
        throw "BenchTreeInstancer130 failed to reject 0502ec105cbb! exit=$($rBenchNeg.Code) out=$($rBenchNeg.Output)"
    }
    Write-Output "Bench fail-fast negative test (0502ec105cbb): PASS (exit=$($rBenchNeg.Code), marked INVALID)"
} else {
    Write-Output 'Bench fail-fast negative test: SKIP (0502ec105cbb dir absent)'
}

$rCombSelf = Invoke-ScriptCapture @('-File', "$root\scripts\BenchCombined130.ps1", '-SelfTest')
if ($rCombSelf.Code -ne 0) { throw "BenchCombined130 -SelfTest failed ($($rCombSelf.Code)): $($rCombSelf.Output)" }
Write-Output 'BenchCombined130 synthetic self-test: PASS'

$rCombPre = Invoke-ScriptCapture @('-File', "$root\scripts\BenchCombined130.ps1")
if ($hostBusy) {
    if ($rCombPre.Code -eq 0 -or $rCombPre.Output -notmatch 'Close Cities and Lossless Scaling') {
        throw "BenchCombined130 preflight should block when host busy! exit=$($rCombPre.Code) out=$($rCombPre.Output)"
    }
    Write-Output 'BenchCombined130 preflight: PASS (correctly blocked while LosslessScaling/Cities running)'
} elseif ($rCombPre.Code -ne 0) {
    throw "BenchCombined130 preflight failed ($($rCombPre.Code)): $($rCombPre.Output)"
} else {
    Write-Output 'BenchCombined130 preflight: PASS'
}

Write-Host '=== V13Step22Checks: ALL PASS ===' -ForegroundColor Green
