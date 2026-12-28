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
  - [ ] Complete live verification: Run 1 measured below; Run 2 interrupted by the incident below; checkpoint comparison pending.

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

## Run 2 — Partial Results (interrupted, 2026-12-28)

Results supplied from Run 2; no measurements were rerun for v1.1.1. These partial aggregates do not establish feature stability or satisfy the three-run acceptance criteria. Unreported metrics remain unknown.

| Scenario | Avg FPS | 1% Low FPS | Rnd (ms) | Sim (ms) | Tick (steps/s) | WS (MB) | Status |
|---|---|---|---|---|---|---|---|
| `1_v110_AllNewOff` | 50.67 | 31.71 | 4.22 | 1.93 | 60 | 8283 | Partial Run 2 result |
| `2_v110_FastFrustumOnly` | 50.26 | 28.03 | 4.56 | Not supplied | Not supplied | 9492 | Partial; lower FPS/1% low and higher render time than control |
| `3_v110_UiGc_TreeAtlas` | 49.67 | 28.56 | 4.36 | Not supplied | Not supplied | 9569 | Partial; lower FPS/1% low than control |
| `4_v110_AllPhaseA` | 53.04 | Not supplied | Not supplied | Not supplied | Not supplied | Not supplied | Average of 5 pre-BSOD samples only; incomplete |
| `5_v110_TreeAtlas_3x` / `6_v110_Baseline_3x` | Not supplied | Not supplied | Not supplied | Not supplied | Not supplied | Not supplied | No results supplied after interruption |

The matched `v1.0.2-checkpoint` (`15226b5`) comparison remains pending. Live verification is incomplete; no automatic benchmark or game launch is part of the safety redesign.

## BSOD Incident — 2026-12-28

Reported incident details: bugchecks `0x154` and `0x0A`, with `fse.sys` (Microsoft Flow Steering Engine, version `10.0.22621.5415`); two subsequent boot BSODs occurred without CS1 running. An `MsMpEng` crash and both `AMDRyzenMasterDriverV26` and `AMDRyzenMasterDriverV31` were also reported.

The initial interruption occurred during Run 2, but the available observations do not establish that CS1Turbo caused the BSODs. Boot failures without CS1 running and the driver/service observations must be considered separately. Phase A remains experimental; the pre-BSOD FPS samples are not a successful stability run.

## v1.1.1 Safety Redesign

- Safe Mode defaults to off and survives profile changes except Vanilla. Both F10 and Options expose `Safe Mode (disables experimental patches, restart)` and `Full Rollback to Vanilla`.
- Safe Mode skips UI GC, Fast Frustum and Tree Atlas Harmony installation, disables those runtime paths plus Adaptive Quality and Dynamic Resolution, and keeps GPU settings at captured vanilla values. Once enabled, Safe Mode remains active until restart. Benchmark overrides obey the same safety policy.
- `CS1Turbo_Session.state` in the mod DataDir records the UTC timestamp and `LevelLoaded` label. Level unload, mod disable and application quit remove the sentinel. A leftover sentinel detects an unclean game/mod session; it does not identify a crash cause.
- `CS1Turbo_LastAction.log` holds one overwritten, single-line optimization activation marker without normal log spam. On an unclean restart, the log and F10 warning show the previous action. UI GC, Fast Frustum, Tree Atlas and Dynamic Resolution are disabled in memory for that process; recovery saves config only when one of those persisted flags was enabled.
- Full rollback restores GPU settings, visuals, dynamic-resolution targets, CPU priority and adaptive overrides, selects Vanilla, disables the engine and experimental flags, and saves config. Each subsystem restoration is attempted independently.
- Conservative new-install defaults: High Process Priority off (also MaximumQuality/Balanced; MaximumPerformance or explicit opt-in only), Balanced/default async upload buffer 16 MB, Phase A/Adaptive/Dynamic Resolution off, and Vanilla visual preset. Fast Frustum is explicitly labeled `[Experimental, MIT MOREFPS]`.
- Assembly and file versions are `1.1.1.0`, built with the C# 3.0 / .NET 3.5 compiler. Source/build verification must leave the existing `CS1Turbo_Config.xml` and saves untouched. No game launch, push or publish is part of this change.
