# Offline checks for CS1 Turbo v1.3 Step 3.2b (NetLaneCache + NetNameOverlayCull + BenchNetOpt130).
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
foreach ($tok in 'net_lane_cache', 'net_name_cull') {
    if (Test-Utf16String $relBytes $tok) { throw "$tok leaked into Release DLL!" }
}
Write-Output 'Release exclusion: PASS (RenderDiagProfiler, net_lane_cache, net_name_cull absent)'

# 2. Config default OFF across ALL presets, SafeMode, Rollback & XML round-trip
Write-Host '=== 2. Config defaults, SafeMode & XML checks ==='
$cfgType = $relAsm.GetType('CS1Turbo.TurboConfig', $true)
$cfg = [Activator]::CreateInstance($cfgType)
if ($cfg.EnableNetLaneCache -ne $false -or $cfg.EnableNetNameOverlayCull -ne $false) {
    throw 'Default EnableNetLaneCache/EnableNetNameOverlayCull must be false!'
}
$cfgSrc = [IO.File]::ReadAllText((Join-Path $root 'src\Config.cs'))
foreach ($flag in 'EnableNetLaneCache', 'EnableNetNameOverlayCull') {
    if ($cfgSrc -notmatch "public void ApplyVisualPreset[\s\S]{0,220}$flag = false;") {
        throw "ApplyVisualPreset must reset $flag = false!"
    }
    if ($cfgSrc -notmatch "public void ApplyProfile[\s\S]{0,320}$flag = false;") {
        throw "ApplyProfile must reset $flag = false!"
    }
    if ($cfgSrc -match "$flag\s*=\s*true") {
        throw "Config.cs must NEVER auto-enable $flag!"
    }
}
$rtType = $relAsm.GetType('CS1Turbo.CS1TurboRuntime', $true)
$disMethod = $rtType.GetMethod('DisableExperimentalOptimizations', [Reflection.BindingFlags]'NonPublic,Static')
$cfg.EnableNetLaneCache = $true; $cfg.EnableNetNameOverlayCull = $true
$changed = [bool]$disMethod.Invoke($null, @($cfg))
if (-not $changed -or $cfg.EnableNetLaneCache -ne $false -or $cfg.EnableNetNameOverlayCull -ne $false) {
    throw 'DisableExperimentalOptimizations must clear NLC & NNO!'
}
$ser = New-Object Xml.Serialization.XmlSerializer $cfgType
$sw = New-Object IO.StringWriter
$cfg.EnableNetLaneCache = $true; $cfg.EnableNetNameOverlayCull = $true
$ser.Serialize($sw, $cfg)
$rt = $ser.Deserialize((New-Object IO.StringReader $sw.ToString()))
if ($rt.EnableNetLaneCache -ne $true -or $rt.EnableNetNameOverlayCull -ne $true) {
    throw 'XML round-trip failed for NLC/NNO'
}
Write-Output 'Config/Presets/SafeMode/XML checks: PASS (default OFF across all presets)'

# 3. IL zero-alloc check on NetLaneCache & NetNameOverlayCull hot methods
Write-Host '=== 3. NetLaneCache & NetNameOverlayCull IL zero-alloc check ==='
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
            if ($op.Name -eq 'newobj' -and $member.DeclaringType -and $member.DeclaringType.IsValueType) {
                # Value-type constructor (e.g., ColossalFramework.Math.Randomizer struct) uses stack only (0 heap alloc).
            } else {
                "$($fn.Name) $($op.Name) $($member.DeclaringType).$($member.Name)"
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
$flags = [Reflection.BindingFlags]'Public,NonPublic,Static'
$nlcType = $relAsm.GetType('CS1Turbo.Optimizations.NetLaneCache', $true)
$nnoType = $relAsm.GetType('CS1Turbo.Optimizations.NetNameOverlayCull', $true)
$nlcHot = @('Pre_RenderInstance', 'RenderCachedSlot', 'MaskedFlagsEqual', 'MatchesFingerprint', 'BuildEntries',
            'IsDirectionReversed', 'ComputeRepeatCount', 'ComputeSegmentOffset', 'WrapPi',
            'SelectColor', 'RecordError', 'InvalidateLane', 'InvalidateSegmentLanes')
$nnoHot = @('Pre_RenderName', 'ShouldCullDistance', 'ShouldCullViewport', 'RecordError')
$allocs = @()
foreach ($n in $nlcHot) {
    $m = $nlcType.GetMethod($n, $flags)
    if ($null -eq $m) { throw "Missing NetLaneCache method: $n" }
    $allocs += @(Get-Allocs $m)
}
foreach ($n in $nnoHot) {
    $m = $nnoType.GetMethod($n, $flags)
    if ($null -eq $m) { throw "Missing NetNameOverlayCull method: $n" }
    $allocs += @(Get-Allocs $m)
}
if ($allocs.Count -ne 0) { throw "Allocations found in Step 3.2b hot methods: $($allocs -join '; ')" }
Write-Output "Step 3.2b hot-method IL check: PASS ($($nlcHot.Count + $nnoHot.Count) methods, 0 newobj/newarr/box)"

# 4. Unit tests for NetLaneCache & NetNameOverlayCull
Write-Host '=== 4. Step 3.2b unit tests ==='
$dirFn = $nlcType.GetMethod('IsDirectionReversed', $flags)
if ([bool]$dirFn.Invoke($null, @([NetInfo+Direction]::Forward))) { throw 'Forward must not be reversed' }
if (-not [bool]$dirFn.Invoke($null, @([NetInfo+Direction]::Backward))) { throw 'Backward must be reversed' }
if (-not [bool]$dirFn.Invoke($null, @([NetInfo+Direction]::AvoidForward))) { throw 'AvoidForward (11) must be reversed' }

$repFn = $nlcType.GetMethod('ComputeRepeatCount', $flags)
if ([int]$repFn.Invoke($null, @([float]100.0, [float]0.0)) -ne 2) { throw 'Repeat=0 must give 2' }
if ([int]$repFn.Invoke($null, @([float]100.0, [float]20.0)) -ne 10) { throw '100/20 repeat must give 10' }

$offFn = $nlcType.GetMethod('ComputeSegmentOffset', $flags)
if ([math]::Abs(([float]$offFn.Invoke($null, @([float]1.0, [float]10.0, [float]10.0, $false))) - 0.5) -gt 0.0001) { throw 'Offset clamp +0.5 failed' }
if ([math]::Abs(([float]$offFn.Invoke($null, @([float]0.4, [float]0.0, [float]10.0, $true))) - (-0.2)) -gt 0.0001) { throw 'Offset flip failed' }

$wrapFn = $nlcType.GetMethod('WrapPi', $flags)
if ([math]::Abs(([float]$wrapFn.Invoke($null, @([float]4.0))) - (4.0 - 6.28318548)) -gt 0.001) { throw 'WrapPi + failed' }
if ([math]::Abs(([float]$wrapFn.Invoke($null, @([float]-4.0))) - (-4.0 + 6.28318548)) -gt 0.001) { throw 'WrapPi - failed' }

$selFn = $nlcType.GetMethod('SelectColor', $flags)
$cDef = [UnityEngine.Color]::red; $cS = [UnityEngine.Color]::green; $cE = [UnityEngine.Color]::blue
if ($selFn.Invoke($null, @([byte]0, $cDef, $cS, $cE)) -ne $cDef) { throw 'ColorMode=0 mismatch' }
if ($selFn.Invoke($null, @([byte]1, $cDef, $cS, $cE)) -ne $cS)   { throw 'ColorMode=1 mismatch' }
if ($selFn.Invoke($null, @([byte]2, $cDef, $cS, $cE)) -ne $cE)   { throw 'ColorMode=2 mismatch' }

$maskFn = $nlcType.GetMethod('MaskedFlagsEqual', $flags)
if (-not [bool]$maskFn.Invoke($null, @([int]0x03, [int]0x01, [int]0x05, [long]0x10, [long]0x10, [long]0x10, [long]0x20, [long]0x00, [long]0x04))) {
    throw 'Unwatched dynamic lane/node flag bits must still match'
}
if ([bool]$maskFn.Invoke($null, @([int]0x03, [int]0x01, [int]0x01, [long]0x10, [long]0x10, [long]0x00, [long]0x20, [long]0x00, [long]0x00))) {
    throw 'Watched start node flag toggle must mismatch'
}
if ([bool]$maskFn.Invoke($null, @([int]0x03, [int]0x01, [int]0x01, [long]0x10, [long]0x10, [long]0x10, [long]0x20, [long]0x00, [long]0x20))) {
    throw 'Watched end node flag toggle must mismatch'
}
if ([bool]$maskFn.Invoke($null, @([int]0x03, [int]0x01, [int]0x03, [long]0x10, [long]0x10, [long]0x10, [long]0x20, [long]0x00, [long]0x00))) {
    throw 'Watched lane flag toggle must mismatch'
}

$nlcType.GetMethod('ResetPatchState', $flags).Invoke($null, @()) | Out-Null
$errNlc = $nlcType.GetMethod('RecordError', $flags)
$errNlc.Invoke($null, @()) | Out-Null; $errNlc.Invoke($null, @()) | Out-Null
if ($nlcType.GetProperty('IsTripped').GetValue($null, $null)) { throw 'NLC tripped early' }
$errNlc.Invoke($null, @()) | Out-Null
if (-not $nlcType.GetProperty('IsTripped').GetValue($null, $null)) { throw 'NLC did not trip on 3rd error' }
$nlcType.GetMethod('ResetPatchState', $flags).Invoke($null, @()) | Out-Null

$distFn = $nnoType.GetMethod('ShouldCullDistance', $flags)
if ([bool]$distFn.Invoke($null, @([float]750.0, [float]0, [float]0, [float]0, [float]0, [float]0))) { throw '750m must NOT be culled' }
if (-not [bool]$distFn.Invoke($null, @([float]751.0, [float]0, [float]0, [float]0, [float]0, [float]0))) { throw '751m MUST be culled' }

$vpFn = $nnoType.GetMethod('ShouldCullViewport', $flags)
if ([bool]$vpFn.Invoke($null, @([float]0.5, [float]0.5, [float]10.0))) { throw 'Center viewport must be kept' }
if (-not [bool]$vpFn.Invoke($null, @([float]0.5, [float]0.5, [float]-1.0))) { throw 'Behind camera must be culled' }
if (-not [bool]$vpFn.Invoke($null, @([float]1.25, [float]0.5, [float]10.0))) { throw 'Off right viewport must be culled' }
if ([bool]$vpFn.Invoke($null, @([float]-0.15, [float]0.5, [float]10.0))) { throw 'Margin -0.15 must be kept' }

$nnoType.GetMethod('ResetPatchState', $flags).Invoke($null, @()) | Out-Null
$errNno = $nnoType.GetMethod('RecordError', $flags)
$errNno.Invoke($null, @()) | Out-Null; $errNno.Invoke($null, @()) | Out-Null
if ($nnoType.GetProperty('IsTripped').GetValue($null, $null)) { throw 'NNO tripped early' }
$errNno.Invoke($null, @()) | Out-Null
if (-not $nnoType.GetProperty('IsTripped').GetValue($null, $null)) { throw 'NNO did not trip on 3rd error' }
$nnoType.GetMethod('ResetPatchState', $flags).Invoke($null, @()) | Out-Null
Write-Output 'Step 3.2b unit tests: PASS'

# 5. Assembly-CSharp exact signature check for all 7 target methods
Write-Host '=== 5. Assembly-CSharp Step 3.2b target signature check ==='
$csAsm = [Reflection.Assembly]::LoadFrom("$managed\Assembly-CSharp.dll")
$bind = [Reflection.BindingFlags]'Instance,Static,Public,NonPublic,DeclaredOnly'
$targets = @(
    @{ T='NetLane';    M='RenderInstance';               P=@([RenderManager+CameraInfo], [uint16], [uint32], [NetInfo+Lane], [NetNode+FlagsLong], [NetNode+FlagsLong], [UnityEngine.Color], [UnityEngine.Color], [float], [float], [bool], [int], [UnityEngine.Vector4], [UnityEngine.Vector4], [RenderManager+Instance].MakeByRefType(), [int].MakeByRefType()) },
    @{ T='NetManager'; M='UpdateSegmentRenderer';        P=@([uint16], [bool]) },
    @{ T='NetManager'; M='ReleaseSegmentImplementation'; P=@([uint16], [NetSegment].MakeByRefType(), [bool]) },
    @{ T='NetManager'; M='ReleaseLaneImplementation';    P=@([uint32], [NetLane].MakeByRefType()) },
    @{ T='NetManager'; M='UpdateNodeRenderer';           P=@([uint16], [bool]) },
    @{ T='NetManager'; M='TerrainUpdated';               P=@([TerrainArea], [TerrainArea], [TerrainArea]) },
    @{ T='NetManager'; M='RenderName';                   P=@([RenderManager+CameraInfo], [RenderManager+Instance].MakeByRefType()) }
)
foreach ($spec in $targets) {
    $t = $csAsm.GetType($spec.T, $true)
    if ($null -eq $t.GetMethod($spec.M, $bind, $null, [Type[]]$spec.P, $null)) {
        throw "Target not found: $($spec.T).$($spec.M)"
    }
}
Write-Output 'Assembly-CSharp signature check: PASS (7/7 exact signatures)'

# 6. -RenderDiag build & NLC/NNO token check
Write-Host '=== 6. -RenderDiag build & NLC/NNO tokens ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -RenderDiag
if ($LASTEXITCODE -ne 0) { throw "RenderDiag build failed ($LASTEXITCODE)" }
$diagBytes = [IO.File]::ReadAllBytes((Join-Path $root 'build\v13-diag\RENDER_DIAG\CS1Turbo.dll'))
foreach ($tok in 'net_lane_cache', 'net_name_cull', 'NLC=', 'NNO=', 'NLC_PATCHED=', 'NNO_PATCHED=') {
    if (-not (Test-Utf16String $diagBytes $tok)) { throw "Missing $tok in -RenderDiag DLL!" }
}
Write-Output 'RenderDiag NLC/NNO telemetry & triggers: PASS'

# 7. Parser, -SelfTest & read-only preflight for BenchNetOpt130.ps1
Write-Host '=== 7. BenchNetOpt130 parser, self-test & preflight ==='
$tokens = $null; $errs = $null
$null = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'scripts\BenchNetOpt130.ps1'), [ref]$tokens, [ref]$errs)
if ($errs.Count -ne 0) {
    throw ("Parse errors in BenchNetOpt130.ps1: " + (($errs | ForEach-Object { "L$($_.Extent.StartLineNumber): $($_.Message)" }) -join '; '))
}
$outSelf = (& powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\BenchNetOpt130.ps1" -SelfTest 2>&1 | Out-String)
if ($LASTEXITCODE -ne 0 -or $outSelf -notmatch 'BenchNetOpt130 synthetic self-test: PASS') {
    throw "BenchNetOpt130 -SelfTest failed: $outSelf"
}
Write-Output 'BenchNetOpt130 -SelfTest: PASS'
$hostBusy = $null -ne (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue)
if (-not $hostBusy) {
    $outPre = (& powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\BenchNetOpt130.ps1" 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0 -or $outPre -notmatch 'Preflight OK \[NetOptAB\]') {
        throw "BenchNetOpt130 preflight failed: $outPre"
    }
    Write-Output 'BenchNetOpt130 read-only preflight: PASS'
} else {
    Write-Output 'BenchNetOpt130 preflight: SKIP (host running Cities/LosslessScaling)'
}

Write-Host '=== V13Step32bChecks: ALL PASS ===' -ForegroundColor Green
