# Single-launch automated deep rendering diagnostic for CS1 Turbo v1.3 Step 2.0 (-RenderDiag).
# Temporarily deploys isolated build\v13-diag\RENDER_DIAG\CS1Turbo.dll, captures TWO consecutive
# phases (Center_Active1x + Center_Paused) on the EXACT SAME locked Dense Center camera with
# zero manual F10 clicks, then ALWAYS restores stable v1.2.3 RC DLL + original config in finally.
param(
    [switch]$Run,
    [switch]$Recover,
    [switch]$SelfTest,
    [int]$ActiveSec = 45,
    [int]$PausedSec = 30
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root 'benchmarks\backup\RenderDiag130'
$pending = Join-Path $base 'pending.txt'
$local = Join-Path $env:LOCALAPPDATA 'Colossal Order\Cities_Skylines'
$turboDir = Join-Path $local 'CS1Turbo'
$exportDir = Join-Path $turboDir 'exports'
$cfg = Join-Path $turboDir 'CS1Turbo_Config.xml'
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
    if ($v -is [double] -or $v -is [int] -or $v -is [decimal]) { return [double]$v }
    [double]::Parse("$v".Trim().Replace(',', '.'), [cultureinfo]::InvariantCulture)
}
function Format-Trigger([string]$command) {
    return $command.Trim()
}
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
    if (!(Test-Path -LiteralPath $pending)) { Write-Host 'No RenderDiag130 recovery pending.'; return }
    if (Get-Process Cities -ErrorAction SilentlyContinue) { throw 'Close Cities.exe first before recovery.' }
    $parts = (Get-Content -LiteralPath $pending -Raw).Trim().Split(' ')
    if ($parts.Count -ne 3) { throw 'Invalid recovery journal.' }
    $bakDll = Join-Path $base "$($parts[0])\CS1Turbo.dll"
    $bakCfg = Join-Path $base "$($parts[0])\CS1Turbo_Config.xml"
    Check-File $bakDll $parts[1]
    Check-File $bakCfg $parts[2]
    Copy-Item -LiteralPath $bakDll -Destination $dll -Force
    Check-File $dll $parts[1]
    if ((Digest $cfg) -ne $parts[2]) {
        Copy-Item -LiteralPath $bakCfg -Destination $cfg -Force
        Check-File $cfg $parts[2]
    }
    Remove-Item -LiteralPath $pending -Force
    Remove-Item -LiteralPath $triggerFile, $doneFile -Force -ErrorAction SilentlyContinue
    Write-Host 'v1.2.3 RC DLL and original CS1Turbo_Config.xml restored and verified.' -ForegroundColor Green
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
        Phase            = $label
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

function Format-DiagSummary($fm, $diagJson) {
    [pscustomobject]@{
        Phase                  = $fm.Phase
        FPS                    = $fm.FPS
        FrameTimeMs            = $fm.FrameTimeMs
        GpuActiveMs            = $fm.GpuActiveMs
        PresentApiMs           = $fm.PresentApiMs
        MainCpuExecMs          = [math]::Round((Parse-Num $diagJson.main_thread_cpu_total_ms_frame), 2)
        MainWaitMs             = [math]::Round((Parse-Num $diagJson.main_thread_blocked_or_wait_ms_frame), 2)
        MainCpuUtilPct         = [math]::Round((Parse-Num $diagJson.main_thread_cpu_util_pct), 1)
        ProcAllThreadsCpuMs    = [math]::Round((Parse-Num $diagJson.process_all_threads_cpu_ms_frame), 2)
        RealSubmissions        = [int]$diagJson.draw_call_data_snapshot.total_real_submissions
        BatchedSavedInstances  = [int]$diagJson.draw_call_data_snapshot.total_batched_saved_instances
    }
}

if ($SelfTest) {
    $rows = 1..1800 | ForEach-Object { [pscustomobject]@{ SwapChainAddress = 'A'; MsBetweenPresents = '25.0'; msGPUActive = '18.0'; msInPresentAPI = '0.5'; msUntilRenderComplete = '8.0' } }
    $r = Measure-Frames $rows 'Center_Active1x' 45
    if ($r.FPS -ne 40 -or $r.GpuActiveMs -ne 18 -or $r.PresentApiMs -ne 0.5) { throw 'Metrics self-test failed' }
    if ((Format-Trigger '  START Center_Active1x  ') -ne 'START Center_Active1x') { throw 'Trigger format failed' }
    $fakeDiag = [pscustomobject]@{
        main_thread_cpu_total_ms_frame = 20.1
        main_thread_blocked_or_wait_ms_frame = 4.9
        main_thread_cpu_util_pct = 80.4
        process_all_threads_cpu_ms_frame = 36.2
        draw_call_data_snapshot = [pscustomobject]@{
            total_real_submissions = 1647
            total_batched_saved_instances = 108108
        }
    }
    $s = Format-DiagSummary $r $fakeDiag
    if ($s.MainCpuExecMs -ne 20.1 -or $s.RealSubmissions -ne 1647 -or $s.BatchedSavedInstances -ne 108108) { throw 'Summary self-test failed' }
    Write-Host 'DiagRender130 synthetic self-test: PASS'
    return
}

if ($Recover) { Restore-State; Check-Saves; return }
if (Test-Path -LiteralPath $pending) { throw 'Pending RenderDiag130 recovery exists. Run -Recover first.' }
if (Get-Process Cities, LosslessScaling -ErrorAction SilentlyContinue) { throw 'Close Cities and Lossless Scaling (including tray) first.' }
foreach ($p in 'Quick120', 'FastFrustumAB', 'ShadowAB', 'BuildingLodAB') {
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
Write-Host "Preflight OK [DiagRender130]. Live=v1.2.3 RC ($rcHash), DiagDLL=$diagHash, LS=OFF." -ForegroundColor Green
if (!$Run) { Write-Host 'Read-only preflight. Live automated benchmark requires -Run (in elevated PowerShell).' -ForegroundColor Cyan; return }

if (!([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use elevated PowerShell as the same Windows user.'
}
if (!(Get-Process steam -ErrorAction SilentlyContinue)) { throw 'Start Steam normally first.' }

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class Diag130Win {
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
    while ([Diag130Win]::F8()) { Start-Sleep -Milliseconds 100 }
    while ((Get-Date) -lt $limit) {
        if ($proc.HasExited) { throw 'Cities closed early.' }
        if (Get-Process LosslessScaling -ErrorAction SilentlyContinue) { throw 'Lossless Scaling started during native diagnostic.' }
        if ([Diag130Win]::Active($proc.Id) -and [Diag130Win]::F8()) { return }
        Start-Sleep -Milliseconds 60
    }
    throw 'F8 timeout.'
}

$id = [guid]::NewGuid().ToString('N').Substring(0, 12)
$dir = Join-Path $base $id
New-Item -ItemType Directory -Force -Path $dir | Out-Null
New-Item -ItemType Directory -Force -Path $exportDir | Out-Null

$origCfgHash = Digest $cfg
Copy-Item -LiteralPath $dll -Destination (Join-Path $dir 'CS1Turbo.dll') -Force
Copy-Item -LiteralPath $cfg -Destination (Join-Path $dir 'CS1Turbo_Config.xml') -Force
Check-File (Join-Path $dir 'CS1Turbo.dll') $rcHash
Check-File (Join-Path $dir 'CS1Turbo_Config.xml') $origCfgHash
"$id $rcHash $origCfgHash" | Set-Content -LiteralPath $pending -Encoding ASCII
Write-Host "Results & backup: $dir" -ForegroundColor Cyan

$telProc = $null
$proc = $null
try {
    Copy-Item -LiteralPath $diagDll -Destination $dll -Force
    Check-File $dll $diagHash
    $telProc = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$collector`" -OutFile `"$hwFile`" -IntervalMs 1000 -ProcessName Cities" -WindowStyle Hidden -PassThru

    $launchTime = (Get-Date).AddSeconds(-2)
    $logFile = "$game\Cities_Data\output_log.txt"
    $proc = Start-Process -FilePath "$game\Cities.exe" -WorkingDirectory $game -ArgumentList '-noWorkshop', '-force-d3d11' -PassThru
    $null = $proc.Handle
    Write-Host 'Cities.exe launched. Load CS1Turbo_Bench_Copy (MaximumQuality + CrispNordic, LS OFF).' -ForegroundColor Cyan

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
    if (!$loaded) { throw 'Load timeout or RENDER_DIAG patches did not install.' }

    if (Test-Path -LiteralPath $poseFile) {
        Write-Host "`nSaved camera pose found ($poseFile). Press F6 to snap (or adjust), then press F8 ONCE to run BOTH automated phases." -ForegroundColor Yellow
    } else {
        Write-Host "`nPosition Dense Center camera ONCE (1x speed), then press F8 ONCE. Camera will be locked and BOTH phases will run automatically." -ForegroundColor Yellow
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

    $summaries = New-Object 'System.Collections.Generic.List[object]'
    foreach ($phase in @(
        @{ Name = 'Center_Active1x'; Pause = 0; Warmup = 15; Sec = $ActiveSec },
        @{ Name = 'Center_Paused';   Pause = 1; Warmup = 10; Sec = $PausedSec }
    )) {
        $pName = $phase.Name
        Write-Host "`n=== Phase: $pName (warmup $($phase.Warmup)s, capture $($phase.Sec)s) ===" -ForegroundColor Cyan
        $null = Send-Trigger 'SNAP_CAMERA' -WaitDone
        $null = Send-Trigger ("SET_PAUSED " + $phase.Pause) -WaitDone
        for ($i = 0; $i -lt $phase.Warmup; $i++) {
            if ($proc.HasExited) { throw 'Cities exited during warmup.' }
            if (![Diag130Win]::Active($proc.Id)) { throw "Focus lost during $pName warmup." }
            Start-Sleep 1
        }

        $csvPm = Join-Path $dir "$pName.csv"
        $null = Send-Trigger ("START " + $pName)
        [console]::Beep(1100, 120)
        $cap = Start-Process -FilePath $pm -ArgumentList ("--session_name Diag$id$pName --process_name Cities.exe --v1_metrics --no_console_stats --timed $($phase.Sec) --terminate_after_timed --output_file " + [char]34 + $csvPm + [char]34) -WindowStyle Hidden -PassThru
        $null = $cap.Handle; $lost = $false; $cd = (Get-Date).AddSeconds($phase.Sec + 30)
        while (!$cap.WaitForExit(250)) {
            if (![Diag130Win]::Active($proc.Id)) { $lost = $true }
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
        $summary = Format-DiagSummary $fm $dj
        $summaries.Add($summary)
        Write-Host "--- $pName Complete ($doneResp) ---" -ForegroundColor Green
        $summary | Format-Table -AutoSize | Out-Host
        $dj.zones | Sort-Object excl_avg_ms -Descending | Select-Object -First 10 | Format-Table -AutoSize | Out-Host
        $dj.render_lod_instancing_headroom | Format-Table -AutoSize | Out-Host
    }

    $null = Send-Trigger 'SET_PAUSED 0' -WaitDone
    $summaries | Export-Csv (Join-Path $dir 'summary.csv') -NoTypeInformation
    [console]::Beep(1100, 180); [console]::Beep(1400, 220)
    Write-Host "`nBOTH phases finished! Close Cities.exe normally WITHOUT saving so v1.2.3 RC DLL can be restored." -ForegroundColor Yellow
    $proc.WaitForExit()
}
finally {
    if ($telProc -and !$telProc.HasExited) {
        try { Stop-Process -Id $telProc.Id -Force -ErrorAction SilentlyContinue } catch {}
    }
    if ($proc -and !$proc.HasExited) {
        Write-Warning "Cities.exe is still running! Close it WITHOUT saving, then run: .\scripts\DiagRender130.ps1 -Recover"
    } else {
        Restore-State
        Check-Saves
    }
}
