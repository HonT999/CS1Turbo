param(
    [string]$ScenarioName,
    [string]$Profile = "Balanced",
    [bool]$TurboEnabled = $true,
    [bool]$AdaptiveEnabled = $false,
    [bool]$DynamicResEnabled = $false,
    [int]$TargetFps = 75,
    [ValidateRange(1, 3)][int]$SimSpeed = 1,
    [int]$Iterations = 3,
    [float]$WarmupSec = 4.0,
    [float]$MeasureSec = 30.0,
    [int]$QualityLevel = 5,
    [int]$ShadowQuality = 2,
    [int]$ShadowDistance = 1000,
    [int]$TimeoutSec = 300,
    [string]$SaveTitle = "AutoSave",
    [ValidateSet(-1, 0, 1)][int]$UiGc = -1,
    [ValidateSet(-1, 0, 1)][int]$FastFrustum = -1,
    [ValidateSet(-1, 0, 1)][int]$TreeAtlas = -1,
    [switch]$UseSteamLaunch
)
$ErrorActionPreference = 'Stop'

$csExe = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\Cities.exe'
$csDir = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines'
$localDir = "$env:LOCALAPPDATA\Colossal Order\Cities_Skylines"
$turboDir = "$localDir\CS1Turbo"
$exportDir = "$turboDir\exports"
$reqPath = "$turboDir\CS1Turbo_BenchRequest.json"
$collectorScript = 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo\scripts\telemetry_collector.ps1'

New-Item -ItemType Directory -Force -Path $exportDir | Out-Null

# Refuse to overlap if Cities.exe already running
if (Get-Process -Name Cities -ErrorAction SilentlyContinue) {
    throw "Cities.exe is already running. Close it before running automated benchmark."
}

$req = @{
    scenario = $ScenarioName
    save = $SaveTitle
    profile = $Profile
    turbo = $TurboEnabled
    adaptive = $AdaptiveEnabled
    dynres = $DynamicResEnabled
    targetFps = $TargetFps
    simSpeed = $SimSpeed
    iterations = $Iterations
    warmupSec = $WarmupSec
    measureSec = $MeasureSec
    autoQuit = $true
    qualityLevel = $QualityLevel
    shadowQuality = $ShadowQuality
    shadowDistance = $ShadowDistance
    vsync = 0
}
if ($UiGc -ne -1) { $req['uiGc'] = ($UiGc -eq 1) }
if ($FastFrustum -ne -1) { $req['fastFrustum'] = ($FastFrustum -eq 1) }
if ($TreeAtlas -ne -1) { $req['treeAtlas'] = ($TreeAtlas -eq 1) }
$req = $req | ConvertTo-Json
[System.IO.File]::WriteAllText($reqPath, $req)
Write-Output "=== Starting scenario: $ScenarioName ==="
Write-Output $req

# Record existing export files so we detect the new CSV/JSON
$beforeCsv = @(Get-ChildItem $exportDir -Filter "bench_${ScenarioName}_*.csv" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)

# Launch telemetry collector sidecar
$telProc = Start-Process -FilePath 'powershell.exe' -ArgumentList "-ExecutionPolicy Bypass -File `"$collectorScript`"" -WindowStyle Hidden -PassThru

try {
    $startTime = Get-Date
    if ($UseSteamLaunch) {
        $steamExe = 'C:\Program Files (x86)\Steam\steam.exe'
        if (-not (Test-Path $steamExe)) { throw "Steam not found at $steamExe" }
        Start-Process -FilePath $steamExe -ArgumentList '-applaunch','255710','-noWorkshop','-force-d3d11','-screen-width','1920','-screen-height','1080','-screen-fullscreen','1' | Out-Null
        Write-Output "Launched via Steam (-applaunch 255710). Waiting for Cities.exe..."
        $waitProc = (Get-Date).AddSeconds(60)
        $gameProc = $null
        while (-not $gameProc -and (Get-Date) -lt $waitProc) {
            Start-Sleep -Seconds 2
            $gameProc = Get-Process -Name Cities -ErrorAction SilentlyContinue | Select-Object -First 1
        }
        if (-not $gameProc) { throw "Cities.exe did not start within 60s via Steam." }
    } else {
        $gameProc = Start-Process -FilePath $csExe -WorkingDirectory $csDir -ArgumentList '-noWorkshop','-force-d3d11','-screen-width','1920','-screen-height','1080','-screen-fullscreen','1' -PassThru
    }
    Write-Output "Monitoring Cities.exe PID=$($gameProc.Id)"

    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while (-not $gameProc.HasExited -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 3
    }
    if (-not $gameProc.HasExited) {
        Write-Output "TIMEOUT after ${TimeoutSec}s for $ScenarioName - stopping hung process."
        Stop-Process -Id $gameProc.Id -Force -ErrorAction SilentlyContinue
        throw "Benchmark timed out: $ScenarioName"
    } else {
        if ($null -ne $gameProc.ExitCode -and $gameProc.ExitCode -ne 0) {
            throw "Cities.exe failed for $ScenarioName (ExitCode=$($gameProc.ExitCode))."
        }
        Write-Output "Cities.exe exited cleanly after $([math]::Round(((Get-Date)-$startTime).TotalSeconds,1))s (ExitCode=$($gameProc.ExitCode))."
    }
} finally {
    if ($telProc -and -not $telProc.HasExited) {
        Stop-Process -Id $telProc.Id -Force -ErrorAction SilentlyContinue
    }
}

$newCsv = Get-ChildItem $exportDir -Filter "bench_${ScenarioName}_*.csv" -ErrorAction SilentlyContinue | Where-Object { $beforeCsv -notcontains $_.FullName } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($newCsv) {
    Write-Output "RESULT CSV: $($newCsv.FullName)"
    Get-Content $newCsv.FullName
} else {
    Write-Output "WARNING: No new CSV produced for $ScenarioName."
    $logTail = "$turboDir\CS1Turbo.log"
    if (Test-Path $logTail) { Get-Content $logTail -Tail 20 }
    if (Test-Path "$csDir\Cities_Data\output_log.txt") { Get-Content "$csDir\Cities_Data\output_log.txt" -Tail 25 }
}
