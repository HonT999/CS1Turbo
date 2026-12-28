# CS1 Turbo — Phase A Roadmap (`v1.1.0`)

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
  - [ ] Complete live verification: Run 1 measured below; Run 2 and checkpoint comparison pending.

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

## Run 2 - Pending Live Measurements

30s per measured phase, 3 iterations, 4s minimum warmup per phase. Includes fixed warmup readiness, `sim_ticks_s` counting completed simulation steps, `workingset_mb` Windows fallback, and optimized FastFrustumCull without hot-loop `IsCurrent()`. A thread-local prepared camera preserves vanilla fallback on worker threads. The 3x TreeAtlas scenario has a matching 3x all-new-off control.

| Scenario / comparison | Iterations | Phases | Avg FPS | 1% / 0.1% lows | FT / Rnd / Sim (ms) | GC (KB/s) | sim_ticks_s / workingset_mb | Status |
|---|---|---|---|---|---|---|---|---|
| `1_v110_AllNewOff` | 3 | Paused / Active1x | Pending | Pending | Pending | Pending | Pending | Pending live run |
| `2_v110_FastFrustumOnly` | 3 | Paused / Active1x | Pending | Pending | Pending | Pending | Pending | Pending live run |
| `3_v110_UiGc_TreeAtlas` | 3 | Paused / Active1x | Pending | Pending | Pending | Pending | Pending | Pending live run |
| `4_v110_AllPhaseA` | 3 | Paused / Active1x | Pending | Pending | Pending | Pending | Pending | Pending live run |
| `5_v110_TreeAtlas_3x` | 3 | Paused / Active3x | Pending | Pending | Pending | Pending | Pending | Pending live run |
| `6_v110_Baseline_3x` | 3 | Paused / Active3x | Pending | Pending | Pending | Pending | Pending | Pending live run |
| `v1.0.2-checkpoint` (`15226b5`) vs `1_v110_AllNewOff` | 3 each | Paused / Active1x | Pending | Pending | Pending | Pending | Pending | Separate baseline comparison pending |

The suite runs the six v1.1.0 scenarios. The checkpoint comparison requires a separate matched baseline run and is not performed by this command. No Run 2 results are claimed yet.

With Steam running and Cities.exe closed:

```powershell
powershell -ExecutionPolicy Bypass -File "C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo\scripts\run_phaseA_benchmarks.ps1" -WarmupSec 4 -MeasureSec 30 -Iterations 3 -TimeoutSec 600
```
