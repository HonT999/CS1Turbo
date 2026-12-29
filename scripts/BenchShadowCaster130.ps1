# Single-launch TI+BPC versus TI+BPC+SSC benchmark. With no arguments, run read-only preflight.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [switch]$IncludeOutskirts,
    [switch]$CaptureScreenshots,
    [ValidateRange(0, 3600)][int]$WarmupSec = 10,
    [ValidateRange(3, 3600)][int]$CaptureSec = 45,
    [string]$ReprocessDir = '',
    [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\ShadowCasterAB'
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
    if ($null -eq $node) {
        $node = $doc.CreateElement($name)
        [void]$parent.AppendChild($node)
    }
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
    # Install all three experimental Harmony patch sets once at startup; toggle SSC via SET_OPT in memory.
    Set-XmlElement $doc $rootNode 'EnableBuildingPropsCache' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancer' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancerLod' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancerAllSources' 'true'
    Set-XmlElement $doc $rootNode 'EnableSelectiveShadowCaster' 'true'
    return $doc.OuterXml
}
function Format-SetOptTrigger([int]$ssc) {
    return "SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=$ssc"
}
function Send-Trigger([string]$command, [int]$timeoutSec = 15, [switch]$WaitDone) {
    if ($WaitDone -and (Test-Path -LiteralPath $doneFile)) {
        Remove-Item -LiteralPath $doneFile -Force
    }
    $stagedTrigger = "$triggerFile.$PID.tmp"
    try {
        [IO.File]::WriteAllText($stagedTrigger, $command.Trim())
        Move-Item -LiteralPath $stagedTrigger -Destination $triggerFile -Force
    } finally {
        if (Test-Path -LiteralPath $stagedTrigger) { Remove-Item -LiteralPath $stagedTrigger -Force }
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
function Parse-HwLine([string]$line) {
    if (-not $line -or $line -notmatch ',') { return $null }
    $parts = $line.Trim().Split(',')
    if ($parts.Count -eq 5) {
        return [pscustomobject]@{
            CpuPct       = Parse-Num $parts[0]
            CpuMaxPct    = Parse-Num $parts[1]
            Gpu3dPct     = Parse-Num $parts[2]
            VramDedMB    = Parse-Num $parts[3]
            VramSharedMB = Parse-Num $parts[4]
        }
    }
    return $null
}
function Summarize-HwSamples($samples) {
    # Windows PowerShell 5.1 cannot reliably wrap a generic List[object] in @(...).
    $arr = @()
    if ($null -ne $samples) {
        foreach ($x in $samples) { if ($null -ne $x) { $arr += $x } }
    }
    if ($arr.Count -eq 0) {
        return [pscustomobject]@{ Samples = 0; VramDedAvgMB = -1; VramDedMaxMB = -1; VramSharedAvgMB = -1; Gpu3dAvgPct = -1 }
    }
    $ded = @($arr | ForEach-Object { Parse-Num $_.VramDedMB })
    $shd = @($arr | ForEach-Object { Parse-Num $_.VramSharedMB })
    $gpu = @($arr | ForEach-Object { Parse-Num $_.Gpu3dPct })
    [pscustomobject]@{
        Samples         = $ded.Count
        VramDedAvgMB    = [math]::Round(($ded | Measure-Object -Average).Average, 1)
        VramDedMaxMB    = [math]::Round(($ded | Measure-Object -Maximum).Maximum, 1)
        VramSharedAvgMB = [math]::Round(($shd | Measure-Object -Average).Average, 1)
        Gpu3dAvgPct     = [math]::Round(($gpu | Measure-Object -Average).Average, 1)
    }
}
function Measure-ImageMad([string]$pathA, [string]$pathB) {
    Add-Type -AssemblyName System.Drawing
    if (-not ('ShadowCasterImageDiff' -as [type])) {
        Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class ShadowCasterImageDiff {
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
        if ($a.Width -ne $b.Width -or $a.Height -ne $b.Height) { throw 'Screenshot dimensions differ.' }
        return [ShadowCasterImageDiff]::Measure($a, $b)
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
    $gpuVals = New-Object 'System.Collections.Generic.List[double]'
    $apiVals = New-Object 'System.Collections.Generic.List[double]'
    $ci = [cultureinfo]::InvariantCulture
    foreach ($row in $groups[0].Group) {
        $v = [double]::Parse($row.MsBetweenPresents, $ci)
        if ($v -gt 0 -and $v -lt 60000) {
            $values.Add($v)
            if ($row.PSObject.Properties['msGPUActive'] -and $row.msGPUActive) { $gpuVals.Add([double]::Parse($row.msGPUActive, $ci)) }
            if ($row.PSObject.Properties['msInPresentAPI'] -and $row.msInPresentAPI) { $apiVals.Add([double]::Parse($row.msInPresentAPI, $ci)) }
        }
    }
    $n = $values.Count
    $sum = ($values.ToArray() | Measure-Object -Sum).Sum
    if ($n -lt 60 -or $sum -lt (($targetSec - 2) * 1000) -or $sum -gt (($targetSec + 2) * 1000)) {
        throw "$label - incomplete capture ($sum ms; expected $targetSec s)"
    }
    $values.Sort()
    function Low($q) {
        $k = [math]::Ceiling($n * $q); $t = 0.0
        for ($j = 1; $j -le $k; $j++) { $t += $values[$n - $j] }
        [math]::Round(1000 * $k / $t, 2)
    }
    [pscustomobject]@{
        Arm          = $label
        FPS          = [math]::Round(1000 * $n / $sum, 2)
        FrameTimeMs  = [math]::Round($sum / $n, 2)
        GpuActiveMs  = if ($gpuVals.Count) { [math]::Round(($gpuVals.ToArray() | Measure-Object -Average).Average, 2) } else { 0.0 }
        PresentApiMs = if ($apiVals.Count) { [math]::Round(($apiVals.ToArray() | Measure-Object -Average).Average, 2) } else { 0.0 }
        Low1         = Low 0.01
        Low01        = Low 0.001
        P99ms        = [math]::Round($values[[math]::Ceiling($n * 0.99) - 1], 2)
        P999ms       = [math]::Round($values[[math]::Ceiling($n * 0.999) - 1], 2)
        Over33       = @($values.ToArray() | Where-Object { $_ -gt (1000 / 30) }).Count
    }
}
function Get-ZoneMetric($dj, [string]$zoneName, [string]$field) {
    if ($null -eq $dj -or $null -eq $dj.zones) { return 0.0 }
    $z = $dj.zones | Where-Object { $_.zone -eq $zoneName } | Select-Object -First 1
    if ($null -eq $z -or $null -eq $z.PSObject.Properties[$field]) { return 0.0 }
    return [math]::Round((Parse-Num $z.$field), 4)
}
function Get-ManagerMetric($dj, [string]$mgrName, [string]$field) {
    if ($null -eq $dj -or $null -eq $dj.draw_call_data_snapshot -or $null -eq $dj.draw_call_data_snapshot.managers) { return 0 }
    $m = $dj.draw_call_data_snapshot.managers | Where-Object { $_.name -eq $mgrName } | Select-Object -First 1
    if ($null -eq $m -or $null -eq $m.PSObject.Properties[$field]) { return 0 }
    return [int]$m.$field
}

function Format-ArmSummary($fm, $dj, $hw) {
    $ssc = $dj.selective_shadow_caster
    $spike = $dj.top_frame_spikes | Select-Object -First 1
    [pscustomobject]@{
        Arm                   = $fm.Arm
        FPS                   = $fm.FPS
        FrameTimeMs           = $fm.FrameTimeMs
        GpuActiveMs           = $fm.GpuActiveMs
        PresentApiMs          = $fm.PresentApiMs
        Low1                  = $fm.Low1
        Low01                 = $fm.Low01
        P99ms                 = $fm.P99ms
        P999ms                = $fm.P999ms
        Over33                = $fm.Over33
        MainCpuCyclesM        = [math]::Round((Parse-Num $dj.main_thread_cycles_frame) / 1e6, 2)
        MainCpuExecMs         = [math]::Round((Parse-Num $dj.main_thread_cpu_total_ms_frame), 2)
        MainWaitMs            = [math]::Round((Parse-Num $dj.main_thread_blocked_or_wait_ms_frame), 2)
        CameraMainMs          = Get-ZoneMetric $dj 'Camera.main(PreCull..Post)' 'excl_avg_ms'
        PropMgrMs             = Get-ZoneMetric $dj 'PropManager.EndRendering' 'excl_avg_ms'
        CitizenMgrMs          = Get-ZoneMetric $dj 'CitizenManager.EndRendering' 'excl_avg_ms'
        OsNonMainCpuMs        = [math]::Round((Parse-Num $dj.os_threads_summary.non_main_cpu_ms_frame), 2)
        TreeRealSubmissions   = Get-ManagerMetric $dj 'TreeManager' 'real_submissions'
        RealSubmissions       = [int]$dj.draw_call_data_snapshot.total_real_submissions
        BpcHitsDelta          = [long]$dj.building_props_cache.hits_delta
        GcGen0Delta           = if ($dj.gc_collections) { [int]$dj.gc_collections.gen0_delta } else { -1 }
        TopSpikeMs            = [math]::Round((Parse-Num $spike.wall_ms), 2)
        TopSpikeZone          = if ($spike) { "$($spike.top_zone)" } else { 'N/A' }
        SscTotalSkipped       = [long]$ssc.total_skipped
        SscPropLodSkipped     = [long]$ssc.skipped_prop_lod
        SscCitizenLodSkipped  = [long]$ssc.skipped_citizen_lod
        SscNearFlatSkipped    = [long]$ssc.skipped_prop_near_flat
        HwVramDedAvgMB        = $hw.VramDedAvgMB
        HwVramSharedAvgMB     = $hw.VramSharedAvgMB
        HwGpu3dAvgPct         = $hw.Gpu3dAvgPct
    }
}
function Compare-Arms($baseline, $enabled) {
    foreach ($metric in $baseline.PSObject.Properties.Name) {
        if ($metric -eq 'Arm') { continue }
        $a = $baseline.$metric
        $b = $enabled.$metric
        [pscustomobject]@{
            Metric       = $metric
            TI_BPC       = $a
            TI_BPC_SSC   = $b
            SSC_vs_Base  = if ($metric -ne 'TopSpikeZone') { [math]::Round($b - $a, 3) } else { $null }
            Pct          = if ($metric -ne 'TopSpikeZone' -and [double]$a -ne 0) { [math]::Round(100.0 * ([double]$b - [double]$a) / [math]::Abs([double]$a), 1) } else { $null }
        }
    }
}
function Get-ArmValidationErrors($json, [bool]$sscOn, [string]$label) {
    $ti = $json.tree_instancer
    $bpc = $json.building_props_cache
    $ssc = $json.selective_shadow_caster
    if ($null -eq $ti) { "${label}: missing tree_instancer" }
    else {
        if ($true -cne $ti.enabled) { "${label}: TI enabled must be true" }
        if ('Indirect' -cne $ti.backend) { "${label}: TI backend must be Indirect" }
        if ($true -cne $ti.all_sources_enabled) { "${label}: TI all_sources_enabled must be true" }
        if ($false -cne $ti.tripped) { "${label}: TI tripped must be false" }
        if ($null -eq $ti.flush_errors -or 0 -ne $ti.flush_errors) { "${label}: TI flush_errors must be 0" }
    }
    if ($null -eq $bpc) { "${label}: missing building_props_cache" }
    else {
        if ($true -cne $bpc.enabled) { "${label}: BPC enabled must be true" }
        if ($null -eq $bpc.hits_delta -or $bpc.hits_delta -le 0) { "${label}: BPC hits_delta must be positive" }
        if ($false -cne $bpc.tripped) { "${label}: BPC tripped must be false" }
    }
    if ($null -eq $ssc) { "${label}: missing selective_shadow_caster" }
    else {
        if ($sscOn -cne $ssc.enabled) { "${label}: SSC enabled must be $sscOn" }
        if ($false -cne $ssc.tripped) { "${label}: SSC tripped must be false" }
        foreach ($field in 'total_skipped', 'skipped_prop_lod', 'skipped_citizen_lod', 'skipped_prop_near_flat') {
            if ($null -eq $ssc.$field -or $ssc.$field -lt 0) { "${label}: SSC missing/negative $field" }
        }
        if ($sscOn) {
            if ($true -cne $ssc.patched) { "${label}: SSC patched must be true" }
            if ($false -cne $ssc.tripped) { "${label}: SSC tripped must be false" }
            if ($null -eq $ssc.total_skipped -or $ssc.total_skipped -le 0) { "${label}: SSC total_skipped must be positive" }
        } elseif (0 -ne $ssc.total_skipped) { "${label}: BASE SSC total_skipped must be 0" }
    }
}
function Assert-ValidArm($json, [bool]$sscOn, [string]$label) {
    $errors = @(Get-ArmValidationErrors $json $sscOn $label)
    if ($errors.Count) { throw ($errors -join '; ') }
}
function Get-PresentRows([string]$csv, [int]$citiesId = 0) {
    $rows = @(Import-Csv -LiteralPath $csv | Where-Object { $_.Application -eq 'Cities.exe' })
    if ($citiesId) { return $rows | Where-Object { [int]$_.ProcessID -eq $citiesId } }
    $groups = @($rows | Group-Object ProcessID)
    if ($groups.Count -ne 1 -or !$groups[0].Name) { throw "Expected one Cities process in $csv." }
    return $groups[0].Group
}
function Read-Arm([string]$sourceDir, [string]$label, [bool]$sscOn, [int]$citiesId = 0) {
    $json = Get-Content -LiteralPath (Join-Path $sourceDir "renderdiag_$label.json") -Raw | ConvertFrom-Json
    Assert-ValidArm $json $sscOn $label
    $frames = @(Get-PresentRows (Join-Path $sourceDir "$label.csv") $citiesId)
    $metrics = Measure-Frames $frames $label $CaptureSec
    $hwPath = Join-Path $sourceDir "hw_$label.csv"
    $samples = if (Test-Path -LiteralPath $hwPath) { Import-Csv -LiteralPath $hwPath }
    $hw = Summarize-HwSamples $samples
    if ($hw.VramDedAvgMB -le 0 -or $hw.Samples -lt [math]::Max(2, [math]::Floor($CaptureSec / 4))) {
        throw "$label - missing/incomplete 1 Hz VRAM telemetry ($($hw.Samples) samples)."
    }
    return Format-ArmSummary $metrics $json $hw
}
function Publish-Pair($baseline, $enabled, [string]$location, [string]$analysisDir) {
    $comparison = @(Compare-Arms $baseline $enabled)
    if ($analysisDir) {
        $comparison | Export-Csv -LiteralPath (Join-Path $analysisDir "comparison_$location.csv") -NoTypeInformation
    }
    Write-Host "`n$location comparison (TI+BPC vs TI+BPC+SSC)" -ForegroundColor Cyan
    $comparison | Format-Table -AutoSize | Out-Host
}
function Show-VisualDiff([string]$sourceDir, [string]$analysisDir, [string]$location = 'DC') {
    $day = Measure-ImageMad (Join-Path $sourceDir "${location}_BASE_day.png") (Join-Path $sourceDir "${location}_SSC_day.png")
    $night = Measure-ImageMad (Join-Path $sourceDir "${location}_BASE_night.png") (Join-Path $sourceDir "${location}_SSC_night.png")
    $inv = [cultureinfo]::InvariantCulture
    $pass = ($day -lt 2.0 -and $night -lt 2.0)
    $message = "$location VisualDiff(day=$($day.ToString('F4', $inv)), night=$($night.ToString('F4', $inv)))"
    Write-Host $message -ForegroundColor Cyan
    if ($analysisDir) { Set-Content -LiteralPath (Join-Path $analysisDir "visual_diff_$location.txt") -Value $message -Encoding ASCII }
    if (-not $pass) {
        Write-Warning "$location VisualDiff exceeds full RGB MAD < 2.0 gate (day=$($day.ToString('F4', $inv)), night=$($night.ToString('F4', $inv)))."
    }
    return [pscustomobject]@{
        Location = $location
        Day      = $day
        Night    = $night
        Pass     = $pass
        Message  = $message
    }
}
function Restore-State {
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No ShadowCasterAB recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe without saving before recovery.' }
    $journal = (Get-Content -LiteralPath $pending -Raw).Trim()
    if ($journal -notmatch '^(?<id>[a-f0-9]{12}) (?<dll>[A-F0-9]{64}) (?<cfg>[A-F0-9]{64}) (?<req>NONE|[A-F0-9]{64})$' -or
        $Matches.dll -ne $rcHash) { throw 'Invalid ShadowCasterAB recovery journal.' }
    $backupFolder = Join-Path $base $Matches.id
    $cfgHash = $Matches.cfg
    $reqHash = $Matches.req
    $bakDll = Join-Path $backupFolder 'CS1Turbo.dll'
    $bakCfg = Join-Path $backupFolder 'CS1Turbo_Config.xml'
    $bakReq = Join-Path $backupFolder 'CS1Turbo_BenchRequest.json'
    Check-File $bakDll $rcHash
    Check-File $bakCfg $cfgHash
    if ($reqHash -ne 'NONE') { Check-File $bakReq $reqHash }
    Copy-Item -LiteralPath $bakDll -Destination $dll -Force
    Check-File $dll $rcHash
    Copy-Item -LiteralPath $bakCfg -Destination $cfg -Force
    Check-File $cfg $cfgHash
    if ($reqHash -ne 'NONE') {
        Copy-Item -LiteralPath $bakReq -Destination $benchReqFile -Force
        Check-File $benchReqFile $reqHash
    } elseif (Test-Path -LiteralPath $benchReqFile) {
        Remove-Item -LiteralPath $benchReqFile -Force
    }
    foreach ($path in $triggerFile, $doneFile) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
    Remove-Item -LiteralPath $pending -Force
    Write-Host 'Live RC DLL, XML config, and benchmark request restored.' -ForegroundColor Green
}
function Read-SimState {
    $reply = Send-Trigger 'GET_SIM_STATE' -WaitDone
    if ($reply -notmatch '^SIM_STATE PAUSED=([01]) SPEED=(\d+) FRAME=(\d+)$') {
        throw "Unexpected simulation state: $reply"
    }
    [pscustomobject]@{ Paused = ($Matches[1] -eq '1'); Speed = [int]$Matches[2]; Frame = [uint32]$Matches[3] }
}
function Set-Arm([int]$ssc) {
    $reply = Send-Trigger (Format-SetOptTrigger $ssc) -WaitDone
    if ($reply -notmatch "(^| )SSC=$ssc( |$)" -or ($ssc -eq 1 -and $reply -notmatch '(^| )SSC_PATCHED=1( |$)')) {
        throw "SET_OPT did not activate requested SSC state: $reply"
    }
    return $reply
}
function Assert-CaptureContext($cities, [string]$label) {
    if ($cities.HasExited) { throw "Cities exited during $label." }
    if (![ShadowCasterAbWin]::Active($cities.Id)) { throw "Cities lost foreground focus during $label." }
    if (Get-Process LosslessScaling -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during benchmark.' }
}
function Assert-FrozenFrame([uint32]$frame) {
    $state = Read-SimState
    if (!$state.Paused -or $state.Frame -ne $frame) { throw "Screenshot tick changed ($frame to $($state.Frame))." }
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
            foreach ($ssc in 0, 1) {
                $stem = if ($ssc) { 'SSC' } else { 'BASE' }
                Assert-CaptureContext $cities "$stem screenshot"
                $null = Set-Arm $ssc
                Start-Sleep -Milliseconds 600
                Assert-FrozenFrame $frame
                $path = Join-Path $resultDir "${location}_${stem}_$($shot.Name).png"
                if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
                $null = Send-Trigger ("CAPTURE_PNG " + $path) -WaitDone
                $deadline = (Get-Date).AddSeconds(15)
                $ready = $false
                while ((Get-Date) -lt $deadline) {
                    if ((Test-Path -LiteralPath $path) -and (Get-Item -LiteralPath $path).Length -gt 0) {
                        try {
                            $fs = [IO.File]::Open($path, 'Open', 'Read', 'None')
                            $fs.Close()
                            $fs.Dispose()
                            $ready = $true
                            break
                        } catch { }
                    }
                    Start-Sleep -Milliseconds 200
                }
                if (-not $ready) { throw "Screenshot was not written/closed cleanly: $path" }
                Write-Host "Captured $($shot.Name.ToUpperInvariant()) screenshot ($stem): $path" -ForegroundColor Green
                Assert-CaptureContext $cities "$stem screenshot"
                Assert-FrozenFrame $frame
            }
        }
    } finally {
        $null = Send-Trigger 'RESTORE_DAYTIME' -WaitDone
    }
    Assert-FrozenFrame $frame
    Set-Content -LiteralPath (Join-Path $resultDir "visual_tick_$location.txt") -Value "Paused simulation frame: $frame" -Encoding ASCII
    return Show-VisualDiff $resultDir $resultDir $location
}
function Wait-F8($cities) {
    $released = $false
    $deadline = (Get-Date).AddMinutes(15)
    while ((Get-Date) -lt $deadline) {
        if ($cities.HasExited) { throw 'Cities closed before F8.' }
        if (Get-Process LosslessScaling -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during benchmark.' }
        $down = [ShadowCasterAbWin]::F8()
        if (!$down) { $released = $true }
        if ($released -and $down -and [ShadowCasterAbWin]::Active($cities.Id)) { return }
        Start-Sleep -Milliseconds 80
    }
    throw 'F8 timeout.'
}
function Invoke-Arm($cities, [string]$pose, [string]$resultDir, [string]$sessionId, [string]$label, [int]$ssc) {
    $reply = Set-Arm $ssc
    Write-Host "$label [$reply] - ${WarmupSec}s warmup, ${CaptureSec}s active capture" -ForegroundColor Cyan
    $null = Send-Trigger ("SNAP_CAMERA " + $pose) -WaitDone
    $null = Send-Trigger 'SET_SPEED 1' -WaitDone
    $null = Send-Trigger 'SET_PAUSED 0' -WaitDone
    for ($i = 0; $i -lt $WarmupSec; $i++) {
        Assert-CaptureContext $cities "$label warmup"
        Start-Sleep -Seconds 1
    }
    $startSim = Read-SimState
    if ($startSim.Paused -or $startSim.Speed -ne 1) { throw "$label is not running at 1x." }
    Assert-CaptureContext $cities $label
    foreach ($file in "renderdiag_$label.json", "renderdiag_${label}_zones.csv") {
        $old = Join-Path $exportDir $file
        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force }
    }
    $null = Send-Trigger ("START " + $label)
    $csv = Join-Path $resultDir "$label.csv"
    $samples = New-Object 'System.Collections.Generic.List[object]'
    $hwPath = Join-Path $resultDir 'hw_telemetry.txt'
    $cap = Start-Process -FilePath $pm -ArgumentList "--session_name SSC$sessionId$label --process_name Cities.exe --v1_metrics --no_console_stats --timed $CaptureSec --terminate_after_timed --output_file `"$csv`"" -WindowStyle Hidden -PassThru
    try {
        $null = $cap.Handle
        $deadline = (Get-Date).AddSeconds($CaptureSec + 30)
        $nextHwAt = Get-Date
        $lastHwWrite = [datetime]::MinValue
        while (!$cap.WaitForExit(250)) {
            Assert-CaptureContext $cities $label
            $now = Get-Date
            if ($now -gt $deadline) { throw "PresentMon timeout ($label)." }
            if ($now -ge $nextHwAt) {
                $nextHwAt = $now.AddSeconds(1)
                $file = Get-Item -LiteralPath $hwPath -ErrorAction SilentlyContinue
                if ($file -and $file.LastWriteTimeUtc -gt $lastHwWrite) {
                    $sample = Parse-HwLine (Get-Content -LiteralPath $hwPath -Raw -ErrorAction SilentlyContinue)
                    if ($sample) { $samples.Add($sample); $lastHwWrite = $file.LastWriteTimeUtc }
                }
            }
        }
        if ($cap.ExitCode -ne 0) { throw "PresentMon exited $($cap.ExitCode) ($label)." }
    } finally {
        if (!$cap.HasExited) {
            Stop-Process -InputObject $cap -Force -ErrorAction SilentlyContinue
            $null = $cap.WaitForExit(5000)
        }
        $cap.Dispose()
    }
    $null = Send-Trigger ("STOP " + $label) -WaitDone -TimeoutSec 20
    $endSim = Read-SimState
    if ($endSim.Paused -or $endSim.Speed -ne 1 -or $endSim.Frame -eq $startSim.Frame) {
        throw "$label did not advance simulation at 1x."
    }
    [pscustomobject]@{ Start = $startSim; End = $endSim; CaptureSec = $CaptureSec } | ConvertTo-Json -Depth 3 |
        Set-Content -LiteralPath (Join-Path $resultDir "sim_$label.json") -Encoding ASCII
    if ($samples.Count) {
        $samples.ToArray() | Export-Csv -LiteralPath (Join-Path $resultDir "hw_$label.csv") -NoTypeInformation
    }
    foreach ($file in "renderdiag_$label.json", "renderdiag_${label}_zones.csv") {
        Copy-Item -LiteralPath (Join-Path $exportDir $file) -Destination (Join-Path $resultDir $file)
    }
    return Read-Arm $resultDir $label ($ssc -eq 1) $cities.Id
}

if ($SelfTest) {
    $xml = Build-StartupConfigXml '<TurboConfig><Enabled>false</Enabled><SafeMode>true</SafeMode></TurboConfig>'
    [xml]$doc = $xml
    $tc = $doc.TurboConfig
    if ($tc.Enabled -ne 'true' -or $tc.SafeMode -ne 'false' -or $tc.Profile -ne 'MaximumQuality' -or
        $tc.VisualPreset -ne 'CrispNordic' -or $tc.EnableRealisticLighting -ne 'true' -or
        $tc.EnableCleanFog -ne 'true' -or $tc.EnableShadowBloomPolish -ne 'true' -or
        $tc.EnableAdaptiveQuality -ne 'false' -or $tc.EnableDynamicResolution -ne 'false' -or
        $tc.EnableBuildingPropsCache -ne 'true' -or $tc.EnableTreeInstancer -ne 'true' -or
        $tc.EnableTreeInstancerLod -ne 'true' -or $tc.EnableTreeInstancerAllSources -ne 'true' -or
        $tc.EnableSelectiveShadowCaster -ne 'true') {
        throw 'Build-StartupConfigXml self-test failed.'
    }
    if ((Format-SetOptTrigger 0) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0' -or
        (Format-SetOptTrigger 1) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=1') {
        throw 'Format-SetOptTrigger self-test failed.'
    }
    $s1 = Parse-HwLine '12.0,55.0,66.5,3930.0,340.0'
    $s2 = Parse-HwLine '14.0,60.0,68.5,3940.0,350.0'
    $hwArr = Summarize-HwSamples @($s1, $s2)
    if ($hwArr.Samples -ne 2 -or $hwArr.VramDedAvgMB -ne 3935.0 -or $hwArr.VramDedMaxMB -ne 3940.0 -or
        $hwArr.VramSharedAvgMB -ne 345.0 -or $hwArr.Gpu3dAvgPct -ne 67.5) {
        throw 'Array Summarize-HwSamples self-test failed.'
    }
    $hwList = New-Object 'System.Collections.Generic.List[object]'
    $hwEmpty = Summarize-HwSamples $hwList
    if ($hwEmpty.Samples -ne 0 -or $hwEmpty.VramDedAvgMB -ne -1) {
        throw 'Empty List[object] Summarize-HwSamples self-test failed.'
    }
    $hwList.Add($s1); $hwList.Add($null); $hwList.Add($s2)
    $hwPop = Summarize-HwSamples $hwList
    if ($hwPop.Samples -ne 2 -or $hwPop.VramDedAvgMB -ne 3935.0) {
        throw 'Populated List[object] Summarize-HwSamples self-test failed.'
    }
    $hwCz = Summarize-HwSamples @(
        [pscustomobject]@{ VramDedMB = '3917,4'; VramSharedMB = '693,9'; Gpu3dPct = '71' },
        [pscustomobject]@{ VramDedMB = '3907';   VramSharedMB = '693,9'; Gpu3dPct = '68' }
    )
    if ($hwCz.Samples -ne 2 -or $hwCz.VramDedAvgMB -ne 3912.2 -or $hwCz.VramSharedAvgMB -ne 693.9 -or $hwCz.Gpu3dAvgPct -ne 69.5) {
        throw "Czech-comma CSV Summarize-HwSamples self-test failed: $($hwCz | ConvertTo-Json -Compress)"
    }
    Add-Type -AssemblyName System.Drawing
    $tmpA = Join-Path $env:TEMP ('ssc_mad_a_' + [guid]::NewGuid().ToString('N') + '.png')
    $tmpB = Join-Path $env:TEMP ('ssc_mad_b_' + [guid]::NewGuid().ToString('N') + '.png')
    $bmpA = $null; $bmpB = $null
    try {
        $bmpA = New-Object System.Drawing.Bitmap 16, 16
        $bmpB = New-Object System.Drawing.Bitmap 16, 16
        $cA = [System.Drawing.Color]::FromArgb(255, 100, 120, 140)
        $cB = [System.Drawing.Color]::FromArgb(255, 110, 130, 150)
        for ($y = 0; $y -lt 16; $y++) {
            for ($x = 0; $x -lt 16; $x++) {
                $bmpA.SetPixel($x, $y, $cA)
                $bmpB.SetPixel($x, $y, $cB)
            }
        }
        $bmpA.Save($tmpA, [System.Drawing.Imaging.ImageFormat]::Png)
        $bmpB.Save($tmpB, [System.Drawing.Imaging.ImageFormat]::Png)
        $bmpA.Dispose(); $bmpA = $null
        $bmpB.Dispose(); $bmpB = $null
        $madSame = Measure-ImageMad $tmpA $tmpA
        $madDiff = Measure-ImageMad $tmpA $tmpB
        if ([math]::Abs($madSame) -gt 0.0001 -or [math]::Abs($madDiff - 10.0) -gt 0.0001) {
            throw "Measure-ImageMad self-test failed: same=$madSame diff=$madDiff"
        }
    } finally {
        if ($null -ne $bmpA) { $bmpA.Dispose() }
        if ($null -ne $bmpB) { $bmpB.Dispose() }
        foreach ($p in $tmpA, $tmpB) {
            if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
        }
    }
    $mkJson = {
        param([bool]$sscOn, [bool]$sscPatched, [long]$skipped, [string]$tiBackend, [long]$bpcHits)
        [pscustomobject]@{
            main_thread_cycles_frame = 99000000
            main_thread_cpu_total_ms_frame = 10.5
            main_thread_blocked_or_wait_ms_frame = 16.0
            zones = @(
                [pscustomobject]@{ zone = 'Camera.main(PreCull..Post)'; excl_avg_ms = 7.4 },
                [pscustomobject]@{ zone = 'PropManager.EndRendering'; excl_avg_ms = 0.35 },
                [pscustomobject]@{ zone = 'CitizenManager.EndRendering'; excl_avg_ms = 1.4 }
            )
            os_threads_summary = [pscustomobject]@{ non_main_cpu_ms_frame = 24.0 }
            draw_call_data_snapshot = [pscustomobject]@{
                total_real_submissions = 1409
                managers = @([pscustomobject]@{ name = 'TreeManager'; real_submissions = 15 })
            }
            tree_instancer = [pscustomobject]@{
                enabled = $true; backend = $tiBackend; all_sources_enabled = $true
                tripped = $false; flush_errors = 0
            }
            building_props_cache = [pscustomobject]@{
                enabled = $true; hits_delta = $bpcHits; tripped = $false
            }
            selective_shadow_caster = [pscustomobject]@{
                enabled = $sscOn; patched = $sscPatched; tripped = $false
                total_skipped = $skipped; skipped_prop_lod = $skipped
                skipped_citizen_lod = 0; skipped_prop_near_flat = 0
            }
            gc_collections = [pscustomobject]@{ gen0_delta = 0 }
            top_frame_spikes = @([pscustomobject]@{ wall_ms = 41.2; top_zone = 'RenderGroup.Render(Cam)' })
        }
    }
    $jBase = & $mkJson $false $true 0 'Indirect' 10000
    $jSsc  = & $mkJson $true  $true 1234 'Indirect' 10000
    if ((Get-ArmValidationErrors $jBase $false 'DC_BASE').Count -ne 0) { throw 'Valid BASE rejected.' }
    if ((Get-ArmValidationErrors $jSsc  $true  'DC_SSC').Count -ne 0) { throw 'Valid SSC rejected.' }
    if ((Get-ArmValidationErrors (& $mkJson $false $true 5 'Indirect' 10000) $false 'DC_BASE').Count -eq 0) { throw 'BASE with skipped>0 must be rejected.' }
    if ((Get-ArmValidationErrors (& $mkJson $true  $true 0 'Indirect' 10000) $true  'DC_SSC').Count -eq 0) { throw 'SSC with skipped=0 must be rejected.' }
    if ((Get-ArmValidationErrors (& $mkJson $true  $false 1234 'Indirect' 10000) $true 'DC_SSC').Count -eq 0) { throw 'SSC with patched=false must be rejected.' }
    if ((Get-ArmValidationErrors (& $mkJson $true  $true 1234 'None' 10000) $true 'DC_SSC').Count -eq 0) { throw 'TI backend=None must be rejected.' }
    if ((Get-ArmValidationErrors (& $mkJson $true  $true 1234 'Indirect' 0) $true 'DC_SSC').Count -eq 0) { throw 'BPC hits_delta=0 must be rejected.' }
    $rows = 1..1500 | ForEach-Object {
        [pscustomobject]@{ SwapChainAddress = 'A'; MsBetweenPresents = '30.0'; msGPUActive = '17.8'; msInPresentAPI = '0.8' }
    }
    $fm = Measure-Frames $rows 'DC_SSC' 45
    $sumBase = Format-ArmSummary $fm $jBase $hwArr
    $sumSsc  = Format-ArmSummary $fm $jSsc  $hwArr
    $cmp = @(Compare-Arms $sumBase $sumSsc)
    if ($sumSsc.SscTotalSkipped -ne 1234 -or $cmp.Count -lt 20 -or -not ($cmp[0].PSObject.Properties['Pct'])) {
        throw 'Format-ArmSummary/Compare-Arms self-test failed.'
    }
    Write-Host 'BenchShadowCaster130 synthetic self-test: PASS'
    return
}

if ($Recover) { Restore-State; Check-Saves; return }

if ($ReprocessDir) {
    $srcDir = (Resolve-Path -LiteralPath $ReprocessDir).Path
    $out = if ($OutDir) { $OutDir } else { $srcDir }
    if (-not (Test-Path -LiteralPath $out)) { New-Item -ItemType Directory -Force -Path $out | Out-Null }
    $allRows = New-Object 'System.Collections.Generic.List[object]'
    $locs = @('DC')
    if (Test-Path -LiteralPath (Join-Path $srcDir 'renderdiag_OUT_BASE.json')) { $locs += 'OUT' }
    foreach ($locKey in $locs) {
        $baseArm = Read-Arm $srcDir "${locKey}_BASE" $false
        $sscArm  = Read-Arm $srcDir "${locKey}_SSC"  $true
        $allRows.Add($baseArm)
        $allRows.Add($sscArm)
        Publish-Pair $baseArm $sscArm $locKey $out
        $dayB = Join-Path $srcDir "${locKey}_BASE_day.png"
        $dayS = Join-Path $srcDir "${locKey}_SSC_day.png"
        $nitB = Join-Path $srcDir "${locKey}_BASE_night.png"
        $nitS = Join-Path $srcDir "${locKey}_SSC_night.png"
        if ((Test-Path -LiteralPath $dayB) -and (Test-Path -LiteralPath $dayS) -and
            (Test-Path -LiteralPath $nitB) -and (Test-Path -LiteralPath $nitS)) {
            $null = Show-VisualDiff $srcDir $out $locKey
        }
    }
    $allRows.ToArray() | Export-Csv -LiteralPath (Join-Path $out 'results.csv') -NoTypeInformation
    return
}

if (Test-Path -LiteralPath $pending) { throw 'Pending ShadowCasterAB recovery exists. Run -Recover first.' }
if (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue) { throw 'Close Cities and Lossless Scaling (including tray) first.' }
foreach ($p in 'Quick120', 'FastFrustumAB', 'ShadowAB', 'BuildingLodAB', 'RenderDiag130', 'BuildingPropsAB', 'TreeInstancerAB', 'TreeInstancerSmoke', 'CombinedAB') {
    if (Test-Path -LiteralPath (Join-Path $root "benchmarks\backup\$p\pending.txt")) { throw "Pending $p recovery exists." }
}

$mods = @(Get-ChildItem (Join-Path $local 'Addons\Mods') -Filter CS1Turbo.dll -File -Recurse)
if ($mods.Count -ne 1 -or $mods[0].FullName -ne $dll) { throw 'Ambiguous local CS1Turbo.dll installation.' }
Check-File $dll $rcHash
if (-not (Test-Path -LiteralPath $diagDll)) { throw "Missing RENDER_DIAG build: $diagDll. Run scripts\build.ps1 -RenderDiag first." }
Check-File $pm $pmHash
if (-not (Test-Path -LiteralPath $collector)) { throw "Missing collector: $collector" }
Check-Saves

$diagHash = Digest $diagDll
$centerPoseState = if (Test-Path -LiteralPath $poseCenter) { 'FOUND' } else { 'NEW' }
$outPoseState = if (Test-Path -LiteralPath $poseOutskirts) { 'FOUND' } else { 'NEW' }
Write-Host "Preflight OK [ShadowCasterAB]. SingleLaunch=True, IncludeOutskirts=$($IncludeOutskirts.IsPresent), Screenshots=$($CaptureScreenshots.IsPresent), Warmup=${WarmupSec}s, Capture=${CaptureSec}s, Live=v1.2.3 RC ($rcHash), DiagDLL=$diagHash, CenterPose=$centerPoseState, OutskirtsPose=$outPoseState, LS=OFF." -ForegroundColor Green
if (!$Run) { Write-Host 'Read-only preflight. Live benchmark requires -Run (in elevated PowerShell).' -ForegroundColor Cyan; return }

if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use elevated PowerShell as the same Windows user.'
}
if (!(Get-Process steam -ErrorAction SilentlyContinue)) { throw 'Start Steam normally first.' }

if (-not ('ShadowCasterAbWin' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ShadowCasterAbWin {
 [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
 [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint id);
 [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
 static uint Owner(IntPtr h){ uint id; GetWindowThreadProcessId(h, out id); return id; }
 public static bool Active(uint id){ return Owner(GetForegroundWindow()) == id; }
 public static bool F8(){ return GetAsyncKeyState(0x77) < 0; }
}
'@
}

$id = [guid]::NewGuid().ToString('N').Substring(0, 12)
$dir = Join-Path $base $id
New-Item -ItemType Directory -Force -Path $dir | Out-Null
New-Item -ItemType Directory -Force -Path $exportDir | Out-Null

$origCfgRaw = Get-Content -LiteralPath $cfg -Raw
$origCfgHash = Digest $cfg
Copy-Item -LiteralPath $dll -Destination (Join-Path $dir 'CS1Turbo.dll') -Force
Copy-Item -LiteralPath $cfg -Destination (Join-Path $dir 'CS1Turbo_Config.xml') -Force
Check-File (Join-Path $dir 'CS1Turbo.dll') $rcHash
Check-File (Join-Path $dir 'CS1Turbo_Config.xml') $origCfgHash
$origReqHash = 'NONE'
if (Test-Path -LiteralPath $benchReqFile) {
    $origReqHash = Digest $benchReqFile
    Copy-Item -LiteralPath $benchReqFile -Destination (Join-Path $dir 'CS1Turbo_BenchRequest.json') -Force
    Check-File (Join-Path $dir 'CS1Turbo_BenchRequest.json') $origReqHash
}
"$id $rcHash $origCfgHash $origReqHash" | Set-Content -LiteralPath $pending -Encoding ASCII
Write-Host "Results & backup: $dir" -ForegroundColor Cyan

$telProc = $null
$proc = $null
try {
    Copy-Item -LiteralPath $diagDll -Destination $dll -Force
    Check-File $dll $diagHash
    Set-Content -LiteralPath $cfg -Value (Build-StartupConfigXml $origCfgRaw) -Encoding UTF8
    foreach ($path in $benchReqFile, $triggerFile, $doneFile) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    }

    $hwOut = Join-Path $dir 'hw_telemetry.txt'
    $telProc = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$collector`" -OutFile `"$hwOut`" -IntervalMs 500 -ProcessName Cities" -WindowStyle Hidden -PassThru
    $launchTime = (Get-Date).AddSeconds(-2)
    $logFile = "$game\Cities_Data\output_log.txt"
    $proc = Start-Process -FilePath "$game\Cities.exe" -WorkingDirectory $game -ArgumentList '-noWorkshop', '-force-d3d11' -PassThru
    $null = $proc.Handle
    Write-Host 'Cities.exe launched (SINGLE launch for all arms!). Load CS1Turbo_Bench_Copy (MaximumQuality + CrispNordic, LS OFF).' -ForegroundColor Yellow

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

    $locations = @(@{ Key = 'DC'; Label = 'Dense Center'; Pose = $poseCenter })
    if ($IncludeOutskirts) {
        $locations += @{ Key = 'OUT'; Label = 'Outskirts'; Pose = $poseOutskirts }
    }

    $allRows = New-Object 'System.Collections.Generic.List[object]'
    $visualWarnings = New-Object 'System.Collections.Generic.List[string]'

    foreach ($loc in $locations) {
        Write-Host "`n=== LOCATION: $($loc.Label) ===" -ForegroundColor Cyan
        if (Test-Path -LiteralPath $loc.Pose) {
            Write-Host "Press F8 to snap to locked $($loc.Label) pose ($($loc.Pose)) and run TI+BPC vs TI+BPC+SSC." -ForegroundColor Yellow
        } else {
            Write-Host "Move camera ONCE to $($loc.Label), then press F8 to save pose and run TI+BPC vs TI+BPC+SSC." -ForegroundColor Yellow
        }
        [console]::Beep(700, 150)
        Wait-F8 $proc
        [console]::Beep(900, 150)
        if (-not (Test-Path -LiteralPath $loc.Pose)) {
            $null = Send-Trigger ("SAVE_CAMERA " + $loc.Pose) -WaitDone
        } else {
            $null = Send-Trigger ("SNAP_CAMERA " + $loc.Pose) -WaitDone
        }

        if ($CaptureScreenshots) {
            $vis = Capture-VisualPair $proc $dir $loc.Pose $loc.Key
            if (-not $vis.Pass) { $visualWarnings.Add($vis.Message) }
        }

        $baseArm = Invoke-Arm $proc $loc.Pose $dir $id "$($loc.Key)_BASE" 0
        $sscArm  = Invoke-Arm $proc $loc.Pose $dir $id "$($loc.Key)_SSC"  1
        $allRows.Add($baseArm)
        $allRows.Add($sscArm)
        Publish-Pair $baseArm $sscArm $loc.Key $dir
    }

    $allRows.ToArray() | Export-Csv -LiteralPath (Join-Path $dir 'results.csv') -NoTypeInformation
    $status = if ($visualWarnings.Count -gt 0) { 'VALID_WITH_VISUAL_WARNING: ' + ($visualWarnings.ToArray() -join '; ') } else { 'VALID' }
    $status | Set-Content -LiteralPath (Join-Path $dir 'validation.txt') -Encoding ASCII
    [console]::Beep(1100, 180); [console]::Beep(700, 220)
    Write-Host "`nALL phases complete [$status]. Quit Cities.exe WITHOUT saving." -ForegroundColor $(if ($visualWarnings.Count -eq 0) { 'Green' } else { 'Yellow' })
    $proc.WaitForExit()
    "Cities exit $($proc.ExitCode)" | Set-Content -LiteralPath (Join-Path $dir 'exit.txt') -Encoding ASCII
    $proc = $null
}
finally {
    if ($telProc -and !$telProc.HasExited) {
        try { Stop-Process -Id $telProc.Id -Force -ErrorAction SilentlyContinue } catch {}
    }
    if ($proc -and !$proc.HasExited) {
        Write-Warning "Cities.exe is still running! Close it WITHOUT saving, then run: .\scripts\BenchShadowCaster130.ps1 -Recover"
    } else {
        Restore-State
        Check-Saves
        Write-Host "Save hashes OK. Results: $dir"
    }
}
