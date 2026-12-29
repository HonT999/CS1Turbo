# Offline checks for CS1 Turbo v1.3 Step 3.2a (NetManager sub-zones + VRAM/PCIe residency + OS thread attribution + LOD census).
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

# 1. Isolated Release build & complete exclusion of Step 3.2a RenderDiag tokens
Write-Host '=== 1. Isolated Release build & RenderDiag exclusion ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -NoDeploy -Isolated
if ($LASTEXITCODE -ne 0) { throw "Release build failed ($LASTEXITCODE)" }
$relPath = Join-Path $root 'build\clean-123\off\CS1Turbo.dll'
$relBytes = [IO.File]::ReadAllBytes($relPath)
$relAsm = [Reflection.Assembly]::Load($relBytes)
if ($null -ne $relAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $false)) {
    throw 'RenderDiagProfiler leaked into Release DLL!'
}
foreach ($tok in 'net_manager_detail', 'buildings_lod', 'vehicles_lod') {
    if (Test-Utf16String $relBytes $tok) { throw "$tok leaked into Release DLL!" }
}
Write-Output 'Release exclusion: PASS (RenderDiagProfiler & Step 3.2a tokens absent)'

# 2. -RenderDiag build & presence of Step 3.2a telemetry tokens
Write-Host '=== 2. -RenderDiag build & Step 3.2a token check ==='
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\build.ps1" -RenderDiag
if ($LASTEXITCODE -ne 0) { throw "RenderDiag build failed ($LASTEXITCODE)" }
$diagPath = Join-Path $root 'build\v13-diag\RENDER_DIAG\CS1Turbo.dll'
$diagBytes = [IO.File]::ReadAllBytes($diagPath)
$diagAsm = [Reflection.Assembly]::Load($diagBytes)
foreach ($tok in 'net_manager_detail', 'buildings_lod', 'vehicles_lod', 'start_module', 'NetLane.RenderInstance', 'NetManager.RenderName') {
    if (-not (Test-Utf16String $diagBytes $tok)) { throw "Missing $tok in -RenderDiag DLL!" }
}
Write-Output 'RenderDiag Step 3.2a tokens: PASS'

# 3. IL zero-alloc check on ALL 14 new NetManager hot methods
Write-Host '=== 3. New NetManager hot-method IL zero-alloc check ==='
$rdType = $diagAsm.GetType('CS1Turbo.Diagnostics.RenderDiagProfiler', $true)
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
$newHot = @(
    'Pre_NetSeg', 'Fin_NetSeg',
    'Pre_NetNode', 'Fin_NetNode',
    'Pre_NetLane', 'Fin_NetLane',
    'Pre_NetSegLod', 'Fin_NetSegLod',
    'Pre_NetNodeLod', 'Fin_NetNodeLod',
    'Pre_NetOverlay', 'Fin_NetOverlay',
    'Pre_NetRenderName', 'Fin_NetRenderName'
)
$allocs = @()
foreach ($n in $newHot) {
    $m = $rdType.GetMethod($n, $flags)
    if ($null -eq $m) { throw "Missing RenderDiagProfiler method: $n" }
    $allocs += @(Get-Allocs $m)
}
if ($allocs.Count -ne 0) { throw "Allocations found in new NetManager hot methods: $($allocs -join '; ')" }
Write-Output "New NetManager hot-method IL check: PASS ($($newHot.Count) methods, 0 newobj/newarr/box)"

# 4. Assembly-CSharp exact signature check for all 7 new NetManager hooks
Write-Host '=== 4. Assembly-CSharp NetManager hook signature check ==='
$csAsm = [Reflection.Assembly]::LoadFrom("$managed\Assembly-CSharp.dll")
$bind = [Reflection.BindingFlags]'Instance,Static,Public,NonPublic,DeclaredOnly'
$targets = @(
    @{ T = 'NetSegment'; M = 'RenderInstance'; P = @([RenderManager+CameraInfo], [uint16], [int], [NetInfo], [RenderManager+Instance].MakeByRefType()) },
    @{ T = 'NetNode';    M = 'RenderInstance'; P = @([RenderManager+CameraInfo], [uint16], [NetInfo], [int], [NetNode+FlagsLong], [uint32].MakeByRefType(), [RenderManager+Instance].MakeByRefType()) },
    @{ T = 'NetLane';    M = 'RenderInstance'; P = @([RenderManager+CameraInfo], [uint16], [uint32], [NetInfo+Lane], [NetNode+FlagsLong], [NetNode+FlagsLong], [UnityEngine.Color], [UnityEngine.Color], [float], [float], [bool], [int], [UnityEngine.Vector4], [UnityEngine.Vector4], [RenderManager+Instance].MakeByRefType(), [int].MakeByRefType()) },
    @{ T = 'NetSegment'; M = 'RenderLod';      P = @([RenderManager+CameraInfo], [NetInfo+LodValue]) },
    @{ T = 'NetNode';    M = 'RenderLod';      P = @([RenderManager+CameraInfo], [NetInfo+LodValue]) },
    @{ T = 'NetManager'; M = 'EndOverlayImpl'; P = @([RenderManager+CameraInfo]) },
    @{ T = 'NetManager'; M = 'RenderName';     P = @([RenderManager+CameraInfo], [RenderManager+Instance].MakeByRefType()) }
)
foreach ($spec in $targets) {
    $t = $csAsm.GetType($spec.T, $true)
    $m = $t.GetMethod($spec.M, $bind, $null, [Type[]]$spec.P, $null)
    if ($null -eq $m) { throw "Target method not found: $($spec.T).$($spec.M)" }
}
Write-Output 'Assembly-CSharp NetManager signature check: PASS (7/7 exact signatures)'

# 5. Functional Win32 OS thread attribution test
Write-Host '=== 5. Win32 OS thread start_module attribution test ==='
$attrFn = $rdType.GetMethod('CaptureOsThreadAttributionForTest', $flags)
$aArgs = [object[]]@('', [int]0, [int]0)
$attrOk = [bool]$attrFn.Invoke($null, $aArgs)
if (-not $attrOk -or [int]$aArgs[1] -le 0 -or [string]::IsNullOrEmpty($aArgs[0]) -or $aArgs[0] -eq 'unknown') {
    throw "OS thread attribution failed: ok=$attrOk mainMod='$($aArgs[0])' resolved=$($aArgs[1])/$($aArgs[2])"
}
Write-Output "Win32 thread attribution: PASS (main=$($aArgs[0]), resolved=$($aArgs[1])/$($aArgs[2]))"

# 6. Nested timing stack test for new NetManager sub-zones
Write-Host '=== 6. Nested NetManager sub-zone stack test ==='
$resetFn = $rdType.GetMethod('ResetCaptureStateForTest', $flags)
$enterFn = $rdType.GetMethod('EnterZone', $flags)
$exitFn  = $rdType.GetMethod('ExitZone', $flags)
$getSums = $rdType.GetMethod('GetZoneSumsForTest', $flags)
function Get-Zone([int]$id) {
    $a = [object[]]@($id, [long]0, [long]0, [long]0, [int]0, [long]0)
    $getSums.Invoke($null, $a) | Out-Null
    [pscustomobject]@{ Incl = $a[1]; Excl = $a[2]; Calls = $a[3]; Depth = $a[4]; Mismatches = $a[5] }
}
$resetFn.Invoke($null, @()) | Out-Null
# NetManager_EndRendering(10) -> NetSegment_RenderInstance(18) -> NetLane_RenderInstance(20)
$enterFn.Invoke($null, @(10)) | Out-Null; Start-Sleep -Milliseconds 6
$enterFn.Invoke($null, @(18)) | Out-Null; Start-Sleep -Milliseconds 6
$enterFn.Invoke($null, @(20)) | Out-Null; Start-Sleep -Milliseconds 10
$exitFn.Invoke($null, @(20))  | Out-Null; Start-Sleep -Milliseconds 4
$exitFn.Invoke($null, @(18))  | Out-Null
$exitFn.Invoke($null, @(10))  | Out-Null
# CameraMain_Render(17) -> NetManager_EndOverlay(23) -> NetManager_RenderName(24)
$enterFn.Invoke($null, @(17)) | Out-Null; Start-Sleep -Milliseconds 5
$enterFn.Invoke($null, @(23)) | Out-Null; Start-Sleep -Milliseconds 5
$enterFn.Invoke($null, @(24)) | Out-Null; Start-Sleep -Milliseconds 8
$exitFn.Invoke($null, @(24))  | Out-Null; Start-Sleep -Milliseconds 3
$exitFn.Invoke($null, @(23))  | Out-Null
$exitFn.Invoke($null, @(17))  | Out-Null

$z10 = Get-Zone 10; $z18 = Get-Zone 18; $z20 = Get-Zone 20
$z17 = Get-Zone 17; $z23 = Get-Zone 23; $z24 = Get-Zone 24
if ($z10.Depth -ne 0 -or $z10.Mismatches -ne 0) { throw "Stack imbalance: depth=$($z10.Depth) mismatches=$($z10.Mismatches)" }
if ($z18.Incl -le $z20.Incl -or $z18.Excl -ge $z18.Incl) { throw 'NetSegment incl/excl invalid' }
if ($z10.Incl -le $z18.Incl -or $z10.Excl -ge $z10.Incl) { throw 'NetManager incl/excl invalid' }
if ($z23.Incl -le $z24.Incl -or $z23.Excl -ge $z23.Incl) { throw 'NetManager.EndOverlay incl/excl invalid' }
if ($z17.Incl -le $z23.Incl -or $z17.Excl -ge $z17.Incl) { throw 'Camera.main incl/excl invalid' }
if ($z20.Incl -ne $z20.Excl -or $z24.Incl -ne $z24.Excl) { throw 'Leaf zones must have excl == incl' }
Write-Output 'Nested NetManager sub-zone stack test: PASS (depth=0, mismatches=0)'

# 7. PowerShell syntax parser check
Write-Host '=== 7. Script parser checks ==='
foreach ($sf in 'scripts\telemetry_collector.ps1', 'scripts\DiagNetVram130.ps1') {
    $tokens = $null; $errs = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root $sf), [ref]$tokens, [ref]$errs)
    if ($errs.Count -ne 0) {
        $msg = ($errs | ForEach-Object { "L$($_.Extent.StartLineNumber): $($_.Message)" }) -join '; '
        throw "Parse errors in ${sf}: $msg"
    }
}
Write-Output 'Script parser checks: PASS (0 errors)'

# 8. DiagNetVram130.ps1 -SelfTest & read-only preflight
Write-Host '=== 8. DiagNetVram130 self-test & preflight ==='
$outSelf = (& powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\DiagNetVram130.ps1" -SelfTest 2>&1 | Out-String)
if ($LASTEXITCODE -ne 0 -or $outSelf -notmatch 'DiagNetVram130 synthetic self-test: PASS') {
    throw "DiagNetVram130 -SelfTest failed: $outSelf"
}
Write-Output 'DiagNetVram130 -SelfTest: PASS'
$hostBusy = $null -ne (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue)
if (-not $hostBusy) {
    $outPre = (& powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$root\scripts\DiagNetVram130.ps1" 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0 -or $outPre -notmatch 'Preflight OK \[NetVramDiag130\]') {
        throw "DiagNetVram130 preflight failed: $outPre"
    }
    Write-Output 'DiagNetVram130 read-only preflight: PASS'
} else {
    Write-Output 'DiagNetVram130 preflight: SKIP (host running Cities/LosslessScaling)'
}

Write-Host '=== V13Step32aChecks: ALL PASS ===' -ForegroundColor Green
