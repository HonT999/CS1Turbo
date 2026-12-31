# Safe single-launch live verification & instant rollback script for CS1 Turbo v1.2.4 RC.
# Default (no flags) = strictly read-only preflight check.
# NEVER launches Cities.exe, NEVER pushes/publishes, NEVER modifies saves.
param(
    [switch]$Deploy,
    [switch]$VerifyLog,
    [switch]$Rollback,
    [switch]$RestoreConfig
)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$local = Join-Path $env:LOCALAPPDATA 'Colossal Order\Cities_Skylines'
$game = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines'
$localMods = Join-Path $local 'Addons\Mods'
$workshopRoot = 'C:\Program Files (x86)\Steam\steamapps\workshop\content\255710'
$workshopDll = Join-Path $workshopRoot '3864345967\CS1Turbo.dll'

$liveDll = Join-Path $localMods 'CS1Turbo\CS1Turbo.dll'
$liveCfg = Join-Path $local 'CS1Turbo\CS1Turbo_Config.xml'
$liveLog = Join-Path $local 'CS1Turbo\CS1Turbo.log'
$exportDir = Join-Path $local 'CS1Turbo\exports'
$rcDll = Join-Path $root 'build\clean-124\off\CS1Turbo.dll'
$backupDir = Join-Path $root 'build\backup\rc124_rollback_v123'
$manifestPath = Join-Path $backupDir 'manifest.json'
$sessionPath = Join-Path $backupDir 'session_start.json'

$stableHash = '693C373D74723C83581291A95BA53D5A40D2F63A5FE409F2122468DD1C698EEE'
$rcHash = 'EB2D16DE89B08C3083FC7EC2229B30FA015EEB1F3C435152D0F80FD373EE961C'

$backupFiles = @(
    $liveDll,
    $liveCfg,
    (Join-Path $local 'gameSettings.cgs'),
    (Join-Path $local 'userGameState.cgs'),
    (Join-Path $env:LOCALAPPDATA 'Lossless Scaling\Settings.xml'),
    (Join-Path $game 'WatchItConfig.xml')
)

$preservedSaves = @(
    (Join-Path $local 'Saves\AutoSave.crp'),
    (Join-Path $local 'Saves\CS1Turbo_Bench_Copy.crp')
)

$targetMods = @(
    @{ Name='FPS Booster'; Pattern='FPS_?Booster|2105755179' }
    @{ Name='Render It!'; Pattern='RenderIt(?!Plus)' }
    @{ Name='Render It! Plus'; Pattern='RenderItPlus' }
    @{ Name='Visibility Control'; Pattern='VisibilityControl' }
    @{ Name='Prop Control'; Pattern='PropControl|AdaptivePropVisibility' }
    @{ Name='ULOD / ULOD Updated'; Pattern='TrueLodToggler|UltimateLevelOfDetail|\bULOD\b' }
    @{ Name='ACME'; Pattern='\bACME\b|2778750497' }
    @{ Name='Dynamic Resolution'; Pattern='DynamicResolution|812713438|406629464' }
    @{ Name='Theme Mixer 2.5'; Pattern='ThemeMixer' }
    @{ Name='Light and Shade'; Pattern='LightAndShade|RealLight' }
    @{ Name='MOREFPS'; Pattern='MoreFPS|CullingIntelligente' }
    @{ Name='MultiCoreSimBoost'; Pattern='MultiCoreSimulationBoost|Watki|3850568136' }
)

function Get-Sha([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }

function Get-InstalledModInventory {
    $names = [Collections.Generic.List[string]]::new()
    if (Test-Path -LiteralPath $localMods) {
        Get-ChildItem -LiteralPath $localMods -Recurse -Filter '*.dll' -Depth 2 -ErrorAction SilentlyContinue |
            ForEach-Object { $names.Add("LOCAL:$($_.Directory.Name)\$($_.Name)") }
    }
    if (Test-Path -LiteralPath $workshopRoot) {
        Get-ChildItem -LiteralPath $workshopRoot -Recurse -Filter '*.dll' -Depth 2 -ErrorAction SilentlyContinue |
            ForEach-Object { $names.Add("WS:$($_.Directory.Name)\$($_.Name)") }
    }
    $results = @()
    foreach ($t in $targetMods) {
        $matches = @($names | Where-Object { $_ -match $t.Pattern })
        $results += [pscustomobject]@{
            Mod = $t.Name
            Installed = ($matches.Count -gt 0)
            Source = if ($matches.Count -gt 0) { $matches -join ', ' } else { 'not installed (offline-verified only / live-unverified)' }
        }
    }
    return $results
}

function Show-Inventory {
    Write-Host ''
    Write-Host '=== External Mod Inventory (local + Workshop) ===' -ForegroundColor Cyan
    foreach ($row in (Get-InstalledModInventory)) {
        $status = if ($row.Installed) { '[INSTALLED - live-testable]' } else { '[NOT INSTALLED - live-unverified]' }
        Write-Host ("  {0,-22} {1}  {2}" -f $row.Mod, $status, $row.Source)
    }
}

function Assert-SafeEnvironment([bool]$requireClosedGame) {
    if ($requireClosedGame -and (Get-Process Cities -ErrorAction SilentlyContinue)) {
        throw 'Cities.exe is running. Close the game first.'
    }
    if (-not (Test-Path -LiteralPath $rcDll)) {
        throw "RC DLL missing: $rcDll. Build first with: scripts\build.ps1 -Isolated"
    }
    $actualRc = Get-Sha $rcDll
    if ($actualRc -ne $rcHash) {
        throw "RC DLL hash mismatch: expected $rcHash, got $actualRc"
    }
    $localDlls = @(Get-ChildItem -LiteralPath $localMods -Filter 'CS1Turbo.dll' -File -Recurse)
    if ($localDlls.Count -ne 1 -or $localDlls[0].FullName -ne $liveDll) {
        throw "Ambiguous local CS1Turbo.dll installation ($($localDlls.Count) found). Keep only one local copy."
    }
    if (Test-Path -LiteralPath $workshopDll) {
        Write-Warning 'Workshop copy (3864345967\CS1Turbo.dll) exists on disk. Keep -noWorkshop in Steam Launch Options during local test!'
    }
}

function Verify-SavedHashes {
    if (-not (Test-Path -LiteralPath $manifestPath)) { return }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($null -eq $manifest.Saves) { return }
    foreach ($s in $manifest.Saves) {
        if (Test-Path -LiteralPath $s.Source -PathType Leaf) {
            $now = Get-Sha $s.Source
            if ($now -ne $s.SHA256) {
                Write-Warning "Save file changed since deploy: $($s.Source)"
            } else {
                Write-Host "  Save intact: $(Split-Path -Leaf $s.Source)" -ForegroundColor Green
            }
        }
    }
}

$modes = @($Deploy, $VerifyLog, $Rollback) | Where-Object { $_ }
if ($modes.Count -gt 1) {
    throw 'Specify only one of -Deploy, -VerifyLog, or -Rollback.'
}

Assert-SafeEnvironment ([bool]($Deploy -or $Rollback))

$currentHash = Get-Sha $liveDll
$currentVer = (Get-Item -LiteralPath $liveDll).VersionInfo.FileVersion
Write-Host "Live DLL: $currentVer ($($currentHash.Substring(0,16))...)"
Write-Host "RC DLL:   1.2.4.0 ($($rcHash.Substring(0,16))...) [isolated build, no diagnostics]"
Write-Host "Backup:   $backupDir (exists=$(Test-Path -LiteralPath $manifestPath))"

if (-not $Deploy -and -not $VerifyLog -and -not $Rollback) {
    Show-Inventory
    Write-Host ''
    Write-Host 'Read-only preflight OK. Nothing was modified.' -ForegroundColor Green
    Write-Host 'Next steps:'
    Write-Host '  1) Deploy RC:  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\LiveTest124RC.ps1 -Deploy'
    Write-Host '  2) Launch CS1 once (with -noWorkshop), run the ~3 min checklist, exit cleanly.'
    Write-Host '  3) Verify log: powershell -NoProfile -ExecutionPolicy Bypass -File scripts\LiveTest124RC.ps1 -VerifyLog'
    Write-Host '  4) Rollback:   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\LiveTest124RC.ps1 -Rollback -RestoreConfig'
    return
}

if ($Deploy) {
    if ($currentHash -eq $rcHash) {
        Write-Host 'v1.2.4.0 RC is already deployed.' -ForegroundColor Green
    } elseif ($currentHash -ne $stableHash) {
        throw "Unexpected live DLL hash ($currentHash). Expected stable v1.2.3 ($stableHash)."
    } else {
        # Create verified v1.2.3 backup (never overwrite an existing verified backup).
        $backupDll = Join-Path $backupDir 'CS1Turbo.dll'
        if (-not (Test-Path -LiteralPath $backupDll) -or (Get-Sha $backupDll) -ne $stableHash) {
            New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
            $backed = @()
            foreach ($p in $backupFiles) {
                if (Test-Path -LiteralPath $p -PathType Leaf) {
                    $leaf = Split-Path -Leaf $p
                    $dst = Join-Path $backupDir $leaf
                    $h = Get-Sha $p
                    Copy-Item -LiteralPath $p -Destination $dst -Force
                    if ((Get-Sha $dst) -ne $h) { throw "Backup verification failed for $leaf" }
                    $backed += [pscustomobject]@{ Source = $p; Backup = $dst; SHA256 = $h }
                }
            }
            $saves = @()
            foreach ($p in $preservedSaves) {
                if (Test-Path -LiteralPath $p -PathType Leaf) {
                    $saves += [pscustomobject]@{ Source = $p; SHA256 = (Get-Sha $p) }
                }
            }
            [pscustomobject]@{
                CreatedUtc = [DateTime]::UtcNow.ToString('o')
                Files = $backed
                Saves = $saves
            } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $manifestPath -Encoding UTF8
            Write-Host "Verified backup created: $backupDir ($($backed.Count) files, $($saves.Count) save hashes)." -ForegroundColor Green
        } else {
            Write-Host "Verified v1.2.3 backup already exists: $backupDir"
        }

        Copy-Item -LiteralPath $rcDll -Destination $liveDll -Force
        if ((Get-Sha $liveDll) -ne $rcHash) { throw 'Post-deploy RC DLL hash mismatch!' }
        Write-Host 'DEPLOY OK: v1.2.4.0 RC installed (original CS1Turbo_Config.xml and saves untouched).' -ForegroundColor Green
    }

    $logLen = if (Test-Path -LiteralPath $liveLog) { (Get-Item -LiteralPath $liveLog).Length } else { 0 }
    [pscustomobject]@{
        StartedUtc = [DateTime]::UtcNow.ToString('o')
        LogStartOffset = $logLen
    } | ConvertTo-Json | Set-Content -LiteralPath $sessionPath -Encoding UTF8

    Show-Inventory
    Write-Host ''
    Write-Host '=== Shortest Single-Launch Test Checklist (~3 min) ===' -ForegroundColor Yellow
    Write-Host '  1. Launch Cities: Skylines (with -noWorkshop) and load your test city.'
    Write-Host '  2. Open F9 overlay + F10 panel:'
    Write-Host '     - Verify FPS Booster shows [detected - compatible].'
    Write-Host '     - Verify "External ownership: none; FPS Booster compatible".'
    Write-Host '  3. Switch all 5 presets: Balanced -> MaxQual -> MaxPerf -> Custom -> Vanilla -> MaxQual.'
    Write-Host '     - MaxQual: full shadows/reflections/vegetation/post-FX kept.'
    Write-Host '     - MaxPerf: VRAM Saver, Dynamic Resolution & High Priority stay OFF.'
    Write-Host '     - Near/mid zoom: close props, decals & surfaces stay visible.'
    Write-Host '  4. Simulate external ownership (manual Compat toggles in F10 panel):'
    Write-Host '     - Enable Render It!, Visibility Control, ACME, Dynamic Resolution toggles.'
    Write-Host '     - Verify Visual Realism shows [hands-off], DynRes shows "Ext", title switches to (Ctrl+Shift+Y).'
    Write-Host '     - Turn those manual Compat toggles back OFF.'
    Write-Host '  5. Switch to MaxQual, hold camera steady 10-15s, click "Export JSON".'
    Write-Host '  6. Change one Custom value (e.g. TargetFps or PropCullDistance), click "Save Config & Apply",'
    Write-Host '     then click "Full Rollback to Vanilla" and exit the game cleanly.'
    Write-Host '  7. Run: powershell -NoProfile -ExecutionPolicy Bypass -File scripts\LiveTest124RC.ps1 -VerifyLog'
    Write-Host '  8. Restore stable v1.2.3: powershell -NoProfile -ExecutionPolicy Bypass -File scripts\LiveTest124RC.ps1 -Rollback -RestoreConfig'
    return
}

if ($VerifyLog) {
    Write-Host ''
    Write-Host '=== Verifying v1.2.4 RC Live Session ===' -ForegroundColor Cyan
    $offset = 0
    $startedUtc = [DateTime]::MinValue
    if (Test-Path -LiteralPath $sessionPath) {
        $sess = Get-Content -LiteralPath $sessionPath -Raw | ConvertFrom-Json
        $offset = [int64]$sess.LogStartOffset
        $startedUtc = [DateTime]::Parse($sess.StartedUtc).ToUniversalTime()
    }

    if (Test-Path -LiteralPath $liveLog) {
        $fs = [IO.File]::Open($liveLog, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            if ($offset -gt $fs.Length) { $offset = 0 }
            [void]$fs.Seek($offset, [IO.SeekOrigin]::Begin)
            $sr = New-Object IO.StreamReader($fs)
            $slice = $sr.ReadToEnd()
        } finally { $fs.Dispose() }

        $errors = @($slice -split "`r?`n" | Where-Object { $_ -match 'ERROR \[|WATCHDOG TRIPPED' })
        $compatLines = @($slice -split "`r?`n" | Where-Object { $_ -match 'Compatibility mods detected:|External ownership:' })
        $rollbackLines = @($slice -split "`r?`n" | Where-Object { $_ -match 'Full Rollback to Vanilla' })

        Write-Host ("  New log bytes read:   {0}" -f $slice.Length)
        Write-Host ("  Errors / Watchdog:    {0}" -f $errors.Count) -ForegroundColor ($(if ($errors.Count -eq 0) { 'Green' } else { 'Red' }))
        if ($errors.Count -gt 0) { $errors | Select-Object -First 10 | ForEach-Object { Write-Host "    $_" -ForegroundColor Red } }
        Write-Host ("  Rollback entries:     {0}" -f $rollbackLines.Count)
        if ($compatLines.Count -gt 0) {
            $compatLines | ForEach-Object { Write-Host "  Log: $_" }
        } else {
            Write-Warning 'No compatibility detection lines found in new log slice.'
        }
    } else {
        Write-Warning "CS1Turbo.log not found: $liveLog"
    }

    if (Test-Path -LiteralPath $liveCfg) {
        [xml]$x = Get-Content -LiteralPath $liveCfg -Raw
        $c = $x.TurboConfig
        Write-Host ("  ConfigVersion={0}, Profile={1}, Enabled={2}, VRAM={3}, DynRes={4}, HighPrio={5}" -f `
            $c.ConfigVersion, $c.Profile, $c.Enabled, $c.EnableVramSaver, $c.EnableDynamicResolution, $c.EnableHighProcessPriority)
    }

    if (Test-Path -LiteralPath $exportDir) {
        $snaps = @(Get-ChildItem -LiteralPath $exportDir -Filter 'cs1turbo_snapshot_*.json' |
            Where-Object { $_.LastWriteTimeUtc -ge $startedUtc } |
            Sort-Object LastWriteTimeUtc -Descending)
        if ($snaps.Count -gt 0) {
            Write-Host ''
            Write-Host '=== Exported Snapshots vs v1.2.3 Baseline (68.06 avg / 43.88 1% / 21.97 0.1%) ===' -ForegroundColor Cyan
            foreach ($sn in $snaps) {
                $d = Get-Content -LiteralPath $sn.FullName -Raw | ConvertFrom-Json
                Write-Host ("  {0}: Avg={1} FPS, 1%={2}, 0.1%={3}, FT={4} ms, Shd={5}c/{6}m, Bottleneck={7}" -f `
                    $sn.Name, $d.avg_fps, $d.low_1pct_fps, $d.low_01pct_fps, $d.frame_time_ms, $d.shadow_cascades, $d.shadow_distance, $d.bottleneck)
            }
        }
    }

    Verify-SavedHashes
    Show-Inventory
    return
}

if ($Rollback) {
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        throw "Backup manifest not found: $manifestPath"
    }
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    $dllEntry = $manifest.Files | Where-Object { $_.Source -eq $liveDll } | Select-Object -First 1
    if ($null -eq $dllEntry) { throw 'DLL entry missing from backup manifest.' }
    if ((Get-Sha $dllEntry.Backup) -ne $dllEntry.SHA256) { throw 'Backup DLL integrity check failed!' }
    Copy-Item -LiteralPath $dllEntry.Backup -Destination $liveDll -Force
    if ((Get-Sha $liveDll) -ne $dllEntry.SHA256) { throw 'Restored DLL hash mismatch!' }
    Write-Host "ROLLBACK OK: Restored stable v1.2.3 DLL ($($dllEntry.SHA256.Substring(0,16))...)." -ForegroundColor Green

    if ($RestoreConfig) {
        $cfgEntry = $manifest.Files | Where-Object { $_.Source -eq $liveCfg } | Select-Object -First 1
        if ($null -ne $cfgEntry) {
            if ((Get-Sha $cfgEntry.Backup) -ne $cfgEntry.SHA256) { throw 'Backup config integrity check failed!' }
            Copy-Item -LiteralPath $cfgEntry.Backup -Destination $liveCfg -Force
            Write-Host 'ROLLBACK OK: Restored original CS1Turbo_Config.xml.' -ForegroundColor Green
        }
    }
    Verify-SavedHashes
}
