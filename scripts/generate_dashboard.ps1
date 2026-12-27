param(
    [string]$ExportsDir = "$env:LOCALAPPDATA\Colossal Order\Cities_Skylines\CS1Turbo\exports",
    [string]$OutHtml = "C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo\benchmarks\CS1Turbo_Benchmark_Dashboard.html"
)
$ErrorActionPreference = 'Stop'

$csvFiles = @()
if (Test-Path $ExportsDir) {
    $csvFiles = @(Get-ChildItem $ExportsDir -Filter 'bench_*.csv' | Sort-Object LastWriteTime)
}

$rows = @()
foreach ($f in $csvFiles) {
    $imported = Import-Csv $f.FullName
    foreach ($r in $imported) {
        $rows += $r
    }
}

$outDir = Split-Path -Parent $OutHtml
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }

$inv = [System.Globalization.CultureInfo]::InvariantCulture
$nowStr = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")

# Aggregate by scenario + phase (ONLY real measured data; never fabricate numbers)
$groups = @()
if ($rows.Count -gt 0) {
    $grouped = $rows | Group-Object { "$($_.scenario)||$($_.phase)" } | Sort-Object Name
    foreach ($g in $grouped) {
        $parts = $g.Name -split '\|\|'
        $sc = $parts[0]
        $ph = $parts[1]
        $avgFps = ($g.Group | Measure-Object { [double]::Parse($_.avg_fps, $inv) } -Average).Average
        $low1 = ($g.Group | Measure-Object { [double]::Parse($_.low_1pct_fps, $inv) } -Average).Average
        $low01 = ($g.Group | Measure-Object { [double]::Parse($_.low_01pct_fps, $inv) } -Average).Average
        $ftMs = ($g.Group | Measure-Object { [double]::Parse($_.frame_time_ms, $inv) } -Average).Average
        $simMs = ($g.Group | Measure-Object { [double]::Parse($_.sim_step_ms, $inv) } -Average).Average
        $rndMs = ($g.Group | Measure-Object { [double]::Parse($_.render_submit_ms, $inv) } -Average).Average
        $dc = ($g.Group | Measure-Object { [double]::Parse($_.draw_total, $inv) } -Average).Average
        $cpu = ($g.Group | Measure-Object { [double]::Parse($_.cpu_max_core_pct, $inv) } -Average).Average
        $gpu = ($g.Group | Measure-Object { [double]::Parse($_.gpu_3d_pct, $inv) } -Average).Average
        $vramDed = ($g.Group | Measure-Object { [double]::Parse($_.vram_ded_mb, $inv) } -Average).Average
        $vramShd = ($g.Group | Measure-Object { [double]::Parse($_.vram_shared_mb, $inv) } -Average).Average
        $bn = ($g.Group | Group-Object bottleneck | Sort-Object Count -Descending | Select-Object -First 1).Name
        $groups += [PSCustomObject]@{
            scenario = $sc
            phase = $ph
            runs = $g.Count
            avg_fps = [math]::Round($avgFps, 2)
            low_1pct_fps = [math]::Round($low1, 2)
            low_01pct_fps = [math]::Round($low01, 2)
            frame_time_ms = [math]::Round($ftMs, 2)
            sim_step_ms = [math]::Round($simMs, 2)
            render_submit_ms = [math]::Round($rndMs, 2)
            draw_total = [math]::Round($dc, 0)
            cpu_max_core_pct = [math]::Round($cpu, 1)
            gpu_3d_pct = [math]::Round($gpu, 1)
            vram_ded_mb = [math]::Round($vramDed, 0)
            vram_shared_mb = [math]::Round($vramShd, 0)
            bottleneck = $bn
        }
    }
}

$dataJson = ($groups | ConvertTo-Json -Depth 4)
if (-not $dataJson) { $dataJson = "[]" }
if ($groups.Count -eq 1) { $dataJson = "[$dataJson]" }

$html = @"
<!DOCTYPE html>
<html lang="cs">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>CS1 Turbo — Benchmark Dashboard</title>
<style>
  :root { --bg:#0b1018; --card:#131b28; --border:#243248; --text:#e6edf7; --muted:#93a4bd; --accent:#38bdf8; --good:#34d399; --warn:#fbbf24; --bad:#f87171; }
  * { box-sizing: border-box; font-family: system-ui, -apple-system, Segoe UI, Roboto, sans-serif; }
  body { margin:0; padding:24px; background:var(--bg); color:var(--text); }
  h1 { margin:0 0 6px; font-size:22px; }
  .sub { color:var(--muted); font-size:13px; margin-bottom:20px; }
  .card { background:var(--card); border:1px solid var(--border); border-radius:10px; padding:16px; margin-bottom:16px; }
  .grid { display:grid; grid-template-columns:repeat(auto-fit, minmax(220px, 1fr)); gap:12px; margin-bottom:16px; }
  .kpi { font-size:26px; font-weight:700; color:var(--accent); margin-top:4px; }
  .kpi-lbl { font-size:12px; color:var(--muted); text-transform:uppercase; letter-spacing:0.04em; }
  table { width:100%; border-collapse:collapse; font-size:13px; }
  th, td { padding:8px 10px; border-bottom:1px solid var(--border); text-align:right; }
  th:first-child, td:first-child, th:nth-child(2), td:nth-child(2), th:last-child, td:last-child { text-align:left; }
  th { color:var(--muted); font-weight:600; font-size:12px; }
  .bar-row { display:flex; align-items:center; gap:10px; margin:8px 0; font-size:12px; }
  .bar-lbl { width:230px; flex-shrink:0; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
  .bar-track { flex:1; background:#0d1420; border-radius:6px; height:22px; overflow:hidden; position:relative; }
  .bar-fill { height:100%; border-radius:6px; transition:width .3s; }
  .bar-val { width:90px; text-align:right; font-variant-numeric:tabular-nums; }
  .pill { display:inline-block; padding:2px 8px; border-radius:999px; font-size:11px; background:#1e293b; color:var(--text); }
  .empty { padding:30px; text-align:center; color:var(--muted); line-height:1.6; }
  code { background:#0d1420; padding:2px 6px; border-radius:4px; color:var(--accent); }
  .filters { display:flex; gap:8px; margin-bottom:12px; }
  button { background:#1e293b; color:var(--text); border:1px solid var(--border); border-radius:6px; padding:6px 12px; cursor:pointer; font-size:12px; }
  button.active { background:var(--accent); color:#041018; font-weight:600; border-color:var(--accent); }
</style>
</head>
<body>
  <h1>CS1 Turbo — Benchmark Dashboard</h1>
  <div class="sub">Hardware: Ryzen 5 3600 · RX 6500 XT (4 GB VRAM, PCIe 3.0 x4) · 32 GB DDR4 · Unity 5.6.7f1 DX11 · Vygenerováno: $nowStr</div>
  <div id="app"></div>
<script>
const DATA = $dataJson;
let phaseFilter = 'ALL';

function render() {
  const app = document.getElementById('app');
  if (!DATA || DATA.length === 0) {
    app.innerHTML = '<div class="card empty"><h3>Zatím nejsou k dispozici žádná naměřená benchmark data</h3>' +
      '<p>Tento dashboard zobrazuje výhradně skutečně naměřené výsledky z CS1 (žádné vymyšlené hodnoty).</p>' +
      '<p>1) Zapněte <code>CS1 Turbo Performance Engine</code> v Content Manageru.<br>' +
      '2) Spusťte <code>scripts\\run_all_benchmarks.ps1 -UseSteamLaunch</code> (při běžícím Steamu).<br>' +
      '3) Dashboard se automaticky přegeneruje z reálných CSV v <code>CS1Turbo\\exports\\</code>.</p></div>';
    return;
  }

  const filtered = DATA.filter(d => phaseFilter === 'ALL' || d.phase === phaseFilter);
  const maxFps = Math.max(80, ...filtered.map(d => d.avg_fps));
  const best = filtered.reduce((a, b) => (b.avg_fps > a.avg_fps ? b : a), filtered[0]);
  const worstVram = Math.max(...filtered.map(d => d.vram_shared_mb));
  const minDraw = Math.min(...filtered.map(d => d.draw_total));

  const kpis = '<div class="grid">' +
    '<div class="card"><div class="kpi-lbl">Nejlepší naměřené Avg FPS</div><div class="kpi">' + best.avg_fps.toFixed(1) + '</div><div class="sub" style="margin:4px 0 0">' + best.scenario + ' (' + best.phase + ')</div></div>' +
    '<div class="card"><div class="kpi-lbl">Nejlepší 1% Low</div><div class="kpi" style="color:var(--good)">' + Math.max(...filtered.map(d => d.low_1pct_fps)).toFixed(1) + ' FPS</div></div>' +
    '<div class="card"><div class="kpi-lbl">Nejnižší Draw Calls</div><div class="kpi">' + minDraw + '</div></div>' +
    '<div class="card"><div class="kpi-lbl">Max Shared VRAM (PCIe spill)</div><div class="kpi" style="color:' + (worstVram >= 512 ? 'var(--bad)' : 'var(--good)') + '">' + worstVram + ' MB</div></div>' +
  '</div>';

  const filters = '<div class="filters">' +
    ['ALL', 'Paused', 'Active1x'].map(p => '<button class="' + (phaseFilter===p?'active':'') + '" onclick="phaseFilter=\'' + p + '\';render();">' + p + '</button>').join('') +
  '</div>';

  const bars = filtered.map(d => {
    const pct = Math.min(100, (d.avg_fps / maxFps) * 100);
    const p1 = Math.min(100, (d.low_1pct_fps / maxFps) * 100);
    const col = d.avg_fps >= 70 ? '#34d399' : (d.avg_fps >= 55 ? '#fbbf24' : '#f87171');
    return '<div class="bar-row">' +
      '<div class="bar-lbl" title="' + d.scenario + ' [' + d.phase + ']">' + d.scenario + ' <span class="pill">' + d.phase + '</span></div>' +
      '<div class="bar-track">' +
        '<div class="bar-fill" style="width:' + pct + '%;background:' + col + ';opacity:.85"></div>' +
        '<div style="position:absolute;top:0;bottom:0;left:' + p1 + '%;width:2px;background:#fff" title="1% Low: ' + d.low_1pct_fps + '"></div>' +
      '</div>' +
      '<div class="bar-val"><b>' + d.avg_fps.toFixed(1) + '</b> / ' + d.low_1pct_fps.toFixed(0) + '</div>' +
    '</div>';
  }).join('');

  const tableRows = filtered.map(d => '<tr>' +
    '<td>' + d.scenario + '</td>' +
    '<td><span class="pill">' + d.phase + '</span></td>' +
    '<td>' + d.runs + '</td>' +
    '<td><b>' + d.avg_fps.toFixed(1) + '</b></td>' +
    '<td>' + d.low_1pct_fps.toFixed(1) + '</td>' +
    '<td>' + d.low_01pct_fps.toFixed(1) + '</td>' +
    '<td>' + d.frame_time_ms.toFixed(2) + '</td>' +
    '<td>' + d.sim_step_ms.toFixed(2) + '</td>' +
    '<td>' + d.render_submit_ms.toFixed(2) + '</td>' +
    '<td>' + d.draw_total + '</td>' +
    '<td>' + (d.cpu_max_core_pct >= 0 ? d.cpu_max_core_pct + '%' : 'n/a') + '</td>' +
    '<td>' + (d.gpu_3d_pct >= 0 ? d.gpu_3d_pct + '%' : 'n/a') + '</td>' +
    '<td>' + (d.vram_ded_mb >= 0 ? d.vram_ded_mb + ' / ' + d.vram_shared_mb : 'n/a') + '</td>' +
    '<td>' + d.bottleneck + '</td>' +
  '</tr>').join('');

  app.innerHTML = kpis +
    '<div class="card">' + filters + '<h3 style="margin:0 0 8px;font-size:15px">Avg FPS (bar) &amp; 1% Low (bílá čára)</h3>' + bars + '</div>' +
    '<div class="card" style="overflow-x:auto"><h3 style="margin:0 0 10px;font-size:15px">Souhrnná tabulka (průměry ze skutečných měření)</h3>' +
    '<table><thead><tr><th>Scénář</th><th>Fáze</th><th>Běhy</th><th>Avg FPS</th><th>1% Low</th><th>0.1% Low</th><th>FT (ms)</th><th>Sim (ms)</th><th>Rnd (ms)</th><th>DrawCalls</th><th>CPU Max</th><th>GPU 3D</th><th>VRAM Ded/Shd</th><th>Bottleneck</th></tr></thead>' +
    '<tbody>' + tableRows + '</tbody></table></div>';
}
render();
</script>
</body>
</html>
"@

[System.IO.File]::WriteAllText($OutHtml, $html, [System.Text.Encoding]::UTF8)
Write-Output "Dashboard written to $OutHtml (records=$($rows.Count), groups=$($groups.Count))"
