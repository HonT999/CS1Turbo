# Single-launch Step 3.2a diagnostic: NetManager sub-zones + VRAM/PCIe residency + OS thread attribution + Building/Vehicle LOD census.
# Runs at TI+BPC baseline (SSC=OFF). With no arguments, runs read-only preflight.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [switch]$IncludeOutskirts,
    [ValidateRange(0, 3600)][int]$WarmupSec = 10,
    [ValidateRange(3, 3600)][int]$CaptureSec = 30,
    [string]$ReprocessDir = '',
    [string]$OutDir = ''
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\NetVramDiag130'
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
    # Step 3.2 experimental baseline: TI + BPC ON, SSC OFF.
    Set-XmlElement $doc $rootNode 'EnableBuildingPropsCache' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancer' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancerLod' 'true'
    Set-XmlElement $doc $rootNode 'EnableTreeInstancerAllSources' 'true'
    Set-XmlElement $doc $rootNode 'EnableSelectiveShadowCaster' 'false'
    return $doc.OuterXml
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
    # Windows PowerShell 5.1 cannot reliably wrap a generic List[object] in @(...).
    $arr = @()
    if ($null -ne $samples) {
        foreach ($x in $samples) { if ($null -ne $x) { $arr += $x } }
    }
    if ($arr.Count -eq 0) {
        return [pscustomobject]@{
            Samples             = 0
            AdapterDedAvgMB     = -1.0; AdapterSharedAvgMB  = -1.0
            CitiesLocalAvgMB    = -1.0; CitiesLocalMaxMB    = -1.0
            CitiesDedAvgMB      = -1.0; CitiesEvictedAvgMB  = -1.0; CitiesEvictedMaxMB = -1.0
            CitiesNonLocalAvgMB = -1.0; CitiesNonLocalMaxMB = -1.0
            CitiesSharedAvgMB   = -1.0; CitiesCommitAvgMB   = -1.0
            Cities3dAvgPct      = -1.0
            CitiesCopyAvgPct    = -1.0; CitiesCopyMaxPct    = -1.0
            CitiesCompAvgPct    = -1.0
            AdapterCopyAvgPct   = -1.0; AdapterCopyMaxPct   = -1.0
        }
    }
    $adDed = @(); $adShd = @(); $cLoc = @(); $cDed = @(); $cEv = @(); $cNL = @(); $cShd = @(); $cCom = @()
    $c3d = @(); $cCpy = @(); $cCmp = @(); $aCpy = @()
    foreach ($s in $arr) {
        $locV = Parse-Num $s.CitiesLocalMB
        $dedV = Parse-Num $s.CitiesDedMB
        $evV = if ($dedV -gt $locV) { $dedV - $locV } else { 0.0 }
        $adDed += (Parse-Num $s.AdapterDedMB)
        $adShd += (Parse-Num $s.AdapterSharedMB)
        $cLoc  += $locV
        $cDed  += $dedV
        $cEv   += $evV
        $cNL   += (Parse-Num $s.CitiesNonLocalMB)
        $cShd  += (Parse-Num $s.CitiesSharedMB)
        $cCom  += (Parse-Num $s.CitiesCommitMB)
        $c3d   += (Parse-Num $s.CitiesGpu3dPct)
        $cCpy  += (Parse-Num $s.CitiesGpuCopyPct)
        $cCmp  += (Parse-Num $s.CitiesGpuCompPct)
        $aCpy  += (Parse-Num $s.AdapterGpuCopyPct)
    }
    function Avg1($a) { [math]::Round(($a | Measure-Object -Average).Average, 1) }
    function Max1($a) { [math]::Round(($a | Measure-Object -Maximum).Maximum, 1) }
    return [pscustomobject]@{
        Samples             = $arr.Count
        AdapterDedAvgMB     = Avg1 $adDed
        AdapterSharedAvgMB  = Avg1 $adShd
        CitiesLocalAvgMB    = Avg1 $cLoc
        CitiesLocalMaxMB    = Max1 $cLoc
        CitiesDedAvgMB      = Avg1 $cDed
        CitiesEvictedAvgMB  = Avg1 $cEv
        CitiesEvictedMaxMB  = Max1 $cEv
        CitiesNonLocalAvgMB = Avg1 $cNL
        CitiesNonLocalMaxMB = Max1 $cNL
        CitiesSharedAvgMB   = Avg1 $cShd
        CitiesCommitAvgMB   = Avg1 $cCom
        Cities3dAvgPct      = Avg1 $c3d
        CitiesCopyAvgPct    = Avg1 $cCpy
        CitiesCopyMaxPct    = Max1 $cCpy
        CitiesCompAvgPct    = Avg1 $cCmp
        AdapterCopyAvgPct   = Avg1 $aCpy
        AdapterCopyMaxPct   = Max1 $aCpy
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
    $ursVals = New-Object 'System.Collections.Generic.List[double]'
    $urcVals = New-Object 'System.Collections.Generic.List[double]'
    $spanVals = New-Object 'System.Collections.Generic.List[double]'
    $bubVals = New-Object 'System.Collections.Generic.List[double]'
    $ci = [cultureinfo]::InvariantCulture
    foreach ($row in $groups[0].Group) {
        $v = [double]::Parse($row.MsBetweenPresents, $ci)
        if ($v -gt 0 -and $v -lt 60000) {
            $values.Add($v)
            $hasGa = $row.PSObject.Properties['msGPUActive'] -and $row.msGPUActive
            $ga = if ($hasGa) { [double]::Parse($row.msGPUActive, $ci) } else { 0.0 }
            if ($hasGa) { $gpuVals.Add($ga) }
            if ($row.PSObject.Properties['msInPresentAPI'] -and $row.msInPresentAPI) {
                $apiVals.Add([double]::Parse($row.msInPresentAPI, $ci))
            }
            $hasUrs = $row.PSObject.Properties['msUntilRenderStart'] -and $row.msUntilRenderStart
            $hasUrc = $row.PSObject.Properties['msUntilRenderComplete'] -and $row.msUntilRenderComplete
            if ($hasUrs -and $hasUrc) {
                $urs = [double]::Parse($row.msUntilRenderStart, $ci)
                $urc = [double]::Parse($row.msUntilRenderComplete, $ci)
                $span = $urc - $urs
                $ursVals.Add($urs)
                $urcVals.Add($urc)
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
    $values.Sort()
    if ($gpuVals.Count) { $gpuVals.Sort() }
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
        Arm            = $label
        FPS            = [math]::Round(1000 * $n / $sum, 2)
        FrameTimeMs    = [math]::Round($sum / $n, 2)
        P50ms          = [math]::Round($values[[math]::Ceiling($n * 0.50) - 1], 2)
        P99ms          = [math]::Round($values[[math]::Ceiling($n * 0.99) - 1], 2)
        P999ms         = [math]::Round($values[[math]::Ceiling($n * 0.999) - 1], 2)
        Low1           = Low 0.01
        Low01          = Low 0.001
        Over33         = @($values.ToArray() | Where-Object { $_ -gt (1000 / 30) }).Count
        GpuActiveMs    = AvgList $gpuVals
        GpuActiveP50Ms = if ($gpuVals.Count) { [math]::Round($gpuVals[[math]::Ceiling($gpuVals.Count * 0.50) - 1], 2) } else { 0.0 }
        RenderStartMs  = AvgList $ursVals
        RenderDoneMs   = AvgList $urcVals
        GpuSpanMs      = AvgList $spanVals
        GpuBubbleMs    = AvgList $bubVals
        PresentApiMs   = AvgList $apiVals
    }
}
function Get-ArmValidationErrors($json, [string]$label) {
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
    elseif ($false -cne $ssc.enabled) { "${label}: SSC must remain OFF (false) for Step 3.2a baseline" }
    if ($null -eq $json.net_manager_detail) { "${label}: missing net_manager_detail" }
}
function Assert-ValidArm($json, [string]$label) {
    $errors = @(Get-ArmValidationErrors $json $label)
    if ($errors.Count) { throw ($errors -join '; ') }
}
function Get-PresentRows([string]$csv, [int]$citiesId = 0) {
    $rows = @(Import-Csv -LiteralPath $csv | Where-Object { $_.Application -eq 'Cities.exe' })
    if ($citiesId) { return $rows | Where-Object { [int]$_.ProcessID -eq $citiesId } }
    $groups = @($rows | Group-Object ProcessID)
    if ($groups.Count -ne 1 -or !$groups[0].Name) { throw "Expected one Cities process in $csv." }
    return $groups[0].Group
}
function Format-SummaryRow($fm, $dj, $hw) {
    [pscustomobject]@{
        Arm                 = $fm.Arm
        FPS                 = $fm.FPS
        FrameTimeMs         = $fm.FrameTimeMs
        P50ms               = $fm.P50ms
        P99ms               = $fm.P99ms
        P999ms              = $fm.P999ms
        Low1                = $fm.Low1
        Low01               = $fm.Low01
        Over33              = $fm.Over33
        GpuActiveMs         = $fm.GpuActiveMs
        GpuActiveP50Ms      = $fm.GpuActiveP50Ms
        GpuSpanMs           = $fm.GpuSpanMs
        GpuBubbleMs         = $fm.GpuBubbleMs
        PresentApiMs        = $fm.PresentApiMs
        MainCpuExecMs       = [math]::Round((Parse-Num $dj.main_thread_cpu_total_ms_frame), 2)
        MainWaitMs          = [math]::Round((Parse-Num $dj.main_thread_blocked_or_wait_ms_frame), 2)
        OsNonMainCpuMs      = [math]::Round((Parse-Num $dj.os_threads_summary.non_main_cpu_ms_frame), 2)
        GcGen0Delta         = if ($dj.gc_collections) { [int]$dj.gc_collections.gen0_delta } else { -1 }
        AdapterDedAvgMB     = $hw.AdapterDedAvgMB
        AdapterSharedAvgMB  = $hw.AdapterSharedAvgMB
        CitiesLocalAvgMB    = $hw.CitiesLocalAvgMB
        CitiesDedAvgMB      = $hw.CitiesDedAvgMB
        CitiesEvictedAvgMB  = $hw.CitiesEvictedAvgMB
        CitiesEvictedMaxMB  = $hw.CitiesEvictedMaxMB
        CitiesNonLocalAvgMB = $hw.CitiesNonLocalAvgMB
        CitiesSharedAvgMB   = $hw.CitiesSharedAvgMB
        CitiesCommitAvgMB   = $hw.CitiesCommitAvgMB
        Cities3dAvgPct      = $hw.Cities3dAvgPct
        CitiesCopyAvgPct    = $hw.CitiesCopyAvgPct
        CitiesCopyMaxPct    = $hw.CitiesCopyMaxPct
        CitiesCompAvgPct    = $hw.CitiesCompAvgPct
        AdapterCopyAvgPct   = $hw.AdapterCopyAvgPct
        AdapterCopyMaxPct   = $hw.AdapterCopyMaxPct
    }
}
function Show-Report($fm, $dj, $hw, [string]$label, [string]$outDir) {
    $sum = Format-SummaryRow $fm $dj $hw
    if ($outDir) {
        $sum | Export-Csv -LiteralPath (Join-Path $outDir "summary_$label.csv") -NoTypeInformation
    }
    Write-Host "`n=== 1. FRAME & GPU PIPELINE SUMMARY ($label) ===" -ForegroundColor Cyan
    $sum | Format-Table Arm, FPS, FrameTimeMs, P50ms, P99ms, GpuActiveMs, GpuSpanMs, GpuBubbleMs, PresentApiMs, MainCpuExecMs, MainWaitMs, OsNonMainCpuMs, GcGen0Delta -AutoSize | Out-Host

    Write-Host "=== 2. NETMANAGER SUB-ZONE BREAKDOWN ($label) ===" -ForegroundColor Cyan
    $netZones = @($dj.zones | Where-Object {
        $_.zone -like 'Net*' -or $_.zone -eq 'Camera.main(PreCull..Post)' -or $_.zone -eq 'BuildingAI.RenderProps'
    } | Sort-Object { Parse-Num $_.incl_avg_ms } -Descending)
    $netZones | Format-Table zone, calls_frame, incl_avg_ms, excl_avg_ms, excl_p99_ms, incl_max_ms -AutoSize | Out-Host

    $nd = $dj.net_manager_detail
    if ($nd) {
        Write-Host "NetLane: calls=$($nd.lane_calls_frame)/f (empty=$($nd.lane_empty_calls_frame)/f, withProps=$($nd.lane_with_props_calls_frame)/f, propDefsScanned=$($nd.lane_prop_defs_scanned_frame)/f)" -ForegroundColor Yellow
        Write-Host "RenderName: calls=$($nd.render_name_calls_frame)/f (nullData=$($nd.render_name_null_data), dirty=$($nd.render_name_dirty_refreshes), nullMesh=$($nd.render_name_null_mesh), outsideViewport=$($nd.render_name_outside_viewport_frame)/f, alpha=$($nd.road_name_alpha_end))" -ForegroundColor Yellow
        Write-Host "RenderName Dist(/f): <100m=$($nd.render_name_dist_lt100_frame) | 100-250m=$($nd.render_name_dist_100_250_frame) | 250-450m=$($nd.render_name_dist_250_450_frame) | 450-800m=$($nd.render_name_dist_450_800_frame) | >800m=$($nd.render_name_dist_gt800_frame)" -ForegroundColor Yellow
    }

    Write-Host "`n=== 3. VRAM RESIDENCY & PCIe DMA AUDIT ($label, $($hw.Samples) samples) ===" -ForegroundColor Cyan
    $sum | Format-Table AdapterDedAvgMB, AdapterSharedAvgMB, CitiesLocalAvgMB, CitiesDedAvgMB, CitiesEvictedAvgMB, CitiesNonLocalAvgMB, CitiesSharedAvgMB, CitiesCommitAvgMB, Cities3dAvgPct, CitiesCopyAvgPct, CitiesCopyMaxPct, CitiesCompAvgPct, AdapterCopyAvgPct, AdapterCopyMaxPct -AutoSize | Out-Host

    Write-Host "=== 4. TOP 12 OS THREADS WITH START MODULE ($label) ===" -ForegroundColor Cyan
    @($dj.os_threads_top | Select-Object -First 12) | Format-Table tid, is_main, cpu_ms_frame, user_ms, kernel_ms, pct_of_wall, start_module, thread_desc -AutoSize | Out-Host

    Write-Host "=== 5. BUILDING & VEHICLE LOD INSTANCING CENSUS ($label) ===" -ForegroundColor Cyan
    @($dj.render_lod_instancing_headroom | Where-Object { $_.category -in 'Buildings', 'Vehicles', 'Props', 'Citizens' }) | Format-Table -AutoSize | Out-Host
    if ($dj.prefab_census -and $dj.prefab_census.buildings_lod) {
        $bl = $dj.prefab_census.buildings_lod
        Write-Host "Buildings LOD: loaded=$($bl.loaded) withLodMesh=$($bl.with_lod_mesh) withLodComb=$($bl.with_lod_combined) diffShader=$($bl.lod_different_shader) reqHeight=$($bl.require_height_map) reqWater=$($bl.require_water_map)" -ForegroundColor Yellow
        if ($bl.lod_shaders) {
            @($bl.lod_shaders | Select-Object -First 8) | Format-Table name, count -AutoSize | Out-Host
        }
    }
    if ($dj.prefab_census -and $dj.prefab_census.vehicles_lod) {
        $vl = $dj.prefab_census.vehicles_lod
        Write-Host "Vehicles LOD: loaded=$($vl.loaded) withLodMesh=$($vl.with_lod_mesh) withLodComb=$($vl.with_lod_combined) fourColorLod=$($vl.four_color_lod) undergroundLod=$($vl.with_underground_lod)" -ForegroundColor Yellow
        if ($vl.lod_shaders) {
            @($vl.lod_shaders | Select-Object -First 8) | Format-Table name, count -AutoSize | Out-Host
        }
    }
    return $sum
}
function Read-Location([string]$sourceDir, [string]$label, [int]$citiesId = 0, [string]$outDir = '') {
    $json = Get-Content -LiteralPath (Join-Path $sourceDir "renderdiag_$label.json") -Raw | ConvertFrom-Json
    Assert-ValidArm $json $label
    $frames = @(Get-PresentRows (Join-Path $sourceDir "$label.csv") $citiesId)
    $fm = Measure-Frames $frames $label $CaptureSec
    $hwPath = Join-Path $sourceDir "hw_$label.csv"
    $samples = if (Test-Path -LiteralPath $hwPath) { Import-Csv -LiteralPath $hwPath }
    $hw = Summarize-HwExtSamples $samples
    $minSamples = [math]::Max(2, [math]::Floor($CaptureSec / 4))
    if (($hw.CitiesLocalAvgMB -le 0 -and $hw.AdapterDedAvgMB -le 0) -or $hw.Samples -lt $minSamples) {
        throw "$label - missing/incomplete 13-col VRAM telemetry ($($hw.Samples) samples, min=$minSamples)."
    }
    return Show-Report $fm $json $hw $label $outDir
}
function Restore-State {
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No NetVramDiag130 recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe without saving before recovery.' }
    $journal = (Get-Content -LiteralPath $pending -Raw).Trim()
    if ($journal -notmatch '^(?<id>[a-f0-9]{12}) (?<dll>[A-F0-9]{64}) (?<cfg>[A-F0-9]{64}) (?<req>NONE|[A-F0-9]{64})$' -or
        $Matches.dll -ne $rcHash) { throw 'Invalid NetVramDiag130 recovery journal.' }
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
function Assert-CaptureContext($cities, [string]$label) {
    if ($cities.HasExited) { throw "Cities exited during $label." }
    if (![NetVramDiagWin]::Active($cities.Id)) { throw "Cities lost foreground focus during $label." }
    if (Get-Process LosslessScaling -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during diagnostic.' }
}
function Wait-F8($cities) {
    $released = $false
    $deadline = (Get-Date).AddMinutes(15)
    while ((Get-Date) -lt $deadline) {
        if ($cities.HasExited) { throw 'Cities closed before F8.' }
        if (Get-Process LosslessScaling -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during diagnostic.' }
        $down = [NetVramDiagWin]::F8()
        if (!$down) { $released = $true }
        if ($released -and $down -and [NetVramDiagWin]::Active($cities.Id)) { return }
        Start-Sleep -Milliseconds 80
    }
    throw 'F8 timeout.'
}
function Capture-Location($cities, [string]$pose, [string]$resultDir, [string]$sessionId, [string]$label) {
    $optResp = Send-Trigger 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0' -WaitDone
    if ($optResp -notmatch '(^| )BPC=1( |$)' -or $optResp -notmatch '(^| )TI=2( |$)' -or
        $optResp -notmatch '(^| )ALLSRC=1( |$)' -or $optResp -notmatch '(^| )SSC=0( |$)' -or
        $optResp -notmatch '(^| )TI_BACKEND=Indirect( |$)') {
        throw "SET_OPT did not activate Step 3.2a baseline (TI+BPC, SSC=0): $optResp"
    }
    Write-Host "$label [$optResp] - ${WarmupSec}s warmup, ${CaptureSec}s active 1x capture" -ForegroundColor Cyan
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
    $cap = Start-Process -FilePath $pm -ArgumentList "--session_name NVD$sessionId$label --process_name Cities.exe --v1_metrics --no_console_stats --timed $CaptureSec --terminate_after_timed --output_file `"$csv`"" -WindowStyle Hidden -PassThru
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
                    $sample = Parse-HwExtLine (Get-Content -LiteralPath $hwPath -Raw -ErrorAction SilentlyContinue)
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
    return Read-Location $resultDir $label $cities.Id $resultDir
}

if ($SelfTest) {
    $xml = Build-StartupConfigXml '<TurboConfig><Enabled>false</Enabled><SafeMode>true</SafeMode><EnableSelectiveShadowCaster>true</EnableSelectiveShadowCaster></TurboConfig>'
    [xml]$doc = $xml
    $tc = $doc.TurboConfig
    if ($tc.Enabled -ne 'true' -or $tc.SafeMode -ne 'false' -or $tc.Profile -ne 'MaximumQuality' -or
        $tc.VisualPreset -ne 'CrispNordic' -or $tc.EnableBuildingPropsCache -ne 'true' -or
        $tc.EnableTreeInstancer -ne 'true' -or $tc.EnableTreeInstancerLod -ne 'true' -or
        $tc.EnableTreeInstancerAllSources -ne 'true' -or $tc.EnableSelectiveShadowCaster -ne 'false') {
        throw 'Build-StartupConfigXml self-test failed.'
    }
    $s1 = Parse-HwExtLine '12.0,55.0,67.0,4.5,1.0,6.0,3910.0,690.0,3400.0,510.0,3600.0,520.0,4120.0'
    $s2 = Parse-HwExtLine '16.0,61.0,69.0,8.5,2.0,10.0,3920.0,700.0,3450.0,520.0,3650.0,530.0,4180.0'
    if ($null -eq $s1 -or $null -eq $s2) { throw '13-col Parse-HwExtLine failed.' }
    if ($null -ne (Parse-HwExtLine '12.0,55.0,67.0,3910.0,690.0')) { throw '5-col line must be rejected by Parse-HwExtLine.' }
    $hwArr = Summarize-HwExtSamples @($s1, $s2)
    if ($hwArr.Samples -ne 2 -or $hwArr.CitiesLocalAvgMB -ne 3425.0 -or $hwArr.CitiesEvictedAvgMB -ne 200.0 -or
        $hwArr.CitiesCopyAvgPct -ne 6.5 -or $hwArr.CitiesCopyMaxPct -ne 8.5 -or $hwArr.AdapterCopyMaxPct -ne 10.0) {
        throw "Array Summarize-HwExtSamples failed: $($hwArr | ConvertTo-Json -Compress)"
    }
    $hwList = New-Object 'System.Collections.Generic.List[object]'
    $hwEmpty = Summarize-HwExtSamples $hwList
    if ($hwEmpty.Samples -ne 0 -or $hwEmpty.CitiesLocalAvgMB -ne -1.0) { throw 'Empty List[object] self-test failed.' }
    $hwList.Add($s1); $hwList.Add($null); $hwList.Add($s2)
    $hwPop = Summarize-HwExtSamples $hwList
    if ($hwPop.Samples -ne 2 -or $hwPop.CitiesEvictedAvgMB -ne 200.0) { throw 'Populated List[object] self-test failed.' }
    $hwCz = Summarize-HwExtSamples @(
        [pscustomobject]@{
            AdapterDedMB = '3917,4'; AdapterSharedMB = '693,9'; CitiesLocalMB = '3410,2'; CitiesNonLocalMB = '490,4'
            CitiesDedMB = '3610,2'; CitiesSharedMB = '510,5'; CitiesCommitMB = '4120,7'
            CitiesGpu3dPct = '67,5'; CitiesGpuCopyPct = '3,5'; CitiesGpuCompPct = '1,2'; AdapterGpuCopyPct = '5,0'
        },
        [pscustomobject]@{
            AdapterDedMB = '3907'; AdapterSharedMB = '693,9'; CitiesLocalMB = '3400'; CitiesNonLocalMB = '500'
            CitiesDedMB = '3620'; CitiesSharedMB = '520'; CitiesCommitMB = '4140'
            CitiesGpu3dPct = '69,5'; CitiesGpuCopyPct = '7,5'; CitiesGpuCompPct = '1,8'; AdapterGpuCopyPct = '9,0'
        }
    )
    if ($hwCz.Samples -ne 2 -or $hwCz.AdapterDedAvgMB -ne 3912.2 -or $hwCz.CitiesEvictedAvgMB -ne 210.0 -or
        $hwCz.CitiesCopyAvgPct -ne 5.5 -or $hwCz.CitiesCopyMaxPct -ne 7.5 -or $hwCz.AdapterCopyMaxPct -ne 9.0) {
        throw "Czech-comma 13-col Summarize-HwExtSamples failed: $($hwCz | ConvertTo-Json -Compress)"
    }
    $rows = 1..1000 | ForEach-Object {
        [pscustomobject]@{
            SwapChainAddress = 'A'; MsBetweenPresents = '30.0'; msGPUActive = '19.0'; msInPresentAPI = '0.9'
            msUntilRenderStart = '-20.0'; msUntilRenderComplete = '10.0'
        }
    }
    $fm = Measure-Frames $rows 'DC_AUDIT' 30
    if ($fm.GpuSpanMs -ne 30.0 -or $fm.GpuBubbleMs -ne 11.0 -or $fm.GpuActiveMs -ne 19.0) {
        throw "Measure-Frames GpuSpan/GpuBubble self-test failed: $($fm | ConvertTo-Json -Compress)"
    }
    $jOk = [pscustomobject]@{
        tree_instancer = [pscustomobject]@{ enabled = $true; backend = 'Indirect'; all_sources_enabled = $true; tripped = $false; flush_errors = 0 }
        building_props_cache = [pscustomobject]@{ enabled = $true; hits_delta = 1000; tripped = $false }
        selective_shadow_caster = [pscustomobject]@{ enabled = $false }
        net_manager_detail = [pscustomobject]@{ lane_calls_frame = 500.0 }
    }
    if ((Get-ArmValidationErrors $jOk 'DC_AUDIT').Count -ne 0) { throw 'Valid Step 3.2a arm rejected.' }
    $jBadSsc = [pscustomobject]@{
        tree_instancer = $jOk.tree_instancer
        building_props_cache = $jOk.building_props_cache
        selective_shadow_caster = [pscustomobject]@{ enabled = $true }
        net_manager_detail = $jOk.net_manager_detail
    }
    if ((Get-ArmValidationErrors $jBadSsc 'DC_AUDIT').Count -eq 0) { throw 'SSC=true must be rejected in Step 3.2a baseline.' }
    $jBadTi = [pscustomobject]@{
        tree_instancer = [pscustomobject]@{ enabled = $true; backend = 'None'; all_sources_enabled = $true; tripped = $false; flush_errors = 0 }
        building_props_cache = $jOk.building_props_cache
        selective_shadow_caster = $jOk.selective_shadow_caster
        net_manager_detail = $jOk.net_manager_detail
    }
    if ((Get-ArmValidationErrors $jBadTi 'DC_AUDIT').Count -eq 0) { throw 'TI backend=None must be rejected.' }
    Write-Host 'DiagNetVram130 synthetic self-test: PASS'
    return
}

if ($Recover) { Restore-State; Check-Saves; return }

if ($ReprocessDir) {
    $srcDir = (Resolve-Path -LiteralPath $ReprocessDir).Path
    $out = if ($OutDir) { $OutDir } else { $srcDir }
    if (-not (Test-Path -LiteralPath $out)) { New-Item -ItemType Directory -Force -Path $out | Out-Null }
    $allRows = New-Object 'System.Collections.Generic.List[object]'
    foreach ($locKey in 'DC_AUDIT', 'OUT_AUDIT') {
        if (Test-Path -LiteralPath (Join-Path $srcDir "renderdiag_$locKey.json")) {
            $allRows.Add((Read-Location $srcDir $locKey 0 $out))
        }
    }
    if ($allRows.Count -eq 0) { throw "No renderdiag_*_AUDIT.json found in $srcDir" }
    $allRows.ToArray() | Export-Csv -LiteralPath (Join-Path $out 'results.csv') -NoTypeInformation
    return
}

if (Test-Path -LiteralPath $pending) { throw 'Pending NetVramDiag130 recovery exists. Run -Recover first.' }
if (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue) { throw 'Close Cities and Lossless Scaling (including tray) first.' }
foreach ($p in 'Quick120', 'FastFrustumAB', 'ShadowAB', 'BuildingLodAB', 'RenderDiag130', 'BuildingPropsAB', 'TreeInstancerAB', 'TreeInstancerSmoke', 'CombinedAB', 'ShadowCasterAB') {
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
Write-Host "Preflight OK [NetVramDiag130]. SingleLaunch=True, IncludeOutskirts=$($IncludeOutskirts.IsPresent), Baseline=TI+BPC(SSC=OFF), Warmup=${WarmupSec}s, Capture=${CaptureSec}s, Live=v1.2.3 RC ($rcHash), DiagDLL=$diagHash, CenterPose=$centerPoseState, OutskirtsPose=$outPoseState, LS=OFF." -ForegroundColor Green
if (!$Run) { Write-Host 'Read-only preflight. Live diagnostic requires -Run (in elevated PowerShell).' -ForegroundColor Cyan; return }

if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use elevated PowerShell as the same Windows user.'
}
if (!(Get-Process steam -ErrorAction SilentlyContinue)) { throw 'Start Steam normally first.' }

if (-not ('NetVramDiagWin' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class NetVramDiagWin {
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
    $telProc = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$collector`" -Extended -OutFile `"$hwOut`" -IntervalMs 500 -ProcessName Cities" -WindowStyle Hidden -PassThru
    $launchTime = (Get-Date).AddSeconds(-2)
    $logFile = "$game\Cities_Data\output_log.txt"
    $proc = Start-Process -FilePath "$game\Cities.exe" -WorkingDirectory $game -ArgumentList '-noWorkshop', '-force-d3d11' -PassThru
    $null = $proc.Handle
    Write-Host 'Cities.exe launched. Load CS1Turbo_Bench_Copy (MaximumQuality + CrispNordic, LS OFF).' -ForegroundColor Yellow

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
    foreach ($loc in $locations) {
        Write-Host "`n=== LOCATION: $($loc.Label) ===" -ForegroundColor Cyan
        if (Test-Path -LiteralPath $loc.Pose) {
            Write-Host "Press F8 to snap to locked $($loc.Label) pose ($($loc.Pose)) and run Step 3.2a audit (TI+BPC, SSC=OFF)." -ForegroundColor Yellow
        } else {
            Write-Host "Move camera ONCE to $($loc.Label), then press F8 to save pose and run Step 3.2a audit." -ForegroundColor Yellow
        }
        [console]::Beep(700, 150)
        Wait-F8 $proc
        [console]::Beep(900, 150)
        if (-not (Test-Path -LiteralPath $loc.Pose)) {
            $null = Send-Trigger ("SAVE_CAMERA " + $loc.Pose) -WaitDone
        } else {
            $null = Send-Trigger ("SNAP_CAMERA " + $loc.Pose) -WaitDone
        }
        $allRows.Add((Capture-Location $proc $loc.Pose $dir $id "$($loc.Key)_AUDIT"))
    }

    $allRows.ToArray() | Export-Csv -LiteralPath (Join-Path $dir 'results.csv') -NoTypeInformation
    'VALID' | Set-Content -LiteralPath (Join-Path $dir 'validation.txt') -Encoding ASCII
    [console]::Beep(1100, 180); [console]::Beep(700, 220)
    Write-Host "`nALL phases complete [VALID]. Quit Cities.exe WITHOUT saving." -ForegroundColor Green
    $proc.WaitForExit()
    "Cities exit $($proc.ExitCode)" | Set-Content -LiteralPath (Join-Path $dir 'exit.txt') -Encoding ASCII
    $proc = $null
}
finally {
    if ($telProc -and !$telProc.HasExited) {
        try { Stop-Process -Id $telProc.Id -Force -ErrorAction SilentlyContinue } catch {}
    }
    if ($proc -and !$proc.HasExited) {
        Write-Warning "Cities.exe is still running! Close it WITHOUT saving, then run: .\scripts\DiagNetVram130.ps1 -Recover"
    } else {
        Restore-State
        Check-Saves
        Write-Host "Save hashes OK. Results: $dir"
    }
}
