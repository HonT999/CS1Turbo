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
  - [x] Extend `BenchRequest` (`uiGc`, `fastFrustum`, `treeAtlas`) + `scripts/run_phaseA_benchmarks.ps1` (5 scenarios × 3 iterations × Paused/Active1x; fresh process per scenario, settings backup/restore and AutoSave SHA256 checks).
  - [ ] Run independent code review.
  - [ ] Run live 3-iteration A/B benchmarks in-game — Pending live run.

## Acceptance Criteria

1. Zero regressions when all new Phase A checkboxes are OFF vs `v1.0.2`.
2. Zero crashes, zero save-game modifications, clean level unload/reload.
3. Measurable improvement across **3 repeated runs** in at least one relevant metric (`avg_fps`, `1% low`, `0.1% low`, `gc_kb_s`, or `render_submit_ms`) per enabled feature.
4. Strict license compliance: MIT notices preserved for **MOREFPS**; **zero** copied code from **MultiCoreSimulationBoost**.
5. No Workshop publish or public release until live benchmark verification and explicit user approval.

## 3-Iteration Live Benchmark Results (Do Not Fabricate)

| Scenario | Iter Count | Avg FPS | 1% Low FPS | 0.1% Low FPS | Frame Time (ms) | Render Submit (ms) | GC (KB/s) | Status |
|---|---|---|---|---|---|---|---|---|
| `1_v110_AllNewOff` | 3 | Pending live run | Pending live run | Pending live run | Pending live run | Pending live run | Pending live run | Not yet measured |
| `2_v110_UiGcOnly` | 3 | Pending live run | Pending live run | Pending live run | Pending live run | Pending live run | Pending live run | Not yet measured |
| `3_v110_FastFrustumOnly` | 3 | Pending live run | Pending live run | Pending live run | Pending live run | Pending live run | Pending live run | Not yet measured |
| `4_v110_TreeAtlasOnly` | 3 | Pending live run | Pending live run | Pending live run | Pending live run | Pending live run | Pending live run | Not yet measured |
| `5_v110_AllPhaseA` | 3 | Pending live run | Pending live run | Pending live run | Pending live run | Pending live run | Pending live run | Not yet measured |
