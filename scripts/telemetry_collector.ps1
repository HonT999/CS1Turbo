param(
    [string]$OutFile = "$env:LOCALAPPDATA\Colossal Order\Cities_Skylines\CS1Turbo\hw_telemetry.txt",
    [int]$IntervalMs = 1000,
    [string]$ProcessName = "Cities"
)
$dir = Split-Path -Parent $OutFile
if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }

Write-Output "Telemetry collector writing to $OutFile every ${IntervalMs}ms (waiting for $ProcessName)..."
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
        $gpuEng = Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -ErrorAction SilentlyContinue
        if ($proc) {
            $pidTag = "pid_$($proc.Id)_"
            foreach ($g in $gpuEng) {
                if ($g.Name -like "$pidTag*engtype_3D*") {
                    if ([double]$g.UtilizationPercentage -gt $gpuPct) { $gpuPct = [double]$g.UtilizationPercentage }
                }
            }
        } else {
            foreach ($g in $gpuEng) {
                if ($g.Name -like "*engtype_3D*" -and [double]$g.UtilizationPercentage -gt $gpuPct) {
                    $gpuPct = [double]$g.UtilizationPercentage
                }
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
        $line = [string]::Format($inv, "{0:F1},{1:F1},{2:F1},{3:F1},{4:F1}", $cpuTotal, $cpuMax, $gpuPct, $vramDed, $vramShared)
        [System.IO.File]::WriteAllText($OutFile, $line)
    } catch { }
    Start-Sleep -Milliseconds $IntervalMs
}
