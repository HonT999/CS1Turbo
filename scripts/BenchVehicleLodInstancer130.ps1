# Single-launch 2-arm A/B benchmark for CS1 Turbo v1.3 Step 3.3 (VehicleLodInstancer):
#   BASE (TI+BPC+NLC+NNO, SSC=0, VLI=0) vs VLI (+VehicleLodInstancer=1).
# Also prints NetLaneCache (0e61aa4) mismatch/pool diagnostics from BASE arm.
# With no arguments, runs read-only preflight.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [switch]$IncludeOutskirts,
    [switch]$CaptureScreenshots,
    [ValidateRange(0, 3600)][int]$WarmupSec = 10,
    [ValidateRange(3, 3600)][int]$CaptureSec = 30,
    [string]$ReprocessDir = '',
    [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\VehicleLodAB'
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

$rcHash = '693C373D74723C83581291A95BA53D5A40D2F63A5FE409F2122468DD1C698EEE'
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
    return $doc.OuterXml
}
function Format-SetOptTrigger([int]$vli) {
    return "SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=$vli"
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
function Get-VehicleLodValidationErrors($onJson, $offJson) {
    $errs = New-Object 'System.Collections.Generic.List[string]'
    if ($null -eq $onJson -or -not $onJson.PSObject.Properties['vehicle_lod_instancer'] -or $null -eq $onJson.vehicle_lod_instancer) {
        $errs.Add('missing vehicle_lod_instancer object in VLI_ON JSON')
        return $errs.ToArray()
    }
    $v = $onJson.vehicle_lod_instancer
    $backend = if ($v.PSObject.Properties['backend']) { "$($v.backend)".Trim() } else { '' }
    if ($backend -ne 'Indirect') { $errs.Add("backend is '$backend' (expected Indirect)") }
    if (-not ($v.PSObject.Properties['patched'] -and [bool]$v.patched)) { $errs.Add('patched != true') }
    if (-not [bool]$v.enabled) { $errs.Add('enabled != true') }
    if ([bool]$v.tripped) { $errs.Add('tripped == true') }
    if ($v.PSObject.Properties['flush_errors'] -and [long]$v.flush_errors -gt 0) { $errs.Add("flush_errors=$($v.flush_errors) > 0") }
    if ([int]$v.lod_instances -le 0) { $errs.Add("lod_instances=$($v.lod_instances) <= 0") }
    if ([int]$v.lod_batches -le 0) { $errs.Add("lod_batches=$($v.lod_batches) <= 0") }
    if ($null -ne $offJson) {
        $offReal = Get-ManagerMetric $offJson 'VehicleManager' 'real_submissions'
        $onReal = Get-ManagerMetric $onJson 'VehicleManager' 'real_submissions'
        if ($onReal -ge $offReal) {
            $errs.Add("VehicleManager real_submissions did not drop vs baseline ($offReal->$onReal)")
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
function Parse-HwExtLine([string]$line) {
    if (-not $line -or $line -notmatch ',') { return $null }
    $p = $line.Trim().Split(',')
    if ($p.Count -ne 13) { return $null }
    return [pscustomobject]@{
        CpuPct            = Parse-Num $p[0]
        CpuMaxPct         = Parse-Num $p[1]
        CitiesGpu3dPct    = Parse-Num $p[2]
        CitiesGpuCopyPct  = Parse-Num $p[3]
        CitiesGpuCompPct  = Parse-Num $p[4]
        AdapterGpuCopyPct = Parse-Num $p[5]
        AdapterDedMB      = Parse-Num $p[6]
        AdapterSharedMB   = Parse-Num $p[7]
        CitiesLocalMB     = Parse-Num $p[8]
        CitiesNonLocalMB  = Parse-Num $p[9]
        CitiesDedMB       = Parse-Num $p[10]
        CitiesSharedMB    = Parse-Num $p[11]
        CitiesCommitMB    = Parse-Num $p[12]
    }
}
function Summarize-HwExtSamples($samples) {
    $arr = @()
    if ($null -ne $samples) { foreach ($x in $samples) { if ($null -ne $x) { $arr += $x } } }
    if ($arr.Count -eq 0) {
        return [pscustomobject]@{
            Samples = 0; AdapterDedAvgMB = -1.0; CitiesLocalAvgMB = -1.0
            CitiesEvictedAvgMB = -1.0; CitiesSharedAvgMB = -1.0; CitiesCopyMaxPct = -1.0; Cities3dAvgPct = -1.0
        }
    }
    $adDed = @(); $cLoc = @(); $cEv = @(); $cShd = @(); $cCpy = @(); $c3d = @()
    foreach ($s in $arr) {
        $locV = Parse-Num $s.CitiesLocalMB
        $dedV = Parse-Num $s.CitiesDedMB
        $adDed += (Parse-Num $s.AdapterDedMB)
        $cLoc  += $locV
        $cEv   += $(if ($dedV -gt $locV) { $dedV - $locV } else { 0.0 })
        $cShd  += (Parse-Num $s.CitiesSharedMB)
        $cCpy  += (Parse-Num $s.CitiesGpuCopyPct)
        $c3d   += (Parse-Num $s.CitiesGpu3dPct)
    }
    function Avg1($a) { [math]::Round(($a | Measure-Object -Average).Average, 1) }
    function Max1($a) { [math]::Round(($a | Measure-Object -Maximum).Maximum, 1) }
    [pscustomobject]@{
        Samples            = $arr.Count
        AdapterDedAvgMB    = Avg1 $adDed
        CitiesLocalAvgMB   = Avg1 $cLoc
        CitiesEvictedAvgMB = Avg1 $cEv
        CitiesSharedAvgMB  = Avg1 $cShd
        CitiesCopyMaxPct   = Max1 $cCpy
        Cities3dAvgPct     = Avg1 $c3d
    }
}
function Measure-ImageMad([string]$pathA, [string]$pathB) {
    Add-Type -AssemblyName System.Drawing
    if (-not ('VliBenchImageDiff' -as [type])) {
        Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class VliBenchImageDiff {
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
    try {
        $b = [System.Drawing.Bitmap]::FromFile($pathB)
        return [VliBenchImageDiff]::Measure($a, $b)
    } finally {
        $a.Dispose()
        if ($null -ne $b) { $b.Dispose() }
    }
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
    $ci = [cultureinfo]::InvariantCulture
    foreach ($row in $groups[0].Group) {
        $v = [double]::Parse($row.MsBetweenPresents, $ci)
        if ($v -gt 0 -and $v -lt 60000) {
            $values.Add($v)
            if ($v -lt 90.0) { $gcFree.Add($v) }
            $hasGa = $row.PSObject.Properties['msGPUActive'] -and $row.msGPUActive
            $ga = if ($hasGa) { [double]::Parse($row.msGPUActive, $ci) } else { 0.0 }
            if ($hasGa) { $gpuVals.Add($ga) }
            if ($row.PSObject.Properties['msInPresentAPI'] -and $row.msInPresentAPI) {
                $apiVals.Add([double]::Parse($row.msInPresentAPI, $ci))
            }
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
    function AvgList($lst) {
        if ($lst.Count -eq 0) { return 0.0 }
        [math]::Round(($lst.ToArray() | Measure-Object -Average).Average, 2)
    }
    [pscustomobject]@{
        Arm          = $label
        FPS          = [math]::Round(1000 * $n / $sum, 2)
        FpsNoGc      = $gcFreeFps
        FrameTimeMs  = [math]::Round($sum / $n, 2)
        P50ms        = [math]::Round($values[[math]::Ceiling($n * 0.50) - 1], 2)
        P99ms        = [math]::Round($values[[math]::Ceiling($n * 0.99) - 1], 2)
        P999ms       = [math]::Round($values[[math]::Ceiling($n * 0.999) - 1], 2)
        Low1         = Low 0.01
        Low01        = Low 0.001
        Over33       = @($values.ToArray() | Where-Object { $_ -gt (1000 / 30) }).Count
        GpuActiveMs  = AvgList $gpuVals
        GpuSpanMs    = AvgList $spanVals
        GpuBubbleMs  = AvgList $bubVals
        PresentApiMs = AvgList $apiVals
    }
}
function Format-ArmSummary($fm, $dj, $hw) {
    $vli = $dj.vehicle_lod_instancer
    $nlc = $dj.net_lane_cache
    $spike = $dj.top_frame_spikes | Select-Object -First 1
    [pscustomobject]@{
        Arm                    = $fm.Arm
        FPS                    = $fm.FPS
        FpsNoGc                = $fm.FpsNoGc
        FrameTimeMs            = $fm.FrameTimeMs
        P50ms                  = $fm.P50ms
        P99ms                  = $fm.P99ms
        P999ms                 = $fm.P999ms
        Low1                   = $fm.Low1
        Low01                  = $fm.Low01
        Over33                 = $fm.Over33
        GpuActiveMs            = $fm.GpuActiveMs
        GpuSpanMs              = $fm.GpuSpanMs
        GpuBubbleMs            = $fm.GpuBubbleMs
        PresentApiMs           = $fm.PresentApiMs
        MainCpuCyclesM         = [math]::Round((Parse-Num $dj.main_thread_cycles_frame) / 1e6, 2)
        MainCpuExecMs          = [math]::Round((Parse-Num $dj.main_thread_cpu_total_ms_frame), 2)
        MainWaitMs             = [math]::Round((Parse-Num $dj.main_thread_blocked_or_wait_ms_frame), 2)
        OsNonMainCpuMs         = [math]::Round((Parse-Num $dj.os_threads_summary.non_main_cpu_ms_frame), 2)
        CameraMainMs           = Get-ZoneMetric $dj 'Camera.main(PreCull..Post)' 'incl_avg_ms'
        VehicleMgrEndMs        = Get-ZoneMetric $dj 'VehicleManager.EndRendering' 'incl_avg_ms'
        VehRealSubmissions     = Get-ManagerMetric $dj 'VehicleManager' 'real_submissions'
        RealSubmissions        = [int]$dj.draw_call_data_snapshot.total_real_submissions
        VliLodBatches          = [int]$vli.lod_batches
        VliLodInstances        = [int]$vli.lod_instances
        VliOverflowsEliminated = [long]$vli.overflows_eliminated
        VliFallbacks           = [long]$vli.vanilla_fallbacks
        NlcMismatchesDelta     = [long]$nlc.fingerprint_mismatches_delta
        NlcCachedEntries       = [int]$nlc.cached_entries
        GcGen0Delta            = if ($dj.gc_collections) { [int]$dj.gc_collections.gen0_delta } else { -1 }
        TopSpikeMs             = [math]::Round((Parse-Num $spike.wall_ms), 2)
        TopSpikeZone           = if ($spike) { "$($spike.top_zone)" } else { 'N/A' }
        AdapterDedAvgMB        = $hw.AdapterDedAvgMB
        CitiesLocalAvgMB       = $hw.CitiesLocalAvgMB
        CitiesEvictedAvgMB     = $hw.CitiesEvictedAvgMB
        CitiesSharedAvgMB      = $hw.CitiesSharedAvgMB
        CitiesCopyMaxPct       = $hw.CitiesCopyMaxPct
    }
}
function Show-Comparison([string]$title, $baseRow, $vliRow) {
    Write-Host "`n=== $title (BASE vs BASE+VLI) ===" -ForegroundColor Green
    $fields = @(
        'FPS','FpsNoGc','FrameTimeMs','P50ms','P99ms','P999ms','Low1','Low01','Over33',
        'GpuActiveMs','GpuSpanMs','GpuBubbleMs','PresentApiMs',
        'MainCpuCyclesM','MainCpuExecMs','MainWaitMs','OsNonMainCpuMs',
        'CameraMainMs','VehicleMgrEndMs','VehRealSubmissions','RealSubmissions',
        'VliLodBatches','VliLodInstances','VliOverflowsEliminated','VliFallbacks',
        'NlcMismatchesDelta','NlcCachedEntries','GcGen0Delta','TopSpikeMs',
        'AdapterDedAvgMB','CitiesLocalAvgMB','CitiesEvictedAvgMB','CitiesSharedAvgMB','CitiesCopyMaxPct'
    )
    $rows = @()
    foreach ($f in $fields) {
        $bv = Parse-Num $baseRow.$f
        $vv = Parse-Num $vliRow.$f
        $d = [math]::Round($vv - $bv, 4)
        $pct = if ($bv -ne 0) { [math]::Round(100.0 * $d / $bv, 1) } else { 0.0 }
        $rows += [pscustomobject]@{ Metric = $f; BASE = $bv; VLI = $vv; Delta = $d; Pct = $pct }
    }
    $rows | Format-Table -AutoSize | Out-Host
    return $rows
}
function Restore-State {
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No VehicleLodAB recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe first before recovery.' }
    $parts = (Get-Content -LiteralPath $pending -Raw).Trim().Split(' ')
    if ($parts.Count -lt 3) { throw 'Invalid VehicleLodAB recovery journal.' }
    $runId = $parts[0]; $expectedDll = $parts[1]; $expectedCfg = $parts[2]
    $expectedReq = if ($parts.Count -ge 4) { $parts[3] } else { 'NONE' }

    $bakDll = Join-Path $base "$runId\CS1Turbo.dll"
    $bakCfg = Join-Path $base "$runId\CS1Turbo_Config.xml"
    Check-File $bakDll $expectedDll
    Check-File $bakCfg $expectedCfg
    Copy-Item -LiteralPath $bakDll -Destination $dll -Force
    Check-File $dll $expectedDll
    if ((Digest $cfg) -ne $expectedCfg) {
        Copy-Item -LiteralPath $bakCfg -Destination $cfg -Force
        Check-File $cfg $expectedCfg
    }
    if ($expectedReq -eq 'NONE') {
        if (Test-Path -LiteralPath $benchReqFile) { Remove-Item -LiteralPath $benchReqFile -Force -ErrorAction SilentlyContinue }
    } else {
        $bakReq = Join-Path $base "$runId\CS1Turbo_BenchRequest.json"
        Check-File $bakReq $expectedReq
        Copy-Item -LiteralPath $bakReq -Destination $benchReqFile -Force
        Check-File $benchReqFile $expectedReq
    }
    Remove-Item -LiteralPath $pending -Force
    Remove-Item -LiteralPath $triggerFile, $doneFile -Force -ErrorAction SilentlyContinue
    Write-Host 'v1.2.3 RC DLL, original CS1Turbo_Config.xml, and BenchRequest restored and verified.' -ForegroundColor Green
}

if ($ReprocessDir) {
    $dir = (Resolve-Path -LiteralPath $ReprocessDir).Path
    $out = if ($OutDir) { $OutDir } else { $dir }
    foreach ($loc in @('DC', 'OUT')) {
        $pmBase = Join-Path $dir "pm_${loc}_BASE.csv"
        $pmVli = Join-Path $dir "pm_${loc}_VLI.csv"
        if (!(Test-Path -LiteralPath $pmBase) -or !(Test-Path -LiteralPath $pmVli)) { continue }
        $djB = Get-Content -LiteralPath (Join-Path $dir "renderdiag_${loc}_BASE.json") -Raw | ConvertFrom-Json
        $djV = Get-Content -LiteralPath (Join-Path $dir "renderdiag_${loc}_VLI.json") -Raw | ConvertFrom-Json
        $hwB = Summarize-HwExtSamples (Import-Csv (Join-Path $dir "hw_${loc}_BASE.csv"))
        $hwV = Summarize-HwExtSamples (Import-Csv (Join-Path $dir "hw_${loc}_VLI.csv"))
        $rB = Format-ArmSummary (Measure-Frames (Import-Csv $pmBase) "${loc}_BASE" $CaptureSec) $djB $hwB
        $rV = Format-ArmSummary (Measure-Frames (Import-Csv $pmVli) "${loc}_VLI" $CaptureSec) $djV $hwV
        $cmp = Show-Comparison "$loc A/B (reprocessed)" $rB $rV
        $cmp | Export-Csv -LiteralPath (Join-Path $out "comparison_${loc}.csv") -NoTypeInformation
    }
    return
}

if ($SelfTest) {
    Write-Host '=== BenchVehicleLodInstancer130 SelfTest ==='
    $s = Parse-HwExtLine '32,5,65,2,67,0,0,0,0,0,3850,4,690,1,1520,2,59,0,2130,5,59,0,4100,0'
    if ($null -ne $s) { throw 'Expected invalid comma-split line to return null' }
    $ok = Parse-HwExtLine '32.5,65.2,67.0,0.0,0.0,0.0,3850.4,690.1,1520.2,59.0,2130.5,59.0,4100.0'
    if ($null -eq $ok -or [math]::Abs($ok.CitiesLocalMB - 1520.2) -gt 0.01) { throw 'Parse-HwExtLine failed' }
    $sum = Summarize-HwExtSamples @($ok)
    if ([math]::Abs($sum.CitiesEvictedAvgMB - 610.3) -gt 0.2) { throw "Evicted calc wrong: $($sum.CitiesEvictedAvgMB)" }
    if ((Parse-Num '3917,4') -ne 3917.4) { throw 'Czech-comma Parse-Num failed' }
    if ((Format-SetOptTrigger 0) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=0') { throw 'Trigger mismatch' }
    if ((Format-SetOptTrigger 1) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1') { throw 'Trigger mismatch' }
    Write-Output 'BenchVehicleLodInstancer130 SelfTest: PASS'
    return
}

if ($Recover) {
    Restore-State
    Check-Saves
    return
}

# Read-only preflight
if (Test-Path -LiteralPath $pending) { throw 'Pending recovery found. Run with -Recover first.' }
Check-File $dll $rcHash
if (!(Test-Path -LiteralPath $diagDll)) { throw "Missing RENDER_DIAG DLL: $diagDll" }
Check-File $pm $pmHash
Check-Saves
$cFound = Test-Path -LiteralPath $poseCenter
$oFound = Test-Path -LiteralPath $poseOutskirts
$lsRunning = [bool](Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue)
Write-Host ("Preflight OK [VehicleLodAB]. SingleLaunch=True, IncludeOutskirts={0}, Screenshots={1}, Warmup={2}s, Capture={3}s, Live=v1.2.3 RC ({4}), DiagDLL={5}, CenterPose={6}, OutskirtsPose={7}, LS={8}." -f
    $IncludeOutskirts, $CaptureScreenshots, $WarmupSec, $CaptureSec, $rcHash, (Digest $diagDll),
    $(if ($cFound) { 'FOUND' } else { 'MISSING' }), $(if ($oFound) { 'FOUND' } else { 'MISSING' }),
    $(if ($lsRunning) { 'RUNNING' } else { 'OFF' })) -ForegroundColor Green

if (-not $Run) {
    Write-Host 'Dry preflight complete. To run live A/B benchmark:'
    Write-Host '  .\scripts\BenchVehicleLodInstancer130.ps1 -Run -CaptureScreenshots'
    return
}

if (Get-Process -Name 'Cities', 'LosslessScaling*' -ErrorAction SilentlyContinue) {
    throw 'Close Cities and Lossless Scaling (including tray) first.'
}
if (-not $cFound) { throw "Missing Dense Center pose: $poseCenter" }

$runId = [guid]::NewGuid().ToString('N').Substring(0, 12)
$out = Join-Path $base $runId
New-Item -ItemType Directory -Force -Path $out, $exportDir | Out-Null

$origDllHash = Digest $dll
$origCfgHash = Digest $cfg
$origCfgText = Get-Content -LiteralPath $cfg -Raw
$origReqHash = 'NONE'
Copy-Item -LiteralPath $dll -Destination (Join-Path $out 'CS1Turbo.dll') -Force
Copy-Item -LiteralPath $cfg -Destination (Join-Path $out 'CS1Turbo_Config.xml') -Force
if (Test-Path -LiteralPath $benchReqFile) {
    $origReqHash = Digest $benchReqFile
    Copy-Item -LiteralPath $benchReqFile -Destination (Join-Path $out 'CS1Turbo_BenchRequest.json') -Force
    Remove-Item -LiteralPath $benchReqFile -Force
}
"$runId $origDllHash $origCfgHash $origReqHash" | Set-Content -LiteralPath $pending -Encoding ASCII

$proc = $null
$validationFailed = $false
try {
    Copy-Item -LiteralPath $diagDll -Destination $dll -Force
    Build-StartupConfigXml $origCfgText | Set-Content -LiteralPath $cfg -Encoding UTF8
    Remove-Item -LiteralPath $triggerFile, $doneFile -Force -ErrorAction SilentlyContinue

    $proc = Start-Process -FilePath (Join-Path $game 'Cities.exe') -WorkingDirectory $game -PassThru
    Write-Host "Results & backup: $out" -ForegroundColor Cyan
    Write-Host 'Cities.exe launched (SINGLE launch). Load CS1Turbo_Bench_Copy (MaximumQuality + CrispNordic, LS OFF).' -ForegroundColor Cyan
    Write-Host "Press F8 to snap to Dense Center ($poseCenter) and run BASE (TI+BPC+NLC+NNO) vs +VLI." -ForegroundColor Yellow

    Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class VliBenchKey { [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int k); }' -ErrorAction SilentlyContinue
    $locs = @(@{ Key = 'DC'; Title = 'Dense Center'; Pose = $poseCenter })
    if ($IncludeOutskirts -and $oFound) {
        $locs += @{ Key = 'OUT'; Title = 'Outskirts'; Pose = $poseOutskirts }
    }

    foreach ($loc in $locs) {
        Write-Host "`n=== LOCATION: $($loc.Title) ===" -ForegroundColor Cyan
        while (-not $proc.HasExited) {
            if (([VliBenchKey]::GetAsyncKeyState(0x77) -band 0x8000) -ne 0) { break }
            Start-Sleep -Milliseconds 120
        }
        if ($proc.HasExited) { throw 'Cities.exe exited before F8 trigger.' }
        $null = Send-Trigger ("SNAP_CAMERA_PATH " + $loc.Pose) -WaitDone

        if ($CaptureScreenshots) {
            $null = Send-Trigger 'PAUSE' -WaitDone
            foreach ($st in @(@{ H = '13.5'; L = 'day' }, @{ H = '23.0'; L = 'night' })) {
                $null = Send-Trigger ("SET_DAYTIME " + $st.H) -WaitDone
                foreach ($ak in @(@{ N = 'BASE'; V = 0 }, @{ N = 'VLI'; V = 1 })) {
                    $null = Send-Trigger (Format-SetOptTrigger $ak.V) -WaitDone
                    Start-Sleep -Seconds 2
                    $pPng = Join-Path $out "$($loc.Key)_$($ak.N)_$($st.L).png"
                    if (Test-Path -LiteralPath $pPng) { Remove-Item -LiteralPath $pPng -Force }
                    $null = Send-Trigger ("CAPTURE_PNG " + $pPng) -WaitDone
                    $dl = (Get-Date).AddSeconds(15)
                    while ((Get-Date) -lt $dl) {
                        if ((Test-Path -LiteralPath $pPng) -and (Get-Item -LiteralPath $pPng).Length -gt 0) { break }
                        Start-Sleep -Milliseconds 200
                    }
                    Write-Host "Captured $($st.L) ($($ak.N)): $pPng" -ForegroundColor Green
                }
            }
            $null = Send-Trigger 'RESTORE_DAYTIME' -WaitDone
            $dMad = Measure-ImageMad (Join-Path $out "$($loc.Key)_BASE_day.png") (Join-Path $out "$($loc.Key)_VLI_day.png")
            $nMad = Measure-ImageMad (Join-Path $out "$($loc.Key)_BASE_night.png") (Join-Path $out "$($loc.Key)_VLI_night.png")
            Write-Host ("$($loc.Key) VisualDiff(day={0:F4}, night={1:F4})" -f $dMad, $nMad) -ForegroundColor Cyan
        }

        $summaries = @{}
        $rawJsons = @{}
        foreach ($arm in @(@{ N = 'BASE'; V = 0 }, @{ N = 'VLI'; V = 1 })) {
            $armKey = "$($loc.Key)_$($arm.N)"
            $optStatus = Send-Trigger (Format-SetOptTrigger $arm.V) -WaitDone
            Write-Host "$armKey [$optStatus] - ${WarmupSec}s warmup, ${CaptureSec}s active 1x capture" -ForegroundColor Cyan
            $null = Send-Trigger ("SNAP_CAMERA_PATH " + $loc.Pose) -WaitDone
            $null = Send-Trigger 'SPEED1' -WaitDone
            Start-Sleep -Seconds $WarmupSec

            $pmCsv = Join-Path $out "pm_${armKey}.csv"
            $hwCsv = Join-Path $out "hw_${armKey}.csv"
            $pmArgs = @('-process_id', $proc.Id, '-output_file', $pmCsv, '-timed', $CaptureSec, '-terminate_after_timed', '-no_console_stats', '-stop_existing_session')
            $pmProc = Start-Process -FilePath $pm -ArgumentList $pmArgs -PassThru -WindowStyle Hidden
            $hwJob = Start-Job -ScriptBlock {
                param($col, $sec, $pidNum)
                $end = (Get-Date).AddSeconds($sec)
                $lines = New-Object 'System.Collections.Generic.List[string]'
                while ((Get-Date) -lt $end) {
                    $outL = & powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $col -ProcessId $pidNum -Extended 2>$null
                    if ($outL) { $lines.Add([string]$outL) }
                    Start-Sleep -Milliseconds 900
                }
                return $lines.ToArray()
            } -ArgumentList $collector, $CaptureSec, $proc.Id

            $null = Send-Trigger ("START " + $armKey) -WaitDone
            $pmProc.WaitForExit()
            $null = Send-Trigger 'STOP_EXPORT' -WaitDone
            $hwLines = @(Receive-Job -Job $hwJob -Wait -AutoRemoveJob)

            $hwParsed = New-Object 'System.Collections.Generic.List[object]'
            foreach ($hl in $hwLines) {
                $obj = Parse-HwExtLine ([string]$hl)
                if ($null -ne $obj) { $hwParsed.Add($obj) }
            }
            if ($hwParsed.Count -gt 0) { $hwParsed.ToArray() | Export-Csv -LiteralPath $hwCsv -NoTypeInformation }
            $hwSum = Summarize-HwExtSamples $hwParsed.ToArray()

            $srcJson = Join-Path $exportDir "renderdiag_${armKey}.json"
            $dstJson = Join-Path $out "renderdiag_${armKey}.json"
            Copy-Item -LiteralPath $srcJson -Destination $dstJson -Force
            $dj = Get-Content -LiteralPath $dstJson -Raw | ConvertFrom-Json
            $fm = Measure-Frames (Import-Csv $pmCsv) $armKey $CaptureSec
            $summaries[$arm.N] = Format-ArmSummary $fm $dj $hwSum
            $rawJsons[$arm.N] = $dj
        }

        $errs = @(Get-VehicleLodValidationErrors $rawJsons['VLI'] $rawJsons['BASE'])
        if ($errs.Count -gt 0) {
            $validationFailed = $true
            $msg = "$($loc.Key) FAIL-FAST INVALID: " + ($errs -join '; ')
            Add-Content -LiteralPath (Join-Path $out 'validation.txt') -Value $msg
            Write-Host $msg -ForegroundColor Red
        }
        $cmp = Show-Comparison "$($loc.Key) comparison (BASE vs BASE+VLI)" $summaries['BASE'] $summaries['VLI']
        $cmp | Export-Csv -LiteralPath (Join-Path $out "comparison_$($loc.Key).csv") -NoTypeInformation
        Write-Host ("$($loc.Key) NetLaneCache 0e61aa4 check: mismatches_delta={0}, cached_entries={1}" -f
            $summaries['BASE'].NlcMismatchesDelta, $summaries['BASE'].NlcCachedEntries) -ForegroundColor Cyan
    }

    if (-not $validationFailed) {
        'VALID' | Set-Content -LiteralPath (Join-Path $out 'validation.txt') -Encoding ASCII
        Write-Host "`nALL phases complete [VALID]. Quit Cities.exe WITHOUT saving." -ForegroundColor Green
    }
} finally {
    if ($null -ne $proc -and -not $proc.HasExited) {
        Write-Host 'Waiting for Cities.exe to exit cleanly...' -ForegroundColor Yellow
        $proc.WaitForExit()
    }
    Restore-State
    Check-Saves
    Write-Host "Save hashes OK. Results: $out" -ForegroundColor Green
}
if ($validationFailed) {
    throw "VehicleLodInstancer A/B FAIL-FAST validation failed. See $out\validation.txt"
}
