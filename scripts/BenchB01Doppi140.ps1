# Single-launch 2-arm A/B benchmark for CS1 Turbo v1.4-pacing B-01 (BuildingDuplicateLodCull, MIT MOREFPS Doppi):
#   V13_BASE  (TI+BPC+NLC+NNO+VLI+BLI, SSC=0, BDLC=0)
#   B01_DOPPI (TI+BPC+NLC+NNO+VLI+BLI, SSC=0, BDLC=1)
# Reports BOTH complete unfiltered metrics AND GC-separated metrics (FpsNoGc, GcGen0Delta, GcGen2Delta, TopSpikeMs).
# With no arguments or -PreflightOnly, runs read-only preflight.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [switch]$PreflightOnly,
    [switch]$IncludeOutskirts,
    [switch]$CaptureScreenshots,
    [ValidateRange(0, 3600)][int]$WarmupSec = 10,
    [ValidateRange(3, 3600)][int]$CaptureSec = 30,
    [string]$ReprocessDir = '',
    [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\B01DoppiAB'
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
    Set-XmlElement $doc $rootNode 'EnableBuildingLodInstancer' 'true'
    Set-XmlElement $doc $rootNode 'EnableBuildingDuplicateLodCull' 'true'
    return $doc.OuterXml
}
function Format-SetOptTrigger([int]$bdlc) {
    return "SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1 BLI=1 BDLC=$bdlc"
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
function Get-DoppiValidationErrors($onJson) {
    $errs = New-Object 'System.Collections.Generic.List[string]'
    if ($null -eq $onJson -or -not $onJson.PSObject.Properties['building_duplicate_lod_cull'] -or $null -eq $onJson.building_duplicate_lod_cull) {
        $errs.Add('missing building_duplicate_lod_cull object in B01_DOPPI JSON')
        return $errs.ToArray()
    }
    $d = $onJson.building_duplicate_lod_cull
    if (-not ($d.PSObject.Properties['patched'] -and [bool]$d.patched)) { $errs.Add('patched != true') }
    if (-not [bool]$d.enabled) { $errs.Add('enabled != true') }
    if ([bool]$d.tripped) { $errs.Add('tripped == true') }
    if ($d.PSObject.Properties['errors'] -and [int]$d.errors -gt 0) { $errs.Add("errors=$($d.errors) > 0") }
    if (-not $onJson.PSObject.Properties['building_lod_instancer'] -or $null -eq $onJson.building_lod_instancer) {
        $errs.Add('missing building_lod_instancer object in B01_DOPPI JSON')
    } else {
        $b = $onJson.building_lod_instancer
        if (-not ($b.PSObject.Properties['patched'] -and [bool]$b.patched)) { $errs.Add('BLI patched != true') }
        if (-not [bool]$b.enabled) { $errs.Add('BLI enabled != true') }
        if ([bool]$b.tripped) { $errs.Add('BLI tripped == true') }
        if ($b.PSObject.Properties['flush_errors'] -and [long]$b.flush_errors -gt 0) { $errs.Add("BLI flush_errors=$($b.flush_errors) > 0") }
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
function Set-Arm([int]$bdlc) {
    $reply = Send-Trigger (Format-SetOptTrigger $bdlc) -WaitDone
    if ($reply -notmatch '(^| )BPC=1( |$)' -or
        $reply -notmatch '(^| )TI=2( |$)' -or
        $reply -notmatch '(^| )ALLSRC=1( |$)' -or
        $reply -notmatch '(^| )SSC=0( |$)' -or
        $reply -notmatch '(^| )NLC=1( |$)' -or
        $reply -notmatch '(^| )NNO=1( |$)' -or
        $reply -notmatch '(^| )VLI=1( |$)' -or
        $reply -notmatch '(^| )BLI=1( |$)' -or
        $reply -notmatch "(^| )BDLC=$bdlc( |$)" -or
        $reply -notmatch '(^| )BLI_PATCHED=1( |$)' -or
        $reply -notmatch '(^| )BLI_BACKEND=Indirect( |$)' -or
        ($bdlc -eq 1 -and $reply -notmatch '(^| )BDLC_PATCHED=1( |$)')) {
        throw "SET_OPT did not activate requested B-01 Doppi state: $reply"
    }
    return $reply
}
function Assert-CaptureContext($cities, [string]$label) {
    if ($cities.HasExited) { throw "Cities exited during $label." }
    if (![B01BenchWin]::Active([uint32]$cities.Id)) { throw "Cities lost foreground focus during $label." }
    if (Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during benchmark.' }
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
        if (Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during benchmark.' }
        $down = [B01BenchWin]::F8()
        if (!$down) { $released = $true }
        if ($released -and $down -and [B01BenchWin]::Active([uint32]$cities.Id)) { return }
        Start-Sleep -Milliseconds 80
    }
    throw 'F8 timeout.'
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
    if (-not ('B01BenchImageDiff' -as [type])) {
        Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class B01BenchImageDiff {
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
        return [B01BenchImageDiff]::Measure($a, $b)
    } finally {
        $a.Dispose()
        if ($null -ne $b) { $b.Dispose() }
    }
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
            foreach ($pair in @(@{ Stem = 'V13_BASE'; Bdlc = 0 }, @{ Stem = 'B01_DOPPI'; Bdlc = 1 })) {
                Assert-CaptureContext $cities "$($pair.Stem) $($shot.Name) screenshot"
                $null = Set-Arm $pair.Bdlc
                Start-Sleep -Milliseconds 600
                Assert-FrozenFrame $frame
                $path = Join-Path $resultDir "${location}_$($pair.Stem)_$($shot.Name).png"
                if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
                $null = Send-Trigger ("CAPTURE_PNG " + $path) -WaitDone
                $deadline = (Get-Date).AddSeconds(15)
                $ready = $false
                while ((Get-Date) -lt $deadline) {
                    if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length -gt 0) {
                        try {
                            $fs = [IO.File]::Open($path, 'Open', 'Read', 'None')
                            $fs.Close(); $fs.Dispose()
                            $ready = $true; break
                        } catch { }
                    }
                    Start-Sleep -Milliseconds 200
                }
                if (-not $ready) { throw "Screenshot was not written/closed cleanly: $path" }
                Write-Host "Captured $($shot.Name.ToUpperInvariant()) screenshot ($($pair.Stem)): $path" -ForegroundColor Green
                Assert-CaptureContext $cities "$($pair.Stem) $($shot.Name) screenshot"
                Assert-FrozenFrame $frame
            }
        }
    } finally {
        $null = Send-Trigger 'RESTORE_DAYTIME' -WaitDone
    }
    Assert-FrozenFrame $frame
    Set-Content -LiteralPath (Join-Path $resultDir "visual_tick_$location.txt") -Value "Paused simulation frame: $frame" -Encoding ASCII
    $dMad = Measure-ImageMad (Join-Path $resultDir "${location}_V13_BASE_day.png") (Join-Path $resultDir "${location}_B01_DOPPI_day.png")
    $nMad = Measure-ImageMad (Join-Path $resultDir "${location}_V13_BASE_night.png") (Join-Path $resultDir "${location}_B01_DOPPI_night.png")
    $inv = [cultureinfo]::InvariantCulture
    $msg = "$location VisualDiff(day=$($dMad.ToString('F4', $inv)), night=$($nMad.ToString('F4', $inv)))"
    Write-Host $msg -ForegroundColor Cyan
    Set-Content -LiteralPath (Join-Path $resultDir "visual_diff_$location.txt") -Value $msg -Encoding ASCII
}
function Get-PresentRows([string]$csv, [int]$citiesId = 0) {
    $rows = @(Import-Csv -LiteralPath $csv | Where-Object { $_.Application -eq 'Cities.exe' })
    if ($citiesId) { return $rows | Where-Object { [int]$_.ProcessID -eq $citiesId } }
    $groups = @($rows | Group-Object ProcessID)
    if ($groups.Count -ne 1 -or !$groups[0].Name) { throw "Expected one Cities process in $csv." }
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
    $bli = $dj.building_lod_instancer
    $bdlc = $dj.building_duplicate_lod_cull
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
        RenderThreadMs         = Get-ZoneMetric $dj 'RenderThread' 'incl_avg_ms'
        CameraMainMs           = Get-ZoneMetric $dj 'Camera.main(PreCull..Post)' 'incl_avg_ms'
        BuildingMgrEndMs       = Get-ZoneMetric $dj 'BuildingManager.EndRendering' 'incl_avg_ms'
        BldRealSubmissions     = Get-ManagerMetric $dj 'BuildingManager' 'real_submissions'
        RealSubmissions        = [int]$dj.draw_call_data_snapshot.total_real_submissions
        BliLodBatches          = if ($bli) { [int]$bli.lod_batches } else { 0 }
        BliLodInstances        = if ($bli) { [int]$bli.lod_instances } else { 0 }
        BliOverflowsEliminated = if ($bli) { [long]$bli.overflows_eliminated } else { 0 }
        BliFallbacks           = if ($bli) { [long]$bli.vanilla_fallbacks } else { 0 }
        BdlcSkippedLast        = if ($bdlc) { [int]$bdlc.skipped_last_frame } else { 0 }
        BdlcMainSkippedLast    = if ($bdlc) { [int]$bdlc.main_skipped_last_frame } else { 0 }
        BdlcSubSkippedLast     = if ($bdlc) { [int]$bdlc.sub_skipped_last_frame } else { 0 }
        BdlcEvaluatedLast      = if ($bdlc) { [int]$bdlc.evaluated_last_frame } else { 0 }
        BdlcMegaCheckedLast    = if ($bdlc) { [int]$bdlc.mega_checked_last_frame } else { 0 }
        BdlcSkippedTotal       = if ($bdlc) { [long]$bdlc.skipped_total } else { 0 }
        GcGen0Delta            = if ($dj.gc_collections) { [int]$dj.gc_collections.gen0_delta } else { -1 }
        GcGen2Delta            = if ($dj.gc_collections) { [int]$dj.gc_collections.gen2_delta } else { -1 }
        TopSpikeMs             = [math]::Round((Parse-Num $spike.wall_ms), 2)
        TopSpikeZone           = if ($spike) { "$($spike.top_zone)" } else { 'N/A' }
        AdapterDedAvgMB        = $hw.AdapterDedAvgMB
        CitiesLocalAvgMB       = $hw.CitiesLocalAvgMB
        CitiesEvictedAvgMB     = $hw.CitiesEvictedAvgMB
        CitiesSharedAvgMB      = $hw.CitiesSharedAvgMB
        CitiesCopyMaxPct       = $hw.CitiesCopyMaxPct
    }
}
function Show-Comparison([string]$title, $baseRow, $doppiRow) {
    Write-Host "`n=== $title (V13_BASE vs B01_DOPPI) ===" -ForegroundColor Green
    $fields = @(
        'FPS','FpsNoGc','FrameTimeMs','P50ms','P99ms','P999ms','Low1','Low01','Over33',
        'GpuActiveMs','GpuSpanMs','GpuBubbleMs','PresentApiMs',
        'MainCpuCyclesM','MainCpuExecMs','MainWaitMs','OsNonMainCpuMs','RenderThreadMs',
        'CameraMainMs','BuildingMgrEndMs','BldRealSubmissions','RealSubmissions',
        'BliLodBatches','BliLodInstances','BliOverflowsEliminated','BliFallbacks',
        'BdlcSkippedLast','BdlcMainSkippedLast','BdlcSubSkippedLast','BdlcEvaluatedLast','BdlcMegaCheckedLast','BdlcSkippedTotal',
        'GcGen0Delta','GcGen2Delta','TopSpikeMs',
        'AdapterDedAvgMB','CitiesLocalAvgMB','CitiesEvictedAvgMB','CitiesSharedAvgMB','CitiesCopyMaxPct'
    )
    $rows = @()
    foreach ($f in $fields) {
        $bv = Parse-Num $baseRow.$f
        $vv = Parse-Num $doppiRow.$f
        $d = [math]::Round($vv - $bv, 4)
        $pct = if ($bv -ne 0) { [math]::Round(100.0 * $d / $bv, 1) } else { 0.0 }
        $rows += [pscustomobject]@{ Metric = $f; V13_BASE = $bv; B01_DOPPI = $vv; Delta = $d; Pct = $pct }
    }
    $rows | Format-Table -AutoSize | Out-Host
    return $rows
}
function Restore-State {
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No B01DoppiAB recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe without saving before recovery.' }
    $journal = (Get-Content -LiteralPath $pending -Raw).Trim()
    if ($journal -notmatch '^(?<id>[a-f0-9]{12}) (?<dll>[A-F0-9]{64}) (?<cfg>[A-F0-9]{64}) (?<req>NONE|[A-F0-9]{64})$' -or
        $Matches.dll -ne $liveV130Hash) { throw 'Invalid B01DoppiAB recovery journal.' }
    $backupFolder = Join-Path $base $Matches.id
    $expectedCfg = $Matches.cfg; $expectedReq = $Matches.req

    $bakDll = Join-Path $backupFolder 'CS1Turbo.dll'
    $bakCfg = Join-Path $backupFolder 'CS1Turbo_Config.xml'
    Check-File $bakDll $liveV130Hash
    Check-File $bakCfg $expectedCfg
    Copy-Item -LiteralPath $bakDll -Destination $dll -Force
    Check-File $dll $liveV130Hash
    Copy-Item -LiteralPath $bakCfg -Destination $cfg -Force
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
        $pmDoppi = Join-Path $dir "pm_${loc}_B01_DOPPI.csv"
        if (!(Test-Path -LiteralPath $pmBase) -or !(Test-Path -LiteralPath $pmDoppi)) { continue }
        $djB = Get-Content -LiteralPath (Join-Path $dir "renderdiag_${loc}_V13_BASE.json") -Raw | ConvertFrom-Json
        $djV = Get-Content -LiteralPath (Join-Path $dir "renderdiag_${loc}_B01_DOPPI.json") -Raw | ConvertFrom-Json
        $hwB = Summarize-HwExtSamples (Import-Csv (Join-Path $dir "hw_${loc}_V13_BASE.csv"))
        $hwV = Summarize-HwExtSamples (Import-Csv (Join-Path $dir "hw_${loc}_B01_DOPPI.csv"))
        $rB = Format-ArmSummary (Measure-Frames @(Get-PresentRows $pmBase) "${loc}_V13_BASE" $CaptureSec) $djB $hwB
        $rV = Format-ArmSummary (Measure-Frames @(Get-PresentRows $pmDoppi) "${loc}_B01_DOPPI" $CaptureSec) $djV $hwV
        $cmp = Show-Comparison "$loc A/B (reprocessed)" $rB $rV
        $cmp | Export-Csv -LiteralPath (Join-Path $out "comparison_${loc}.csv") -NoTypeInformation
    }
    return
}

if ($SelfTest) {
    Write-Host '=== BenchB01Doppi140 SelfTest ==='
    $s = Parse-HwExtLine '32,5,65,2,67,0,0,0,0,0,3850,4,690,1,1520,2,59,0,2130,5,59,0,4100,0'
    if ($null -ne $s) { throw 'Expected invalid comma-split line to return null' }
    $ok = Parse-HwExtLine '32.5,65.2,67.0,0.0,0.0,0.0,3850.4,690.1,1520.2,59.0,2130.5,59.0,4100.0'
    if ($null -eq $ok -or [math]::Abs($ok.CitiesLocalMB - 1520.2) -gt 0.01) { throw 'Parse-HwExtLine failed' }
    $sum = Summarize-HwExtSamples @($ok)
    if ([math]::Abs($sum.CitiesEvictedAvgMB - 610.3) -gt 0.2) { throw "Evicted calc wrong: $($sum.CitiesEvictedAvgMB)" }
    $emptyList = New-Object 'System.Collections.Generic.List[object]'
    $emptySum = Summarize-HwExtSamples $emptyList
    if ($emptySum.Samples -ne 0 -or $emptySum.CitiesLocalAvgMB -ne -1.0) { throw 'Empty List[object] self-test failed' }
    if ((Parse-Num '3917,4') -ne 3917.4) { throw 'Czech-comma Parse-Num failed' }
    if ((Format-SetOptTrigger 0) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1 BLI=1 BDLC=0') { throw 'Trigger mismatch for 0' }
    if ((Format-SetOptTrigger 1) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1 BLI=1 BDLC=1') { throw 'Trigger mismatch for 1' }
    $sampleXml = Build-StartupConfigXml '<TurboConfig><Enabled>false</Enabled></TurboConfig>'
    [xml]$chk = $sampleXml
    if ($chk.TurboConfig.EnableBuildingDuplicateLodCull -ne 'true' -or $chk.TurboConfig.EnableBuildingLodInstancer -ne 'true') {
        throw 'Build-StartupConfigXml did not enable BLI+BDLC!'
    }
    Write-Output 'BenchB01Doppi140 SelfTest: PASS'
    return
}

if ($Recover) {
    Restore-State
    Check-Saves
    return
}

# Read-only preflight
if (Test-Path -LiteralPath $pending) { throw 'Pending recovery found. Run with -Recover first.' }
if (Get-Process -Name 'Cities', 'LosslessScaling*' -ErrorAction SilentlyContinue) {
    throw 'Close Cities and Lossless Scaling (including tray) first.'
}
foreach ($p in 'Quick120', 'FastFrustumAB', 'ShadowAB', 'BuildingLodAB', 'RenderDiag130', 'BuildingPropsAB', 'TreeInstancerAB', 'TreeInstancerSmoke', 'CombinedAB', 'ShadowCasterAB', 'NetVramDiag130', 'NetOptAB', 'VehicleLodSmoke', 'VehicleLodAB', 'BuildingLodSmoke', 'BuildingLodInstancerAB', 'V13FinalAB') {
    if (Test-Path -LiteralPath (Join-Path $root "benchmarks\backup\$p\pending.txt")) { throw "Pending $p recovery exists." }
}
$mods = @(Get-ChildItem (Join-Path $local 'Addons\Mods') -Filter CS1Turbo.dll -File -Recurse)
if ($mods.Count -ne 1 -or $mods[0].FullName -ne $dll) { throw 'Ambiguous local CS1Turbo.dll installation.' }
Check-File $dll $liveV130Hash
if (!(Test-Path -LiteralPath $diagDll)) { throw "Missing RENDER_DIAG DLL: $diagDll" }
Check-File $pm $pmHash
if (-not (Test-Path -LiteralPath $collector)) { throw "Missing collector: $collector" }
Check-Saves
$cFound = Test-Path -LiteralPath $poseCenter
$oFound = Test-Path -LiteralPath $poseOutskirts
$lsRunning = [bool](Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue)
Write-Host ("Preflight OK [B01DoppiAB]. SingleLaunch=True, IncludeOutskirts={0}, Screenshots={1}, Warmup={2}s, Capture={3}s, Live=v1.3.0 ({4}), DiagDLL={5}, CenterPose={6}, OutskirtsPose={7}, LS={8}." -f
    $IncludeOutskirts, $CaptureScreenshots, $WarmupSec, $CaptureSec, $liveV130Hash, (Digest $diagDll),
    $(if ($cFound) { 'FOUND' } else { 'MISSING' }), $(if ($oFound) { 'FOUND' } else { 'MISSING' }),
    $(if ($lsRunning) { 'RUNNING' } else { 'OFF' })) -ForegroundColor Green

if ($PreflightOnly -or -not $Run) {
    Write-Host 'Dry preflight complete. To run live A/B benchmark (in elevated PowerShell):'
    Write-Host '  .\scripts\BenchB01Doppi140.ps1 -Run -IncludeOutskirts -CaptureScreenshots'
    return
}

if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use elevated PowerShell as the same Windows user.'
}
if (!(Get-Process steam -ErrorAction SilentlyContinue)) { throw 'Start Steam normally first.' }
if (-not $cFound) { throw "Missing Dense Center pose: $poseCenter" }

if (-not ('B01BenchWin' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class B01BenchWin {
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

$origDllHash = Digest $dll
$origCfgHash = Digest $cfg
$origCfgText = Get-Content -LiteralPath $cfg -Raw
$origReqHash = 'NONE'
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
$diagHash = Digest $diagDll

$telProc = $null
$proc = $null
$validationFailed = $false
try {
    Copy-Item -LiteralPath $diagDll -Destination $dll -Force
    Check-File $dll $diagHash
    Set-Content -LiteralPath $cfg -Value (Build-StartupConfigXml $origCfgText) -Encoding UTF8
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
    Write-Host 'Cities.exe launched (SINGLE launch). Load CS1Turbo_Bench_Copy (MaximumQuality + CrispNordic, LS OFF).' -ForegroundColor Yellow

    $dl = (Get-Date).AddMinutes(10); $loaded = $false
    while ((Get-Date) -lt $dl) {
        if ($proc.HasExited) { throw 'Cities exited during load.' }
        if ((Test-Path -LiteralPath $logFile) -and (Get-Item -LiteralPath $logFile).LastWriteTime -ge $launchTime) {
            $raw = Get-Content -LiteralPath $logFile -Raw -ErrorAction SilentlyContinue
            if ($raw -and $raw -match 'Loaded simulation data from:' -and $raw -match 'RENDER_DIAG: Deep rendering profiler patches installed') {
                $loaded = $true; break
            }
        }
        Start-Sleep -Milliseconds 500
    }
    if (!$loaded) { throw 'Load timeout or RENDER_DIAG patches missing.' }

    $locs = @(@{ Key = 'DC'; Title = 'Dense Center'; Pose = $poseCenter })
    if ($IncludeOutskirts) {
        $locs += @{ Key = 'OUT'; Title = 'Outskirts'; Pose = $poseOutskirts }
    }

    foreach ($loc in $locs) {
        Write-Host "`n=== LOCATION: $($loc.Title) ===" -ForegroundColor Cyan
        Write-Host "Press F8 to snap to locked $($loc.Title) pose ($($loc.Pose)) and run V13_BASE vs B01_DOPPI." -ForegroundColor Yellow
        [console]::Beep(700, 150)
        Wait-F8 $proc
        [console]::Beep(900, 150)
        if (-not (Test-Path -LiteralPath $loc.Pose)) {
            $null = Send-Trigger ("SAVE_CAMERA " + $loc.Pose) -WaitDone
        } else {
            $null = Send-Trigger ("SNAP_CAMERA " + $loc.Pose) -WaitDone
        }

        if ($CaptureScreenshots) {
            Capture-VisualPair $proc $out $loc.Pose $loc.Key
        }

        $summaries = @{}
        $rawJsons = @{}
        foreach ($arm in @(@{ N = 'V13_BASE'; V = 0 }, @{ N = 'B01_DOPPI'; V = 1 })) {
            $armKey = "$($loc.Key)_$($arm.N)"
            $optStatus = Set-Arm $arm.V
            Write-Host "$armKey [$optStatus] - ${WarmupSec}s warmup, ${CaptureSec}s active 1x capture" -ForegroundColor Cyan
            $null = Send-Trigger ("SNAP_CAMERA " + $loc.Pose) -WaitDone
            $null = Send-Trigger 'SET_SPEED 1' -WaitDone
            $null = Send-Trigger 'SET_PAUSED 0' -WaitDone
            for ($i = 0; $i -lt $WarmupSec; $i++) {
                Assert-CaptureContext $proc "$armKey warmup"
                Start-Sleep -Seconds 1
            }
            $startSim = Read-SimState
            if ($startSim.Paused -or $startSim.Speed -ne 1) { throw "$armKey is not running at 1x." }
            Assert-CaptureContext $proc $armKey
            foreach ($file in "renderdiag_$armKey.json", "renderdiag_${armKey}_zones.csv") {
                $old = Join-Path $exportDir $file
                if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force }
            }

            $null = Send-Trigger ("START " + $armKey)
            $pmCsv = Join-Path $out "pm_${armKey}.csv"
            $hwCsv = Join-Path $out "hw_${armKey}.csv"
            $samples = New-Object 'System.Collections.Generic.List[object]'
            $cap = Start-Process -FilePath $pm -ArgumentList "--session_name B01$runId$armKey --process_name Cities.exe --v1_metrics --no_console_stats --timed $CaptureSec --terminate_after_timed --output_file `"$pmCsv`"" -WindowStyle Hidden -PassThru
            try {
                $null = $cap.Handle
                $deadline = (Get-Date).AddSeconds($CaptureSec + 30)
                $nextHwAt = Get-Date
                $lastHwWrite = [datetime]::MinValue
                while (!$cap.WaitForExit(250)) {
                    Assert-CaptureContext $proc $armKey
                    $now = Get-Date
                    if ($now -gt $deadline) { throw "PresentMon timeout ($armKey)." }
                    if ($now -ge $nextHwAt) {
                        $nextHwAt = $now.AddSeconds(1)
                        $file = Get-Item -LiteralPath $hwOut -ErrorAction SilentlyContinue
                        if ($file -and $file.LastWriteTimeUtc -gt $lastHwWrite) {
                            $sample = Parse-HwExtLine (Get-Content -LiteralPath $hwOut -Raw -ErrorAction SilentlyContinue)
                            if ($sample) { $samples.Add($sample); $lastHwWrite = $file.LastWriteTimeUtc }
                        }
                    }
                }
                if ($cap.ExitCode -ne 0) { throw "PresentMon exited $($cap.ExitCode) ($armKey)." }
            } finally {
                if (!$cap.HasExited) {
                    Stop-Process -InputObject $cap -Force -ErrorAction SilentlyContinue
                    $null = $cap.WaitForExit(5000)
                }
                $cap.Dispose()
            }
            $null = Send-Trigger ("STOP " + $armKey) -WaitDone -TimeoutSec 20
            $endSim = Read-SimState
            if ($endSim.Paused -or $endSim.Speed -ne 1 -or $endSim.Frame -eq $startSim.Frame) {
                throw "$armKey did not advance simulation at 1x."
            }
            [pscustomobject]@{ Start = $startSim; End = $endSim; CaptureSec = $CaptureSec } | ConvertTo-Json -Depth 3 |
                Set-Content -LiteralPath (Join-Path $out "sim_${armKey}.json") -Encoding ASCII
            if ($samples.Count -gt 0) {
                $samples.ToArray() | Export-Csv -LiteralPath $hwCsv -NoTypeInformation
            }
            $hwSum = Summarize-HwExtSamples $samples
            $minSamples = [math]::Max(2, [math]::Floor($CaptureSec / 4))
            if (($hwSum.CitiesLocalAvgMB -le 0 -and $hwSum.AdapterDedAvgMB -le 0) -or $hwSum.Samples -lt $minSamples) {
                throw "$armKey - missing/incomplete 13-col VRAM telemetry ($($hwSum.Samples) samples, min=$minSamples)."
            }
            foreach ($file in "renderdiag_${armKey}.json", "renderdiag_${armKey}_zones.csv") {
                Copy-Item -LiteralPath (Join-Path $exportDir $file) -Destination (Join-Path $out $file) -Force
            }
            $dj = Get-Content -LiteralPath (Join-Path $out "renderdiag_${armKey}.json") -Raw | ConvertFrom-Json
            $frames = @(Get-PresentRows $pmCsv $proc.Id)
            $fm = Measure-Frames $frames $armKey $CaptureSec
            $summaries[$arm.N] = Format-ArmSummary $fm $dj $hwSum
            $rawJsons[$arm.N] = $dj
        }

        $errs = @(Get-DoppiValidationErrors $rawJsons['B01_DOPPI'])
        if ($errs.Count -gt 0) {
            $validationFailed = $true
            $msg = "$($loc.Key) FAIL-FAST INVALID: " + ($errs -join '; ')
            Add-Content -LiteralPath (Join-Path $out 'validation.txt') -Value $msg
            Write-Host $msg -ForegroundColor Red
        }
        $cmp = Show-Comparison "$($loc.Key) comparison (V13_BASE vs B01_DOPPI)" $summaries['V13_BASE'] $summaries['B01_DOPPI']
        $cmp | Export-Csv -LiteralPath (Join-Path $out "comparison_$($loc.Key).csv") -NoTypeInformation
    }

    if (-not $validationFailed) {
        'VALID' | Set-Content -LiteralPath (Join-Path $out 'validation.txt') -Encoding ASCII
        [console]::Beep(1100, 180); [console]::Beep(700, 220)
        Write-Host "`nALL phases complete [VALID]. Quit Cities.exe WITHOUT saving." -ForegroundColor Green
    } else {
        Write-Host "`nALL phases complete [INVALID]. Quit Cities.exe WITHOUT saving." -ForegroundColor Red
    }
    $proc.WaitForExit()
    "Cities exit $($proc.ExitCode)" | Set-Content -LiteralPath (Join-Path $out 'exit.txt') -Encoding ASCII
    $proc = $null
} finally {
    if ($telProc -and !$telProc.HasExited) {
        try { Stop-Process -Id $telProc.Id -Force -ErrorAction SilentlyContinue } catch {}
    }
    if ($null -ne $proc -and -not $proc.HasExited) {
        Write-Warning "Cities.exe is still running! Close it WITHOUT saving, then run: .\scripts\BenchB01Doppi140.ps1 -Recover"
    } else {
        Restore-State
        Check-Saves
        Write-Host "Save hashes OK. Results: $out" -ForegroundColor Green
    }
}
if ($validationFailed) {
    throw "B01 Doppi A/B FAIL-FAST validation failed. See $out\validation.txt"
}
