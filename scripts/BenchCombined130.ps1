# Single-launch Combined A/B benchmark for CS1 Turbo v1.3:
#   TreeInstancer (Near+LOD, AllSources) + BuildingPropsCache across Dense Center AND Outskirts.
# Runs OFF -> TI -> TI+BPC in ONE Cities.exe launch via RENDER_DIAG SET_OPT triggers (in-memory only),
# samples 5-column hw_telemetry.txt at 1 Hz during every PresentMon capture window, exports GC &
# top-8 frame spikes, optionally captures Day/Night screenshots + VisualDiff, and ALWAYS restores
# live v1.2.3 RC DLL, original CS1Turbo_Config.xml, and any pre-existing CS1Turbo_BenchRequest.json.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [switch]$DenseCenterOnly,
    [switch]$CaptureScreenshots,
    [int]$WarmupSec = 10,
    [int]$CaptureSec = 30,
    [string]$ReprocessDir = '',
    [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\CombinedAB'
$pending = Join-Path $base 'pending.txt'
$local = Join-Path $env:LOCALAPPDATA 'Colossal Order\Cities_Skylines'
$turboDir = Join-Path $local 'CS1Turbo'
$exportDir = Join-Path $turboDir 'exports'
$cfg = Join-Path $turboDir 'CS1Turbo_Config.xml'
$benchReqFile = Join-Path $turboDir 'CS1Turbo_BenchRequest.json'
$hwFile = Join-Path $turboDir 'hw_telemetry.txt'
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
    # Install BOTH experimental Harmony patch sets once at startup; toggle via SET_OPT in memory.
    Set-XmlElement $doc $rootNode 'EnableBuildingPropsCache' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancer' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancerLod' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancerAllSources' 'true'
    return $doc.OuterXml
}
function Format-SetOptTrigger([int]$bpc, [int]$ti, [int]$allSrc) {
    return "SET_OPT BPC=$bpc TI=$ti ALLSRC=$allSrc"
}
function Send-Trigger([string]$command, [int]$timeoutSec = 15, [switch]$WaitDone) {
    if ($WaitDone -and (Test-Path -LiteralPath $doneFile)) {
        Remove-Item -LiteralPath $doneFile -Force -ErrorAction SilentlyContinue
    }
    Set-Content -LiteralPath $triggerFile -Value $command.Trim() -Encoding ASCII
    $deadline = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $deadline) {
        if ($WaitDone) {
            if (Test-Path -LiteralPath $doneFile) {
                $res = (Get-Content -LiteralPath $doneFile -Raw -ErrorAction SilentlyContinue).Trim()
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
    if ($parts.Count -ge 7) {
        return [pscustomobject]@{
            CpuPct       = Parse-Num $parts[2]
            Gpu3dPct     = Parse-Num $parts[4]
            VramDedMB    = Parse-Num $parts[5]
            VramSharedMB = Parse-Num $parts[6]
        }
    }
    if ($parts.Count -ge 5) {
        return [pscustomobject]@{
            CpuPct       = Parse-Num $parts[0]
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
    $ded = @($arr | ForEach-Object { [double]$_.VramDedMB })
    $shd = @($arr | ForEach-Object { [double]$_.VramSharedMB })
    $gpu = @($arr | ForEach-Object { [double]$_.Gpu3dPct })
    [pscustomobject]@{
        Samples         = $ded.Count
        VramDedAvgMB    = [math]::Round(($ded | Measure-Object -Average).Average, 1)
        VramDedMaxMB    = [math]::Round(($ded | Measure-Object -Maximum).Maximum, 1)
        VramSharedAvgMB = [math]::Round(($shd | Measure-Object -Average).Average, 1)
        Gpu3dAvgPct     = [math]::Round(($gpu | Measure-Object -Average).Average, 1)
    }
}
function Measure-ImageMad([string]$pathA, [string]$pathB, [int]$step = 4) {
    Add-Type -AssemblyName System.Drawing
    $a = [System.Drawing.Bitmap]::FromFile($pathA)
    $b = [System.Drawing.Bitmap]::FromFile($pathB)
    try {
        if ($a.Width -ne $b.Width -or $a.Height -ne $b.Height) { return -1.0 }
        $sum = 0.0; $n = 0
        for ($y = 0; $y -lt $a.Height; $y += $step) {
            for ($x = 0; $x -lt $a.Width; $x += $step) {
                $ca = $a.GetPixel($x, $y); $cb = $b.GetPixel($x, $y)
                $sum += [math]::Abs($ca.R - $cb.R) + [math]::Abs($ca.G - $cb.G) + [math]::Abs($ca.B - $cb.B)
                $n++
            }
        }
        return [math]::Round($sum / (3.0 * [math]::Max(1, $n)), 2)
    } finally {
        $a.Dispose(); $b.Dispose()
    }
}
function Capture-DayNightScreenshots([string]$outDir, [string]$armKey) {
    $dayPng = Join-Path $outDir "${armKey}_day.png"
    $nightPng = Join-Path $outDir "${armKey}_night.png"
    foreach ($shot in @(@{ Hour = '13.5'; Path = $dayPng; Label = 'DAY' }, @{ Hour = '23.0'; Path = $nightPng; Label = 'NIGHT' })) {
        if (Test-Path -LiteralPath $shot.Path) { Remove-Item -LiteralPath $shot.Path -Force -ErrorAction SilentlyContinue }
        $null = Send-Trigger ("SET_DAYTIME " + $shot.Hour) -WaitDone
        $null = Send-Trigger 'SNAP_CAMERA' -WaitDone
        Start-Sleep -Seconds 2
        $null = Send-Trigger ("CAPTURE_PNG " + $shot.Path) -WaitDone
        $dl = (Get-Date).AddSeconds(12)
        while ((Get-Date) -lt $dl) {
            if ((Test-Path -LiteralPath $shot.Path) -and (Get-Item -LiteralPath $shot.Path).Length -gt 0) { break }
            Start-Sleep -Milliseconds 200
        }
        if (-not (Test-Path -LiteralPath $shot.Path) -or (Get-Item -LiteralPath $shot.Path).Length -le 0) {
            Write-Warning "Screenshot $($shot.Label) missing after timeout: $($shot.Path)"
        } else {
            Write-Host "Captured $($shot.Label) screenshot: $($shot.Path)" -ForegroundColor Green
        }
    }
    $null = Send-Trigger 'RESTORE_DAYTIME' -WaitDone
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
function Format-CombinedSummary($fm, $dj, $hw) {
    $ti = if ($dj.PSObject.Properties['tree_instancer']) { $dj.tree_instancer } else { $null }
    $bpc = if ($dj.PSObject.Properties['building_props_cache']) { $dj.building_props_cache } else { $null }
    $gc = if ($dj.PSObject.Properties['gc_collections']) { $dj.gc_collections } else { $null }
    $osSum = if ($dj.PSObject.Properties['os_threads_summary']) { $dj.os_threads_summary } else { $null }
    $sp0 = if ($dj.PSObject.Properties['top_frame_spikes'] -and @($dj.top_frame_spikes).Count -gt 0) { @($dj.top_frame_spikes)[0] } else { $null }
    [pscustomobject]@{
        Arm                 = $fm.Arm
        FPS                 = $fm.FPS
        FrameTimeMs         = $fm.FrameTimeMs
        GpuActiveMs         = $fm.GpuActiveMs
        PresentApiMs        = $fm.PresentApiMs
        Low1                = $fm.Low1
        Low01               = $fm.Low01
        P99ms               = $fm.P99ms
        P999ms              = $fm.P999ms
        Over33              = $fm.Over33
        MainCpuCyclesM      = [math]::Round((Parse-Num $dj.main_thread_cycles_frame) / 1e6, 2)
        MainCpuExecMs       = [math]::Round((Parse-Num $dj.main_thread_cpu_total_ms_frame), 2)
        MainWaitMs          = [math]::Round((Parse-Num $dj.main_thread_blocked_or_wait_ms_frame), 2)
        CameraMainMs        = Get-ZoneMetric $dj 'Camera.main(PreCull..Post)' 'excl_avg_ms'
        BuildingPropsExclMs = Get-ZoneMetric $dj 'BuildingAI.RenderProps' 'excl_avg_ms'
        OsNonMainCpuMs      = if ($osSum) { [math]::Round((Parse-Num $osSum.non_main_cpu_ms_frame), 2) } else { 0.0 }
        TreeRealSubmissions = Get-ManagerMetric $dj 'TreeManager' 'real_submissions'
        RealSubmissions     = [int]$dj.draw_call_data_snapshot.total_real_submissions
        TiEnabled           = if ($ti) { [bool]$ti.enabled } else { $false }
        TiBackend           = if ($ti) { "$($ti.backend)" } else { 'N/A' }
        TiNearInst          = if ($ti) { [int]$ti.near_instances } else { 0 }
        TiLodInst           = if ($ti) { [int]$ti.lod_instances } else { 0 }
        TiFallbacks         = if ($ti) { [long]$ti.vanilla_fallbacks } else { 0L }
        BpcEnabled          = if ($bpc) { [bool]$bpc.enabled } else { $false }
        BpcHitsDelta        = if ($bpc) { [long]$bpc.hits_delta } else { 0L }
        BpcEvictionsDelta   = if ($bpc) { [long]$bpc.evictions_delta } else { 0L }
        GcGen0Delta         = if ($gc) { [int]$gc.gen0_delta } else { -1 }
        GcGen2Delta         = if ($gc) { [int]$gc.gen2_delta } else { -1 }
        TopSpikeMs          = if ($sp0) { [math]::Round((Parse-Num $sp0.wall_ms), 2) } else { 0.0 }
        TopSpikeZone        = if ($sp0) { "$($sp0.top_zone)" } else { 'N/A' }
        HwVramDedAvgMB      = if ($hw) { $hw.VramDedAvgMB } else { -1 }
        HwVramDedMaxMB      = if ($hw) { $hw.VramDedMaxMB } else { -1 }
        HwVramSharedAvgMB   = if ($hw) { $hw.VramSharedAvgMB } else { -1 }
        HwGpu3dAvgPct       = if ($hw) { $hw.Gpu3dAvgPct } else { -1 }
    }
}
function Compare-Triple($offS, $tiS, $bothS) {
    $metrics = @(
        'FPS', 'FrameTimeMs', 'GpuActiveMs', 'PresentApiMs', 'Low1', 'Low01', 'P99ms', 'P999ms', 'Over33',
        'MainCpuCyclesM', 'MainCpuExecMs', 'MainWaitMs', 'CameraMainMs', 'BuildingPropsExclMs', 'OsNonMainCpuMs',
        'TreeRealSubmissions', 'RealSubmissions', 'BpcHitsDelta', 'GcGen0Delta', 'TopSpikeMs',
        'HwVramDedAvgMB', 'HwVramSharedAvgMB', 'HwGpu3dAvgPct'
    )
    foreach ($m in $metrics) {
        $vOff = Parse-Num $offS.$m
        $vTi = Parse-Num $tiS.$m
        $vBoth = Parse-Num $bothS.$m
        [pscustomobject]@{
            Metric      = $m
            OFF         = $vOff
            TI          = $vTi
            TI_BPC      = $vBoth
            d_TI_vs_OFF = [math]::Round($vTi - $vOff, 3)
            d_ALL_vs_OFF= [math]::Round($vBoth - $vOff, 3)
            d_BPC_vs_TI = [math]::Round($vBoth - $vTi, 3)
        }
    }
}
function Get-CombinedValidationErrors($offJson, $tiJson, $bothJson, [string]$locLabel) {
    $errs = New-Object 'System.Collections.Generic.List[string]'
    if ($offJson.tree_instancer -and [bool]$offJson.tree_instancer.enabled) { $errs.Add("${locLabel}_OFF: tree_instancer.enabled != false") }
    if ($offJson.building_props_cache -and [bool]$offJson.building_props_cache.enabled) { $errs.Add("${locLabel}_OFF: building_props_cache.enabled != false") }

    $offTree = Get-ManagerMetric $offJson 'TreeManager' 'real_submissions'
    foreach ($pair in @(@{ Tag = "${locLabel}_TI"; J = $tiJson }, @{ Tag = "${locLabel}_TI_BPC"; J = $bothJson })) {
        $ti = $pair.J.tree_instancer
        if ($null -eq $ti) { $errs.Add("$($pair.Tag): missing tree_instancer"); continue }
        $backend = "$($ti.backend)".Trim()
        if (-not $backend -or $backend -eq 'None') { $errs.Add("$($pair.Tag): TI backend='$backend'") }
        if (-not [bool]$ti.enabled) { $errs.Add("$($pair.Tag): TI enabled != true") }
        if (-not [bool]$ti.all_sources_enabled) { $errs.Add("$($pair.Tag): TI all_sources_enabled != true") }
        if ([bool]$ti.tripped) { $errs.Add("$($pair.Tag): TI tripped == true") }
        if ([long]$ti.flush_errors -gt 0) { $errs.Add("$($pair.Tag): TI flush_errors=$($ti.flush_errors)") }
        if (([int]$ti.near_instances + [int]$ti.lod_instances) -le 0) { $errs.Add("$($pair.Tag): TI 0 instances") }
        $curTree = Get-ManagerMetric $pair.J 'TreeManager' 'real_submissions'
        if ($curTree -ge $offTree) { $errs.Add("$($pair.Tag): TreeManager subs did not drop ($offTree->$curTree)") }
    }
    $bpc = $bothJson.building_props_cache
    if ($null -eq $bpc) {
        $errs.Add("${locLabel}_TI_BPC: missing building_props_cache")
    } else {
        if (-not [bool]$bpc.enabled) { $errs.Add("${locLabel}_TI_BPC: BPC enabled != true") }
        if (-not [bool]$bpc.patched) { $errs.Add("${locLabel}_TI_BPC: BPC patched != true") }
        if ([bool]$bpc.tripped) { $errs.Add("${locLabel}_TI_BPC: BPC tripped == true") }
        if ([long]$bpc.hits_delta -le 0) { $errs.Add("${locLabel}_TI_BPC: BPC hits_delta=$($bpc.hits_delta) <= 0") }
    }
    return $errs.ToArray()
}
function Restore-State {
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No CombinedAB recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe first before recovery.' }
    $parts = (Get-Content -LiteralPath $pending -Raw).Trim().Split(' ')
    if ($parts.Count -lt 3) { throw 'Invalid CombinedAB recovery journal.' }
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
    Write-Host 'v1.2.3 RC DLL, original CS1Turbo_Config.xml, and BenchRequest state restored and verified.' -ForegroundColor Green
}

if ($SelfTest) {
    $xml = Build-StartupConfigXml '<TurboConfig><Enabled>false</Enabled><SafeMode>true</SafeMode></TurboConfig>'
    [xml]$doc = $xml
    if ($doc.TurboConfig.EnableBuildingPropsCache -ne 'true' -or $doc.TurboConfig.EnableTreeInstancer -ne 'true' -or $doc.TurboConfig.EnableTreeInstancerLod -ne 'true' -or $doc.TurboConfig.EnableTreeInstancerAllSources -ne 'true') {
        throw 'Startup XML self-test failed'
    }
    if ((Format-SetOptTrigger 1 2 1) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1') { throw 'SET_OPT trigger format failed' }
    $s1 = Parse-HwLine '12.0,55.0,66.5,3930.0,340.0'
    $s2 = Parse-HwLine '14.0,60.0,68.5,3940.0,350.0'
    $hwSum = Summarize-HwSamples @($s1, $s2)
    if ($hwSum.VramDedAvgMB -ne 3935.0 -or $hwSum.VramDedMaxMB -ne 3940.0 -or $hwSum.VramSharedAvgMB -ne 345.0 -or $hwSum.Gpu3dAvgPct -ne 67.5) {
        throw "5-col HW summary self-test failed: $($hwSum | ConvertTo-Json -Compress)"
    }
    $hwSamples = New-Object 'System.Collections.Generic.List[object]'
    $emptyHwSum = Summarize-HwSamples $hwSamples
    if ($emptyHwSum.Samples -ne 0 -or $emptyHwSum.VramDedAvgMB -ne -1 -or $emptyHwSum.VramDedMaxMB -ne -1 -or $emptyHwSum.VramSharedAvgMB -ne -1 -or $emptyHwSum.Gpu3dAvgPct -ne -1) {
        throw 'Empty List[object] HW summary self-test failed'
    }
    $hwSamples.Add($s1); $hwSamples.Add($null); $hwSamples.Add($s2)
    $listHwSum = Summarize-HwSamples $hwSamples
    $arrayHwSum = Summarize-HwSamples ($hwSamples.ToArray())
    foreach ($sum in @($listHwSum, $arrayHwSum)) {
        if ($sum.Samples -ne 2 -or $sum.VramDedAvgMB -ne 3935.0 -or $sum.VramDedMaxMB -ne 3940.0 -or $sum.VramSharedAvgMB -ne 345.0 -or $sum.Gpu3dAvgPct -ne 67.5) {
            throw 'Populated List[object] HW summary self-test failed'
        }
    }
    $mkJson = { param($tiOn, $bpcOn, $backend, $lodI, $treeSub, $hits)
        [pscustomobject]@{
            main_thread_cycles_frame = 100000000; main_thread_cpu_total_ms_frame = 16.0; main_thread_blocked_or_wait_ms_frame = 12.0
            zones = @([pscustomobject]@{ zone = 'Camera.main(PreCull..Post)'; excl_avg_ms = 7.5 }, [pscustomobject]@{ zone = 'BuildingAI.RenderProps'; excl_avg_ms = 2.5 })
            os_threads_summary = [pscustomobject]@{ non_main_cpu_ms_frame = 24.0 }
            draw_call_data_snapshot = [pscustomobject]@{ total_real_submissions = (1400 + $treeSub); managers = @([pscustomobject]@{ name = 'TreeManager'; real_submissions = $treeSub }) }
            tree_instancer = [pscustomobject]@{ enabled = $tiOn; all_sources_enabled = $tiOn; backend = $backend; near_instances = $(if ($tiOn) { 98 } else { 0 }); lod_instances = $lodI; vanilla_fallbacks = 0; flush_errors = 0; tripped = $false }
            building_props_cache = [pscustomobject]@{ enabled = $bpcOn; patched = $true; tripped = $false; hits_delta = $hits; evictions_delta = 0 }
            gc_collections = [pscustomobject]@{ gen0_delta = 2; gen2_delta = 0 }
            top_frame_spikes = @([pscustomobject]@{ wall_ms = 42.5; top_zone = 'RenderGroup.Render(Cam)' })
        }
    }
    $jOff = & $mkJson $false $false 'Indirect' 0 270 0
    $jTi = & $mkJson $true $false 'Indirect' 2690 15 0
    $jBoth = & $mkJson $true $true 'Indirect' 2690 15 38000
    if ((Get-CombinedValidationErrors $jOff $jTi $jBoth 'DC').Count -ne 0) { throw 'Valid triple unexpectedly rejected' }
    $jBadTi = & $mkJson $true $false 'None' 0 270 0
    if ((Get-CombinedValidationErrors $jOff $jBadTi $jBoth 'DC').Count -eq 0) { throw 'backend=None must be rejected' }
    $jBadBpc = & $mkJson $true $true 'Indirect' 2690 15 0
    if ((Get-CombinedValidationErrors $jOff $jTi $jBadBpc 'DC').Count -eq 0) { throw 'BPC hits_delta=0 must be rejected' }
    $rows = 1..1000 | ForEach-Object { [pscustomobject]@{ SwapChainAddress = 'A'; MsBetweenPresents = '30.0'; msGPUActive = '19.5'; msInPresentAPI = '0.7' } }
    $fm = Measure-Frames $rows 'DC_TI_BPC' 30
    $sBoth = Format-CombinedSummary $fm $jBoth $hwSum
    $cmp = @(Compare-Triple $sBoth $sBoth $sBoth)
    if ($sBoth.BpcHitsDelta -ne 38000 -or $sBoth.TopSpikeZone -ne 'RenderGroup.Render(Cam)' -or $cmp.Count -lt 20) { throw 'Summary/compare self-test failed' }
    $allRows = New-Object 'System.Collections.Generic.List[object]'
    $vErrs = New-Object 'System.Collections.Generic.List[object]'
    if (@($allRows.ToArray() | Where-Object { $_.HwVramDedAvgMB -le 0 }).Count -ne 0 -or ($vErrs.ToArray() -join '; ') -ne '') {
        throw 'Empty results/validation List[object] self-test failed'
    }
    $allRows.Add($sBoth)
    $allRows.Add((Format-CombinedSummary $fm $jBoth $emptyHwSum))
    $vramMissing = @($allRows.ToArray() | Where-Object { $_.HwVramDedAvgMB -le 0 }).Count
    foreach ($e in @(Get-CombinedValidationErrors $jOff $jTi $jBadBpc 'DC')) { $vErrs.Add($e) }
    $status = if ($vErrs.Count -gt 0) { 'INVALID: ' + ($vErrs.ToArray() -join '; ') } else { 'VALID' }
    if ($vramMissing -ne 1 -or $vErrs.Count -ne 1 -or $status -ne 'INVALID: DC_TI_BPC: BPC hits_delta=0 <= 0') {
        throw 'Populated results/validation List[object] self-test failed'
    }
    $testCsv = Join-Path $env:TEMP ('combined_lists_' + [guid]::NewGuid().ToString('N') + '.csv')
    try {
        $allRows.ToArray() | Export-Csv -LiteralPath $testCsv -NoTypeInformation
        $csvRows = @(Import-Csv -LiteralPath $testCsv)
        if ($csvRows.Count -ne 2 -or (Parse-Num $csvRows[0].HwVramDedAvgMB) -ne 3935.0 -or (Parse-Num $csvRows[1].HwVramDedAvgMB) -ne -1) {
            throw 'Results List[object] CSV self-test failed'
        }
    } finally {
        if (Test-Path -LiteralPath $testCsv) { Remove-Item -LiteralPath $testCsv -Force }
    }
    Write-Host 'BenchCombined130 synthetic self-test: PASS'
    return
}

if ($Recover) { Restore-State; Check-Saves; return }
if (Test-Path -LiteralPath $pending) { throw 'Pending CombinedAB recovery exists. Run -Recover first.' }
if (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue) { throw 'Close Cities and Lossless Scaling (including tray) first.' }
foreach ($p in 'Quick120', 'FastFrustumAB', 'ShadowAB', 'BuildingLodAB', 'RenderDiag130', 'BuildingPropsAB', 'TreeInstancerAB', 'TreeInstancerSmoke') {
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
$outPoseNote = if (Test-Path -LiteralPath $poseOutskirts) { 'FOUND' } else { 'will prompt once' }
Write-Host "Preflight OK [CombinedAB]. SingleLaunch=True, DenseCenterOnly=$($DenseCenterOnly.IsPresent), Warmup=${WarmupSec}s, Capture=${CaptureSec}s, Live=v1.2.3 RC ($rcHash), DiagDLL=$diagHash, CenterPose=$(if (Test-Path -LiteralPath $poseCenter){'FOUND'}else{'NEW'}), OutskirtsPose=$outPoseNote, LS=OFF." -ForegroundColor Green
if (!$Run) { Write-Host 'Read-only preflight. Live benchmark requires -Run (in elevated PowerShell).' -ForegroundColor Cyan; return }

if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use elevated PowerShell as the same Windows user.'
}
if (!(Get-Process steam -ErrorAction SilentlyContinue)) { throw 'Start Steam normally first.' }

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class CombAbWin {
 [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
 [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint id);
 [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
 static uint Owner(IntPtr h){ uint id; GetWindowThreadProcessId(h, out id); return id; }
 public static bool Active(uint id){ return Owner(GetForegroundWindow()) == id; }
 public static bool F8(){ return GetAsyncKeyState(0x77) < 0; }
}
'@
function Wait-F8($proc) {
    $limit = (Get-Date).AddMinutes(15)
    while ([CombAbWin]::F8()) { Start-Sleep -Milliseconds 100 }
    while ((Get-Date) -lt $limit) {
        if ($proc.HasExited) { throw 'Cities closed early.' }
        if (Get-Process LosslessScaling -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during benchmark.' }
        if ([CombAbWin]::Active($proc.Id) -and [CombAbWin]::F8()) { return }
        Start-Sleep -Milliseconds 60
    }
    throw 'F8 timeout.'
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
    if (Test-Path -LiteralPath $benchReqFile) { Remove-Item -LiteralPath $benchReqFile -Force -ErrorAction SilentlyContinue }

    $telProc = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$collector`" -OutFile `"$hwFile`" -IntervalMs 1000 -ProcessName Cities" -WindowStyle Hidden -PassThru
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
    if (-not $DenseCenterOnly) {
        $locations += @{ Key = 'OUT'; Label = 'Outskirts'; Pose = $poseOutskirts }
    }

    $allRows = New-Object 'System.Collections.Generic.List[object]'
    $allJson = @{}
    $allSummary = @{}
    $vErrs = New-Object 'System.Collections.Generic.List[string]'

    foreach ($loc in $locations) {
        Write-Host "`n=== LOCATION: $($loc.Label) ===" -ForegroundColor Cyan
        if (Test-Path -LiteralPath $loc.Pose) {
            Write-Host "Press F8 to snap to locked $($loc.Label) pose ($($loc.Pose)) and run OFF -> TI -> TI+BPC." -ForegroundColor Yellow
        } else {
            Write-Host "Move camera ONCE to $($loc.Label), then press F8 to save pose and run OFF -> TI -> TI+BPC." -ForegroundColor Yellow
        }
        [console]::Beep(700, 150)
        Wait-F8 $proc
        [console]::Beep(900, 150)
        if (-not (Test-Path -LiteralPath $loc.Pose)) {
            $null = Send-Trigger ("SAVE_CAMERA " + $loc.Pose) -WaitDone
        } else {
            $null = Send-Trigger ("SNAP_CAMERA " + $loc.Pose) -WaitDone
        }

        foreach ($arm in @(
            @{ Suffix = 'OFF';    Bpc = 0; Ti = 0; AllSrc = 0; Shot = ($CaptureScreenshots -and $loc.Key -eq 'DC') },
            @{ Suffix = 'TI';     Bpc = 0; Ti = 2; AllSrc = 1; Shot = $false },
            @{ Suffix = 'TI_BPC'; Bpc = 1; Ti = 2; AllSrc = 1; Shot = ($CaptureScreenshots -and $loc.Key -eq 'DC') }
        )) {
            $pName = "$($loc.Key)_$($arm.Suffix)"
            $optResp = Send-Trigger (Format-SetOptTrigger $arm.Bpc $arm.Ti $arm.AllSrc) -WaitDone
            Write-Host "`n--- Phase: $pName [$optResp] (warmup ${WarmupSec}s, capture ${CaptureSec}s) ---" -ForegroundColor Cyan
            $null = Send-Trigger ("SNAP_CAMERA " + $loc.Pose) -WaitDone
            $null = Send-Trigger 'SET_PAUSED 0' -WaitDone
            if ($arm.Shot) {
                Capture-DayNightScreenshots $dir $pName
                $null = Send-Trigger ("SNAP_CAMERA " + $loc.Pose) -WaitDone
            }
            for ($i = 0; $i -lt $WarmupSec; $i++) {
                if ($proc.HasExited) { throw "Cities exited during $pName warmup." }
                if (![CombAbWin]::Active($proc.Id)) { throw "Focus lost during $pName warmup." }
                Start-Sleep 1
            }

            $csvPm = Join-Path $dir "$pName.csv"
            $hwSamples = New-Object 'System.Collections.Generic.List[object]'
            $null = Send-Trigger ("START " + $pName)
            [console]::Beep(1100, 120)
            $cap = Start-Process -FilePath $pm -ArgumentList ("--session_name Comb$id$pName --process_name Cities.exe --v1_metrics --no_console_stats --timed $CaptureSec --terminate_after_timed --output_file " + [char]34 + $csvPm + [char]34) -WindowStyle Hidden -PassThru
            $null = $cap.Handle; $lost = $false; $cd = (Get-Date).AddSeconds($CaptureSec + 30); $lastHwAt = [DateTime]::MinValue
            while (!$cap.WaitForExit(250)) {
                if (![CombAbWin]::Active($proc.Id)) { $lost = $true }
                if (((Get-Date) - $lastHwAt).TotalMilliseconds -ge 1000 -and (Test-Path -LiteralPath $hwFile)) {
                    $ln = Get-Content -LiteralPath $hwFile -Raw -ErrorAction SilentlyContinue
                    $parsed = Parse-HwLine $ln
                    if ($parsed) { $hwSamples.Add($parsed) }
                    $lastHwAt = Get-Date
                }
                if ((Get-Date) -gt $cd) { throw "PresentMon timeout ($pName)." }
            }
            $cap.WaitForExit()
            $doneResp = Send-Trigger ("STOP " + $pName) -WaitDone -TimeoutSec 20
            if ($lost) { throw "Focus lost during $pName capture." }

            $hwSummary = Summarize-HwSamples ($hwSamples.ToArray())
            if ($hwSamples.Count -gt 0) { $hwSamples.ToArray() | Export-Csv (Join-Path $dir "hw_$pName.csv") -NoTypeInformation }
            $diagJsonPath = Join-Path $exportDir "renderdiag_$pName.json"
            $diagCsvPath = Join-Path $exportDir "renderdiag_${pName}_zones.csv"
            Copy-Item -LiteralPath $diagJsonPath -Destination (Join-Path $dir "renderdiag_$pName.json") -Force
            Copy-Item -LiteralPath $diagCsvPath -Destination (Join-Path $dir "renderdiag_${pName}_zones.csv") -Force

            $fm = Measure-Frames @((Import-Csv $csvPm) | Where-Object ProcessID -eq $proc.Id) $pName $CaptureSec
            $dj = Get-Content -LiteralPath $diagJsonPath -Raw | ConvertFrom-Json
            $summary = Format-CombinedSummary $fm $dj $hwSummary
            $allRows.Add($summary)
            $allJson[$pName] = $dj
            $allSummary[$pName] = $summary
            Write-Host "--- $pName Complete ($doneResp) ---" -ForegroundColor Green
            $summary | Format-Table Arm, FPS, FrameTimeMs, GpuActiveMs, Low1, Low01, P99ms, BuildingPropsExclMs, TreeRealSubmissions, BpcHitsDelta, GcGen0Delta, TopSpikeMs, TopSpikeZone, HwVramDedAvgMB, HwVramSharedAvgMB -AutoSize | Out-Host
        }

        $locErrs = @(Get-CombinedValidationErrors $allJson["$($loc.Key)_OFF"] $allJson["$($loc.Key)_TI"] $allJson["$($loc.Key)_TI_BPC"] $loc.Key)
        foreach ($e in $locErrs) { $vErrs.Add($e) }
        $cmp = @(Compare-Triple $allSummary["$($loc.Key)_OFF"] $allSummary["$($loc.Key)_TI"] $allSummary["$($loc.Key)_TI_BPC"])
        $cmp | Export-Csv (Join-Path $dir "comparison_$($loc.Key).csv") -NoTypeInformation
        Write-Host "`n=== COMPARISON: $($loc.Label) (OFF vs TI vs TI+BPC) ===" -ForegroundColor Cyan
        $cmp | Format-Table -AutoSize | Out-Host
    }

    if ($CaptureScreenshots) {
        $dOff = Join-Path $dir 'DC_OFF_day.png'; $dOn = Join-Path $dir 'DC_TI_BPC_day.png'
        $nOff = Join-Path $dir 'DC_OFF_night.png'; $nOn = Join-Path $dir 'DC_TI_BPC_night.png'
        if ((Test-Path -LiteralPath $dOff) -and (Test-Path -LiteralPath $dOn) -and (Test-Path -LiteralPath $nOff) -and (Test-Path -LiteralPath $nOn)) {
            $madDay = Measure-ImageMad $dOff $dOn 4
            $madNight = Measure-ImageMad $nOff $nOn 4
            Write-Host "VisualDiff(day=$madDay, night=$madNight)" -ForegroundColor Cyan
        }
    }

    $vramMissing = @($allRows.ToArray() | Where-Object { $_.HwVramDedAvgMB -le 0 }).Count
    if ($vramMissing -gt 0) { Write-Warning "VRAM telemetry returned <=0 on $vramMissing phase(s). Check hw_telemetry.txt." }
    $allRows.ToArray() | Export-Csv (Join-Path $dir 'results.csv') -NoTypeInformation
    $status = if ($vErrs.Count -gt 0) { "INVALID: " + ($vErrs.ToArray() -join '; ') } else { 'VALID' }
    $status | Set-Content -LiteralPath (Join-Path $dir 'validation.txt') -Encoding ASCII
    [console]::Beep(1100, 180); [console]::Beep(700, 220)
    Write-Host "`nALL phases complete [$status]. Quit Cities.exe WITHOUT saving." -ForegroundColor $(if ($vErrs.Count -eq 0) { 'Green' } else { 'Red' })
    $proc.WaitForExit()
    "Cities exit $($proc.ExitCode)" | Set-Content -LiteralPath (Join-Path $dir 'exit.txt') -Encoding ASCII
    $proc = $null
    if ($vErrs.Count -gt 0) { throw "CombinedAB FAIL-FAST: $status" }
}
finally {
    if ($telProc -and !$telProc.HasExited) {
        try { Stop-Process -Id $telProc.Id -Force -ErrorAction SilentlyContinue } catch {}
    }
    if ($proc -and !$proc.HasExited) {
        Write-Warning "Cities.exe is still running! Close it WITHOUT saving, then run: .\scripts\BenchCombined130.ps1 -Recover"
    } else {
        Restore-State
        Check-Saves
        Write-Host "Save hashes OK. Results: $dir"
    }
}
