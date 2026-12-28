# CS1 Turbo — Safety Redesign & Phase A Roadmap (`v1.1.1`)

**Baseline Checkpoint:** `v1.0.2-checkpoint` (`15226b5`)  
**Policy:** Every new optimization is **disabled by default**, independently configurable, requires conflict checks + safe fallback, and must pass 3 repeated live in-game benchmark runs before being marked stable.

## Phase A Checklist

- [x] **Step 1 — Foundation (`v1.1.0-step1`)**
  - Create git checkpoint tag `v1.0.2-checkpoint`.
  - Add MIT copyright & attribution for **MOREFPS** (`THIRD_PARTY_NOTICES.md`).
  - Add opt-in Phase A flags (`EnableUiGcReduction`, `EnableFastFrustumCull`, `EnableTreeAtlasThrottle`, all `false` by default) and `CompatMoreFps` / `CompatMcsb` auto-detection.
  - Add UI checkboxes with `(restart)` labels in `TurboPanel.cs`.
- [x] **Step 2 — UI Zero-Alloc GC Reduction (`v1.1.0-step2`, clean-room)**
  - `UIView.ShaderEqual` bounded `InstanceID -> name` cache (zero per-frame `.name` string allocations, cleared on level unload).
  - `UIView.IsEmptyBuffer` pool release guard against leaked empty `UIRenderData` buffers.
  - Optional guarded `UIView.Render` reusable triangle buffer transpiler (safe IL fallback).
  - Auto-disabled when `MultiCoreSimulationBoost` compat is active.
- [x] **Step 3 — Fast Frustum Intersect (`v1.1.0-step3`, MIT `MOREFPS/Source/Inquadratura.cs` adaptation)**
  - Cached 6 frustum planes + shadow offset + bounds per `RenderManager.UpdateCameraInfo`.
  - Main-thread + `this == PreparedCamera` guard (ignores shadow/reflection/secondary cameras).
  - Conservative margin + fallback to vanilla method on doubt / NaN / radius > 4000m.
  - Auto-disabled when `MOREFPS` compat is active.
- [x] **Step 4 — Tree Atlas Redraw Deadzone (`v1.1.0-step4`, clean-room)**
  - `Prefix` + `Finalizer` on `TreeManager.BeginRenderingImpl(CameraInfo)` using `out SavedRotations __state` (exception-safe restoration).
  - Deadzone: `2.0°` sun shadow rotation, `1.0°` camera rotation (when > `0.1°` and < threshold).
  - Auto-disabled when `MultiCoreSimulationBoost` compat is active.
- [ ] **Step 5 — Version `1.1.0.0`, Benchmark Harness & Live Verification**
  - [x] Bump assembly version to `1.1.0.0`.
  - [x] Extend `BenchRequest` (`uiGc`, `fastFrustum`, `treeAtlas`) + `scripts/run_phaseA_benchmarks.ps1` (6 scenarios × 3 iterations × Paused/Active1x or Active3x; 30s per measured phase; fresh process per scenario, settings backup/restore and AutoSave SHA256 checks).
  - [ ] Run independent code review.
  - [ ] Complete release verification: Run 1 recorded below; Run 2 CSV averages verified and resumed scenarios 4–6 completed cleanly (30s × 3 iterations); matched checkpoint comparison and remaining acceptance checks pending.

## Acceptance Criteria

1. Zero regressions when all new Phase A checkboxes are OFF vs `v1.0.2`.
2. Zero crashes, zero save-game modifications, clean level unload/reload.
3. Measurable improvement across **3 repeated runs** in at least one relevant metric (`avg_fps`, `1% low`, `0.1% low`, `gc_kb_s`, or `render_submit_ms`) per enabled feature.
4. Strict license compliance: MIT notices preserved for **MOREFPS**; **zero** copied code from **MultiCoreSimulationBoost**.
5. No Workshop publish or public release until live benchmark verification and explicit user approval.

## Verified Run 1 Measured Results

15k population city; 5 valid samples per scenario. AutoSave SHA256: `66E635635E7F134D9BA4CB122E02D4EA7792292F8492A1090C8BA40FCAD6D719`, **MATCH=True**. **0 crashes/errors**. Results supplied from the verified live Run 1; not rerun during this review. Deltas are relative to `1_v110_AllNewOff`.

| Scenario | Valid samples | Avg FPS | 1% Low FPS | 0.1% Low FPS | FT (ms) | Rnd (ms) | Sim (ms) | GC (KB/s) | Result |
|---|---|---|---|---|---|---|---|---|---|
| `1_v110_AllNewOff` | 5 | 49.35 | 24.82 | 17.79 | 20.27 | 4.26 | 0.40 | 9071 | Baseline |
| `2_v110_UiGcOnly` | 5 | 48.95 (-0.8%) | 29.50 (+18.9%) | 22.39 (+25.9%) | 20.44 | 4.28 | Not supplied | 7713 (-15%) | PASS |
| `3_v110_FastFrustumOnly` | 5 | 48.09 (-2.6%) | 24.99 (+0.7%) | 17.34 (-2.5%) | 20.80 | 4.41 (+0.15ms) | Not supplied | 6678 | REGRESSION - hot-loop `IsCurrent()` |
| `4_v110_TreeAtlasOnly` | 5 | 50.61 (+2.6%) | 30.78 (+24.0%) | 21.93 (+23.3%) | 19.76 | 4.17 (-0.09ms) | Not supplied | 3486 (-62%) | PASS |
| `5_v110_AllPhaseA` | 5 | 47.42 (-3.9%) | 27.20 (+9.6%) | 20.45 (+15.0%) | 21.09 | 4.49 | Not supplied | 6365 | Combined regression; retest in Run 2 |

PASS applies to Run 1 only; feature stability still requires the repeated live verification above.

## Verified Run 2 — 30s / 3 Iterations (2026-12-28)

Recomputed directly from all six Run 2 CSVs matching `bench_*_v110_*_20261228_1*.csv` in `%LOCALAPPDATA%\Colossal Order\Cities_Skylines\CS1Turbo\exports`. Each measured phase lasts 30 seconds; each scenario has three iterations with Paused plus Active1x (scenarios 1–4) or Active3x (scenarios 5–6).

These are equal-weight arithmetic means of the CSV row metrics, computed using decimal arithmetic and rounded only for display to six decimal places. The low-FPS columns average the per-phase low values; they are not percentiles recomputed from pooled frames. FT, Rnd and Sim map to `frame_time_ms`, `render_submit_ms` and `sim_step_ms`; Tick/s maps to `sim_ticks_s`. VRAM shows dedicated + shared means separately in MB.

| Scenario / sample selection | n | Avg FPS | 1% Low FPS | 0.1% Low FPS | FT (ms) | Rnd (ms) | Sim (ms) | Tick/s | GC (KB/s) | WS (MB) | GPU (%) | VRAM Ded + Shared (MB) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `1_v110_AllNewOff` (full) | 6 | 50.670000 | 31.713333 | 20.183333 | 19.741333 | 4.223333 | 1.932667 | 59.995000 | 10854.533333 | 8283.483333 | 38.166667 | 3846.966667 + 354.900000 |
| `2_v110_FastFrustumOnly` (full) | 6 | 50.258333 | 28.025000 | 14.496667 | 19.943500 | 4.561167 | 2.128833 | 59.998333 | 11291.950000 | 9492.316667 | 38.000000 | 3861.350000 + 366.416667 |
| `3_v110_UiGc_TreeAtlas` (full) | 6 | 49.673333 | 28.556667 | 15.080000 | 20.143833 | 4.362167 | 2.028167 | 60.001667 | 12628.500000 | 9568.633333 | 35.666667 | 3825.750000 + 355.000000 |
| `4_v110_AllPhaseA` (raw) | 6 | 39.435000 | 22.008333 | 11.840000 | 34.795667 | 4.352833 | 1.785667 | 60.020000 | 8519.833333 | 9465.916667 | 33.166667 | 3819.583333 + 449.183333 |
| `4_v110_AllPhaseA` (in-focus, iterations 2 and 3) | 4 | 51.090000 | 30.335000 | 15.387500 | 19.577750 | 4.269250 | 1.322500 | 59.970000 | 7917.075000 | 9188.550000 | 37.750000 | 3824.225000 + 440.500000 |
| `5_v110_TreeAtlas_3x` (full) | 6 | 46.066667 | 26.760000 | 18.165000 | 21.868833 | 4.488667 | 6.867000 | 57.258333 | 10052.016667 | 9382.550000 | 36.666667 | 3823.600000 + 407.083333 |
| `5_v110_TreeAtlas_3x` (Active3x-only) | 3 | 45.406667 | 23.266667 | 9.540000 | 22.123000 | 4.624000 | 13.390333 | 54.530000 | 12797.300000 | 9146.100000 | 35.000000 | 3827.566667 + 391.300000 |
| `6_v110_Baseline_3x` (full) | 6 | 47.173333 | 27.160000 | 13.906667 | 21.338500 | 4.508333 | 7.109000 | 56.443333 | 7921.316667 | 9460.216667 | 34.166667 | 3822.283333 + 399.833333 |
| `6_v110_Baseline_3x` (Active3x-only) | 3 | 44.656667 | 22.446667 | 8.543333 | 22.550333 | 4.740667 | 13.796333 | 52.886667 | 7342.266667 | 9238.733333 | 33.000000 | 3825.466667 + 398.466667 |

Scenario 4's raw n=6 includes the unfocused iteration 1: Paused **12.55 FPS** and Active1x **19.70 FPS**. Its in-focus n=4 uses both phases of iterations 2 and 3 only. Full n=6 results for scenarios 5 and 6 include Paused and Active3x; the Active3x-only n=3 rows isolate the requested simulation speed. No samples are silently discarded.

Source CSVs:

- `bench_1_v110_AllNewOff_20261228_114527.csv`
- `bench_2_v110_FastFrustumOnly_20261228_115022.csv`
- `bench_3_v110_UiGc_TreeAtlas_20261228_115520.csv`
- `bench_4_v110_AllPhaseA_20261228_124407.csv`
- `bench_5_v110_TreeAtlas_3x_20261228_124934.csv`
- `bench_6_v110_Baseline_3x_20261228_125452.csv`

### Recovery and live verification

Reported live verification (not rerun during this documentation update): `sfc /scannow` reported **zero integrity violations**. All three resumed scenarios **4–6**, each **30s × 3 iterations** per measured phase, exited cleanly: **0 crashes, 0 BSODs**, `AutoSave.crp` **SHA256 MATCH=True**, and **configs restored**. The CSVs verify the performance averages above; the SFC, exit, save-hash and restoration outcomes are recorded from the supplied live-verification report rather than inferred from CSV metrics. These successful resumed runs do not erase the earlier BSOD incident.

### Feature verdicts

- **TreeAtlasThrottle: PASS** — opt-in, **OFF by default**. Run 1 showed improvements; Run 2 Active3x-only averages are 45.406667 vs 44.656667 FPS and 54.530000 vs 52.886667 Tick/s for TreeAtlas vs baseline. GC allocation is higher in this Run 2 comparison, so the pass does not imply improvement in every metric.
- **UiGcOptimizer: PASS / conditional stutter reduction** — opt-in, **OFF by default**. Run 1's isolated UI GC test improved low FPS and GC allocation. Run 2 scenario 3 combines UI GC with TreeAtlas and does not isolate a UI GC benefit; it has lower low-FPS averages and higher GC allocation than scenario 1.
- **FastFrustumCull: KEEP [Experimental] & OFF by default** — slightly higher Render Submit in the standalone VRAM-bound **RX 6500 XT** test: **4.561167 ms** vs **4.223333 ms** baseline. No standalone performance win established here.
- **v1.1.1 Safety Redesign: VERIFIED IN LIVE RUN** — Safe Mode, unclean-shutdown guard, Full Rollback, and conservative defaults.

The matched `v1.0.2-checkpoint` (`15226b5`) comparison and independent code review remain pending. The feature verdicts above do not mark the entire Phase A release checklist complete or establish every acceptance criterion. No game launch, new live test, push or publish was performed for this documentation update.

## BSOD Incident — 2026-12-28

Reported incident details: bugchecks `0x154` and `0x0A`, with `fse.sys` (Microsoft Flow Steering Engine, version `10.0.22621.5415`); two subsequent boot BSODs occurred without CS1 running. An `MsMpEng` crash and both `AMDRyzenMasterDriverV26` and `AMDRyzenMasterDriverV31` were also reported.

The initial interruption occurred during Run 2, but the available observations do not establish that CS1Turbo caused the BSODs. Boot failures without CS1 running and the driver/service observations must be considered separately. The pre-BSOD FPS samples alone were not a successful stability run. The later clean resumption of scenarios 4–6 is recorded in the verified Run 2 section above; FastFrustumCull remains experimental.

## v1.1.1 Safety Redesign

**VERIFIED IN LIVE RUN:** Safe Mode, unclean-shutdown guard, Full Rollback, and conservative defaults (reported live verification; no game launch during this documentation update).

- Safe Mode defaults to off and survives profile changes except Vanilla. Both F10 and Options expose `Safe Mode (disables experimental patches, restart)` and `Full Rollback to Vanilla`.
- Safe Mode skips UI GC, Fast Frustum and Tree Atlas Harmony installation, disables those runtime paths plus Adaptive Quality and Dynamic Resolution, and keeps GPU settings at captured vanilla values. Once enabled, Safe Mode remains active until restart. Benchmark overrides obey the same safety policy.
- `CS1Turbo_Session.state` in the mod DataDir records the UTC timestamp and `LevelLoaded` label. Level unload, mod disable and application quit remove the sentinel. A leftover sentinel detects an unclean game/mod session; it does not identify a crash cause.
- `CS1Turbo_LastAction.log` holds one overwritten, single-line optimization activation marker without normal log spam. On an unclean restart, the log and F10 warning show the previous action. UI GC, Fast Frustum, Tree Atlas and Dynamic Resolution are disabled in memory for that process; recovery saves config only when one of those persisted flags was enabled.
- Full rollback restores GPU settings, visuals, dynamic-resolution targets, CPU priority and adaptive overrides, selects Vanilla, disables the engine and experimental flags, and saves config. Each subsystem restoration is attempted independently.
- Conservative new-install defaults: High Process Priority off (also MaximumQuality/Balanced; MaximumPerformance or explicit opt-in only), Balanced/default async upload buffer 16 MB, Phase A/Adaptive/Dynamic Resolution off, and Vanilla visual preset. Fast Frustum is explicitly labeled `[Experimental, MIT MOREFPS]`.
- Assembly and file versions are `1.1.1.0`, built with the C# 3.0 / .NET 3.5 compiler. Source/build verification must leave the existing `CS1Turbo_Config.xml` and saves untouched. No game launch, push or publish is part of this change.
