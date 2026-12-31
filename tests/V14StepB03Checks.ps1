# Offline verification for CS1 Turbo v1.4-pacing B-03 (RenderGroupRebuildPacer, zero-box TreeAtlasThrottle, maxQueuedFrames sweep):
#   1. Release + RENDER_DIAG offline builds and diag string exclusion checks
#   2. Config defaults, clamps (MaxQueuedFrames 0..4, RebuildBudgetMs 1.0..16.0 + NaN), presets & XML round-trip
#   3. Strict IL zero-alloc check (0 newobj/newarr/box) on RenderGroupRebuildPacer (9) & TreeAtlasThrottle (2)
#   4. RenderGroupRebuildPacer unit tests (anti-hole, min-1, budget, collision+starvation, _inMegaUpdateMesh, circuit breaker, SafeMode)
#   5. TreeAtlasThrottle unit tests (DynamicMethod zero-alloc getters, deadzone clamp/restore, counters, CompatMcsb/SafeMode)
#   6. BenchB03Pacing140.ps1 static protocol checks, SelfTest, read-only PreflightOnly
param(
    [switch]$SkipLivePreflight
)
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
$gameAsm = [Reflection.Assembly]::LoadFrom("$managed\Assembly-CSharp.dll")
$unityAsm = [Reflection.Assembly]::LoadFrom("$managed\UnityEngine.dll")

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

$ops = @{}
[Reflection.Emit.OpCodes].GetFields() | ForEach-Object {
    $op = $_.GetValue($null); $code = [int]$op.Value; if ($code -lt 0) { $code += 65536 }; $ops[$code] = $op
}

function Assert-ZeroAllocIL([Reflection.MethodBase]$mi, [string]$label) {
    $bytes = $mi.GetMethodBody().GetILAsByteArray()
    $bad = @()
    for ($i = 0; $i -lt $bytes.Length;) {
        $key = [int]$bytes[$i]; $i++
        if ($key -eq 254) { $key = 65024 + [int]$bytes[$i]; $i++ }
        $op = $ops[$key]
        if (!$op) { throw "Invalid IL opcode at $i in $label" }
        if ($op.Name -in 'newobj', 'newarr', 'box') {
            $member = $mi.Module.ResolveMember([BitConverter]::ToInt32($bytes, $i))
            $bad += "$label $($op.Name) $($member.DeclaringType).$($member.Name)"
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
    if ($bad.Count -gt 0) { throw ("Hot-path IL allocations detected:`n  " + ($bad -join "`n  ")) }
}

# 1. Build Release + RENDER_DIAG offline
Write-Host '=== 1. Release & RENDER_DIAG builds and exclusion checks ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -NoDeploy -Isolated
if ($LASTEXITCODE -ne 0) { throw "Release build failed ($LASTEXITCODE)" }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -RenderDiag -Isolated
if ($LASTEXITCODE -ne 0) { throw "RENDER_DIAG build failed ($LASTEXITCODE)" }

$relBytes = [IO.File]::ReadAllBytes((Join-Path $root 'build\clean-130\off\CS1Turbo.dll'))
$diagBytes = [IO.File]::ReadAllBytes((Join-Path $root 'build\v13-diag\RENDER_DIAG\CS1Turbo.dll'))
$relAsm = [Reflection.Assembly]::Load($relBytes)
$diagAsm = [Reflection.Assembly]::Load($diagBytes)

if ($null -ne $relAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $false)) { throw 'RenderDiagProfiler leaked into Release DLL!' }
if ($null -eq $diagAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $false)) { throw 'RenderDiagProfiler missing from RENDER_DIAG DLL!' }
foreach ($trig in 'rebuild_pacer', 'tree_atlas_throttle', 'max_queued_frames', 'RBP_PATCHED', 'TAT_PATCHED', 'MQF=') {
    if (Test-Utf16String $relBytes $trig) { throw "Diag string '$trig' leaked into Release DLL!" }
    if (-not (Test-Utf16String $diagBytes $trig)) { throw "Expected diag string '$trig' missing from RENDER_DIAG DLL!" }
}
Write-Output 'Release/Diag builds & B-03 diag exclusion: PASS'

# 2. Config defaults, clamps, presets & XML round-trip
Write-Host '=== 2. Config defaults, clamps, presets & XML round-trip ==='
$cfgType = $relAsm.GetType('CS1Turbo.TurboConfig', $true)
$profileType = $relAsm.GetType('CS1Turbo.TurboProfile', $true)
$visualType = $relAsm.GetType('CS1Turbo.Optimizations.VisualPreset', $true)
$cfg = [Activator]::CreateInstance($cfgType)
if ($cfg.EnableRenderGroupRebuildPacer -ne $false) { throw 'EnableRenderGroupRebuildPacer must default to false!' }
if ($cfg.RebuildBudgetMs -ne [single]4.0) { throw "Expected RebuildBudgetMs=4.0, got $($cfg.RebuildBudgetMs)" }
if ($cfg.MaxQueuedFrames -ne 2) { throw "Expected default MaxQueuedFrames=2, got $($cfg.MaxQueuedFrames)" }

# Clamps
$cfg.MaxQueuedFrames = 0; $cfg.Clamp()
if ($cfg.MaxQueuedFrames -ne 0) { throw "Expected MaxQueuedFrames=0 allowed, got $($cfg.MaxQueuedFrames)" }
$cfg.MaxQueuedFrames = -3; $cfg.Clamp()
if ($cfg.MaxQueuedFrames -ne 0) { throw "Expected MaxQueuedFrames clamped to 0, got $($cfg.MaxQueuedFrames)" }
$cfg.MaxQueuedFrames = 9; $cfg.Clamp()
if ($cfg.MaxQueuedFrames -ne 4) { throw "Expected MaxQueuedFrames clamped to 4, got $($cfg.MaxQueuedFrames)" }

$cfg.RebuildBudgetMs = [single]0.1; $cfg.Clamp()
if ($cfg.RebuildBudgetMs -ne [single]1.0) { throw "Expected RebuildBudgetMs clamped to 1.0, got $($cfg.RebuildBudgetMs)" }
$cfg.RebuildBudgetMs = [single]99.0; $cfg.Clamp()
if ($cfg.RebuildBudgetMs -ne [single]16.0) { throw "Expected RebuildBudgetMs clamped to 16.0, got $($cfg.RebuildBudgetMs)" }
$cfg.RebuildBudgetMs = [single]::NaN; $cfg.Clamp()
if ($cfg.RebuildBudgetMs -ne [single]4.0) { throw "Expected NaN RebuildBudgetMs reset to 4.0, got $($cfg.RebuildBudgetMs)" }

# Presets keep MaxQueuedFrames & reset EnableRenderGroupRebuildPacer
$cfg.EnableRenderGroupRebuildPacer = $true
$cfg.ApplyProfile([Enum]::Parse($profileType, 'Balanced'))
if ($cfg.MaxQueuedFrames -ne 2 -or $cfg.EnableRenderGroupRebuildPacer -ne $false -or $cfg.RebuildBudgetMs -ne [single]4.0) { throw 'Balanced preset mismatch' }
$cfg.EnableRenderGroupRebuildPacer = $true
$cfg.ApplyProfile([Enum]::Parse($profileType, 'MaximumQuality'))
if ($cfg.MaxQueuedFrames -ne 2 -or $cfg.EnableRenderGroupRebuildPacer -ne $false) { throw 'MaximumQuality preset mismatch' }
$cfg.EnableRenderGroupRebuildPacer = $true
$cfg.ApplyProfile([Enum]::Parse($profileType, 'MaximumPerformance'))
if ($cfg.MaxQueuedFrames -ne 3 -or $cfg.EnableRenderGroupRebuildPacer -ne $false) { throw 'MaximumPerformance preset mismatch' }
$cfg.EnableRenderGroupRebuildPacer = $true
$cfg.ApplyProfile([Enum]::Parse($profileType, 'Vanilla'))
if ($cfg.EnableRenderGroupRebuildPacer -ne $false) { throw 'Vanilla preset did not reset EnableRenderGroupRebuildPacer' }
$cfg.EnableRenderGroupRebuildPacer = $true
$cfg.ApplyVisualPreset([Enum]::Parse($visualType, 'CrispNordic'))
if ($cfg.EnableRenderGroupRebuildPacer -ne $false) { throw 'ApplyVisualPreset did not reset EnableRenderGroupRebuildPacer' }

# XML round-trip
$ser = [Xml.Serialization.XmlSerializer]::new($cfgType)
$cfg.MaxQueuedFrames = 0
$cfg.EnableRenderGroupRebuildPacer = $true
$cfg.RebuildBudgetMs = [single]5.5
$sw = [IO.StringWriter]::new()
try { $ser.Serialize($sw, $cfg); $xml = $sw.ToString() } finally { $sw.Dispose() }
$sr = [IO.StringReader]::new($xml)
try { $copy = $ser.Deserialize($sr) } finally { $sr.Dispose() }
if ($copy.MaxQueuedFrames -ne 0 -or $copy.EnableRenderGroupRebuildPacer -ne $true -or $copy.RebuildBudgetMs -ne [single]5.5) {
    throw 'XML round-trip mismatch for B-03 fields'
}
Write-Output 'Config defaults, clamps, presets & XML round-trip: PASS'

# 3. Strict IL zero-alloc checks
Write-Host '=== 3. Strict IL zero-alloc checks (0 newobj/newarr/box) ==='
$bf = [Reflection.BindingFlags]'Public,NonPublic,Static'
$rbpType = $relAsm.GetType('CS1Turbo.Optimizations.RenderGroupRebuildPacer', $true)
$tatType = $relAsm.GetType('CS1Turbo.Optimizations.TreeAtlasThrottle', $true)
$rbpHot = @(
    'FrameBeginPrefix', 'FrameEndFinalizer',
    'TreeBeginPrefix', 'TreeBeginFinalizer',
    'ShouldAllowExistingMeshRebuild',
    'UpdateMeshPrefix', 'UpdateMeshFinalizer',
    'MegaUpdateMeshPrefix', 'MegaUpdateMeshFinalizer'
)
foreach ($hn in $rbpHot) {
    $mi = $rbpType.GetMethod($hn, $bf)
    if ($null -eq $mi) { throw "Missing RenderGroupRebuildPacer method: $hn" }
    Assert-ZeroAllocIL $mi "RenderGroupRebuildPacer.$hn"
}
foreach ($hn in 'Prefix', 'Finalizer') {
    $mi = $tatType.GetMethod($hn, $bf)
    if ($null -eq $mi) { throw "Missing TreeAtlasThrottle method: $hn" }
    Assert-ZeroAllocIL $mi "TreeAtlasThrottle.$hn"
}
Write-Output 'IL zero-alloc checks (RenderGroupRebuildPacer 9 + TreeAtlasThrottle 2 = 11 methods): PASS'

# 4. RenderGroupRebuildPacer unit tests
Write-Host '=== 4. RenderGroupRebuildPacer unit tests ==='
$rgLayerType = $gameAsm.GetType('RenderGroup+MeshLayer', $true)
$rgWrapType = $gameAsm.GetType('RenderGroup+MeshWrapper', $true)
$megaLayerType = $gameAsm.GetType('MegaRenderGroup+MeshLayer', $true)
$meshType = $unityAsm.GetType('UnityEngine.Mesh', $true)

function New-RgLayer([bool]$withMesh) {
    $layer = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($rgLayerType)
    if ($withMesh) {
        $wrap = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($rgWrapType)
        $mesh = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($meshType)
        $rgWrapType.GetField('m_mesh').SetValue($wrap, $mesh)
        $rgLayerType.GetField('m_mesh').SetValue($layer, $wrap)
    }
    return $layer
}
function New-MegaLayer([bool]$withMesh) {
    $layer = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($megaLayerType)
    if ($withMesh) {
        $mesh = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($meshType)
        $megaLayerType.GetField('m_mesh').SetValue($layer, $mesh)
    }
    return $layer
}
function Invoke-MeshPre($layer) {
    $args = [Array]::CreateInstance([object], 2)
    $args.SetValue($layer, 0)
    $args.SetValue([long]0, 1)
    $ret = [bool]$rbpType.GetMethod('UpdateMeshPrefix', $bf).Invoke($null, $args)
    return [pscustomobject]@{ Allow = $ret; State = [long]$args.GetValue(1) }
}
function Invoke-MegaPre($layer) {
    $args = [Array]::CreateInstance([object], 2)
    $args.SetValue($layer, 0)
    $args.SetValue([long]0, 1)
    $ret = [bool]$rbpType.GetMethod('MegaUpdateMeshPrefix', $bf).Invoke($null, $args)
    return [pscustomobject]@{ Allow = $ret; State = [long]$args.GetValue(1) }
}

$mLatePre = $rbpType.GetMethod('FrameBeginPrefix', $bf)
$mLateFin = $rbpType.GetMethod('FrameEndFinalizer', $bf)
$mMeshFin = $rbpType.GetMethod('UpdateMeshFinalizer', $bf)
$mMegaFin = $rbpType.GetMethod('MegaUpdateMeshFinalizer', $bf)
$mSimBudget = $rbpType.GetMethod('SimulateElapsedRebuildMsForTest', $bf)
$mSimTree = $rbpType.GetMethod('SimulateTreeBeginMsForTest', $bf)

$existingRg = New-RgLayer $true
$newRg = New-RgLayer $false
$existingMega = New-MegaLayer $true
$newMega = New-MegaLayer $false

# 4a. Outside LateUpdate always passes through
$rbpType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$rbpType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true, [single]4.0)) | Out-Null
$r = Invoke-MeshPre $existingRg
if (-not $r.Allow -or $r.State -ne 0L) { throw 'Outside LateUpdate must pass through with state=0' }

# 4b. Inside LateUpdate: brand-new meshes never deferred even after budget exhausted
$mLatePre.Invoke($null, @()) | Out-Null
$mSimBudget.Invoke($null, @([single]10.0)) | Out-Null
$rNew = Invoke-MeshPre $newRg
if (-not $rNew.Allow -or $rNew.State -eq 0L) { throw 'Brand-new RenderGroup layer must build immediately!' }
$mMeshFin.Invoke($null, @($rNew.State)) | Out-Null
$rNewMega = Invoke-MegaPre $newMega
if (-not $rNewMega.Allow -or $rNewMega.State -eq 0L) { throw 'Brand-new MegaRenderGroup layer must build immediately!' }
$mMegaFin.Invoke($null, @($rNewMega.State)) | Out-Null
if ($rbpType.GetProperty('NewMeshImmediate').GetValue($null, $null) -ne 2L) { throw 'Expected NewMeshImmediate == 2' }
$mLateFin.Invoke($null, @()) | Out-Null

# 4c. Min-1 forward progress, then defer when budget exhausted + finalizer __state==0 no-op
$rbpType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$rbpType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true, [single]4.0)) | Out-Null
$mLatePre.Invoke($null, @()) | Out-Null
$r1 = Invoke-MeshPre $existingRg
if (-not $r1.Allow -or $r1.State -eq 0L) { throw 'First rebuild in frame must always be allowed!' }
$mMeshFin.Invoke($null, @($r1.State)) | Out-Null
$mSimBudget.Invoke($null, @([single]5.0)) | Out-Null
$r2 = Invoke-MeshPre $existingRg
if ($r2.Allow -or $r2.State -ne 0L) { throw 'Second rebuild after budget exhausted must defer with state=0!' }
$mMeshFin.Invoke($null, @($r2.State)) | Out-Null
if ($rbpType.GetProperty('RebuildsCompleted').GetValue($null, $null) -ne 1L) { throw 'Deferred finalizer incorrectly incremented RebuildsCompleted!' }
if ($rbpType.GetProperty('RebuildsDeferred').GetValue($null, $null) -ne 1L) { throw 'Expected RebuildsDeferred == 1' }
$mLateFin.Invoke($null, @()) | Out-Null

# 4d. Tree-atlas collision defers Frames 1 & 2, then starvation override forces 1 rebuild on Frame 3 and resets counter
$rbpType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$rbpType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true, [single]4.0)) | Out-Null
for ($f = 1; $f -le 2; $f++) {
    $mLatePre.Invoke($null, @()) | Out-Null
    $mSimTree.Invoke($null, @([single]5.0)) | Out-Null
    $rc = Invoke-MeshPre $existingRg
    if ($rc.Allow -or $rc.State -ne 0L) { throw "Collision frame $f should defer existing-mesh rebuild!" }
    $mLateFin.Invoke($null, @()) | Out-Null
    $skips = [int]$rbpType.GetProperty('ConsecutiveCollisionSkipFramesForTest', $bf).GetValue($null, $null)
    if ($skips -ne $f) { throw "Expected ConsecutiveCollisionSkipFrames=$f, got $skips" }
}
# Frame 3: starvation override allows exactly 1 rebuild, then defers remaining
$mLatePre.Invoke($null, @()) | Out-Null
$mSimTree.Invoke($null, @([single]5.0)) | Out-Null
$rf3a = Invoke-MeshPre $existingRg
if (-not $rf3a.Allow -or $rf3a.State -eq 0L) { throw 'Frame 3 starvation override did not force 1 rebuild!' }
$mMeshFin.Invoke($null, @($rf3a.State)) | Out-Null
$rf3b = Invoke-MeshPre $existingRg
if ($rf3b.Allow -or $rf3b.State -ne 0L) { throw 'Frame 3 second rebuild should defer after starvation override!' }
$mLateFin.Invoke($null, @()) | Out-Null
$skipsAfter = [int]$rbpType.GetProperty('ConsecutiveCollisionSkipFramesForTest', $bf).GetValue($null, $null)
if ($skipsAfter -ne 0) { throw "Expected ConsecutiveCollisionSkipFrames reset to 0, got $skipsAfter" }

# 4e. _inMegaUpdateMesh protects child RenderGroup.UpdateMesh & deferred mega leaves flag false
$rbpType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$rbpType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true, [single]4.0)) | Out-Null
$mLatePre.Invoke($null, @()) | Out-Null
$rm1 = Invoke-MegaPre $existingMega
if (-not $rm1.Allow -or -not [bool]$rbpType.GetProperty('IsInMegaUpdateMeshForTest', $bf).GetValue($null, $null)) {
    throw 'Approved MegaUpdateMesh must set _inMegaUpdateMesh=true'
}
$mSimBudget.Invoke($null, @([single]10.0)) | Out-Null
$rChild = Invoke-MeshPre $existingRg
if (-not $rChild.Allow -or $rChild.State -ne 0L) {
    throw 'Child RenderGroup.UpdateMesh inside MegaUpdateMesh must NEVER defer!'
}
$mMegaFin.Invoke($null, @($rm1.State)) | Out-Null
if ([bool]$rbpType.GetProperty('IsInMegaUpdateMeshForTest', $bf).GetValue($null, $null)) {
    throw 'MegaUpdateMeshFinalizer must clear _inMegaUpdateMesh'
}
$rmDef = Invoke-MegaPre $existingMega
if ($rmDef.Allow -or [bool]$rbpType.GetProperty('IsInMegaUpdateMeshForTest', $bf).GetValue($null, $null)) {
    throw 'Deferred MegaUpdateMesh must NOT leave _inMegaUpdateMesh=true'
}
$mLateFin.Invoke($null, @()) | Out-Null

# 4f. 3-error circuit breaker trips & falls back to vanilla
$rbpType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$rbpType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true, [single]4.0)) | Out-Null
for ($i = 1; $i -le 3; $i++) { $rbpType.GetMethod('SimulateErrorForTest', $bf).Invoke($null, @()) | Out-Null }
if (-not [bool]$rbpType.GetProperty('IsTripped').GetValue($null, $null) -or [bool]$rbpType.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) {
    throw '3 errors must trip RenderGroupRebuildPacer and disable runtime execution!'
}
$mLatePre.Invoke($null, @()) | Out-Null
$mSimTree.Invoke($null, @([single]10.0)) | Out-Null
$rtrip = Invoke-MeshPre $existingRg
if (-not $rtrip.Allow) { throw 'Tripped pacer must pass through to vanilla!' }
$mLateFin.Invoke($null, @()) | Out-Null

# 4g. FPS Booster compat: hooks resolve UpdateColorMap/LightSystem.EndRendering and never MonoBehaviour.LateUpdate
$rbpInstFlags = [Reflection.BindingFlags]'Instance,Public,NonPublic,DeclaredOnly'
$rmUpdateColor = $gameAsm.GetType('RenderManager', $true).GetMethod('UpdateColorMap', $rbpInstFlags, $null, [Type]::EmptyTypes, $null)
$lsEndRender = $gameAsm.GetType('LightSystem', $true).GetMethod('EndRendering', $rbpInstFlags, $null, [Type[]]@($gameAsm.GetType('RenderManager+CameraInfo', $true)), $null)
if ($null -eq $rmUpdateColor -or $rmUpdateColor.ReturnType -ne [void]) { throw 'RenderManager.UpdateColorMap() signature missing!' }
if ($null -eq $lsEndRender -or $lsEndRender.ReturnType -ne [void]) { throw 'LightSystem.EndRendering(CameraInfo) signature missing!' }
$rbpSrc = [IO.File]::ReadAllText((Join-Path $root 'src\Optimizations\RenderGroupRebuildPacer.cs'))
if ($rbpSrc.Contains('GetMethod("LateUpdate"')) { throw 'RenderGroupRebuildPacer must NOT hook MonoBehaviour.LateUpdate (FPS Booster compat)!' }

# 4h. Self-healing rollover when FrameBeginPrefix runs consecutively without FrameEndFinalizer
$rbpType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$rbpType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true, [single]4.0)) | Out-Null
$mLatePre.Invoke($null, @()) | Out-Null
$mSimTree.Invoke($null, @([single]5.0)) | Out-Null
$rSkip = Invoke-MeshPre $existingRg
if ($rSkip.Allow) { throw 'Expected deferred rebuild during simulated collision frame before rollover' }
# Consecutive FrameBeginPrefix (no FrameEndFinalizer in between) must close out prior skip count
$mLatePre.Invoke($null, @()) | Out-Null
$skipsRoll = [int]$rbpType.GetProperty('ConsecutiveCollisionSkipFramesForTest', $bf).GetValue($null, $null)
if ($skipsRoll -ne 1) { throw "Expected ConsecutiveCollisionSkipFrames=1 after self-healing rollover, got $skipsRoll" }
$mLateFin.Invoke($null, @()) | Out-Null

# 4i. SafeMode disables UpdateConfig
$rtType = $relAsm.GetType('CS1Turbo.CS1TurboRuntime', $true)
$rbpType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$rbpType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true, [single]4.0)) | Out-Null
$cfgSafe = [Activator]::CreateInstance($cfgType)
$cfgSafe.Enabled = $true; $cfgSafe.EnableRenderGroupRebuildPacer = $true; $cfgSafe.SafeMode = $true
$prevCfg = $rtType.GetField('Config', [Reflection.BindingFlags]'Public,Static').GetValue($null)
$rtType.GetField('Config', [Reflection.BindingFlags]'Public,Static').SetValue($null, $cfgSafe)
try {
    $rbpType.GetMethod('UpdateConfig', $bf).Invoke($null, @($cfgSafe)) | Out-Null
    if ([bool]$rbpType.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) { throw 'SafeMode must disable RenderGroupRebuildPacer!' }
} finally {
    $rtType.GetField('Config', [Reflection.BindingFlags]'Public,Static').SetValue($null, $prevCfg)
}
Write-Output 'RenderGroupRebuildPacer unit tests (passthrough, anti-hole, min-1, budget, collision+starvation, mega guard, breaker, SafeMode): PASS'

# 5. TreeAtlasThrottle unit tests
Write-Host '=== 5. TreeAtlasThrottle zero-alloc getters & unit tests ==='
if (-not [bool]$tatType.GetProperty('UsesZeroAllocGetters').GetValue($null, $null)) {
    throw 'TreeAtlasThrottle DynamicMethod getters failed to initialize!'
}
$tatType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$tatType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true)) | Out-Null

$tmType = $gameAsm.GetType('TreeManager', $true)
$camInfoType = $gameAsm.GetType('RenderManager+CameraInfo', $true)
$tm = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($tmType)
$cam = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($camInfoType)
$instFlags = [Reflection.BindingFlags]'Instance,Public,NonPublic'
$qId = [UnityEngine.Quaternion]::identity
$halfSh = (1.0 * [Math]::PI / 180.0) * 0.5
$halfCm = (0.5 * [Math]::PI / 180.0) * 0.5
$qSh = [UnityEngine.Quaternion]::new(0, [single][Math]::Sin($halfSh), 0, [single][Math]::Cos($halfSh)) # 1.0 deg Y (within 0.1..2.0 deg sun deadzone)
$qCm = [UnityEngine.Quaternion]::new(0, [single][Math]::Sin($halfCm), 0, [single][Math]::Cos($halfCm)) # 0.5 deg Y (within 0.1..1.0 deg cam deadzone)
$tmType.GetField('m_lastShadowRotation', $instFlags).SetValue($tm, $qId)
$tmType.GetField('m_lastCameraRotation', $instFlags).SetValue($tm, $qId)
$camInfoType.GetField('m_shadowRotation', $instFlags).SetValue($cam, $qSh)
$camInfoType.GetField('m_rotation', $instFlags).SetValue($cam, $qCm)

$tatArgs = [Array]::CreateInstance([object], 3)
$tatArgs.SetValue($tm, 0)
$tatArgs.SetValue($cam, 1)
$tatArgs.SetValue($null, 2)
$tatType.GetMethod('Prefix', $bf).Invoke($null, $tatArgs) | Out-Null
$afterPreSh = $camInfoType.GetField('m_shadowRotation', $instFlags).GetValue($cam)
$afterPreCm = $camInfoType.GetField('m_rotation', $instFlags).GetValue($cam)
if ($afterPreSh -ne $qId -or $afterPreCm -ne $qId) { throw 'TreeAtlasThrottle.Prefix did not clamp rotations within deadzone!' }
$tatType.GetMethod('Finalizer', $bf).Invoke($null, @($tatArgs.GetValue(2))) | Out-Null
$afterFinSh = $camInfoType.GetField('m_shadowRotation', $instFlags).GetValue($cam)
$afterFinCm = $camInfoType.GetField('m_rotation', $instFlags).GetValue($cam)
if ([Math]::Abs($afterFinSh.y - $qSh.y) -gt 0.0001 -or [Math]::Abs($afterFinSh.w - $qSh.w) -gt 0.0001 -or
    [Math]::Abs($afterFinCm.y - $qCm.y) -gt 0.0001 -or [Math]::Abs($afterFinCm.w - $qCm.w) -gt 0.0001) {
    throw 'TreeAtlasThrottle.Finalizer did not restore original rotations!'
}
# Verify counters incremented via DynamicMethod getters
$snapArgs = [Array]::CreateInstance([object], 6)
$tatType.GetMethod('GetStatsSnapshot', $bf).Invoke($null, $snapArgs) | Out-Null
if ([long]$snapArgs.GetValue(3) -ne 1L -or [long]$snapArgs.GetValue(4) -ne 1L -or [long]$snapArgs.GetValue(5) -ne 1L) {
    throw "Expected TAT counters (1,1,1), got ($($snapArgs.GetValue(3)),$($snapArgs.GetValue(4)),$($snapArgs.GetValue(5)))"
}

# CompatMcsb disables TreeAtlasThrottle
$cfgTat = [Activator]::CreateInstance($cfgType)
$cfgTat.Enabled = $true; $cfgTat.EnableTreeAtlasThrottle = $true; $cfgTat.CompatMcsb = $true
$tatType.GetMethod('UpdateConfig', $bf).Invoke($null, @($cfgTat)) | Out-Null
if ([bool]$tatType.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) { throw 'CompatMcsb must disable TreeAtlasThrottle!' }
$cfgTat.CompatMcsb = $false; $cfgTat.SafeMode = $true
$rtType.GetField('Config', [Reflection.BindingFlags]'Public,Static').SetValue($null, $cfgTat)
try {
    $tatType.GetMethod('UpdateConfig', $bf).Invoke($null, @($cfgTat)) | Out-Null
    if ([bool]$tatType.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) { throw 'SafeMode must disable TreeAtlasThrottle!' }
} finally {
    $rtType.GetField('Config', [Reflection.BindingFlags]'Public,Static').SetValue($null, $prevCfg)
}
Write-Output 'TreeAtlasThrottle unit tests (DynamicMethod getters, clamp/restore, CompatMcsb/SafeMode): PASS'

# 6. BenchB03Pacing140.ps1 static protocol checks, SelfTest & PreflightOnly
Write-Host '=== 6. BenchB03Pacing140 SelfTest, protocol checks & PreflightOnly ==='
$benchPath = Join-Path $root 'scripts\BenchB03Pacing140.ps1'
$benchSrc = [IO.File]::ReadAllText($benchPath)
foreach ($pat in 'SNAP_CAMERA_PATH', '[''"]PAUSE[''"]', '[''"]SPEED1[''"]', 'STOP_EXPORT', '-ProcessId', 'START.*-WaitDone') {
    if ($benchSrc -match $pat) { throw "Forbidden token pattern '$pat' found in $benchPath" }
}
foreach ($reqTok in '-noWorkshop', '-force-d3d11', 'SET_PAUSED 1', 'SET_SPEED 1', 'SET_PAUSED 0', 'GET_SIM_STATE', 'MQF=', 'RBP=', 'TAT=', '--v1_metrics', 'telemetry_collector.ps1', '-OutFile', 'FpsNoGc', 'GpuBubbleMs', 'P999ms', 'Over33', 'B02GcAB') {
    if (-not $benchSrc.Contains($reqTok)) { throw "Required token '$reqTok' missing from $benchPath" }
}
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$benchPath" -SelfTest
if ($LASTEXITCODE -ne 0) { throw 'BenchB03Pacing140 SelfTest failed' }
if ($SkipLivePreflight) {
    Write-Output 'BenchB03Pacing140 PreflightOnly: SKIPPED (-SkipLivePreflight)'
} else {
    powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$benchPath" -PreflightOnly
    if ($LASTEXITCODE -ne 0) { throw 'BenchB03Pacing140 PreflightOnly failed' }
}

Write-Host "`nALL v1.4 B-03 pacing offline checks PASSED." -ForegroundColor Green
