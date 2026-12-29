# Automated A/B Dense Center benchmark for CS1 Turbo v1.3 Step 2.2 (TreeInstancer OFF vs ON).
# Temporarily deploys isolated build\v13-diag\RENDER_DIAG\CS1Turbo.dll (includes TreeInstancer and
# RenderDiagProfiler with Win32 Toolhelp32 per-OS-thread CPU snapshot + tree_instancer stats),
# compares TI_OFF vs TI_ON (or Near-only via -NearOnly) on identical locked camera
# (CS1Turbo_DiagCamera.json + F8), MaximumQuality + CrispNordic, LS OFF, then ALWAYS restores live
# v1.2.3 RC DLL, original CS1Turbo_Config.xml, and any pre-existing CS1Turbo_BenchRequest.json.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [switch]$NearOnly,
    [switch]$AllSources,
    [switch]$IncludePaused,
    [switch]$CaptureScreenshots,
    [switch]$UseBenchRequest,
    [int]$WarmupSec = 15,
    [int]$ActiveSec = 45,
    [int]$PausedSec = 30,
    [string]$ReprocessDir = '',
    [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\TreeInstancerAB'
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
function Update-ArmConfigXml([string]$sourceXmlText, [bool]$enableInstancer, [bool]$includeLod, [bool]$allSources = $false) {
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
    Set-XmlElement $doc $rootNode 'EnableBuildingPropsCache' 'false'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancer' ($(if ($enableInstancer) { 'true' } else { 'false' }))
    Set-XmlElement $doc $rootNode 'EnableTreeInstancerAllSources' ($(if ($enableInstancer -and $allSources) { 'true' } else { 'false' }))
    Set-XmlElement $doc $rootNode 'EnableTreeInstancerLod' ($(if ($includeLod) { 'true' } else { 'false' }))
    return $doc.OuterXml
}
function Build-BenchRequestJson([string]$scenario, [int]$tiMode, [int]$warmup, [int]$measure, [int]$allSources = 0) {
    # tiMode: 0=OFF, 1=Near-only, 2=Near+LOD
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
  "treeInstancer": $tiMode,
  "treeInstancerAllSources": $allSources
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
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No TreeInstancerAB recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe first before recovery.' }
    $parts = (Get-Content -LiteralPath $pending -Raw).Trim().Split(' ')
    if ($parts.Count -lt 3) { throw 'Invalid TreeInstancerAB recovery journal.' }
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
function Get-ManagerMetric($diagJson, [string]$mgrName, [string]$field) {
    if ($null -eq $diagJson -or $null -eq $diagJson.draw_call_data_snapshot -or $null -eq $diagJson.draw_call_data_snapshot.managers) { return 0 }
    $m = $diagJson.draw_call_data_snapshot.managers | Where-Object { $_.name -eq $mgrName } | Select-Object -First 1
    if ($null -eq $m -or $null -eq $m.PSObject.Properties[$field]) { return 0 }
    return [int]$m.$field
}
function Read-HwTailSummary([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return [pscustomobject]@{ VramDedMB = -1; VramSharedMB = -1; Gpu3dPct = -1; CpuPct = -1 } }
    $lines = @(Get-Content -LiteralPath $path -Tail 30 -ErrorAction SilentlyContinue | Where-Object { $_ -match ',' })
    if (-not $lines.Count) { return [pscustomobject]@{ VramDedMB = -1; VramSharedMB = -1; Gpu3dPct = -1; CpuPct = -1 } }
    $last = $lines[-1].Split(',')
    if ($last.Count -ge 7) {
        return [pscustomobject]@{
            CpuPct       = [math]::Round((Parse-Num $last[2]), 1)
            Gpu3dPct     = [math]::Round((Parse-Num $last[4]), 1)
            VramDedMB    = [math]::Round((Parse-Num $last[5]), 1)
            VramSharedMB = [math]::Round((Parse-Num $last[6]), 1)
        }
    }
    if ($last.Count -ge 5) {
        return [pscustomobject]@{
            CpuPct       = [math]::Round((Parse-Num $last[0]), 1)
            Gpu3dPct     = [math]::Round((Parse-Num $last[2]), 1)
            VramDedMB    = [math]::Round((Parse-Num $last[3]), 1)
            VramSharedMB = [math]::Round((Parse-Num $last[4]), 1)
        }
    }
    return [pscustomobject]@{ VramDedMB = -1; VramSharedMB = -1; Gpu3dPct = -1; CpuPct = -1 }
}
function Get-TreeInstancerValidationErrors($onJson, $offJson, [switch]$NearOnlyMode, [switch]$AllSourcesMode) {
    $errs = New-Object 'System.Collections.Generic.List[string]'
    if ($null -eq $onJson -or -not $onJson.PSObject.Properties['tree_instancer'] -or $null -eq $onJson.tree_instancer) {
        $errs.Add('missing tree_instancer object in TI_ON JSON')
        return @($errs)
    }
    $ti = $onJson.tree_instancer
    $backend = if ($ti.PSObject.Properties['backend']) { "$($ti.backend)".Trim() } else { '' }
    if (-not $backend -or $backend -eq 'None') { $errs.Add("backend is '$backend' (expected Indirect or DrawMeshInstanced)") }
    if ($ti.PSObject.Properties['patched'] -and (-not [bool]$ti.patched)) { $errs.Add('patched != true') }
    if (-not [bool]$ti.enabled) { $errs.Add('enabled != true') }
    if ($AllSourcesMode) {
        if (-not ($ti.PSObject.Properties['all_sources_enabled'] -and [bool]$ti.all_sources_enabled)) {
            $errs.Add('all_sources_enabled != true (required with -AllSources)')
        }
    }
    if ([bool]$ti.tripped) { $errs.Add('tripped == true') }
    if ($ti.PSObject.Properties['flush_errors'] -and [long]$ti.flush_errors -gt 0) { $errs.Add("flush_errors=$($ti.flush_errors) > 0") }
    if ([int]$ti.near_instances -le 0) { $errs.Add("near_instances=$($ti.near_instances) <= 0") }
    if ([int]$ti.near_batches -le 0) { $errs.Add("near_batches=$($ti.near_batches) <= 0") }
    if (-not $NearOnlyMode) {
        if ([int]$ti.lod_instances -le 0) { $errs.Add("lod_instances=$($ti.lod_instances) <= 0") }
        if ([int]$ti.lod_batches -le 0) { $errs.Add("lod_batches=$($ti.lod_batches) <= 0") }
    }
    if ($null -ne $offJson) {
        $offReal = Get-ManagerMetric $offJson 'TreeManager' 'real_submissions'
        $onReal = Get-ManagerMetric $onJson 'TreeManager' 'real_submissions'
        $offDef = Get-ManagerMetric $offJson 'TreeManager' 'default'
        $onDef = Get-ManagerMetric $onJson 'TreeManager' 'default'
        if ($NearOnlyMode) {
            if ($onDef -ge $offDef -and $onReal -ge $offReal) {
                $errs.Add("TreeManager submissions did not drop in NearOnly mode (default $offDef->$onDef, real $offReal->$onReal)")
            }
        } else {
            if ($onReal -ge $offReal) {
                $errs.Add("TreeManager real_submissions did not drop vs baseline ($offReal->$onReal)")
            }
        }
    }
    return @($errs)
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
            Write-Warning "Screenshot $($shot.Label) was not written within timeout: $($shot.Path)"
        } else {
            Write-Host "Captured $($shot.Label) screenshot: $($shot.Path)" -ForegroundColor Green
        }
    }
    $null = Send-Trigger 'RESTORE_DAYTIME' -WaitDone
}
function Format-AbSummary($fm, $diagJson) {
    $osSum = if ($diagJson.PSObject.Properties['os_threads_summary']) { $diagJson.os_threads_summary } else { $null }
    $ti = if ($diagJson.PSObject.Properties['tree_instancer']) { $diagJson.tree_instancer } else { $null }
    [pscustomobject]@{
        Arm                    = $fm.Arm
        FPS                    = $fm.FPS
        FrameTimeMs            = $fm.FrameTimeMs
        GpuActiveMs            = $fm.GpuActiveMs
        PresentApiMs           = $fm.PresentApiMs
        Low1                   = $fm.Low1
        Low01                  = $fm.Low01
        P99ms                  = $fm.P99ms
        P999ms                 = $fm.P999ms
        Over33                 = $fm.Over33
        MainCpuExecMs          = [math]::Round((Parse-Num $diagJson.main_thread_cpu_total_ms_frame), 2)
        MainWaitMs             = [math]::Round((Parse-Num $diagJson.main_thread_blocked_or_wait_ms_frame), 2)
        MainCpuUtilPct         = [math]::Round((Parse-Num $diagJson.main_thread_cpu_util_pct), 1)
        ProcAllThreadsCpuMs    = [math]::Round((Parse-Num $diagJson.process_all_threads_cpu_ms_frame), 2)
        TreeMgrBeginMs         = Get-ZoneMetric $diagJson 'TreeManager.BeginRendering' 'excl_avg_ms'
        TreeMgrEndMs           = Get-ZoneMetric $diagJson 'TreeManager.EndRendering' 'excl_avg_ms'
        TreeMgrCalls           = [math]::Round((Get-ZoneMetric $diagJson 'TreeManager.EndRendering' 'calls_frame'), 2)
        TreeDefaultCalls       = Get-ManagerMetric $diagJson 'TreeManager' 'default'
        TreeLodCalls           = Get-ManagerMetric $diagJson 'TreeManager' 'lod'
        TreeRealSubmissions    = Get-ManagerMetric $diagJson 'TreeManager' 'real_submissions'
        TreeBatchedSaved       = Get-ManagerMetric $diagJson 'TreeManager' 'batched_saved_instances'
        RealSubmissions        = [int]$diagJson.draw_call_data_snapshot.total_real_submissions
        BatchedSavedInstances  = [int]$diagJson.draw_call_data_snapshot.total_batched_saved_instances
        TiEnabled              = if ($ti) { [bool]$ti.enabled } else { $false }
        TiAllSources           = if ($ti -and $ti.PSObject.Properties['all_sources_enabled']) { [bool]$ti.all_sources_enabled } else { $false }
        TiPatched              = if ($ti -and $ti.PSObject.Properties['patched']) { [bool]$ti.patched } else { $false }
        TiBundleOk             = if ($ti -and $ti.PSObject.Properties['bundle_ok']) { [bool]$ti.bundle_ok } else { $false }
        TiBackend              = if ($ti) { "$($ti.backend)" } else { 'N/A' }
        TiNearBatches          = if ($ti) { [int]$ti.near_batches } else { 0 }
        TiLodBatches           = if ($ti) { [int]$ti.lod_batches } else { 0 }
        TiNearInstances        = if ($ti) { [int]$ti.near_instances } else { 0 }
        TiLodInstances         = if ($ti) { [int]$ti.lod_instances } else { 0 }
        TiNearPreTreeMgr       = if ($ti -and $ti.PSObject.Properties['near_staged_before_tree_mgr']) { [int]$ti.near_staged_before_tree_mgr } else { 0 }
        TiNearInTreeMgr        = if ($ti -and $ti.PSObject.Properties['near_staged_in_tree_mgr']) { [int]$ti.near_staged_in_tree_mgr } else { 0 }
        TiCameraMismatch       = if ($ti -and $ti.PSObject.Properties['fallbacks_by_reason'] -and $ti.fallbacks_by_reason.PSObject.Properties['camera_mismatch']) { [long]$ti.fallbacks_by_reason.camera_mismatch } else { 0L }
        TiVanillaFallbacks     = if ($ti) { [long]$ti.vanilla_fallbacks } else { 0 }
        TiFlushErrors          = if ($ti -and $ti.PSObject.Properties['flush_errors']) { [long]$ti.flush_errors } else { 0 }
        TiTripped              = if ($ti) { [bool]$ti.tripped } else { $false }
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
        'FPS', 'FrameTimeMs', 'GpuActiveMs', 'PresentApiMs', 'Low1', 'Low01', 'P99ms', 'P999ms', 'Over33',
        'MainCpuExecMs', 'MainWaitMs', 'MainCpuUtilPct', 'ProcAllThreadsCpuMs',
        'TreeMgrBeginMs', 'TreeMgrEndMs', 'TreeDefaultCalls', 'TreeLodCalls', 'TreeRealSubmissions', 'TreeBatchedSaved',
        'RealSubmissions', 'BatchedSavedInstances',
        'TiNearBatches', 'TiLodBatches', 'TiNearInstances', 'TiLodInstances', 'TiVanillaFallbacks',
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
function Capture-WindowScreenshot([string]$outPath) {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bmp = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
        $bmp.Save($outPath, [System.Drawing.Imaging.ImageFormat]::Png)
    } finally {
        $g.Dispose()
        $bmp.Dispose()
    }
}

if ($SelfTest) {
    # 1. XML updater (handles missing EnableTreeInstancer / EnableTreeInstancerLod from v1.2.3 XML)
    $sampleXml = '<TurboConfig><Enabled>false</Enabled><SafeMode>true</SafeMode><Profile>Balanced</Profile><VisualPreset>Vanilla</VisualPreset></TurboConfig>'
    [xml]$outOff = Update-ArmConfigXml $sampleXml $false $true
    [xml]$outOnFull = Update-ArmConfigXml $sampleXml $true $true
    [xml]$outOnNear = Update-ArmConfigXml $sampleXml $true $false
    [xml]$outOnAll = Update-ArmConfigXml $sampleXml $true $false $true
    if ($outOff.TurboConfig.EnableTreeInstancer -ne 'false' -or $outOff.TurboConfig.EnableTreeInstancerAllSources -ne 'false' -or $outOnFull.TurboConfig.EnableTreeInstancer -ne 'true' -or $outOnFull.TurboConfig.EnableTreeInstancerLod -ne 'true' -or $outOnNear.TurboConfig.EnableTreeInstancerLod -ne 'false' -or $outOnAll.TurboConfig.EnableTreeInstancerAllSources -ne 'true') {
        throw 'XML toggle self-test failed'
    }
    if ($outOnFull.TurboConfig.EnableBuildingPropsCache -ne 'false' -or $outOnFull.TurboConfig.Profile -ne 'MaximumQuality' -or $outOnFull.TurboConfig.VisualPreset -ne 'CrispNordic') {
        throw 'XML preset/isolation self-test failed'
    }
    # 2. BenchRequest JSON generator (0/1/2 + treeInstancerAllSources 0/1)
    $r0 = (Build-BenchRequestJson 'TI_OFF' 0 15 45 0) | ConvertFrom-Json
    $r1 = (Build-BenchRequestJson 'TI_NEAR' 1 15 45 1) | ConvertFrom-Json
    $r2 = (Build-BenchRequestJson 'TI_FULL' 2 15 45 1) | ConvertFrom-Json
    if ($r0.treeInstancer -ne 0 -or $r0.treeInstancerAllSources -ne 0 -or $r1.treeInstancer -ne 1 -or $r1.treeInstancerAllSources -ne 1 -or $r2.treeInstancer -ne 2 -or $r2.treeInstancerAllSources -ne 1 -or $r2.autoQuit -ne $false) {
        throw 'BenchRequest JSON self-test failed'
    }
    # 3. Frame metrics & A/B comparison matching real RenderDiagProfiler + Toolhelp32 + tree_instancer schema
    $rowsOff = 1..1800 | ForEach-Object { [pscustomobject]@{ SwapChainAddress = 'A'; MsBetweenPresents = '25.0'; msGPUActive = '18.5'; msInPresentAPI = '0.5'; msUntilRenderComplete = '8.0' } }
    $rowsOn = 1..2000 | ForEach-Object { [pscustomobject]@{ SwapChainAddress = 'A'; MsBetweenPresents = '22.5'; msGPUActive = '17.2'; msInPresentAPI = '0.4'; msUntilRenderComplete = '7.5' } }
    $fmOff = Measure-Frames $rowsOff 'TI_OFF_Active1x' 45
    $fmOn = Measure-Frames $rowsOn 'TI_ON_Active1x' 45
    $djOff = [pscustomobject]@{
        main_thread_cpu_total_ms_frame = 16.8
        main_thread_blocked_or_wait_ms_frame = 8.2
        main_thread_cpu_util_pct = 67.2
        process_all_threads_cpu_ms_frame = 48.0
        draw_call_data_snapshot = [pscustomobject]@{
            total_real_submissions = 1713
            total_batched_saved_instances = 30951
            managers = @([pscustomobject]@{ name = 'TreeManager'; default = 102; lod = 175; real_submissions = 277; batched_saved_instances = 2556 })
        }
        zones = @(
            [pscustomobject]@{ zone = 'TreeManager.BeginRendering'; excl_avg_ms = 0.068; calls_frame = 1.0 },
            [pscustomobject]@{ zone = 'TreeManager.EndRendering'; excl_avg_ms = 0.4538; calls_frame = 1.0 }
        )
        os_threads_summary = [pscustomobject]@{
            method = 'Toolhelp32+GetThreadTimes'
            non_main_cpu_ms_frame = 31.2
            top_non_main_thread_id = 4242
            top_non_main_cpu_ms_frame = 12.1
            unaccounted_short_lived_cpu_ms_frame = 0.4
            tracked_threads_end = 28
            tid_reused_count = 0
        }
        tree_instancer = [pscustomobject]@{
            enabled = $false; backend = 'None'; near_batches = 0; lod_batches = 0; near_instances = 0; lod_instances = 0; vanilla_fallbacks = 0; tripped = $false
        }
    }
    $djOn = [pscustomobject]@{
        main_thread_cpu_total_ms_frame = 15.9
        main_thread_blocked_or_wait_ms_frame = 6.6
        main_thread_cpu_util_pct = 70.7
        process_all_threads_cpu_ms_frame = 42.5
        draw_call_data_snapshot = [pscustomobject]@{
            total_real_submissions = 1454
            total_batched_saved_instances = 30951
            managers = @([pscustomobject]@{ name = 'TreeManager'; default = 9; lod = 9; real_submissions = 18; batched_saved_instances = 2556 })
        }
        zones = @(
            [pscustomobject]@{ zone = 'TreeManager.BeginRendering'; excl_avg_ms = 0.065; calls_frame = 1.0 },
            [pscustomobject]@{ zone = 'TreeManager.EndRendering'; excl_avg_ms = 0.21; calls_frame = 1.0 }
        )
        os_threads_summary = [pscustomobject]@{
            method = 'Toolhelp32+GetThreadTimes+ManagedState'
            non_main_cpu_ms_frame = 26.6
            top_non_main_thread_id = 4242
            top_non_main_cpu_ms_frame = 9.4
            unaccounted_short_lived_cpu_ms_frame = 0.3
            tracked_threads_end = 28
            tid_reused_count = 0
        }
        tree_instancer = [pscustomobject]@{
            enabled = $true; backend = 'Indirect'; near_batches = 9; lod_batches = 9; near_instances = 102; lod_instances = 2745; vanilla_fallbacks = 0; tripped = $false
        }
    }
    $sOff = Format-AbSummary $fmOff $djOff
    $sOn = Format-AbSummary $fmOn $djOn
    $cmp = @(Compare-Arms $sOff $sOn)
    $subRow = $cmp | Where-Object { $_.Metric -eq 'TreeRealSubmissions' }
    if ($subRow.Delta -ne -259 -or $sOn.TiBackend -ne 'Indirect' -or $sOn.OsTopNonMainTid -ne 4242 -or $sOn.TiLodInstances -ne 2745) {
        throw 'Summary/compare self-test failed'
    }
    # 4. Graceful fallback when os_threads_summary / tree_instancer absent
    $djLegacy = [pscustomobject]@{
        main_thread_cpu_total_ms_frame = 20.0
        main_thread_blocked_or_wait_ms_frame = 5.0
        main_thread_cpu_util_pct = 80.0
        process_all_threads_cpu_ms_frame = 35.0
        draw_call_data_snapshot = [pscustomobject]@{ total_real_submissions = 100; total_batched_saved_instances = 500; managers = @() }
        zones = @()
    }
    $sLeg = Format-AbSummary $fmOff $djLegacy
    if ($sLeg.OsThreadMethod -ne 'N/A' -or $sLeg.TiBackend -ne 'N/A') { throw 'Legacy JSON fallback self-test failed' }
    if ((Format-Trigger '  SAVE_CAMERA  ') -ne 'SAVE_CAMERA') { throw 'Trigger format self-test failed' }
    # 5. Hard fail-fast negative test (TI_ON with backend=None must be rejected)
    $djBadOn = [pscustomobject]@{
        draw_call_data_snapshot = [pscustomobject]@{ managers = @([pscustomobject]@{ name = 'TreeManager'; default = 98; lod = 172; real_submissions = 270 }) }
        tree_instancer = [pscustomobject]@{ enabled = $true; patched = $false; backend = 'None'; near_batches = 0; lod_batches = 0; near_instances = 0; lod_instances = 0; flush_errors = 0; tripped = $false }
    }
    if ((Get-TreeInstancerValidationErrors $djBadOn $djOff).Count -eq 0) { throw 'Fail-fast self-test failed: backend=None must be rejected' }
    if ((Get-TreeInstancerValidationErrors $djOn $djOff -AllSourcesMode).Count -eq 0) { throw 'Fail-fast self-test failed: -AllSourcesMode must reject missing/false all_sources_enabled' }
    # 6. 5-column hw_telemetry.txt VRAM reader self-test (matches scripts/telemetry_collector.ps1)
    $tmpHw = Join-Path $env:TEMP ("ti_hw_" + [guid]::NewGuid().ToString('N') + '.txt')
    try {
        '14.5,62.0,67.2,3934.0,345.0' | Set-Content -LiteralPath $tmpHw -Encoding ASCII
        $hw5 = Read-HwTailSummary $tmpHw
        if ($hw5.VramDedMB -ne 3934.0 -or $hw5.VramSharedMB -ne 345.0 -or $hw5.Gpu3dPct -ne 67.2 -or $hw5.CpuPct -ne 14.5) {
            throw "5-col Read-HwTailSummary self-test failed: $($hw5 | ConvertTo-Json -Compress)"
        }
    } finally {
        if (Test-Path -LiteralPath $tmpHw) { Remove-Item -LiteralPath $tmpHw -Force -ErrorAction SilentlyContinue }
    }
    Write-Host 'BenchTreeInstancer130 synthetic self-test: PASS'
    return
}

if ($ReprocessDir) {
    $rpDir = (Resolve-Path -LiteralPath $ReprocessDir).Path
    $rpResults = New-Object 'System.Collections.Generic.List[object]'
    $rpLookup = @{}
    $rpJson = @{}
    foreach ($phaseSpec in @(
        @{ Name = 'TI_OFF_Active1x'; Sec = $ActiveSec; Required = $true },
        @{ Name = 'TI_ON_Active1x';  Sec = $ActiveSec; Required = $true },
        @{ Name = 'TI_OFF_Paused';   Sec = $PausedSec; Required = $false },
        @{ Name = 'TI_ON_Paused';    Sec = $PausedSec; Required = $false }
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
        $rpJson[$pName] = $dj
    }
    $vErrs = @(Get-TreeInstancerValidationErrors $rpJson['TI_ON_Active1x'] $rpJson['TI_OFF_Active1x'] -NearOnlyMode:$NearOnly -AllSourcesMode:$AllSources)
    $status = if ($vErrs.Count -gt 0) { 'INVALID' } else { 'VALID' }
    $cmpActive = @(Compare-Arms $rpLookup['TI_OFF_Active1x'] $rpLookup['TI_ON_Active1x'])
    Write-Host "=== REPROCESSED (READ-ONLY) [$status]: $rpDir ===" -ForegroundColor $(if ($status -eq 'VALID') { 'Cyan' } else { 'Red' })
    $rpResults | Format-Table Arm, FPS, FrameTimeMs, GpuActiveMs, MainCpuExecMs, TreeMgrEndMs, TreeRealSubmissions, TiBackend, TiNearBatches, TiLodBatches, OsThreadMethod, OsNonMainCpuMs -AutoSize | Out-Host
    Write-Host "`n=== COMPARISON: ACTIVE 1X ($status) ===" -ForegroundColor Cyan
    $cmpActive | Format-Table -AutoSize | Out-Host
    if ($OutDir) {
        New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
        $rpResults | Export-Csv (Join-Path $OutDir 'results_reprocessed.csv') -NoTypeInformation
        $cmpActive | Export-Csv (Join-Path $OutDir 'comparison_Active1x_reprocessed.csv') -NoTypeInformation
        Write-Host "Exported reprocessed CSVs to $OutDir" -ForegroundColor Green
    }
    if ($vErrs.Count -gt 0) {
        Write-Host ("INVALID: " + ($vErrs -join '; ')) -ForegroundColor Red
        exit 2
    }
    return
}

if ($Recover) { Restore-State; Check-Saves; return }
if (Test-Path -LiteralPath $pending) { throw 'Pending TreeInstancerAB recovery exists. Run -Recover first.' }
if (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue) { throw 'Close Cities and Lossless Scaling (including tray) first.' }
foreach ($p in 'Quick120', 'FastFrustumAB', 'ShadowAB', 'BuildingLodAB', 'RenderDiag130', 'BuildingPropsAB') {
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
$modeNote = if ($NearOnly) { 'NearOnly' } else { 'Near+LOD' }
Write-Host "Preflight OK [TreeInstancerAB]. Mode=$modeNote, AllSources=$($AllSources.IsPresent), Live=v1.2.3 RC ($rcHash), DiagDLL=$diagHash, Pose=$poseNote, Profile=MaximumQuality+CrispNordic, LS=OFF." -ForegroundColor Green
if (!$Run) { Write-Host 'Read-only preflight. Live A/B benchmark requires -Run (in elevated PowerShell).' -ForegroundColor Cyan; return }

if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use elevated PowerShell as the same Windows user.'
}
if (!(Get-Process steam -ErrorAction SilentlyContinue)) { throw 'Start Steam normally first.' }

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class TiAbWin {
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
    while ([TiAbWin]::F8()) { Start-Sleep -Milliseconds 100 }
    while ((Get-Date) -lt $limit) {
        if ($proc.HasExited) { throw 'Cities closed early.' }
        if (Get-Process LosslessScaling -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during native A/B benchmark.' }
        if ([TiAbWin]::Active($proc.Id) -and [TiAbWin]::F8()) { return }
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
    $armJson = @{}
    $includeLod = (-not $NearOnly)
    $onMode = if ($NearOnly) { 1 } else { 2 }
    $onAllSrc = $AllSources.IsPresent
    $onAllSrcInt = if ($onAllSrc) { 1 } else { 0 }
    foreach ($arm in @(
        @{ Key = 'TI_OFF'; Enabled = $false; Mode = 0;       AllSrc = $false; AllSrcInt = 0; Note = 'TreeInstancer = OFF (baseline)' },
        @{ Key = 'TI_ON';  Enabled = $true;  Mode = $onMode; AllSrc = $onAllSrc; AllSrcInt = $onAllSrcInt; Note = "TreeInstancer = ON ($modeNote, AllSources=$onAllSrc)" }
    )) {
        if (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue) { throw 'Close Cities and Lossless Scaling before starting next arm.' }
        $armXml = Update-ArmConfigXml $origCfgRaw $arm.Enabled $includeLod $arm.AllSrc
        Set-Content -LiteralPath $cfg -Value $armXml -Encoding UTF8

        if ($UseBenchRequest) {
            Set-Content -LiteralPath $benchReqFile -Value (Build-BenchRequestJson "$($arm.Key)_Active1x" $arm.Mode $WarmupSec $ActiveSec $arm.AllSrcInt) -Encoding UTF8
        } elseif (Test-Path -LiteralPath $benchReqFile) {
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

        if (Test-Path -LiteralPath $poseFile) {
            Write-Host "Saved camera pose found ($poseFile). Press F8 to snap to locked Dense Center pose and run $($arm.Key)." -ForegroundColor Yellow
        } else {
            Write-Host "Position Dense Center camera ONCE (1x speed), then press F8. Pose will be saved & reused." -ForegroundColor Yellow
        }
        [console]::Beep(700, 150)
        Wait-F8 $proc
        [console]::Beep(900, 150)

        if (-not (Test-Path -LiteralPath $poseFile)) {
            $null = Send-Trigger 'SAVE_CAMERA' -WaitDone
        } else {
            $null = Send-Trigger 'SNAP_CAMERA' -WaitDone
        }

        if ($CaptureScreenshots) {
            Capture-DayNightScreenshots $dir $arm.Key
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
                if (![TiAbWin]::Active($proc.Id)) { throw "Focus lost during $pName warmup." }
                Start-Sleep 1
            }
            $csvPm = Join-Path $dir "$pName.csv"
            $null = Send-Trigger ("START " + $pName)
            [console]::Beep(1100, 120)
            $cap = Start-Process -FilePath $pm -ArgumentList ("--session_name Ti$id$pName --process_name Cities.exe --v1_metrics --no_console_stats --timed $($phase.Sec) --terminate_after_timed --output_file " + [char]34 + $csvPm + [char]34) -WindowStyle Hidden -PassThru
            $null = $cap.Handle; $lost = $false; $cd = (Get-Date).AddSeconds($phase.Sec + 30)
            while (!$cap.WaitForExit(250)) {
                if (![TiAbWin]::Active($proc.Id)) { $lost = $true }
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
            $hw = Read-HwTailSummary $hwFile
            $summary | Add-Member -NotePropertyName HwVramDedMB -NotePropertyValue $hw.VramDedMB -Force
            $summary | Add-Member -NotePropertyName HwVramSharedMB -NotePropertyValue $hw.VramSharedMB -Force
            $summary | Add-Member -NotePropertyName HwGpu3dPct -NotePropertyValue $hw.Gpu3dPct -Force
            $armResults.Add($summary)
            $armLookup[$pName] = $summary
            $armJson[$pName] = $dj
            Write-Host "--- $pName Complete ($doneResp) ---" -ForegroundColor Green
            $summary | Format-Table Arm, FPS, FrameTimeMs, GpuActiveMs, TreeMgrEndMs, TreeRealSubmissions, TiBackend, TiNearBatches, TiLodBatches, OsThreadMethod, OsNonMainCpuMs, HwVramDedMB -AutoSize | Out-Host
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

    $vErrs = @(Get-TreeInstancerValidationErrors $armJson['TI_ON_Active1x'] $armJson['TI_OFF_Active1x'] -NearOnlyMode:$NearOnly -AllSourcesMode:$AllSources)
    $valStatus = if ($vErrs.Count -gt 0) { 'INVALID' } else { 'VALID' }
    foreach ($row in $armResults) {
        $row | Add-Member -NotePropertyName ValidationStatus -NotePropertyValue $valStatus -Force
    }
    $armResults | Export-Csv (Join-Path $dir 'results.csv') -NoTypeInformation
    $cmpActive = @(Compare-Arms $armLookup['TI_OFF_Active1x'] $armLookup['TI_ON_Active1x'])
    $cmpActive | Export-Csv (Join-Path $dir 'comparison_Active1x.csv') -NoTypeInformation
    Write-Host "`n=== TREE INSTANCER A/B ($modeNote) [$valStatus] — ACTIVE 1X (DENSE CENTER) ===" -ForegroundColor $(if ($valStatus -eq 'VALID') { 'Cyan' } else { 'Red' })
    $cmpActive | Format-Table -AutoSize | Out-Host
    if ($IncludePaused -and $armLookup.ContainsKey('TI_OFF_Paused') -and $armLookup.ContainsKey('TI_ON_Paused')) {
        $cmpPaused = @(Compare-Arms $armLookup['TI_OFF_Paused'] $armLookup['TI_ON_Paused'])
        $cmpPaused | Export-Csv (Join-Path $dir 'comparison_Paused.csv') -NoTypeInformation
        Write-Host "`n=== TREE INSTANCER A/B ($modeNote) — PAUSED (DENSE CENTER) ===" -ForegroundColor Cyan
        $cmpPaused | Format-Table -AutoSize | Out-Host
    }
    if ($vErrs.Count -gt 0) {
        $msg = "INVALID: " + ($vErrs -join '; ')
        $msg | Set-Content -LiteralPath (Join-Path $dir 'validation.txt') -Encoding ASCII
        throw "TreeInstancer benchmark FAIL-FAST failed! $msg"
    }
    'VALID' | Set-Content -LiteralPath (Join-Path $dir 'validation.txt') -Encoding ASCII
}
finally {
    if ($telProc -and !$telProc.HasExited) {
        try { Stop-Process -Id $telProc.Id -Force -ErrorAction SilentlyContinue } catch {}
    }
    if ($proc -and !$proc.HasExited) {
        Write-Warning "Cities.exe is still running! Close it WITHOUT saving, then run: .\scripts\BenchTreeInstancer130.ps1 -Recover"
    } else {
        Restore-State
        Check-Saves
        Write-Host "Save hashes OK. Results: $dir"
    }
}
