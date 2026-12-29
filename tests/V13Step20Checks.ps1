# Offline verification for CS1 Turbo v1.3 Step 2.0 (-RenderDiag), Step 2.2 doc, and Unity 5.6.7f1 lab.
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$managed = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities_Data\Managed'
foreach ($name in 'UnityEngine', 'ColossalManaged', 'ICities', 'Assembly-CSharp') {
    [void][Reflection.Assembly]::LoadFrom("$managed\$name.dll")
}

# 1. Build standard release DLL & confirm RENDER_DIAG is completely excluded
Write-Host '=== 1. Standard release build & exclusion check ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -NoDeploy -Isolated
if ($LASTEXITCODE -ne 0) { throw "Release build failed ($LASTEXITCODE)" }
$relPath = Join-Path $root 'build\clean-123\off\CS1Turbo.dll'
$relAsm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($relPath))
if ($null -ne $relAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $false)) {
    throw 'RenderDiagProfiler leaked into standard release DLL!'
}
Write-Output 'Release exclusion: PASS (RenderDiagProfiler absent)'

# 2. Run existing v1.2.3 & Safety checks
Write-Host '=== 2. Existing v1.2.3 & Safety checks ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\tests\V123Checks.ps1"
if ($LASTEXITCODE -ne 0) { throw "V123Checks failed ($LASTEXITCODE)" }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\tests\Safety.ps1" -Dll $relPath
if ($LASTEXITCODE -ne 0) { throw "Safety failed ($LASTEXITCODE)" }

# 3. Build -RenderDiag DLL & verify zero direct allocations in hot methods
Write-Host '=== 3. -RenderDiag build & zero-alloc IL check ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -RenderDiag
if ($LASTEXITCODE -ne 0) { throw "RenderDiag build failed ($LASTEXITCODE)" }
$diagPath = Join-Path $root 'build\v13-diag\RENDER_DIAG\CS1Turbo.dll'
$diagAsm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($diagPath))
$rdType = $diagAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $true)

$ops = @{}
[Reflection.Emit.OpCodes].GetFields() | ForEach-Object {
    $op = $_.GetValue($null); $code = [int]$op.Value; if ($code -lt 0) { $code += 65536 }; $ops[$code] = $op
}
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
    'EnterZone', 'ExitZone', 'RecordLodCall', 'OnFrameStart', 'RecordFrameSpikeIfTop',
    'OnCameraPreCull', 'OnCameraPostRender',
    'Pre_RmLateUpdate', 'Fin_RmLateUpdate',
    'Pre_RgCam', 'Fin_RgCam', 'Pre_RgMask', 'Fin_RgMask', 'Pre_MegaRg', 'Fin_MegaRg',
    'Pre_BuildingMgr', 'Fin_BuildingMgr', 'Pre_BuildingProps', 'Fin_BuildingProps',
    'Pre_TreeBegin', 'Fin_TreeBegin', 'Pre_TreeEnd', 'Fin_TreeEnd', 'Pre_TreePost', 'Fin_TreePost',
    'Pre_PropEnd', 'Fin_PropEnd', 'Pre_NetEnd', 'Fin_NetEnd',
    'Pre_VehicleEnd', 'Fin_VehicleEnd', 'Pre_CitizenEnd', 'Fin_CitizenEnd',
    'Pre_TerrainEnd', 'Fin_TerrainEnd', 'Pre_LightEnd', 'Fin_LightEnd',
    'Pre_UiLate', 'Fin_UiLate', 'Pre_UiRender', 'Fin_UiRender',
    'Pre_PropLod', 'Pre_TreeLod', 'Pre_BuildingLod', 'Pre_VehicleLod', 'Pre_CitizenLod'
)
$allocs = @()
foreach ($n in $hotNames) {
    $m = $rdType.GetMethod($n, $hotFlags)
    if ($null -eq $m) { throw "Missing RenderDiagProfiler method: $n" }
    $allocs += @(Get-Allocs $m)
}
if ($allocs.Count -ne 0) { throw "Allocations found in RenderDiagProfiler hot methods: $($allocs -join '; ')" }
Write-Output "RenderDiag hot-method IL check: PASS ($($hotNames.Count) methods, 0 newobj/newarr/box)"

# 4. Functional unit checks: Win32 thread/process timing + inclusive/exclusive nested stack math
Write-Host '=== 4. RenderDiagProfiler functional unit checks ==='
$tryTimes = $rdType.GetMethod('TryReadThreadAndProcessTimes', $hotFlags)
$tArgs1 = [object[]]@([long]0, [long]0, [long]0, [long]0, [uint64]0)
$ok1 = [bool]$tryTimes.Invoke($null, $tArgs1)
# Brief busy work to guarantee monotonic tick advance
$x = 0.0; for ($i = 0; $i -lt 250000; $i++) { $x += [Math]::Sqrt($i) }
$tArgs2 = [object[]]@([long]0, [long]0, [long]0, [long]0, [uint64]0)
$ok2 = [bool]$tryTimes.Invoke($null, $tArgs2)
if (-not ($ok1 -and $ok2)) { throw "Win32 timing call failed: ok1=$ok1 ok2=$ok2" }
if ($tArgs2[0] -lt $tArgs1[0] -or $tArgs2[1] -lt $tArgs1[1] -or $tArgs2[2] -lt $tArgs1[2] -or $tArgs2[3] -lt $tArgs1[3]) {
    throw 'Win32 thread/process times moved backwards!'
}
Write-Output "Win32 timing check: PASS (thrUserDelta=$($tArgs2[1]-$tArgs1[1])x100ns, procUserDelta=$($tArgs2[3]-$tArgs1[3])x100ns, cyclesDelta=$($tArgs2[4]-$tArgs1[4]))"

$resetFn = $rdType.GetMethod('ResetCaptureStateForTest', $hotFlags)
$enterFn = $rdType.GetMethod('EnterZone', $hotFlags)
$exitFn = $rdType.GetMethod('ExitZone', $hotFlags)
$getSums = $rdType.GetMethod('GetZoneSumsForTest', $hotFlags)

$resetFn.Invoke($null, @()) | Out-Null
# Simulate: RenderManager(0) -> BuildingManager(4) -> BuildingAI.RenderProps(5) + TreeManager(7)
$enterFn.Invoke($null, @(0)) | Out-Null
Start-Sleep -Milliseconds 12
$enterFn.Invoke($null, @(4)) | Out-Null
Start-Sleep -Milliseconds 8
$enterFn.Invoke($null, @(5)) | Out-Null
Start-Sleep -Milliseconds 16
$exitFn.Invoke($null, @(5)) | Out-Null
Start-Sleep -Milliseconds 4
$exitFn.Invoke($null, @(4)) | Out-Null
$enterFn.Invoke($null, @(7)) | Out-Null
Start-Sleep -Milliseconds 12
$exitFn.Invoke($null, @(7)) | Out-Null
$exitFn.Invoke($null, @(0)) | Out-Null

function Get-Zone([int]$id) {
    $a = [object[]]@($id, [long]0, [long]0, [long]0, [int]0, [long]0)
    $getSums.Invoke($null, $a) | Out-Null
    [pscustomobject]@{ Incl = $a[1]; Excl = $a[2]; Calls = $a[3]; Depth = $a[4]; Mismatches = $a[5] }
}
$zRm = Get-Zone 0; $zBm = Get-Zone 4; $zBp = Get-Zone 5; $zTm = Get-Zone 7
if ($zRm.Depth -ne 0 -or $zRm.Mismatches -ne 0) { throw "Stack imbalance: depth=$($zRm.Depth) mismatches=$($zRm.Mismatches)" }
if ($zBm.Incl -le $zBp.Incl -or $zBm.Excl -ge $zBm.Incl) { throw "BuildingManager incl/excl invalid: incl=$($zBm.Incl) excl=$($zBm.Excl) child=$($zBp.Incl)" }
if ($zRm.Excl -ge $zRm.Incl -or $zRm.Incl -le ($zBm.Incl + $zTm.Incl)) { throw 'RenderManager incl/excl invalid' }
if ($zBp.Incl -ne $zBp.Excl) { throw 'Leaf zone incl must equal excl' }
Write-Output "Inclusive/Exclusive stack check: PASS (depth=0, mismatches=0, RM=$($zRm.Excl)/$($zRm.Incl), BM=$($zBm.Excl)/$($zBm.Incl), BP=$($zBp.Excl)/$($zBp.Incl), TM=$($zTm.Excl)/$($zTm.Incl))"

# 5. Automated script self-test & read-only preflight
Write-Host '=== 5. DiagRender130.ps1 self-test & read-only preflight ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\DiagRender130.ps1" -SelfTest
if ($LASTEXITCODE -ne 0) { throw "DiagRender130 -SelfTest failed ($LASTEXITCODE)" }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\DiagRender130.ps1"
if ($LASTEXITCODE -ne 0) { throw "DiagRender130 preflight failed ($LASTEXITCODE)" }

# 6. Step 2.2 doc & clean-room Unity 5.6.7f1 lab checks
Write-Host '=== 6. Step 2.2 doc & clean-room Unity 5.6.7f1 lab checks ==='
$treeDoc = Join-Path $root 'docs\TREE_INSTANCING_DESIGN.md'
if (-not (Test-Path -LiteralPath $treeDoc)) { throw 'Missing TREE_INSTANCING_DESIGN.md' }
$shaderFiles = @(
    'unity-lab\Assets\Shaders\CS1Turbo_ClassicLit.shader',
    'unity-lab\Assets\Shaders\CS1Turbo_VanillaBatch16.shader',
    'unity-lab\Assets\Shaders\CS1Turbo_DrawMeshInstanced.shader',
    'unity-lab\Assets\Shaders\CS1Turbo_DrawMeshInstancedIndirect.shader'
)
foreach ($sf in $shaderFiles) {
    $fp = Join-Path $root $sf
    if (-not (Test-Path -LiteralPath $fp)) { throw "Missing shader: $fp" }
    $txt = [IO.File]::ReadAllText($fp)
    foreach ($req in 'PrePassBase', 'PrePassFinal', 'ForwardBase', 'ShadowCaster') {
        if ($txt -notmatch $req) { throw "$sf missing pass $req" }
    }
    if ($txt -match 'LightAndShade|RealLight') { throw "$sf contains forbidden reference!" }
}
$dmiTxt = [IO.File]::ReadAllText((Join-Path $root 'unity-lab\Assets\Shaders\CS1Turbo_DrawMeshInstanced.shader'))
if ($dmiTxt -notmatch 'UNITY_ACCESS_INSTANCED_PROP\(_Color\)') {
    throw 'DrawMeshInstanced shader must use 1-arg Unity 5.6 UNITY_ACCESS_INSTANCED_PROP(_Color)'
}
foreach ($extra in @(
    'unity-lab\ProjectSettings\ProjectVersion.txt',
    'unity-lab\Assets\Scripts\InstancingLabRunner.cs',
    'unity-lab\Assets\Editor\CS1TurboLabBuilder.cs',
    'scripts\SetupUnity567Lab.ps1'
)) {
    if (-not (Test-Path -LiteralPath (Join-Path $root $extra))) { throw "Missing lab file: $extra" }
}
Write-Output 'Clean-room Unity 5.6.7f1 lab & TreeInstancer doc checks: PASS'

# 7. Confirm Phase 1 invariants & untouched live v1.2.3 DLL
Write-Host '=== 7. Phase 1 invariants re-check ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\tests\V13Phase1Checks.ps1"
if ($LASTEXITCODE -ne 0) { throw "V13Phase1Checks failed ($LASTEXITCODE)" }
