# Single-launch B-03 pacing benchmark for CS1 Turbo v1.4-pacing:
#   - Mode=QueueSweep: MQF=2 (base), 0, 1, 3 with RBP=0, TAT=0
#   - Mode=RebuildAB:  MQF2_BASE (RBP=0,TAT=0) vs B03_RBP (RBP=1,TAT=0) vs B03_RBP_TAT (RBP=1,TAT=1)
#   - Mode=All:        all 6 arms in ONE launch sharing MQF2_BASE
# Baseline stack: v1.3.0 full opt-in stack (TI+BPC+NLC+NNO+VLI+BLI, SSC=0, BDLC=0, UIGC=0).
# Reports BOTH unfiltered metrics AND GC-separated metrics (FpsNoGc, GcGen0/Gen2, TopSpikeMs).
# With no arguments or -PreflightOnly, runs read-only preflight.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [switch]$PreflightOnly,
    [switch]$IncludeOutskirts,
    [switch]$CaptureScreenshots,
    [ValidateSet('All', 'QueueSweep', 'RebuildAB')][string]$Mode = 'All',
    [ValidateRange(0, 3600)][int]$WarmupSec = 8,
    [ValidateRange(3, 3600)][int]$CaptureSec = 30,
    [string]$ReprocessDir = '',
    [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\B03PacingAB'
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
    Set-XmlElement $doc $rootNode 'EnableBuildingDuplicateLodCull' 'false'
    Set-XmlElement $doc $rootNode 'EnableUiGcReduction' 'false'
    Set-XmlElement $doc $rootNode 'EnableRenderGroupRebuildPacer' 'true'
    Set-XmlElement $doc $rootNode 'RebuildBudgetMs' '4.0'
    Set-XmlElement $doc $rootNode 'EnableTreeAtlasThrottle' 'true'
    return $doc.OuterXml
}
function Get-ArmList([string]$selectedMode) {
    $baseArm = [pscustomobject]@{ N = 'MQF2_BASE'; Mqf = 2; Rbp = 0; Tat = 0 }
    if ($selectedMode -eq 'QueueSweep') {
        return @(
            $baseArm,
            [pscustomobject]@{ N = 'MQF0'; Mqf = 0; Rbp = 0; Tat = 0 },
            [pscustomobject]@{ N = 'MQF1'; Mqf = 1; Rbp = 0; Tat = 0 },
            [pscustomobject]@{ N = 'MQF3'; Mqf = 3; Rbp = 0; Tat = 0 }
        )
    }
    if ($selectedMode -eq 'RebuildAB') {
        return @(
            $baseArm,
            [pscustomobject]@{ N = 'B03_RBP'; Mqf = 2; Rbp = 1; Tat = 0 },
            [pscustomobject]@{ N = 'B03_RBP_TAT'; Mqf = 2; Rbp = 1; Tat = 1 }
        )
    }
    return @(
        $baseArm,
        [pscustomobject]@{ N = 'MQF0'; Mqf = 0; Rbp = 0; Tat = 0 },
        [pscustomobject]@{ N = 'MQF1'; Mqf = 1; Rbp = 0; Tat = 0 },
        [pscustomobject]@{ N = 'MQF3'; Mqf = 3; Rbp = 0; Tat = 0 },
        [pscustomobject]@{ N = 'B03_RBP'; Mqf = 2; Rbp = 1; Tat = 0 },
        [pscustomobject]@{ N = 'B03_RBP_TAT'; Mqf = 2; Rbp = 1; Tat = 1 }
    )
}
function Format-SetOptTrigger([int]$mqf, [int]$rbp, [int]$tat) {
    return "SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1 BLI=1 BDLC=0 UIGC=0 MQF=$mqf RBP=$rbp RBP_MS=4.0 TAT=$tat"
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
function Get-B03ValidationErrors($armDef, $dj) {
    $errs = New-Object 'System.Collections.Generic.List[string]'
    if ($null -eq $dj) {
        $errs.Add("$($armDef.N): missing JSON")
        return $errs.ToArray()
    }
    if (-not $dj.PSObject.Properties['max_queued_frames']) {
        $errs.Add("$($armDef.N): missing max_queued_frames")
    } elseif ([int]$dj.max_queued_frames -ne $armDef.Mqf) {
        $errs.Add("$($armDef.N): max_queued_frames=$($dj.max_queued_frames) expected=$($armDef.Mqf)")
    }
    if ($armDef.Rbp -eq 1) {
        if (-not $dj.PSObject.Properties['rebuild_pacer'] -or $null -eq $dj.rebuild_pacer) {
            $errs.Add("$($armDef.N): missing rebuild_pacer object")
        } else {
            $rp = $dj.rebuild_pacer
            if (-not [bool]$rp.patched) { $errs.Add("$($armDef.N): rebuild_pacer.patched != true") }
            if (-not [bool]$rp.enabled) { $errs.Add("$($armDef.N): rebuild_pacer.enabled != true") }
            if ([bool]$rp.tripped) { $errs.Add("$($armDef.N): rebuild_pacer.tripped == true") }
        }
    }
    if ($armDef.Tat -eq 1) {
        if (-not $dj.PSObject.Properties['tree_atlas_throttle'] -or $null -eq $dj.tree_atlas_throttle) {
            $errs.Add("$($armDef.N): missing tree_atlas_throttle object")
        } else {
            $tt = $dj.tree_atlas_throttle
            if (-not [bool]$tt.patched) { $errs.Add("$($armDef.N): tree_atlas_throttle.patched != true") }
            if (-not [bool]$tt.enabled) { $errs.Add("$($armDef.N): tree_atlas_throttle.enabled != true") }
            if (-not [bool]$tt.zero_alloc_getters) { $errs.Add("$($armDef.N): tree_atlas_throttle.zero_alloc_getters != true") }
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
function Set-Arm([int]$mqf, [int]$rbp, [int]$tat) {
    $reply = Send-Trigger (Format-SetOptTrigger $mqf $rbp $tat) -WaitDone
    if ($reply -notmatch '(^| )BPC=1( |$)' -or
        $reply -notmatch '(^| )TI=2( |$)' -or
        $reply -notmatch '(^| )ALLSRC=1( |$)' -or
        $reply -notmatch '(^| )SSC=0( |$)' -or
        $reply -notmatch '(^| )NLC=1( |$)' -or
        $reply -notmatch '(^| )NNO=1( |$)' -or
        $reply -notmatch '(^| )VLI=1( |$)' -or
        $reply -notmatch '(^| )BLI=1( |$)' -or
        $reply -notmatch '(^| )BDLC=0( |$)' -or
        $reply -notmatch '(^| )UIGC=0( |$)' -or
        $reply -notmatch "(^| )MQF=$mqf( |$)" -or
        $reply -notmatch "(^| )RBP=$rbp( |$)" -or
        $reply -notmatch "(^| )TAT=$tat( |$)" -or
        ($rbp -eq 1 -and $reply -notmatch '(^| )RBP_PATCHED=1( |$)') -or
        ($tat -eq 1 -and $reply -notmatch '(^| )TAT_PATCHED=1( |$)')) {
        throw "SET_OPT did not activate requested B-03 state: $reply"
    }
    return $reply
}
function Assert-CaptureContext($cities, [string]$label) {
    if ($cities.HasExited) { throw "Cities exited during $label." }
    if (![B03BenchWin]::Active([uint32]$cities.Id)) { throw "Cities lost foreground focus during $label." }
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
        $down = [B03BenchWin]::F8()
        if (!$down) { $released = $true }
        if ($released -and $down -and [B03BenchWin]::Active([uint32]$cities.Id)) { return }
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
    if (-not ('B03BenchImageDiff' -as [type])) {
        Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class B03BenchImageDiff {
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
    try { $b = [System.Drawing.Bitmap]::FromFile($pathB); return [B03BenchImageDiff]::Measure($a, $b) }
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
            foreach ($pair in @(@{ Stem = 'MQF2_BASE'; Mqf = 2; Rbp = 0; Tat = 0 }, @{ Stem = 'B03_RBP_TAT'; Mqf = 2; Rbp = 1; Tat = 1 })) {
                Assert-CaptureContext $cities "$($pair.Stem) $($shot.Name) screenshot"
                $null = Set-Arm $pair.Mqf $pair.Rbp $pair.Tat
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
                Write-Host "Captured $($shot.Name.ToUpperInvariant()) screenshot ($($pair.Stem)): $path" -ForegroundColor Green
                Assert-FrozenFrame $frame
            }
        }
    } finally { $null = Send-Trigger 'RESTORE_DAYTIME' -WaitDone }
    $dMad = Measure-ImageMad (Join-Path $resultDir "${location}_MQF2_BASE_day.png") (Join-Path $resultDir "${location}_B03_RBP_TAT_day.png")
    $nMad = Measure-ImageMad (Join-Path $resultDir "${location}_MQF2_BASE_night.png") (Join-Path $resultDir "${location}_B03_RBP_TAT_night.png")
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
            if ($row.PSObject.Properties['msInPresentAPI'] -and $row.msInPresentAPI) { $apiVals.Add([double]::Parse($row.msInPresentAPI, $ci)) }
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
        GpuBubbleMs = AvgList $bubVals; PresentApiMs = AvgList $apiVals
    }
}
function Format-ArmSummary($fm, $dj, $hw) {
    $rp = $dj.rebuild_pacer
    $tt = $dj.tree_atlas_throttle
    $spike = $dj.top_frame_spikes | Select-Object -First 1
    [pscustomobject]@{
        Arm = $fm.Arm
        MaxQueuedFrames = if ($dj.PSObject.Properties['max_queued_frames']) { [int]$dj.max_queued_frames } else { -1 }
        FPS = $fm.FPS; FpsNoGc = $fm.FpsNoGc
        FrameTimeMs = $fm.FrameTimeMs; P50ms = $fm.P50ms; P99ms = $fm.P99ms; P999ms = $fm.P999ms
        Low1 = $fm.Low1; Low01 = $fm.Low01; Over33 = $fm.Over33
        GpuActiveMs = $fm.GpuActiveMs; GpuSpanMs = $fm.GpuSpanMs; GpuBubbleMs = $fm.GpuBubbleMs; PresentApiMs = $fm.PresentApiMs
        MainCpuExecMs = [math]::Round((Parse-Num $dj.main_thread_cpu_total_ms_frame), 2)
        RenderThreadMs = Get-RenderThreadMs $dj
        RgCamAvgMs = Get-ZoneMetric $dj 'RenderGroup.Render(Cam)' 'incl_avg_ms'
        RgCamP99Ms = Get-ZoneMetric $dj 'RenderGroup.Render(Cam)' 'excl_p99_ms'
        RgCamMaxMs = Get-ZoneMetric $dj 'RenderGroup.Render(Cam)' 'incl_max_ms'
        TreeBeginAvgMs = Get-ZoneMetric $dj 'TreeManager.BeginRendering' 'incl_avg_ms'
        TreeBeginMaxMs = Get-ZoneMetric $dj 'TreeManager.BeginRendering' 'incl_max_ms'
        RbpCompleted = if ($rp) { [long]$rp.completed_delta } else { 0 }
        RbpDeferred = if ($rp) { [long]$rp.deferred_delta } else { 0 }
        RbpMegaCompleted = if ($rp) { [long]$rp.mega_completed_delta } else { 0 }
        RbpMegaDeferred = if ($rp) { [long]$rp.mega_deferred_delta } else { 0 }
        RbpNewImmediate = if ($rp) { [long]$rp.new_mesh_immediate_delta } else { 0 }
        RbpTreeCollisions = if ($rp) { [long]$rp.tree_collision_frames_delta } else { 0 }
        RbpMaxRebuildMs = if ($rp) { [math]::Round((Parse-Num $rp.max_rebuild_ms), 2) } else { 0.0 }
        TatShadowSkipped = if ($tt) { [long]$tt.shadow_throttled_delta } else { 0 }
        TatCamSkipped = if ($tt) { [long]$tt.camera_throttled_delta } else { 0 }
        GcGen0Delta = if ($dj.gc_collections) { [int]$dj.gc_collections.gen0_delta } else { -1 }
        GcGen2Delta = if ($dj.gc_collections) { [int]$dj.gc_collections.gen2_delta } else { -1 }
        TopSpikeMs = [math]::Round((Parse-Num $spike.wall_ms), 2)
        CitiesEvictedAvgMB = $hw.CitiesEvictedAvgMB
        CitiesSharedAvgMB = $hw.CitiesSharedAvgMB
        CitiesCopyMaxPct = $hw.CitiesCopyMaxPct
    }
}
function Show-Matrix([string]$title, $rows) {
    Write-Host "`n=== $title ===" -ForegroundColor Green
    $rows | Select-Object Arm, MaxQueuedFrames, FPS, FpsNoGc, P50ms, P99ms, P999ms, Low1, Low01, Over33, GpuActiveMs, GpuBubbleMs, PresentApiMs, RgCamAvgMs, RgCamP99Ms, RgCamMaxMs, TreeBeginAvgMs, TreeBeginMaxMs, RbpCompleted, RbpDeferred, RbpTreeCollisions, TatShadowSkipped, TatCamSkipped, GcGen0Delta, GcGen2Delta, TopSpikeMs |
        Format-Table -AutoSize | Out-Host
}
function Restore-State {
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No B03PacingAB recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe without saving before recovery.' }
    $journal = (Get-Content -LiteralPath $pending -Raw).Trim()
    if ($journal -notmatch '^(?<id>[a-f0-9]{12}) (?<dll>[A-F0-9]{64}) (?<cfg>[A-F0-9]{64}) (?<req>NONE|[A-F0-9]{64})$' -or
        $Matches.dll -ne $liveV130Hash) { throw 'Invalid B03PacingAB recovery journal.' }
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
    $arms = @(Get-ArmList $Mode)
    foreach ($loc in @('DC', 'OUT')) {
        $rows = @()
        foreach ($arm in $arms) {
            $pmPath = Join-Path $dir "pm_${loc}_$($arm.N).csv"
            $djPath = Join-Path $dir "renderdiag_${loc}_$($arm.N).json"
            if (!(Test-Path -LiteralPath $pmPath) -or !(Test-Path -LiteralPath $djPath)) { continue }
            $dj = Get-Content -LiteralPath $djPath -Raw | ConvertFrom-Json
            $hwPath = Join-Path $dir "hw_${loc}_$($arm.N).csv"
            $hw = if (Test-Path -LiteralPath $hwPath) { Summarize-HwExtSamples (Import-Csv $hwPath) } else { Summarize-HwExtSamples @() }
            $rows += Format-ArmSummary (Measure-Frames @(Get-PresentRows $pmPath) "${loc}_$($arm.N)" $CaptureSec) $dj $hw
        }
        if ($rows.Count -gt 0) {
            Show-Matrix "$loc B-03 matrix (reprocessed)" $rows
            $rows | Export-Csv -LiteralPath (Join-Path $out "matrix_${loc}.csv") -NoTypeInformation
        }
    }
    return
}

if ($SelfTest) {
    Write-Host '=== BenchB03Pacing140 SelfTest ==='
    if ((Parse-Num '3917,4') -ne 3917.4) { throw 'Czech-comma Parse-Num failed' }
    if ((Format-SetOptTrigger 0 1 1) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1 BLI=1 BDLC=0 UIGC=0 MQF=0 RBP=1 RBP_MS=4.0 TAT=1') {
        throw 'Trigger format mismatch'
    }
    if ((Get-ArmList 'All').Count -ne 6) { throw 'Expected 6 arms for Mode=All' }
    if ((Get-ArmList 'QueueSweep').Count -ne 4) { throw 'Expected 4 arms for Mode=QueueSweep' }
    if ((Get-ArmList 'RebuildAB').Count -ne 3) { throw 'Expected 3 arms for Mode=RebuildAB' }
    $mockDj = [pscustomobject]@{
        max_queued_frames = 2
        os_threads_top = @([pscustomobject]@{ start_module = 'Cities.exe+0x6E1E40'; cpu_ms_frame = 5.125 })
        rebuild_pacer = [pscustomobject]@{ patched = $true; enabled = $true; tripped = $false }
        tree_atlas_throttle = [pscustomobject]@{ patched = $true; enabled = $true; zero_alloc_getters = $true }
    }
    if ((Get-RenderThreadMs $mockDj) -ne 5.125) { throw 'Get-RenderThreadMs failed' }
    $eOk = @(Get-B03ValidationErrors ([pscustomobject]@{ N = 'B03_RBP_TAT'; Mqf = 2; Rbp = 1; Tat = 1 }) $mockDj)
    if ($eOk.Count -ne 0) { throw "Unexpected validation errors: $($eOk -join '; ')" }
    $eBad = @(Get-B03ValidationErrors ([pscustomobject]@{ N = 'MQF1'; Mqf = 1; Rbp = 0; Tat = 0 }) $mockDj)
    if ($eBad.Count -ne 1) { throw 'Expected validation failure on MQF mismatch' }
    [xml]$chk = Build-StartupConfigXml '<TurboConfig><Enabled>false</Enabled></TurboConfig>'
    if ($chk.TurboConfig.EnableRenderGroupRebuildPacer -ne 'true' -or $chk.TurboConfig.EnableTreeAtlasThrottle -ne 'true' -or $chk.TurboConfig.EnableUiGcReduction -ne 'false') {
        throw 'Build-StartupConfigXml toggle mismatch'
    }
    Write-Output 'BenchB03Pacing140 SelfTest: PASS'
    return
}

if ($Recover) { Restore-State; Check-Saves; return }

if (Test-Path -LiteralPath $pending) { throw 'Pending recovery found. Run with -Recover first.' }
if (Get-Process -Name 'Cities', 'LosslessScaling*' -ErrorAction SilentlyContinue) { throw 'Close Cities and Lossless Scaling (including tray) first.' }
foreach ($p in 'Quick120', 'FastFrustumAB', 'ShadowAB', 'BuildingLodAB', 'RenderDiag130', 'BuildingPropsAB', 'TreeInstancerAB', 'TreeInstancerSmoke', 'CombinedAB', 'ShadowCasterAB', 'NetVramDiag130', 'NetOptAB', 'VehicleLodSmoke', 'VehicleLodAB', 'BuildingLodSmoke', 'BuildingLodInstancerAB', 'V13FinalAB', 'B01DoppiAB', 'B02GcAB') {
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
$arms = @(Get-ArmList $Mode)
$lsRunning = [bool](Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue)
Write-Host ("Preflight OK [B03PacingAB]. Mode={0}, Arms={1}, SingleLaunch=True, IncludeOutskirts={2}, Screenshots={3}, Warmup={4}s, Capture={5}s, Live=v1.3.0 ({6}), DiagDLL={7}, CenterPose={8}, OutskirtsPose={9}, LS={10}." -f
    $Mode, ($arms.N -join ','), $IncludeOutskirts, $CaptureScreenshots, $WarmupSec, $CaptureSec, $liveV130Hash, (Digest $diagDll),
    $(if ($cFound) { 'FOUND' } else { 'MISSING' }), $(if ($oFound) { 'FOUND' } else { 'MISSING' }),
    $(if ($lsRunning) { 'RUNNING' } else { 'OFF' })) -ForegroundColor Green

if ($PreflightOnly -or -not $Run) {
    Write-Host 'Dry preflight complete. To run live B-03 pacing benchmark (in elevated PowerShell):'
    Write-Host '  .\scripts\BenchB03Pacing140.ps1 -Run -CaptureScreenshots'
    return
}

if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use elevated PowerShell as the same Windows user.'
}
if (!(Get-Process steam -ErrorAction SilentlyContinue)) { throw 'Start Steam normally first.' }
if (-not $cFound) { throw "Missing Dense Center pose: $poseCenter" }

if (-not ('B03BenchWin' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class B03BenchWin {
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
$diagHash = Digest $diagDll

$telProc = $null; $proc = $null; $validationFailed = $false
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
    Write-Host "Cities.exe launched (SINGLE launch, Mode=$Mode). Load CS1Turbo_Bench_Copy (MaximumQuality + CrispNordic, LS OFF)." -ForegroundColor Yellow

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
    if ($IncludeOutskirts) { $locs += @{ Key = 'OUT'; Title = 'Outskirts'; Pose = $poseOutskirts } }

    foreach ($loc in $locs) {
        Write-Host "`n=== LOCATION: $($loc.Title) ===" -ForegroundColor Cyan
        Write-Host "Press F8 to snap to locked $($loc.Title) pose and run $($arms.N -join ' -> ') (${CaptureSec}s each)." -ForegroundColor Yellow
        [console]::Beep(700, 150); Wait-F8 $proc; [console]::Beep(900, 150)
        $null = Send-Trigger ("SNAP_CAMERA " + $loc.Pose) -WaitDone
        if ($CaptureScreenshots -and $Mode -ne 'QueueSweep') { Capture-VisualPair $proc $out $loc.Pose $loc.Key }

        $rows = @()
        foreach ($arm in $arms) {
            $armKey = "$($loc.Key)_$($arm.N)"
            $optStatus = Set-Arm $arm.Mqf $arm.Rbp $arm.Tat
            Write-Host "$armKey [$optStatus] - ${WarmupSec}s warmup, ${CaptureSec}s active 1x capture" -ForegroundColor Cyan
            $null = Send-Trigger ("SNAP_CAMERA " + $loc.Pose) -WaitDone
            $startSim = Ensure-Active1x
            if ($startSim.Paused -or $startSim.Speed -ne 1) { throw "$armKey could not enter active 1x simulation." }
            for ($i = 0; $i -lt $WarmupSec; $i++) { Assert-CaptureContext $proc "$armKey warmup"; Start-Sleep -Seconds 1 }
            $startSim = Ensure-Active1x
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
            $cap = Start-Process -FilePath $pm -ArgumentList "--session_name B03$runId$armKey --process_name Cities.exe --v1_metrics --no_console_stats --timed $CaptureSec --terminate_after_timed --output_file `"$pmCsv`"" -WindowStyle Hidden -PassThru
            try {
                $null = $cap.Handle
                $deadline = (Get-Date).AddSeconds($CaptureSec + 30)
                $nextHwAt = Get-Date; $lastHwWrite = [datetime]::MinValue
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
                if (!$cap.HasExited) { Stop-Process -InputObject $cap -Force -ErrorAction SilentlyContinue; $null = $cap.WaitForExit(5000) }
                $cap.Dispose()
            }
            $null = Send-Trigger ("STOP " + $armKey) -WaitDone -TimeoutSec 20
            $endSim = Read-SimState
            if ($endSim.Paused -or $endSim.Speed -ne 1 -or $endSim.Frame -eq $startSim.Frame) { throw "$armKey did not advance simulation at 1x." }
            [pscustomobject]@{ Start = $startSim; End = $endSim; CaptureSec = $CaptureSec } | ConvertTo-Json -Depth 3 |
                Set-Content -LiteralPath (Join-Path $out "sim_${armKey}.json") -Encoding ASCII
            if ($samples.Count -gt 0) { $samples.ToArray() | Export-Csv -LiteralPath $hwCsv -NoTypeInformation }
            $hwSum = Summarize-HwExtSamples $samples
            $minSamples = [math]::Max(2, [math]::Floor($CaptureSec / 4))
            if (($hwSum.CitiesLocalAvgMB -le 0 -and $hwSum.AdapterDedAvgMB -le 0) -or $hwSum.Samples -lt $minSamples) {
                throw "$armKey - missing/incomplete 13-col VRAM telemetry ($($hwSum.Samples) samples, min=$minSamples)."
            }
            foreach ($file in "renderdiag_${armKey}.json", "renderdiag_${armKey}_zones.csv") {
                Copy-Item -LiteralPath (Join-Path $exportDir $file) -Destination (Join-Path $out $file) -Force
            }
            $dj = Get-Content -LiteralPath (Join-Path $out "renderdiag_${armKey}.json") -Raw | ConvertFrom-Json
            $errs = @(Get-B03ValidationErrors $arm $dj)
            if ($errs.Count -gt 0) {
                $validationFailed = $true
                $msg = "$($loc.Key) FAIL-FAST INVALID: " + ($errs -join '; ')
                Add-Content -LiteralPath (Join-Path $out 'validation.txt') -Value $msg
                Write-Host $msg -ForegroundColor Red
            }
            $fm = Measure-Frames @(Get-PresentRows $pmCsv $proc.Id) $armKey $CaptureSec
            $rows += Format-ArmSummary $fm $dj $hwSum
        }

        Show-Matrix "$($loc.Key) B-03 pacing matrix ($Mode)" $rows
        $rows | Export-Csv -LiteralPath (Join-Path $out "matrix_$($loc.Key).csv") -NoTypeInformation
    }

    if (-not $validationFailed) {
        'VALID' | Set-Content -LiteralPath (Join-Path $out 'validation.txt') -Encoding ASCII
        [console]::Beep(1100, 180); [console]::Beep(700, 220)
        Write-Host "`nALL phases complete [VALID]. Quit Cities.exe WITHOUT saving." -ForegroundColor Green
    } else { Write-Host "`nALL phases complete [INVALID]. Quit Cities.exe WITHOUT saving." -ForegroundColor Red }
    $proc.WaitForExit()
    "Cities exit $($proc.ExitCode)" | Set-Content -LiteralPath (Join-Path $out 'exit.txt') -Encoding ASCII
    $proc = $null
} finally {
    if ($telProc -and !$telProc.HasExited) { try { Stop-Process -Id $telProc.Id -Force -ErrorAction SilentlyContinue } catch {} }
    if ($null -ne $proc -and -not $proc.HasExited) {
        Write-Warning "Cities.exe is still running! Close it WITHOUT saving, then run: .\scripts\BenchB03Pacing140.ps1 -Recover"
    } else { Restore-State; Check-Saves; Write-Host "Save hashes OK. Results: $out" -ForegroundColor Green }
}
if ($validationFailed) { throw "B03 pacing benchmark FAIL-FAST validation failed. See $out\validation.txt" }
