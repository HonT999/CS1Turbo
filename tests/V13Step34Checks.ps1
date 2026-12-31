# Offline verification for CS1 Turbo v1.3 Step 3.4 (BuildingLodInstancer):
#   1. Release + RENDER_DIAG builds, exclusion checks, triple embedded AssetBundles & SHA256
#   2. Config defaults, ApplyProfile/ApplyVisualPreset resets, SafeMode, FullRollback, OnGameLevelLoaded, XML, BenchRequest
#   3. IL zero-allocation check on ALL BuildingLodInstancer hot methods
#   4. Offline unit tests (4*8+3=35 -> 1 batch & 4 overflows eliminated, constructing state.y<999, InfoMode, cam mismatch, outside window, cap, 3-error breaker, idempotent ReleaseAllBuffers)
#   5. SmokeBuildingLodInstancer130 & BenchBuildingLodInstancer130 static protocol checks + SelfTests + read-only preflights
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
foreach ($trig in 'SET_DAYTIME', 'CAPTURE_PNG', 'building_lod_instancer', 'BLI_BACKEND', 'BLI_PATCHED', 'overflows_eliminated', 'ATLAS DIAG') {
    if (Test-Utf16String $relBytes $trig) {
        throw "Diag string '$trig' leaked into Release DLL!"
    }
}

$treeBundle = Join-Path $root 'assets\bundles\cs1turbo-trees-win.bundle'
$vehBundle = Join-Path $root 'assets\bundles\cs1turbo-vehicles-win.bundle'
$bldBundle = Join-Path $root 'assets\bundles\cs1turbo-buildings-win.bundle'
if ((Get-FileHash -LiteralPath $treeBundle -Algorithm SHA256).Hash -ne '960799CD4538689F5D4ADEE2F55F442BEB839D1E7172D07D0DEEB608D88E17F8') {
    throw 'Tree bundle SHA256 changed!'
}
if ((Get-FileHash -LiteralPath $vehBundle -Algorithm SHA256).Hash -ne 'EA1FD6B00D2256B2ED38B3C71A06659147060DE703206F7E345514DDCA6CD438') {
    throw 'Vehicle bundle SHA256 changed!'
}
if (-not (Test-Path -LiteralPath $bldBundle)) {
    throw "Missing building shader bundle: $bldBundle"
}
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
$bliSrc = [IO.File]::ReadAllText((Join-Path $root 'src\Optimizations\BuildingLodInstancer.cs'))
if ($bliSrc -notmatch 'LoadAllAssets<Shader>\(\)') { throw 'BuildingLodInstancer.cs must use bundle.LoadAllAssets<Shader>()!' }
if ($bliSrc -match 'LoadAsset<Shader>\(\s*"CS1Turbo/') { throw 'BuildingLodInstancer.cs uses declaration-name LoadAsset<Shader>!' }
Write-Output 'Release/Diag builds, exclusion, and triple embedded bundles: PASS'

# 2. Config defaults, ApplyProfile / ApplyVisualPreset resets, SafeMode, Rollback, OnGameLevelLoaded, XML, BenchRequest
Write-Host '=== 2. Config, SafeMode, FullRollback, OnGameLevelLoaded, XML & BenchRequest checks ==='
$cfgType = $relAsm.GetType('CS1Turbo.TurboConfig', $true)
$rtType = $relAsm.GetType('CS1Turbo.CS1TurboRuntime', $true)
$reqType = $relAsm.GetType('CS1Turbo.BenchRequest', $true)
$visEnum = $relAsm.GetType('CS1Turbo.Optimizations.VisualPreset', $true)

$cfg = [Activator]::CreateInstance($cfgType)
if ($cfgType.GetField('EnableBuildingLodInstancer').GetValue($cfg) -ne $false) {
    throw 'EnableBuildingLodInstancer must default to false!'
}

$ops = @{}
[Reflection.Emit.OpCodes].GetFields() | ForEach-Object {
    $op = $_.GetValue($null); $code = [int]$op.Value; if ($code -lt 0) { $code += 65536 }; $ops[$code] = $op
}

$apMethod = $cfgType.GetMethod('ApplyProfile')
$apBytes = $apMethod.GetMethodBody().GetILAsByteArray()
$bliStores = @()
$prevOp = $null
for ($i = 0; $i -lt $apBytes.Length;) {
    $key = [int]$apBytes[$i]; $i++
    if ($key -eq 254) { $key = 65024 + [int]$apBytes[$i]; $i++ }
    $op = $ops[$key]
    if (!$op) { throw "Invalid IL opcode at $i in ApplyProfile" }
    if ($op.Name -eq 'stfld') {
        $member = $apMethod.Module.ResolveMember([BitConverter]::ToInt32($apBytes, $i))
        if ($member.Name -eq 'EnableBuildingLodInstancer') { $bliStores += $prevOp }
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
if ($bliStores.Count -ne 1 -or $bliStores[0] -ne 'ldc.i4.0') {
    throw "Expected ApplyProfile to store EnableBuildingLodInstancer=false once at top, got: $($bliStores -join ', ')"
}
foreach ($v in [Enum]::GetValues($visEnum)) {
    $c = [Activator]::CreateInstance($cfgType)
    $cfgType.GetField('EnableBuildingLodInstancer').SetValue($c, $true)
    $cfgType.GetMethod('ApplyVisualPreset').Invoke($c, @($v)) | Out-Null
    if ($cfgType.GetField('EnableBuildingLodInstancer').GetValue($c) -ne $false) {
        throw "ApplyVisualPreset($v) did not reset EnableBuildingLodInstancer to false!"
    }
}

$cfgSafe = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('EnableBuildingLodInstancer').SetValue($cfgSafe, $true)
$cfgType.GetField('SafeMode').SetValue($cfgSafe, $true)
$rtType.GetMethod('EnforceSafetyPolicy', [Reflection.BindingFlags]'Public,NonPublic,Static').Invoke($null, @($cfgSafe)) | Out-Null
if ($cfgType.GetField('EnableBuildingLodInstancer').GetValue($cfgSafe) -ne $false) {
    throw 'SafeMode did not disable EnableBuildingLodInstancer!'
}
$smField = $rtType.GetField('_safeModeActive', [Reflection.BindingFlags]'NonPublic,Static')
if ($null -ne $smField) { $smField.SetValue($null, $false) }

$cfgExp = [Activator]::CreateInstance($cfgType)
$cfgType.GetField('EnableBuildingLodInstancer').SetValue($cfgExp, $true)
$changed = [bool]$rtType.GetMethod('DisableExperimentalOptimizations', [Reflection.BindingFlags]'NonPublic,Static').Invoke($null, @($cfgExp))
if (-not $changed -or $cfgType.GetField('EnableBuildingLodInstancer').GetValue($cfgExp) -ne $false) {
    throw 'DisableExperimentalOptimizations did not disable EnableBuildingLodInstancer!'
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
foreach ($rc in 'BuildingLodInstancer.UpdateConfig', 'BuildingLodInstancer.ReleaseAllBuffers') {
    if ($rbCalls -notcontains $rc) { throw "FullRollbackToVanilla missing: $rc" }
}
$loadCalls = @(Get-CalledMethodsWithDelegates ($rtType.GetMethod('OnGameLevelLoaded', [Reflection.BindingFlags]'Public,Static')))
if ($loadCalls -notcontains 'BuildingLodInstancer.ReleaseAllBuffers') {
    throw 'OnGameLevelLoaded missing: BuildingLodInstancer.ReleaseAllBuffers'
}

$ser = [System.Xml.Serialization.XmlSerializer]::new($cfgType)
foreach ($val in $true, $false) {
    $src = [Activator]::CreateInstance($cfgType)
    $cfgType.GetField('EnableBuildingLodInstancer').SetValue($src, $val)
    $sw = [System.IO.StringWriter]::new()
    $ser.Serialize($sw, $src)
    $rt = $ser.Deserialize([System.IO.StringReader]::new($sw.ToString()))
    if ($cfgType.GetField('EnableBuildingLodInstancer').GetValue($rt) -ne $val) {
        throw "XML round-trip mismatch for EnableBuildingLodInstancer=$val"
    }
}
$rtLegacy = $ser.Deserialize([System.IO.StringReader]::new('<TurboConfig><Enabled>true</Enabled></TurboConfig>'))
if ($cfgType.GetField('EnableBuildingLodInstancer').GetValue($rtLegacy) -ne $false) {
    throw 'Legacy XML default incorrect for EnableBuildingLodInstancer!'
}

$req = [Activator]::CreateInstance($reqType)
$reqCfg = [Activator]::CreateInstance($cfgType)
$applyOv = $reqType.GetMethod('ApplyPhaseAOverrides')
$reqField = $reqType.GetField('BuildingLodInstancer')
$reqField.SetValue($req, 1); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableBuildingLodInstancer').GetValue($reqCfg) -ne $true) { throw 'buildingLodInstancer=1 failed' }
$reqField.SetValue($req, 0); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableBuildingLodInstancer').GetValue($reqCfg) -ne $false) { throw 'buildingLodInstancer=0 failed' }
$reqField.SetValue($req, -1); $cfgType.GetField('EnableBuildingLodInstancer').SetValue($reqCfg, $true); $applyOv.Invoke($req, @($reqCfg)) | Out-Null
if ($cfgType.GetField('EnableBuildingLodInstancer').GetValue($reqCfg) -ne $true) { throw 'buildingLodInstancer=-1 failed' }
Write-Output 'Config/SafeMode/FullRollback/OnGameLevelLoaded/XML/BenchRequest checks: PASS'

# 3. IL zero-allocation audit on ALL BuildingLodInstancer hot methods
Write-Host '=== 3. BuildingLodInstancer hot-method IL zero-alloc check ==='
$bliType = $relAsm.GetType('CS1Turbo.Optimizations.BuildingLodInstancer', $true)
$hotNames = @(
    'BeginFrameStaging', 'EndRenderingPrefix', 'EndRenderingFinalizer',
    'UpdateNightFactorGlobal', 'ReplayUnflushedToVanilla', 'RenderLodPrefix',
    'IsInfoModeNone', 'TryStageBatch', 'FindSlotFast', 'FlushLod', 'DrainRetiredBuffers'
)
$allocs = @()
$bf = [Reflection.BindingFlags]'Public,NonPublic,Static'
foreach ($hn in $hotNames) {
    $mi = $bliType.GetMethod($hn, $bf)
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
Write-Host '=== 4. BuildingLodInstancer offline unit tests ==='
$bliType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$camA = [Activator]::CreateInstance([RenderManager+CameraInfo])
$camB = [Activator]::CreateInstance([RenderManager+CameraInfo])
$fakeInfo = [System.Runtime.Serialization.FormatterServices]::GetUninitializedObject([BuildingInfoBase])
$fakeInfo.m_lodLocations = New-Object 'UnityEngine.Matrix4x4[]' 8
$fakeInfo.m_lodStates = New-Object 'UnityEngine.Vector4[]' 8
$fakeInfo.m_lodObjectIndices = New-Object 'UnityEngine.Vector4[]' 8
$fakeInfo.m_lodColors = New-Object 'UnityEngine.Vector4[]' 8
$fakeInfo.m_lodMin = New-Object 'UnityEngine.Vector3' (100000, 100000, 100000)
$fakeInfo.m_lodMax = New-Object 'UnityEngine.Vector3' (-100000, -100000, -100000)

$bliType.GetMethod('RegisterTestPrefab', $bf).Invoke($null, @(0, $fakeInfo, 40)) | Out-Null
$renderLodPre = $bliType.GetMethod('RenderLodPrefix', $bf)

# Outside window test
$bliType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, 1, $false, 0, $camA)) | Out-Null
$fakeInfo.m_lodCount = 4
if ([bool]$renderLodPre.Invoke($null, @($camA, $fakeInfo)) -ne $true) { throw 'Outside window must return true (vanilla)' }

# Camera mismatch test
$bliType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, 1, $true, 0, $camA)) | Out-Null
$fakeInfo.m_lodCount = 4
if ([bool]$renderLodPre.Invoke($null, @($camB, $fakeInfo)) -ne $true) { throw 'Camera mismatch must return true (vanilla)' }

# InfoMode != None test
$bliType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, 1, $true, 2, $camA)) | Out-Null
$fakeInfo.m_lodCount = 4
if ([bool]$renderLodPre.Invoke($null, @($camA, $fakeInfo)) -ne $true) { throw 'InfoMode!=None must return true (vanilla)' }

# Constructing/collapsing batch test (state.y < 999f)
$bliType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, 1, $true, 0, $camA)) | Out-Null
$fakeInfo.m_lodCount = 4
for ($k = 0; $k -lt 4; $k++) {
    $fakeInfo.m_lodLocations[$k] = [UnityEngine.Matrix4x4]::identity
    $sy = if ($k -eq 2) { 450 } else { 1000 }
    $fakeInfo.m_lodStates[$k] = New-Object 'UnityEngine.Vector4' (0, $sy, 0, 2)
    $fakeInfo.m_lodObjectIndices[$k] = New-Object 'UnityEngine.Vector4' (0.1, 0.2, 1, 1)
    $fakeInfo.m_lodColors[$k] = New-Object 'UnityEngine.Vector4' (0.5, 0.5, 0.5, 1)
}
if ([bool]$renderLodPre.Invoke($null, @($camA, $fakeInfo)) -ne $true) { throw 'Constructing batch (state.y < 999) must fall back to vanilla!' }

# Single small batch (< VanillaBatchCap=8, slot.Count==0) must bypass to vanilla (overflow-only gate)
$bliType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, 1, $true, 0, $camA)) | Out-Null
$fakeInfo.m_lodCount = 5
if ([bool]$renderLodPre.Invoke($null, @($camA, $fakeInfo)) -ne $true) {
    throw 'Single small batch (<8) with Count==0 must bypass to vanilla (return true)!'
}
$fbArgs = [object[]]@([long]0, [long]0, [long]0, [long]0, [long]0, [long]0, [long]0, [long]0, [long]0, [long]0, 0, 0)
$bliType.GetMethod('SimulateFlushForTest', $bf).Invoke($null, [object[]]@(0, 0)) | Out-Null
$bliType.GetMethod('GetFallbackTelemetrySnapshot', $bf).Invoke($null, $fbArgs) | Out-Null
if ([long]$fbArgs[9] -ne 1) { throw "Expected below_threshold=1, got $($fbArgs[9])" }

# 8-building overflow consolidation: 4*8 + 3 = 35 -> 1 batch, 4 overflows eliminated, m_lodCount reset to 0
# (tail batch 3 MUST be intercepted because slot.Count > 0!)
$bliType.GetMethod('ConfigureForTest', $bf).Invoke($null, @($true, 1, $true, 0, $camA)) | Out-Null
foreach ($batchSz in @(8, 8, 8, 8, 3)) {
    $fakeInfo.m_lodCount = $batchSz
    for ($k = 0; $k -lt $batchSz; $k++) {
        $fakeInfo.m_lodLocations[$k] = [UnityEngine.Matrix4x4]::identity
        $fakeInfo.m_lodStates[$k] = New-Object 'UnityEngine.Vector4' (0, 1000, 0, 2)
        $fakeInfo.m_lodObjectIndices[$k] = New-Object 'UnityEngine.Vector4' (0.25, 0.5, 1, 1)
        $fakeInfo.m_lodColors[$k] = New-Object 'UnityEngine.Vector4' (0.6, 0.5, 0.4, 1)
    }
    $fakeInfo.m_lodMin = New-Object 'UnityEngine.Vector3' (-20, 0, -20)
    $fakeInfo.m_lodMax = New-Object 'UnityEngine.Vector3' (20, 15, 20)
    if ([bool]$renderLodPre.Invoke($null, @($camA, $fakeInfo)) -ne $false) {
        throw "Eligible batch size $batchSz must be intercepted (return false)"
    }
    if ($fakeInfo.m_lodCount -ne 0) { throw 'm_lodCount not reset to 0 after staging!' }
    if ($fakeInfo.m_lodMin.x -ne 100000 -or $fakeInfo.m_lodMax.x -ne -100000) { throw 'm_lodMin/m_lodMax not reset!' }
}
# Capacity overflow (35 + 8 = 43 > cap 40 on TestOnly slot) -> fallback to vanilla
$fakeInfo.m_lodCount = 8
if ([bool]$renderLodPre.Invoke($null, @($camA, $fakeInfo)) -ne $true) {
    throw 'Over-capacity batch must fall back to vanilla (return true)'
}

$flushArgs = [object[]]@(0, 0)
$bliType.GetMethod('SimulateFlushForTest', $bf).Invoke($null, $flushArgs) | Out-Null
if ([int]$flushArgs[0] -ne 1 -or [int]$flushArgs[1] -ne 35) {
    throw "Expected 1 consolidated batch / 35 instances, got batches=$($flushArgs[0]) insts=$($flushArgs[1])"
}
$snapArgs = [object[]]@($false, $false, '', $false, 0, '', 0, 0, [long]0, [long]0, [long]0, [long]0, $false)
$bliType.GetMethod('GetExtendedStatsSnapshot', $bf).Invoke($null, $snapArgs) | Out-Null
if ([long]$snapArgs[9] -ne 4) { throw "Expected 4 overflows eliminated, got $($snapArgs[9])" }

# 3-error circuit breaker
$bliType.GetMethod('ResetTestState', $bf).Invoke($null, @()) | Out-Null
$simErr = $bliType.GetMethod('SimulateErrorForTest', $bf)
$tripped = $false
for ($e = 1; $e -le 3; $e++) {
    $tripped = [bool]$simErr.Invoke($null, @([Exception]::new("err $e")))
}
if (-not $tripped) { throw '3-error circuit breaker did not trip!' }

# Idempotent ReleaseAllBuffers
$relBuf = $bliType.GetMethod('ReleaseAllBuffers', $bf)
$relBuf.Invoke($null, @()) | Out-Null
$relBuf.Invoke($null, @()) | Out-Null
Write-Output 'Offline unit tests (overflows=4, 35->1 batch, constructing/InfoMode/cam/outside/cap fallbacks, 3-error breaker, idempotent release): PASS'

# 5. Script SelfTests, static protocol checks + read-only preflights
Write-Host '=== 5. Smoke & A/B script SelfTests + protocol checks + preflights ==='
$smokePath = Join-Path $root 'scripts\SmokeBuildingLodInstancer130.ps1'
$benchPath = Join-Path $root 'scripts\BenchBuildingLodInstancer130.ps1'
$forbiddenPatterns = @('SNAP_CAMERA_PATH', '[''"]PAUSE[''"]', '[''"]SPEED1[''"]', 'STOP_EXPORT', '-ProcessId', 'START.*-WaitDone')
$requiredCommon = @('-noWorkshop', '-force-d3d11', 'SET_PAUSED 1', 'SET_SPEED 1', 'SET_PAUSED 0', 'GET_SIM_STATE', 'SNAP_CAMERA ', 'STOP ', 'VLI=1', 'BLI=')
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
foreach ($reqTok in '--v1_metrics', 'telemetry_collector.ps1', '-OutFile', 'FpsNoGc', 'GcGen0Delta', 'TopSpikeMs') {
    if (-not $benchSrc.Contains($reqTok)) { throw "Required token '$reqTok' missing from $benchPath" }
}
$smokeSrc = [IO.File]::ReadAllText($smokePath)
if (-not $smokeSrc.Contains('ATLAS DIAG')) { throw "Required token 'ATLAS DIAG' missing from $smokePath" }
Write-Output 'Static trigger/PresentMon/telemetry protocol checks: PASS'

powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$smokePath" -SelfTest
if ($LASTEXITCODE -ne 0) { throw 'SmokeBuildingLodInstancer130 SelfTest failed' }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$smokePath" -PreflightOnly
if ($LASTEXITCODE -ne 0) { throw 'SmokeBuildingLodInstancer130 preflight failed' }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$benchPath" -SelfTest
if ($LASTEXITCODE -ne 0) { throw 'BenchBuildingLodInstancer130 SelfTest failed' }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$benchPath" -PreflightOnly
if ($LASTEXITCODE -ne 0) { throw 'BenchBuildingLodInstancer130 preflight failed' }

Write-Host "`nALL Step 3.4 BuildingLodInstancer offline checks PASSED." -ForegroundColor Green
