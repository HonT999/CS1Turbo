param(
    [string]$OutFile = "$env:LOCALAPPDATA\Colossal Order\Cities_Skylines\CS1Turbo\hw_telemetry.txt",
    [int]$IntervalMs = 1000,
    [string]$ProcessName = "Cities",
    [switch]$Extended
)
$dir = Split-Path -Parent $OutFile
if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }

Write-Output "Telemetry collector writing to $OutFile every ${IntervalMs}ms (waiting for $ProcessName, Extended=$($Extended.IsPresent))..."
while ($true) {
    try {
        $proc = Get-Process -Name $ProcessName -ErrorAction SilentlyContinue | Select-Object -First 1
        $cpuAll = Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -ErrorAction SilentlyContinue
        $cpuTotal = 0
        $cpuMax = 0
        foreach ($c in $cpuAll) {
            if ($c.Name -eq '_Total') { $cpuTotal = [double]$c.PercentProcessorTime }
            elseif ([double]$c.PercentProcessorTime -gt $cpuMax) { $cpuMax = [double]$c.PercentProcessorTime }
        }

        $gpuPct = 0.0
        $gpuCopy = 0.0
        $gpuCompute = 0.0
        $adapterCopy = 0.0
        $gpuEng = Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -ErrorAction SilentlyContinue
        if ($proc) {
            $pidTag = "pid_$($proc.Id)_"
            foreach ($g in $gpuEng) {
                $u = [double]$g.UtilizationPercentage
                if ($g.Name -like "*engtype_Copy*" -and $u -gt $adapterCopy) { $adapterCopy = $u }
                if ($g.Name -like "$pidTag*") {
                    if ($g.Name -like "*engtype_3D*" -and $u -gt $gpuPct) { $gpuPct = $u }
                    elseif ($g.Name -like "*engtype_Copy*" -and $u -gt $gpuCopy) { $gpuCopy = $u }
                    elseif ($g.Name -like "*engtype_Compute*" -and $u -gt $gpuCompute) { $gpuCompute = $u }
                }
            }
        } else {
            foreach ($g in $gpuEng) {
                $u = [double]$g.UtilizationPercentage
                if ($g.Name -like "*engtype_3D*" -and $u -gt $gpuPct) { $gpuPct = $u }
                if ($g.Name -like "*engtype_Copy*" -and $u -gt $adapterCopy) { $adapterCopy = $u }
            }
        }

        $vramDed = 0.0
        $vramShared = 0.0
        $gpuMem = Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUAdapterMemory -ErrorAction SilentlyContinue
        foreach ($m in $gpuMem) {
            $d = [double]$m.DedicatedUsage / 1MB
            $s = [double]$m.SharedUsage / 1MB
            if ($d -gt $vramDed) { $vramDed = $d; $vramShared = $s }
        }

        $inv = [System.Globalization.CultureInfo]::InvariantCulture
        if ($Extended) {
            $cLocal = 0.0; $cNonLocal = 0.0; $cDed = 0.0; $cShared = 0.0; $cCommit = 0.0
            if ($proc) {
                $pidTag = "pid_$($proc.Id)_"
                $bestScore = -1.0
                $procMem = Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory -ErrorAction SilentlyContinue
                foreach ($pm in $procMem) {
                    if ($pm.Name -notlike "$pidTag*") { continue }
                    $loc = [double]$pm.LocalUsage / 1MB
                    $ded = [double]$pm.DedicatedUsage / 1MB
                    $score = $loc + $ded
                    if ($score -gt $bestScore) {
                        $bestScore = $score
                        $cLocal = $loc
                        $cNonLocal = [double]$pm.NonLocalUsage / 1MB
                        $cDed = $ded
                        $cShared = [double]$pm.SharedUsage / 1MB
                        $cCommit = [double]$pm.TotalCommitted / 1MB
                    }
                }
            }
            $line = [string]::Format($inv, "{0:F1},{1:F1},{2:F1},{3:F1},{4:F1},{5:F1},{6:F1},{7:F1},{8:F1},{9:F1},{10:F1},{11:F1},{12:F1}",
                $cpuTotal, $cpuMax, $gpuPct, $gpuCopy, $gpuCompute, $adapterCopy,
                $vramDed, $vramShared, $cLocal, $cNonLocal, $cDed, $cShared, $cCommit)
        } else {
            $line = [string]::Format($inv, "{0:F1},{1:F1},{2:F1},{3:F1},{4:F1}", $cpuTotal, $cpuMax, $gpuPct, $vramDed, $vramShared)
        }
        [System.IO.File]::WriteAllText($OutFile, $line)
    } catch { }
    Start-Sleep -Milliseconds $IntervalMs
}
