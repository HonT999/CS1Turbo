# Short fail-fast live smoke test for CS1 Turbo v1.3 Step 3.3 (VehicleLodInstancer).
# Single Cities.exe launch on locked Dense Center pose (CS1Turbo_DiagCamera.json):
#   Baseline: TI=2 ALLSRC=1 BPC=1 NLC=1 NNO=1 SSC=0
#   SMOKE_OFF (VLI=0) -> SMOKE_ON (VLI=1)
#   Optional frozen-tick paused Day (13.5h) & Night (23.0h) screenshots + VisualDiff.
# Also prints NetLaneCache NlcMismatchesDelta & cached_entries to live-verify 0e61aa4 fix!
# Hard FAIL-FAST rejects backend!=Indirect, patched!=true, enabled!=true, tripped, flush_errors>0,
# 0 lod_instances/lod_batches, or non-reduced VehicleManager.real_submissions vs SMOKE_OFF.
# Always restores live v1.2.3 RC DLL, CS1Turbo_Config.xml, and BenchRequest in finally.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [switch]$CaptureScreenshots,
    [string]$ValidateJson = '',
    [string]$ValidateBaselineJson = '',
    [int]$WarmupSec = 10,
    [int]$CaptureSec = 15
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\VehicleLodSmoke'
$pending = Join-Path $base 'pending.txt'
$local = Join-Path $env:LOCALAPPDATA 'Colossal Order\Cities_Skylines'
$turboDir = Join-Path $local 'CS1Turbo'
$exportDir = Join-Path $turboDir 'exports'
$cfg = Join-Path $turboDir 'CS1Turbo_Config.xml'
$benchReqFile = Join-Path $turboDir 'CS1Turbo_BenchRequest.json'
$triggerFile = Join-Path $turboDir 'CS1Turbo_RenderDiagTrigger.txt'
$doneFile = Join-Path $turboDir 'CS1Turbo_RenderDiagDone.txt'
$poseCenter = Join-Path $turboDir 'CS1Turbo_DiagCamera.json'
$dll = Join-Path $local 'Addons\Mods\CS1Turbo\CS1Turbo.dll'
$game = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines'

$rcHash = '693C373D74723C83581291A95BA53D5A40D2F63A5FE409F2122468DD1C698EEE'
$diagDll = Join-Path $root 'build\v13-diag\RENDER_DIAG\CS1Turbo.dll'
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
function Get-ManagerMetric($diagJson, [string]$mgrName, [string]$field) {
    if ($null -eq $diagJson -or $null -eq $diagJson.draw_call_data_snapshot -or $null -eq $diagJson.draw_call_data_snapshot.managers) { return 0 }
    $m = $diagJson.draw_call_data_snapshot.managers | Where-Object { $_.name -eq $mgrName } | Select-Object -First 1
    if ($null -eq $m -or $null -eq $m.PSObject.Properties[$field]) { return 0 }
    return [int]$m.$field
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
function Measure-ImageMad([string]$pathA, [string]$pathB) {
    Add-Type -AssemblyName System.Drawing
    if (-not ('VliSmokeImageDiff' -as [type])) {
        Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class VliSmokeImageDiff {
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
        return [VliSmokeImageDiff]::Measure($a, $b)
    } finally {
        $a.Dispose()
        if ($null -ne $b) { $b.Dispose() }
    }
}
function Capture-ScreenshotPng([string]$outPath, [string]$label) {
    if (Test-Path -LiteralPath $outPath) { Remove-Item -LiteralPath $outPath -Force -ErrorAction SilentlyContinue }
    $null = Send-Trigger ("CAPTURE_PNG " + $outPath) -WaitDone
    $dl = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $dl) {
        if ((Test-Path -LiteralPath $outPath) -and (Get-Item -LiteralPath $outPath).Length -gt 0) { break }
        Start-Sleep -Milliseconds 200
    }
    if (-not (Test-Path -LiteralPath $outPath) -or (Get-Item -LiteralPath $outPath).Length -le 0) {
        throw "Screenshot $label was not written within timeout: $outPath"
    }
    Write-Host "Captured $label screenshot: $outPath" -ForegroundColor Green
}
function Restore-State {
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No VehicleLodSmoke recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe first before recovery.' }
    $parts = (Get-Content -LiteralPath $pending -Raw).Trim().Split(' ')
    if ($parts.Count -lt 3) { throw 'Invalid VehicleLodSmoke recovery journal.' }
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

if ($ValidateJson) {
    $onJ = Get-Content -LiteralPath $ValidateJson -Raw | ConvertFrom-Json
    $offJ = if ($ValidateBaselineJson) { Get-Content -LiteralPath $ValidateBaselineJson -Raw | ConvertFrom-Json } else { $null }
    $errs = @(Get-VehicleLodValidationErrors $onJ $offJ)
    if ($errs.Count -gt 0) {
        Write-Host ("FAIL-FAST INVALID: " + ($errs -join '; ')) -ForegroundColor Red
        exit 2
    }
    Write-Host 'SMOKE VALID' -ForegroundColor Green
    exit 0
}

if ($SelfTest) {
    Write-Host '=== SmokeVehicleLodInstancer130 SelfTest ==='
    $sampleXml = '<TurboConfig><Enabled>false</Enabled><SafeMode>true</SafeMode><Profile>Balanced</Profile></TurboConfig>'
    $built = Build-StartupConfigXml $sampleXml
    [xml]$bd = $built
    if ($bd.TurboConfig.EnableVehicleLodInstancer -ne 'true' -or $bd.TurboConfig.EnableTreeInstancer -ne 'true' -or $bd.TurboConfig.EnableNetLaneCache -ne 'true' -or $bd.TurboConfig.EnableSelectiveShadowCaster -ne 'false') {
        throw 'Build-StartupConfigXml mismatch'
    }
    if ((Format-SetOptTrigger 0) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=0') { throw 'Trigger VLI=0 mismatch' }
    if ((Format-SetOptTrigger 1) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1') { throw 'Trigger VLI=1 mismatch' }
    $badOn = '{"vehicle_lod_instancer":{"backend":"None","patched":false,"enabled":false,"tripped":false,"flush_errors":0,"lod_instances":0,"lod_batches":0},"draw_call_data_snapshot":{"managers":[{"name":"VehicleManager","real_submissions":100}]}}' | ConvertFrom-Json
    $offObj = '{"draw_call_data_snapshot":{"managers":[{"name":"VehicleManager","real_submissions":100}]}}' | ConvertFrom-Json
    if (@(Get-VehicleLodValidationErrors $badOn $offObj).Count -lt 5) { throw 'Fail-fast validator did not reject bad smoke JSON' }
    $goodOn = '{"vehicle_lod_instancer":{"backend":"Indirect","patched":true,"enabled":true,"tripped":false,"flush_errors":0,"lod_instances":950,"lod_batches":31},"draw_call_data_snapshot":{"managers":[{"name":"VehicleManager","real_submissions":58}]}}' | ConvertFrom-Json
    if (@(Get-VehicleLodValidationErrors $goodOn $offObj).Count -ne 0) { throw 'Fail-fast validator rejected valid smoke JSON' }
    Write-Output 'SmokeVehicleLodInstancer130 SelfTest: PASS'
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
if (!(Test-Path -LiteralPath $diagDll)) { throw "Missing RENDER_DIAG DLL: $diagDll. Build with: .\scripts\build.ps1 -RenderDiag -Isolated" }
Check-Saves
$poseFound = Test-Path -LiteralPath $poseCenter
$lsRunning = [bool](Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue)
Write-Host ("Preflight OK [VehicleLodSmoke]. SingleLaunch=True, Screenshots={0}, Warmup={1}s, Capture={2}s, Live=v1.2.3 RC ({3}), DiagDLL={4}, Pose={5}, LS={6}." -f
    $CaptureScreenshots, $WarmupSec, $CaptureSec, $rcHash, (Digest $diagDll), $(if ($poseFound) { 'FOUND' } else { 'MISSING' }), $(if ($lsRunning) { 'RUNNING' } else { 'OFF' })) -ForegroundColor Green

if (-not $Run) {
    Write-Host 'Dry preflight complete. To run live smoke test:'
    Write-Host '  .\scripts\SmokeVehicleLodInstancer130.ps1 -Run -CaptureScreenshots'
    return
}

if (Get-Process -Name 'Cities', 'LosslessScaling*' -ErrorAction SilentlyContinue) {
    throw 'Close Cities and Lossless Scaling (including tray) first.'
}
if (-not $poseFound) { throw "Missing saved Dense Center pose: $poseCenter" }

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
    Write-Host "Press F8 once loaded to snap to Dense Center ($poseCenter) and run SMOKE_OFF (VLI=0) -> SMOKE_ON (VLI=1)." -ForegroundColor Yellow

    Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class VliSmokeKey { [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int k); }' -ErrorAction SilentlyContinue
    while (-not $proc.HasExited) {
        if (([VliSmokeKey]::GetAsyncKeyState(0x77) -band 0x8000) -ne 0) { break }
        Start-Sleep -Milliseconds 120
    }
    if ($proc.HasExited) { throw 'Cities.exe exited before F8 trigger.' }

    $null = Send-Trigger ("SNAP_CAMERA_PATH " + $poseCenter) -WaitDone

    if ($CaptureScreenshots) {
        $null = Send-Trigger 'PAUSE' -WaitDone
        $null = Send-Trigger 'SET_DAYTIME 13.5' -WaitDone
        $null = Send-Trigger (Format-SetOptTrigger 0) -WaitDone
        Start-Sleep -Seconds 2
        Capture-ScreenshotPng (Join-Path $out 'SMOKE_OFF_day.png') 'SMOKE_OFF DAY'
        $null = Send-Trigger (Format-SetOptTrigger 1) -WaitDone
        Start-Sleep -Seconds 2
        Capture-ScreenshotPng (Join-Path $out 'SMOKE_ON_day.png') 'SMOKE_ON DAY'

        $null = Send-Trigger 'SET_DAYTIME 23.0' -WaitDone
        $null = Send-Trigger (Format-SetOptTrigger 0) -WaitDone
        Start-Sleep -Seconds 2
        Capture-ScreenshotPng (Join-Path $out 'SMOKE_OFF_night.png') 'SMOKE_OFF NIGHT'
        $null = Send-Trigger (Format-SetOptTrigger 1) -WaitDone
        Start-Sleep -Seconds 2
        Capture-ScreenshotPng (Join-Path $out 'SMOKE_ON_night.png') 'SMOKE_ON NIGHT'

        $null = Send-Trigger 'RESTORE_DAYTIME' -WaitDone
        $madDay = Measure-ImageMad (Join-Path $out 'SMOKE_OFF_day.png') (Join-Path $out 'SMOKE_ON_day.png')
        $madNight = Measure-ImageMad (Join-Path $out 'SMOKE_OFF_night.png') (Join-Path $out 'SMOKE_ON_night.png')
        Write-Host ("VisualDiff(day={0:F4}, night={1:F4})" -f $madDay, $madNight) -ForegroundColor Cyan
        ("VisualDiff(day={0:F4}, night={1:F4})" -f $madDay, $madNight) | Set-Content -LiteralPath (Join-Path $out 'visual_diff.txt') -Encoding ASCII
    }

    $armJsons = @{}
    foreach ($arm in @(
        @{ Key = 'SMOKE_OFF'; Vli = 0 },
        @{ Key = 'SMOKE_ON';  Vli = 1 }
    )) {
        $optStatus = Send-Trigger (Format-SetOptTrigger $arm.Vli) -WaitDone
        Write-Host "$($arm.Key) [$optStatus] - warmup ${WarmupSec}s, capture ${CaptureSec}s (1x)" -ForegroundColor Cyan
        $null = Send-Trigger ("SNAP_CAMERA_PATH " + $poseCenter) -WaitDone
        $null = Send-Trigger 'SPEED1' -WaitDone
        Start-Sleep -Seconds $WarmupSec
        $null = Send-Trigger ("START " + $arm.Key) -WaitDone
        Start-Sleep -Seconds $CaptureSec
        $stopRes = Send-Trigger 'STOP_EXPORT' -WaitDone
        $srcJson = Join-Path $exportDir "renderdiag_$($arm.Key).json"
        if (-not (Test-Path -LiteralPath $srcJson)) { throw "Missing JSON export: $srcJson ($stopRes)" }
        $dstJson = Join-Path $out "renderdiag_$($arm.Key).json"
        Copy-Item -LiteralPath $srcJson -Destination $dstJson -Force
        $armJsons[$arm.Key] = Get-Content -LiteralPath $dstJson -Raw | ConvertFrom-Json
    }

    $offJ = $armJsons['SMOKE_OFF']
    $onJ = $armJsons['SMOKE_ON']
    $vli = $onJ.vehicle_lod_instancer
    $nlc = $offJ.net_lane_cache
    $offVehReal = Get-ManagerMetric $offJ 'VehicleManager' 'real_submissions'
    $onVehReal = Get-ManagerMetric $onJ 'VehicleManager' 'real_submissions'

    Write-Host ("NetLaneCache 0e61aa4 check (SMOKE_OFF): mismatches_delta={0}, cached_lanes={1}, cached_entries={2}" -f
        $nlc.fingerprint_mismatches_delta, $nlc.cached_lanes, $nlc.cached_entries) -ForegroundColor Cyan
    Write-Host ("VehicleLodInstancer: backend={0} lod_instances={1} lod_batches={2} intercepted={3} overflows_eliminated={4} veh_real_sub {5}->{6} fallbacks={7} reg={8} rej={9}" -f
        $vli.backend, $vli.lod_instances, $vli.lod_batches, $vli.intercepted_calls, $vli.overflows_eliminated,
        $offVehReal, $onVehReal, $vli.vanilla_fallbacks, $vli.registered_prefabs, $vli.rejected_prefabs) -ForegroundColor Cyan
    if ($vli.PSObject.Properties['fallbacks_by_reason']) {
        $r = $vli.fallbacks_by_reason
        Write-Host ("Fallbacks: outside={0} null={1} cam_mis={2} info={3} four_col={4} rej={5} cap={6} exc={7} replay={8}" -f
            $r.outside_window, $r.null_arg, $r.camera_mismatch, $r.info_mode, $r.four_color_lod,
            $r.prefab_rejected, $r.capacity, $r.exception, $r.flush_replay)
    }

    $errs = @(Get-VehicleLodValidationErrors $onJ $offJ)
    if ($errs.Count -gt 0) {
        $validationFailed = $true
        $msg = "FAIL-FAST INVALID: " + ($errs -join '; ')
        $msg | Set-Content -LiteralPath (Join-Path $out 'validation.txt') -Encoding ASCII
        Write-Host $msg -ForegroundColor Red
    } else {
        ("SMOKE VALID: backend={0} lod={1}({2}) veh_real_sub {3}->{4} overflows_eliminated={5}" -f
            $vli.backend, $vli.lod_instances, $vli.lod_batches, $offVehReal, $onVehReal, $vli.overflows_eliminated) |
            Tee-Object -FilePath (Join-Path $out 'validation.txt') | Write-Host -ForegroundColor Green
    }

    Write-Host 'Smoke complete. Quit Cities.exe WITHOUT saving.' -ForegroundColor Yellow
} finally {
    if ($null -ne $proc -and -not $proc.HasExited) {
        Write-Host 'Waiting for Cities.exe to exit cleanly...' -ForegroundColor Yellow
        $proc.WaitForExit()
    }
    Restore-State
    Check-Saves
    Write-Host "Save hashes OK. Smoke results: $out" -ForegroundColor Green
}
if ($validationFailed) {
    throw "VehicleLodInstancer smoke FAIL-FAST validation failed. See $out\validation.txt"
}
