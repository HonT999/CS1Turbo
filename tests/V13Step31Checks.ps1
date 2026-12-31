# Offline checks for CS1 Turbo v1.3 Phase 3 Step 3.1 (SelectiveShadowCaster).
# Verifies Release exclusion, default OFF across all presets, SafeMode/Rollback/XML round-trip,
# IL zero-alloc on all SelectiveShadowCaster hot methods, pure classification/distance/unpad rules,
# -RenderDiag SET_OPT SSC= & selective_shadow_caster export, Assembly-CSharp target signatures,
# and BenchShadowCaster130.ps1 -SelfTest + read-only preflight.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $root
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
    for ($i = 0; $i -le $bytes.Length - $pat.Length; $i++) {
        $ok = $true
        for ($j = 0; $j -lt $pat.Length; $j++) {
            if ($bytes[$i + $j] -ne $pat[$j]) { $ok = $false; break }
        }
        if ($ok) { return $true }
    }
    return $false
}

# 1. Isolated Release build & RenderDiag exclusion
Write-Host '=== 1. Isolated Release build & RenderDiag exclusion ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -NoDeploy -Isolated
if ($LASTEXITCODE -ne 0) { throw "Release build failed ($LASTEXITCODE)" }
$relPath = Join-Path $root 'build\clean-130\off\CS1Turbo.dll'
$relBytes = [IO.File]::ReadAllBytes($relPath)
$relAsm = [Reflection.Assembly]::Load($relBytes)
if ($null -ne $relAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $false)) {
    throw 'RenderDiagProfiler leaked into Release DLL!'
}
if (Test-Utf16String $relBytes 'selective_shadow_caster') {
    throw 'selective_shadow_caster leaked into Release DLL!'
}
Write-Output 'Release exclusion: PASS (RenderDiagProfiler & selective_shadow_caster absent)'

# 2. Config default OFF across ALL presets, SafeMode, Rollback & XML round-trip
Write-Host '=== 2. Config defaults, SafeMode & XML checks ==='
$cfgType = $relAsm.GetType('CS1Turbo.TurboConfig', $true)
$profType = $relAsm.GetType('CS1Turbo.TurboProfile', $true)
$cfg = [Activator]::CreateInstance($cfgType)
if ($cfg.EnableSelectiveShadowCaster -ne $false) { throw 'Default EnableSelectiveShadowCaster must be false!' }
$cfgSrc = [IO.File]::ReadAllText((Join-Path $root 'src\Config.cs'))
if ($cfgSrc -notmatch 'public void ApplyVisualPreset[\s\S]{0,160}EnableSelectiveShadowCaster = false;') {
    throw 'ApplyVisualPreset must reset EnableSelectiveShadowCaster = false!'
}
if ($cfgSrc -notmatch 'public void ApplyProfile[\s\S]{0,160}EnableSelectiveShadowCaster = false;') {
    throw 'ApplyProfile must reset EnableSelectiveShadowCaster = false!'
}
if ($cfgSrc -match 'EnableSelectiveShadowCaster\s*=\s*true') {
    throw 'Config.cs must NEVER enable EnableSelectiveShadowCaster automatically!'
}
$rtType = $relAsm.GetType('CS1Turbo.CS1TurboRuntime', $true)
$disMethod = $rtType.GetMethod('DisableExperimentalOptimizations', [Reflection.BindingFlags]'NonPublic,Static')
$cfg.EnableSelectiveShadowCaster = $true
$changed = [bool]$disMethod.Invoke($null, @($cfg))
if (-not $changed -or $cfg.EnableSelectiveShadowCaster -ne $false) {
    throw 'DisableExperimentalOptimizations must clear EnableSelectiveShadowCaster!'
}
$ser = New-Object Xml.Serialization.XmlSerializer $cfgType
$sw = New-Object IO.StringWriter
$cfg.EnableSelectiveShadowCaster = $true
$ser.Serialize($sw, $cfg)
$sr = New-Object IO.StringReader $sw.ToString()
$roundTrip = $ser.Deserialize($sr)
if ($roundTrip.EnableSelectiveShadowCaster -ne $true) { throw 'XML round-trip failed for EnableSelectiveShadowCaster' }
Write-Output 'Config/Presets/SafeMode/XML checks: PASS (default OFF across all presets)'

# 3. IL zero-alloc check on SelectiveShadowCaster hot methods
Write-Host '=== 3. SelectiveShadowCaster IL zero-alloc check ==='
$sscType = $relAsm.GetType('CS1Turbo.Optimizations.SelectiveShadowCaster', $true)
$opMap = @{}
[Reflection.Emit.OpCodes].GetFields('Public,Static') | ForEach-Object {
    $op = $_.GetValue($null); $code = [int]$op.Value; if ($code -lt 0) { $code += 65536 }; $opMap[$code] = $op
}
function Get-Allocs([Reflection.MethodInfo]$fn) {
    $bytes = $fn.GetMethodBody().GetILAsByteArray()
    for ($i = 0; $i -lt $bytes.Length;) {
        $key = [int]$bytes[$i]; $i++
        if ($key -eq 254) { $key = 65024 + [int]$bytes[$i]; $i++ }
        $op = $opMap[$key]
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
$flags = [Reflection.BindingFlags]'Public,NonPublic,Static'
$hotNames = @(
    'ClassifyProp', 'IsNearFlat', 'ShouldSkipCitizenLod', 'ShouldSkipPropLod',
    'ShouldSkipPropNear', 'ReceiveShadows', 'RecordError', 'CanSelect',
    'GetPropClass', 'ComputeUnpaddedSqrDist', 'ComputeBatchSqrDist',
    'DrawCitizenLodMesh', 'DrawPropLodMesh', 'DrawPropNearMesh'
)
$allocs = @()
foreach ($n in $hotNames) {
    $m = $sscType.GetMethod($n, $flags)
    if ($null -eq $m) { throw "Missing SelectiveShadowCaster method: $n" }
    $allocs += @(Get-Allocs $m)
}
if ($allocs.Count -ne 0) { throw "Allocations found in SelectiveShadowCaster hot methods: $($allocs -join '; ')" }
Write-Output "SelectiveShadowCaster hot-method IL check: PASS ($($hotNames.Count) methods, 0 newobj/newarr/box)"

# 4. Unit tests: classification, thresholds, +/-100m unpadding, receiveShadows invariant, 3-error breaker
Write-Host '=== 4. SelectiveShadowCaster unit tests ==='
$clsFn = $sscType.GetMethod('ClassifyProp', $flags)
$nearFlatFn = $sscType.GetMethod('IsNearFlat', $flags)
$citFn = $sscType.GetMethod('ShouldSkipCitizenLod', $flags)
$propLodFn = $sscType.GetMethod('ShouldSkipPropLod', $flags)
$propNearFn = $sscType.GetMethod('ShouldSkipPropNear', $flags)
$recvFn = $sscType.GetMethod('ReceiveShadows', $flags)
$unpadFn = $sscType.GetMethod('ComputeUnpaddedSqrDist', $flags)
$errFn = $sscType.GetMethod('RecordError', $flags)
$resetFn = $sscType.GetMethod('ResetPatchState', $flags)

if ([byte]$clsFn.Invoke($null, @($false, $false, $false, $false, [float]1.0, [float]1.0, [float]1.0, [float]1.0)) -ne 4) { throw 'Null generatedInfo must be ClassLargeProp(4)' }
if ([byte]$clsFn.Invoke($null, @($true, $true, $false, $false, [float]2.0, [float]2.0, [float]2.0, [float]1.0)) -ne 1) { throw 'Decal must be ClassFlatOrDecal(1)' }
if ([byte]$clsFn.Invoke($null, @($true, $false, $false, $true, [float]2.0, [float]1.0, [float]2.0, [float]1.0)) -ne 1) { throw 'Decal shader must be ClassFlatOrDecal(1)' }
if ([byte]$clsFn.Invoke($null, @($true, $false, $false, $false, [float]2.0, [float]0.3, [float]2.0, [float]1.0)) -ne 1) { throw 'Flat prop <=0.35m must be ClassFlatOrDecal(1)' }
if ([byte]$clsFn.Invoke($null, @($true, $false, $false, $false, [float]2.0, [float]1.2, [float]2.0, [float]1.0)) -ne 2) { throw 'Small prop must be ClassSmallProp(2)' }
if ([byte]$clsFn.Invoke($null, @($true, $false, $false, $false, [float]2.0, [float]2.5, [float]2.0, [float]1.5)) -ne 3) { throw 'Scaled prop 3.75m must be ClassMediumProp(3)' }
if ([byte]$clsFn.Invoke($null, @($true, $false, $false, $false, [float]4.0, [float]6.0, [float]3.0, [float]1.0)) -ne 4) { throw 'Tall prop >5.5m must be ClassLargeProp(4)' }

if (-not [bool]$nearFlatFn.Invoke($null, @($true, $true, $false, $false, [float]1.0, [float]1.0))) { throw 'Near decal must be flat' }
if ([bool]$nearFlatFn.Invoke($null, @($true, $false, $false, $false, [float]0.30, [float]1.0))) { throw 'Near 0.30m 3D prop must keep shadows!' }
if (-not [bool]$propNearFn.Invoke($null, @($true)) -or [bool]$propNearFn.Invoke($null, @($false))) { throw 'ShouldSkipPropNear mismatch' }

if ([bool]$citFn.Invoke($null, @([float]1.8, [float]2024.0)) -or -not [bool]$citFn.Invoke($null, @([float]1.8, [float]2025.0))) { throw 'Citizen 45m threshold mismatch' }
if ([bool]$citFn.Invoke($null, @([float]3.0, [float]9000.0))) { throw 'Tall citizen >2.5m must keep shadows' }

if (-not [bool]$propLodFn.Invoke($null, @([byte]1, [float]0.0))) { throw 'Flat LOD must skip at all distances' }
if ([bool]$propLodFn.Invoke($null, @([byte]2, [float]3024.0)) -or -not [bool]$propLodFn.Invoke($null, @([byte]2, [float]3025.0))) { throw 'Small prop 55m threshold mismatch' }
if ([bool]$propLodFn.Invoke($null, @([byte]3, [float]32399.0)) -or -not [bool]$propLodFn.Invoke($null, @([byte]3, [float]32400.0))) { throw 'Medium prop 180m threshold mismatch' }
if ([bool]$propLodFn.Invoke($null, @([byte]4, [float]999999.0))) { throw 'Large prop must ALWAYS cast shadows' }
if (-not [bool]$recvFn.Invoke($null, @())) { throw 'ReceiveShadows invariant must ALWAYS be true!' }

# +/-100m bounds unpadding test: unpadded box [100..120, 0..10, 0..10] -> padded extents (110, 105, 105), center (110, 5, 5), cam (40, 5, 5) => dist = 60m => sqr=3600
$sqr = [float]$unpadFn.Invoke($null, @([float]110, [float]5, [float]5, [float]110, [float]105, [float]105, [float]40, [float]5, [float]5))
if ([math]::Abs($sqr - 3600.0) -gt 0.1) { throw "ComputeUnpaddedSqrDist failed: expected 3600, got $sqr" }
# Degenerate extents <= 100m clamp cleanly to point (center)
$sqrPt = [float]$unpadFn.Invoke($null, @([float]50, [float]0, [float]0, [float]80, [float]80, [float]80, [float]0, [float]0, [float]0))
if ([math]::Abs($sqrPt - 2500.0) -gt 0.1) { throw "ComputeUnpaddedSqrDist clamp failed: expected 2500, got $sqrPt" }

$resetFn.Invoke($null, @()) | Out-Null
$errFn.Invoke($null, @()) | Out-Null; $errFn.Invoke($null, @()) | Out-Null
if ($sscType.GetProperty('IsTripped').GetValue($null, $null)) { throw 'Circuit breaker tripped too early (<3 errors)' }
$errFn.Invoke($null, @()) | Out-Null
if (-not $sscType.GetProperty('IsTripped').GetValue($null, $null)) { throw 'Circuit breaker did not trip on 3rd error' }
$resetFn.Invoke($null, @()) | Out-Null
Write-Output 'SelectiveShadowCaster unit tests: PASS (class, 45/55/180m, +/-100m unpad, near 3D kept, receiveShadows=true, 3-error trip)'

# 5. Assembly-CSharp exact 6 transpiler target signatures regression check
Write-Host '=== 5. Assembly-CSharp transpiler target check ==='
$cecil = 'C:\Unity\5.6.7f1\Editor\Data\Managed\Mono.Cecil.dll'
$asmPath = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities_Data\Managed\Assembly-CSharp.dll'
Add-Type -Path $cecil
$csAsm = [Mono.Cecil.AssemblyDefinition]::ReadAssembly($asmPath)
$drawHits = 0
foreach ($spec in @(@{ T='CitizenInstance'; M='RenderLod' }, @{ T='PropInstance'; M='RenderLod' }, @{ T='PropInstance'; M='RenderInstance' })) {
    $t = $csAsm.MainModule.GetType($spec.T)
    foreach ($m in ($t.Methods | Where-Object { $_.Name -eq $spec.M -and $_.Body })) {
        $c = @($m.Body.Instructions | Where-Object { $_.Operand -and $_.Operand.ToString() -match 'Graphics::DrawMesh\(UnityEngine\.Mesh,UnityEngine\.Matrix4x4,UnityEngine\.Material,System\.Int32,UnityEngine\.Camera,System\.Int32,UnityEngine\.MaterialPropertyBlock\)' }).Count
        if ($c -gt 0) { $drawHits += $c }
    }
}
if ($drawHits -ne 8) { throw "Expected 8 total 7-arg DrawMesh call sites across 6 target methods (1+1+2+2+1+1), got $drawHits" }
Write-Output "Assembly-CSharp target check: PASS (8 DrawMesh sites across 6 methods)"

# 6. -RenderDiag build check (SET_OPT SSC= & selective_shadow_caster export)
Write-Host '=== 6. -RenderDiag build & SSC trigger/export check ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -RenderDiag
if ($LASTEXITCODE -ne 0) { throw "RenderDiag build failed ($LASTEXITCODE)" }
$diagBytes = [IO.File]::ReadAllBytes((Join-Path $root 'build\v13-diag\RENDER_DIAG\CS1Turbo.dll'))
foreach ($tok in 'selective_shadow_caster', 'skipped_prop_lod', 'skipped_citizen_lod', 'skipped_prop_near_flat', 'SSC=', 'GET_SIM_STATE', 'SET_SPEED ') {
    if (-not (Test-Utf16String $diagBytes $tok)) { throw "Missing $tok in -RenderDiag DLL!" }
}
Write-Output 'RenderDiag SSC telemetry & triggers: PASS'

# 7. BenchShadowCaster130.ps1 -SelfTest & read-only preflight
Write-Host '=== 7. BenchShadowCaster130 self-test & preflight ==='
$outSelf = (& powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\BenchShadowCaster130.ps1" -SelfTest 2>&1 | Out-String)
if ($LASTEXITCODE -ne 0 -or $outSelf -notmatch 'BenchShadowCaster130 synthetic self-test: PASS') { throw "BenchShadowCaster130 -SelfTest failed: $outSelf" }
Write-Output 'BenchShadowCaster130 -SelfTest: PASS'
$hostBusy = $null -ne (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue)
if (-not $hostBusy) {
    $outPre = (& powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\BenchShadowCaster130.ps1" 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0 -or $outPre -notmatch 'Preflight OK \[ShadowCasterAB\]') { throw "BenchShadowCaster130 preflight failed: $outPre" }
    Write-Output 'BenchShadowCaster130 read-only preflight: PASS'
} else {
    Write-Output 'BenchShadowCaster130 preflight: SKIP (host running Cities/LosslessScaling)'
}

Write-Host '=== V13Step31Checks: ALL PASS ===' -ForegroundColor Green
