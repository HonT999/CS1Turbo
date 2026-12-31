# Short fail-fast live smoke test for CS1 Turbo v1.3 Step 3.4 (BuildingLodInstancer).
# Single Cities.exe launch on locked Dense Center pose (CS1Turbo_DiagCamera.json):
#   Baseline: TI=2 ALLSRC=1 BPC=1 NLC=1 NNO=1 SSC=0 VLI=1
#   SMOKE_OFF (BLI=0) -> SMOKE_ON (BLI=1)
#   Optional frozen-tick paused Day (13.5h) & Night (23.0h) screenshots + VisualDiff.
# Extracts BuildingLodInstancer ATLAS DIAG lines from CS1Turbo.log.
# Hard FAIL-FAST rejects backend!=Indirect, patched!=true, enabled!=true, tripped, flush_errors>0,
# 0 lod_instances/lod_batches, 0 overflows_eliminated, or non-reduced BuildingManager.real_submissions.
# Always restores live v1.2.3 RC DLL, CS1Turbo_Config.xml, and BenchRequest when Cities.exe exits.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [switch]$PreflightOnly,
    [switch]$CaptureScreenshots,
    [string]$ValidateJson = '',
    [string]$ValidateBaselineJson = '',
    [ValidateRange(0, 3600)][int]$WarmupSec = 10,
    [ValidateRange(3, 3600)][int]$CaptureSec = 15
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\BuildingLodSmoke'
$pending = Join-Path $base 'pending.txt'
$local = Join-Path $env:LOCALAPPDATA 'Colossal Order\Cities_Skylines'
$turboDir = Join-Path $local 'CS1Turbo'
$turboLog = Join-Path $turboDir 'CS1Turbo.log'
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
    Set-XmlElement $doc $rootNode 'EnableBuildingLodInstancer' 'true'
    return $doc.OuterXml
}
function Format-SetOptTrigger([int]$bli) {
    return "SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1 BLI=$bli"
}
function Get-ManagerMetric($diagJson, [string]$mgrName, [string]$field) {
    if ($null -eq $diagJson -or $null -eq $diagJson.draw_call_data_snapshot -or $null -eq $diagJson.draw_call_data_snapshot.managers) { return 0 }
    $m = $diagJson.draw_call_data_snapshot.managers | Where-Object { $_.name -eq $mgrName } | Select-Object -First 1
    if ($null -eq $m -or $null -eq $m.PSObject.Properties[$field]) { return 0 }
    return [int]$m.$field
}
function Get-BuildingLodValidationErrors($onJson, $offJson) {
    $errs = New-Object 'System.Collections.Generic.List[string]'
    if ($null -eq $onJson -or -not $onJson.PSObject.Properties['building_lod_instancer'] -or $null -eq $onJson.building_lod_instancer) {
        $errs.Add('missing building_lod_instancer object in BLI_ON JSON')
        return $errs.ToArray()
    }
    $b = $onJson.building_lod_instancer
    $backend = if ($b.PSObject.Properties['backend']) { "$($b.backend)".Trim() } else { '' }
    if ($backend -ne 'Indirect') { $errs.Add("backend is '$backend' (expected Indirect)") }
    if (-not ($b.PSObject.Properties['patched'] -and [bool]$b.patched)) { $errs.Add('patched != true') }
    if (-not [bool]$b.enabled) { $errs.Add('enabled != true') }
    if ([bool]$b.tripped) { $errs.Add('tripped == true') }
    if ($b.PSObject.Properties['flush_errors'] -and [long]$b.flush_errors -gt 0) { $errs.Add("flush_errors=$($b.flush_errors) > 0") }
    if ([int]$b.lod_instances -le 0) { $errs.Add("lod_instances=$($b.lod_instances) <= 0") }
    if ([int]$b.lod_batches -le 0) { $errs.Add("lod_batches=$($b.lod_batches) <= 0") }
    if ($b.PSObject.Properties['overflows_eliminated'] -and [long]$b.overflows_eliminated -le 0) {
        $errs.Add("overflows_eliminated=$($b.overflows_eliminated) <= 0")
    }
    if ($null -ne $offJson) {
        $offReal = Get-ManagerMetric $offJson 'BuildingManager' 'real_submissions'
        $onReal = Get-ManagerMetric $onJson 'BuildingManager' 'real_submissions'
        if ($onReal -ge $offReal) {
            $errs.Add("BuildingManager real_submissions did not drop vs baseline ($offReal->$onReal)")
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
function Set-Arm([int]$bli) {
    $reply = Send-Trigger (Format-SetOptTrigger $bli) -WaitDone
    if ($reply -notmatch '(^| )BPC=1( |$)' -or
        $reply -notmatch '(^| )TI=2( |$)' -or
        $reply -notmatch '(^| )ALLSRC=1( |$)' -or
        $reply -notmatch '(^| )SSC=0( |$)' -or
        $reply -notmatch '(^| )NLC=1( |$)' -or
        $reply -notmatch '(^| )NNO=1( |$)' -or
        $reply -notmatch '(^| )VLI=1( |$)' -or
        $reply -notmatch "(^| )BLI=$bli( |$)" -or
        ($bli -eq 1 -and ($reply -notmatch '(^| )BLI_PATCHED=1( |$)' -or $reply -notmatch '(^| )BLI_BACKEND=Indirect( |$)'))) {
        throw "SET_OPT did not activate requested BuildingLod state: $reply"
    }
    return $reply
}
function Assert-CaptureContext($cities, [string]$label) {
    if ($cities.HasExited) { throw "Cities exited during $label." }
    if (![BliSmokeWin]::Active([uint32]$cities.Id)) { throw "Cities lost foreground focus during $label." }
    if (Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during smoke test.' }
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
        if (Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during smoke test.' }
        $down = [BliSmokeWin]::F8()
        if (!$down) { $released = $true }
        if ($released -and $down -and [BliSmokeWin]::Active([uint32]$cities.Id)) { return }
        Start-Sleep -Milliseconds 80
    }
    throw 'F8 timeout.'
}
function Measure-ImageMad([string]$pathA, [string]$pathB) {
    Add-Type -AssemblyName System.Drawing
    if (-not ('BliSmokeImageDiff' -as [type])) {
        Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class BliSmokeImageDiff {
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
        return [BliSmokeImageDiff]::Measure($a, $b)
    } finally {
        $a.Dispose()
        if ($null -ne $b) { $b.Dispose() }
    }
}
function Capture-ScreenshotPng([string]$outPath, [string]$label) {
    if (Test-Path -LiteralPath $outPath) { Remove-Item -LiteralPath $outPath -Force -ErrorAction SilentlyContinue }
    $null = Send-Trigger ("CAPTURE_PNG " + $outPath) -WaitDone
    $deadline = (Get-Date).AddSeconds(15)
    $ready = $false
    while ((Get-Date) -lt $deadline) {
        if ((Test-Path -LiteralPath $outPath) -and (Get-Item -LiteralPath $outPath).Length -gt 0) {
            try {
                $fs = [IO.File]::Open($outPath, 'Open', 'Read', 'None')
                $fs.Close(); $fs.Dispose()
                $ready = $true; break
            } catch { }
        }
        Start-Sleep -Milliseconds 200
    }
    if (-not $ready) { throw "Screenshot $label was not written/closed cleanly: $outPath" }
    Write-Host "Captured $label screenshot: $outPath" -ForegroundColor Green
}
function Capture-VisualPair($cities, [string]$resultDir, [string]$pose) {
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
            foreach ($pair in @(@{ Stem = 'SMOKE_OFF'; Bli = 0 }, @{ Stem = 'SMOKE_ON'; Bli = 1 })) {
                Assert-CaptureContext $cities "$($pair.Stem) $($shot.Name) screenshot"
                $null = Set-Arm $pair.Bli
                Start-Sleep -Milliseconds 800
                Assert-FrozenFrame $frame
                $path = Join-Path $resultDir "$($pair.Stem)_$($shot.Name).png"
                Capture-ScreenshotPng $path "$($pair.Stem) $($shot.Name.ToUpperInvariant())"
                Assert-CaptureContext $cities "$($pair.Stem) $($shot.Name) screenshot"
                Assert-FrozenFrame $frame
            }
        }
    } finally {
        $null = Send-Trigger 'RESTORE_DAYTIME' -WaitDone
    }
    Assert-FrozenFrame $frame
    Set-Content -LiteralPath (Join-Path $resultDir 'visual_tick.txt') -Value "Paused simulation frame: $frame" -Encoding ASCII
    $madDay = Measure-ImageMad (Join-Path $resultDir 'SMOKE_OFF_day.png') (Join-Path $resultDir 'SMOKE_ON_day.png')
    $madNight = Measure-ImageMad (Join-Path $resultDir 'SMOKE_OFF_night.png') (Join-Path $resultDir 'SMOKE_ON_night.png')
    $inv = [cultureinfo]::InvariantCulture
    $msg = "VisualDiff(day=$($madDay.ToString('F4', $inv)), night=$($madNight.ToString('F4', $inv)))"
    Write-Host $msg -ForegroundColor Cyan
    Set-Content -LiteralPath (Join-Path $resultDir 'visual_diff.txt') -Value $msg -Encoding ASCII
}
function Extract-AtlasDiagLines([string]$logPath, [long]$startOffset, [string]$outPath) {
    $lines = New-Object 'System.Collections.Generic.List[string]'
    if (Test-Path -LiteralPath $logPath) {
        $fs = $null
        try {
            $fs = [IO.File]::Open($logPath, 'Open', 'Read', 'ReadWrite')
            $offset = if ($fs.Length -ge $startOffset) { $startOffset } else { 0L }
            $null = $fs.Seek($offset, [IO.SeekOrigin]::Begin)
            $sr = New-Object IO.StreamReader($fs)
            try {
                while ($null -ne ($line = $sr.ReadLine())) {
                    if ($line -match 'BuildingLodInstancer ATLAS DIAG') { $lines.Add($line) }
                }
            } finally {
                $sr.Dispose()
            }
        } finally {
            if ($null -ne $fs) { $fs.Dispose() }
        }
    }
    if ($lines.Count -gt 0) {
        $lines.ToArray() | Set-Content -LiteralPath $outPath -Encoding UTF8
        Write-Host ("BuildingLodInstancer ATLAS DIAG lines ({0}):" -f $lines.Count) -ForegroundColor Cyan
        foreach ($l in $lines) { Write-Host "  $l" -ForegroundColor Gray }
    } else {
        'NO BuildingLodInstancer ATLAS DIAG lines recorded in this session.' | Set-Content -LiteralPath $outPath -Encoding UTF8
        Write-Host 'No BuildingLodInstancer ATLAS DIAG lines found in CS1Turbo.log for this session.' -ForegroundColor Yellow
    }
}
function Restore-State {
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No BuildingLodSmoke recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe without saving before recovery.' }
    $journal = (Get-Content -LiteralPath $pending -Raw).Trim()
    if ($journal -notmatch '^(?<id>[a-f0-9]{12}) (?<dll>[A-F0-9]{64}) (?<cfg>[A-F0-9]{64}) (?<req>NONE|[A-F0-9]{64})$' -or
        $Matches.dll -ne $rcHash) { throw 'Invalid BuildingLodSmoke recovery journal.' }
    $backupFolder = Join-Path $base $Matches.id
    $expectedCfg = $Matches.cfg; $expectedReq = $Matches.req

    $bakDll = Join-Path $backupFolder 'CS1Turbo.dll'
    $bakCfg = Join-Path $backupFolder 'CS1Turbo_Config.xml'
    Check-File $bakDll $rcHash
    Check-File $bakCfg $expectedCfg
    Copy-Item -LiteralPath $bakDll -Destination $dll -Force
    Check-File $dll $rcHash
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
    Write-Host 'v1.2.3 RC DLL, original CS1Turbo_Config.xml, and BenchRequest restored and verified.' -ForegroundColor Green
}

if ($ValidateJson) {
    $onJ = Get-Content -LiteralPath $ValidateJson -Raw | ConvertFrom-Json
    $offJ = if ($ValidateBaselineJson) { Get-Content -LiteralPath $ValidateBaselineJson -Raw | ConvertFrom-Json } else { $null }
    $errs = @(Get-BuildingLodValidationErrors $onJ $offJ)
    if ($errs.Count -gt 0) {
        Write-Host ("FAIL-FAST INVALID: " + ($errs -join '; ')) -ForegroundColor Red
        exit 2
    }
    Write-Host 'SMOKE VALID' -ForegroundColor Green
    exit 0
}

if ($SelfTest) {
    Write-Host '=== SmokeBuildingLodInstancer130 SelfTest ==='
    $sampleXml = '<TurboConfig><Enabled>false</Enabled><SafeMode>true</SafeMode><Profile>Balanced</Profile><EnableSelectiveShadowCaster>true</EnableSelectiveShadowCaster></TurboConfig>'
    $built = Build-StartupConfigXml $sampleXml
    [xml]$bd = $built
    $tc = $bd.TurboConfig
    if ($tc.Enabled -ne 'true' -or $tc.SafeMode -ne 'false' -or $tc.Profile -ne 'MaximumQuality' -or
        $tc.VisualPreset -ne 'CrispNordic' -or $tc.EnableBuildingPropsCache -ne 'true' -or
        $tc.EnableTreeInstancer -ne 'true' -or $tc.EnableTreeInstancerLod -ne 'true' -or
        $tc.EnableTreeInstancerAllSources -ne 'true' -or $tc.EnableSelectiveShadowCaster -ne 'false' -or
        $tc.EnableNetLaneCache -ne 'true' -or $tc.EnableNetNameOverlayCull -ne 'true' -or
        $tc.EnableVehicleLodInstancer -ne 'true' -or $tc.EnableBuildingLodInstancer -ne 'true') {
        throw 'Build-StartupConfigXml mismatch'
    }
    if ((Format-SetOptTrigger 0) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1 BLI=0') { throw 'Trigger BLI=0 mismatch' }
    if ((Format-SetOptTrigger 1) -ne 'SET_OPT BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1 BLI=1') { throw 'Trigger BLI=1 mismatch' }
    $badOn = '{"building_lod_instancer":{"backend":"None","patched":false,"enabled":false,"tripped":false,"flush_errors":0,"lod_instances":0,"lod_batches":0,"overflows_eliminated":0},"draw_call_data_snapshot":{"managers":[{"name":"BuildingManager","real_submissions":200}]}}' | ConvertFrom-Json
    $offObj = '{"draw_call_data_snapshot":{"managers":[{"name":"BuildingManager","real_submissions":200}]}}' | ConvertFrom-Json
    if (@(Get-BuildingLodValidationErrors $badOn $offObj).Count -lt 6) { throw 'Fail-fast validator did not reject bad smoke JSON' }
    $goodOn = '{"building_lod_instancer":{"backend":"Indirect","patched":true,"enabled":true,"tripped":false,"flush_errors":0,"lod_instances":980,"lod_batches":105,"overflows_eliminated":70},"draw_call_data_snapshot":{"managers":[{"name":"BuildingManager","real_submissions":115}]}}' | ConvertFrom-Json
    if (@(Get-BuildingLodValidationErrors $goodOn $offObj).Count -ne 0) { throw 'Fail-fast validator rejected valid smoke JSON' }
    $sameReal = '{"building_lod_instancer":{"backend":"Indirect","patched":true,"enabled":true,"tripped":false,"flush_errors":0,"lod_instances":980,"lod_batches":105,"overflows_eliminated":70},"draw_call_data_snapshot":{"managers":[{"name":"BuildingManager","real_submissions":200}]}}' | ConvertFrom-Json
    if (@(Get-BuildingLodValidationErrors $sameReal $offObj).Count -ne 1) { throw 'Fail-fast validator did not reject non-dropped submissions' }
    $trippedOn = '{"building_lod_instancer":{"backend":"Indirect","patched":true,"enabled":true,"tripped":true,"flush_errors":3,"lod_instances":10,"lod_batches":1,"overflows_eliminated":1},"draw_call_data_snapshot":{"managers":[{"name":"BuildingManager","real_submissions":115}]}}' | ConvertFrom-Json
    if (@(Get-BuildingLodValidationErrors $trippedOn $offObj).Count -lt 2) { throw 'Fail-fast validator did not reject tripped/flush_errors' }
    Write-Output 'SmokeBuildingLodInstancer130 SelfTest: PASS'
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
foreach ($p in 'Quick120', 'FastFrustumAB', 'ShadowAB', 'BuildingLodAB', 'RenderDiag130', 'BuildingPropsAB', 'TreeInstancerAB', 'TreeInstancerSmoke', 'CombinedAB', 'ShadowCasterAB', 'NetVramDiag130', 'NetOptAB', 'VehicleLodSmoke', 'VehicleLodAB', 'BuildingLodInstancerAB') {
    if (Test-Path -LiteralPath (Join-Path $root "benchmarks\backup\$p\pending.txt")) { throw "Pending $p recovery exists." }
}
$mods = @(Get-ChildItem (Join-Path $local 'Addons\Mods') -Filter CS1Turbo.dll -File -Recurse)
if ($mods.Count -ne 1 -or $mods[0].FullName -ne $dll) { throw 'Ambiguous local CS1Turbo.dll installation.' }
Check-File $dll $rcHash
if (!(Test-Path -LiteralPath $diagDll)) { throw "Missing RENDER_DIAG DLL: $diagDll. Build with: .\scripts\build.ps1 -RenderDiag -Isolated" }
Check-Saves
$poseFound = Test-Path -LiteralPath $poseCenter
$lsRunning = [bool](Get-Process -Name 'LosslessScaling*' -ErrorAction SilentlyContinue)
Write-Host ("Preflight OK [BuildingLodSmoke]. SingleLaunch=True, Screenshots={0}, Warmup={1}s, Capture={2}s, Live=v1.2.3 RC ({3}), DiagDLL={4}, Pose={5}, LS={6}." -f
    $CaptureScreenshots, $WarmupSec, $CaptureSec, $rcHash, (Digest $diagDll), $(if ($poseFound) { 'FOUND' } else { 'MISSING' }), $(if ($lsRunning) { 'RUNNING' } else { 'OFF' })) -ForegroundColor Green

if ($PreflightOnly -or -not $Run) {
    Write-Host 'Dry preflight complete. To run live smoke test:'
    Write-Host '  .\scripts\SmokeBuildingLodInstancer130.ps1 -Run -CaptureScreenshots'
    return
}

if (!(Get-Process steam -ErrorAction SilentlyContinue)) { throw 'Start Steam normally first.' }
if (-not $poseFound) { throw "Missing saved Dense Center pose: $poseCenter" }

if (-not ('BliSmokeWin' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class BliSmokeWin {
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
Check-File (Join-Path $out 'CS1Turbo.dll') $rcHash
Check-File (Join-Path $out 'CS1Turbo_Config.xml') $origCfgHash
if (Test-Path -LiteralPath $benchReqFile) {
    $origReqHash = Digest $benchReqFile
    Copy-Item -LiteralPath $benchReqFile -Destination (Join-Path $out 'CS1Turbo_BenchRequest.json') -Force
    Check-File (Join-Path $out 'CS1Turbo_BenchRequest.json') $origReqHash
}
"$runId $origDllHash $origCfgHash $origReqHash" | Set-Content -LiteralPath $pending -Encoding ASCII
$diagHash = Digest $diagDll
$logStartOffset = if (Test-Path -LiteralPath $turboLog) { (Get-Item -LiteralPath $turboLog).Length } else { 0L }

$proc = $null
$validationFailed = $false
try {
    Copy-Item -LiteralPath $diagDll -Destination $dll -Force
    Check-File $dll $diagHash
    Set-Content -LiteralPath $cfg -Value (Build-StartupConfigXml $origCfgText) -Encoding UTF8
    foreach ($path in $benchReqFile, $triggerFile, $doneFile) {
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    }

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

    Write-Host "Press F8 once loaded to snap to Dense Center ($poseCenter) and run SMOKE_OFF (BLI=0) -> SMOKE_ON (BLI=1)." -ForegroundColor Yellow
    [console]::Beep(700, 150)
    Wait-F8 $proc
    [console]::Beep(900, 150)
    $null = Send-Trigger ("SNAP_CAMERA " + $poseCenter) -WaitDone

    if ($CaptureScreenshots) {
        Capture-VisualPair $proc $out $poseCenter
    }

    $armJsons = @{}
    foreach ($arm in @(
        @{ Key = 'SMOKE_OFF'; Bli = 0 },
        @{ Key = 'SMOKE_ON';  Bli = 1 }
    )) {
        $optStatus = Set-Arm $arm.Bli
        Write-Host "$($arm.Key) [$optStatus] - ${WarmupSec}s warmup, ${CaptureSec}s active 1x capture" -ForegroundColor Cyan
        $null = Send-Trigger ("SNAP_CAMERA " + $poseCenter) -WaitDone
        $null = Send-Trigger 'SET_SPEED 1' -WaitDone
        $null = Send-Trigger 'SET_PAUSED 0' -WaitDone
        for ($i = 0; $i -lt $WarmupSec; $i++) {
            Assert-CaptureContext $proc "$($arm.Key) warmup"
            Start-Sleep -Seconds 1
        }
        $startSim = Read-SimState
        if ($startSim.Paused -or $startSim.Speed -ne 1) { throw "$($arm.Key) is not running at 1x." }
        Assert-CaptureContext $proc $arm.Key
        foreach ($file in "renderdiag_$($arm.Key).json", "renderdiag_$($arm.Key)_zones.csv") {
            $old = Join-Path $exportDir $file
            if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force }
        }
        $null = Send-Trigger ("START " + $arm.Key)
        for ($i = 0; $i -lt $CaptureSec; $i++) {
            Assert-CaptureContext $proc "$($arm.Key) capture"
            Start-Sleep -Seconds 1
        }
        $stopRes = Send-Trigger ("STOP " + $arm.Key) -WaitDone -TimeoutSec 20
        $endSim = Read-SimState
        if ($endSim.Paused -or $endSim.Speed -ne 1 -or $endSim.Frame -eq $startSim.Frame) {
            throw "$($arm.Key) did not advance simulation at 1x."
        }
        [pscustomobject]@{ Start = $startSim; End = $endSim; CaptureSec = $CaptureSec } | ConvertTo-Json -Depth 3 |
            Set-Content -LiteralPath (Join-Path $out "sim_$($arm.Key).json") -Encoding ASCII
        $srcJson = Join-Path $exportDir "renderdiag_$($arm.Key).json"
        if (-not (Test-Path -LiteralPath $srcJson)) { throw "Missing JSON export: $srcJson ($stopRes)" }
        foreach ($file in "renderdiag_$($arm.Key).json", "renderdiag_$($arm.Key)_zones.csv") {
            $src = Join-Path $exportDir $file
            if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src -Destination (Join-Path $out $file) -Force }
        }
        $armJsons[$arm.Key] = Get-Content -LiteralPath (Join-Path $out "renderdiag_$($arm.Key).json") -Raw | ConvertFrom-Json
    }

    Extract-AtlasDiagLines $turboLog $logStartOffset (Join-Path $out 'atlas_diag.txt')

    $offJ = $armJsons['SMOKE_OFF']
    $onJ = $armJsons['SMOKE_ON']
    $bli = $onJ.building_lod_instancer
    $offBldReal = Get-ManagerMetric $offJ 'BuildingManager' 'real_submissions'
    $onBldReal = Get-ManagerMetric $onJ 'BuildingManager' 'real_submissions'

    Write-Host ("BuildingLodInstancer: backend={0} lod_instances={1} lod_batches={2} intercepted={3} overflows_eliminated={4} bld_real_sub {5}->{6} fallbacks={7} reg={8} rej={9}" -f
        $bli.backend, $bli.lod_instances, $bli.lod_batches, $bli.intercepted_calls, $bli.overflows_eliminated,
        $offBldReal, $onBldReal, $bli.vanilla_fallbacks, $bli.registered_prefabs, $bli.rejected_prefabs) -ForegroundColor Cyan
    if ($bli.PSObject.Properties['fallbacks_by_reason']) {
        $r = $bli.fallbacks_by_reason
        Write-Host ("Fallbacks: outside={0} null={1} cam_mis={2} info={3} constructing={4} rej={5} cap={6} exc={7} replay={8} below_thresh={9}" -f
            $r.outside_window, $r.null_arg, $r.camera_mismatch, $r.info_mode, $r.constructing,
            $r.prefab_rejected, $r.capacity, $r.exception, $r.flush_replay, $r.below_threshold)
    }

    $errs = @(Get-BuildingLodValidationErrors $onJ $offJ)
    if ($errs.Count -gt 0) {
        $validationFailed = $true
        $msg = "FAIL-FAST INVALID: " + ($errs -join '; ')
        $msg | Set-Content -LiteralPath (Join-Path $out 'validation.txt') -Encoding ASCII
        Write-Host $msg -ForegroundColor Red
    } else {
        ("SMOKE VALID: backend={0} lod={1}({2}) bld_real_sub {3}->{4} overflows_eliminated={5}" -f
            $bli.backend, $bli.lod_instances, $bli.lod_batches, $offBldReal, $onBldReal, $bli.overflows_eliminated) |
            Tee-Object -FilePath (Join-Path $out 'validation.txt') | Write-Host -ForegroundColor Green
    }

    [console]::Beep(1100, 180); [console]::Beep(700, 220)
    Write-Host 'Smoke complete. Quit Cities.exe WITHOUT saving.' -ForegroundColor Yellow
    $proc.WaitForExit()
    "Cities exit $($proc.ExitCode)" | Set-Content -LiteralPath (Join-Path $out 'exit.txt') -Encoding ASCII
    $proc = $null
} finally {
    if ($null -ne $proc -and -not $proc.HasExited) {
        Write-Warning "Cities.exe is still running! Close it WITHOUT saving, then run: .\scripts\SmokeBuildingLodInstancer130.ps1 -Recover"
    } else {
        Restore-State
        Check-Saves
        Write-Host "Save hashes OK. Smoke results: $out" -ForegroundColor Green
    }
}
if ($validationFailed) {
    throw "BuildingLodInstancer smoke FAIL-FAST validation failed. See $out\validation.txt"
}
