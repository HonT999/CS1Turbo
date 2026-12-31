# Short fail-fast smoke test for CS1 Turbo v1.3 Step 2.2 (TreeInstancer).
# Runs short TI_OFF baseline + TI_ON (~10s warmup + ~15s capture each) on locked
# CS1Turbo_DiagCamera.json + F8, MaximumQuality + CrispNordic, LS OFF, optional automated
# day/night screenshots via #if RENDER_DIAG triggers (SET_DAYTIME / CAPTURE_PNG / RESTORE_DAYTIME).
# Hard FAIL-FAST rejects backend=None, patched!=true, enabled!=true, tripped, flush_errors>0,
# 0 near/lod instances or batches, or non-reduced TreeManager submissions vs baseline.
# Always restores live v1.2.3 RC DLL, CS1Turbo_Config.xml, and CS1Turbo_BenchRequest.json in finally.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [switch]$NearOnly,
    [switch]$AllSources,
    [switch]$CaptureScreenshots,
    [string]$PoseName = '',
    [string]$ValidateJson = '',
    [string]$ValidateBaselineJson = '',
    [int]$WarmupSec = 10,
    [int]$ActiveSec = 15
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\TreeInstancerSmoke'
$pending = Join-Path $base 'pending.txt'
$local = Join-Path $env:LOCALAPPDATA 'Colossal Order\Cities_Skylines'
$turboDir = Join-Path $local 'CS1Turbo'
$exportDir = Join-Path $turboDir 'exports'
$cfg = Join-Path $turboDir 'CS1Turbo_Config.xml'
$benchReqFile = Join-Path $turboDir 'CS1Turbo_BenchRequest.json'
$triggerFile = Join-Path $turboDir 'CS1Turbo_RenderDiagTrigger.txt'
$doneFile = Join-Path $turboDir 'CS1Turbo_RenderDiagDone.txt'
function Resolve-CameraPosePath([string]$dir, [string]$name) {
    $trimmed = if ($null -ne $name) { $name.Trim() } else { '' }
    if (-not $trimmed) { return (Join-Path $dir 'CS1Turbo_DiagCamera.json') }
    $safe = ($trimmed -replace '[^A-Za-z0-9_-]', '_').Trim('_')
    if (-not $safe) { return (Join-Path $dir 'CS1Turbo_DiagCamera.json') }
    return (Join-Path $dir "CS1Turbo_DiagCamera_${safe}.json")
}
$poseFile = Resolve-CameraPosePath $turboDir $PoseName
$useCustomPose = (-not [string]::IsNullOrWhiteSpace($PoseName)) -and ($poseFile -ne (Join-Path $turboDir 'CS1Turbo_DiagCamera.json'))
$dll = Join-Path $local 'Addons\Mods\CS1Turbo\CS1Turbo.dll'
$game = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines'
$pm = 'C:\Program Files\AMD\CNext\CNext\PresentMon-x64.exe'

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
function Set-XmlElement([xml]$doc, [System.Xml.XmlElement]$parent, [string]$name, [string]$value) {
    $node = $parent.SelectSingleNode($name)
    if ($null -eq $node) { $node = $doc.CreateElement($name); [void]$parent.AppendChild($node) }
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
function Get-ManagerMetric($diagJson, [string]$mgrName, [string]$field) {
    if ($null -eq $diagJson -or $null -eq $diagJson.draw_call_data_snapshot -or $null -eq $diagJson.draw_call_data_snapshot.managers) { return 0 }
    $m = $diagJson.draw_call_data_snapshot.managers | Where-Object { $_.name -eq $mgrName } | Select-Object -First 1
    if ($null -eq $m -or $null -eq $m.PSObject.Properties[$field]) { return 0 }
    return [int]$m.$field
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
        if ([int]$ti.lod_instances -le 0) { $errs.Add("lod_instances=$($ti.lod_instances) <= 0 (use -NearOnly if testing near-only)") }
        if ([int]$ti.lod_batches -le 0) { $errs.Add("lod_batches=$($ti.lod_batches) <= 0 (use -NearOnly if testing near-only)") }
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
function Format-FallbackBreakdown($ti) {
    if ($null -eq $ti) { return 'fallbacks: <unavailable>' }
    $reg = if ($ti.PSObject.Properties['registered_prefabs']) { [int]$ti.registered_prefabs } else { -1 }
    $nearEl = if ($ti.PSObject.Properties['near_eligible_prefabs']) { [int]$ti.near_eligible_prefabs } else { -1 }
    $lodEl = if ($ti.PSObject.Properties['lod_eligible_prefabs']) { [int]$ti.lod_eligible_prefabs } else { -1 }
    $rej = if ($ti.PSObject.Properties['rejected_prefabs']) { [int]$ti.rejected_prefabs } else { -1 }
    $fbTot = if ($ti.PSObject.Properties['vanilla_fallbacks']) { [long]$ti.vanilla_fallbacks } else { -1 }
    $allSrc = if ($ti.PSObject.Properties['all_sources_enabled']) { [bool]$ti.all_sources_enabled } else { $false }
    $preTm = if ($ti.PSObject.Properties['near_staged_before_tree_mgr']) { [int]$ti.near_staged_before_tree_mgr } else { 0 }
    $inTm = if ($ti.PSObject.Properties['near_staged_in_tree_mgr']) { [int]$ti.near_staged_in_tree_mgr } else { 0 }
    $head = "all_sources=$allSrc sources(pre_tm=$preTm,in_tm=$inTm) prefabs(reg=$reg,near_elig=$nearEl,lod_elig=$lodEl,rej=$rej) fallbacks_in_window=$fbTot"
    if (-not $ti.PSObject.Properties['fallbacks_by_reason'] -or $null -eq $ti.fallbacks_by_reason) {
        return "$head reasons=<missing>"
    }
    $r = $ti.fallbacks_by_reason
    $camMis = if ($r.PSObject.Properties['camera_mismatch']) { [long]$r.camera_mismatch } else { 0L }
    return ("$head reasons(outside_window=$($r.outside_window),camera_mismatch=$camMis,lod_disabled=$($r.lod_disabled),prefab_rejected=$($r.prefab_rejected),not_eligible=$($r.not_eligible),capacity=$($r.capacity),info_mode=$($r.info_mode),null_arg=$($r.null_arg),exception=$($r.exception),flush_replay=$($r.flush_replay))")
}
function Measure-ViewportMeanDiff([string]$pathA, [string]$pathB) {
    if (-not (Test-Path -LiteralPath $pathA) -or -not (Test-Path -LiteralPath $pathB)) { return -1.0 }
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    $bmpA = $null; $bmpB = $null
    try {
        $bmpA = [System.Drawing.Bitmap]::new($pathA)
        $bmpB = [System.Drawing.Bitmap]::new($pathB)
        $w = [Math]::Min($bmpA.Width, $bmpB.Width)
        $h = [Math]::Min($bmpA.Height, $bmpB.Height)
        if ($w -le 0 -or $h -le 0) { return -1.0 }
        $useFull = ($w -lt 480 -or $h -lt 320)
        $sum = 0.0; $cnt = 0L
        $step = if ($useFull) { 1 } else { 4 }
        for ($y = 0; $y -lt $h; $y += $step) {
            if (-not $useFull -and ($y -lt 80 -or $y -gt ($h - 120))) { continue }
            for ($x = 0; $x -lt $w; $x += $step) {
                if (-not $useFull -and $x -lt 360 -and $y -lt 220) { continue }
                $cA = $bmpA.GetPixel($x, $y)
                $cB = $bmpB.GetPixel($x, $y)
                $sum += ([Math]::Abs([int]$cA.R - [int]$cB.R) + [Math]::Abs([int]$cA.G - [int]$cB.G) + [Math]::Abs([int]$cA.B - [int]$cB.B)) / 3.0
                $cnt++
            }
        }
        if ($cnt -le 0) { return -1.0 }
        return [Math]::Round($sum / $cnt, 2)
    } finally {
        if ($null -ne $bmpA) { $bmpA.Dispose() }
        if ($null -ne $bmpB) { $bmpB.Dispose() }
    }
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
function Capture-DayNightScreenshots([string]$outDir, [string]$armKey, [string]$snapCmd) {
    $dayPng = Join-Path $outDir "${armKey}_day.png"
    $nightPng = Join-Path $outDir "${armKey}_night.png"
    foreach ($shot in @(@{ Hour = '13.5'; Path = $dayPng; Label = 'DAY' }, @{ Hour = '23.0'; Path = $nightPng; Label = 'NIGHT' })) {
        if (Test-Path -LiteralPath $shot.Path) { Remove-Item -LiteralPath $shot.Path -Force -ErrorAction SilentlyContinue }
        $null = Send-Trigger ("SET_DAYTIME " + $shot.Hour) -WaitDone
        $null = Send-Trigger $snapCmd -WaitDone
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
function Restore-State {
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No TreeInstancerSmoke recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe first before recovery.' }
    $parts = (Get-Content -LiteralPath $pending -Raw).Trim().Split(' ')
    if ($parts.Count -lt 3) { throw 'Invalid TreeInstancerSmoke recovery journal.' }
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

if ($ValidateJson) {
    $onObj = Get-Content -LiteralPath $ValidateJson -Raw | ConvertFrom-Json
    $offObj = if ($ValidateBaselineJson) { Get-Content -LiteralPath $ValidateBaselineJson -Raw | ConvertFrom-Json } else { $null }
    $vErrs = @(Get-TreeInstancerValidationErrors $onObj $offObj -NearOnlyMode:$NearOnly -AllSourcesMode:$AllSources)
    if ($vErrs.Count -gt 0) {
        Write-Host ("INVALID: " + ($vErrs -join '; ')) -ForegroundColor Red
        exit 2
    }
    Write-Host 'VALID: TreeInstancer smoke checks passed.' -ForegroundColor Green
    return
}

if ($SelfTest) {
    $badOn = [pscustomobject]@{
        tree_instancer = [pscustomobject]@{
            enabled = $true; patched = $false; backend = 'None'; tripped = $false; flush_errors = 0; near_batches = 0; lod_batches = 0; near_instances = 0; lod_instances = 0
        }
        draw_call_data_snapshot = [pscustomobject]@{ managers = @([pscustomobject]@{ name = 'TreeManager'; default = 98; lod = 172; real_submissions = 270 }) }
    }
    $goodOff = [pscustomobject]@{
        draw_call_data_snapshot = [pscustomobject]@{ managers = @([pscustomobject]@{ name = 'TreeManager'; default = 98; lod = 172; real_submissions = 270 }) }
    }
    $goodOn = [pscustomobject]@{
        tree_instancer = [pscustomobject]@{
            enabled = $true; patched = $true; backend = 'Indirect'; tripped = $false; flush_errors = 0; near_batches = 9; lod_batches = 9; near_instances = 98; lod_instances = 2700
        }
        draw_call_data_snapshot = [pscustomobject]@{ managers = @([pscustomobject]@{ name = 'TreeManager'; default = 9; lod = 9; real_submissions = 18 }) }
    }
    $goodNear = [pscustomobject]@{
        tree_instancer = [pscustomobject]@{
            enabled = $true; patched = $true; backend = 'Indirect'; tripped = $false; flush_errors = 0; near_batches = 9; lod_batches = 0; near_instances = 98; lod_instances = 0
        }
        draw_call_data_snapshot = [pscustomobject]@{ managers = @([pscustomobject]@{ name = 'TreeManager'; default = 9; lod = 172; real_submissions = 181 }) }
    }
    if ((Get-TreeInstancerValidationErrors $badOn $goodOff).Count -eq 0) { throw 'SelfTest failed: badOn should be rejected' }
    if ((Get-TreeInstancerValidationErrors $goodOn $goodOff).Count -ne 0) { throw 'SelfTest failed: goodOn should pass' }
    if ((Get-TreeInstancerValidationErrors $goodNear $goodOff -NearOnlyMode).Count -ne 0) { throw 'SelfTest failed: goodNear should pass in -NearOnly' }
    if ((Get-TreeInstancerValidationErrors $goodNear $goodOff).Count -eq 0) { throw 'SelfTest failed: goodNear must fail full Near+LOD validation' }
    [xml]$x = Update-ArmConfigXml '<TurboConfig><Enabled>false</Enabled></TurboConfig>' $true $false
    if ($x.TurboConfig.EnableTreeInstancer -ne 'true' -or $x.TurboConfig.EnableTreeInstancerAllSources -ne 'false' -or $x.TurboConfig.EnableTreeInstancerLod -ne 'false' -or $x.TurboConfig.EnableBuildingPropsCache -ne 'false') {
        throw 'SelfTest failed: XML update incorrect'
    }
    [xml]$xAll = Update-ArmConfigXml '<TurboConfig><Enabled>false</Enabled></TurboConfig>' $true $false $true
    if ($xAll.TurboConfig.EnableTreeInstancer -ne 'true' -or $xAll.TurboConfig.EnableTreeInstancerAllSources -ne 'true' -or $xAll.TurboConfig.EnableTreeInstancerLod -ne 'false') {
        throw 'SelfTest failed: XML -AllSources update incorrect'
    }
    [xml]$xOffAll = Update-ArmConfigXml '<TurboConfig><Enabled>false</Enabled></TurboConfig>' $false $false $true
    if ($xOffAll.TurboConfig.EnableTreeInstancerAllSources -ne 'false') {
        throw 'SelfTest failed: XML OFF arm must force EnableTreeInstancerAllSources=false'
    }
    if ((Get-TreeInstancerValidationErrors $goodNear $goodOff -NearOnlyMode -AllSourcesMode).Count -eq 0) {
        throw 'SelfTest failed: -AllSourcesMode must reject missing/false all_sources_enabled'
    }
    $goodNearAll = [pscustomobject]@{
        tree_instancer = [pscustomobject]@{
            enabled = $true; patched = $true; all_sources_enabled = $true; backend = 'Indirect'; tripped = $false; flush_errors = 0; near_batches = 9; lod_batches = 0; near_instances = 98; lod_instances = 0
        }
        draw_call_data_snapshot = [pscustomobject]@{ managers = @([pscustomobject]@{ name = 'TreeManager'; default = 9; lod = 172; real_submissions = 181 }) }
    }
    if ((Get-TreeInstancerValidationErrors $goodNearAll $goodOff -NearOnlyMode -AllSourcesMode).Count -ne 0) {
        throw 'SelfTest failed: goodNearAll should pass -NearOnlyMode -AllSourcesMode'
    }
    $defPose = Resolve-CameraPosePath 'C:\tmp\cs1' ''
    $forestPose = Resolve-CameraPosePath 'C:\tmp\cs1' 'Forest'
    $sanitizedPose = Resolve-CameraPosePath 'C:\tmp\cs1' 'My Forest/1!'
    if ($defPose -ne 'C:\tmp\cs1\CS1Turbo_DiagCamera.json') { throw "SelfTest failed: default pose path $defPose" }
    if ($forestPose -ne 'C:\tmp\cs1\CS1Turbo_DiagCamera_Forest.json') { throw "SelfTest failed: forest pose path $forestPose" }
    if ($sanitizedPose -ne 'C:\tmp\cs1\CS1Turbo_DiagCamera_My_Forest_1.json') { throw "SelfTest failed: sanitized pose path $sanitizedPose" }
    $fbSample = [pscustomobject]@{
        all_sources_enabled = $true; near_staged_before_tree_mgr = 55; near_staged_in_tree_mgr = 12
        registered_prefabs = 3; near_eligible_prefabs = 3; lod_eligible_prefabs = 0; rejected_prefabs = 1; vanilla_fallbacks = 43
        fallbacks_by_reason = [pscustomobject]@{
            outside_window = 100; camera_mismatch = 1; lod_disabled = 40; prefab_rejected = 2; not_eligible = 0; capacity = 0; info_mode = 0; null_arg = 0; exception = 0; flush_replay = 0
        }
    }
    $fbLine = Format-FallbackBreakdown $fbSample
    if ($fbLine -notmatch 'all_sources=True' -or $fbLine -notmatch 'pre_tm=55' -or $fbLine -notmatch 'in_tm=12' -or $fbLine -notmatch 'camera_mismatch=1' -or $fbLine -notmatch 'outside_window=100' -or $fbLine -notmatch 'lod_disabled=40' -or $fbLine -notmatch 'prefab_rejected=2' -or $fbLine -notmatch 'reg=3') {
        throw "SelfTest failed: Format-FallbackBreakdown output unexpected: $fbLine"
    }
    try {
        Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        $tmpA = Join-Path $env:TEMP ("ti_diffA_" + [guid]::NewGuid().ToString('N') + '.png')
        $tmpB = Join-Path $env:TEMP ("ti_diffB_" + [guid]::NewGuid().ToString('N') + '.png')
        $b1 = [System.Drawing.Bitmap]::new(16, 16)
        $b2 = [System.Drawing.Bitmap]::new(16, 16)
        for ($yy = 0; $yy -lt 16; $yy++) {
            for ($xx = 0; $xx -lt 16; $xx++) {
                $b1.SetPixel($xx, $yy, [System.Drawing.Color]::FromArgb(100, 100, 100))
                $b2.SetPixel($xx, $yy, [System.Drawing.Color]::FromArgb(120, 120, 120))
            }
        }
        $b1.Save($tmpA, [System.Drawing.Imaging.ImageFormat]::Png); $b1.Dispose()
        $b2.Save($tmpB, [System.Drawing.Imaging.ImageFormat]::Png); $b2.Dispose()
        $md = Measure-ViewportMeanDiff $tmpA $tmpB
        Remove-Item -LiteralPath $tmpA, $tmpB -Force -ErrorAction SilentlyContinue
        if ([Math]::Abs($md - 20.0) -gt 0.1) { throw "SelfTest failed: Measure-ViewportMeanDiff expected 20.0, got $md" }
    } catch {
        if ($_.Exception.Message -like 'SelfTest failed:*') { throw }
        Write-Warning "Skipping GDI+ Measure-ViewportMeanDiff self-test: $($_.Exception.Message)"
    }
    Write-Host 'SmokeTreeInstancer130 synthetic self-test: PASS'
    return
}

if ($Recover) { Restore-State; Check-Saves; return }
if (Test-Path -LiteralPath $pending) { throw 'Pending TreeInstancerSmoke recovery exists. Run -Recover first.' }
if (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue) { throw 'Close Cities and Lossless Scaling (including tray) first.' }
foreach ($p in 'Quick120', 'FastFrustumAB', 'ShadowAB', 'BuildingLodAB', 'RenderDiag130', 'BuildingPropsAB', 'TreeInstancerAB') {
    if (Test-Path -LiteralPath (Join-Path $root "benchmarks\backup\$p\pending.txt")) { throw "Pending $p recovery exists." }
}

$mods = @(Get-ChildItem (Join-Path $local 'Addons\Mods') -Filter CS1Turbo.dll -File -Recurse)
if ($mods.Count -ne 1 -or $mods[0].FullName -ne $dll) { throw 'Ambiguous local CS1Turbo.dll installation.' }
Check-File $dll $rcHash
if (-not (Test-Path -LiteralPath $diagDll)) { throw "Missing RENDER_DIAG build: $diagDll. Run scripts\build.ps1 -RenderDiag first." }
Check-File $pm $pmHash
Check-Saves

$diagHash = Digest $diagDll
$poseLabel = if ($useCustomPose) { $PoseName.Trim() } else { 'DenseCenter(default)' }
$poseNote = if (Test-Path -LiteralPath $poseFile) { "FOUND ($poseFile)" } else { "will be saved on first F8 ($poseFile)" }
$modeNote = if ($NearOnly) { 'NearOnly' } else { 'Near+LOD' }
$allSourcesNote = $AllSources.IsPresent
Write-Host "Preflight OK [TreeInstancerSmoke]. Mode=$modeNote, AllSources=$allSourcesNote, PoseName=$poseLabel, Warmup=${WarmupSec}s, Capture=${ActiveSec}s, Live=v1.2.3 RC ($rcHash), DiagDLL=$diagHash, Pose=$poseNote, LS=OFF." -ForegroundColor Green
if (!$Run) { Write-Host 'Read-only preflight. Live smoke test requires -Run (in elevated PowerShell).' -ForegroundColor Cyan; return }

if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use elevated PowerShell as the same Windows user.'
}
if (!(Get-Process steam -ErrorAction SilentlyContinue)) { throw 'Start Steam normally first.' }

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class TiSmokeWin {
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
    while ([TiSmokeWin]::F8()) { Start-Sleep -Milliseconds 100 }
    while ((Get-Date) -lt $limit) {
        if ($proc.HasExited) { throw 'Cities closed early.' }
        if (Get-Process LosslessScaling -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during native smoke test.' }
        if ([TiSmokeWin]::Active($proc.Id) -and [TiSmokeWin]::F8()) { return }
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
Write-Host "Smoke results & backup: $dir" -ForegroundColor Cyan

$proc = $null
$validationFailed = $false
try {
    Copy-Item -LiteralPath $diagDll -Destination $dll -Force
    Check-File $dll $diagHash
    $includeLod = (-not $NearOnly)
    $diagObjs = @{}
    foreach ($arm in @(
        @{ Key = 'SMOKE_OFF'; Enabled = $false; AllSrc = $false; Note = 'TreeInstancer = OFF (baseline)' },
        @{ Key = 'SMOKE_ON';  Enabled = $true;  AllSrc = $AllSources.IsPresent; Note = "TreeInstancer = ON ($modeNote, AllSources=$($AllSources.IsPresent))" }
    )) {
        if (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue) { throw 'Close Cities and Lossless Scaling before next arm.' }
        Set-Content -LiteralPath $cfg -Value (Update-ArmConfigXml $origCfgRaw $arm.Enabled $includeLod $arm.AllSrc) -Encoding UTF8
        if (Test-Path -LiteralPath $benchReqFile) { Remove-Item -LiteralPath $benchReqFile -Force -ErrorAction SilentlyContinue }

        $launchTime = (Get-Date).AddSeconds(-2)
        $logFile = "$game\Cities_Data\output_log.txt"
        Write-Host "`n=== Smoke Arm: $($arm.Key) — $($arm.Note) ===" -ForegroundColor Cyan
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

        $saveCmd = if ($useCustomPose) { "SAVE_CAMERA $poseFile" } else { 'SAVE_CAMERA' }
        $snapCmd = if ($useCustomPose) { "SNAP_CAMERA $poseFile" } else { 'SNAP_CAMERA' }
        [console]::Beep(700, 150)
        if (-not (Test-Path -LiteralPath $poseFile)) {
            if ($useCustomPose) {
                Write-Host "Position camera CLOSE to a forest of standalone map trees (pose '$poseLabel'), then press F8 ONCE. It will be saved to $poseFile and reused automatically in SMOKE_ON." -ForegroundColor Yellow
            } else {
                Write-Host 'Press F8 once loaded to save the Dense Center camera pose and run smoke capture.' -ForegroundColor Yellow
            }
        } else {
            Write-Host "Press F8 once loaded to snap to locked pose '$poseLabel' ($poseFile) and run smoke capture." -ForegroundColor Yellow
        }
        Wait-F8 $proc
        [console]::Beep(900, 150)
        if (-not (Test-Path -LiteralPath $poseFile)) { $null = Send-Trigger $saveCmd -WaitDone } else { $null = Send-Trigger $snapCmd -WaitDone }
        $null = Send-Trigger 'SET_PAUSED 0' -WaitDone

        if ($CaptureScreenshots) {
            Capture-DayNightScreenshots $dir $arm.Key $snapCmd
        }

        for ($i = 0; $i -lt $WarmupSec; $i++) {
            if ($proc.HasExited) { throw "Cities exited during $($arm.Key) warmup." }
            if (![TiSmokeWin]::Active($proc.Id)) { throw "Focus lost during $($arm.Key) warmup." }
            Start-Sleep 1
        }
        $csvPm = Join-Path $dir "$($arm.Key).csv"
        $null = Send-Trigger ("START " + $arm.Key)
        [console]::Beep(1100, 120)
        $cap = Start-Process -FilePath $pm -ArgumentList ("--session_name Smoke$id$($arm.Key) --process_name Cities.exe --v1_metrics --no_console_stats --timed $ActiveSec --terminate_after_timed --output_file " + [char]34 + $csvPm + [char]34) -WindowStyle Hidden -PassThru
        $null = $cap.Handle; $lost = $false; $cd = (Get-Date).AddSeconds($ActiveSec + 30)
        while (!$cap.WaitForExit(250)) {
            if (![TiSmokeWin]::Active($proc.Id)) { $lost = $true }
            if ((Get-Date) -gt $cd) { throw "PresentMon timeout ($($arm.Key))." }
        }
        $cap.WaitForExit()
        $null = Send-Trigger ("STOP " + $arm.Key) -WaitDone -TimeoutSec 20
        if ($lost) { throw "Focus lost during $($arm.Key) capture." }

        $diagJsonPath = Join-Path $exportDir "renderdiag_$($arm.Key).json"
        Copy-Item -LiteralPath $diagJsonPath -Destination (Join-Path $dir "renderdiag_$($arm.Key).json") -Force
        $diagObjs[$arm.Key] = Get-Content -LiteralPath $diagJsonPath -Raw | ConvertFrom-Json

        if ($arm.Key -eq 'SMOKE_ON') {
            $ti = $diagObjs['SMOKE_ON'].tree_instancer
            $fbSummary = Format-FallbackBreakdown $ti
            Write-Host $fbSummary -ForegroundColor Cyan
            $valLines = New-Object 'System.Collections.Generic.List[string]'
            $vErrs = @(Get-TreeInstancerValidationErrors $diagObjs['SMOKE_ON'] $diagObjs['SMOKE_OFF'] -NearOnlyMode:$NearOnly -AllSourcesMode:$AllSources)
            if ($vErrs.Count -gt 0) {
                $validationFailed = $true
                $valLines.Add("INVALID: " + ($vErrs -join '; '))
                Write-Host ("FAIL-FAST INVALID: " + ($vErrs -join '; ')) -ForegroundColor Red
            } else {
                $valLines.Add('VALID')
                Write-Host "SMOKE VALID: backend=$($ti.backend) near=$($ti.near_instances)($($ti.near_batches)) lod=$($ti.lod_instances)($($ti.lod_batches)) fallbacks=$($ti.vanilla_fallbacks)" -ForegroundColor Green
            }
            $valLines.Add($fbSummary)
            if ($CaptureScreenshots) {
                try {
                    $dDay = Measure-ViewportMeanDiff (Join-Path $dir 'SMOKE_OFF_day.png') (Join-Path $dir 'SMOKE_ON_day.png')
                    $dNight = Measure-ViewportMeanDiff (Join-Path $dir 'SMOKE_OFF_night.png') (Join-Path $dir 'SMOKE_ON_night.png')
                    if ($dDay -ge 0 -or $dNight -ge 0) {
                        $vdLine = "VisualDiff(day=$dDay, night=$dNight)"
                        $valLines.Add($vdLine)
                        if ($dDay -gt 12.0) {
                            Write-Host "WARNING: High daytime viewport diff — check screenshots for missing/invisible trees! $vdLine" -ForegroundColor Yellow
                        } else {
                            Write-Host $vdLine -ForegroundColor Cyan
                        }
                    }
                } catch {
                    Write-Warning "Could not compute viewport visual diff: $($_.Exception.Message)"
                }
            }
            $valLines.ToArray() | Set-Content -LiteralPath (Join-Path $dir 'validation.txt') -Encoding ASCII
        }

        [console]::Beep(1100, 180); [console]::Beep(700, 220)
        Write-Host "Arm $($arm.Key) complete. Quit Cities.exe WITHOUT saving." -ForegroundColor Yellow
        $proc.WaitForExit()
        "$($arm.Key) exit $($proc.ExitCode)" | Add-Content -LiteralPath (Join-Path $dir 'exit.txt')
        $proc = $null
    }
    if ($validationFailed) { throw "TreeInstancer smoke FAIL-FAST validation failed. See $(Join-Path $dir 'validation.txt')." }
}
finally {
    if ($proc -and !$proc.HasExited) {
        Write-Warning "Cities.exe is still running! Close it WITHOUT saving, then run: .\scripts\SmokeTreeInstancer130.ps1 -Recover"
    } else {
        Restore-State
        Check-Saves
        Write-Host "Save hashes OK. Smoke results: $dir"
    }
}
