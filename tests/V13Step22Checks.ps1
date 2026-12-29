# Offline verification for CS1 Turbo v1.3 Step 2.2 (TreeInstancer + embedded tree bundle + RenderDiag export).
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

# 1. Build standard release DLL & verify RenderDiagProfiler excluded + tree bundle embedded
Write-Host '=== 1. Standard release build, exclusion & embedded bundle check ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -NoDeploy -Isolated
if ($LASTEXITCODE -ne 0) { throw "Release build failed ($LASTEXITCODE)" }
$relPath = Join-Path $root 'build\clean-123\off\CS1Turbo.dll'
$relAsm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($relPath))
if ($null -ne $relAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $false)) {
    throw 'RenderDiagProfiler leaked into standard release DLL!'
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
Write-Output "Release exclusion & embedded bundle: PASS ($resName = $bundleLen bytes, RenderDiagProfiler absent)"

# 2. Config defaults, SafeMode / FullRollback / Vanilla, XML round-trip & BenchRequest overrides
Write-Host '=== 2. Config, SafeMode, Rollback, XML & BenchRequest checks ==='
$cfgType = $relAsm.GetType('CS1Turbo.TurboConfig', $true)
$runtimeType = $relAsm.GetType('CS1Turbo.CS1TurboRuntime', $true)
$reqType = $relAsm.GetType('CS1Turbo.BenchRequest', $true)

$cfg = [Activator]::CreateInstance($cfgType)
if ($cfgType.GetField('EnableTreeInstancer').GetValue($cfg) -ne $false) {
    throw 'EnableTreeInstancer must default to false!'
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
# Inspect ApplyProfile IL (avoid CLR4 offline ECall JIT issue on Balanced's SystemInfo.graphicsMemorySize)
$applyProfile = $cfgType.GetMethod('ApplyProfile')
$apBytes = $applyProfile.GetMethodBody().GetILAsByteArray()
$tiStores = @()
$prevOp = $null
for ($i = 0; $i -lt $apBytes.Length;) {
    $key = [int]$apBytes[$i]; $i++
    if ($key -eq 254) { $key = 65024 + [int]$apBytes[$i]; $i++ }
    $op = $ops[$key]
    if (!$op) { throw "Invalid IL opcode at $i in ApplyProfile" }
    if ($op.Name -eq 'stfld') {
        $member = $applyProfile.Module.ResolveMember([BitConverter]::ToInt32($apBytes, $i))
        if ($member.Name -eq 'EnableTreeInstancer') { $tiStores += $prevOp }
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

# SafeMode & DisableExperimentalOptimizations
$cfgSafe = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('EnableTreeInstancer').SetValue($cfgSafe, $true)
$cfgType.GetField('SafeMode').SetValue($cfgSafe, $true)
$runtimeType.GetMethod('EnforceSafetyPolicy', [Reflection.BindingFlags]'Public,NonPublic,Static').Invoke($null, @($cfgSafe)) | Out-Null
if ($cfgType.GetField('EnableTreeInstancer').GetValue($cfgSafe) -ne $false) {
    throw 'SafeMode did not disable EnableTreeInstancer!'
}
$smField = $runtimeType.GetField('_safeModeActive', [Reflection.BindingFlags]'NonPublic,Static')
if ($null -ne $smField) { $smField.SetValue($null, $false) }

$cfgExp = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('EnableTreeInstancer').SetValue($cfgExp, $true)
$changed = [bool]$runtimeType.GetMethod('DisableExperimentalOptimizations', [Reflection.BindingFlags]'NonPublic,Static').Invoke($null, @($cfgExp))
if (-not $changed -or $cfgType.GetField('EnableTreeInstancer').GetValue($cfgExp) -ne $false) {
    throw 'DisableExperimentalOptimizations did not disable EnableTreeInstancer!'
}

# Inspect FullRollbackToVanilla IL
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
    if ($rbCalls -notcontains $reqCall) {
        throw "FullRollbackToVanilla missing expected call: $reqCall"
    }
}

# XML round-trip
$ser = [System.Xml.Serialization.XmlSerializer]::new($cfgType)
foreach ($val in $true, $false) {
    $src = [Activator]::CreateInstance($cfgType)
    $cfgType.GetField('EnableTreeInstancer').SetValue($src, $val)
    $cfgType.GetField('EnableTreeInstancerLod').SetValue($src, (-not $val))
    $sw = [System.IO.StringWriter]::new()
    $ser.Serialize($sw, $src)
    $rt = $ser.Deserialize([System.IO.StringReader]::new($sw.ToString()))
    if ($cfgType.GetField('EnableTreeInstancer').GetValue($rt) -ne $val -or $cfgType.GetField('EnableTreeInstancerLod').GetValue($rt) -ne (-not $val)) {
        throw "XML round-trip mismatch for EnableTreeInstancer=$val"
    }
}
$rtLegacy = $ser.Deserialize([System.IO.StringReader]::new('<TurboConfig><Enabled>true</Enabled></TurboConfig>'))
if ($cfgType.GetField('EnableTreeInstancer').GetValue($rtLegacy) -ne $false -or $cfgType.GetField('EnableTreeInstancerLod').GetValue($rtLegacy) -ne $true) {
    throw 'Legacy XML defaults incorrect for TreeInstancer flags!'
}

# BenchRequest.TreeInstancer overrides (0=off, 1=near-only, 2=near+LOD, -1=preserve)
$req = [Activator]::CreateInstance($reqType)
$reqCfg = [Activator]::CreateInstance($cfgType)
$applyOv = $reqType.GetMethod('ApplyPhaseAOverrides')
$tiReqField = $reqType.GetField('TreeInstancer')

$tiReqField.SetValue($req, 2)
$applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableTreeInstancer').GetValue($reqCfg) -ne $true -or $cfgType.GetField('EnableTreeInstancerLod').GetValue($reqCfg) -ne $true) {
    throw 'BenchRequest treeInstancer=2 failed!'
}
$tiReqField.SetValue($req, 1)
$applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableTreeInstancer').GetValue($reqCfg) -ne $true -or $cfgType.GetField('EnableTreeInstancerLod').GetValue($reqCfg) -ne $false) {
    throw 'BenchRequest treeInstancer=1 failed!'
}
$tiReqField.SetValue($req, 0)
$applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableTreeInstancer').GetValue($reqCfg) -ne $false) {
    throw 'BenchRequest treeInstancer=0 failed!'
}
$tiReqField.SetValue($req, -1)
$cfgType.GetField('EnableTreeInstancer').SetValue($reqCfg, $true)
$applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableTreeInstancer').GetValue($reqCfg) -ne $true) {
    throw 'BenchRequest treeInstancer=-1 should preserve existing flag!'
}
Write-Output 'Config/SafeMode/FullRollback/Vanilla/XML/BenchRequest checks: PASS'

# 3. IL zero-allocation check on ALL TreeInstancer hot methods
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
    'EndRenderingPrefix', 'EndRenderingFinalizer', 'RenderInstancePrefix',
    'IsInfoModeNone', 'TryStageInstance', 'FlushNear', 'FlushLod', 'SyncLodMaterialProperties'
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

# 4. Functional unit tests against TreeInstancer
Write-Host '=== 4. TreeInstancer functional unit tests ==='
function Get-Prop([string]$name) { $tiType.GetProperty($name, $hotFlags).GetValue($null, $null) }
$resetFn = $tiType.GetMethod('ResetTestState', $hotFlags)
$cfgFn = $tiType.GetMethod('ConfigureForTest', $hotFlags)
$regFn = $tiType.GetMethod('RegisterTestPrefab', $hotFlags)
$stageFn = $tiType.GetMethod('SimulateStageForTest', $hotFlags)
$flushFn = $tiType.GetMethod('SimulateFlushForTest', $hotFlags)
$relFn = $tiType.GetMethod('ReleaseAllBuffers', $hotFlags)
$errFn = $tiType.GetMethod('SimulateErrorForTest', $hotFlags)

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

# 4a. _inTreeEndRendering == false bypasses cleanly (building/net trees untouched)
$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $true, 1, $false, 0)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 8, 8)) | Out-Null
if (Do-Stage 0 $false) { throw 'Should bypass when _inTreeEndRendering == false' }
if (Do-Stage 0 $true) { throw 'Should bypass LOD when _inTreeEndRendering == false' }
$f = Do-Flush
if ($f.NearInsts -ne 0 -or $f.LodInsts -ne 0 -or (Get-Prop 'VanillaFallbacksLastFrame') -ne 2) {
    throw 'Unexpected counts for outside-EndRendering bypass'
}

# 4b. Non-None InfoMode bypasses cleanly
$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $true, 1, $true, 3)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 8, 8)) | Out-Null
if (Do-Stage 0 $false) { throw 'Should bypass when InfoMode != None' }

# 4c. Incompatible shader/prefab & capacity overflow -> vanilla fallback (zero lost / zero double-rendered)
$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $true, 1, $true, 0)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 3, 4)) | Out-Null   # Near cap 3, LOD cap 4
$regFn.Invoke($null, [object[]]@(1, $false, $false, 0, 0)) | Out-Null # Incompatible shader
$staged = 0; $fellBack = 0
for ($i = 0; $i -lt 5; $i++) { if (Do-Stage 0 $false) { $staged++ } else { $fellBack++ } }
for ($i = 0; $i -lt 6; $i++) { if (Do-Stage 0 $true)  { $staged++ } else { $fellBack++ } }
for ($i = 0; $i -lt 2; $i++) { if (Do-Stage 1 $false) { $staged++ } else { $fellBack++ } }
$f = Do-Flush
$fbCount = [long](Get-Prop 'VanillaFallbacksLastFrame')
if ($f.NearInsts -ne 3 -or $f.LodInsts -ne 4 -or $f.NearBatches -ne 1 -or $f.LodBatches -ne 1) {
    throw "Unexpected flush counts: near=$($f.NearInsts)($($f.NearBatches)) lod=$($f.LodInsts)($($f.LodBatches))"
}
if (($f.NearInsts + $f.LodInsts + $fbCount) -ne 13 -or $fbCount -ne $fellBack) {
    throw "Lost or double-rendered trees! staged=$($f.NearInsts + $f.LodInsts) fallbacks=$fbCount expectedTotal=13"
}

# 4d. Near-only gating (lodEnabled=false) & DMI 500-instance chunking
$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $false, 1, $true, 0)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 10, 10)) | Out-Null
if (-not (Do-Stage 0 $false)) { throw 'Near-only mode should still stage near trees' }
if (Do-Stage 0 $true) { throw 'Near-only mode must bypass LOD trees to vanilla' }
$f = Do-Flush
if ($f.NearInsts -ne 1 -or $f.LodInsts -ne 0 -or (Get-Prop 'VanillaFallbacksLastFrame') -ne 1) {
    throw 'Near-only gating counts mismatch'
}

$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $true, 2, $true, 0)) | Out-Null # BackendKind.DrawMeshInstanced
$regFn.Invoke($null, [object[]]@(0, $true, $true, 1250, 10)) | Out-Null
for ($i = 0; $i -lt 1200; $i++) { if (-not (Do-Stage 0 $false)) { throw "DMI stage failed at $i" } }
if (Do-Stage 0 $true) { throw 'DMI fallback backend must bypass Indirect LOD trees' }
$f = Do-Flush
if ($f.NearInsts -ne 1200 -or $f.NearBatches -ne 3 -or $f.LodInsts -ne 0) {
    throw "DMI 500-instance chunking failed: insts=$($f.NearInsts) batches=$($f.NearBatches)"
}

# 4e. ReleaseAllBuffers() idempotent cleanup
$relFn.Invoke($null, @()) | Out-Null
$relFn.Invoke($null, @()) | Out-Null

# 4f. 3-error SafetyGuard trip -> permanent vanilla fallback
$resetFn.Invoke($null, @()) | Out-Null
$cfgFn.Invoke($null, [object[]]@($true, $true, 1, $true, 0)) | Out-Null
$regFn.Invoke($null, [object[]]@(0, $true, $true, 8, 8)) | Out-Null
$ex = [InvalidOperationException]::new('Simulated TreeInstancer error')
$t1 = [bool]$errFn.Invoke($null, @($ex))
$t2 = [bool]$errFn.Invoke($null, @($ex))
$t3 = [bool]$errFn.Invoke($null, @($ex))
if ($t1 -or $t2 -or (-not $t3)) { throw "Expected trip on 3rd error, got t1=$t1 t2=$t2 t3=$t3" }
if (-not (Get-Prop 'IsTripped') -or (Get-Prop 'IsRuntimeEnabled')) { throw 'Tripped state invalid' }
if (Do-Stage 0 $false) { throw 'Tripped TreeInstancer must bypass to vanilla' }
$resetFn.Invoke($null, @()) | Out-Null
Write-Output 'TreeInstancer unit tests: PASS (outside-EndRendering, InfoMode, shader/overflow, zero-loss parity, Near-only, DMI 500-chunking, idempotent release, 3-error trip)'

# 5. -RenderDiag build + Toolhelp32 OS-thread check + tree_instancer JSON export presence
Write-Host '=== 5. -RenderDiag build, Toolhelp32 & tree_instancer export check ==='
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
if ($null -eq $rdType.GetMethod('WriteTreeInstancerJson', $hotFlags)) {
    throw 'Missing RenderDiagProfiler.WriteTreeInstancerJson'
}
$diagRes = $diagAsm.GetManifestResourceStream($resName)
if ($null -eq $diagRes -or $diagRes.Length -ne $bundleLen) { throw 'Bundle missing/mismatched in -RenderDiag DLL' }
$diagRes.Dispose()
Write-Output "RenderDiag Toolhelp32 & tree_instancer export: PASS (method=$osMethod, threads=$($osArgs[0]), bundle=$bundleLen B)"

# 6. BenchTreeInstancer130.ps1 -SelfTest & read-only preflight
Write-Host '=== 6. BenchTreeInstancer130.ps1 self-test & read-only preflight ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\BenchTreeInstancer130.ps1" -SelfTest
if ($LASTEXITCODE -ne 0) { throw "BenchTreeInstancer130 -SelfTest failed ($LASTEXITCODE)" }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\BenchTreeInstancer130.ps1"
if ($LASTEXITCODE -ne 0) { throw "BenchTreeInstancer130 preflight failed ($LASTEXITCODE)" }

Write-Host '=== V13Step22Checks: ALL PASS ===' -ForegroundColor Green
