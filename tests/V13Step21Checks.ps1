# Offline verification for CS1 Turbo v1.3 Step 2.1 (BuildingPropsCache + per-OS-thread RenderDiag).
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

# 1. Build standard release DLL & verify RenderDiagProfiler exclusion
Write-Host '=== 1. Standard release build & RenderDiag exclusion ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -NoDeploy -Isolated
if ($LASTEXITCODE -ne 0) { throw "Release build failed ($LASTEXITCODE)" }
$relPath = Join-Path $root 'build\clean-130\off\CS1Turbo.dll'
$relAsm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($relPath))
if ($null -ne $relAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $false)) {
    throw 'RenderDiagProfiler leaked into standard release DLL!'
}
Write-Output 'Release exclusion: PASS (RenderDiagProfiler absent)'

# 2. Config defaults, SafeMode / FullRollback / Vanilla, XML round-trip, BenchRequest override
Write-Host '=== 2. Config, SafeMode, Rollback, XML & BenchRequest checks ==='
$cfgType = $relAsm.GetType('CS1Turbo.TurboConfig', $true)
$profileType = $relAsm.GetType('CS1Turbo.TurboProfile', $true)
$runtimeType = $relAsm.GetType('CS1Turbo.CS1TurboRuntime', $true)
$reqType = $relAsm.GetType('CS1Turbo.BenchRequest', $true)

$cfg = [Activator]::CreateInstance($cfgType)
if ($cfgType.GetField('EnableBuildingPropsCache').GetValue($cfg) -ne $false) {
    throw 'EnableBuildingPropsCache must default to false!'
}

# Preserved across non-Vanilla profiles; cleared ONLY by Vanilla.
# Note: ApplyProfile(Balanced) references UnityEngine.SystemInfo.graphicsMemorySize (ECall),
# which CLR 4 rejects when JITting offline, so verify ApplyProfile's IL stores directly.
$ops = @{}
[Reflection.Emit.OpCodes].GetFields() | ForEach-Object {
    $op = $_.GetValue($null); $code = [int]$op.Value; if ($code -lt 0) { $code += 65536 }; $ops[$code] = $op
}
$applyProfile = $cfgType.GetMethod('ApplyProfile')
$apBytes = $applyProfile.GetMethodBody().GetILAsByteArray()
$bpcStores = @()
$prevOp = $null
for ($i = 0; $i -lt $apBytes.Length;) {
    $key = [int]$apBytes[$i]; $i++
    if ($key -eq 254) { $key = 65024 + [int]$apBytes[$i]; $i++ }
    $op = $ops[$key]
    if (!$op) { throw "Invalid IL opcode at $i in ApplyProfile" }
    if ($op.Name -eq 'stfld') {
        $member = $applyProfile.Module.ResolveMember([BitConverter]::ToInt32($apBytes, $i))
        if ($member.Name -eq 'EnableBuildingPropsCache') {
            $bpcStores += $prevOp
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
        InlineSwitch { 4 + 4 * [BitConverter]::ToInt32($apBytes, $i) }
        default { 4 }
    }
    $prevOp = $op.Name
    $i += $len
}
if ($bpcStores.Count -ne 1 -or $bpcStores[0] -ne 'ldc.i4.0') {
    throw "Expected ApplyProfile to store false ONLY once (Vanilla), found: $($bpcStores -join ', ')"
}
# Double-check config.cs places that single store inside Vanilla branch
$cfgSrc = [IO.File]::ReadAllText((Join-Path $root 'src\Config.cs'))
$apStart = $cfgSrc.IndexOf('public void ApplyProfile(')
$vanStart = $cfgSrc.IndexOf('if (profile == TurboProfile.Vanilla)', $apStart)
$mqStart = $cfgSrc.IndexOf('else if (profile == TurboProfile.MaximumQuality)', $apStart)
$bpcIdx = $cfgSrc.IndexOf('EnableBuildingPropsCache = false;', $apStart)
if ($bpcIdx -lt $vanStart -or $bpcIdx -gt $mqStart) {
    throw 'EnableBuildingPropsCache = false must live inside Vanilla branch of ApplyProfile!'
}

# SafeMode via EnforceSafetyPolicy & DisableExperimentalOptimizations
$cfgSafe = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('EnableBuildingPropsCache').SetValue($cfgSafe, $true)
$cfgType.GetField('SafeMode').SetValue($cfgSafe, $true)
$enforce = $runtimeType.GetMethod('EnforceSafetyPolicy', [Reflection.BindingFlags]'Public,NonPublic,Static')
if ($null -eq $enforce) { throw 'Missing CS1TurboRuntime.EnforceSafetyPolicy' }
$enforce.Invoke($null, @($cfgSafe)) | Out-Null
if ($cfgType.GetField('EnableBuildingPropsCache').GetValue($cfgSafe) -ne $false) {
    throw 'SafeMode via EnforceSafetyPolicy did not disable EnableBuildingPropsCache!'
}
# Reset _safeModeActive so subsequent tests aren't tainted
$smField = $runtimeType.GetField('_safeModeActive', [Reflection.BindingFlags]'NonPublic,Static')
if ($null -ne $smField) { $smField.SetValue($null, $false) }

$disableExp = $runtimeType.GetMethod('DisableExperimentalOptimizations', [Reflection.BindingFlags]'NonPublic,Static')
if ($null -eq $disableExp) { throw 'Missing CS1TurboRuntime.DisableExperimentalOptimizations' }
$cfgExp = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('EnableBuildingPropsCache').SetValue($cfgExp, $true)
$changed = [bool]$disableExp.Invoke($null, @($cfgExp))
if (-not $changed -or $cfgType.GetField('EnableBuildingPropsCache').GetValue($cfgExp) -ne $false) {
    throw 'DisableExperimentalOptimizations did not disable EnableBuildingPropsCache!'
}

# Inspect FullRollbackToVanilla IL to verify it calls DisableExperimentalOptimizations, UpdateConfig, ResetSessionCache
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
$rollbackFn = $runtimeType.GetMethod('FullRollbackToVanilla', [Reflection.BindingFlags]'Public,Static')
$rbCalls = @(Get-CalledMethods $rollbackFn)
foreach ($reqCall in 'CS1TurboRuntime.DisableExperimentalOptimizations', 'BuildingPropsCache.UpdateConfig', 'BuildingPropsCache.ResetSessionCache') {
    if ($rbCalls -notcontains $reqCall) {
        throw "FullRollbackToVanilla missing expected call: $reqCall (found: $($rbCalls -join ', '))"
    }
}

# XML round-trip (true, false, and missing element from v1.2.3 XML)
$ser = [System.Xml.Serialization.XmlSerializer]::new($cfgType)
foreach ($val in $true, $false) {
    $src = [Activator]::CreateInstance($cfgType)
    $cfgType.GetField('EnableBuildingPropsCache').SetValue($src, $val)
    $sw = [System.IO.StringWriter]::new()
    $ser.Serialize($sw, $src)
    $sr = [System.IO.StringReader]::new($sw.ToString())
    $rt = $ser.Deserialize($sr)
    if ($cfgType.GetField('EnableBuildingPropsCache').GetValue($rt) -ne $val) {
        throw "XML round-trip mismatch for EnableBuildingPropsCache=$val"
    }
}
$legacyXml = '<TurboConfig><Enabled>true</Enabled><Profile>Balanced</Profile></TurboConfig>'
$rtLegacy = $ser.Deserialize([System.IO.StringReader]::new($legacyXml))
if ($cfgType.GetField('EnableBuildingPropsCache').GetValue($rtLegacy) -ne $false) {
    throw 'Legacy XML without EnableBuildingPropsCache did not default to false!'
}

# BenchRequest override test
$req = [Activator]::CreateInstance($reqType)
$reqCfg = [Activator]::CreateInstance($cfgType)
$reqType.GetField('BuildingPropsCache').SetValue($req, 1)
$reqType.GetMethod('ApplyPhaseAOverrides').Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableBuildingPropsCache').GetValue($reqCfg) -ne $true) {
    throw 'BenchRequest.ApplyPhaseAOverrides(1) failed!'
}
$reqType.GetField('BuildingPropsCache').SetValue($req, 0)
$reqType.GetMethod('ApplyPhaseAOverrides').Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableBuildingPropsCache').GetValue($reqCfg) -ne $false) {
    throw 'BenchRequest.ApplyPhaseAOverrides(0) failed!'
}
$reqType.GetField('BuildingPropsCache').SetValue($req, -1)
$cfgType.GetField('EnableBuildingPropsCache').SetValue($reqCfg, $true)
$reqType.GetMethod('ApplyPhaseAOverrides').Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableBuildingPropsCache').GetValue($reqCfg) -ne $true) {
    throw 'BenchRequest.ApplyPhaseAOverrides(-1) should preserve existing flag!'
}
Write-Output 'Config/SafeMode/FullRollback/Vanilla/XML/BenchRequest checks: PASS'

# 3. IL zero-allocation check on ALL BuildingPropsCache hot methods
Write-Host '=== 3. BuildingPropsCache hot-method IL zero-alloc check ==='
$bpcType = $relAsm.GetType('CS1Turbo.Optimizations.BuildingPropsCache', $true)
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
    'RenderPropsPrefix', 'TryResolveRootParent', 'TryMatchSlot', 'BuildSlot',
    'RenderSlot', 'RenderSlice', 'InvalidateBuilding', 'BumpDistrictEpoch',
    'Post_RefreshInstance', 'Post_InvalidateBuildingArg0', 'Post_BumpDistrictEpoch',
    'HasGetPropRenderIdOverride', 'ClearActiveSlotsOnly'
)
$allocs = @()
foreach ($n in $hotNames) {
    $m = $bpcType.GetMethod($n, $hotFlags)
    if ($null -eq $m) { throw "Missing BuildingPropsCache method: $n" }
    $allocs += @(Get-Allocs $m)
}
if ($allocs.Count -ne 0) {
    throw "Allocations found in BuildingPropsCache hot methods: $($allocs -join '; ')"
}
Write-Output "BuildingPropsCache hot-method IL check: PASS ($($hotNames.Count) methods, 0 newobj/newarr/box)"

# 4. Functional unit tests against BuildingPropsCache
Write-Host '=== 4. BuildingPropsCache functional unit tests ==='
function Get-Prop([string]$name) { $bpcType.GetProperty($name, $hotFlags).GetValue($null, $null) }
$resetFn = $bpcType.GetMethod('ResetTestState', $hotFlags)
$insertFn = $bpcType.GetMethod('SimulateInsertForTest', $hotFlags)
$lookupFn = $bpcType.GetMethod('SimulateLookupForTest', $hotFlags)
$invFn = $bpcType.GetMethod('InvalidateBuilding', $hotFlags)
$bumpFn = $bpcType.GetMethod('BumpDistrictEpoch', $hotFlags)
$clearFn = $bpcType.GetMethod('ResetSessionCache', $hotFlags)
$errFn = $bpcType.GetMethod('SimulateErrorForTest', $hotFlags)

$cacheCap = [int](Get-Prop 'CacheCapacity')
$poolCap = [int](Get-Prop 'PoolCapacity')
if ($cacheCap -le 0 -or $poolCap -le 0) { throw "Invalid capacities: cache=$cacheCap pool=$poolCap" }

$resetFn.Invoke($null, @()) | Out-Null

$infoA = [Runtime.Serialization.FormatterServices]::GetUninitializedObject([BuildingInfo])
$infoB = [Runtime.Serialization.FormatterServices]::GetUninitializedObject([BuildingInfo])
$propType = [BuildingInfo].GetNestedType('Prop', [Reflection.BindingFlags]'Public,NonPublic')
if ($null -eq $propType) { throw 'Could not resolve BuildingInfo.Prop type' }
$propItem = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($propType)
$propsA = [Array]::CreateInstance($propType, 1)
$propsA.SetValue($propItem, 0)
$propsB = [Array]::CreateInstance($propType, 1)
$propsB.SetValue($propItem, 0)

$vPos = [UnityEngine.Vector3]::new(100, 20, 300)
$vRoot = [UnityEngine.Vector3]::new(100, 20, 300)
$vInst = [UnityEngine.Vector3]::new(100, 20, 300)
$mat = [UnityEngine.Matrix4x4]::identity
$mat.m00 = 1.0; $mat.m02 = 0.0; $mat.m03 = 100.0; $mat.m13 = 20.0; $mat.m23 = 300.0

function Do-Lookup($bid, $info, $props, $pos, $ang, $len, $dp, $rp, $rpos, $ipos, $m, $rhm, $col, $ret) {
    [bool]$lookupFn.Invoke($null, [object[]]@([int]$bid, $info, $props, $pos, [single]$ang, [int]$len, [uint16]$dp, [uint16]$rp, $rpos, $ipos, $m, [bool]$rhm, [bool]$col, [bool]$ret))
}
function Do-Insert($bid, $info, $props, $pos, $ang, $len, $dp, $rp, $rpos, $ipos, $m, $cnt, $rhm, $col, $ret) {
    [bool]$insertFn.Invoke($null, [object[]]@([int]$bid, $info, $props, $pos, [single]$ang, [int]$len, [uint16]$dp, [uint16]$rp, $rpos, $ipos, $m, [int]$cnt, [bool]$rhm, [bool]$col, [bool]$ret))
}

# Miss -> Insert -> Hit
if (Do-Lookup 42 $infoA $propsA $vPos 0.5 4 0 42 $vRoot $vInst $mat $false $true $false) { throw 'Expected miss on empty cache' }
if (-not (Do-Insert 42 $infoA $propsA $vPos 0.5 4 0 42 $vRoot $vInst $mat 5 $false $true $false)) { throw 'Insert failed' }
if (-not (Do-Lookup 42 $infoA $propsA $vPos 0.5 4 0 42 $vRoot $vInst $mat $false $true $false)) { throw 'Expected hit after insert' }
if ((Get-Prop 'CachedBuildingCount') -ne 1 -or (Get-Prop 'CachedEntryCount') -ne 5) { throw 'Unexpected counts after single insert' }

# Fingerprint mismatch tests (every key field including all 12 affine matrix elements m00..m23,
# each tested against a fresh populated slot asserting FingerprintMismatches +1)
$matMutations = @{}
foreach ($f in 'm00','m01','m02','m03','m10','m11','m12','m13','m20','m21','m22','m23') {
    $mc = $mat
    $mc.$f = [single]($mc.$f + 0.25)
    $matMutations[$f] = $mc
}
$fpCases = @(
    @{ Name = 'info';       Args = @($infoB, $propsA, $vPos, 0.5, 4, 0, 42, $vRoot, $vInst, $mat, $false, $true, $false) },
    @{ Name = 'propsArray'; Args = @($infoA, $propsB, $vPos, 0.5, 4, 0, 42, $vRoot, $vInst, $mat, $false, $true, $false) },
    @{ Name = 'dataPos';    Args = @($infoA, $propsA, ([UnityEngine.Vector3]::new(101,20,300)), 0.5, 4, 0, 42, $vRoot, $vInst, $mat, $false, $true, $false) },
    @{ Name = 'dataAngle';  Args = @($infoA, $propsA, $vPos, 0.9, 4, 0, 42, $vRoot, $vInst, $mat, $false, $true, $false) },
    @{ Name = 'dataLength'; Args = @($infoA, $propsA, $vPos, 0.5, 5, 0, 42, $vRoot, $vInst, $mat, $false, $true, $false) },
    @{ Name = 'directPar';  Args = @($infoA, $propsA, $vPos, 0.5, 4, 7, 42, $vRoot, $vInst, $mat, $false, $true, $false) },
    @{ Name = 'rootParId';  Args = @($infoA, $propsA, $vPos, 0.5, 4, 0, 99, $vRoot, $vInst, $mat, $false, $true, $false) },
    @{ Name = 'rootParPos'; Args = @($infoA, $propsA, $vPos, 0.5, 4, 0, 42, ([UnityEngine.Vector3]::new(102,20,300)), $vInst, $mat, $false, $true, $false) },
    @{ Name = 'instPos';    Args = @($infoA, $propsA, $vPos, 0.5, 4, 0, 42, $vRoot, ([UnityEngine.Vector3]::new(100,25,300)), $mat, $false, $true, $false) },
    @{ Name = 'reqHMap';    Args = @($infoA, $propsA, $vPos, 0.5, 4, 0, 42, $vRoot, $vInst, $mat, $true, $true, $false) },
    @{ Name = 'colorize';   Args = @($infoA, $propsA, $vPos, 0.5, 4, 0, 42, $vRoot, $vInst, $mat, $false, $false, $false) },
    @{ Name = 'randEffect'; Args = @($infoA, $propsA, $vPos, 0.5, 4, 0, 42, $vRoot, $vInst, $mat, $false, $true, $true) }
)
foreach ($f in 'm00','m01','m02','m03','m10','m11','m12','m13','m20','m21','m22','m23') {
    $fpCases += @{ Name = "mat_$f"; Args = @($infoA, $propsA, $vPos, 0.5, 4, 0, 42, $vRoot, $vInst, $matMutations[$f], $false, $true, $false) }
}
foreach ($fc in $fpCases) {
    [void](Do-Insert 42 $infoA $propsA $vPos 0.5 4 0 42 $vRoot $vInst $mat 5 $false $true $false)
    $mmBefore = [long](Get-Prop 'FingerprintMismatches')
    $a = $fc.Args
    $hit = Do-Lookup 42 $a[0] $a[1] $a[2] $a[3] $a[4] $a[5] $a[6] $a[7] $a[8] $a[9] $a[10] $a[11] $a[12]
    $mmAfter = [long](Get-Prop 'FingerprintMismatches')
    if ($hit) { throw "Fingerprint failed to detect change in: $($fc.Name)" }
    if ($mmAfter -ne ($mmBefore + 1)) { throw "Expected FingerprintMismatches +1 for $($fc.Name), got $mmBefore -> $mmAfter" }
}
[void](Do-Insert 42 $infoA $propsA $vPos 0.5 4 0 42 $vRoot $vInst $mat 5 $false $true $false)
[void](Do-Insert 43 $infoA $propsA $vPos 0.5 4 0 43 $vRoot $vInst $mat 3 $false $true $false)

# InvalidateBuilding(42) removes 42 only
$invFn.Invoke($null, @(42)) | Out-Null
if (Do-Lookup 42 $infoA $propsA $vPos 0.5 4 0 42 $vRoot $vInst $mat $false $true $false) { throw 'Building 42 should miss after InvalidateBuilding' }
if (-not (Do-Lookup 43 $infoA $propsA $vPos 0.5 4 0 43 $vRoot $vInst $mat $false $true $false)) { throw 'Building 43 should still hit' }

# District epoch invalidation
$epBefore = [int](Get-Prop 'DistrictEpoch')
$bumpFn.Invoke($null, @()) | Out-Null
if ([int](Get-Prop 'DistrictEpoch') -le $epBefore) { throw 'DistrictEpoch did not increment' }
if (Do-Lookup 43 $infoA $propsA $vPos 0.5 4 0 43 $vRoot $vInst $mat $false $true $false) { throw 'Building 43 should miss after BumpDistrictEpoch' }

# Out-of-bounds building ID safety
if (Do-Insert -1 $infoA $propsA $vPos 0.5 4 0 0 $vRoot $vInst $mat 1 $false $true $false) { throw 'Negative buildingID must fail safely' }
if (Do-Insert 70000 $infoA $propsA $vPos 0.5 4 0 0 $vRoot $vInst $mat 1 $false $true $false) { throw 'Oversized buildingID must fail safely' }

# Bounded eviction with > CacheCapacity buildings
$resetFn.Invoke($null, @()) | Out-Null
$totalToInsert = $cacheCap + 105
for ($b = 1; $b -le $totalToInsert; $b++) {
    if (-not (Do-Insert $b $infoA $propsA $vPos 0.5 4 0 ([uint16]($b % 65535)) $vRoot $vInst $mat 4 $false $true $false)) {
        throw "Insert failed during eviction test at b=$b"
    }
}
$cb = [int](Get-Prop 'CachedBuildingCount')
$ce = [int](Get-Prop 'CachedEntryCount')
$ev = [long](Get-Prop 'Evictions')
if ($cb -gt $cacheCap -or $ce -gt $poolCap -or $ev -le 0) {
    throw "Bounded eviction invariant failed: buildings=$cb/$cacheCap entries=$ce/$poolCap evictions=$ev"
}
if (-not (Do-Lookup $totalToInsert $infoA $propsA $vPos 0.5 4 0 ([uint16]($totalToInsert % 65535)) $vRoot $vInst $mat $false $true $false)) {
    throw 'Most recently inserted building should hit after eviction cycle'
}

# Pool-capacity eviction (entries > MaxPooledEntries)
$resetFn.Invoke($null, @()) | Out-Null
$chunk = 256
$poolRounds = [int][math]::Ceiling($poolCap / $chunk) + 3
for ($b = 1; $b -le $poolRounds; $b++) {
    if (-not (Do-Insert $b $infoA $propsA $vPos 0.5 4 0 ([uint16]$b) $vRoot $vInst $mat $chunk $false $true $false)) {
        throw "Pool eviction insert failed at b=$b"
    }
}
if ([int](Get-Prop 'CachedEntryCount') -gt $poolCap -or [long](Get-Prop 'Evictions') -le 0) {
    throw 'Pool capacity bound failed!'
}

# ResetSessionCache cleanup
$clearFn.Invoke($null, @()) | Out-Null
if ((Get-Prop 'CachedBuildingCount') -ne 0 -or (Get-Prop 'CachedEntryCount') -ne 0) {
    throw 'ResetSessionCache did not clear pools!'
}

# Exception trip -> safe vanilla fallback
$resetFn.Invoke($null, @()) | Out-Null
[void](Do-Insert 100 $infoA $propsA $vPos 0.5 4 0 100 $vRoot $vInst $mat 2 $false $true $false)
$ex = [InvalidOperationException]::new('Simulated BuildingPropsCache error')
$t1 = [bool]$errFn.Invoke($null, @($ex))
$t2 = [bool]$errFn.Invoke($null, @($ex))
$t3 = [bool]$errFn.Invoke($null, @($ex))
if ($t1 -or $t2 -or (-not $t3)) { throw "Expected trip on 3rd error, got t1=$t1 t2=$t2 t3=$t3" }
if (-not (Get-Prop 'IsTripped') -or (Get-Prop 'IsRuntimeEnabled')) { throw 'Tripped state invalid!' }
if ((Get-Prop 'CachedBuildingCount') -ne 0) { throw 'Cache not cleared on trip!' }
if (Do-Lookup 100 $infoA $propsA $vPos 0.5 4 0 100 $vRoot $vInst $mat $false $true $false) { throw 'Tripped cache must fall back to vanilla!' }
$resetFn.Invoke($null, @()) | Out-Null
Write-Output "BuildingPropsCache unit tests: PASS (hit/miss, $($fpCases.Count) fingerprints incl. 12 affine matrix elements, invalidation, epoch, eviction $totalToInsert->$cb/$cacheCap, pool bound, reset, 3-error trip)"

# 5. -RenderDiag compile & per-OS-thread CPU diff smoke test
Write-Host '=== 5. -RenderDiag build & per-OS-thread CPU diff test ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -RenderDiag
if ($LASTEXITCODE -ne 0) { throw "RenderDiag build failed ($LASTEXITCODE)" }
$diagPath = Join-Path $root 'build\v13-diag\RENDER_DIAG\CS1Turbo.dll'
$diagAsm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($diagPath))
$rdType = $diagAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $true)
$osFn = $rdType.GetMethod('CaptureOsThreadDiffForTest', $hotFlags)
if ($null -eq $osFn) { throw 'Missing RenderDiagProfiler.CaptureOsThreadDiffForTest' }
$osArgs = [object[]]@([int]0, [double]0.0, [int]0)
$osOk = [bool]$osFn.Invoke($null, $osArgs)
$osMethodProp = $rdType.GetProperty('LastOsThreadMethod', $hotFlags)
$osMethod = if ($osMethodProp) { [string]$osMethodProp.GetValue($null, $null) } else { '' }
if (-not $osOk -or $osArgs[0] -le 0 -or $osArgs[2] -le 0 -or $osMethod -notlike 'Toolhelp32+GetThreadTimes*') {
    throw "CaptureOsThreadDiffForTest failed: ok=$osOk method=$osMethod threads=$($osArgs[0]) topMs=$($osArgs[1]) mainTid=$($osArgs[2])"
}
Write-Output "RenderDiag OS-thread CPU diff: PASS (method=$osMethod, threads=$($osArgs[0]), topTotalMs=$([math]::Round($osArgs[1], 3)), mainTid=$($osArgs[2]))"

# 6. BenchBuildingProps130.ps1 -SelfTest, read-only preflight & -ReprocessDir check
Write-Host '=== 6. BenchBuildingProps130.ps1 self-test, preflight & reprocess ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\BenchBuildingProps130.ps1" -SelfTest
if ($LASTEXITCODE -ne 0) { throw "BenchBuildingProps130 -SelfTest failed ($LASTEXITCODE)" }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\BenchBuildingProps130.ps1"
if ($LASTEXITCODE -ne 0) { throw "BenchBuildingProps130 preflight failed ($LASTEXITCODE)" }
$rpTarget = Join-Path $root 'benchmarks\backup\BuildingPropsAB\a6d072ce95d3'
if (Test-Path -LiteralPath $rpTarget) {
    $rpOut = (powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\BenchBuildingProps130.ps1" -ReprocessDir $rpTarget | Out-String)
    if ($LASTEXITCODE -ne 0) { throw "BenchBuildingProps130 -ReprocessDir failed ($LASTEXITCODE)" }
    if ($rpOut -notmatch '3[.,]2615' -or $rpOut -notmatch '2[.,]4728' -or $rpOut -notmatch '5[.,]6543' -or $rpOut -notmatch '4[.,]8721') {
        throw "BenchBuildingProps130 -ReprocessDir output missing expected rescued zone timings!`n$rpOut"
    }
    Write-Output 'BenchBuildingProps130 -ReprocessDir: PASS (rescued BuildingAI.RenderProps 3.2615 -> 2.4728 ms)'
} else {
    Write-Output 'BenchBuildingProps130 -ReprocessDir: SKIP (backup dir absent)'
}

Write-Host '=== V13Step21Checks: ALL PASS ===' -ForegroundColor Green
