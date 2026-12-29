# Offline verification for v1.2.3-clean Release Candidate (no game launch, no live deploy).
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dllPath = Join-Path $root 'build\clean-123\off\CS1Turbo.dll'
if (-not (Test-Path -LiteralPath $dllPath)) { throw "Missing RC build: $dllPath" }

$managed = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities_Data\Managed'
foreach ($name in 'UnityEngine','ColossalManaged','ICities','Assembly-CSharp') {
    [void][Reflection.Assembly]::LoadFrom("$managed\$name.dll")
}

$rc = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($dllPath))
$ver = $rc.GetName().Version.ToString()
if ($ver -ne '1.2.3.0') { throw "Expected version 1.2.3.0, got $ver" }
Write-Output "Version: PASS ($ver)"

# 1. Zero direct allocations in all 6 verified hot methods
$ops = @{}
[Reflection.Emit.OpCodes].GetFields() | ForEach-Object {
    $op = $_.GetValue($null); $code = [int]$op.Value; if ($code -lt 0) { $code += 65536 }; $ops[$code] = $op
}
function Get-Allocs([string]$typeName, [string]$methodName) {
    $t = $rc.GetType("CS1Turbo.$typeName", $true)
    $fns = @($t.GetMethods(62) | Where-Object { $_.Name -eq $methodName })
    if ($fns.Count -eq 0) { throw "Method not found: $typeName.$methodName" }
    foreach ($fn in $fns) {
        $bytes = $fn.GetMethodBody().GetILAsByteArray()
        for ($i = 0; $i -lt $bytes.Length;) {
            $key = [int]$bytes[$i]; $i++
            if ($key -eq 254) { $key = 65024 + [int]$bytes[$i]; $i++ }
            $op = $ops[$key]
            if (!$op) { throw "Invalid IL opcode at $i in $typeName.$methodName" }
            if ($op.Name -in 'newobj','newarr','box') {
                $member = $fn.Module.ResolveMember([BitConverter]::ToInt32($bytes, $i))
                "$typeName.$methodName $($op.Name) $($member.DeclaringType).$($member.Name)"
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
}
$foundAllocs = @(
    Get-Allocs 'Optimizations.GpuOptimizer' 'UpdatePerFrame'
    Get-Allocs 'Optimizations.GpuOptimizer' 'ApplyFrameShadows'
    Get-Allocs 'Optimizations.VisualEnhancer' 'UpdatePeriodic'
    Get-Allocs 'Optimizations.VisualEnhancer' 'RefreshLighting'
    Get-Allocs 'Profiler' 'OnFrameUpdate'
    Get-Allocs 'Profiler' 'ComputeInto'
)
if ($foundAllocs.Count -ne 0) { throw "Unexpected allocations in RC hot methods: $($foundAllocs -join '; ')" }
Write-Output 'Hot-method IL check: PASS (0 newobj/newarr/box across all 6 integrated methods).'

# 2. Percentile parity: ComputeInto vs ComputePercentiles across 45 cases
$profType = $rc.GetType('CS1Turbo.Profiler', $true)
$buffered = $profType.GetMethod('ComputeInto', 62)
$export = $profType.GetMethod('ComputePercentiles', 62)
$rng = [Random]::new(123)
$scratch = [single[]]::new(2048)
$cases = 0
foreach ($n in (0,1,2,99,100,101,999,1000,1001,2047,2048,4000) + (1..33 | ForEach-Object { $rng.Next(1, 2049) })) {
    $source = [single[]]::new($n)
    for ($i = 0; $i -lt $n; $i++) { $source[$i] = [single]($rng.Next(1, 5000) / 11.0) }
    $orig = $source.Clone()
    $a = [object[]]@($source, $n, $null, $null, $null, $null, $null)
    $export.Invoke($null, $a)
    if ($n -le 2048) {
        $b = [object[]]@($source, $n, $scratch, $null, $null, $null, $null, $null)
        $buffered.Invoke($null, $b)
        for ($j = 2; $j -lt 7; $j++) {
            if ($a[$j] -ne $b[$j + 1]) { throw "Parity mismatch n=$n idx=$j" }
        }
    }
    for ($i = 0; $i -lt $n; $i++) { if ($source[$i] -ne $orig[$i]) { throw "Input mutated n=$n" } }
    $cases++
}
Write-Output "Percentile parity: PASS ($cases cases, input immutable)."

# 3. GUI isolation & Win32 WorkingSet fast path
$flags = [Reflection.BindingFlags]'Public,NonPublic,Instance'
$mainBhv = $rc.GetType('CS1Turbo.CS1TurboBehaviour', $true)
$guiBhv = $rc.GetType('CS1Turbo.CS1TurboGuiBehaviour', $true)
if ($null -ne $mainBhv.GetMethod('OnGUI', $flags)) { throw 'CS1TurboBehaviour must not define OnGUI.' }
if ($null -eq $guiBhv.GetMethod('OnGUI', $flags)) { throw 'CS1TurboGuiBehaviour missing OnGUI.' }
$prof = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($profType)
$ws = [single]$profType.GetMethod('ReadWorkingSetMB', $flags).Invoke($prof, @())
if ($ws -le 0 -or $null -ne $profType.GetField('_selfProc', $flags).GetValue($prof)) { throw "Win32 WorkingSet check failed: ws=$ws" }
Write-Output "GUI isolation & Win32 WorkingSet: PASS ($([math]::Round($ws,1)) MB, _selfProc=null)."

# 4. Diagnostics strictly excluded from standard RC build
if ($null -ne $profType.GetMethod('FlushSpikeDiagnostics', $flags)) { throw 'SpikeDiag leaked into standard RC build.' }
if ($null -ne $rc.GetType('CS1Turbo.AllocProfiler', $false)) { throw 'AllocProfiler leaked into standard RC build.' }
Write-Output 'Diagnostic exclusion: PASS (SpikeDiag and AllocProfiler absent).'

# 5. Experimental Phase A flags default to false
$cfgType = $rc.GetType('CS1Turbo.TurboConfig', $true)
$cfg = [Activator]::CreateInstance($cfgType)
foreach ($prop in 'EnableUiGcReduction','EnableFastFrustumCull','EnableTreeAtlasThrottle') {
    $val = $cfgType.GetField($prop).GetValue($cfg)
    if ($val -ne $false) { throw "$prop defaulted to $val instead of false." }
}
Write-Output 'Phase A defaults: PASS (all false).'
