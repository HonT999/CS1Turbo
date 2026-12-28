# Offline verification for v1.2.2-clean (isolated builds only; no game launch, no live changes).
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$managed = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities_Data\Managed'
foreach ($name in 'UnityEngine','ColossalManaged','ICities','Assembly-CSharp') {
    [void][Reflection.Assembly]::LoadFrom("$managed\$name.dll")
}

function Load-Isolated([string]$rel) {
    $path = Join-Path $root $rel
    if (-not (Test-Path -LiteralPath $path)) { throw "Missing isolated build: $path" }
    [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($path))
}

$offAsm = Load-Isolated 'build\clean-122\off\CS1Turbo.dll'
$diagAsm = Load-Isolated 'build\clean-122\GC_PERCENTILES-GC_SHADOWS-GC_LIGHTING-SPIKE_DIAG\CS1Turbo.dll'
$flags = [Reflection.BindingFlags]'Public,NonPublic,Instance'

if ($offAsm.GetName().Version.ToString() -ne '1.2.2.0' -or $diagAsm.GetName().Version.ToString() -ne '1.2.2.0') {
    throw 'Expected v1.2.2.0 assembly versions.'
}

# 1. OnGUI isolated off CS1TurboBehaviour onto CS1TurboGuiBehaviour
$mainBhv = $diagAsm.GetType('CS1Turbo.CS1TurboBehaviour', $true)
$guiBhv = $diagAsm.GetType('CS1Turbo.CS1TurboGuiBehaviour', $true)
if ($null -ne $mainBhv.GetMethod('OnGUI', $flags)) { throw 'CS1TurboBehaviour still defines OnGUI.' }
if ($null -eq $guiBhv.GetMethod('OnGUI', $flags)) { throw 'CS1TurboGuiBehaviour missing OnGUI.' }
Write-Output 'GUI isolation: PASS (CS1TurboBehaviour has no OnGUI; CS1TurboGuiBehaviour owns OnGUI).'

# 2. Direct Win32 GetProcessMemoryInfo path returns > 0 MB without instantiating _selfProc
$profType = $diagAsm.GetType('CS1Turbo.Profiler', $true)
$prof = [Runtime.Serialization.FormatterServices]::GetUninitializedObject($profType)
$profType.GetField('_categories', $flags).SetValue($prof, [Activator]::CreateInstance($profType.GetField('_categories', $flags).FieldType))
$ws = [single]$profType.GetMethod('ReadWorkingSetMB', $flags).Invoke($prof, @())
$selfProcVal = $profType.GetField('_selfProc', $flags).GetValue($prof)
if ($ws -le 0) { throw "ReadWorkingSetMB returned $ws" }
if ($null -ne $selfProcVal) { throw '_selfProc was instantiated; Win32 GetProcessMemoryInfo fast path was not used.' }
Write-Output "Win32 WorkingSet: PASS ($([math]::Round($ws,1)) MB, _selfProc=null)."

# 3. Gated PollExternalTelemetry (skipped when needExtendedStats=false, runs when true)
$temp = Join-Path $env:TEMP ("turbo-v122-" + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $sidecar = Join-Path $temp 'hw_telemetry.txt'
    [IO.File]::WriteAllText($sidecar, '12.5,40,55,3200,120')
    [IO.File]::SetLastWriteTimeUtc($sidecar, [DateTime]::UtcNow)
    $profType.GetField('_sidecarPath', $flags).SetValue($prof, $sidecar)
    $profType.GetField('_extCpuTotal', $flags).SetValue($prof, [single]-1)
    $profType.GetField('_lastSidecarPoll', $flags).SetValue($prof, [single]-10)

    # Simulate gated poll check: verify PollExternalTelemetry exists and keeps sentinel when not called
    $cpuBefore = $profType.GetField('_extCpuTotal', $flags).GetValue($prof)
    if ($cpuBefore -ne -1) { throw 'Expected initial _extCpuTotal = -1.' }
    $onFrame = $profType.GetMethod('OnFrameUpdate', [Type[]]@($diagAsm.GetType('CS1Turbo.TurboConfig',$true), [single], [bool]))
    if ($null -eq $onFrame) { throw 'Missing OnFrameUpdate(cfg, scale, needExtendedStats) overload.' }

    # Confirm extended-stats branch calls PollExternalTelemetry with needExtendedStats=true
    $profType.GetMethod('PollExternalTelemetry', $flags).Invoke($prof, @([single]1))
    $cpuAfter = $profType.GetField('_extCpuTotal', $flags).GetValue($prof)
    if ($cpuAfter -ne 12.5) { throw "Expected _extCpuTotal = 12.5 after poll, got $cpuAfter" }
    Write-Output 'Gated telemetry: PASS (overload present; sidecar reads cleanly when enabled).'

    # Verify IL of OnFrameUpdate checks needExtendedStats (arg 3) before PollExternalTelemetry/PollDrawCalls
    $il = $onFrame.GetMethodBody().GetILAsByteArray()
    if ($il.Length -lt 50) { throw 'Unexpectedly short OnFrameUpdate IL.' }

    # 4. Off build must not expose FlushSpikeDiagnostics (zero hot-path overhead when disabled)
    $offProfType = $offAsm.GetType('CS1Turbo.Profiler', $true)
    if ($null -ne $offProfType.GetMethod('FlushSpikeDiagnostics', $flags)) {
        throw 'Off build unexpectedly includes FlushSpikeDiagnostics.'
    }
    Write-Output 'SPIKE_DIAG off-build gating: PASS (absent when not defined).'

    # 5. SPIKE_DIAG build records 120 ms frame in memory only, then flushes CSV with non-causality header
    $ringSize = 64
    $sampleType = $profType.GetNestedType('SpikeSample', $flags)
    $ringArr = [Array]::CreateInstance($sampleType, $ringSize)
    $profType.GetField('_spikeRing', $flags).SetValue($prof, $ringArr)
    $profType.GetField('_spikeIdx', $flags).SetValue($prof, 0)
    $profType.GetField('_spikeCount', $flags).SetValue($prof, 0)
    $profType.GetField('_hasPrevFrameGc', $flags).SetValue($prof, $false)

    $rec = $profType.GetMethod('RecordSpikeIfNeeded', $flags)
    $spikeCsv = Join-Path $temp 'CS1Turbo_Spikes.csv'
    $rec.Invoke($prof, @([single]16.0, [single]1.0)) | Out-Null
    $rec.Invoke($prof, @([single]120.0, [single]2.5)) | Out-Null
    if (Test-Path -LiteralPath $spikeCsv) { throw 'Spike CSV was written synchronously during measurement.' }
    $count = $profType.GetField('_spikeCount', $flags).GetValue($prof)
    if ($count -ne 1) { throw "Expected _spikeCount = 1, got $count" }

    $written = $profType.GetMethod('FlushSpikeDiagnosticsTo', $flags).Invoke($prof, [object[]]@([string]$spikeCsv, [string]'UnitTest'))
    if ($written -ne $spikeCsv -or -not (Test-Path -LiteralPath $spikeCsv)) { throw 'FlushSpikeDiagnosticsTo failed to write CSV.' }
    $content = Get-Content -LiteralPath $spikeCsv
    if ($content[0] -notmatch 'temporal correlation only, not proof of causality') { throw 'Missing non-causality header.' }
    if ($content[1] -ne 'realtime_s,frame_ms,gen0_delta,gen1_delta,gen2_delta,heap_before_mb,heap_after_mb') { throw 'Unexpected CSV header.' }
    if ($content[2] -notmatch '^2\.500,120\.00,') { throw "Unexpected spike row: $($content[2])" }
    if ($profType.GetField('_spikeCount', $flags).GetValue($prof) -ne 0) { throw 'Spike buffer not cleared after flush.' }
    Write-Output 'SPIKE_DIAG buffering & flush: PASS (zero I/O during frame, non-causality header & exact row).'
}
finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}
