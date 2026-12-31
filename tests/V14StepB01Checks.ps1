# Offline verification for CS1 Turbo v1.4-pacing B-01 (BuildingDuplicateLodCull, MIT MOREFPS Doppi):
#   1. Release + RENDER_DIAG builds, exclusion checks, triple embedded AssetBundles
#   2. Config defaults, ApplyProfile/ApplyVisualPreset resets, SafeMode, FullRollback, OnGameLevelLoaded, RestoreSession, XML, BenchRequest
#   3. ModCompatRegistry auto-OFF & manual CompatMoreFps guard
#   4. Harmony target signatures + exact priority ordering envelope vs BuildingLodInstancer
#   5. Strict IL zero-allocation check (0 newobj/newarr/box) on ALL BuildingDuplicateLodCull hot methods
#   6. Offline unit tests covering every guard, MegaRenderGroup readiness, re-entrancy, BLI coexistence, NaN/overhang, and 3-error breaker
#   7. BenchB01Doppi140.ps1 static protocol checks + SelfTest + read-only PreflightOnly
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

# 1. Build Release + RENDER_DIAG (strictly offline: -NoDeploy -Isolated)
Write-Host '=== 1. Release & RENDER_DIAG builds, exclusion, and triple bundle checks ==='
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
foreach ($trig in 'building_duplicate_lod_cull', 'BDLC_PATCHED', 'BDLC=') {
    if (Test-Utf16String $relBytes $trig) {
        throw "Diag string '$trig' leaked into Release DLL!"
    }
}
$diagBytes = [IO.File]::ReadAllBytes($diagPath)
foreach ($trig in 'building_duplicate_lod_cull', 'BDLC_PATCHED', 'BDLC=') {
    if (-not (Test-Utf16String $diagBytes $trig)) {
        throw "Expected diag string '$trig' missing from RENDER_DIAG DLL!"
    }
}

$treeBundle = Join-Path $root 'assets\bundles\cs1turbo-trees-win.bundle'
$vehBundle = Join-Path $root 'assets\bundles\cs1turbo-vehicles-win.bundle'
$bldBundle = Join-Path $root 'assets\bundles\cs1turbo-buildings-win.bundle'
foreach ($entry in @(
    @{ Name = 'CS1Turbo.Resources.cs1turbo-trees-win.bundle'; Disk = $treeBundle },
    @{ Name = 'CS1Turbo.Resources.cs1turbo-vehicles-win.bundle'; Disk = $vehBundle },
    @{ Name = 'CS1Turbo.Resources.cs1turbo-buildings-win.bundle'; Disk = $bldBundle }
)) {
    $st = $relAsm.GetManifestResourceStream($entry.Name)
    if ($null -eq $st -or $st.Length -le 0) { throw "Missing embedded resource: $($entry.Name)" }
    $len = $st.Length; $st.Dispose()
    $diskLen = (Get-Item -LiteralPath $entry.Disk).Length
    if ($len -ne $diskLen) { throw "Embedded $($entry.Name) size ($len) != disk ($diskLen)" }
}
Write-Output 'Release/Diag builds, exclusion, and triple embedded bundles: PASS'

# 2. Config defaults, ApplyProfile / ApplyVisualPreset resets, SafeMode, Rollback, Lifecycle, XML, BenchRequest
Write-Host '=== 2. Config, SafeMode, FullRollback, Lifecycle, XML & BenchRequest checks ==='
$cfgType = $relAsm.GetType('CS1Turbo.TurboConfig', $true)
$rtType = $relAsm.GetType('CS1Turbo.CS1TurboRuntime', $true)
$reqType = $relAsm.GetType('CS1Turbo.BenchRequest', $true)
$visEnum = $relAsm.GetType('CS1Turbo.Optimizations.VisualPreset', $true)
$profEnum = $relAsm.GetType('CS1Turbo.TurboProfile', $true)

$cfg = [Activator]::CreateInstance($cfgType)
if ($cfgType.GetField('EnableBuildingDuplicateLodCull').GetValue($cfg) -ne $false) {
    throw 'EnableBuildingDuplicateLodCull must default to false!'
}

foreach ($p in [Enum]::GetValues($profEnum)) {
    if ("$p" -eq 'Custom') { continue }
    $c = [Activator]::CreateInstance($cfgType)
    $cfgType.GetField('EnableBuildingDuplicateLodCull').SetValue($c, $true)
    $cfgType.GetMethod('ApplyProfile').Invoke($c, @($p)) | Out-Null
    if ($cfgType.GetField('EnableBuildingDuplicateLodCull').GetValue($c) -ne $false) {
        throw "ApplyProfile($p) did not reset EnableBuildingDuplicateLodCull to false!"
    }
}
foreach ($v in [Enum]::GetValues($visEnum)) {
    $c = [Activator]::CreateInstance($cfgType)
    $cfgType.GetField('EnableBuildingDuplicateLodCull').SetValue($c, $true)
    $cfgType.GetMethod('ApplyVisualPreset').Invoke($c, @($v)) | Out-Null
    if ($cfgType.GetField('EnableBuildingDuplicateLodCull').GetValue($c) -ne $false) {
        throw "ApplyVisualPreset($v) did not reset EnableBuildingDuplicateLodCull to false!"
    }
}

$cfgSafe = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('EnableBuildingDuplicateLodCull').SetValue($cfgSafe, $true)
$cfgType.GetField('SafeMode').SetValue($cfgSafe, $true)
$rtType.GetMethod('EnforceSafetyPolicy', [Reflection.BindingFlags]'Public,NonPublic,Static').Invoke($null, @($cfgSafe)) | Out-Null
if ($cfgType.GetField('EnableBuildingDuplicateLodCull').GetValue($cfgSafe) -ne $false) {
    throw 'SafeMode did not disable EnableBuildingDuplicateLodCull!'
}
$smField = $rtType.GetField('_safeModeActive', [Reflection.BindingFlags]'NonPublic,Static')
if ($null -ne $smField) { $smField.SetValue($null, $false) }

$cfgExp = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('EnableBuildingDuplicateLodCull').SetValue($cfgExp, $true)
$changed = [bool]$rtType.GetMethod('DisableExperimentalOptimizations', [Reflection.BindingFlags]'NonPublic,Static').Invoke($null, @($cfgExp))
if (-not $changed -or $cfgType.GetField('EnableBuildingDuplicateLodCull').GetValue($cfgExp) -ne $false) {
    throw 'DisableExperimentalOptimizations did not disable EnableBuildingDuplicateLodCull!'
}

$rbCalls = @(Get-CalledMethods ($rtType.GetMethod('FullRollbackToVanilla', [Reflection.BindingFlags]'Public,Static')))
foreach ($rc in 'BuildingDuplicateLodCull.UpdateConfig', 'BuildingDuplicateLodCull.ResetSessionCache') {
    if ($rbCalls -notcontains $rc) { throw "FullRollbackToVanilla missing: $rc" }
}
$loadCalls = @(Get-CalledMethods ($rtType.GetMethod('OnGameLevelLoaded', [Reflection.BindingFlags]'Public,Static')))
if ($loadCalls -notcontains 'BuildingDuplicateLodCull.ResetSessionCache') {
    throw 'OnGameLevelLoaded missing: BuildingDuplicateLodCull.ResetSessionCache'
}
$resCalls = @(Get-CalledMethods ($rtType.GetMethod('RestoreSession', [Reflection.BindingFlags]'NonPublic,Static')))
if ($resCalls -notcontains 'BuildingDuplicateLodCull.ResetSessionCache') {
    throw 'RestoreSession missing: BuildingDuplicateLodCull.ResetSessionCache'
}
$remCalls = @(Get-CalledMethods ($rtType.GetMethod('RemoveHarmony', [Reflection.BindingFlags]'Public,Static')))
if ($remCalls -notcontains 'BuildingDuplicateLodCull.ResetPatchState') {
    throw 'RemoveHarmony missing: BuildingDuplicateLodCull.ResetPatchState'
}

$ser = [System.Xml.Serialization.XmlSerializer]::new($cfgType)
foreach ($val in $true, $false) {
    $src = [Activator]::CreateInstance($cfgType)
    $cfgType.GetField('EnableBuildingDuplicateLodCull').SetValue($src, $val)
    $sw = [System.IO.StringWriter]::new()
    $ser.Serialize($sw, $src)
    $rt = $ser.Deserialize([System.IO.StringReader]::new($sw.ToString()))
    if ($cfgType.GetField('EnableBuildingDuplicateLodCull').GetValue($rt) -ne $val) {
        throw "XML round-trip mismatch for EnableBuildingDuplicateLodCull=$val"
    }
}
$rtLegacy = $ser.Deserialize([System.IO.StringReader]::new('<TurboConfig><Enabled>true</Enabled></TurboConfig>'))
if ($cfgType.GetField('EnableBuildingDuplicateLodCull').GetValue($rtLegacy) -ne $false) {
    throw 'Legacy XML default incorrect for EnableBuildingDuplicateLodCull!'
}

$req = [Activator]::CreateInstance($reqType)
$reqCfg = [Activator]::CreateInstance($cfgType)
$applyOv = $reqType.GetMethod('ApplyPhaseAOverrides')
$reqField = $reqType.GetField('BuildingDuplicateLodCull')
$reqField.SetValue($req, 1); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableBuildingDuplicateLodCull').GetValue($reqCfg) -ne $true) { throw 'buildingDuplicateLodCull=1 failed' }
$reqField.SetValue($req, 0); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableBuildingDuplicateLodCull').GetValue($reqCfg) -ne $false) { throw 'buildingDuplicateLodCull=0 failed' }
$reqField.SetValue($req, -1); $cfgType.GetField('EnableBuildingDuplicateLodCull').SetValue($reqCfg, $true); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableBuildingDuplicateLodCull').GetValue($reqCfg) -ne $true) { throw 'buildingDuplicateLodCull=-1 failed' }
Write-Output 'Config/SafeMode/FullRollback/Lifecycle/XML/BenchRequest checks: PASS'

# 3. ModCompatRegistry guard (manual CompatMoreFps & auto-detected MoreFpsDetected)
Write-Host '=== 3. ModCompatRegistry MoreFPS auto-OFF checks ==='
$bdlcType = $relAsm.GetType('CS1Turbo.Optimizations.BuildingDuplicateLodCull', $true)
$bliType = $relAsm.GetType('CS1Turbo.Optimizations.BuildingLodInstancer', $true)
$gpuType = $relAsm.GetType('CS1Turbo.Optimizations.GpuOptimizer', $true)
$detType = $relAsm.GetType('CS1Turbo.Optimizations.CompatDetectionResult', $true)
$bf = [Reflection.BindingFlags]'Public,NonPublic,Static'

$bdlcType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$bdlcType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $false, $false)) | Out-Null
$compatCfg = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('Enabled').SetValue($compatCfg, $true)
$cfgType.GetField('EnableBuildingDuplicateLodCull').SetValue($compatCfg, $true)
$bdlcType.GetMethod('UpdateConfig', $bf).Invoke($null, @($compatCfg)) | Out-Null
if (-not [bool]$bdlcType.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) {
    throw 'Expected IsRuntimeEnabled=true when patched & no MoreFPS compat active'
}
$cfgType.GetField('CompatMoreFps').SetValue($compatCfg, $true)
$bdlcType.GetMethod('UpdateConfig', $bf).Invoke($null, @($compatCfg)) | Out-Null
if ([bool]$bdlcType.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) {
    throw 'CompatMoreFps=true did not disable BuildingDuplicateLodCull!'
}
# Auto-detected MoreFpsDetected via GpuOptimizer
$cfgType.GetField('CompatMoreFps').SetValue($compatCfg, $false)
$cfgType.GetField('AutoDetectCompatMods').SetValue($compatCfg, $true)
$gpuInst = [Activator]::CreateInstance($gpuType)
$detInst = [Activator]::CreateInstance($detType)
$detType.GetField('MoreFpsDetected').SetValue($detInst, $true)
$detField = $gpuType.GetField('_compat', [Reflection.BindingFlags]'NonPublic,Instance')
if ($null -eq $detField) { throw 'GpuOptimizer._compat field not found' }
$detField.SetValue($gpuInst, $detInst)
$prevGpu = $rtType.GetField('GpuOpt', [Reflection.BindingFlags]'Public,Static').GetValue($null)
$rtType.GetField('GpuOpt', [Reflection.BindingFlags]'Public,Static').SetValue($null, $gpuInst)
try {
    $bdlcType.GetMethod('UpdateConfig', $bf).Invoke($null, @($compatCfg)) | Out-Null
    if ([bool]$bdlcType.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) {
        throw 'Auto-detected MoreFpsDetected=true did not disable BuildingDuplicateLodCull!'
    }
} finally {
    $rtType.GetField('GpuOpt', [Reflection.BindingFlags]'Public,Static').SetValue($null, $prevGpu)
}
Write-Output 'ModCompatRegistry MoreFPS manual & auto-detect guards: PASS'

# 4. Harmony target signatures & priority envelope vs BuildingLodInstancer
Write-Host '=== 4. Harmony targets & priority envelope checks ==='
$ac = [Reflection.Assembly]::LoadFrom("$managed\Assembly-CSharp.dll")
$endRender = $ac.GetType('BuildingManager').GetMethod('EndRenderingImpl', [Reflection.BindingFlags]'Instance,Public,NonPublic,DeclaredOnly', $null, @([RenderManager+CameraInfo]), $null)
$ri = $ac.GetType('Building').GetMethod('RenderInstance', [Reflection.BindingFlags]'Instance,Public,DeclaredOnly', $null, @([RenderManager+CameraInfo], [uint16], [int]), $null)
$rm5 = $ac.GetType('BuildingAI').GetMethod('RenderMesh', [Reflection.BindingFlags]'Static,Public,DeclaredOnly', $null, @([RenderManager+CameraInfo], [uint16], [Building].MakeByRefType(), [BuildingInfo], [RenderManager+Instance].MakeByRefType()), $null)
$rm7 = $ac.GetType('BuildingAI').GetMethod('RenderMesh', [Reflection.BindingFlags]'Static,Public,DeclaredOnly', $null, @([RenderManager+CameraInfo], [Building].MakeByRefType(), [BuildingInfo], [BuildingInfoBase], [UnityEngine.Matrix4x4], [RenderManager+Instance].MakeByRefType(), [bool]), $null)
if (-not $endRender -or -not $ri -or -not $rm5 -or -not $rm7) {
    throw 'One or more of the 4 Harmony target methods were not found in Assembly-CSharp.dll!'
}
foreach ($spec in @(
    @{ Target = $ri; Expected = @('cameraInfo','buildingID','layerMask') },
    @{ Target = $rm5; Expected = @('cameraInfo','buildingID','data','info','instance') },
    @{ Target = $rm7; Expected = @('cameraInfo','data','info','subInfo','matrix','instance','followTerrain') }
)) {
    $names = @($spec.Target.GetParameters() | ForEach-Object { $_.Name })
    for ($i = 0; $i -lt $spec.Expected.Count; $i++) {
        if ($names[$i] -ne $spec.Expected[$i]) {
            throw "Parameter mismatch on $($spec.Target.Name): got $($names -join ','), expected $($spec.Expected -join ',')"
        }
    }
}

$endPreP = [int]$bdlcType.GetField('EndRenderingPrefixPriority').GetRawConstantValue()
$endFinP = [int]$bdlcType.GetField('EndRenderingFinalizerPriority').GetRawConstantValue()
$riPreP  = [int]$bdlcType.GetField('RenderInstancePrefixPriority').GetRawConstantValue()
$riFinP  = [int]$bdlcType.GetField('RenderInstanceFinalizerPriority').GetRawConstantValue()
$rmPreP  = [int]$bdlcType.GetField('RenderMeshPrefixPriority').GetRawConstantValue()

if (-not ($endPreP -gt [HarmonyLib.Priority]::Low)) { throw "EndRenderingPrefixPriority ($endPreP) must exceed BLI Priority.Low (300)" }
if (-not ($endPreP -gt [HarmonyLib.Priority]::Normal)) { throw "EndRenderingPrefixPriority ($endPreP) must exceed RenderDiag Priority.Normal (400)" }
if (-not ([HarmonyLib.Priority]::High -gt $endFinP)) { throw "BLI Finalizer Priority.High (600) must run before BDLC EndRenderingFinalizerPriority ($endFinP)" }
if (-not ([HarmonyLib.Priority]::Normal -gt $endFinP)) { throw "RenderDiag Finalizer Priority.Normal (400) must run before BDLC EndRenderingFinalizerPriority ($endFinP)" }
if (-not ($riPreP -gt $riFinP)) { throw "RenderInstancePrefixPriority ($riPreP) must exceed Finalizer ($riFinP)" }
if (-not ($rmPreP -ge [HarmonyLib.Priority]::High)) { throw "RenderMeshPrefixPriority ($rmPreP) must be >= High (600)" }
$bdlcSrc = [IO.File]::ReadAllText((Join-Path $root 'src\Optimizations\BuildingDuplicateLodCull.cs'))
if ($bdlcSrc -match 'UnpatchAll|HarmonyPatchType\.All') {
    throw 'BuildingDuplicateLodCull must NEVER call UnpatchAll or HarmonyPatchType.All on shared targets!'
}
Write-Output ("Harmony targets & priority envelope: PASS (EndPre={0}, EndFin={1}, RIPre={2}, RIFin={3}, MeshPre={4})" -f $endPreP, $endFinP, $riPreP, $riFinP, $rmPreP)

# 5. Strict IL zero-allocation audit on ALL hot methods
Write-Host '=== 5. BuildingDuplicateLodCull hot-method IL zero-alloc check ==='
$hotNames = @(
    'EndRenderingPrefix', 'EndRenderingFinalizer',
    'RenderInstancePrefix', 'RenderInstanceFinalizer',
    'EvaluateBuildingForSkip', 'IsMegaLayerReady',
    'RenderMainMeshPrefix', 'RenderSubMeshPrefix',
    'IsInsideBlock', 'CornerInside'
)
$allocs = @()
foreach ($hn in $hotNames) {
    $mi = $bdlcType.GetMethod($hn, $bf)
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

# 6. Offline unit tests
Write-Host '=== 6. BuildingDuplicateLodCull offline unit tests ==='
$dummyUnityMesh = [System.Runtime.Serialization.FormatterServices]::GetUninitializedObject([UnityEngine.Mesh])
$dummyMeshData = [System.Runtime.Serialization.FormatterServices]::GetUninitializedObject([RenderGroup+MeshData])

function New-TestInfo([int]$layer, [bool]$hasLodData = $true, [bool]$diffShader = $false, [float]$minLodDist = 10.0) {
    $info = [System.Runtime.Serialization.FormatterServices]::GetUninitializedObject([BuildingInfo])
    $info.m_prefabDataLayer = $layer
    $info.m_lodMeshData = if ($hasLodData) { $dummyMeshData } else { $null }
    $info.m_lodHasDifferentShader = $diffShader
    $info.m_minLodDistance = $minLodDist
    $gen = [System.Runtime.Serialization.FormatterServices]::GetUninitializedObject([BuildingInfoGen])
    $gen.m_min = New-Object 'UnityEngine.Vector3' (-4, 0, -4)
    $gen.m_max = New-Object 'UnityEngine.Vector3' (4, 12, 4)
    $info.m_generatedInfo = $gen
    return $info
}

function New-TestCamera([float]$x, [float]$y, [float]$z) {
    $cam = [Activator]::CreateInstance([RenderManager+CameraInfo])
    $cam.m_position = New-Object 'UnityEngine.Vector3' ($x, $y, $z)
    $cam.m_forward = New-Object 'UnityEngine.Vector3' (0, 0, 1)
    return $cam
}

function New-TestWorld([int]$layer, [int]$layersRendered, [int]$instanceMask, [bool]$dataDirty, [bool]$meshDirty, [int]$triCount, [bool]$nullInnerMesh, [int]$megaGroupMask, [bool]$megaDirty, [int]$megaTriCount, [bool]$megaMissing) {
    # Building at (0,0,0) -> cx=135, cz=135 -> gx=22, gz=22 -> gi=22*45+22=1012 -> mi=(22/5)*9+(22/5)=40
    $groups = [Array]::CreateInstance([RenderGroup], 45 * 45)
    $megas = [Array]::CreateInstance([MegaRenderGroup], 9 * 9)

    $rg = [System.Runtime.Serialization.FormatterServices]::GetUninitializedObject([RenderGroup])
    $rg.m_x = 22; $rg.m_z = 22
    $rg.m_layersRendered = $layersRendered
    $rg.m_instanceMask = $instanceMask

    $ml = [System.Runtime.Serialization.FormatterServices]::GetUninitializedObject([RenderGroup+MeshLayer])
    $ml.m_layer = $layer
    $ml.m_dataDirty = $dataDirty
    $ml.m_meshDirty = $meshDirty
    $ml.m_triangleCount = $triCount
    $ml.m_bounds = New-Object 'UnityEngine.Bounds' ((New-Object 'UnityEngine.Vector3' (0, 20, 0)), (New-Object 'UnityEngine.Vector3' (100, 100, 100)))
    $mw = [System.Runtime.Serialization.FormatterServices]::GetUninitializedObject([RenderGroup+MeshWrapper])
    $mw.m_mesh = if ($nullInnerMesh) { $null } else { $dummyUnityMesh }
    $ml.m_mesh = $mw
    $rg.m_layers = $ml
    $groups[22 * 45 + 22] = $rg

    $mg = [System.Runtime.Serialization.FormatterServices]::GetUninitializedObject([MegaRenderGroup])
    $mg.m_x = 4; $mg.m_z = 4
    $mg.m_groupMask = $megaGroupMask
    if (-not $megaMissing) {
        $mml = [System.Runtime.Serialization.FormatterServices]::GetUninitializedObject([MegaRenderGroup+MeshLayer])
        $mml.m_layer = $layer
        $mml.m_meshDirty = $megaDirty
        $mml.m_triangleCount = $megaTriCount
        $mml.m_mesh = $dummyUnityMesh
        $mg.m_layers = $mml
    }
    $megas[4 * 9 + 4] = $mg
    return @{ Groups = $groups; Megas = $megas; Layer = $ml; Group = $rg; Mega = $mg }
}

$bldLayer = 9
$bldBit = 1 -shl $bldLayer
$propBit = 1 -shl 10
$farCam = New-TestCamera 2000 100 0
$nearCam = New-TestCamera 0 0 0
$evalMethod = $bdlcType.GetMethod('EvaluateBuildingForSkip', $bf)
$mainPre = $bdlcType.GetMethod('RenderMainMeshPrefix', $bf)
$subPre = $bdlcType.GetMethod('RenderSubMeshPrefix', $bf)
$endPre = $bdlcType.GetMethod('EndRenderingPrefix', $bf)
$endFin = $bdlcType.GetMethod('EndRenderingFinalizer', $bf)
$riFin = $bdlcType.GetMethod('RenderInstanceFinalizer', $bf)
$isInside = $bdlcType.GetMethod('IsInsideBlock', $bf)
$skipField = $bdlcType.GetField('_skipLod', [Reflection.BindingFlags]'NonPublic,Static')
$inMgrField = $bdlcType.GetField('_inBuildingManager', [Reflection.BindingFlags]'NonPublic,Static')

# Set up a 1-slot PrefabCollection<BuildingInfo> safely for offline EvaluateBuildingForSkip tests
$infoObj = New-TestInfo $bldLayer $true $false 10.0
$pcBld = $ac.GetType('PrefabCollection`1').MakeGenericType([BuildingInfo])
$simField = $pcBld.GetField('m_simulationPrefabs', [Reflection.BindingFlags]'Public,NonPublic,Static')
$prevSim = $simField.GetValue($null)
$fastListObj = [Activator]::CreateInstance($simField.FieldType)
$pdType = $ac.GetType('PrefabCollection`1+PrefabData').MakeGenericType([BuildingInfo])
$pdObj = [Activator]::CreateInstance($pdType)
$pdType.GetField('m_prefab').SetValue($pdObj, $infoObj)
$pdArr = [Array]::CreateInstance($pdType, 1)
$pdArr.SetValue($pdObj, 0)
$simField.FieldType.GetField('m_buffer').SetValue($fastListObj, $pdArr)
$simField.FieldType.GetField('m_size').SetValue($fastListObj, 1)
$simField.SetValue($null, $fastListObj)

try {
    function Eval-Building($flags, [int]$layerMask, $world, [bool]$canUse = $true) {
        $bdlcType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
        $bdlcType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true, $true)) | Out-Null
        $stgArgs = [Array]::CreateInstance([object], 2)
        $stgArgs.SetValue($world.Groups, 0)
        $stgArgs.SetValue($world.Megas, 1)
        $bdlcType.GetMethod('SetTestGroups', $bf).Invoke($null, $stgArgs) | Out-Null
        $bdlcType.GetMethod('SetTestCanUseGroupMesh', $bf).Invoke($null, @($canUse)) | Out-Null
        $b = [Activator]::CreateInstance([Building])
        $b.m_flags = $flags
        $b.m_position = New-Object 'UnityEngine.Vector3' (0, 0, 0)
        $b.m_infoIndex = 0
        $argsArr = [object[]]@($b, [uint16]1, $layerMask)
        $evalMethod.Invoke($null, $argsArr) | Out-Null
        return [bool]$skipField.GetValue($null)
    }

    # Case A: valid RenderGroup block + MegaRenderGroup m_groupMask has bit -> SKIP
    $wOk = New-TestWorld $bldLayer $bldBit $propBit $false $false 120 $false $bldBit $false 0 $false
    if (-not (Eval-Building ([Building+Flags]::Created) ($bldBit -bor $propBit) $wOk $true)) {
        throw 'Case A: valid RenderGroup block must set _skipLod=true'
    }

    # Test RenderMainMeshPrefix & RenderSubMeshPrefix suppression and counters
    $inst = [Activator]::CreateInstance([RenderManager+Instance])
    $inst.m_position = New-Object 'UnityEngine.Vector3' (0, 0, 0)
    $inst.m_dataMatrix1 = [UnityEngine.Matrix4x4]::identity
    $mArgs = [object[]]@($farCam, $infoObj, $inst)
    if ([bool]$mainPre.Invoke($null, $mArgs) -ne $false) { throw 'Main mesh inside block (far cam) must be skipped (return false)!' }
    $sArgs = [object[]]@($farCam, $infoObj, [UnityEngine.Matrix4x4]::identity, $inst, $false)
    if ([bool]$subPre.Invoke($null, $sArgs) -ne $false) { throw 'Sub mesh (followTerrain=false) inside block must be skipped (return false)!' }

    # Sub mesh followTerrain=true must NOT skip
    $sFtArgs = [object[]]@($farCam, $infoObj, [UnityEngine.Matrix4x4]::identity, $inst, $true)
    if ([bool]$subPre.Invoke($null, $sFtArgs) -ne $true) { throw 'Sub mesh (followTerrain=true) must NOT be skipped!' }

    # Near camera (CheckRenderDistance true) must NOT skip
    $mNearArgs = [object[]]@($nearCam, $infoObj, $inst)
    if ([bool]$mainPre.Invoke($null, $mNearArgs) -ne $true) { throw 'Near building main mesh must NOT be skipped!' }

    # m_lodMeshData == null must NOT skip
    $infoNoLod = New-TestInfo $bldLayer $false $false 10.0
    if ([bool]$mainPre.Invoke($null, [object[]]@($farCam, $infoNoLod, $inst)) -ne $true) { throw 'm_lodMeshData==null must NOT be skipped!' }

    # m_lodHasDifferentShader == true must NOT skip
    $infoDiffSh = New-TestInfo $bldLayer $true $true 10.0
    if ([bool]$mainPre.Invoke($null, [object[]]@($farCam, $infoDiffSh, $inst)) -ne $true) { throw 'm_lodHasDifferentShader==true must NOT be skipped!' }
    if ([bool]$subPre.Invoke($null, [object[]]@($farCam, $infoDiffSh, [UnityEngine.Matrix4x4]::identity, $inst, $false)) -ne $true) { throw 'Sub mesh m_lodHasDifferentShader==true must NOT be skipped!' }

    # Overhang > 2m outside block bounds must NOT skip
    $instOver = [Activator]::CreateInstance([RenderManager+Instance])
    $instOver.m_position = New-Object 'UnityEngine.Vector3' (60, 0, 0)
    $overMat = [UnityEngine.Matrix4x4]::identity
    $overMat.m03 = [single]60.0
    $instOver.m_dataMatrix1 = $overMat
    if ([bool]$mainPre.Invoke($null, [object[]]@($farCam, $infoObj, $instOver)) -ne $true) { throw 'Overhanging building must NOT be skipped!' }

    # NaN matrix must NOT skip
    $nanMat = [UnityEngine.Matrix4x4]::identity
    $nanMat.m03 = [float]::NaN
    $isInArgs = [object[]]@($nanMat, $infoObj.m_generatedInfo)
    if ([bool]$isInside.Invoke($null, $isInArgs) -ne $false) { throw 'NaN matrix must return false from IsInsideBlock!' }

    # Finalizer publishes counters accurately (1 main + 1 sub = 2 skipped)
    $endFin.Invoke($null, @()) | Out-Null
    $snap = [object[]]@($false, $false, $false, 0, 0, 0, 0, 0, [long]0, 0, '')
    $bdlcType.GetMethod('GetStatsSnapshot', $bf).Invoke($null, $snap) | Out-Null
    if ([int]$snap[3] -ne 2 -or [int]$snap[4] -ne 1 -or [int]$snap[5] -ne 1 -or [int]$snap[6] -ne 1) {
        throw "Unexpected Case A stats: skipped=$($snap[3]) main=$($snap[4]) sub=$($snap[5]) eval=$($snap[6])"
    }

    # Case B: MegaRenderGroup path ((m_groupMask & bit) == 0)
    $wMegaOk = New-TestWorld $bldLayer $bldBit $propBit $false $false 120 $false 0 $false 80 $false
    if (-not (Eval-Building ([Building+Flags]::Created) ($bldBit -bor $propBit) $wMegaOk $true)) {
        throw 'Case B1: ready MegaRenderGroup layer must allow skip'
    }
    $wMegaDirty = New-TestWorld $bldLayer $bldBit $propBit $false $false 120 $false 0 $true 80 $false
    if (Eval-Building ([Building+Flags]::Created) ($bldBit -bor $propBit) $wMegaDirty $true) {
        throw 'Case B2: dirty MegaRenderGroup layer must NOT skip'
    }
    $wMegaEmpty = New-TestWorld $bldLayer $bldBit $propBit $false $false 120 $false 0 $false 0 $false
    if (Eval-Building ([Building+Flags]::Created) ($bldBit -bor $propBit) $wMegaEmpty $true) {
        throw 'Case B3: empty MegaRenderGroup layer must NOT skip'
    }
    $wMegaMissing = New-TestWorld $bldLayer $bldBit $propBit $false $false 120 $false 0 $false 0 $true
    if (Eval-Building ([Building+Flags]::Created) ($bldBit -bor $propBit) $wMegaMissing $true) {
        throw 'Case B4: missing MegaRenderGroup layer must NOT skip'
    }

    # Case C: RenderGroup guards (dataDirty, meshDirty, zero tri, null inner mesh, not rendered, near, loop 2)
    $cases = @(
        @{ Name='dataDirty'; W=(New-TestWorld $bldLayer $bldBit $propBit $true $false 120 $false $bldBit $false 0 $false); Mask=($bldBit -bor $propBit) },
        @{ Name='meshDirty'; W=(New-TestWorld $bldLayer $bldBit $propBit $false $true 120 $false $bldBit $false 0 $false); Mask=($bldBit -bor $propBit) },
        @{ Name='zeroTri'; W=(New-TestWorld $bldLayer $bldBit $propBit $false $false 0 $false $bldBit $false 0 $false); Mask=($bldBit -bor $propBit) },
        @{ Name='nullInnerMesh'; W=(New-TestWorld $bldLayer $bldBit $propBit $false $false 120 $true $bldBit $false 0 $false); Mask=($bldBit -bor $propBit) },
        @{ Name='notRendered'; W=(New-TestWorld $bldLayer 0 $propBit $false $false 120 $false $bldBit $false 0 $false); Mask=($bldBit -bor $propBit) },
        @{ Name='layerIsNear'; W=(New-TestWorld $bldLayer $bldBit ($bldBit -bor $propBit) $false $false 120 $false $bldBit $false 0 $false); Mask=($bldBit -bor $propBit) },
        @{ Name='loop2NoNearMask'; W=(New-TestWorld $bldLayer $bldBit $propBit $false $false 120 $false $bldBit $false 0 $false); Mask=$bldBit }
    )
    foreach ($tc in $cases) {
        if (Eval-Building ([Building+Flags]::Created) $tc.Mask $tc.W $true) {
            throw "Case C ($($tc.Name)) must NOT skip!"
        }
    }

    # Case D: Collapsed, Upgrading, CanUseGroupMesh=false
    if (Eval-Building ([Building+Flags]::Created -bor [Building+Flags]::Collapsed) ($bldBit -bor $propBit) $wOk $true) {
        throw 'Collapsed building must NOT skip!'
    }
    if (Eval-Building ([Building+Flags]::Created -bor [Building+Flags]::Upgrading) ($bldBit -bor $propBit) $wOk $true) {
        throw 'Upgrading building must NOT skip!'
    }
    if (Eval-Building ([Building+Flags]::Created) ($bldBit -bor $propBit) $wOk $false) {
        throw 'CanUseGroupMesh=false must NOT skip!'
    }

    # Case E: Re-entrant RenderInstanceFinalizer restores outer __state
    $skipField.SetValue($null, $true)
    $riFin.Invoke($null, @($false)) | Out-Null
    if ([bool]$skipField.GetValue($null) -ne $false) { throw 'RenderInstanceFinalizer did not restore __state=false!' }
    $riFin.Invoke($null, @($true)) | Out-Null
    if ([bool]$skipField.GetValue($null) -ne $true) { throw 'RenderInstanceFinalizer did not restore __state=true!' }

    # Case F: Nested lifecycle with BuildingLodInstancer (outer BDLC, inner BLI)
    $bdlcType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true, $false)) | Out-Null
    $bliType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
    $camA = [Activator]::CreateInstance([RenderManager+CameraInfo])
    $bliType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, 1, $false, 0, $camA)) | Out-Null
    $endPre.Invoke($null, @()) | Out-Null
    $bliType.GetMethod('EndRenderingPrefix', $bf).Invoke($null, @($camA)) | Out-Null
    if (-not [bool]$inMgrField.GetValue($null)) { throw 'BDLC _inBuildingManager should be true inside envelope' }
    $bliType.GetMethod('EndRenderingFinalizer', $bf).Invoke($null, @()) | Out-Null
    $endFin.Invoke($null, @()) | Out-Null
    if ([bool]$inMgrField.GetValue($null) -or [bool]$skipField.GetValue($null)) {
        throw 'BDLC flags stayed set after nested EndRenderingFinalizer!'
    }

    # Case G: 3-error circuit breaker
    $bdlcType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
    $bdlcType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, $true, $true)) | Out-Null
    $simErr = $bdlcType.GetMethod('SimulateErrorForTest', $bf)
    $tripped = $false
    for ($e = 1; $e -le 3; $e++) {
        $tripped = [bool]$simErr.Invoke($null, @([Exception]::new("err $e")))
    }
    if (-not $tripped -or [bool]$bdlcType.GetProperty('IsRuntimeEnabled').GetValue($null, $null)) {
        throw '3-error circuit breaker did not trip and disable BuildingDuplicateLodCull!'
    }
} finally {
    $simField.SetValue($null, $prevSim)
}
Write-Output 'Offline unit tests (all RenderGroup/MegaRenderGroup/flags/shader/followTerrain/overhang/NaN/re-entrancy/BLI/breaker cases): PASS'

# 7. BenchB01Doppi140.ps1 static protocol checks + SelfTest + read-only PreflightOnly
Write-Host '=== 7. BenchB01Doppi140 SelfTest, protocol checks & PreflightOnly ==='
$benchPath = Join-Path $root 'scripts\BenchB01Doppi140.ps1'
$benchSrc = [IO.File]::ReadAllText($benchPath)
foreach ($pat in 'SNAP_CAMERA_PATH', '[''"]PAUSE[''"]', '[''"]SPEED1[''"]', 'STOP_EXPORT', '-ProcessId', 'START.*-WaitDone') {
    if ($benchSrc -match $pat) { throw "Forbidden token pattern '$pat' found in $benchPath" }
}
foreach ($reqTok in '-noWorkshop', '-force-d3d11', 'SET_PAUSED 1', 'SET_SPEED 1', 'SET_PAUSED 0', 'GET_SIM_STATE', 'SNAP_CAMERA ', 'STOP ', 'BLI=1', 'BDLC=', '--v1_metrics', 'telemetry_collector.ps1', '-OutFile', 'FpsNoGc', 'GcGen0Delta', 'GcGen2Delta', 'TopSpikeMs') {
    if (-not $benchSrc.Contains($reqTok)) { throw "Required token '$reqTok' missing from $benchPath" }
}
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$benchPath" -SelfTest
if ($LASTEXITCODE -ne 0) { throw 'BenchB01Doppi140 SelfTest failed' }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$benchPath" -PreflightOnly
if ($LASTEXITCODE -ne 0) { throw 'BenchB01Doppi140 PreflightOnly failed' }

Write-Host "`nALL v1.4 B-01 BuildingDuplicateLodCull offline checks PASSED." -ForegroundColor Green
