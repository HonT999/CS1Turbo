# Automated A/B Dense Center benchmark for CS1 Turbo v1.3 Step 2.1 (BuildingPropsCache OFF vs ON).
# Temporarily deploys isolated build\v13-diag\RENDER_DIAG\CS1Turbo.dll (which includes both
# BuildingPropsCache and RenderDiagProfiler with per-OS-thread CPU snapshot diff), compares
# BuildingPropsCache = OFF vs ON on identical locked camera (CS1Turbo_DiagCamera.json + F8),
# MaximumQuality + CrispNordic, LS OFF, then ALWAYS restores live v1.2.3 RC DLL, original
# CS1Turbo_Config.xml, and any pre-existing CS1Turbo_BenchRequest.json in finally.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [switch]$IncludePaused,
    [switch]$UseBenchRequest,
    [int]$WarmupSec = 15,
    [int]$ActiveSec = 45,
    [int]$PausedSec = 30,
    [string]$ReprocessDir = '',
    [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\BuildingPropsAB'
$pending = Join-Path $base 'pending.txt'
$local = Join-Path $env:LOCALAPPDATA 'Colossal Order\Cities_Skylines'
$turboDir = Join-Path $local 'CS1Turbo'
$exportDir = Join-Path $turboDir 'exports'
$cfg = Join-Path $turboDir 'CS1Turbo_Config.xml'
$benchReqFile = Join-Path $turboDir 'CS1Turbo_BenchRequest.json'
$hwFile = Join-Path $turboDir 'hw_telemetry.txt'
$triggerFile = Join-Path $turboDir 'CS1Turbo_RenderDiagTrigger.txt'
$doneFile = Join-Path $turboDir 'CS1Turbo_RenderDiagDone.txt'
$poseFile = Join-Path $turboDir 'CS1Turbo_DiagCamera.json'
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
function Update-ArmConfigXml([string]$sourceXmlText, [bool]$enableCache) {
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
    Set-XmlElement $doc $rootNode 'EnableBuildingPropsCache' ($(if ($enableCache) { 'true' } else { 'false' }))
    return $doc.OuterXml
}
function Build-BenchRequestJson([string]$scenario, [bool]$enableCache, [int]$warmup, [int]$measure) {
    $flag = if ($enableCache) { 1 } else { 0 }
    @"
{
  "scenario": "$scenario",
  "save": "CS1Turbo_Bench_Copy",
  "profile": "MaximumQuality",
  "turbo": true,
  "adaptive": false,
  "dynres": false,
  "simSpeed": 1,
  "iterations": 1,
  "warmupSec": $warmup,
  "measureSec": $measure,
  "autoQuit": false,
  "buildingPropsCache": $flag
}
"@
}
function Format-Trigger([string]$command) { return $command.Trim() }
function Send-Trigger([string]$command, [int]$timeoutSec = 15, [switch]$WaitDone) {
    if ($WaitDone -and (Test-Path -LiteralPath $doneFile)) {
        Remove-Item -LiteralPath $doneFile -Force -ErrorAction SilentlyContinue
    }
    Set-Content -LiteralPath $triggerFile -Value (Format-Trigger $command) -Encoding ASCII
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
function Restore-State {
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No BuildingPropsAB recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe first before recovery.' }
    $parts = (Get-Content -LiteralPath $pending -Raw).Trim().Split(' ')
    if ($parts.Count -lt 3) { throw 'Invalid BuildingPropsAB recovery journal.' }
    $runId = $parts[0]
    $expectedDll = $parts[1]
    $expectedCfg = $parts[2]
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
function Measure-Frames($rows, $label, [int]$targetSec = 45) {
    $groups = @($rows | Group-Object SwapChainAddress | Sort-Object Count -Descending)
    if (!$groups.Count -or !$groups[0].Name -or ($groups.Count -gt 1 -and $groups[1].Count -gt 0.1 * $groups[0].Count)) {
        throw "$label - ambiguous swap chains"
    }
    $values = New-Object 'System.Collections.Generic.List[double]'
    $gpuVals = New-Object 'System.Collections.Generic.List[double]'
    $apiVals = New-Object 'System.Collections.Generic.List[double]'
    $rcVals = New-Object 'System.Collections.Generic.List[double]'
    $ci = [cultureinfo]::InvariantCulture
    foreach ($row in $groups[0].Group) {
        $v = [double]::Parse($row.MsBetweenPresents, $ci)
        if ($v -gt 0 -and $v -lt 60000) {
            $values.Add($v)
            if ($row.PSObject.Properties['msGPUActive'] -and $row.msGPUActive) { $gpuVals.Add([double]::Parse($row.msGPUActive, $ci)) }
            if ($row.PSObject.Properties['msInPresentAPI'] -and $row.msInPresentAPI) { $apiVals.Add([double]::Parse($row.msInPresentAPI, $ci)) }
            if ($row.PSObject.Properties['msUntilRenderComplete'] -and $row.msUntilRenderComplete) { $rcVals.Add([double]::Parse($row.msUntilRenderComplete, $ci)) }
        }
    }
    $n = $values.Count
    $sum = ($values | Measure-Object -Sum).Sum
    if ($n -lt 100 -or $sum -lt (($targetSec - 2) * 1000) -or $sum -gt (($targetSec + 2) * 1000)) {
        throw "$label - incomplete capture ($sum ms; expected $targetSec s)"
    }
    $values.Sort()
    $ftAvg = $sum / $n
    $gpuAvg = if ($gpuVals.Count) { ($gpuVals | Measure-Object -Average).Average } else { 0.0 }
    $gpuP99 = if ($gpuVals.Count) { $gpuVals.Sort(); $gpuVals[[math]::Ceiling($gpuVals.Count * 0.99) - 1] } else { 0.0 }
    $apiAvg = if ($apiVals.Count) { ($apiVals | Measure-Object -Average).Average } else { 0.0 }
    $rcAvg = if ($rcVals.Count) { ($rcVals | Measure-Object -Average).Average } else { 0.0 }
    function Low($q) {
        $k = [math]::Ceiling($n * $q); $t = 0.0
        for ($j = 1; $j -le $k; $j++) { $t += $values[$n - $j] }
        [math]::Round(1000 * $k / $t, 2)
    }
    [pscustomobject]@{
        Arm              = $label
        FPS              = [math]::Round(1000 * $n / $sum, 2)
        FrameTimeMs      = [math]::Round($ftAvg, 2)
        PresentApiMs     = [math]::Round($apiAvg, 2)
        RenderCompleteMs = [math]::Round($rcAvg, 2)
        GpuActiveMs      = [math]::Round($gpuAvg, 2)
        GpuActiveP99ms   = [math]::Round($gpuP99, 2)
        Low1             = Low 0.01
        Low01            = Low 0.001
        P99ms            = [math]::Round($values[[math]::Ceiling($n * 0.99) - 1], 2)
        P999ms           = [math]::Round($values[[math]::Ceiling($n * 0.999) - 1], 2)
        Over33           = @($values | Where-Object { $_ -gt (1000 / 30) }).Count
    }
}
function Get-ZoneMetric($diagJson, [string]$zoneName, [string]$field) {
    if ($null -eq $diagJson -or $null -eq $diagJson.zones) { return 0.0 }
    $z = $diagJson.zones | Where-Object { $_.zone -eq $zoneName } | Select-Object -First 1
    if ($null -eq $z -or $null -eq $z.PSObject.Properties[$field]) { return 0.0 }
    return [math]::Round((Parse-Num $z.$field), 4)
}
function Format-AbSummary($fm, $diagJson) {
    $osSum = if ($diagJson.PSObject.Properties['os_threads_summary']) { $diagJson.os_threads_summary } else { $null }
    [pscustomobject]@{
        Arm                    = $fm.Arm
        FPS                    = $fm.FPS
        FrameTimeMs            = $fm.FrameTimeMs
        GpuActiveMs            = $fm.GpuActiveMs
        PresentApiMs           = $fm.PresentApiMs
        Low1                   = $fm.Low1
        Low01                  = $fm.Low01
        P99ms                  = $fm.P99ms
        Over33                 = $fm.Over33
        MainCpuExecMs          = [math]::Round((Parse-Num $diagJson.main_thread_cpu_total_ms_frame), 2)
        MainWaitMs             = [math]::Round((Parse-Num $diagJson.main_thread_blocked_or_wait_ms_frame), 2)
        MainCpuUtilPct         = [math]::Round((Parse-Num $diagJson.main_thread_cpu_util_pct), 1)
        ProcAllThreadsCpuMs    = [math]::Round((Parse-Num $diagJson.process_all_threads_cpu_ms_frame), 2)
        BuildingPropsExclMs    = Get-ZoneMetric $diagJson 'BuildingAI.RenderProps' 'excl_avg_ms'
        BuildingPropsInclMs    = Get-ZoneMetric $diagJson 'BuildingAI.RenderProps' 'incl_avg_ms'
        BuildingPropsP99Ms     = Get-ZoneMetric $diagJson 'BuildingAI.RenderProps' 'excl_p99_ms'
        BuildingPropsMaxMs     = Get-ZoneMetric $diagJson 'BuildingAI.RenderProps' 'excl_max_ms'
        BuildingPropsCalls     = [math]::Round((Get-ZoneMetric $diagJson 'BuildingAI.RenderProps' 'calls_frame'), 2)
        BuildingMgrInclMs      = Get-ZoneMetric $diagJson 'BuildingManager.EndRendering' 'incl_avg_ms'
        BuildingMgrExclMs      = Get-ZoneMetric $diagJson 'BuildingManager.EndRendering' 'excl_avg_ms'
        RealSubmissions        = [int]$diagJson.draw_call_data_snapshot.total_real_submissions
        BatchedSavedInstances  = [int]$diagJson.draw_call_data_snapshot.total_batched_saved_instances
        OsThreadMethod         = if ($osSum) { "$($osSum.method)" } else { 'N/A' }
        OsNonMainCpuMs         = if ($osSum) { [math]::Round((Parse-Num $osSum.non_main_cpu_ms_frame), 2) } else { 0.0 }
        OsTopNonMainTid        = if ($osSum) { [int]$osSum.top_non_main_thread_id } else { -1 }
        OsTopNonMainCpuMs      = if ($osSum) { [math]::Round((Parse-Num $osSum.top_non_main_cpu_ms_frame), 2) } else { 0.0 }
        OsUnaccountedCpuMs     = if ($osSum) { [math]::Round((Parse-Num $osSum.unaccounted_short_lived_cpu_ms_frame), 2) } else { 0.0 }
        OsTrackedThreads       = if ($osSum) { [int]$osSum.tracked_threads_end } else { 0 }
        OsTidReused            = if ($osSum) { [int]$osSum.tid_reused_count } else { 0 }
    }
}
function Compare-Arms($offSummary, $onSummary) {
    $metrics = @(
        'FPS', 'FrameTimeMs', 'GpuActiveMs', 'PresentApiMs', 'Low1', 'Low01', 'P99ms', 'Over33',
        'MainCpuExecMs', 'MainWaitMs', 'MainCpuUtilPct', 'ProcAllThreadsCpuMs',
        'BuildingPropsExclMs', 'BuildingPropsInclMs', 'BuildingPropsP99Ms', 'BuildingPropsMaxMs',
        'BuildingPropsCalls', 'BuildingMgrInclMs', 'BuildingMgrExclMs',
        'RealSubmissions', 'BatchedSavedInstances',
        'OsNonMainCpuMs', 'OsTopNonMainCpuMs', 'OsUnaccountedCpuMs'
    )
    foreach ($m in $metrics) {
        $a = Parse-Num $offSummary.$m
        $b = Parse-Num $onSummary.$m
        $d = [math]::Round($b - $a, 4)
        $pct = if ($a -ne 0.0) { [math]::Round(100.0 * $d / $a, 1) } else { 0.0 }
        [pscustomobject]@{
            Metric = $m
            OFF    = $a
            ON     = $b
            Delta  = $d
            Pct    = $pct
        }
    }
}
function Filter-DominantPid($rows) {
    $dom = @($rows | Group-Object ProcessID | Sort-Object Count -Descending | Select-Object -First 1)
    if (!$dom.Count) { return @() }
    return @($dom[0].Group)
}

if ($SelfTest) {
    # 1. XML updater (handles missing EnableBuildingPropsCache element from v1.2.3 config)
    $sampleXml = '<TurboConfig><Enabled>false</Enabled><SafeMode>true</SafeMode><Profile>Balanced</Profile><VisualPreset>Vanilla</VisualPreset></TurboConfig>'
    [xml]$outOff = Update-ArmConfigXml $sampleXml $false
    [xml]$outOn = Update-ArmConfigXml $sampleXml $true
    if ($outOff.TurboConfig.EnableBuildingPropsCache -ne 'false' -or $outOn.TurboConfig.EnableBuildingPropsCache -ne 'true') {
        throw 'XML toggle self-test failed'
    }
    if ($outOn.TurboConfig.Profile -ne 'MaximumQuality' -or $outOn.TurboConfig.VisualPreset -ne 'CrispNordic' -or $outOn.TurboConfig.SafeMode -ne 'false') {
        throw 'XML preset self-test failed'
    }
    # 2. BenchRequest JSON generator
    $reqObj = (Build-BenchRequestJson 'BPC_ON_Active1x' $true 15 45) | ConvertFrom-Json
    if ($reqObj.buildingPropsCache -ne 1 -or $reqObj.profile -ne 'MaximumQuality' -or $reqObj.turbo -ne $true -or $reqObj.autoQuit -ne $false) {
        throw 'BenchRequest JSON self-test failed'
    }
    # 3. Frame metrics & A/B comparison with os_threads_summary
    $rowsOff = 1..1800 | ForEach-Object { [pscustomobject]@{ SwapChainAddress = 'A'; MsBetweenPresents = '25.0'; msGPUActive = '18.0'; msInPresentAPI = '0.5'; msUntilRenderComplete = '8.0' } }
    $rowsOn = 1..2000 | ForEach-Object { [pscustomobject]@{ SwapChainAddress = 'A'; MsBetweenPresents = '22.5'; msGPUActive = '17.8'; msInPresentAPI = '0.5'; msUntilRenderComplete = '7.8' } }
    $fmOff = Measure-Frames $rowsOff 'BPC_OFF_Active1x' 45
    $fmOn = Measure-Frames $rowsOn 'BPC_ON_Active1x' 45
    $djOff = [pscustomobject]@{
        main_thread_cpu_total_ms_frame = 20.5
        main_thread_blocked_or_wait_ms_frame = 4.5
        main_thread_cpu_util_pct = 82.0
        process_all_threads_cpu_ms_frame = 36.2
        draw_call_data_snapshot = [pscustomobject]@{ total_real_submissions = 1647; total_batched_saved_instances = 108108 }
        zones = @(
            [pscustomobject]@{ zone = 'BuildingAI.RenderProps'; excl_avg_ms = 5.4; incl_avg_ms = 5.4; excl_p99_ms = 7.1; excl_max_ms = 9.2; calls_frame = 612.5 },
            [pscustomobject]@{ zone = 'BuildingManager.EndRendering'; excl_avg_ms = 1.2; incl_avg_ms = 6.6; excl_p99_ms = 2.0; excl_max_ms = 3.1; calls_frame = 1.0 }
        )
        os_threads_summary = [pscustomobject]@{
            method = 'Toolhelp32+GetThreadTimes'
            non_main_cpu_ms_frame = 15.7
            top_non_main_thread_id = 4242
            top_non_main_cpu_ms_frame = 6.8
            unaccounted_short_lived_cpu_ms_frame = 0.2
            tracked_threads_end = 28
            tid_reused_count = 0
        }
    }
    $djOn = [pscustomobject]@{
        main_thread_cpu_total_ms_frame = 18.1
        main_thread_blocked_or_wait_ms_frame = 4.4
        main_thread_cpu_util_pct = 80.4
        process_all_threads_cpu_ms_frame = 33.4
        draw_call_data_snapshot = [pscustomobject]@{ total_real_submissions = 1647; total_batched_saved_instances = 108108 }
        zones = @(
            [pscustomobject]@{ zone = 'BuildingAI.RenderProps'; excl_avg_ms = 2.9; incl_avg_ms = 2.9; excl_p99_ms = 4.2; excl_max_ms = 5.5; calls_frame = 612.5 },
            [pscustomobject]@{ zone = 'BuildingManager.EndRendering'; excl_avg_ms = 1.1; incl_avg_ms = 4.0; excl_p99_ms = 1.9; excl_max_ms = 2.9; calls_frame = 1.0 }
        )
        os_threads_summary = [pscustomobject]@{
            method = 'Toolhelp32+GetThreadTimes'
            non_main_cpu_ms_frame = 15.3
            top_non_main_thread_id = 4242
            top_non_main_cpu_ms_frame = 6.7
            unaccounted_short_lived_cpu_ms_frame = 0.1
            tracked_threads_end = 28
            tid_reused_count = 0
        }
    }
    $sOff = Format-AbSummary $fmOff $djOff
    $sOn = Format-AbSummary $fmOn $djOn
    $cmp = @(Compare-Arms $sOff $sOn)
    $bpcRow = $cmp | Where-Object { $_.Metric -eq 'BuildingPropsExclMs' }
    $bmRow = $cmp | Where-Object { $_.Metric -eq 'BuildingMgrInclMs' }
    if ($bpcRow.Delta -ne -2.5 -or $bmRow.Delta -ne -2.6 -or $sOff.BuildingPropsCalls -ne 612.5 -or $sOn.OsTopNonMainTid -ne 4242 -or $sOff.FPS -ne 40) {
        throw 'Summary/compare self-test failed'
    }
    # 4. Graceful fallback when os_threads_summary is absent
    $djLegacy = [pscustomobject]@{
        main_thread_cpu_total_ms_frame = 20.0
        main_thread_blocked_or_wait_ms_frame = 5.0
        main_thread_cpu_util_pct = 80.0
        process_all_threads_cpu_ms_frame = 35.0
        draw_call_data_snapshot = [pscustomobject]@{ total_real_submissions = 100; total_batched_saved_instances = 500 }
        zones = @()
    }
    $sLeg = Format-AbSummary $fmOff $djLegacy
    if ($sLeg.OsThreadMethod -ne 'N/A') { throw 'Legacy JSON fallback self-test failed' }
    if ((Format-Trigger '  SAVE_CAMERA  ') -ne 'SAVE_CAMERA') { throw 'Trigger format self-test failed' }
    Write-Host 'BenchBuildingProps130 synthetic self-test: PASS'
    return
}

if ($ReprocessDir) {
    $rpDir = (Resolve-Path -LiteralPath $ReprocessDir).Path
    $rpResults = New-Object 'System.Collections.Generic.List[object]'
    $rpLookup = @{}
    foreach ($phaseSpec in @(
        @{ Name = 'BPC_OFF_Active1x'; Sec = $ActiveSec; Required = $true },
        @{ Name = 'BPC_ON_Active1x';  Sec = $ActiveSec; Required = $true },
        @{ Name = 'BPC_OFF_Paused';   Sec = $PausedSec; Required = $false },
        @{ Name = 'BPC_ON_Paused';    Sec = $PausedSec; Required = $false }
    )) {
        $pName = $phaseSpec.Name
        $csvPath = Join-Path $rpDir "$pName.csv"
        $jsonPath = Join-Path $rpDir "renderdiag_$pName.json"
        if (-not (Test-Path -LiteralPath $csvPath) -or -not (Test-Path -LiteralPath $jsonPath)) {
            if ($phaseSpec.Required) { throw "Missing required file in ${rpDir}: $pName.csv or renderdiag_$pName.json" }
            continue
        }
        $rows = Filter-DominantPid @(Import-Csv -LiteralPath $csvPath)
        $fm = Measure-Frames $rows $pName $phaseSpec.Sec
        $dj = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
        $summary = Format-AbSummary $fm $dj
        $rpResults.Add($summary)
        $rpLookup[$pName] = $summary
    }
    $cmpActive = @(Compare-Arms $rpLookup['BPC_OFF_Active1x'] $rpLookup['BPC_ON_Active1x'])
    Write-Host "=== REPROCESSED (READ-ONLY): $rpDir ===" -ForegroundColor Cyan
    $rpResults | Format-Table Arm, FPS, FrameTimeMs, GpuActiveMs, MainCpuExecMs, MainWaitMs, BuildingPropsExclMs, BuildingPropsP99Ms, BuildingPropsMaxMs, BuildingPropsCalls, BuildingMgrInclMs, BuildingMgrExclMs, OsThreadMethod -AutoSize | Out-Host
    Write-Host "`n=== COMPARISON: ACTIVE 1X ===" -ForegroundColor Cyan
    $cmpActive | Format-Table -AutoSize | Out-Host
    $cmpPaused = $null
    if ($rpLookup.ContainsKey('BPC_OFF_Paused') -and $rpLookup.ContainsKey('BPC_ON_Paused')) {
        $cmpPaused = @(Compare-Arms $rpLookup['BPC_OFF_Paused'] $rpLookup['BPC_ON_Paused'])
        Write-Host "`n=== COMPARISON: PAUSED ===" -ForegroundColor Cyan
        $cmpPaused | Format-Table -AutoSize | Out-Host
    }
    if ($OutDir) {
        New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
        $rpResults | Export-Csv (Join-Path $OutDir 'results_reprocessed.csv') -NoTypeInformation
        $cmpActive | Export-Csv (Join-Path $OutDir 'comparison_Active1x_reprocessed.csv') -NoTypeInformation
        if ($cmpPaused) { $cmpPaused | Export-Csv (Join-Path $OutDir 'comparison_Paused_reprocessed.csv') -NoTypeInformation }
        Write-Host "Exported reprocessed CSVs to $OutDir" -ForegroundColor Green
    }
    return
}

if ($Recover) { Restore-State; Check-Saves; return }
if (Test-Path -LiteralPath $pending) { throw 'Pending BuildingPropsAB recovery exists. Run -Recover first.' }
if (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue) { throw 'Close Cities and Lossless Scaling (including tray) first.' }
foreach ($p in 'Quick120', 'FastFrustumAB', 'ShadowAB', 'BuildingLodAB', 'RenderDiag130') {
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
$poseNote = if (Test-Path -LiteralPath $poseFile) { 'FOUND' } else { 'will be saved on first F8' }
Write-Host "Preflight OK [BuildingPropsAB]. Live=v1.2.3 RC ($rcHash), DiagDLL=$diagHash, Pose=$poseNote, Profile=MaximumQuality+CrispNordic, LS=OFF." -ForegroundColor Green
if (!$Run) { Write-Host 'Read-only preflight. Live A/B benchmark requires -Run (in elevated PowerShell).' -ForegroundColor Cyan; return }

if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use elevated PowerShell as the same Windows user.'
}
if (!(Get-Process steam -ErrorAction SilentlyContinue)) { throw 'Start Steam normally first.' }

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class BpcAbWin {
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
    while ([BpcAbWin]::F8()) { Start-Sleep -Milliseconds 100 }
    while ((Get-Date) -lt $limit) {
        if ($proc.HasExited) { throw 'Cities closed early.' }
        if (Get-Process LosslessScaling -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during native A/B benchmark.' }
        if ([BpcAbWin]::Active($proc.Id) -and [BpcAbWin]::F8()) { return }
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
    $telProc = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$collector`" -OutFile `"$hwFile`" -IntervalMs 1000 -ProcessName Cities" -WindowStyle Hidden -PassThru

    $armResults = New-Object 'System.Collections.Generic.List[object]'
    $armLookup = @{}
    foreach ($arm in @(
        @{ Key = 'BPC_OFF'; Enabled = $false; Note = 'BuildingPropsCache = OFF (baseline)' },
        @{ Key = 'BPC_ON';  Enabled = $true;  Note = 'BuildingPropsCache = ON  (experimental)' }
    )) {
        if (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue) { throw 'Close Cities and Lossless Scaling before starting next arm.' }
        $armXml = Update-ArmConfigXml $origCfgRaw $arm.Enabled
        Set-Content -LiteralPath $cfg -Value $armXml -Encoding UTF8

        if ($UseBenchRequest) {
            Set-Content -LiteralPath $benchReqFile -Value (Build-BenchRequestJson "$($arm.Key)_Active1x" $arm.Enabled $WarmupSec $ActiveSec) -Encoding UTF8
        } elseif (Test-Path -LiteralPath $benchReqFile) {
            # Prevent stray BenchRequest from fighting locked camera pose during RenderDiag capture.
            Remove-Item -LiteralPath $benchReqFile -Force -ErrorAction SilentlyContinue
        }

        $launchTime = (Get-Date).AddSeconds(-2)
        $logFile = "$game\Cities_Data\output_log.txt"
        Write-Host "`n=== Arm: $($arm.Key) — $($arm.Note) ===" -ForegroundColor Cyan
        $proc = Start-Process -FilePath "$game\Cities.exe" -WorkingDirectory $game -ArgumentList '-noWorkshop', '-force-d3d11' -PassThru
        $null = $proc.Handle
        Write-Host 'Load CS1Turbo_Bench_Copy (MaximumQuality + CrispNordic, LS OFF).' -ForegroundColor Yellow

        $dl = (Get-Date).AddMinutes(10); $loaded = $false
        while ((Get-Date) -lt $dl) {
            if ($proc.HasExited) { throw "Cities exited during load ($($arm.Key))." }
            if ((Test-Path -LiteralPath $logFile) -and (Get-Item -LiteralPath $logFile).LastWriteTime -ge $launchTime) {
                $raw = Get-Content -LiteralPath $logFile -Raw -ErrorAction SilentlyContinue
                if ($raw -and $raw -match 'Loaded simulation data from:' -and $raw -match 'RENDER_DIAG: Deep rendering profiler patches installed') {
                    $loaded = $true; break
                }
            }
            Start-Sleep -Milliseconds 500
        }
        if (!$loaded) { throw "Load timeout or RENDER_DIAG patches missing ($($arm.Key))." }
        $rawLog = Get-Content -LiteralPath $logFile -Raw
        if ($arm.Enabled -and $rawLog -notmatch 'BuildingPropsCache') {
            Write-Warning "BuildingPropsCache log message not found in output_log.txt for $($arm.Key) — verify CS1Turbo.log!"
        }

        if (Test-Path -LiteralPath $poseFile) {
            Write-Host "Saved camera pose found ($poseFile). Press F8 to snap to locked Dense Center pose and run $($arm.Key)." -ForegroundColor Yellow
        } else {
            Write-Host "Position Dense Center camera ONCE (1x speed), then press F8. Camera pose will be saved & reused for BPC_ON." -ForegroundColor Yellow
        }
        [console]::Beep(700, 150)
        Wait-F8 $proc
        [console]::Beep(900, 150)

        if (-not (Test-Path -LiteralPath $poseFile)) {
            $null = Send-Trigger 'SAVE_CAMERA' -WaitDone
            Write-Host 'Saved locked camera pose.' -ForegroundColor Green
        } else {
            $null = Send-Trigger 'SNAP_CAMERA' -WaitDone
            Write-Host 'Snapped to saved locked camera pose.' -ForegroundColor Green
        }

        $phases = @(@{ Name = "$($arm.Key)_Active1x"; Pause = 0; Warmup = $WarmupSec; Sec = $ActiveSec })
        if ($IncludePaused) {
            $phases += @{ Name = "$($arm.Key)_Paused"; Pause = 1; Warmup = 10; Sec = $PausedSec }
        }
        foreach ($phase in $phases) {
            $pName = $phase.Name
            Write-Host "`n--- Phase: $pName (warmup $($phase.Warmup)s, capture $($phase.Sec)s) ---" -ForegroundColor Cyan
            $null = Send-Trigger 'SNAP_CAMERA' -WaitDone
            $null = Send-Trigger ("SET_PAUSED " + $phase.Pause) -WaitDone
            for ($i = 0; $i -lt $phase.Warmup; $i++) {
                if ($proc.HasExited) { throw "Cities exited during $pName warmup." }
                if (![BpcAbWin]::Active($proc.Id)) { throw "Focus lost during $pName warmup." }
                Start-Sleep 1
            }
            $csvPm = Join-Path $dir "$pName.csv"
            $null = Send-Trigger ("START " + $pName)
            [console]::Beep(1100, 120)
            $cap = Start-Process -FilePath $pm -ArgumentList ("--session_name Bpc$id$pName --process_name Cities.exe --v1_metrics --no_console_stats --timed $($phase.Sec) --terminate_after_timed --output_file " + [char]34 + $csvPm + [char]34) -WindowStyle Hidden -PassThru
            $null = $cap.Handle; $lost = $false; $cd = (Get-Date).AddSeconds($phase.Sec + 30)
            while (!$cap.WaitForExit(250)) {
                if (![BpcAbWin]::Active($proc.Id)) { $lost = $true }
                if ((Get-Date) -gt $cd) { throw "PresentMon timeout ($pName)." }
            }
            $cap.WaitForExit()
            $doneResp = Send-Trigger ("STOP " + $pName) -WaitDone -TimeoutSec 20
            if ($lost) { throw "Focus lost during $pName capture." }

            $diagJsonPath = Join-Path $exportDir "renderdiag_$pName.json"
            $diagCsvPath = Join-Path $exportDir "renderdiag_${pName}_zones.csv"
            Copy-Item -LiteralPath $diagJsonPath -Destination (Join-Path $dir "renderdiag_$pName.json") -Force
            Copy-Item -LiteralPath $diagCsvPath -Destination (Join-Path $dir "renderdiag_${pName}_zones.csv") -Force

            $fm = Measure-Frames @((Import-Csv $csvPm) | Where-Object ProcessID -eq $proc.Id) $pName $phase.Sec
            $dj = Get-Content -LiteralPath $diagJsonPath -Raw | ConvertFrom-Json
            $summary = Format-AbSummary $fm $dj
            $armResults.Add($summary)
            $armLookup[$pName] = $summary
            Write-Host "--- $pName Complete ($doneResp) ---" -ForegroundColor Green
            $summary | Format-Table Arm, FPS, FrameTimeMs, GpuActiveMs, MainCpuExecMs, BuildingPropsExclMs, OsNonMainCpuMs, OsTopNonMainTid, OsTopNonMainCpuMs -AutoSize | Out-Host
            if ($dj.PSObject.Properties['os_threads_top'] -and $dj.os_threads_top) {
                $dj.os_threads_top | Select-Object -First 6 | Format-Table tid, is_main, cpu_ms_frame, pct_of_wall, state_end, wait_reason_end -AutoSize | Out-Host
            }
        }
        $null = Send-Trigger 'SET_PAUSED 0' -WaitDone
        [console]::Beep(1100, 180); [console]::Beep(700, 220)
        Write-Host "Arm $($arm.Key) complete. Quit Cities.exe WITHOUT saving." -ForegroundColor Yellow
        $proc.WaitForExit()
        "$($arm.Key) exit $($proc.ExitCode)" | Add-Content (Join-Path $dir 'exit.txt')
        $proc = $null
    }

    $armResults | Export-Csv (Join-Path $dir 'results.csv') -NoTypeInformation
    $cmpActive = @(Compare-Arms $armLookup['BPC_OFF_Active1x'] $armLookup['BPC_ON_Active1x'])
    $cmpActive | Export-Csv (Join-Path $dir 'comparison_Active1x.csv') -NoTypeInformation
    Write-Host "`n=== BUILDING PROPS CACHE A/B — ACTIVE 1X (DENSE CENTER) ===" -ForegroundColor Cyan
    $cmpActive | Format-Table -AutoSize | Out-Host
    if ($IncludePaused -and $armLookup.ContainsKey('BPC_OFF_Paused') -and $armLookup.ContainsKey('BPC_ON_Paused')) {
        $cmpPaused = @(Compare-Arms $armLookup['BPC_OFF_Paused'] $armLookup['BPC_ON_Paused'])
        $cmpPaused | Export-Csv (Join-Path $dir 'comparison_Paused.csv') -NoTypeInformation
        Write-Host "`n=== BUILDING PROPS CACHE A/B — PAUSED (DENSE CENTER) ===" -ForegroundColor Cyan
        $cmpPaused | Format-Table -AutoSize | Out-Host
    }
}
finally {
    if ($telProc -and !$telProc.HasExited) {
        try { Stop-Process -Id $telProc.Id -Force -ErrorAction SilentlyContinue } catch {}
    }
    if ($proc -and !$proc.HasExited) {
        Write-Warning "Cities.exe is still running! Close it WITHOUT saving, then run: .\scripts\BenchBuildingProps130.ps1 -Recover"
    } else {
        Restore-State
        Check-Saves
        Write-Host "Save hashes OK. Results: $dir"
    }
}
