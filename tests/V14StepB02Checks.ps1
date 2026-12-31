# Offline verification for CS1 Turbo v1.4-pacing B-02 (Boehm GC Smoothness):
#   1. Release + RENDER_DIAG offline builds, exclusion checks, triple embedded bundles
#   2. TurboFastList<T> unit tests (cached enumerator reuse, exception release, nested fallback)
#   3. UiGcOptimizer config/SafeMode/CompatMcsb, zero-box DynamicMethod setter, GetTriBuffer reuse & power-of-2 grow
#   4. Strict IL zero-alloc check (0 newobj/newarr/box) on UiGcOptimizer & TurboFastList<T> & RenderDiag Enter/ExitZone
#   5. ModCompatRegistry WatchIt informational detection (no AnyDetected/ownership effect)
#   6. BenchB02Gc140.ps1 static protocol checks, SelfTest, read-only PreflightOnly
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
Write-Host '=== 1. Release & RENDER_DIAG builds, exclusion, and triple bundle checks ==='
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
foreach ($trig in 'alloc_diagnostics', 'ui_gc_optimizer', 'UIGC_PATCHED', 'UIGC=') {
    if (Test-Utf16String $relBytes $trig) { throw "Diag string '$trig' leaked into Release DLL!" }
    if (-not (Test-Utf16String $diagBytes $trig)) { throw "Expected diag string '$trig' missing from RENDER_DIAG DLL!" }
}
Write-Output 'Release/Diag builds & alloc_diagnostics exclusion: PASS'

# 2. TurboFastList<T> unit tests
Write-Host '=== 2. TurboFastList<T> unit tests ==='
$tflOpen = $relAsm.GetType('CS1Turbo.Collections.TurboFastList`1', $true)
$tflIntType = $tflOpen.MakeGenericType([int])
$list = [Activator]::CreateInstance($tflIntType)
foreach ($x in 10, 20, 30) { $list.Add($x) }
if ($list.IsEnumeratorRetained) { throw 'IsEnumeratorRetained must start false' }

$e1 = $list.GetEnumerator()
if (-not $list.IsEnumeratorRetained) { throw 'IsEnumeratorRetained must be true while retained' }
$vals1 = @()
try { while ($e1.MoveNext()) { $vals1 += $e1.Current } } finally { $e1.Dispose() }
if (($vals1 -join ',') -ne '10,20,30') { throw "Unexpected first iteration: $($vals1 -join ',')" }
if ($list.IsEnumeratorRetained) { throw 'IsEnumeratorRetained must be false after Dispose' }

$e2 = $list.GetEnumerator()
if (-not [object]::ReferenceEquals($e1, $e2)) { throw 'Second GetEnumerator() did not reuse cached enumerator!' }
$e2.Dispose()

# Exception path still releases enumerator via finally/using
$eEx = $list.GetEnumerator()
try {
    [void]$eEx.MoveNext()
    throw 'simulated'
} catch {
} finally {
    $eEx.Dispose()
}
if ($list.IsEnumeratorRetained) { throw 'Enumerator stayed retained after exception!' }

# Nested re-entrant iteration produces exact cartesian product
$pairs = @()
$outer = $list.GetEnumerator()
try {
    while ($outer.MoveNext()) {
        $inner = $list.GetEnumerator()
        if ([object]::ReferenceEquals($outer, $inner)) { throw 'Nested GetEnumerator() must NOT reuse outer enumerator!' }
        try {
            while ($inner.MoveNext()) { $pairs += "$($outer.Current)x$($inner.Current)" }
        } finally { $inner.Dispose() }
        if (-not $list.IsEnumeratorRetained) { throw 'Disposing fallback inner enumerator released outer enumerator!' }
    }
} finally { $outer.Dispose() }
if ($list.IsEnumeratorRetained) { throw 'Outer enumerator stayed retained after nested loop!' }
if ($pairs.Count -ne 9 -or $pairs[0] -ne '10x10' -or $pairs[8] -ne '30x30') { throw "Unexpected nested pairs: $($pairs -join ',')" }
Write-Output 'TurboFastList<T> unit tests (reuse, exception release, nested fallback): PASS'

# 3. UiGcOptimizer tests
Write-Host '=== 3. UiGcOptimizer config/compat, zero-box DynamicMethod setter & buffer tests ==='
$cfgType = $relAsm.GetType('CS1Turbo.TurboConfig', $true)
$rtType = $relAsm.GetType('CS1Turbo.CS1TurboRuntime', $true)
$uiType = $relAsm.GetType('CS1Turbo.Optimizations.UiGcOptimizer', $true)
$gpuType = $relAsm.GetType('CS1Turbo.Optimizations.GpuOptimizer', $true)
$detType = $relAsm.GetType('CS1Turbo.Optimizations.CompatDetectionResult', $true)
$bf = [Reflection.BindingFlags]'Public,NonPublic,Static'

$cfgDef = [Activator]::CreateInstance($cfgType)
if ($cfgType.GetField('EnableUiGcReduction').GetValue($cfgDef) -ne $false) { throw 'EnableUiGcReduction must default to false!' }
if (-not [bool]$uiType.GetProperty('UsesZeroAllocListSetter').GetValue($null, $null)) {
    throw 'UiGcOptimizer DynamicMethod setter failed to initialize!'
}

$uiType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$uiType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $false)) | Out-Null
$cfgOn = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('Enabled').SetValue($cfgOn, $true)
$cfgType.GetField('EnableUiGcReduction').SetValue($cfgOn, $true)
$uiType.GetMethod('UpdateConfig', $bf).Invoke($null, @($cfgOn)) | Out-Null
if (-not [bool]$uiType.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) { throw 'Expected UiGcOptimizer enabled when patched & no compat conflict' }

$cfgOn.CompatMcsb = $true
$uiType.GetMethod('UpdateConfig', $bf).Invoke($null, @($cfgOn)) | Out-Null
if ([bool]$uiType.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) { throw 'CompatMcsb=true did not disable UiGcOptimizer!' }

$cfgOn.CompatMcsb = $false; $cfgOn.AutoDetectCompatMods = $true
$gpuInst = [Activator]::CreateInstance($gpuType)
$detInst = [Activator]::CreateInstance($detType)
$detInst.McsbDetected = $true
$gpuType.GetField('_compat', [Reflection.BindingFlags]'NonPublic,Instance').SetValue($gpuInst, $detInst)
$prevGpu = $rtType.GetField('GpuOpt', [Reflection.BindingFlags]'Public,Static').GetValue($null)
$rtType.GetField('GpuOpt', [Reflection.BindingFlags]'Public,Static').SetValue($null, $gpuInst)
try {
    $uiType.GetMethod('UpdateConfig', $bf).Invoke($null, @($cfgOn)) | Out-Null
    if ([bool]$uiType.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) { throw 'Auto-detected McsbDetected did not disable UiGcOptimizer!' }
} finally {
    $rtType.GetField('GpuOpt', [Reflection.BindingFlags]'Public,Static').SetValue($null, $prevGpu)
}

# Tri-buffer reuse & zero-box DynamicMethod backing list update
$uiType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$uiType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true)) | Out-Null
$getBuf = $uiType.GetMethod('GetTriBuffer', $bf)
$b1 = $getBuf.Invoke($null, @(100))
$b2 = $getBuf.Invoke($null, @(200))
if (-not [object]::ReferenceEquals($b1, $b2)) { throw 'GetTriBuffer reallocated within capacity!' }
$bBig = $getBuf.Invoke($null, @(20000))
if ($bBig.Length -ne 32768) { throw "Expected power-of-2 grow to 32768, got $($bBig.Length)" }
$bBig[0] = 42; $bBig[1] = 99; $bBig[2] = 7
$uiType.GetMethod('ApplyTriBufferToListForTest', $bf).Invoke($null, @(3)) | Out-Null
$triList = $uiType.GetMethod('GetTriListForTest', $bf).Invoke($null, @())
if ($triList.Count -ne 3 -or $triList[0] -ne 42 -or $triList[1] -ne 99 -or $triList[2] -ne 7) {
    throw "DynamicMethod backing setter produced wrong list state (count=$($triList.Count))"
}
Write-Output 'UiGcOptimizer config/compat, DynamicMethod setter & tri-buffer reuse: PASS'

# 4. Strict IL zero-alloc checks across UiGcOptimizer, TurboFastList<T> & RenderDiagProfiler
Write-Host '=== 4. Strict IL zero-alloc checks (0 newobj/newarr/box) ==='
$uiHot = @('ShaderEqualPrefix', 'IsEmptyBufferPostfix', 'ReleaseEmptyBuffer', 'GetTriBuffer', 'SetMeshTriangles')
foreach ($hn in $uiHot) {
    $mi = $uiType.GetMethod($hn, $bf)
    if ($null -eq $mi) { throw "Missing UiGcOptimizer hot method: $hn" }
    Assert-ZeroAllocIL $mi "UiGcOptimizer.$hn"
}
$tflRel = $tflIntType.GetMethod('ReleaseEnumerator', [Reflection.BindingFlags]'Public,NonPublic,Instance')
Assert-ZeroAllocIL $tflRel 'TurboFastList.ReleaseEnumerator'
$ceType = $tflIntType.GetNestedType('CustomEnumerator', [Reflection.BindingFlags]'Public,NonPublic')
foreach ($ifSpec in @(
    @{ Type = [System.Collections.IEnumerator]; Method = 'MoveNext' },
    @{ Type = [System.IDisposable]; Method = 'Dispose' }
)) {
    $map = $ceType.GetInterfaceMap($ifSpec.Type)
    for ($k = 0; $k -lt $map.InterfaceMethods.Length; $k++) {
        if ($map.InterfaceMethods[$k].Name -eq $ifSpec.Method) {
            Assert-ZeroAllocIL $map.TargetMethods[$k] "CustomEnumerator.$($ifSpec.Method)"
        }
    }
}
$rdType = $diagAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $true)
foreach ($hn in 'EnterZone', 'ExitZone') {
    $mi = $rdType.GetMethod($hn, $bf)
    if ($null -eq $mi) { throw "Missing RenderDiagProfiler method: $hn" }
    Assert-ZeroAllocIL $mi "RenderDiagProfiler.$hn"
}
Write-Output 'IL zero-alloc checks (UiGcOptimizer 5 + TurboFastList 3 + RenderDiag 2 = 10 methods): PASS'

# 5. ModCompatRegistry WatchIt informational detection
Write-Host '=== 5. ModCompatRegistry WatchIt informational detection ==='
$regType = $relAsm.GetType('CS1Turbo.Optimizations.ModCompatRegistry', $true)
foreach ($id in 'WatchIt', 'Watch It!', 'WatchItRevisited') {
    $d = [Activator]::CreateInstance($detType)
    $regType.GetMethod('DetectIdentity').Invoke($null, @($id, $d))
    if (-not $d.WatchItDetected) { throw "WatchItDetected should be true for '$id'" }
    if ($d.AnyDetected()) { throw "WatchItDetected must NOT set AnyDetected() for '$id'!" }
}
$dSelf = [Activator]::CreateInstance($detType)
$regType.GetMethod('DetectIdentity').Invoke($null, @('CS1Turbo WatchIt', $dSelf))
if ($dSelf.WatchItDetected) { throw 'Self-guard must suppress WatchItDetected on CS1Turbo WatchIt!' }
Write-Output 'WatchIt informational detection: PASS'

# 6. BenchB02Gc140.ps1 static checks, SelfTest & PreflightOnly
Write-Host '=== 6. BenchB02Gc140 SelfTest, protocol checks & PreflightOnly ==='
$benchPath = Join-Path $root 'scripts\BenchB02Gc140.ps1'
$benchSrc = [IO.File]::ReadAllText($benchPath)
foreach ($pat in 'SNAP_CAMERA_PATH', '[''"]PAUSE[''"]', '[''"]SPEED1[''"]', 'STOP_EXPORT', '-ProcessId', 'START.*-WaitDone') {
    if ($benchSrc -match $pat) { throw "Forbidden token pattern '$pat' found in $benchPath" }
}
foreach ($reqTok in '-noWorkshop', '-force-d3d11', 'SET_PAUSED 1', 'SET_SPEED 1', 'SET_PAUSED 0', 'GET_SIM_STATE', 'UIGC=', '--v1_metrics', 'telemetry_collector.ps1', '-OutFile', 'FpsNoGc', 'AllocKbPerSec', 'NonRenderAllocKbS', 'top_alloc_zones', 'Cities.exe+0x6E1E40') {
    if (-not $benchSrc.Contains($reqTok)) { throw "Required token '$reqTok' missing from $benchPath" }
}
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$benchPath" -SelfTest
if ($LASTEXITCODE -ne 0) { throw 'BenchB02Gc140 SelfTest failed' }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$benchPath" -PreflightOnly
if ($LASTEXITCODE -ne 0) { throw 'BenchB02Gc140 PreflightOnly failed' }

Write-Host "`nALL v1.4 B-02 Boehm GC Smoothness offline checks PASSED." -ForegroundColor Green
