# Offline verification for CS1 Turbo v1.4-pacing B-05 (Shared ComputeBufferPool & Centralized RenderLoop):
#   1. Release + RENDER_DIAG offline builds, triple shader bundles, diag string exclusion
#   2. Strict IL zero-alloc check (0 newobj/newarr/box) across ALL 47 hot methods
#   3. ComputeBufferPool unit tests (8-frame retirement, exact reuse, stride/type mismatch, bucket/4MB caps, idempotent ReleaseAll)
#   4. RenderLoop unit tests (ShouldInstall default OFF/SafeMode, FPS Booster compat, FIFO/LIFO hooks,
#      exact 5-step DX11 teardown order, 3x idempotent teardown, 3x full Load/Cycle/Unload, 3-error breaker)
#   5. Mod.cs IL call-graph check (RenderLoop.ReleaseAllGpuResources + direct instancer ReleaseAllBuffers preserved)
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

function Get-CalledMethodsWithDelegates([Reflection.MethodBase]$fn, [string]$prefix) {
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
            if ($target.DeclaringType -eq $fn.DeclaringType -and $target.Name -like "${prefix}*") {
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

# 1. Build Release + RENDER_DIAG offline
Write-Host '=== 1. Release & RENDER_DIAG builds, bundles, and diag exclusion ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -NoDeploy -Isolated
if ($LASTEXITCODE -ne 0) { throw "Release build failed ($LASTEXITCODE)" }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -RenderDiag -Isolated
if ($LASTEXITCODE -ne 0) { throw "RENDER_DIAG build failed ($LASTEXITCODE)" }

$relBytes = [IO.File]::ReadAllBytes((Join-Path $root 'build\clean-130\off\CS1Turbo.dll'))
$diagBytes = [IO.File]::ReadAllBytes((Join-Path $root 'build\v13-diag\RENDER_DIAG\CS1Turbo.dll'))
$relAsm = [Reflection.Assembly]::Load($relBytes)
$diagAsm = [Reflection.Assembly]::Load($diagBytes)

$relRes = $relAsm.GetManifestResourceNames()
foreach ($b in 'CS1Turbo.Resources.cs1turbo-trees-win.bundle', 'CS1Turbo.Resources.cs1turbo-vehicles-win.bundle', 'CS1Turbo.Resources.cs1turbo-buildings-win.bundle') {
    if ($relRes -notcontains $b) { throw "Missing embedded bundle: $b" }
}
if ($null -ne $relAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $false)) { throw 'RenderDiagProfiler leaked into Release DLL!' }
if ($null -eq $diagAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $false)) { throw 'RenderDiagProfiler missing from RENDER_DIAG DLL!' }
foreach ($trig in '"render_loop":', '"compute_buffer_pool":') {
    if (Test-Utf16String $relBytes $trig) { throw "Diag string '$trig' leaked into Release DLL!" }
    if (-not (Test-Utf16String $diagBytes $trig)) { throw "Expected diag string '$trig' missing from RENDER_DIAG DLL!" }
}
Write-Output 'Release/Diag builds, triple bundles & B-05 diag exclusion: PASS'

# 2. Strict IL zero-alloc checks on ALL 47 hot methods
Write-Host '=== 2. Strict IL zero-alloc checks across 47 hot methods ==='
$bf = [Reflection.BindingFlags]'Public,NonPublic,Static'
$poolType = $relAsm.GetType('CS1Turbo.Rendering.ComputeBufferPool', $true)
$rlType = $relAsm.GetType('CS1Turbo.Rendering.RenderLoop', $true)
$rbpType = $relAsm.GetType('CS1Turbo.Optimizations.RenderGroupRebuildPacer', $true)
$tiType = $relAsm.GetType('CS1Turbo.Optimizations.TreeInstancer', $true)
$vliType = $relAsm.GetType('CS1Turbo.Optimizations.VehicleLodInstancer', $true)
$bliType = $relAsm.GetType('CS1Turbo.Optimizations.BuildingLodInstancer', $true)

$groups = @(
    @{ Name = 'ComputeBufferPool'; Type = $poolType; Methods = @('TickFrame') },
    @{ Name = 'RenderLoop'; Type = $rlType; Methods = @('BeginFramePrefix', 'EndFrameFinalizer') },
    @{ Name = 'RenderGroupRebuildPacer'; Type = $rbpType; Methods = @('FrameBeginPrefix', 'FrameEndFinalizer', 'TreeBeginPrefix', 'TreeBeginFinalizer', 'ShouldAllowExistingMeshRebuild', 'UpdateMeshPrefix', 'UpdateMeshFinalizer', 'MegaUpdateMeshPrefix', 'MegaUpdateMeshFinalizer') },
    @{ Name = 'TreeInstancer'; Type = $tiType; Methods = @('BeginFrameStaging', 'BeginRenderingPostfix', 'IsAssetEditorActive', 'EndRenderingPrefix', 'EndRenderingFinalizer', 'RenderInstancePrefix', 'IsInfoModeNone', 'TryStageInstance', 'FlushNear', 'FlushLod', 'SyncLodMaterialProperties', 'ReplayUnflushedToVanilla', 'GammaToLinear', 'DrainRetiredBuffers') },
    @{ Name = 'VehicleLodInstancer'; Type = $vliType; Methods = @('BeginFrameStaging', 'EndRenderingPrefix', 'EndRenderingFinalizer', 'UpdateNightFactorGlobal', 'ReplayUnflushedToVanilla', 'RenderLodPrefix', 'IsInfoModeNone', 'TryStageBatch', 'FlushLod', 'DrainRetiredBuffers') },
    @{ Name = 'BuildingLodInstancer'; Type = $bliType; Methods = @('BeginFrameStaging', 'EndRenderingPrefix', 'EndRenderingFinalizer', 'UpdateNightFactorGlobal', 'ReplayUnflushedToVanilla', 'RenderLodPrefix', 'IsInfoModeNone', 'TryStageBatch', 'FindSlotFast', 'FlushLod', 'DrainRetiredBuffers') }
)
$totalChecked = 0
foreach ($g in $groups) {
    foreach ($hn in $g.Methods) {
        $mi = $g.Type.GetMethod($hn, $bf)
        if ($null -eq $mi) { throw "Missing hot method: $($g.Name).$hn" }
        Assert-ZeroAllocIL $mi "$($g.Name).$hn"
        $totalChecked++
    }
}
if ($totalChecked -ne 47) { throw "Expected 47 hot methods audited, got $totalChecked" }
Write-Output "IL zero-alloc checks ($totalChecked/47 methods, 0 newobj/newarr/box): PASS"

# 3. ComputeBufferPool unit tests
Write-Host '=== 3. ComputeBufferPool offline unit tests ==='
$cbType = $unityAsm.GetType('UnityEngine.ComputeBuffer', $true)
$cbTypeEnum = $unityAsm.GetType('UnityEngine.ComputeBufferType', $true)
$defType = [Enum]::Parse($cbTypeEnum, 'Default')
$indType = [Enum]::Parse($cbTypeEnum, 'IndirectArguments')

$script:allocCount = 0
$script:released = New-Object 'System.Collections.Generic.List[object]'
$script:detachCount = 0
$script:flushCount = 0
$script:trace = New-Object 'System.Collections.Generic.List[string]'

$allocDel = [Func[int, int, UnityEngine.ComputeBufferType, UnityEngine.ComputeBuffer]]{
    param($c, $s, $t)
    $script:allocCount++
    $fake = [UnityEngine.ComputeBuffer][Runtime.Serialization.FormatterServices]::GetUninitializedObject($cbType)
    [GC]::SuppressFinalize($fake)
    return $fake
}
$relDel = [Action[UnityEngine.ComputeBuffer]]{
    param($b)
    $script:released.Add($b)
    $script:trace.Add('4:PoolRelease')
}
$detDel = [Action]{
    $script:detachCount++
    $script:trace.Add('1:DetachRT')
}
$flDel = [Action]{
    $script:flushCount++
    $script:trace.Add('3:GL.Flush')
}

$mPoolReset = $poolType.GetMethod('ResetTestState', $bf)
$mRent = $poolType.GetMethod('Rent', $bf)
$mRetire = $poolType.GetMethod('Retire', $bf)
$mTick = $poolType.GetMethod('TickFrame', $bf)
$mPoolRelAll = $poolType.GetMethod('ReleaseAll', [Type[]]@())

function Reset-PoolWithHooks {
    $script:allocCount = 0
    $script:released.Clear()
    $script:detachCount = 0
    $script:flushCount = 0
    $script:trace.Clear()
    $mPoolReset.Invoke($null, @()) | Out-Null
    $poolType.GetField('TestAllocHook', $bf).SetValue($null, $allocDel)
    $poolType.GetField('TestReleaseHook', $bf).SetValue($null, $relDel)
    $poolType.GetField('TestDetachRtHook', $bf).SetValue($null, $detDel)
    $poolType.GetField('TestGlFlushHook', $bf).SetValue($null, $flDel)
}
function Invoke-Retire($buf, [int]$count, [int]$stride, $type) {
    $arr = [Array]::CreateInstance([object], 4)
    $arr.SetValue($buf, 0)
    $arr.SetValue($count, 1)
    $arr.SetValue($stride, 2)
    $arr.SetValue($type, 3)
    $mRetire.Invoke($null, $arr) | Out-Null
    return $arr.GetValue(0)
}

# 3a. 8-frame delayed retirement + exact reuse + mismatch miss
Reset-PoolWithHooks
$b1 = $mRent.Invoke($null, @([int]64, [int]48, $defType))
if ($null -eq $b1 -or $script:allocCount -ne 1 -or $poolType.GetProperty('RentMisses').GetValue($null, $null) -ne 1L) {
    throw 'Initial Rent miss failed'
}
$afterRetire = Invoke-Retire $b1 64 48 $defType
if ($null -ne $afterRetire) { throw 'Retire must null out ref parameter' }
if ($poolType.GetProperty('RetiredCount').GetValue($null, $null) -ne 1 -or $poolType.GetProperty('IdleCount').GetValue($null, $null) -ne 0) {
    throw 'Retired buffer must sit in retired queue before 8 ticks'
}
for ($f = 1; $f -le 7; $f++) {
    $mTick.Invoke($null, @()) | Out-Null
    if ($poolType.GetProperty('RetiredCount').GetValue($null, $null) -ne 1 -or $poolType.GetProperty('IdleCount').GetValue($null, $null) -ne 0) {
        throw "Buffer left retired queue too early at frame $f!"
    }
}
$bDuring = $mRent.Invoke($null, @([int]64, [int]48, $defType))
if ([object]::ReferenceEquals($b1, $bDuring) -or $script:allocCount -ne 2) {
    throw 'Buffer must NOT be reused before 8th frame!'
}
$mTick.Invoke($null, @()) | Out-Null
if ($poolType.GetProperty('RetiredCount').GetValue($null, $null) -ne 0 -or
    $poolType.GetProperty('IdleCount').GetValue($null, $null) -ne 1 -or
    $poolType.GetProperty('IdleBytes').GetValue($null, $null) -ne (64 * 48)) {
    throw 'Buffer did not move to idle pool on 8th TickFrame!'
}
# Mismatched stride & type must miss
$null = $mRent.Invoke($null, @([int]64, [int]80, $defType))
$null = $mRent.Invoke($null, @([int]64, [int]48, $indType))
if ($script:allocCount -ne 4 -or $poolType.GetProperty('IdleCount').GetValue($null, $null) -ne 1) {
    throw 'Mismatched stride/type erroneously hit idle pool!'
}
# Matching rent reuses exact reference
$bReuse = $mRent.Invoke($null, @([int]64, [int]48, $defType))
if (-not [object]::ReferenceEquals($b1, $bReuse) -or $poolType.GetProperty('RentHits').GetValue($null, $null) -ne 1L -or $poolType.GetProperty('IdleBytes').GetValue($null, $null) -ne 0) {
    throw 'Matching Rent did not return exact pooled buffer!'
}

# 3b. Bucket cap (MaxIdlePerBucket=4) & 4 MB VRAM cap (MaxIdleBytes)
Reset-PoolWithHooks
for ($i = 0; $i -lt 6; $i++) {
    $bx = $mRent.Invoke($null, @([int]128, [int]48, $defType))
    [void](Invoke-Retire $bx 128 48 $defType)
}
for ($f = 0; $f -lt 8; $f++) { $mTick.Invoke($null, @()) | Out-Null }
if ($poolType.GetProperty('IdleCount').GetValue($null, $null) -ne 4 -or $script:released.Count -ne 2) {
    throw "Expected bucket cap IdleCount=4 & 2 released, got IdleCount=$($poolType.GetProperty('IdleCount').GetValue($null, $null)), released=$($script:released.Count)"
}

Reset-PoolWithHooks
$bBig1 = $mRent.Invoke($null, @([int]32768, [int]96, $defType)) # 3 MB
$bBig2 = $mRent.Invoke($null, @([int]32768, [int]96, $defType)) # +3 MB = 6 MB > 4 MB cap
[void](Invoke-Retire $bBig1 32768 96 $defType)
[void](Invoke-Retire $bBig2 32768 96 $defType)
for ($f = 0; $f -lt 8; $f++) { $mTick.Invoke($null, @()) | Out-Null }
if ($poolType.GetProperty('IdleBytes').GetValue($null, $null) -gt (4 * 1024 * 1024) -or
    $poolType.GetProperty('IdleCount').GetValue($null, $null) -ne 1 -or
    $script:released.Count -ne 1) {
    throw '4 MB IdleBytes cap was not enforced!'
}

# 3c. Idempotent ReleaseAll (flushes once; 2nd & 3rd calls are no-ops)
$bRet = $mRent.Invoke($null, @([int]16, [int]80, $defType))
[void](Invoke-Retire $bRet 16 80 $defType)
$mPoolRelAll.Invoke($null, @()) | Out-Null
$fl1 = $script:flushCount
$rel1 = $script:released.Count
$mPoolRelAll.Invoke($null, @()) | Out-Null
$mPoolRelAll.Invoke($null, @()) | Out-Null
if ($fl1 -ne 1 -or $script:flushCount -ne 1 -or $script:released.Count -ne $rel1 -or
    $poolType.GetProperty('IdleCount').GetValue($null, $null) -ne 0 -or
    $poolType.GetProperty('RetiredCount').GetValue($null, $null) -ne 0) {
    throw 'ComputeBufferPool.ReleaseAll is not idempotent!'
}
Write-Output 'ComputeBufferPool unit tests (8-frame delay, reuse, mismatch, bucket & 4MB caps, idempotent ReleaseAll): PASS'

# 4. RenderLoop unit tests
Write-Host '=== 4. RenderLoop offline unit tests ==='
$cfgType = $relAsm.GetType('CS1Turbo.TurboConfig', $true)
$rtType = $relAsm.GetType('CS1Turbo.CS1TurboRuntime', $true)
$mRlReset = $rlType.GetMethod('ResetTestState', $bf)
$mRlBegin = $rlType.GetMethod('BeginFramePrefix', $bf)
$mRlEnd = $rlType.GetMethod('EndFrameFinalizer', $bf)
$mRlRelAll = $rlType.GetMethod('ReleaseAllGpuResources', $bf)

# 4a. ShouldInstall default OFF / SafeMode / opt-in ON
$mRlReset.Invoke($null, @()) | Out-Null
$cfg = [Activator]::CreateInstance($cfgType)
if ($rlType.GetMethod('ShouldInstall', $bf).Invoke($null, @($cfg))) { throw 'RenderLoop.ShouldInstall must be false by default!' }
$cfg.EnableBuildingLodInstancer = $true
if (-not $rlType.GetMethod('ShouldInstall', $bf).Invoke($null, @($cfg))) { throw 'RenderLoop.ShouldInstall must be true when BLI enabled!' }
$cfg.SafeMode = $true
$prevCfg = $rtType.GetField('Config', [Reflection.BindingFlags]'Public,Static').GetValue($null)
$rtType.GetField('Config', [Reflection.BindingFlags]'Public,Static').SetValue($null, $cfg)
try {
    if ($rlType.GetMethod('ShouldInstall', $bf).Invoke($null, @($cfg))) { throw 'RenderLoop.ShouldInstall must be false in SafeMode!' }
} finally {
    $rtType.GetField('Config', [Reflection.BindingFlags]'Public,Static').SetValue($null, $prevCfg)
}

# 4b. FPS Booster compat: no GetMethod("LateUpdate" in RenderLoop.cs or RenderGroupRebuildPacer.cs
$rlSrc = [IO.File]::ReadAllText((Join-Path $root 'src\Rendering\RenderLoop.cs'))
$rbpSrc = [IO.File]::ReadAllText((Join-Path $root 'src\Optimizations\RenderGroupRebuildPacer.cs'))
if ($rlSrc.Contains('GetMethod("LateUpdate"') -or $rbpSrc.Contains('GetMethod("LateUpdate"')) {
    throw 'RenderLoop / RenderGroupRebuildPacer must NOT hook MonoBehaviour.LateUpdate!'
}
$instFlags = [Reflection.BindingFlags]'Instance,Public,NonPublic,DeclaredOnly'
if ($null -eq $gameAsm.GetType('RenderManager', $true).GetMethod('UpdateColorMap', $instFlags, $null, [Type]::EmptyTypes, $null)) {
    throw 'RenderManager.UpdateColorMap signature missing!'
}
if ($null -eq $gameAsm.GetType('LightSystem', $true).GetMethod('EndRendering', $instFlags, $null, [Type[]]@($gameAsm.GetType('RenderManager+CameraInfo', $true)), $null)) {
    throw 'LightSystem.EndRendering signature missing!'
}

# 4c. FIFO Begin / LIFO End hooks + drives ComputeBufferPool.TickFrame() once per frame
Reset-PoolWithHooks
$mRlReset.Invoke($null, @()) | Out-Null
$rlType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true)) | Out-Null
$order = New-Object 'System.Collections.Generic.List[string]'
$rlType.GetMethod('RegisterFrameHook', $bf).Invoke($null, @('A', [Action]{ $order.Add('BeginA') }, [Action]{ $order.Add('EndA') })) | Out-Null
$rlType.GetMethod('RegisterFrameHook', $bf).Invoke($null, @('B', [Action]{ $order.Add('BeginB') }, [Action]{ $order.Add('EndB') })) | Out-Null
$bTick = $mRent.Invoke($null, @([int]32, [int]48, $defType))
[void](Invoke-Retire $bTick 32 48 $defType)
$mRlBegin.Invoke($null, @()) | Out-Null
$mRlEnd.Invoke($null, @()) | Out-Null
if (($order -join ',') -ne 'BeginA,BeginB,EndB,EndA') { throw "Unexpected hook order: $($order -join ',')" }
for ($f = 1; $f -lt 7; $f++) { $mRlBegin.Invoke($null, @()) | Out-Null; $mRlEnd.Invoke($null, @()) | Out-Null }
if ($poolType.GetProperty('RetiredCount').GetValue($null, $null) -ne 1) { throw 'Expected retired buffer still pending after 7 frames!' }
$mRlBegin.Invoke($null, @()) | Out-Null; $mRlEnd.Invoke($null, @()) | Out-Null
if ($poolType.GetProperty('IdleCount').GetValue($null, $null) -ne 1 -or $rlType.GetProperty('FramesCompleted').GetValue($null, $null) -ne 8L) {
    throw 'RenderLoop did not tick ComputeBufferPool exactly once per frame!'
}

# 4d. Exact 5-step DX11 teardown order + 3x idempotency
Reset-PoolWithHooks
$mRlReset.Invoke($null, @()) | Out-Null
$rlType.GetField('TestDetachRtHook', $bf).SetValue($null, $detDel)
$rlType.GetField('TestGlFlushHook', $bf).SetValue($null, $flDel)
$script:mockActive = $true
$rlType.GetMethod('RegisterGpuTeardown', $bf).Invoke($null, @(
    'MockV15',
    [Func[bool]]{ $script:mockActive },
    [Action]{ $script:trace.Add('2:UnbindMats') },
    [Action]{ $script:trace.Add('4:ReleaseBufs') },
    [Action]{ $script:mockActive = $false; $script:trace.Add('5:ClearState') }
)) | Out-Null
$btd = $mRent.Invoke($null, @([int]16, [int]48, $defType))
[void](Invoke-Retire $btd 16 48 $defType)
$mRlRelAll.Invoke($null, @()) | Out-Null
$expectedTrace = '1:DetachRT,2:UnbindMats,3:GL.Flush,4:ReleaseBufs,4:PoolRelease,5:ClearState'
if (($script:trace -join ',') -ne $expectedTrace) {
    throw "5-step teardown order mismatch!`n  expected: $expectedTrace`n  actual:   $($script:trace -join ',')"
}
# 2nd and 3rd calls must be strict no-ops for GPU steps
$script:detachCount = 0; $script:flushCount = 0; $script:released.Clear()
$mRlRelAll.Invoke($null, @()) | Out-Null
$mRlRelAll.Invoke($null, @()) | Out-Null
if ($script:detachCount -ne 0 -or $script:flushCount -ne 0 -or $script:released.Count -ne 0) {
    throw 'RenderLoop.ReleaseAllGpuResources is not idempotent across 3 calls!'
}

# 4e. 3x full Load -> Rent/Grow/Retire/8-Frame-Tick/Reuse -> Unload cycles (0 leaked buffers)
Reset-PoolWithHooks
$mRlReset.Invoke($null, @()) | Out-Null
$rlType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true)) | Out-Null
$rlType.GetField('TestDetachRtHook', $bf).SetValue($null, $detDel)
$rlType.GetField('TestGlFlushHook', $bf).SetValue($null, $flDel)
$totalHits = 0L
for ($cyc = 1; $cyc -le 3; $cyc++) {
    $a = $mRent.Invoke($null, @([int]64, [int]48, $defType))
    [void](Invoke-Retire $a 64 48 $defType)
    for ($f = 0; $f -lt 8; $f++) { $mRlBegin.Invoke($null, @()) | Out-Null; $mRlEnd.Invoke($null, @()) | Out-Null }
    $reused = $mRent.Invoke($null, @([int]64, [int]48, $defType))
    if (-not [object]::ReferenceEquals($a, $reused)) { throw "Cycle $cyc failed buffer reuse!" }
    [void](Invoke-Retire $reused 64 48 $defType)
    $mRlRelAll.Invoke($null, @()) | Out-Null
    if ($poolType.GetProperty('IdleCount').GetValue($null, $null) -ne 0 -or
        $poolType.GetProperty('RetiredCount').GetValue($null, $null) -ne 0 -or
        $poolType.GetProperty('IdleBytes').GetValue($null, $null) -ne 0) {
        throw "Buffer leak after unload cycle $cyc!"
    }
    $totalHits = [long]$poolType.GetProperty('RentHits').GetValue($null, $null)
}
if ($totalHits -lt 3L -or [long]$rlType.GetProperty('TeardownCount').GetValue($null, $null) -ne 3L) {
    throw "Expected RentHits>=3 and TeardownCount=3, got hits=$totalHits teardowns=$($rlType.GetProperty('TeardownCount').GetValue($null, $null))"
}

# 4f. 3-error circuit breaker
$mRlReset.Invoke($null, @()) | Out-Null
$rlType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true)) | Out-Null
for ($i = 1; $i -le 3; $i++) { $rlType.GetMethod('SimulateErrorForTest', $bf).Invoke($null, @()) | Out-Null }
if (-not [bool]$rlType.GetProperty('IsTripped').GetValue($null, $null) -or [bool]$rlType.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) {
    throw '3 errors must trip RenderLoop and disable runtime execution!'
}
Write-Output 'RenderLoop unit tests (ShouldInstall, FPS Booster compat, FIFO/LIFO, 5-step DX11 order, 3x idempotent, 3x cycles, breaker): PASS'

# 5. Mod.cs IL call-graph verification
Write-Host '=== 5. Mod.cs IL call-graph checks ==='
$rbCalls = @(Get-CalledMethodsWithDelegates ($rtType.GetMethod('FullRollbackToVanilla', [Reflection.BindingFlags]'Public,Static')) '<FullRollbackToVanilla>')
foreach ($rc in 'RenderLoop.ReleaseAllGpuResources', 'RenderLoop.UpdateConfig', 'TreeInstancer.ReleaseAllBuffers', 'VehicleLodInstancer.ReleaseAllBuffers', 'BuildingLodInstancer.ReleaseAllBuffers') {
    if ($rbCalls -notcontains $rc) { throw "FullRollbackToVanilla missing: $rc" }
}
$loadCalls = @(Get-CalledMethodsWithDelegates ($rtType.GetMethod('OnGameLevelLoaded', [Reflection.BindingFlags]'Public,Static')) '<OnGameLevelLoaded>')
foreach ($lc in 'RenderLoop.ReleaseAllGpuResources', 'VehicleLodInstancer.ReleaseAllBuffers', 'BuildingLodInstancer.ReleaseAllBuffers') {
    if ($loadCalls -notcontains $lc) { throw "OnGameLevelLoaded missing: $lc" }
}
$resCalls = @(Get-CalledMethodsWithDelegates ($rtType.GetMethod('RestoreSession', [Reflection.BindingFlags]'NonPublic,Static')) '<RestoreSession>')
if ($resCalls -notcontains 'RenderLoop.ReleaseAllGpuResources') { throw 'RestoreSession missing RenderLoop.ReleaseAllGpuResources!' }
Write-Output 'Mod.cs IL call-graph checks: PASS'

Write-Host "`nALL v1.4 B-05 ComputeBufferPool & RenderLoop offline checks PASSED." -ForegroundColor Green
