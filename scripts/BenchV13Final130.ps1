# Single-launch unified-quality final comparison benchmark:
#   v1.2.4 baseline (unified MaximumQuality + CrispNordic, ALL v1.3 opts OFF)
#   vs
#   v1.3 full verified stack (BPC+TI+ALLSRC+NLC+NNO+VLI+BLI, SSC=0)
# Runs Dense Center AND Outskirts in ONE Cities.exe launch (or -DenseCenterOnly).
# Captures frozen-tick Day & Night PNGs + exact MAD VisualDiff per location.
# Reports BOTH complete unfiltered metrics AND GC-separated metrics + VRAM + draw submissions.
# With no arguments or -PreflightOnly, runs read-only preflight.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [switch]$PreflightOnly,
    [switch]$DenseCenterOnly,
    [switch]$CaptureScreenshots,
    [ValidateRange(0, 3600)][int]$WarmupSec = 10,
    [ValidateRange(3, 3600)][int]$CaptureSec = 30
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\V13FinalAB'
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

$allowedLiveHashes = @(
    '693C373D74723C83581291A95BA53D5A40D2F63A5FE409F2122468DD1C698EEE', # v1.2.3 RC
    'EB2D16DE89B08C3083FC7EC2229B30FA015EEB1F3C435152D0F80FD373EE961C'  # v1.2.4
)
$diagDll = Join-Path $root 'build\v13-diag\RENDER_DIAG\CS1Turbo.dll'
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
function Build-StartupConfigXml([string]$sourceXmlText) {
    [xml]$doc = $sourceXmlText
    $rootNode = $doc.TurboConfig
    if ($null -eq $rootNode) { throw 'Invalid CS1Turbo_Config.xml: missing <TurboConfig> root.' }
    # Unified zero-compromise v1.2.4/v1.3 MaximumQuality + CrispNordic quality baseline
    Set-XmlElement $doc $rootNode 'ConfigVersion' '4'
    Set-XmlElement $doc $rootNode 'Enabled' 'true'
    Set-XmlElement $doc $rootNode 'SafeMode' 'false'
    Set-XmlElement $doc $rootNode 'Profile' 'MaximumQuality'
    Set-XmlElement $doc $rootNode 'VisualPreset' 'CrispNordic'
    Set-XmlElement $doc $rootNode 'EnableRealisticLighting' 'true'
    Set-XmlElement $doc $rootNode 'EnableCleanFog' 'true'
    Set-XmlElement $doc $rootNode 'EnableShadowBloomPolish' 'true'
    Set-XmlElement $doc $rootNode 'EnableAdaptiveQuality' 'false'
    Set-XmlElement $doc $rootNode 'EnableDynamicResolution' 'false'
    Set-XmlElement $doc $rootNode 'EnableVramSaver' 'false'
    Set-XmlElement $doc $rootNode 'EnableHighProcessPriority' 'false'
    Set-XmlElement $doc $rootNode 'EnableSmartShadows' 'false'
    Set-XmlElement $doc $rootNode 'EnableLayerCulling' 'false'
    Set-XmlElement $doc $rootNode 'EnableFarClipTrim' 'false'
    Set-XmlElement $doc $rootNode 'EnablePixelLightTuning' 'false'
    Set-XmlElement $doc $rootNode 'DisableRealtimeReflectionProbes' 'false'
    Set-XmlElement $doc $rootNode 'DisableSoftVegetation' 'false'
    Set-XmlElement $doc $rootNode 'CapShadowResolutionHigh' 'false'
    Set-XmlElement $doc $rootNode 'EnableLodTuning' 'false'
    Set-XmlElement $doc $rootNode 'EnablePostFxTrim' 'false'
    Set-XmlElement $doc $rootNode 'DisableTiltShift' 'false'
    Set-XmlElement $doc $rootNode 'DisableFilmGrain' 'false'
    Set-XmlElement $doc $rootNode 'DisableSoftParticles' 'false'
    # Explicit MaximumQuality + CrispNordic + Phase-A-OFF values so prior config cannot leak
    Set-XmlElement $doc $rootNode 'ShadowCascades' '4'
    Set-XmlElement $doc $rootNode 'UnityLodBias' '2.0'
    Set-XmlElement $doc $rootNode 'BuildingLodMultiplier' '1.0'
    Set-XmlElement $doc $rootNode 'TreeLodMultiplier' '1.0'
    Set-XmlElement $doc $rootNode 'PropLodMultiplier' '1.0'
    Set-XmlElement $doc $rootNode 'PropMaxDistanceMultiplier' '1.0'
    Set-XmlElement $doc $rootNode 'VehicleLodMultiplier' '1.0'
    Set-XmlElement $doc $rootNode 'EnableCpuNameThrottle' 'true'
    Set-XmlElement $doc $rootNode 'NameUpdateIntervalSec' '0.2'
    Set-XmlElement $doc $rootNode 'EnableChirpThrottle' 'true'
    Set-XmlElement $doc $rootNode 'EnableSceneTransitionGc' 'true'
    Set-XmlElement $doc $rootNode 'EnablePcieUploadTuning' 'true'
    Set-XmlElement $doc $rootNode 'AsyncUploadBufferSizeMB' '32'
    Set-XmlElement $doc $rootNode 'AsyncUploadTimeSliceMs' '2'
    Set-XmlElement $doc $rootNode 'MaxQueuedFrames' '2'
    Set-XmlElement $doc $rootNode 'VisualExposureMult' '0.74'
    Set-XmlElement $doc $rootNode 'VisualSunMult' '0.80'
    Set-XmlElement $doc $rootNode 'VisualShadowStrength' '0.80'
    Set-XmlElement $doc $rootNode 'VisualFogScale' '0.18'
    Set-XmlElement $doc $rootNode 'VisualDayBloom' '0.01'
    Set-XmlElement $doc $rootNode 'VisualNightBloom' '0.15'
    Set-XmlElement $doc $rootNode 'EnableUiGcReduction' 'false'
    Set-XmlElement $doc $rootNode 'EnableFastFrustumCull' 'false'
    Set-XmlElement $doc $rootNode 'EnableTreeAtlasThrottle' 'false'
    # Install verified v1.3 patches once at startup; toggle cleanly via SET_OPT in memory.
    Set-XmlElement $doc $rootNode 'EnableBuildingPropsCache' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancer' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancerLod' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancerAllSources' 'true'
    Set-XmlElement $doc $rootNode 'EnableSelectiveShadowCaster' 'false'
    Set-XmlElement $doc $rootNode 'EnableNetLaneCache' 'true'
    Set-XmlElement $doc $rootNode 'EnableNetNameOverlayCull' 'true'
    Set-XmlElement $doc $rootNode 'EnableVehicleLodInstancer' 'true'
    Set-XmlElement $doc $rootNode 'EnableBuildingLodInstancer' 'true'
    return $doc.OuterXml
}
function Format-SetOptTrigger([bool]$v13On) {
    if ($v13On) { return 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1 BLI=1' }
    return 'SET_OPT BPC=0 TI=0 ALLSRC=0 SSC=0 NLC=0 NNO=0 VLI=0 BLI=0'
}
function Get-ManagerMetric($dj, [string]$mgrName, [string]$field) {
    if ($null -eq $dj -or $null -eq $dj.draw_call_data_snapshot -or $null -eq $dj.draw_call_data_snapshot.managers) { return 0 }
    $m = $dj.draw_call_data_snapshot.managers | Where-Object { $_.name -eq $mgrName } | Select-Object -First 1
    if ($null -eq $m -or $null -eq $m.PSObject.Properties[$field]) { return 0 }
    return [int]$m.$field
}
function Get-ZoneMetric($dj, [string]$zoneName, [string]$field) {
    if ($null -eq $dj -or $null -eq $dj.zones) { return 0.0 }
    $z = $dj.zones | Where-Object { $_.zone -eq $zoneName } | Select-Object -First 1
    if ($null -eq $z -or $null -eq $z.PSObject.Properties[$field]) { return 0.0 }
    return [math]::Round((Parse-Num $z.$field), 4)
}
function Get-FinalValidationErrors($baseJson, $v13Json, [string]$locKey) {
    $errs = New-Object 'System.Collections.Generic.List[string]'
    foreach ($sec in 'tree_instancer', 'vehicle_lod_instancer', 'building_lod_instancer', 'building_props_cache', 'net_lane_cache', 'net_name_cull', 'selective_shadow_caster') {
        if ($baseJson.PSObject.Properties[$sec] -and $null -ne $baseJson.$sec -and [bool]$baseJson.$sec.enabled) {
            $errs.Add("${locKey}_V124_BASE: $sec.enabled != false")
        }
    }
    foreach ($pair in @(
        @{ Name = 'tree_instancer'; InstExpr = 'both' },
        @{ Name = 'vehicle_lod_instancer'; InstExpr = 'lod' },
        @{ Name = 'building_lod_instancer'; InstExpr = 'lod' }
    )) {
        $n = $pair.Name
        if (-not $v13Json.PSObject.Properties[$n] -or $null -eq $v13Json.$n) { $errs.Add("${locKey}_V13: missing $n"); continue }
        $o = $v13Json.$n
        if ("$($o.backend)".Trim() -ne 'Indirect') { $errs.Add("${locKey}_V13: $n backend='$($o.backend)' (expected Indirect)") }
        if (-not [bool]$o.enabled) { $errs.Add("${locKey}_V13: $n enabled != true") }
        if ([bool]$o.tripped) { $errs.Add("${locKey}_V13: $n tripped == true") }
        if ($o.PSObject.Properties['flush_errors'] -and [long]$o.flush_errors -gt 0) { $errs.Add("${locKey}_V13: $n flush_errors=$($o.flush_errors)") }
        $cnt = if ($pair.InstExpr -eq 'both') { [int]$o.near_instances + [int]$o.lod_instances } else { [int]$o.lod_instances }
        if ($cnt -le 0) { $errs.Add("${locKey}_V13: $n processed 0 instances") }
    }
    foreach ($sec in 'building_props_cache', 'net_lane_cache', 'net_name_cull') {
        if ($v13Json.PSObject.Properties[$sec] -and $null -ne $v13Json.$sec) {
            if (-not [bool]$v13Json.$sec.enabled) { $errs.Add("${locKey}_V13: $sec enabled != true") }
            if ($v13Json.$sec.PSObject.Properties['tripped'] -and [bool]$v13Json.$sec.tripped) { $errs.Add("${locKey}_V13: $sec tripped == true") }
        } else { $errs.Add("${locKey}_V13: missing $sec") }
    }
    if ($v13Json.PSObject.Properties['selective_shadow_caster'] -and $null -ne $v13Json.selective_shadow_caster -and [bool]$v13Json.selective_shadow_caster.enabled) {
        $errs.Add("${locKey}_V13: selective_shadow_caster.enabled != false")
    }
    return $errs.ToArray()
}
function Send-Trigger([string]$cmd, [int]$timeoutSec = 20, [switch]$WaitDone) {
    if ($WaitDone -and (Test-Path -LiteralPath $doneFile)) { Remove-Item -LiteralPath $doneFile -Force -ErrorAction SilentlyContinue }
    Set-Content -LiteralPath $triggerFile -Value $cmd.Trim() -Encoding ASCII
    $dl = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $dl) {
        if ($WaitDone) {
            if (Test-Path -LiteralPath $doneFile) {
                $r = (Get-Content -LiteralPath $doneFile -Raw -ErrorAction SilentlyContinue)
                if ($r -and $r.Trim().Length -gt 0) { return $r.Trim() }
            }
        } else {
            if (-not (Test-Path -LiteralPath $triggerFile)) { return 'ACK' }
        }
        Start-Sleep -Milliseconds 120
    }
    throw "Trigger timeout: $cmd"
}
function Set-Arm([bool]$v13On) {
    $reply = Send-Trigger (Format-SetOptTrigger $v13On) -WaitDone
    $eB = if ($v13On) { '1' } else { '0' }
    $eT = if ($v13On) { '2' } else { '0' }
    if ($reply -notmatch "(^| )BPC=$eB( |$)" -or
        $reply -notmatch "(^| )TI=$eT( |$)" -or
        $reply -notmatch "(^| )ALLSRC=$eB( |$)" -or
        $reply -notmatch '(^| )SSC=0( |$)' -or
        $reply -notmatch "(^| )NLC=$eB( |$)" -or
        $reply -notmatch "(^| )NNO=$eB( |$)" -or
        $reply -notmatch "(^| )VLI=$eB( |$)" -or
        $reply -notmatch "(^| )BLI=$eB( |$)") {
        throw "SET_OPT mismatch: $reply"
    }
    if ($v13On -and ($reply -notmatch '(^| )TI_BACKEND=Indirect( |$)' -or $reply -notmatch '(^| )VLI_BACKEND=Indirect( |$)' -or $reply -notmatch '(^| )BLI_BACKEND=Indirect( |$)')) {
        throw "One or more instancers not on Indirect backend: $reply"
    }
    return $reply
}
function Read-SimState {
    $reply = Send-Trigger 'GET_SIM_STATE' -WaitDone
    if ($reply -notmatch 'PAUSED=(?<p>[01])\s+SPEED=(?<s>\d+)\s+FRAME=(?<f>\d+)') { throw "Unexpected GET_SIM_STATE: $reply" }
    [pscustomobject]@{ Paused = ($Matches.p -eq '1'); Speed = [int]$Matches.s; Frame = [uint32]$Matches.f }
}
function Assert-FrozenFrame([uint32]$frame) {
    $s = Read-SimState
    if (!$s.Paused -or $s.Frame -ne $frame) { throw "Screenshot tick changed ($frame -> $($s.Frame))." }
}
function Parse-HwExtLine([string]$line) {
    if (-not $line -or $line -notmatch ',') { return $null }
    $p = $line.Trim().Split(',')
    if ($p.Count -ne 13) { return $null }
    [pscustomobject]@{
        CpuPct = Parse-Num $p[0]; CpuMaxPct = Parse-Num $p[1]
        CitiesGpu3dPct = Parse-Num $p[2]; CitiesGpuCopyPct = Parse-Num $p[3]
        CitiesGpuCompPct = Parse-Num $p[4]; AdapterGpuCopyPct = Parse-Num $p[5]
        AdapterDedMB = Parse-Num $p[6]; AdapterSharedMB = Parse-Num $p[7]
        CitiesLocalMB = Parse-Num $p[8]; CitiesNonLocalMB = Parse-Num $p[9]
        CitiesDedMB = Parse-Num $p[10]; CitiesSharedMB = Parse-Num $p[11]; CitiesCommitMB = Parse-Num $p[12]
    }
}
function Summarize-HwExtSamples($samples) {
    $arr = @()
    if ($null -ne $samples) { foreach ($x in $samples) { if ($null -ne $x) { $arr += $x } } }
    if ($arr.Count -eq 0) {
        return [pscustomobject]@{ Samples = 0; AdapterDedAvgMB = -1.0; CitiesLocalAvgMB = -1.0; CitiesEvictedAvgMB = -1.0; CitiesSharedAvgMB = -1.0; CitiesCopyMaxPct = -1.0 }
    }
    $adDed = @(); $cLoc = @(); $cEv = @(); $cShd = @(); $cCpy = @()
    foreach ($s in $arr) {
        $lv = Parse-Num $s.CitiesLocalMB; $dv = Parse-Num $s.CitiesDedMB
        $adDed += (Parse-Num $s.AdapterDedMB)
        $cLoc += $lv
        $cEv += $(if ($dv -gt $lv) { $dv - $lv } else { 0.0 })
        $cShd += (Parse-Num $s.CitiesSharedMB)
        $cCpy += (Parse-Num $s.CitiesGpuCopyPct)
    }
    [pscustomobject]@{
        Samples = $arr.Count
        AdapterDedAvgMB = [math]::Round(($adDed | Measure-Object -Average).Average, 1)
        CitiesLocalAvgMB = [math]::Round(($cLoc | Measure-Object -Average).Average, 1)
        CitiesEvictedAvgMB = [math]::Round(($cEv | Measure-Object -Average).Average, 1)
        CitiesSharedAvgMB = [math]::Round(($cShd | Measure-Object -Average).Average, 1)
        CitiesCopyMaxPct = [math]::Round(($cCpy | Measure-Object -Maximum).Maximum, 1)
    }
}
function Measure-ImageMad([string]$pathA, [string]$pathB) {
    Add-Type -AssemblyName System.Drawing
    if (-not ('V13FinalImageDiff' -as [type])) {
        Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class V13FinalImageDiff {
 public static double Measure(Bitmap a, Bitmap b) {
  if (a.Width != b.Width || a.Height != b.Height) throw new ArgumentException("Screenshot dimensions differ.");
  Rectangle r = new Rectangle(0, 0, a.Width, a.Height);
  BitmapData da = a.LockBits(r, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
  try {
   BitmapData db = b.LockBits(r, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
   try {
    byte[] ra = new byte[a.Width * 4], rb = new byte[b.Width * 4]; long sum = 0;
    for (int y = 0; y < a.Height; y++) {
     Marshal.Copy(new IntPtr(da.Scan0.ToInt64() + (long)y * da.Stride), ra, 0, ra.Length);
     Marshal.Copy(new IntPtr(db.Scan0.ToInt64() + (long)y * db.Stride), rb, 0, rb.Length);
     for (int x = 0; x < ra.Length; x += 4) for (int c = 0; c < 3; c++) sum += Math.Abs((int)ra[x+c] - rb[x+c]);
    }
    return (double)sum / (3.0 * a.Width * a.Height);
   } finally { b.UnlockBits(db); }
  } finally { a.UnlockBits(da); }
 }
}
'@
    }
    $a = [Drawing.Bitmap]::FromFile($pathA); $b = $null
    try { $b = [Drawing.Bitmap]::FromFile($pathB); return [V13FinalImageDiff]::Measure($a, $b) }
    finally { $a.Dispose(); if ($null -ne $b) { $b.Dispose() } }
}
function Measure-FinalFrames($rows, [string]$label, [int]$targetSec, $dj) {
    $groups = @($rows | Group-Object SwapChainAddress | Sort-Object Count -Descending)
    if (!$groups.Count -or !$groups[0].Name -or ($groups.Count -gt 1 -and $groups[1].Count -gt 0.1 * $groups[0].Count)) {
        throw "$label - ambiguous swap chains"
    }
    $ci = [cultureinfo]::InvariantCulture
    $vals = New-Object 'System.Collections.Generic.List[double]'
    $gpuA = New-Object 'System.Collections.Generic.List[double]'
    $gpuSpan = New-Object 'System.Collections.Generic.List[double]'
    $apiVals = New-Object 'System.Collections.Generic.List[double]'
    foreach ($r in $groups[0].Group) {
        $v = [double]::Parse($r.MsBetweenPresents, $ci)
        if ($v -gt 0 -and $v -lt 60000) {
            $vals.Add($v)
            if ($r.PSObject.Properties['msGPUActive'] -and $r.msGPUActive) { $gpuA.Add([double]::Parse($r.msGPUActive, $ci)) }
            if ($r.PSObject.Properties['msGPULatency'] -and $r.msGPULatency) { $gpuSpan.Add([double]::Parse($r.msGPULatency, $ci)) }
            if ($r.PSObject.Properties['msInPresentAPI'] -and $r.msInPresentAPI) { $apiVals.Add([double]::Parse($r.msInPresentAPI, $ci)) }
        }
    }
    $n = $vals.Count
    $arr = $vals.ToArray()
    $sum = ($arr | Measure-Object -Sum).Sum
    if ($n -lt 60 -or $sum -lt (($targetSec - 2) * 1000) -or $sum -gt (($targetSec + 2) * 1000)) {
        throw "$label - incomplete capture ($sum ms; expected $targetSec s)"
    }
    # Heuristic GC-excluded FPS: drop up to (gen0_delta + gen2_delta) largest >100 ms frames.
    # Unfiltered FPS/FT/P99/Low1/Low01 are always reported alongside FpsNoGc.
    $gcCount = 0
    if ($dj -and $dj.PSObject.Properties['gc_collections'] -and $dj.gc_collections) {
        $gcCount = [int]$dj.gc_collections.gen0_delta
        if ($dj.gc_collections.PSObject.Properties['gen2_delta']) { $gcCount += [int]$dj.gc_collections.gen2_delta }
    }
    $sorted = [double[]]$arr.Clone()
    [Array]::Sort($sorted)
    $noGcN = $n
    $noGcSum = $sum
    $dropped = 0
    while ($dropped -lt $gcCount -and $noGcN -gt 0 -and $sorted[$noGcN - 1] -gt 100.0) {
        $noGcSum -= $sorted[$noGcN - 1]
        $noGcN--
        $dropped++
    }
    function Low([double]$q) {
        $k = [math]::Ceiling($n * $q); $t = 0.0
        for ($j = 1; $j -le $k; $j++) { $t += $sorted[$n - $j] }
        [math]::Round(1000 * $k / $t, 2)
    }
    $gAct = if ($gpuA.Count) { ($gpuA.ToArray() | Measure-Object -Average).Average } else { 0.0 }
    $gSpn = if ($gpuSpan.Count) { ($gpuSpan.ToArray() | Measure-Object -Average).Average } else { $sum / $n }
    $pApi = if ($apiVals.Count) { ($apiVals.ToArray() | Measure-Object -Average).Average } else { 0.0 }
    [pscustomobject]@{
        Arm = $label
        FPS = [math]::Round(1000 * $n / $sum, 2)
        FpsNoGc = if ($noGcN -gt 0) { [math]::Round(1000 * $noGcN / $noGcSum, 2) } else { 0.0 }
        FrameTimeMs = [math]::Round($sum / $n, 2)
        P50ms = [math]::Round($sorted[[math]::Ceiling($n * 0.50) - 1], 2)
        P99ms = [math]::Round($sorted[[math]::Ceiling($n * 0.99) - 1], 2)
        P999ms = [math]::Round($sorted[[math]::Ceiling($n * 0.999) - 1], 2)
        Low1 = Low 0.01
        Low01 = Low 0.001
        Over33 = @($arr | Where-Object { $_ -gt (1000.0 / 30.0) }).Count
        GpuActiveMs = [math]::Round($gAct, 2)
        GpuSpanMs = [math]::Round($gSpn, 2)
        GpuBubbleMs = [math]::Round([math]::Max(0.0, ($sum / $n) - $gAct), 2)
        PresentApiMs = [math]::Round($pApi, 2)
    }
}
function Format-FinalSummary($fm, $dj, $hw) {
    $gc = if ($dj.PSObject.Properties['gc_collections']) { $dj.gc_collections } else { $null }
    $osSum = if ($dj.PSObject.Properties['os_threads_summary']) { $dj.os_threads_summary } else { $null }
    $sp0 = $null
    if ($dj.PSObject.Properties['top_frame_spikes'] -and $null -ne $dj.top_frame_spikes) {
        $spArr = @($dj.top_frame_spikes)
        if ($spArr.Count -gt 0) { $sp0 = $spArr[0] }
    }
    [pscustomobject]@{
        Arm = $fm.Arm
        FPS = $fm.FPS; FpsNoGc = $fm.FpsNoGc; FrameTimeMs = $fm.FrameTimeMs
        P50ms = $fm.P50ms; P99ms = $fm.P99ms; P999ms = $fm.P999ms
        Low1 = $fm.Low1; Low01 = $fm.Low01; Over33 = $fm.Over33
        GpuActiveMs = $fm.GpuActiveMs; GpuSpanMs = $fm.GpuSpanMs; GpuBubbleMs = $fm.GpuBubbleMs; PresentApiMs = $fm.PresentApiMs
        MainCpuCyclesM = [math]::Round((Parse-Num $dj.main_thread_cycles_frame) / 1e6, 2)
        MainCpuExecMs = [math]::Round((Parse-Num $dj.main_thread_cpu_total_ms_frame), 2)
        OsNonMainCpuMs = if ($osSum) { [math]::Round((Parse-Num $osSum.non_main_cpu_ms_frame), 2) } else { 0.0 }
        CameraMainMs = Get-ZoneMetric $dj 'Camera.main(PreCull..Post)' 'excl_avg_ms'
        RealSubmissions = [int]$dj.draw_call_data_snapshot.total_real_submissions
        TreeRealSubmissions = Get-ManagerMetric $dj 'TreeManager' 'real_submissions'
        VehRealSubmissions = Get-ManagerMetric $dj 'VehicleManager' 'real_submissions'
        BldRealSubmissions = Get-ManagerMetric $dj 'BuildingManager' 'real_submissions'
        NetRealSubmissions = Get-ManagerMetric $dj 'NetManager' 'real_submissions'
        GcGen0Delta = if ($gc) { [int]$gc.gen0_delta } else { -1 }
        TopSpikeMs = if ($sp0) { [math]::Round((Parse-Num $sp0.wall_ms), 2) } else { 0.0 }
        AdapterDedAvgMB = if ($hw) { $hw.AdapterDedAvgMB } else { -1.0 }
        CitiesLocalAvgMB = if ($hw) { $hw.CitiesLocalAvgMB } else { -1.0 }
        CitiesEvictedAvgMB = if ($hw) { $hw.CitiesEvictedAvgMB } else { -1.0 }
        CitiesSharedAvgMB = if ($hw) { $hw.CitiesSharedAvgMB } else { -1.0 }
        CitiesCopyMaxPct = if ($hw) { $hw.CitiesCopyMaxPct } else { -1.0 }
    }
}
function Compare-Final($baseS, $v13S) {
    $metrics = @(
        'FPS','FpsNoGc','FrameTimeMs','P50ms','P99ms','P999ms','Low1','Low01','Over33',
        'GpuActiveMs','GpuSpanMs','GpuBubbleMs','PresentApiMs',
        'MainCpuCyclesM','MainCpuExecMs','OsNonMainCpuMs','CameraMainMs',
        'RealSubmissions','TreeRealSubmissions','VehRealSubmissions','BldRealSubmissions','NetRealSubmissions',
        'GcGen0Delta','TopSpikeMs','AdapterDedAvgMB','CitiesLocalAvgMB','CitiesEvictedAvgMB','CitiesSharedAvgMB','CitiesCopyMaxPct'
    )
    foreach ($m in $metrics) {
        $b = Parse-Num $baseS.$m; $v = Parse-Num $v13S.$m
        $d = [math]::Round($v - $b, 4)
        $pct = if ([math]::Abs($b) -gt 1e-6) { [math]::Round(100.0 * $d / $b, 1) } else { 0.0 }
        [pscustomobject]@{ Metric = $m; V124_BASE = $b; V13_FULL = $v; Delta = $d; Pct = $pct }
    }
}
function Restore-State {
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No V13FinalAB recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe WITHOUT saving before recovery.' }
    $parts = (Get-Content -LiteralPath $pending -Raw).Trim().Split(' ')
    if ($parts.Count -lt 4) { throw 'Invalid V13FinalAB recovery journal.' }
    $runId = $parts[0]; $expDll = $parts[1]; $expCfg = $parts[2]; $expReq = $parts[3]
    $bakDir = Join-Path $base $runId
    Check-File (Join-Path $bakDir 'CS1Turbo.dll') $expDll
    Check-File (Join-Path $bakDir 'CS1Turbo_Config.xml') $expCfg
    Copy-Item -LiteralPath (Join-Path $bakDir 'CS1Turbo.dll') -Destination $dll -Force
    Check-File $dll $expDll
    Copy-Item -LiteralPath (Join-Path $bakDir 'CS1Turbo_Config.xml') -Destination $cfg -Force
    Check-File $cfg $expCfg
    if ($expReq -eq 'NONE') {
        if (Test-Path -LiteralPath $benchReqFile) { Remove-Item -LiteralPath $benchReqFile -Force -ErrorAction SilentlyContinue }
    } else {
        Check-File (Join-Path $bakDir 'CS1Turbo_BenchRequest.json') $expReq
        Copy-Item -LiteralPath (Join-Path $bakDir 'CS1Turbo_BenchRequest.json') -Destination $benchReqFile -Force
        Check-File $benchReqFile $expReq
    }
    Remove-Item -LiteralPath $pending -Force
    Remove-Item -LiteralPath $triggerFile, $doneFile -Force -ErrorAction SilentlyContinue
    Write-Host "Original DLL ($expDll), CS1Turbo_Config.xml, and BenchRequest restored and verified." -ForegroundColor Green
}

if ($SelfTest) {
    $xml = Build-StartupConfigXml '<TurboConfig><Enabled>false</Enabled><SafeMode>true</SafeMode><CompatAcme>true</CompatAcme></TurboConfig>'
    [xml]$doc = $xml
    if ($doc.TurboConfig.ConfigVersion -ne '4' -or $doc.TurboConfig.Profile -ne 'MaximumQuality' -or $doc.TurboConfig.VisualPreset -ne 'CrispNordic' -or
        $doc.TurboConfig.ShadowCascades -ne '4' -or $doc.TurboConfig.UnityLodBias -ne '2.0' -or $doc.TurboConfig.EnableUiGcReduction -ne 'false' -or
        $doc.TurboConfig.EnableFastFrustumCull -ne 'false' -or $doc.TurboConfig.EnableTreeAtlasThrottle -ne 'false' -or
        $doc.TurboConfig.VisualExposureMult -ne '0.74' -or $doc.TurboConfig.EnableSmartShadows -ne 'false' -or
        $doc.TurboConfig.EnableBuildingLodInstancer -ne 'true' -or $doc.TurboConfig.EnableSelectiveShadowCaster -ne 'false' -or $doc.TurboConfig.CompatAcme -ne 'true') {
        throw 'Build-StartupConfigXml self-test failed'
    }
    if ((Format-SetOptTrigger $false) -ne 'SET_OPT BPC=0 TI=0 ALLSRC=0 SSC=0 NLC=0 NNO=0 VLI=0 BLI=0') { throw 'BASE trigger mismatch' }
    if ((Format-SetOptTrigger $true) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1 BLI=1') { throw 'V13 trigger mismatch' }
    if ((Parse-Num '38,98') -ne 38.98) { throw 'Czech-comma Parse-Num failed' }
    $hwOk = Parse-HwExtLine '30,60,65,0,0,0,3845,650,2100,50,2390,50,4000'
    $hwEmpty = New-Object 'System.Collections.Generic.List[object]'
    if ((Summarize-HwExtSamples $hwEmpty).Samples -ne 0 -or (Summarize-HwExtSamples @($hwOk)).CitiesEvictedAvgMB -ne 290.0) { throw 'HW summary self-test failed' }
    $mkJ = { param($on, $be)
        [pscustomobject]@{
            main_thread_cycles_frame = 90000000; main_thread_cpu_total_ms_frame = 6.5
            os_threads_summary = [pscustomobject]@{ non_main_cpu_ms_frame = 21.0 }
            zones = @([pscustomobject]@{ zone = 'Camera.main(PreCull..Post)'; excl_avg_ms = 6.2 })
            draw_call_data_snapshot = [pscustomobject]@{ total_real_submissions = 1200; managers = @(
                [pscustomobject]@{ name = 'TreeManager'; real_submissions = 15 },
                [pscustomobject]@{ name = 'VehicleManager'; real_submissions = 66 },
                [pscustomobject]@{ name = 'BuildingManager'; real_submissions = 305 },
                [pscustomobject]@{ name = 'NetManager'; real_submissions = 299 }
            )}
            tree_instancer = [pscustomobject]@{ enabled = $on; backend = $be; near_instances = $(if ($on) { 90 } else { 0 }); lod_instances = $(if ($on) { 2600 } else { 0 }); tripped = $false; flush_errors = 0 }
            vehicle_lod_instancer = [pscustomobject]@{ enabled = $on; backend = $be; lod_instances = $(if ($on) { 900 } else { 0 }); tripped = $false; flush_errors = 0 }
            building_lod_instancer = [pscustomobject]@{ enabled = $on; backend = $be; lod_instances = $(if ($on) { 876 } else { 0 }); tripped = $false; flush_errors = 0 }
            building_props_cache = [pscustomobject]@{ enabled = $on; tripped = $false }
            net_lane_cache = [pscustomobject]@{ enabled = $on }
            net_name_cull = [pscustomobject]@{ enabled = $on }
            gc_collections = [pscustomobject]@{ gen0_delta = 1 }
            top_frame_spikes = @([pscustomobject]@{ wall_ms = 150.0 })
        }
    }
    $jB = & $mkJ $false 'Indirect'; $jV = & $mkJ $true 'Indirect'; $jBad = & $mkJ $true 'None'
    if ((Get-FinalValidationErrors $jB $jV 'DC').Count -ne 0) { throw 'Valid DC pair rejected' }
    if ((Get-FinalValidationErrors $jB $jBad 'DC').Count -lt 3) { throw 'backend=None must fail validation' }
    $rows = 1..1000 | ForEach-Object { [pscustomobject]@{ SwapChainAddress = 'A'; MsBetweenPresents = '30.0'; msGPUActive = '18.0'; msGPULatency = '29.8'; msInPresentAPI = '0.7' } }
    $fm = Measure-FinalFrames $rows 'DC_V13' 30 $jV
    $sV = Format-FinalSummary $fm $jV (Summarize-HwExtSamples @($hwOk))
    if (@(Compare-Final $sV $sV).Count -lt 25) { throw 'Compare-Final count too small' }
    Write-Output 'BenchV13Final130 SelfTest: PASS'
    return
}

if ($Recover) { Restore-State; Check-Saves; return }
if (Test-Path -LiteralPath $pending) { throw 'Pending V13FinalAB recovery exists. Run -Recover first.' }
if (Get-Process -Name 'Cities', 'LosslessScaling*' -ErrorAction SilentlyContinue) {
    throw 'Close Cities and Lossless Scaling (including tray) first.'
}
foreach ($p in 'Quick120','FastFrustumAB','ShadowAB','BuildingLodAB','RenderDiag130','BuildingPropsAB','TreeInstancerAB','TreeInstancerSmoke','CombinedAB','ShadowCasterAB','NetVramDiag130','NetOptAB','VehicleLodSmoke','VehicleLodAB','BuildingLodSmoke','BuildingLodInstancerAB') {
    if (Test-Path -LiteralPath (Join-Path $root "benchmarks\backup\$p\pending.txt")) { throw "Pending $p recovery exists." }
}
$mods = @(Get-ChildItem (Join-Path $local 'Addons\Mods') -Filter CS1Turbo.dll -File -Recurse)
if ($mods.Count -ne 1 -or $mods[0].FullName -ne $dll) { throw 'Ambiguous local CS1Turbo.dll installation.' }
$liveHash = Digest $dll
if ($liveHash -notin $allowedLiveHashes) { throw "Unexpected live CS1Turbo.dll SHA256: $liveHash" }
if (-not (Test-Path -LiteralPath $diagDll)) { throw "Missing RENDER_DIAG DLL: $diagDll" }
Check-File $pm $pmHash
if (-not (Test-Path -LiteralPath $collector)) { throw "Missing collector: $collector" }
Check-Saves
$cFound = Test-Path -LiteralPath $poseCenter
$oFound = Test-Path -LiteralPath $poseOutskirts
$diagHash = Digest $diagDll
$liveLabel = if ($liveHash -eq $allowedLiveHashes[0]) { 'v1.2.3 RC' } else { 'v1.2.4' }
Write-Host "Preflight OK [V13FinalAB]. SingleLaunch=True, DenseCenterOnly=$($DenseCenterOnly.IsPresent), Screenshots=$($CaptureScreenshots.IsPresent), Warmup=${WarmupSec}s, Capture=${CaptureSec}s, Live=$liveLabel ($liveHash), DiagDLL=$diagHash, CenterPose=$(if($cFound){'FOUND'}else{'MISSING'}), OutskirtsPose=$(if($oFound){'FOUND'}else{'NEW'}), LS=OFF." -ForegroundColor Green

if ($PreflightOnly -or -not $Run) {
    Write-Host 'Read-only preflight complete. To run live unified-quality benchmark (elevated PowerShell):'
    Write-Host '  .\scripts\BenchV13Final130.ps1 -Run -CaptureScreenshots'
    return
}

if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use elevated PowerShell as the same Windows user.'
}
if (!(Get-Process steam -ErrorAction SilentlyContinue)) { throw 'Start Steam normally first.' }
if (-not $cFound) { throw "Missing Dense Center pose: $poseCenter" }

if (-not ('V13FinalWin' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class V13FinalWin {
 [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
 [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint id);
 [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
 static uint Owner(IntPtr h){ uint id; GetWindowThreadProcessId(h, out id); return id; }
 public static bool Active(uint id){ return Owner(GetForegroundWindow()) == id; }
 public static bool F8(){ return GetAsyncKeyState(0x77) < 0; }
}
'@
}
function Wait-F8($cities) {
    $rel = $false; $dl = (Get-Date).AddMinutes(15)
    while ((Get-Date) -lt $dl) {
        if ($cities.HasExited) { throw 'Cities closed before F8.' }
        if (Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during benchmark.' }
        $d = [V13FinalWin]::F8(); if (!$d) { $rel = $true }
        if ($rel -and $d -and [V13FinalWin]::Active([uint32]$cities.Id)) { return }
        Start-Sleep -Milliseconds 80
    }
    throw 'F8 timeout.'
}
function Assert-Ctx($cities, [string]$label) {
    if ($cities.HasExited) { throw "Cities exited during $label." }
    if (![V13FinalWin]::Active([uint32]$cities.Id)) { throw "Focus lost during $label." }
    if (Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during benchmark.' }
}
function Capture-Pair($cities, [string]$outDir, [string]$pose, [string]$locKey) {
    $null = Send-Trigger 'SET_PAUSED 1' -WaitDone
    $null = Send-Trigger ("SNAP_CAMERA " + $pose) -WaitDone
    $st = Read-SimState; if (!$st.Paused) { throw 'Simulation did not pause for screenshots.' }
    $frame = $st.Frame
    try {
        foreach ($shot in @(@{ Hour = '13.5'; Name = 'day' }, @{ Hour = '23.0'; Name = 'night' })) {
            $null = Send-Trigger ("SET_DAYTIME " + $shot.Hour) -WaitDone
            Start-Sleep -Seconds 2
            Assert-FrozenFrame $frame
            foreach ($arm in @(@{ Stem = 'V124'; On = $false }, @{ Stem = 'V13'; On = $true })) {
                Assert-Ctx $cities "$locKey $($arm.Stem) $($shot.Name)"
                $null = Set-Arm $arm.On
                Start-Sleep -Milliseconds 600
                Assert-FrozenFrame $frame
                $p = Join-Path $outDir "${locKey}_$($arm.Stem)_$($shot.Name).png"
                if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
                $null = Send-Trigger ("CAPTURE_PNG " + $p) -WaitDone
                $dl = (Get-Date).AddSeconds(15); $ok = $false
                while ((Get-Date) -lt $dl) {
                    if ((Test-Path -LiteralPath $p) -and (Get-Item -LiteralPath $p).Length -gt 0) {
                        try { $fs = [IO.File]::Open($p, 'Open', 'Read', 'None'); $fs.Close(); $fs.Dispose(); $ok = $true; break } catch {}
                    }
                    Start-Sleep -Milliseconds 200
                }
                if (-not $ok) { throw "Screenshot missing: $p" }
                Write-Host "Captured $($shot.Name.ToUpperInvariant()) ($locKey $($arm.Stem)): $p" -ForegroundColor Green
                Assert-FrozenFrame $frame
            }
        }
    } finally { $null = Send-Trigger 'RESTORE_DAYTIME' -WaitDone }
    $inv = [cultureinfo]::InvariantCulture
    $dMad = Measure-ImageMad (Join-Path $outDir "${locKey}_V124_day.png") (Join-Path $outDir "${locKey}_V13_day.png")
    $nMad = Measure-ImageMad (Join-Path $outDir "${locKey}_V124_night.png") (Join-Path $outDir "${locKey}_V13_night.png")
    $msg = "$locKey VisualDiff(day=$($dMad.ToString('F4', $inv)), night=$($nMad.ToString('F4', $inv)))"
    Write-Host $msg -ForegroundColor Cyan
    Set-Content -LiteralPath (Join-Path $outDir "visual_diff_$locKey.txt") -Value $msg -Encoding ASCII
}

$runId = [guid]::NewGuid().ToString('N').Substring(0, 12)
$out = Join-Path $base $runId
New-Item -ItemType Directory -Force -Path $out, $exportDir | Out-Null
$origCfgHash = Digest $cfg; $origCfgText = Get-Content -LiteralPath $cfg -Raw; $origReqHash = 'NONE'
Copy-Item -LiteralPath $dll -Destination (Join-Path $out 'CS1Turbo.dll') -Force
Copy-Item -LiteralPath $cfg -Destination (Join-Path $out 'CS1Turbo_Config.xml') -Force
Check-File (Join-Path $out 'CS1Turbo.dll') $liveHash
Check-File (Join-Path $out 'CS1Turbo_Config.xml') $origCfgHash
if (Test-Path -LiteralPath $benchReqFile) {
    $origReqHash = Digest $benchReqFile
    Copy-Item -LiteralPath $benchReqFile -Destination (Join-Path $out 'CS1Turbo_BenchRequest.json') -Force
    Check-File (Join-Path $out 'CS1Turbo_BenchRequest.json') $origReqHash
}
"$runId $liveHash $origCfgHash $origReqHash" | Set-Content -LiteralPath $pending -Encoding ASCII

$telProc = $null; $proc = $null; $valErrs = New-Object 'System.Collections.Generic.List[string]'
try {
    Copy-Item -LiteralPath $diagDll -Destination $dll -Force
    Check-File $dll $diagHash
    Set-Content -LiteralPath $cfg -Value (Build-StartupConfigXml $origCfgText) -Encoding UTF8
    foreach ($p in $benchReqFile, $triggerFile, $doneFile) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue } }
    $hwOut = Join-Path $out 'hw_telemetry.txt'
    $telProc = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$collector`" -Extended -OutFile `"$hwOut`" -IntervalMs 500 -ProcessName Cities" -WindowStyle Hidden -PassThru
    $launchTime = (Get-Date).AddSeconds(-2); $logFile = "$game\Cities_Data\output_log.txt"
    $proc = Start-Process -FilePath "$game\Cities.exe" -WorkingDirectory $game -ArgumentList '-noWorkshop', '-force-d3d11' -PassThru
    $null = $proc.Handle
    Write-Host "Results & backup: $out" -ForegroundColor Cyan
    Write-Host 'Cities.exe launched (SINGLE launch). Load CS1Turbo_Bench_Copy (unified MaximumQuality + CrispNordic, LS OFF).' -ForegroundColor Yellow

    $dl = (Get-Date).AddMinutes(10); $loaded = $false
    while ((Get-Date) -lt $dl) {
        if ($proc.HasExited) { throw 'Cities exited during load.' }
        if ((Test-Path -LiteralPath $logFile) -and (Get-Item -LiteralPath $logFile).LastWriteTime -ge $launchTime) {
            $raw = Get-Content -LiteralPath $logFile -Raw -ErrorAction SilentlyContinue
            if ($raw -and $raw -match 'Loaded simulation data from:' -and $raw -match 'RENDER_DIAG: Deep rendering profiler patches installed') { $loaded = $true; break }
        }
        Start-Sleep -Milliseconds 500
    }
    if (!$loaded) { throw 'Load timeout or RENDER_DIAG patches missing.' }

    $locs = @(@{ Key = 'DC'; Title = 'Dense Center'; Pose = $poseCenter })
    if (-not $DenseCenterOnly) { $locs += @{ Key = 'OUT'; Title = 'Outskirts'; Pose = $poseOutskirts } }

    $allSummaries = New-Object 'System.Collections.Generic.List[object]'
    foreach ($loc in $locs) {
        Write-Host "`n=== LOCATION: $($loc.Title) ===" -ForegroundColor Cyan
        Write-Host "Press F8 to lock $($loc.Title) pose and run V124_BASE -> V13_FULL." -ForegroundColor Yellow
        [console]::Beep(700, 150); Wait-F8 $proc; [console]::Beep(900, 150)
        if (-not (Test-Path -LiteralPath $loc.Pose)) { $null = Send-Trigger ("SAVE_CAMERA " + $loc.Pose) -WaitDone }
        else { $null = Send-Trigger ("SNAP_CAMERA " + $loc.Pose) -WaitDone }
        if ($CaptureScreenshots) { Capture-Pair $proc $out $loc.Pose $loc.Key }

        $sMap = @{}; $jMap = @{}
        foreach ($arm in @(@{ N = 'V124_BASE'; On = $false }, @{ N = 'V13_FULL'; On = $true })) {
            $armKey = "$($loc.Key)_$($arm.N)"
            $reply = Set-Arm $arm.On
            Write-Host "$armKey [$reply] - ${WarmupSec}s warmup, ${CaptureSec}s active 1x capture" -ForegroundColor Cyan
            $null = Send-Trigger ("SNAP_CAMERA " + $loc.Pose) -WaitDone
            $null = Send-Trigger 'SET_SPEED 1' -WaitDone
            $null = Send-Trigger 'SET_PAUSED 0' -WaitDone
            for ($i = 0; $i -lt $WarmupSec; $i++) { Assert-Ctx $proc "$armKey warmup"; Start-Sleep 1 }
            $csvPm = Join-Path $out "$armKey.csv"
            $hwSamples = New-Object 'System.Collections.Generic.List[object]'
            $null = Send-Trigger ("START " + $armKey)
            [console]::Beep(1100, 120)
            $cap = Start-Process -FilePath $pm -ArgumentList ("--session_name V13F$runId$armKey --process_name Cities.exe --v1_metrics --no_console_stats --timed $CaptureSec --terminate_after_timed --output_file " + [char]34 + $csvPm + [char]34) -WindowStyle Hidden -PassThru
            $null = $cap.Handle; $lost = $false; $cd = (Get-Date).AddSeconds($CaptureSec + 30); $lastHw = [DateTime]::MinValue
            while (!$cap.WaitForExit(250)) {
                if (![V13FinalWin]::Active([uint32]$proc.Id)) { $lost = $true }
                if (((Get-Date) - $lastHw).TotalMilliseconds -ge 1000 -and (Test-Path -LiteralPath $hwOut)) {
                    $ln = Get-Content -LiteralPath $hwOut -Raw -ErrorAction SilentlyContinue
                    $parsed = Parse-HwExtLine $ln; if ($parsed) { $hwSamples.Add($parsed) }
                    $lastHw = Get-Date
                }
                if ((Get-Date) -gt $cd) { throw "PresentMon timeout ($armKey)." }
            }
            $cap.WaitForExit()
            $null = Send-Trigger ("STOP " + $armKey) -WaitDone -TimeoutSec 20
            if ($lost) { throw "Focus lost during $armKey capture." }
            $djPath = Join-Path $exportDir "renderdiag_$armKey.json"
            Copy-Item -LiteralPath $djPath -Destination (Join-Path $out "renderdiag_$armKey.json") -Force
            $dj = Get-Content -LiteralPath $djPath -Raw | ConvertFrom-Json
            $fm = Measure-FinalFrames @((Import-Csv -LiteralPath $csvPm) | Where-Object { $_.Application -eq 'Cities.exe' -and [int]$_.ProcessID -eq $proc.Id }) $armKey $CaptureSec $dj
            $hwSum = Summarize-HwExtSamples ($hwSamples.ToArray())
            $sum = Format-FinalSummary $fm $dj $hwSum
            $sMap[$arm.N] = $sum; $jMap[$arm.N] = $dj; $allSummaries.Add($sum)
        }
        foreach ($e in @(Get-FinalValidationErrors $jMap['V124_BASE'] $jMap['V13_FULL'] $loc.Key)) { $valErrs.Add($e) }
        $cmp = @(Compare-Final $sMap['V124_BASE'] $sMap['V13_FULL'])
        $cmp | Export-Csv -LiteralPath (Join-Path $out "comparison_$($loc.Key).csv") -NoTypeInformation
        Write-Host "`n=== $($loc.Title) comparison (v1.2.4 unified baseline vs v1.3 full stack) ===" -ForegroundColor Cyan
        $cmp | Format-Table -AutoSize | Out-Host
    }
    $allSummaries.ToArray() | Export-Csv -LiteralPath (Join-Path $out 'results.csv') -NoTypeInformation
    $status = if ($valErrs.Count -gt 0) { 'INVALID: ' + ($valErrs.ToArray() -join '; ') } else { 'VALID' }
    $status | Set-Content -LiteralPath (Join-Path $out 'validation.txt') -Encoding ASCII
    [console]::Beep(1100, 180); [console]::Beep(700, 220)
    Write-Host "`nALL phases complete [$status]. Quit Cities.exe WITHOUT saving." -ForegroundColor $(if ($valErrs.Count -eq 0) { 'Green' } else { 'Red' })
    $proc.WaitForExit(); $proc = $null
    if ($valErrs.Count -gt 0) { throw "V13FinalAB FAIL-FAST: $status" }
}
finally {
    if ($telProc -and !$telProc.HasExited) { try { Stop-Process -Id $telProc.Id -Force -ErrorAction SilentlyContinue } catch {} }
    if ($proc -and !$proc.HasExited) { Write-Warning "Cities.exe is still running! Close it WITHOUT saving, then run: .\scripts\BenchV13Final130.ps1 -Recover" }
    else { Restore-State; Check-Saves; Write-Host "Save hashes OK. Results: $out" }
}
