# Final combined validation benchmark for CS1 Turbo v1.4-pacing vs v1.3.0 baseline:
#   - Mode=DiagAB (default, SINGLE launch, 1x F8 press, monotonic MQF 2 -> 3 to avoid DX11 ring stickiness):
#       Pass 1 (MQF=2, virgin DX11 queue): DC_V13_BASE, OUT_V13_BASE (RBP=0, TAT=0, BDLC=0)
#       Pass 2 (MQF=3, monotonic once):    DC_V14_PACING, OUT_V14_PACING (RBP=1, TAT=1, BDLC=1)
#       Screenshots (when -CaptureScreenshots) run BEFORE Pass 2 at MQF=2 so DX11 queue stays untouched.
#   - Mode=ReleaseCheck (clean Release DLL, NO RENDER_DIAG; optional -AllowLosslessScaling for LSFG 3.1 cadence)
# Baseline stack: v1.3.0 full opt-in stack (TI+BPC+NLC+NNO+VLI+BLI, SSC=0, UIGC=0) + B-05 RenderLoop/ComputeBufferPool.
# Reports BOTH unfiltered metrics AND GC-separated metrics (FpsNoGc, GcGen0/Gen2, TopSpikeMs).
# With no arguments or -PreflightOnly, runs read-only preflight.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [switch]$PreflightOnly,
    [switch]$CaptureScreenshots,
    [switch]$AllowLosslessScaling,
    [switch]$DenseCenterOnly,
    [ValidateSet('DiagAB', 'ReleaseCheck')][string]$Mode = 'DiagAB',
    [ValidateRange(0, 3600)][int]$WarmupSec = 8,
    [ValidateRange(3, 3600)][int]$CaptureSec = 30,
    [string]$ReprocessDir = '',
    [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\V14FinalAB'
$pending = Join-Path $base 'pending.txt'
$local = Join-Path $env:LOCALAPPDATA 'Colossal Order\Cities_Skylines'
$turboDir = Join-Path $local 'CS1Turbo'
$exportDir = Join-Path $turboDir 'exports'
$cfg = Join-Path $turboDir 'CS1Turbo_Config.xml'
$benchReqFile = Join-Path $turboDir 'CS1Turbo_BenchRequest.json'
$triggerFile = Join-Path $turboDir 'CS1Turbo_RenderDiagTrigger.txt'
$doneFile = Join-Path $turboDir 'CS1Turbo_RenderDiagDone.txt'
$poseCenter = Join-Path $turboDir 'CS1Turbo_DiagCamera.json'
$poseOutskirts = Join-Path $turboDir 'CS1Turbo_DiagCamera_Outskirts.json'
$dll = Join-Path $local 'Addons\Mods\CS1Turbo\CS1Turbo.dll'
$game = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines'
$pm = 'C:\Program Files\AMD\CNext\CNext\PresentMon-x64.exe'
$collector = Join-Path $PSScriptRoot 'telemetry_collector.ps1'

$liveV130Hash = '4DA99D4175A337A79923F1AFB5244ACA7281A3FE3C28B0FD607BCB3DDF0C199F'
$diagDll = Join-Path $root 'build\v13-diag\RENDER_DIAG\CS1Turbo.dll'
$releaseDll = Join-Path $root 'build\clean-130\off\CS1Turbo.dll'
$pmHash = 'DF2F30ECD51301276B29C625C0A1085D6AA6610D8FF8AB90E5CFAA9386BD7E01'
$saveHash = '66E635635E7F134D9BA4CB122E02D4EA7792292F8492A1090C8BA40FCAD6D719'

function Digest($p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
function Check-File($p, $expected) { if ((Digest $p) -ne $expected) { throw "SHA256 mismatch: $p" } }
function Check-Saves {
    foreach ($n in 'AutoSave', 'CS1Turbo_Bench_Copy') {
        $p = Join-Path $local "Saves\$n.crp"
        if (Test-Path -LiteralPath $p) { Check-File $p $saveHash }
    }
}
function Parse-Num($v) {
    if ($null -eq $v -or "$v".Trim() -eq '') { return 0.0 }
    if ($v -is [double] -or $v -is [int] -or $v -is [long] -or $v -is [decimal]) { return [double]$v }
    [double]::Parse("$v".Trim().Replace(',', '.'), [cultureinfo]::InvariantCulture)
}
function Set-XmlElement([xml]$doc, [System.Xml.XmlElement]$parent, [string]$name, [string]$value) {
    $node = $parent.SelectSingleNode($name)
    if ($null -eq $node) { $node = $doc.CreateElement($name); [void]$parent.AppendChild($node) }
    $node.InnerText = $value
}
function Build-StartupConfigXml([string]$sourceXmlText, [int]$mqf = 2) {
    [xml]$doc = $sourceXmlText
    $rootNode = $doc.TurboConfig
    if ($null -eq $rootNode) { throw 'Invalid CS1Turbo_Config.xml: missing <TurboConfig> root.' }
    Set-XmlElement $doc $rootNode 'Enabled' 'true'
    Set-XmlElement $doc $rootNode 'SafeMode' 'false'
    Set-XmlElement $doc $rootNode 'Profile' 'MaximumQuality'
    Set-XmlElement $doc $rootNode 'VisualPreset' 'CrispNordic'
    Set-XmlElement $doc $rootNode 'EnableRealisticLighting' 'true'
    Set-XmlElement $doc $rootNode 'EnableCleanFog' 'true'
    Set-XmlElement $doc $rootNode 'EnableShadowBloomPolish' 'true'
    Set-XmlElement $doc $rootNode 'EnableAdaptiveQuality' 'false'
    Set-XmlElement $doc $rootNode 'EnableDynamicResolution' 'false'
    Set-XmlElement $doc $rootNode 'EnableBuildingPropsCache' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancer' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancerLod' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancerAllSources' 'true'
    Set-XmlElement $doc $rootNode 'EnableSelectiveShadowCaster' 'false'
    Set-XmlElement $doc $rootNode 'EnableNetLaneCache' 'true'
    Set-XmlElement $doc $rootNode 'EnableNetNameOverlayCull' 'true'
    Set-XmlElement $doc $rootNode 'EnableVehicleLodInstancer' 'true'
    Set-XmlElement $doc $rootNode 'EnableBuildingLodInstancer' 'true'
    Set-XmlElement $doc $rootNode 'EnableBuildingDuplicateLodCull' 'true'
    Set-XmlElement $doc $rootNode 'EnableUiGcReduction' 'false'
    Set-XmlElement $doc $rootNode 'EnableRenderGroupRebuildPacer' 'true'
    Set-XmlElement $doc $rootNode 'RebuildBudgetMs' '4.0'
    Set-XmlElement $doc $rootNode 'EnableTreeAtlasThrottle' 'true'
    Set-XmlElement $doc $rootNode 'EnablePcieUploadTuning' 'true'
    Set-XmlElement $doc $rootNode 'MaxQueuedFrames' "$mqf"
    return $doc.OuterXml
}
function Get-ExecutionPlan([string]$selectedMode, [bool]$dcOnly) {
    if ($selectedMode -eq 'ReleaseCheck') { return @() }
    # Strict monotonic MQF ordering: ALL MQF=2 BASE arms run BEFORE ANY MQF=3 V14 arm
    # so Unity 5.6 DX11's frame-latency ring never contaminates the baseline.
    $plan = @(
        [pscustomobject]@{ Loc = 'DC';  Arm = 'V13_BASE';   Key = 'DC_V13_BASE';   Mqf = 2; Rbp = 0; Tat = 0; Bdlc = 0; Pose = $poseCenter }
    )
    if (-not $dcOnly) {
        $plan += [pscustomobject]@{ Loc = 'OUT'; Arm = 'V13_BASE';   Key = 'OUT_V13_BASE';   Mqf = 2; Rbp = 0; Tat = 0; Bdlc = 0; Pose = $poseOutskirts }
    }
    $plan += [pscustomobject]@{ Loc = 'DC';  Arm = 'V14_PACING'; Key = 'DC_V14_PACING'; Mqf = 3; Rbp = 1; Tat = 1; Bdlc = 1; Pose = $poseCenter }
    if (-not $dcOnly) {
        $plan += [pscustomobject]@{ Loc = 'OUT'; Arm = 'V14_PACING'; Key = 'OUT_V14_PACING'; Mqf = 3; Rbp = 1; Tat = 1; Bdlc = 1; Pose = $poseOutskirts }
    }
    return $plan
}
function Format-SetOptTrigger([int]$mqf, [int]$rbp, [int]$tat, [int]$bdlc) {
    return "SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1 BLI=1 BDLC=$bdlc UIGC=0 MQF=$mqf RBP=$rbp RBP_MS=4.0 TAT=$tat"
}
function Get-ZoneMetric($dj, [string]$zoneName, [string]$field) {
    if ($null -eq $dj -or $null -eq $dj.zones) { return 0.0 }
    $z = $dj.zones | Where-Object { $_.zone -eq $zoneName } | Select-Object -First 1
    if ($null -eq $z -or $null -eq $z.PSObject.Properties[$field]) { return 0.0 }
    return [math]::Round((Parse-Num $z.$field), 4)
}
function Get-RenderThreadMs($dj) {
    if ($null -eq $dj -or $null -eq $dj.os_threads_top) { return 0.0 }
    $rt = $dj.os_threads_top | Where-Object { $_.start_module -eq 'Cities.exe+0x6E1E40' } | Select-Object -First 1
    if ($null -eq $rt -or $null -eq $rt.PSObject.Properties['cpu_ms_frame']) { return 0.0 }
    return [math]::Round((Parse-Num $rt.cpu_ms_frame), 3)
}
function Get-V14ValidationErrors($step, $dj) {
    $errs = New-Object 'System.Collections.Generic.List[string]'
    if ($null -eq $dj) {
        $errs.Add("$($step.Key): missing JSON")
        return $errs.ToArray()
    }
    if (-not $dj.PSObject.Properties['max_queued_frames']) {
        $errs.Add("$($step.Key): missing max_queued_frames")
    } elseif ([int]$dj.max_queued_frames -ne $step.Mqf) {
        $errs.Add("$($step.Key): max_queued_frames=$($dj.max_queued_frames) expected=$($step.Mqf)")
    }
    # B-05 RenderLoop & ComputeBufferPool checks on every arm
    if (-not $dj.PSObject.Properties['render_loop'] -or $null -eq $dj.render_loop) {
        $errs.Add("$($step.Key): missing render_loop object")
    } else {
        $rl = $dj.render_loop
        if (-not [bool]$rl.patched) { $errs.Add("$($step.Key): render_loop.patched != true") }
        if (-not [bool]$rl.enabled) { $errs.Add("$($step.Key): render_loop.enabled != true") }
        if ([bool]$rl.tripped) { $errs.Add("$($step.Key): render_loop.tripped == true") }
        if ([int]$rl.errors -ne 0) { $errs.Add("$($step.Key): render_loop.errors=$($rl.errors)") }
        if ([long]$rl.frames_completed -le 0) { $errs.Add("$($step.Key): render_loop.frames_completed <= 0") }
    }
    if (-not $dj.PSObject.Properties['compute_buffer_pool'] -or $null -eq $dj.compute_buffer_pool) {
        $errs.Add("$($step.Key): missing compute_buffer_pool object")
    } elseif ([long]$dj.compute_buffer_pool.idle_bytes -gt 4194304L) {
        $errs.Add("$($step.Key): compute_buffer_pool.idle_bytes=$($dj.compute_buffer_pool.idle_bytes) > 4MB")
    }
    # v1.3 core instancers
    foreach ($instName in 'tree_instancer', 'vehicle_lod_instancer', 'building_lod_instancer') {
        $obj = $dj.$instName
        if ($null -eq $obj) { $errs.Add("$($step.Key): missing $instName"); continue }
        if ($obj.backend -ne 'Indirect') { $errs.Add("$($step.Key): $instName.backend=$($obj.backend) != Indirect") }
        if ([bool]$obj.tripped) { $errs.Add("$($step.Key): $instName.tripped == true") }
        if ([long]$obj.flush_errors -ne 0) { $errs.Add("$($step.Key): $instName.flush_errors=$($obj.flush_errors)") }
    }
    if ($step.Rbp -eq 1) {
        $rp = $dj.rebuild_pacer
        if ($null -eq $rp) { $errs.Add("$($step.Key): missing rebuild_pacer") }
        else {
            if (-not [bool]$rp.patched -or -not [bool]$rp.enabled) { $errs.Add("$($step.Key): rebuild_pacer not active") }
            if ([bool]$rp.tripped -or [int]$rp.errors -ne 0) { $errs.Add("$($step.Key): rebuild_pacer tripped/errors=$($rp.errors)") }
        }
    }
    if ($step.Tat -eq 1) {
        $tt = $dj.tree_atlas_throttle
        if ($null -eq $tt) { $errs.Add("$($step.Key): missing tree_atlas_throttle") }
        else {
            if (-not [bool]$tt.patched -or -not [bool]$tt.enabled) { $errs.Add("$($step.Key): tree_atlas_throttle not active") }
            if (-not [bool]$tt.zero_alloc_getters) { $errs.Add("$($step.Key): tree_atlas_throttle.zero_alloc_getters != true") }
        }
    }
    if ($step.Bdlc -eq 1) {
        $bd = $dj.building_duplicate_lod_cull
        if ($null -eq $bd) { $errs.Add("$($step.Key): missing building_duplicate_lod_cull") }
        else {
            if (-not [bool]$bd.patched -or -not [bool]$bd.enabled) { $errs.Add("$($step.Key): building_duplicate_lod_cull not active") }
            if ([bool]$bd.tripped -or [int]$bd.errors -ne 0) { $errs.Add("$($step.Key): building_duplicate_lod_cull tripped/errors=$($bd.errors)") }
        }
    }
    return $errs.ToArray()
}
function Send-Trigger([string]$command, [int]$timeoutSec = 15, [switch]$WaitDone) {
    if ($WaitDone -and (Test-Path -LiteralPath $doneFile)) {
        Remove-Item -LiteralPath $doneFile -Force -ErrorAction SilentlyContinue
    }
    $staged = "$triggerFile.$PID.tmp"
    try {
        [IO.File]::WriteAllText($staged, $command.Trim())
        Move-Item -LiteralPath $staged -Destination $triggerFile -Force
    } finally {
        if (Test-Path -LiteralPath $staged) { Remove-Item -LiteralPath $staged -Force }
    }
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        if ($WaitDone) {
            if (Test-Path -LiteralPath $doneFile) {
                $res = ([string](Get-Content -LiteralPath $doneFile -Raw -ErrorAction SilentlyContinue)).Trim()
                if ($res -like 'ERROR *') { throw $res }
                if ($res) { return $res }
            }
        } else {
            if (-not (Test-Path -LiteralPath $triggerFile)) { return 'ACK' }
        }
        Start-Sleep -Milliseconds 150
    }
    throw "Trigger timeout waiting for: $command"
}
function Read-SimState {
    $reply = Send-Trigger 'GET_SIM_STATE' -WaitDone
    if ($reply -notmatch '^SIM_STATE PAUSED=([01]) SPEED=(\d+) FRAME=(\d+)$') {
        throw "Unexpected simulation state: $reply"
    }
    [pscustomobject]@{ Paused = ($Matches[1] -eq '1'); Speed = [int]$Matches[2]; Frame = [uint32]$Matches[3] }
}
function Ensure-Active1x {
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $null = Send-Trigger 'SET_SPEED 1' -WaitDone
        $null = Send-Trigger 'SET_PAUSED 0' -WaitDone
        Start-Sleep -Milliseconds 500
        $st = Read-SimState
        if (-not $st.Paused -and $st.Speed -eq 1) { return $st }
    }
    return (Read-SimState)
}
function Set-Arm([int]$mqf, [int]$rbp, [int]$tat, [int]$bdlc) {
    $reply = Send-Trigger (Format-SetOptTrigger $mqf $rbp $tat $bdlc) -WaitDone
    if ($reply -notmatch '(^| )BPC=1( |$)' -or
        $reply -notmatch '(^| )TI=2( |$)' -or
        $reply -notmatch '(^| )ALLSRC=1( |$)' -or
        $reply -notmatch '(^| )SSC=0( |$)' -or
        $reply -notmatch '(^| )NLC=1( |$)' -or
        $reply -notmatch '(^| )NNO=1( |$)' -or
        $reply -notmatch '(^| )VLI=1( |$)' -or
        $reply -notmatch '(^| )BLI=1( |$)' -or
        $reply -notmatch '(^| )UIGC=0( |$)' -or
        $reply -notmatch "(^| )MQF=$mqf( |$)" -or
        $reply -notmatch "(^| )RBP=$rbp( |$)" -or
        $reply -notmatch "(^| )TAT=$tat( |$)" -or
        $reply -notmatch "(^| )BDLC=$bdlc( |$)" -or
        ($rbp -eq 1 -and $reply -notmatch '(^| )RBP_PATCHED=1( |$)') -or
        ($tat -eq 1 -and $reply -notmatch '(^| )TAT_PATCHED=1( |$)') -or
        ($bdlc -eq 1 -and $reply -notmatch '(^| )BDLC_PATCHED=1( |$)')) {
        throw "SET_OPT did not activate requested v1.4 state: $reply"
    }
    return $reply
}
function Assert-CaptureContext($cities, [string]$label) {
    if ($cities.HasExited) { throw "Cities exited during $label." }
    if (![V14BenchWin]::Active([uint32]$cities.Id)) { throw "Cities lost foreground focus during $label." }
    if (-not $AllowLosslessScaling -and (Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue)) {
        throw 'Lossless Scaling started during benchmark.'
    }
}
function Assert-FrozenFrame([uint32]$frame) {
    $state = Read-SimState
    if (!$state.Paused -or $state.Frame -ne $frame) { throw "Screenshot tick changed ($frame to $($state.Frame))." }
}
function Wait-F8($cities) {
    $released = $false
    $deadline = (Get-Date).AddMinutes(15)
    while ((Get-Date) -lt $deadline) {
        if ($cities.HasExited) { throw 'Cities closed before F8.' }
        if (-not $AllowLosslessScaling -and (Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue)) {
            throw 'Lossless Scaling started during benchmark.'
        }
        $down = [V14BenchWin]::F8()
        if (!$down) { $released = $true }
        if ($released -and $down -and [V14BenchWin]::Active([uint32]$cities.Id)) { return }
        Start-Sleep -Milliseconds 80
    }
    throw 'F8 timeout.'
}
function Parse-HwExtLine([string]$line) {
    if (-not $line -or $line -notmatch ',') { return $null }
    $p = $line.Trim().Split(',')
    if ($p.Count -ne 13) { return $null }
    return [pscustomobject]@{
        CpuPct = Parse-Num $p[0]; CpuMaxPct = Parse-Num $p[1]
        CitiesGpu3dPct = Parse-Num $p[2]; CitiesGpuCopyPct = Parse-Num $p[3]
        CitiesGpuCompPct = Parse-Num $p[4]; AdapterGpuCopyPct = Parse-Num $p[5]
        AdapterDedMB = Parse-Num $p[6]; AdapterSharedMB = Parse-Num $p[7]
        CitiesLocalMB = Parse-Num $p[8]; CitiesNonLocalMB = Parse-Num $p[9]
        CitiesDedMB = Parse-Num $p[10]; CitiesSharedMB = Parse-Num $p[11]
        CitiesCommitMB = Parse-Num $p[12]
    }
}
function Summarize-HwExtSamples($samples) {
    $arr = @()
    if ($null -ne $samples) { foreach ($x in $samples) { if ($null -ne $x) { $arr += $x } } }
    if ($arr.Count -eq 0) {
        return [pscustomobject]@{
            Samples = 0; AdapterDedAvgMB = -1.0; CitiesLocalAvgMB = -1.0
            CitiesEvictedAvgMB = -1.0; CitiesSharedAvgMB = -1.0; CitiesCopyMaxPct = -1.0
        }
    }
    $adDed = @(); $cLoc = @(); $cEv = @(); $cShd = @(); $cCpy = @()
    foreach ($s in $arr) {
        $locV = Parse-Num $s.CitiesLocalMB; $dedV = Parse-Num $s.CitiesDedMB
        $adDed += (Parse-Num $s.AdapterDedMB)
        $cLoc  += $locV
        $cEv   += $(if ($dedV -gt $locV) { $dedV - $locV } else { 0.0 })
        $cShd  += (Parse-Num $s.CitiesSharedMB)
        $cCpy  += (Parse-Num $s.CitiesGpuCopyPct)
    }
    function Avg1($a) { [math]::Round(($a | Measure-Object -Average).Average, 1) }
    function Max1($a) { [math]::Round(($a | Measure-Object -Maximum).Maximum, 1) }
    [pscustomobject]@{
        Samples = $arr.Count; AdapterDedAvgMB = Avg1 $adDed; CitiesLocalAvgMB = Avg1 $cLoc
        CitiesEvictedAvgMB = Avg1 $cEv; CitiesSharedAvgMB = Avg1 $cShd; CitiesCopyMaxPct = Max1 $cCpy
    }
}
function Measure-ImageMad([string]$pathA, [string]$pathB) {
    Add-Type -AssemblyName System.Drawing
    if (-not ('V14BenchImageDiff' -as [type])) {
        Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class V14BenchImageDiff {
 public static double Measure(Bitmap a, Bitmap b) {
  if(a.Width != b.Width || a.Height != b.Height) throw new ArgumentException("Screenshot dimensions differ.");
  Rectangle r = new Rectangle(0, 0, a.Width, a.Height);
  BitmapData da = a.LockBits(r, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
  try {
   BitmapData db = b.LockBits(r, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
   try {
    byte[] ra = new byte[a.Width * 4], rb = new byte[b.Width * 4]; long sum = 0;
    for(int y = 0; y < a.Height; y++) {
     Marshal.Copy(new IntPtr(da.Scan0.ToInt64() + (long)y * da.Stride), ra, 0, ra.Length);
     Marshal.Copy(new IntPtr(db.Scan0.ToInt64() + (long)y * db.Stride), rb, 0, rb.Length);
     for(int x = 0; x < ra.Length; x += 4) for(int c = 0; c < 3; c++) sum += Math.Abs((int)ra[x+c] - rb[x+c]);
    }
    return (double)sum / (3.0 * a.Width * a.Height);
   } finally { b.UnlockBits(db); }
  } finally { a.UnlockBits(da); }
 }
}
'@
    }
    $a = [System.Drawing.Bitmap]::FromFile($pathA)
    $b = $null
    try { $b = [System.Drawing.Bitmap]::FromFile($pathB); return [V14BenchImageDiff]::Measure($a, $b) }
    finally { $a.Dispose(); if ($null -ne $b) { $b.Dispose() } }
}
function Capture-VisualPair($cities, [string]$resultDir, [string]$pose, [string]$location) {
    $null = Send-Trigger 'SET_PAUSED 1' -WaitDone
    $null = Send-Trigger ("SNAP_CAMERA " + $pose) -WaitDone
    $state = Read-SimState
    if (!$state.Paused) { throw 'Simulation did not pause for screenshots.' }
    $frame = $state.Frame
    try {
        foreach ($shot in @(@{ Hour = '13.5'; Name = 'day' }, @{ Hour = '23.0'; Name = 'night' })) {
            $null = Send-Trigger ("SET_DAYTIME " + $shot.Hour) -WaitDone
            Start-Sleep -Seconds 2
            Assert-FrozenFrame $frame
            # Keep MQF=2 during screenshots so DX11 frame-latency ring stays virgin for Pass 1!
            foreach ($pair in @(
                @{ Stem = 'V13_BASE';   Rbp = 0; Tat = 0; Bdlc = 0 },
                @{ Stem = 'V14_PACING'; Rbp = 1; Tat = 1; Bdlc = 1 }
            )) {
                Assert-CaptureContext $cities "$($pair.Stem) $($shot.Name) screenshot"
                $null = Set-Arm 2 $pair.Rbp $pair.Tat $pair.Bdlc
                Start-Sleep -Milliseconds 600
                Assert-FrozenFrame $frame
                $path = Join-Path $resultDir "${location}_$($pair.Stem)_$($shot.Name).png"
                if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
                $null = Send-Trigger ("CAPTURE_PNG " + $path) -WaitDone
                $deadline = (Get-Date).AddSeconds(15); $ready = $false
                while ((Get-Date) -lt $deadline) {
                    if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length -gt 0) {
                        try { $fs = [IO.File]::Open($path, 'Open', 'Read', 'None'); $fs.Close(); $fs.Dispose(); $ready = $true; break } catch { }
                    }
                    Start-Sleep -Milliseconds 200
                }
                if (-not $ready) { throw "Screenshot was not written/closed cleanly: $path" }
                Write-Host "Captured $($shot.Name.ToUpperInvariant()) screenshot ($location $($pair.Stem)): $path" -ForegroundColor Green
                Assert-FrozenFrame $frame
            }
        }
    } finally { $null = Send-Trigger 'RESTORE_DAYTIME' -WaitDone }
    $dMad = Measure-ImageMad (Join-Path $resultDir "${location}_V13_BASE_day.png") (Join-Path $resultDir "${location}_V14_PACING_day.png")
    $nMad = Measure-ImageMad (Join-Path $resultDir "${location}_V13_BASE_night.png") (Join-Path $resultDir "${location}_V14_PACING_night.png")
    $inv = [cultureinfo]::InvariantCulture
    $msg = "$location VisualDiff(day=$($dMad.ToString('F4', $inv)), night=$($nMad.ToString('F4', $inv)))"
    Write-Host $msg -ForegroundColor Cyan
    Set-Content -LiteralPath (Join-Path $resultDir "visual_diff_$location.txt") -Value $msg -Encoding ASCII
}
function Get-PresentRows([string]$csv, [string]$appName = 'Cities.exe', [int]$targetPid = 0) {
    $rows = @(Import-Csv -LiteralPath $csv | Where-Object { $_.Application -eq $appName })
    if ($targetPid) { return $rows | Where-Object { [int]$_.ProcessID -eq $targetPid } }
    if ($rows.Count -eq 0) { return @() }
    $groups = @($rows | Group-Object ProcessID)
    if ($groups.Count -ne 1 -or !$groups[0].Name) { throw "Expected one $appName process in $csv." }
    return $groups[0].Group
}
function Measure-Frames($rows, $label, [int]$targetSec) {
    $groups = @($rows | Group-Object SwapChainAddress | Sort-Object Count -Descending)
    if (!$groups.Count -or !$groups[0].Name -or ($groups.Count -gt 1 -and $groups[1].Count -gt 0.1 * $groups[0].Count)) {
        throw "$label - ambiguous swap chains"
    }
    $values = New-Object 'System.Collections.Generic.List[double]'
    $gcFree = New-Object 'System.Collections.Generic.List[double]'
    $gpuVals = New-Object 'System.Collections.Generic.List[double]'
    $apiVals = New-Object 'System.Collections.Generic.List[double]'
    $spanVals = New-Object 'System.Collections.Generic.List[double]'
    $bubVals = New-Object 'System.Collections.Generic.List[double]'
    $dispVals = New-Object 'System.Collections.Generic.List[double]'
    $ci = [cultureinfo]::InvariantCulture
    foreach ($row in $groups[0].Group) {
        $v = [double]::Parse($row.MsBetweenPresents, $ci)
        if ($v -gt 0 -and $v -lt 60000) {
            $values.Add($v)
            if ($v -lt 90.0) { $gcFree.Add($v) }
            $hasGa = $row.PSObject.Properties['msGPUActive'] -and $row.msGPUActive
            $ga = if ($hasGa) { [double]::Parse($row.msGPUActive, $ci) } else { 0.0 }
            if ($hasGa) { $gpuVals.Add($ga) }
            if ($row.PSObject.Properties['msInPresentAPI'] -and $row.msInPresentAPI) { $apiVals.Add([double]::Parse($row.msInPresentAPI, $ci)) }
            if ($row.PSObject.Properties['msUntilDisplayed'] -and $row.msUntilDisplayed) { $dispVals.Add([double]::Parse($row.msUntilDisplayed, $ci)) }
            if ($row.PSObject.Properties['msUntilRenderStart'] -and $row.msUntilRenderStart -and
                $row.PSObject.Properties['msUntilRenderComplete'] -and $row.msUntilRenderComplete) {
                $span = [double]::Parse($row.msUntilRenderComplete, $ci) - [double]::Parse($row.msUntilRenderStart, $ci)
                $spanVals.Add($span)
                if ($hasGa) { $bubVals.Add($span - $ga) }
            }
        }
    }
    $n = $values.Count
    $sum = ($values.ToArray() | Measure-Object -Sum).Sum
    if ($n -lt 60 -or $sum -lt (($targetSec - 2) * 1000) -or $sum -gt (($targetSec + 2) * 1000)) {
        throw "$label - incomplete capture ($sum ms; expected $targetSec s)"
    }
    $gcFreeFps = 0.0
    if ($gcFree.Count -gt 0) {
        $gfSum = ($gcFree.ToArray() | Measure-Object -Sum).Sum
        $gcFreeFps = [math]::Round(1000 * $gcFree.Count / $gfSum, 2)
    }
    $values.Sort()
    function Low($q) {
        $k = [math]::Ceiling($n * $q); $t = 0.0
        for ($j = 1; $j -le $k; $j++) { $t += $values[$n - $j] }
        [math]::Round(1000 * $k / $t, 2)
    }
    function AvgList($lst) { if ($lst.Count -eq 0) { return 0.0 }; [math]::Round(($lst.ToArray() | Measure-Object -Average).Average, 2) }
    [pscustomobject]@{
        Arm = $label; FPS = [math]::Round(1000 * $n / $sum, 2); FpsNoGc = $gcFreeFps
        FrameTimeMs = [math]::Round($sum / $n, 2)
        P50ms = [math]::Round($values[[math]::Ceiling($n * 0.50) - 1], 2)
        P99ms = [math]::Round($values[[math]::Ceiling($n * 0.99) - 1], 2)
        P999ms = [math]::Round($values[[math]::Ceiling($n * 0.999) - 1], 2)
        Low1 = Low 0.01; Low01 = Low 0.001
        Over33 = @($values.ToArray() | Where-Object { $_ -gt (1000 / 30) }).Count
        GpuActiveMs = AvgList $gpuVals; GpuSpanMs = AvgList $spanVals
        GpuBubbleMs = AvgList $bubVals; PresentApiMs = AvgList $apiVals; UntilDispMs = AvgList $dispVals
    }
}
function Format-ArmSummary($fm, $dj, $hw) {
    $rp = $dj.rebuild_pacer
    $tt = $dj.tree_atlas_throttle
    $bd = $dj.building_duplicate_lod_cull
    $rl = $dj.render_loop
    $cp = $dj.compute_buffer_pool
    $spike = $dj.top_frame_spikes | Select-Object -First 1
    [pscustomobject]@{
        Arm = $fm.Arm
        MaxQueuedFrames = if ($dj.PSObject.Properties['max_queued_frames']) { [int]$dj.max_queued_frames } else { -1 }
        FPS = $fm.FPS; FpsNoGc = $fm.FpsNoGc
        FrameTimeMs = $fm.FrameTimeMs; P50ms = $fm.P50ms; P99ms = $fm.P99ms; P999ms = $fm.P999ms
        Low1 = $fm.Low1; Low01 = $fm.Low01; Over33 = $fm.Over33
        GpuActiveMs = $fm.GpuActiveMs; GpuSpanMs = $fm.GpuSpanMs; GpuBubbleMs = $fm.GpuBubbleMs
        PresentApiMs = $fm.PresentApiMs; UntilDispMs = $fm.UntilDispMs
        MainCpuExecMs = [math]::Round((Parse-Num $dj.main_thread_cpu_total_ms_frame), 2)
        RenderThreadMs = Get-RenderThreadMs $dj
        CameraMainMs = Get-ZoneMetric $dj 'Camera.main(PreCull..Post)' 'incl_avg_ms'
        RgCamAvgMs = Get-ZoneMetric $dj 'RenderGroup.Render(Cam)' 'incl_avg_ms'
        RgCamP99Ms = Get-ZoneMetric $dj 'RenderGroup.Render(Cam)' 'excl_p99_ms'
        RgCamMaxMs = Get-ZoneMetric $dj 'RenderGroup.Render(Cam)' 'incl_max_ms'
        TreeBeginAvgMs = Get-ZoneMetric $dj 'TreeManager.BeginRendering' 'incl_avg_ms'
        TreeBeginP99Ms = Get-ZoneMetric $dj 'TreeManager.BeginRendering' 'excl_p99_ms'
        TreeBeginMaxMs = Get-ZoneMetric $dj 'TreeManager.BeginRendering' 'incl_max_ms'
        RealSubmissions = if ($dj.draw_call_data_snapshot) { [int]$dj.draw_call_data_snapshot.total_real_submissions } else { 0 }
        RbpCompleted = if ($rp) { [long]$rp.completed_delta } else { 0 }
        RbpDeferred = if ($rp) { [long]$rp.deferred_delta } else { 0 }
        RbpTreeCollisions = if ($rp) { [long]$rp.tree_collision_frames_delta } else { 0 }
        TatShadowSkipped = if ($tt) { [long]$tt.shadow_throttled_delta } else { 0 }
        TatCamSkipped = if ($tt) { [long]$tt.camera_throttled_delta } else { 0 }
        BdlcSkippedTotal = if ($bd) { [long]$bd.skipped_total } else { 0 }
        RenderLoopFrames = if ($rl) { [long]$rl.frames_completed } else { 0 }
        PoolRentHits = if ($cp) { [long]$cp.rent_hits } else { 0 }
        PoolRentMisses = if ($cp) { [long]$cp.rent_misses } else { 0 }
        PoolIdleBytes = if ($cp) { [long]$cp.idle_bytes } else { 0 }
        GcGen0Delta = if ($dj.gc_collections) { [int]$dj.gc_collections.gen0_delta } else { -1 }
        GcGen2Delta = if ($dj.gc_collections) { [int]$dj.gc_collections.gen2_delta } else { -1 }
        TopSpikeMs = [math]::Round((Parse-Num $spike.wall_ms), 2)
        CitiesEvictedAvgMB = $hw.CitiesEvictedAvgMB
        CitiesSharedAvgMB = $hw.CitiesSharedAvgMB
        CitiesCopyMaxPct = $hw.CitiesCopyMaxPct
    }
}
function Show-Comparison([string]$title, $baseRow, $v14Row) {
    Write-Host "`n=== $title (V13_BASE vs V14_PACING) ===" -ForegroundColor Green
    $fields = @(
        'MaxQueuedFrames','FPS','FpsNoGc','FrameTimeMs','P50ms','P99ms','P999ms','Low1','Low01','Over33',
        'GpuActiveMs','GpuSpanMs','GpuBubbleMs','PresentApiMs','UntilDispMs',
        'MainCpuExecMs','RenderThreadMs','CameraMainMs',
        'RgCamAvgMs','RgCamP99Ms','RgCamMaxMs','TreeBeginAvgMs','TreeBeginP99Ms','TreeBeginMaxMs',
        'RealSubmissions','RbpCompleted','RbpDeferred','RbpTreeCollisions',
        'TatShadowSkipped','TatCamSkipped','BdlcSkippedTotal',
        'RenderLoopFrames','PoolRentHits','PoolRentMisses','PoolIdleBytes',
        'GcGen0Delta','GcGen2Delta','TopSpikeMs',
        'CitiesEvictedAvgMB','CitiesSharedAvgMB','CitiesCopyMaxPct'
    )
    $rows = @()
    foreach ($f in $fields) {
        $bv = Parse-Num $baseRow.$f; $vv = Parse-Num $v14Row.$f
        $d = [math]::Round($vv - $bv, 4)
        $pct = if ($bv -ne 0) { [math]::Round(100.0 * $d / $bv, 1) } else { 0.0 }
        $rows += [pscustomobject]@{ Metric = $f; V13_BASE = $bv; V14_PACING = $vv; Delta = $d; Pct = $pct }
    }
    $rows | Format-Table -AutoSize | Out-Host
    return $rows
}
function Restore-State {
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No V14FinalAB recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe without saving before recovery.' }
    $journal = (Get-Content -LiteralPath $pending -Raw).Trim()
    if ($journal -notmatch '^(?<id>[a-f0-9]{12}) (?<dll>[A-F0-9]{64}) (?<cfg>[A-F0-9]{64}) (?<req>NONE|[A-F0-9]{64})$' -or
        $Matches.dll -ne $liveV130Hash) { throw 'Invalid V14FinalAB recovery journal.' }
    $backupFolder = Join-Path $base $Matches.id
    $expectedCfg = $Matches.cfg; $expectedReq = $Matches.req
    Check-File (Join-Path $backupFolder 'CS1Turbo.dll') $liveV130Hash
    Check-File (Join-Path $backupFolder 'CS1Turbo_Config.xml') $expectedCfg
    Copy-Item -LiteralPath (Join-Path $backupFolder 'CS1Turbo.dll') -Destination $dll -Force
    Check-File $dll $liveV130Hash
    Copy-Item -LiteralPath (Join-Path $backupFolder 'CS1Turbo_Config.xml') -Destination $cfg -Force
    Check-File $cfg $expectedCfg
    if ($expectedReq -ne 'NONE') {
        $bakReq = Join-Path $backupFolder 'CS1Turbo_BenchRequest.json'
        Check-File $bakReq $expectedReq
        Copy-Item -LiteralPath $bakReq -Destination $benchReqFile -Force
        Check-File $benchReqFile $expectedReq
    } elseif (Test-Path -LiteralPath $benchReqFile) {
        Remove-Item -LiteralPath $benchReqFile -Force -ErrorAction SilentlyContinue
    }
    foreach ($path in $triggerFile, $doneFile) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    }
    Remove-Item -LiteralPath $pending -Force
    Write-Host 'v1.3.0 DLL, original CS1Turbo_Config.xml, and BenchRequest restored and verified.' -ForegroundColor Green
}

if ($ReprocessDir) {
    $dir = (Resolve-Path -LiteralPath $ReprocessDir).Path
    $out = if ($OutDir) { $OutDir } else { $dir }
    if (-not (Test-Path -LiteralPath $out)) { New-Item -ItemType Directory -Force -Path $out | Out-Null }
    foreach ($loc in @('DC', 'OUT')) {
        $pmBase = Join-Path $dir "pm_${loc}_V13_BASE.csv"
        $pmV14 = Join-Path $dir "pm_${loc}_V14_PACING.csv"
        if (!(Test-Path -LiteralPath $pmBase) -or !(Test-Path -LiteralPath $pmV14)) { continue }
        $djB = Get-Content -LiteralPath (Join-Path $dir "renderdiag_${loc}_V13_BASE.json") -Raw | ConvertFrom-Json
        $djV = Get-Content -LiteralPath (Join-Path $dir "renderdiag_${loc}_V14_PACING.json") -Raw | ConvertFrom-Json
        $hwB = Summarize-HwExtSamples (Import-Csv (Join-Path $dir "hw_${loc}_V13_BASE.csv"))
        $hwV = Summarize-HwExtSamples (Import-Csv (Join-Path $dir "hw_${loc}_V14_PACING.csv"))
        $rB = Format-ArmSummary (Measure-Frames @(Get-PresentRows $pmBase) "${loc}_V13_BASE" $CaptureSec) $djB $hwB
        $rV = Format-ArmSummary (Measure-Frames @(Get-PresentRows $pmV14) "${loc}_V14_PACING" $CaptureSec) $djV $hwV
        $cmp = Show-Comparison "$loc v1.4 final (reprocessed)" $rB $rV
        $cmp | Export-Csv -LiteralPath (Join-Path $out "comparison_${loc}.csv") -NoTypeInformation
    }
    return
}

if ($SelfTest) {
    Write-Host '=== BenchV14Final140 SelfTest ==='
    if ((Parse-Num '3917,4') -ne 3917.4) { throw 'Czech-comma Parse-Num failed' }
    if ((Format-SetOptTrigger 3 1 1 1) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1 BLI=1 BDLC=1 UIGC=0 MQF=3 RBP=1 RBP_MS=4.0 TAT=1') {
        throw 'Trigger format mismatch'
    }
    $plan = @(Get-ExecutionPlan 'DiagAB' $false)
    if ($plan.Count -ne 4) { throw "Expected 4 steps in DiagAB DC+OUT plan, got $($plan.Count)" }
    if ($plan[0].Mqf -ne 2 -or $plan[1].Mqf -ne 2 -or $plan[2].Mqf -ne 3 -or $plan[3].Mqf -ne 3) {
        throw 'DiagAB execution plan must be strictly monotonic MQF 2,2,3,3!'
    }
    $planDc = @(Get-ExecutionPlan 'DiagAB' $true)
    if ($planDc.Count -ne 2 -or $planDc[0].Mqf -ne 2 -or $planDc[1].Mqf -ne 3) {
        throw 'DenseCenterOnly plan mismatch'
    }
    [xml]$chk = Build-StartupConfigXml '<TurboConfig><Enabled>false</Enabled></TurboConfig>' 3
    if ($chk.TurboConfig.MaxQueuedFrames -ne '3' -or $chk.TurboConfig.EnableBuildingDuplicateLodCull -ne 'true' -or
        $chk.TurboConfig.EnableRenderGroupRebuildPacer -ne 'true' -or $chk.TurboConfig.EnableTreeAtlasThrottle -ne 'true' -or
        $chk.TurboConfig.EnableUiGcReduction -ne 'false') {
        throw 'Build-StartupConfigXml mismatch'
    }
    $mockOk = [pscustomobject]@{
        max_queued_frames = 3
        render_loop = [pscustomobject]@{ patched = $true; enabled = $true; tripped = $false; errors = 0; frames_completed = 100 }
        compute_buffer_pool = [pscustomobject]@{ idle_bytes = 65536 }
        tree_instancer = [pscustomobject]@{ backend = 'Indirect'; tripped = $false; flush_errors = 0 }
        vehicle_lod_instancer = [pscustomobject]@{ backend = 'Indirect'; tripped = $false; flush_errors = 0 }
        building_lod_instancer = [pscustomobject]@{ backend = 'Indirect'; tripped = $false; flush_errors = 0 }
        rebuild_pacer = [pscustomobject]@{ patched = $true; enabled = $true; tripped = $false; errors = 0 }
        tree_atlas_throttle = [pscustomobject]@{ patched = $true; enabled = $true; zero_alloc_getters = $true }
        building_duplicate_lod_cull = [pscustomobject]@{ patched = $true; enabled = $true; tripped = $false; errors = 0 }
    }
    $eOk = @(Get-V14ValidationErrors $plan[2] $mockOk)
    if ($eOk.Count -ne 0) { throw "Unexpected validation errors: $($eOk -join '; ')" }
    $mockOk.compute_buffer_pool.idle_bytes = 5000000
    $eBad = @(Get-V14ValidationErrors $plan[2] $mockOk)
    if ($eBad.Count -ne 1) { throw 'Expected validation failure on idle_bytes > 4MB' }
    Write-Output 'BenchV14Final140 SelfTest: PASS'
    return
}

if ($Recover) { Restore-State; Check-Saves; return }

if (Test-Path -LiteralPath $pending) { throw 'Pending recovery found. Run with -Recover first.' }
if (Get-Process -Name 'Cities' -ErrorAction SilentlyContinue) { throw 'Close Cities.exe first.' }
if (-not $AllowLosslessScaling -and (Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue)) {
    throw 'Close Lossless Scaling (including tray) first, or pass -AllowLosslessScaling for ReleaseCheck.'
}
foreach ($p in 'Quick120', 'FastFrustumAB', 'ShadowAB', 'BuildingLodAB', 'RenderDiag130', 'BuildingPropsAB', 'TreeInstancerAB', 'TreeInstancerSmoke', 'CombinedAB', 'ShadowCasterAB', 'NetVramDiag130', 'NetOptAB', 'VehicleLodSmoke', 'VehicleLodAB', 'BuildingLodSmoke', 'BuildingLodInstancerAB', 'V13FinalAB', 'B01DoppiAB', 'B02GcAB', 'B03PacingAB') {
    if (Test-Path -LiteralPath (Join-Path $root "benchmarks\backup\$p\pending.txt")) { throw "Pending $p recovery exists." }
}
$mods = @(Get-ChildItem (Join-Path $local 'Addons\Mods') -Filter CS1Turbo.dll -File -Recurse)
if ($mods.Count -ne 1 -or $mods[0].FullName -ne $dll) { throw 'Ambiguous local CS1Turbo.dll installation.' }
Check-File $dll $liveV130Hash
$targetDll = if ($Mode -eq 'ReleaseCheck') { $releaseDll } else { $diagDll }
if (!(Test-Path -LiteralPath $targetDll)) { throw "Missing target DLL: $targetDll" }
Check-File $pm $pmHash
if (-not (Test-Path -LiteralPath $collector)) { throw "Missing collector: $collector" }
Check-Saves
$cFound = Test-Path -LiteralPath $poseCenter
$oFound = Test-Path -LiteralPath $poseOutskirts
$lsRunning = [bool](Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue)
$plan = @(Get-ExecutionPlan $Mode ([bool]$DenseCenterOnly))
Write-Host ("Preflight OK [V14FinalAB]. Mode={0}, Steps={1}, SingleLaunch=True, Screenshots={2}, Warmup={3}s, Capture={4}s, Live=v1.3.0 ({5}), TargetDLL={6} ({7}), CenterPose={8}, OutskirtsPose={9}, LS={10}." -f
    $Mode, $(if ($plan.Count -gt 0) { $plan.Key -join '->' } else { 'ReleaseCheck' }),
    $CaptureScreenshots, $WarmupSec, $CaptureSec, $liveV130Hash, (Split-Path -Leaf $targetDll), (Digest $targetDll),
    $(if ($cFound) { 'FOUND' } else { 'MISSING' }), $(if ($oFound) { 'FOUND' } else { 'MISSING' }),
    $(if ($lsRunning) { 'RUNNING' } else { 'OFF' })) -ForegroundColor Green

if ($PreflightOnly -or -not $Run) {
    Write-Host 'Dry preflight complete. To run final v1.4 validation (in elevated PowerShell):'
    Write-Host '  1) Combined A/B (DC + Outskirts + screenshots, LS OFF):'
    Write-Host '     .\scripts\BenchV14Final140.ps1 -Run -CaptureScreenshots'
    Write-Host '  2) Clean Release DLL + optional LSFG 3.1 cadence check:'
    Write-Host '     .\scripts\BenchV14Final140.ps1 -Run -Mode ReleaseCheck -AllowLosslessScaling'
    return
}

if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use elevated PowerShell as the same Windows user.'
}
if (!(Get-Process steam -ErrorAction SilentlyContinue)) { throw 'Start Steam normally first.' }
if ($Mode -eq 'DiagAB' -and -not $cFound) { throw "Missing Dense Center pose: $poseCenter" }
if ($Mode -eq 'DiagAB' -and -not $DenseCenterOnly -and -not $oFound) { throw "Missing Outskirts pose: $poseOutskirts" }

if (-not ('V14BenchWin' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class V14BenchWin {
 [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
 [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint id);
 [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
 static uint Owner(IntPtr h){ uint id; GetWindowThreadProcessId(h, out id); return id; }
 public static bool Active(uint id){ return Owner(GetForegroundWindow()) == id; }
 public static bool F8(){ return GetAsyncKeyState(0x77) < 0; }
}
'@
}

$runId = [guid]::NewGuid().ToString('N').Substring(0, 12)
$out = Join-Path $base $runId
New-Item -ItemType Directory -Force -Path $out, $exportDir | Out-Null

$origDllHash = Digest $dll; $origCfgHash = Digest $cfg; $origCfgText = Get-Content -LiteralPath $cfg -Raw; $origReqHash = 'NONE'
Copy-Item -LiteralPath $dll -Destination (Join-Path $out 'CS1Turbo.dll') -Force
Copy-Item -LiteralPath $cfg -Destination (Join-Path $out 'CS1Turbo_Config.xml') -Force
Check-File (Join-Path $out 'CS1Turbo.dll') $liveV130Hash
Check-File (Join-Path $out 'CS1Turbo_Config.xml') $origCfgHash
if (Test-Path -LiteralPath $benchReqFile) {
    $origReqHash = Digest $benchReqFile
    Copy-Item -LiteralPath $benchReqFile -Destination (Join-Path $out 'CS1Turbo_BenchRequest.json') -Force
    Check-File (Join-Path $out 'CS1Turbo_BenchRequest.json') $origReqHash
}
"$runId $origDllHash $origCfgHash $origReqHash" | Set-Content -LiteralPath $pending -Encoding ASCII
$deployHash = Digest $targetDll
$startupMqf = if ($Mode -eq 'ReleaseCheck') { 3 } else { 2 }

$telProc = $null; $proc = $null; $validationFailed = $false
try {
    Copy-Item -LiteralPath $targetDll -Destination $dll -Force
    Check-File $dll $deployHash
    Set-Content -LiteralPath $cfg -Value (Build-StartupConfigXml $origCfgText $startupMqf) -Encoding UTF8
    foreach ($path in $benchReqFile, $triggerFile, $doneFile) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    }

    $hwOut = Join-Path $out 'hw_telemetry.txt'
    $telProc = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$collector`" -Extended -OutFile `"$hwOut`" -IntervalMs 500 -ProcessName Cities" -WindowStyle Hidden -PassThru
    $launchTime = (Get-Date).AddSeconds(-2)
    $logFile = "$game\Cities_Data\output_log.txt"
    $proc = Start-Process -FilePath "$game\Cities.exe" -WorkingDirectory $game -ArgumentList '-noWorkshop', '-force-d3d11' -PassThru
    $null = $proc.Handle
    Write-Host "Results & backup: $out" -ForegroundColor Cyan
    Write-Host "Cities.exe launched (Mode=$Mode). Load CS1Turbo_Bench_Copy (MaximumQuality + CrispNordic)." -ForegroundColor Yellow

    $readyPattern = if ($Mode -eq 'ReleaseCheck') { 'Loaded simulation data from:' } else { 'RENDER_DIAG: Deep rendering profiler patches installed' }
    $dl = (Get-Date).AddMinutes(10); $loaded = $false
    while ((Get-Date) -lt $dl) {
        if ($proc.HasExited) { throw 'Cities exited during load.' }
        if ((Test-Path -LiteralPath $logFile) -and (Get-Item -LiteralPath $logFile).LastWriteTime -ge $launchTime) {
            $raw = Get-Content -LiteralPath $logFile -Raw -ErrorAction SilentlyContinue
            if ($raw -and $raw -match 'Loaded simulation data from:' -and $raw -match $readyPattern) {
                $loaded = $true; break
            }
        }
        Start-Sleep -Milliseconds 500
    }
    if (!$loaded) { throw "Load timeout or expected startup marker missing ($readyPattern)." }

    if ($Mode -eq 'ReleaseCheck') {
        Write-Host "`n=== CLEAN RELEASE CHECK (NO RENDER_DIAG, MQF=3, RBP=1, TAT=1, BDLC=1) ===" -ForegroundColor Cyan
        Write-Host "Position camera (and toggle LSFG 3.1 ON if testing cadence), then press F8 to capture ${CaptureSec}s." -ForegroundColor Yellow
        [console]::Beep(700, 150); Wait-F8 $proc; [console]::Beep(900, 150)
        for ($i = 0; $i -lt $WarmupSec; $i++) { Assert-CaptureContext $proc 'ReleaseCheck warmup'; Start-Sleep -Seconds 1 }
        $pmCsv = Join-Path $out 'pm_ReleaseCheck.csv'
        $hwCsv = Join-Path $out 'hw_ReleaseCheck.csv'
        $samples = New-Object 'System.Collections.Generic.List[object]'
        $cap = Start-Process -FilePath $pm -ArgumentList "--session_name V14R$runId --process_name Cities.exe --v1_metrics --no_console_stats --timed $CaptureSec --terminate_after_timed --output_file `"$pmCsv`"" -WindowStyle Hidden -PassThru
        try {
            $null = $cap.Handle
            $deadline = (Get-Date).AddSeconds($CaptureSec + 30)
            $nextHwAt = Get-Date; $lastHwWrite = [datetime]::MinValue
            while (!$cap.WaitForExit(250)) {
                Assert-CaptureContext $proc 'ReleaseCheck'
                $now = Get-Date
                if ($now -gt $deadline) { throw 'PresentMon timeout (ReleaseCheck).' }
                if ($now -ge $nextHwAt) {
                    $nextHwAt = $now.AddSeconds(1)
                    $file = Get-Item -LiteralPath $hwOut -ErrorAction SilentlyContinue
                    if ($file -and $file.LastWriteTimeUtc -gt $lastHwWrite) {
                        $sample = Parse-HwExtLine (Get-Content -LiteralPath $hwOut -Raw -ErrorAction SilentlyContinue)
                        if ($sample) { $samples.Add($sample); $lastHwWrite = $file.LastWriteTimeUtc }
                    }
                }
            }
            if ($cap.ExitCode -ne 0) { throw "PresentMon exited $($cap.ExitCode)." }
        } finally {
            if (!$cap.HasExited) { Stop-Process -InputObject $cap -Force -ErrorAction SilentlyContinue; $null = $cap.WaitForExit(5000) }
            $cap.Dispose()
        }
        if ($samples.Count -gt 0) { $samples.ToArray() | Export-Csv -LiteralPath $hwCsv -NoTypeInformation }
        $fm = Measure-Frames @(Get-PresentRows $pmCsv 'Cities.exe' $proc.Id) 'ReleaseCheck_Cities' $CaptureSec
        Write-Host "`n=== ReleaseCheck Cities.exe ===" -ForegroundColor Green
        $fm | Format-Table -AutoSize | Out-Host
        $lsRows = @(Get-PresentRows $pmCsv 'LosslessScaling.exe')
        if ($lsRows.Count -gt 60) {
            $lsFm = Measure-Frames $lsRows 'ReleaseCheck_LSFG' $CaptureSec
            Write-Host "=== ReleaseCheck LosslessScaling.exe (LSFG cadence) ===" -ForegroundColor Green
            $lsFm | Format-Table -AutoSize | Out-Host
        }
        'VALID' | Set-Content -LiteralPath (Join-Path $out 'validation.txt') -Encoding ASCII
    } else {
        Write-Host "`n=== V1.4 FINAL COMBINED A/B (1x F8, monotonic MQF 2 -> 3) ===" -ForegroundColor Cyan
        Write-Host "Press F8 ONCE to run: $($plan.Key -join ' -> ') (${CaptureSec}s each)." -ForegroundColor Yellow
        [console]::Beep(700, 150); Wait-F8 $proc; [console]::Beep(900, 150)

        if ($CaptureScreenshots) {
            Capture-VisualPair $proc $out $poseCenter 'DC'
            if (-not $DenseCenterOnly) { Capture-VisualPair $proc $out $poseOutskirts 'OUT' }
        }

        $resultsByKey = @{}
        foreach ($step in $plan) {
            $optStatus = Set-Arm $step.Mqf $step.Rbp $step.Tat $step.Bdlc
            Write-Host "$($step.Key) [$optStatus] - ${WarmupSec}s warmup, ${CaptureSec}s active 1x capture" -ForegroundColor Cyan
            $null = Send-Trigger ("SNAP_CAMERA " + $step.Pose) -WaitDone
            $startSim = Ensure-Active1x
            if ($startSim.Paused -or $startSim.Speed -ne 1) { throw "$($step.Key) could not enter active 1x simulation." }
            for ($i = 0; $i -lt $WarmupSec; $i++) { Assert-CaptureContext $proc "$($step.Key) warmup"; Start-Sleep -Seconds 1 }
            $startSim = Ensure-Active1x
            if ($startSim.Paused -or $startSim.Speed -ne 1) { throw "$($step.Key) is not running at 1x." }
            Assert-CaptureContext $proc $step.Key
            foreach ($file in "renderdiag_$($step.Key).json", "renderdiag_$($step.Key)_zones.csv") {
                $old = Join-Path $exportDir $file
                if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force }
            }

            $null = Send-Trigger ("START " + $step.Key)
            $pmCsv = Join-Path $out "pm_$($step.Key).csv"
            $hwCsv = Join-Path $out "hw_$($step.Key).csv"
            $samples = New-Object 'System.Collections.Generic.List[object]'
            $cap = Start-Process -FilePath $pm -ArgumentList "--session_name V14F$runId$($step.Key) --process_name Cities.exe --v1_metrics --no_console_stats --timed $CaptureSec --terminate_after_timed --output_file `"$pmCsv`"" -WindowStyle Hidden -PassThru
            try {
                $null = $cap.Handle
                $deadline = (Get-Date).AddSeconds($CaptureSec + 30)
                $nextHwAt = Get-Date; $lastHwWrite = [datetime]::MinValue
                while (!$cap.WaitForExit(250)) {
                    Assert-CaptureContext $proc $step.Key
                    $now = Get-Date
                    if ($now -gt $deadline) { throw "PresentMon timeout ($($step.Key))." }
                    if ($now -ge $nextHwAt) {
                        $nextHwAt = $now.AddSeconds(1)
                        $file = Get-Item -LiteralPath $hwOut -ErrorAction SilentlyContinue
                        if ($file -and $file.LastWriteTimeUtc -gt $lastHwWrite) {
                            $sample = Parse-HwExtLine (Get-Content -LiteralPath $hwOut -Raw -ErrorAction SilentlyContinue)
                            if ($sample) { $samples.Add($sample); $lastHwWrite = $file.LastWriteTimeUtc }
                        }
                    }
                }
                if ($cap.ExitCode -ne 0) { throw "PresentMon exited $($cap.ExitCode) ($($step.Key))." }
            } finally {
                if (!$cap.HasExited) { Stop-Process -InputObject $cap -Force -ErrorAction SilentlyContinue; $null = $cap.WaitForExit(5000) }
                $cap.Dispose()
            }
            $null = Send-Trigger ("STOP " + $step.Key) -WaitDone -TimeoutSec 20
            $endSim = Read-SimState
            if ($endSim.Paused -or $endSim.Speed -ne 1 -or $endSim.Frame -eq $startSim.Frame) { throw "$($step.Key) did not advance simulation at 1x." }
            [pscustomobject]@{ Start = $startSim; End = $endSim; CaptureSec = $CaptureSec } | ConvertTo-Json -Depth 3 |
                Set-Content -LiteralPath (Join-Path $out "sim_$($step.Key).json") -Encoding ASCII
            if ($samples.Count -gt 0) { $samples.ToArray() | Export-Csv -LiteralPath $hwCsv -NoTypeInformation }
            $hwSum = Summarize-HwExtSamples $samples
            $minSamples = [math]::Max(2, [math]::Floor($CaptureSec / 4))
            if (($hwSum.CitiesLocalAvgMB -le 0 -and $hwSum.AdapterDedAvgMB -le 0) -or $hwSum.Samples -lt $minSamples) {
                throw "$($step.Key) - missing/incomplete 13-col VRAM telemetry ($($hwSum.Samples) samples, min=$minSamples)."
            }
            foreach ($file in "renderdiag_$($step.Key).json", "renderdiag_$($step.Key)_zones.csv") {
                Copy-Item -LiteralPath (Join-Path $exportDir $file) -Destination (Join-Path $out $file) -Force
            }
            $dj = Get-Content -LiteralPath (Join-Path $out "renderdiag_$($step.Key).json") -Raw | ConvertFrom-Json
            $errs = @(Get-V14ValidationErrors $step $dj)
            if ($errs.Count -gt 0) {
                $validationFailed = $true
                $msg = "$($step.Key) FAIL-FAST INVALID: " + ($errs -join '; ')
                Add-Content -LiteralPath (Join-Path $out 'validation.txt') -Value $msg
                Write-Host $msg -ForegroundColor Red
            }
            $fm = Measure-Frames @(Get-PresentRows $pmCsv 'Cities.exe' $proc.Id) $step.Key $CaptureSec
            $resultsByKey[$step.Key] = Format-ArmSummary $fm $dj $hwSum
        }

        foreach ($loc in @('DC', 'OUT')) {
            if ($resultsByKey.ContainsKey("${loc}_V13_BASE") -and $resultsByKey.ContainsKey("${loc}_V14_PACING")) {
                $cmp = Show-Comparison "$loc FINAL COMPARISON" $resultsByKey["${loc}_V13_BASE"] $resultsByKey["${loc}_V14_PACING"]
                $cmp | Export-Csv -LiteralPath (Join-Path $out "comparison_$loc.csv") -NoTypeInformation
            }
        }
        if (-not $validationFailed) {
            'VALID' | Set-Content -LiteralPath (Join-Path $out 'validation.txt') -Encoding ASCII
        }
    }

    if (-not $validationFailed) {
        [console]::Beep(1100, 180); [console]::Beep(700, 220)
        Write-Host "`nALL phases complete [VALID]. Quit Cities.exe WITHOUT saving." -ForegroundColor Green
    } else { Write-Host "`nALL phases complete [INVALID]. Quit Cities.exe WITHOUT saving." -ForegroundColor Red }
    $proc.WaitForExit()
    "Cities exit $($proc.ExitCode)" | Set-Content -LiteralPath (Join-Path $out 'exit.txt') -Encoding ASCII
    $proc = $null
} finally {
    if ($telProc -and !$telProc.HasExited) { try { Stop-Process -Id $telProc.Id -Force -ErrorAction SilentlyContinue } catch {} }
    if ($null -ne $proc -and -not $proc.HasExited) {
        Write-Warning "Cities.exe is still running! Close it WITHOUT saving, then run: .\scripts\BenchV14Final140.ps1 -Recover"
    } else { Restore-State; Check-Saves; Write-Host "Save hashes OK. Results: $out" -ForegroundColor Green }
}
if ($validationFailed) { throw "V14 final benchmark FAIL-FAST validation failed. See $out\validation.txt" }
