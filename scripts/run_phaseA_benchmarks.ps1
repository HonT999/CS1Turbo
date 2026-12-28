param(
    [ValidateRange(1, 600)][float]$WarmupSec = 4.0,
    [ValidateRange(1, 600)][float]$MeasureSec = 30.0,
    [ValidateRange(1, 100)][int]$Iterations = 3,
    [ValidateRange(60, 7200)][int]$TimeoutSec = 600,
    [ValidateRange(1, 6)][int]$StartFrom = 1,
    [switch]$UseSteamLaunch
)
$ErrorActionPreference = 'Stop'

$proj = Split-Path -Parent $PSScriptRoot
$localDir = Join-Path $env:LOCALAPPDATA 'Colossal Order\Cities_Skylines'
$turboDir = Join-Path $localDir 'CS1Turbo'
$exportDir = Join-Path $turboDir 'exports'
$reqPath = Join-Path $turboDir 'CS1Turbo_BenchRequest.json'
$savePath = Join-Path $localDir 'Saves\AutoSave.crp'
$benchScript = Join-Path $PSScriptRoot 'run_benchmark.ps1'
$backupDir = Join-Path $proj ('benchmarks\backup\phaseA_' + [Guid]::NewGuid().ToString('N'))

if (-not (Get-Process -Name steam -ErrorAction SilentlyContinue)) {
    throw 'Steam is not running. Start Steam and sign in first.'
}
if (Get-Process -Name Cities -ErrorAction SilentlyContinue) {
    throw 'Cities.exe is already running. Close it before running this suite.'
}
if (Test-Path -LiteralPath $reqPath) {
    throw "A benchmark request already exists: $reqPath. Resolve it before running this suite."
}
if (-not (Test-Path -LiteralPath $savePath -PathType Leaf)) {
    throw "Required save not found: $savePath"
}

$hashBefore = (Get-FileHash -LiteralPath $savePath -Algorithm SHA256).Hash
Write-Output "AutoSave.crp SHA256 BEFORE: $hashBefore"
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
$originals = @(
    @{ Path = (Join-Path $turboDir 'CS1Turbo_Config.xml'); Name = 'CS1Turbo_Config.xml' },
    @{ Path = (Join-Path $localDir 'gameSettings.cgs'); Name = 'gameSettings.cgs' }
)
foreach ($file in $originals) {
    $file.Exists = Test-Path -LiteralPath $file.Path -PathType Leaf
    $file.Backup = Join-Path $backupDir $file.Name
    if ($file.Exists) { Copy-Item -LiteralPath $file.Path -Destination $file.Backup }
}
Write-Output "Original settings backed up to: $backupDir"

$scenarios = @(
    @{ Name = '1_v110_AllNewOff';       UiGc = 0; FastFrustum = 0; TreeAtlas = 0; SimSpeed = 1 },
    @{ Name = '2_v110_FastFrustumOnly'; UiGc = 0; FastFrustum = 1; TreeAtlas = 0; SimSpeed = 1 },
    @{ Name = '3_v110_UiGc_TreeAtlas';   UiGc = 1; FastFrustum = 0; TreeAtlas = 1; SimSpeed = 1 },
    @{ Name = '4_v110_AllPhaseA';       UiGc = 1; FastFrustum = 1; TreeAtlas = 1; SimSpeed = 1 },
    @{ Name = '5_v110_TreeAtlas_3x';     UiGc = 0; FastFrustum = 0; TreeAtlas = 1; SimSpeed = 3 },
    @{ Name = '6_v110_Baseline_3x';      UiGc = 0; FastFrustum = 0; TreeAtlas = 0; SimSpeed = 3 }
)
$scenarios = @($scenarios[($StartFrom - 1)..($scenarios.Count - 1)])
Write-Output "Running scenarios from #$StartFrom ($($scenarios.Count) remaining)..."

try {
    foreach ($scenario in $scenarios) {
        # Every invocation launches a fresh Cities.exe and auto-quits after the requested
        # Paused/Active pairs. Startup JSON overrides select Harmony patches.
        # No scenario settings are written to CS1Turbo_Config.xml.
        if (Get-Process -Name Cities -ErrorAction SilentlyContinue) {
            throw 'The previous Cities.exe has not exited; refusing to reuse its patches.'
        }
        $filter = 'bench_' + $scenario.Name + '_*.csv'
        $beforeCsv = @(Get-ChildItem -LiteralPath $exportDir -Filter $filter -ErrorAction SilentlyContinue |
            Select-Object -ExpandProperty FullName)
        $benchParams = @{
            ScenarioName = $scenario.Name
            Profile = 'Balanced'
            TurboEnabled = $true
            AdaptiveEnabled = $false
            DynamicResEnabled = $false
            TargetFps = 75
            Iterations = $Iterations
            SimSpeed = $scenario.SimSpeed
            WarmupSec = $WarmupSec
            MeasureSec = $MeasureSec
            TimeoutSec = $TimeoutSec
            QualityLevel = 5
            ShadowQuality = 2
            ShadowDistance = 1000
            SaveTitle = 'AutoSave'
            UiGc = $scenario.UiGc
            FastFrustum = $scenario.FastFrustum
            TreeAtlas = $scenario.TreeAtlas
        }
        if ($UseSteamLaunch) { $benchParams.UseSteamLaunch = $true }
        & $benchScript @benchParams
        $exiting = @(Get-Process -Name Cities -ErrorAction SilentlyContinue)
        foreach ($process in $exiting) {
            if (-not $process.WaitForExit(30000)) { throw 'Cities.exe did not finish exiting.' }
        }
        $result = Get-ChildItem -LiteralPath $exportDir -Filter $filter -ErrorAction SilentlyContinue |
            Where-Object { $beforeCsv -notcontains $_.FullName } |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if (-not $result) { throw "No new benchmark CSV for $($scenario.Name)." }
        $rows = @(Import-Csv -LiteralPath $result.FullName)
        if ($rows.Count -ne (2 * $Iterations)) { throw "Expected $(2 * $Iterations) samples for $($scenario.Name), got $($rows.Count)." }
        foreach ($iteration in 1..$Iterations) {
            foreach ($phase in @('Paused', ('Active' + $scenario.SimSpeed + 'x'))) {
                $sample = @($rows | Where-Object {
                    $_.scenario -eq $scenario.Name -and $_.iteration -eq $iteration -and $_.phase -eq $phase
                })
                if ($sample.Count -ne 1) { throw "Missing or duplicate sample: $($scenario.Name) / $iteration / $phase" }
                $fps = [double]::Parse($sample[0].avg_fps, [Globalization.CultureInfo]::InvariantCulture)
                if (-not ($fps -gt 0) -or [double]::IsInfinity($fps) -or $sample[0].bottleneck -eq 'Warming up') {
                    throw "Invalid profiler sample: $($scenario.Name) / $iteration / $phase"
                }
            }
        }
    }
} finally {
    # Stop any suite-launched process before restoring files it could overwrite.
    # The preflight above rejects an already running game.
    $cleanupErrors = @()
    $remaining = @(Get-Process -Name Cities -ErrorAction SilentlyContinue)
    foreach ($process in $remaining) {
        try {
            Stop-Process -Id $process.Id -Force -ErrorAction Stop
            if (-not $process.WaitForExit(30000)) { throw 'Cities.exe is still running.' }
        } catch { $cleanupErrors += $_.Exception.Message }
    }
    foreach ($file in $originals) {
        try {
            if ($file.Exists) {
                Copy-Item -LiteralPath $file.Backup -Destination $file.Path -Force
            } elseif (Test-Path -LiteralPath $file.Path) {
                Remove-Item -LiteralPath $file.Path -Force
            }
            Write-Output "Restored original state: $($file.Name)"
        } catch { $cleanupErrors += $_.Exception.Message }
    }
    try {
        if (Test-Path -LiteralPath $reqPath) { Remove-Item -LiteralPath $reqPath -Force }
    } catch { $cleanupErrors += $_.Exception.Message }
    try {
        $hashAfter = (Get-FileHash -LiteralPath $savePath -Algorithm SHA256).Hash
        Write-Output "AutoSave.crp SHA256 AFTER:  $hashAfter (MATCH=$($hashBefore -eq $hashAfter))"
        if ($hashAfter -ne $hashBefore) { throw 'AutoSave.crp changed during the suite.' }
    } catch { $cleanupErrors += $_.Exception.Message }
    if ($cleanupErrors.Count -gt 0) { throw ($cleanupErrors -join [Environment]::NewLine) }
}
Write-Output "Phase A complete: $($scenarios.Count) scenarios, $Iterations iterations each, Paused and Active1x/Active3x."
