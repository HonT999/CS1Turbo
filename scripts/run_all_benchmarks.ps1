param(
    [int]$Iterations = 2,
    [float]$WarmupSec = 4.0,
    [float]$MeasureSec = 10.0,
    [string]$SaveTitle = "AutoSave",
    [switch]$UseSteamLaunch
)
$ErrorActionPreference = 'Stop'

$proj = 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
$localDir = "$env:LOCALAPPDATA\Colossal Order\Cities_Skylines"
$backupDir = "$proj\benchmarks\backup"
$benchScript = "$proj\scripts\run_benchmark.ps1"
$dashScript = "$proj\scripts\generate_dashboard.ps1"

if (-not (Get-Process -Name steam -ErrorAction SilentlyContinue)) {
    throw "Steam is not running. Start Steam and sign in first, then re-run this script."
}
if (Get-Process -Name Cities -ErrorAction SilentlyContinue) {
    throw "Cities.exe is already running. Close the game first before running the benchmark suite."
}

$gsPath = "$localDir\gameSettings.cgs"
$gsBackup = "$backupDir\gameSettings.cgs"
if (-not (Test-Path $gsBackup) -and (Test-Path $gsPath)) {
    New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
    Copy-Item $gsPath $gsBackup -Force
    Write-Output "Created backup of gameSettings.cgs"
}

$savePath = "$localDir\Saves\${SaveTitle}.crp"
$hashBefore = $null
if (Test-Path $savePath) {
    $hashBefore = (Get-FileHash $savePath -Algorithm SHA256).Hash
    Write-Output "Save SHA256 BEFORE: $hashBefore"
}

$scenarios = @(
    @{ Name='1_Vanilla_Low';             Profile='Vanilla';        Turbo=$false; Adaptive=$false; DynRes=$false; QualityLevel=0; ShadowQuality=0; ShadowDistance=200 },
    @{ Name='2_Vanilla_High';            Profile='Vanilla';        Turbo=$false; Adaptive=$false; DynRes=$false; QualityLevel=5; ShadowQuality=2; ShadowDistance=1000 },
    @{ Name='3_High_CS1Turbo_MaxQual';   Profile='MaximumQuality'; Turbo=$true;  Adaptive=$false; DynRes=$false; QualityLevel=5; ShadowQuality=2; ShadowDistance=1000 },
    @{ Name='4_High_CS1Turbo_Balanced';  Profile='Balanced';       Turbo=$true;  Adaptive=$false; DynRes=$false; QualityLevel=5; ShadowQuality=2; ShadowDistance=1000 },
    @{ Name='5_High_CS1Turbo_Adaptive75';Profile='Balanced';       Turbo=$true;  Adaptive=$true;  DynRes=$false; QualityLevel=5; ShadowQuality=2; ShadowDistance=1000 }
)

try {
    foreach ($s in $scenarios) {
        Write-Output ""
        Write-Output "================================================================"
        Write-Output "  SCENARIO: $($s.Name)"
        Write-Output "================================================================"
        $params = @{
            ScenarioName = $s.Name
            Profile = $s.Profile
            TurboEnabled = $s.Turbo
            AdaptiveEnabled = $s.Adaptive
            DynamicResEnabled = $s.DynRes
            TargetFps = 75
            Iterations = $Iterations
            WarmupSec = $WarmupSec
            MeasureSec = $MeasureSec
            QualityLevel = $s.QualityLevel
            ShadowQuality = $s.ShadowQuality
            ShadowDistance = $s.ShadowDistance
            SaveTitle = $SaveTitle
        }
        if ($UseSteamLaunch) { $params['UseSteamLaunch'] = $true }
        & $benchScript @params
        Start-Sleep -Seconds 5
    }
} finally {
    if (Test-Path $gsBackup) {
        Copy-Item $gsBackup $gsPath -Force
        Write-Output "Restored original gameSettings.cgs"
    }
    if ($hashBefore -and (Test-Path $savePath)) {
        $hashAfter = (Get-FileHash $savePath -Algorithm SHA256).Hash
        Write-Output "Save SHA256 AFTER:  $hashAfter (MATCH=$($hashBefore -eq $hashAfter))"
    }
}

Write-Output ""
Write-Output "Generating HTML Dashboard from real exported CSVs..."
& $dashScript
