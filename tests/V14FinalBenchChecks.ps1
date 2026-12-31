# Offline static & preflight verification for scripts\BenchV14Final140.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$benchPath = Join-Path $root 'scripts\BenchV14Final140.ps1'
if (-not (Test-Path -LiteralPath $benchPath)) { throw "Missing benchmark script: $benchPath" }
$src = [IO.File]::ReadAllText($benchPath)

foreach ($pat in 'SNAP_CAMERA_PATH', '[''"]PAUSE[''"]', '[''"]SPEED1[''"]', 'STOP_EXPORT', '-ProcessId', 'START.*-WaitDone') {
    if ($src -match $pat) { throw "Forbidden token pattern '$pat' found in $benchPath" }
}
foreach ($reqTok in '-noWorkshop', '-force-d3d11', 'SET_PAUSED 1', 'SET_SPEED 1', 'SET_PAUSED 0', 'GET_SIM_STATE', 'MQF=', 'RBP=', 'TAT=', 'BDLC=', '--v1_metrics', 'telemetry_collector.ps1', 'FpsNoGc', 'GpuBubbleMs', 'render_loop', 'compute_buffer_pool', 'B03PacingAB', 'ReleaseCheck', 'AllowLosslessScaling') {
    if (-not $src.Contains($reqTok)) { throw "Required token '$reqTok' missing from $benchPath" }
}

powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$benchPath" -SelfTest
if ($LASTEXITCODE -ne 0) { throw 'BenchV14Final140 SelfTest failed' }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$benchPath" -PreflightOnly -Mode DiagAB
if ($LASTEXITCODE -ne 0) { throw 'BenchV14Final140 DiagAB PreflightOnly failed' }
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$benchPath" -PreflightOnly -Mode ReleaseCheck -AllowLosslessScaling
if ($LASTEXITCODE -ne 0) { throw 'BenchV14Final140 ReleaseCheck PreflightOnly failed' }

Write-Host "`nALL v1.4 final benchmark offline checks PASSED." -ForegroundColor Green
