# CS1 Turbo — `v1.2.3-clean` Release Candidate Summary

**Status:** Release Candidate (deployed locally for normal gameplay testing; **not** merged to `main`, **not** pushed, **not** published).

- **Version:** `1.2.3.0` (`AssemblyVersion` / `AssemblyFileVersion`)
- **Branch / Tag:** `v1.2-clean` / `v1.2.3-clean`
- **Deployed Local DLL SHA256:** `693C373D74723C83581291A95BA53D5A40D2F63A5FE409F2122468DD1C698EEE` (`124 KB`)
- **Rollback Script:** `scripts\Deploy123RC.ps1 -Rollback` (backup of stable `v1.1.1` + configs in `benchmarks\backup\rc123_rollback_v111\`)
- **Stable Baseline:** `main` (`be5f02b`, `v1.1.1`, SHA256 `69CA22D2555082FB27212F9BBA430765F3B83B083A2C49FDFBEFE1DC7D9CACD5`)

---

## 1. Changelog (`v1.1.1` → `v1.2.3-clean` RC)

### Safety & Reliability (`v1.2.0-clean`)
- **Transactional `RenderTexture` ownership (`DynamicResolution.cs`):** creates and attaches the new RT before releasing the old one, verifies `Create()`, releases safely on failure, refuses to overwrite foreign camera targets, and checks `_rt.IsCreated()`.
- **Isolated shutdown & unpatch (`Mod.cs`):** adds `RuntimeEnabled` guard, disables host `GameObject` immediately before deferred `Destroy`, runs each subsystem restoration independently (`RestoreSession`), and unpatches Harmony even after partial installation.
- **Strict legacy telemetry validation (`Profiler.cs`):** keeps the 5-column `hw_telemetry.txt` format (`cpuTotal,cpuMaxCore,gpu3d,vramDedMB,vramSharedMB`), rejects stale files using mtime (`max(5 s, 3× interval)`), rejects malformed/out-of-range values, and avoids misreading non-legacy formats.
- **Clearer overlay labels (`TurboOverlay.cs`):** `Rnd` → `Cam`, `GC` → `Heap+`.

### Verified GC & Allocation Reductions (`v1.2.1-clean` — integrated into standard build in `v1.2.3`)
- **Zero-alloc live percentiles (`Profiler.cs`):** `ComputeInto` reuses `_sortScratch` with `Array.Sort(arr, 0, count)` instead of allocating a fresh `float[]` every 500 ms. One-off exports (`ComputePercentiles`) still use an isolated buffer.
- **Allocation-free per-frame dispatch (`GpuOptimizer.cs`, `VisualEnhancer.cs`):** removed closure/delegate allocations from `UpdatePerFrame` → `ApplyFrameShadows` and `UpdatePeriodic` → `RefreshLighting` while keeping `SafetyGuard` protection intact.
- *Unchanged by design:* `VisualEnhancer.WriteFloat` (~64 B/s) left untouched to preserve lighting behavior and mod compatibility.

### Overhead Reduction (`v1.2.2-clean`)
- **Win32 `GetProcessMemoryInfo` fast path (`Profiler.cs`):** replaces `Process.Refresh() + WorkingSet64` (`5.84 ms` / `~21.6 KB` alloc per call in microbenchmark) with direct Win32 `GetProcessMemoryInfo` (`0.0002 ms` / `0 B` alloc — **24,903× faster**). Managed `Process.Refresh` remains fallback only.
- **Isolated `OnGUI` component (`Mod.cs`):** moves `OnGUI()` off `CS1TurboBehaviour` onto `CS1TurboGuiBehaviour`, which stays `enabled = false` whenever F9 overlay and F10 panel are closed. `CS1TurboBehaviour` remains always active (hotkeys, optimizations, timers). Cached `System.Action _onPanelChanged` removes per-call delegate allocation.
- **Gated extended polling (`Profiler.cs`):** skips `ReadWorkingSetMB()`, `PollDrawCalls()`, and `PollExternalTelemetry()` when overlay and panel are hidden **and** no benchmark is recording. `PollDrawCalls()` also caches `FastList<IRenderableManager>` and avoids per-poll `SafetyGuard.RunSafe` closure allocation. No background threads added.
- **Benchmark tooling:** fixed Czech decimal-comma parsing (`Parse-Num`) in `Quick121.ps1`, `Quick122.ps1`, `Diag122.ps1`, and zone diagnostics.

### Release Candidate Hygiene (`v1.2.3-clean`)
- Temporary `AllocProfiler` (`ALLOC_DIAG`) removed from `src/` and `scripts/build.ps1`.
- Optional `SPIKE_DIAG` remains strictly compile-gated (`-SpikeDiag`) and **absent** from standard RC builds.
- Experimental Phase A optimizations (`UiGcReduction`, `FastFrustumCull`, `TreeAtlasThrottle`) remain **OFF by default**.
- `EndRenderingImpl`, `BehaviourUpdater`, and vanilla UI pipeline left untouched.

---

## 2. Experiment Log (Successful & Unsuccessful)

Hardware: **Ryzen 5 3600 | RX 6500 XT (4 GB VRAM, PCIe 3.0 ×4) | 32 GB RAM | 1080p 144 Hz | LG 27GL650F | Lossless Scaling LSFG 3.1 Adaptive**.
All raw CSVs, JSON snapshots, and screenshots are preserved under `benchmarks\backup\`.

### A. Version Progression (Native, LS OFF, `MaximumQuality` + `CrispNordic`, High Priority, VRAM Saver OFF)

| Run | Window | Avg FPS | 1% Low | 0.1% Low | P99 | P99.9 | >100 ms | Folder |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| `Stable (v1.1.1)` | 60 s | 59.86 | 39.08 | 17.14 | 20.98 ms | 22.37 ms | 1 | `Quick120\ef223ff1...` |
| `Clean120 (v1.2.0)` | 60 s | 68.03 | 39.67 | 14.94 | 18.56 ms | 21.98 ms | 2 | `Quick120\ebd399bd...` |
| `GC121 (v1.2.1)` | 60 s | 68.89 | 45.59 | 22.66 | 18.30 ms | 20.40 ms | 1 | `Quick120\8b34f2a9...` |
| `V122_NoOverlay` | 60 s | **68.06** | **43.88** | **21.97** | **18.76 ms** | **21.66 ms** | 1 | `Quick120\d80343d5...` |
| `GC121_LS` (with LS) | 60 s | 67.86 | 38.62 | 14.67 | 18.94 ms | 22.86 ms | 2 | `Quick120\99bd7a4b...` |

**Outcome:** **PASS** (`+8.20 FPS`, `+4.80 1% Low`, `+4.83 0.1% Low`, `-2.22 ms P99` vs `v1.1.1`).

### B. Rejected / Unsuccessful Experiments (Not Enabled / Not Implemented)

| Experiment | Result | Verdict | Folder |
|---|---|---|---|
| `V122` vs `V122_PhaseA` (`UiGcReduction + TreeAtlasThrottle`, 120 s) | Heap churn `~8.94` vs `~9.05 MB/s`; Full GC cycle `42.0 s` vs `40.0 s`; >100 ms pauses `133–138` vs `137–150 ms`. Trees visually OK. | **OFF by default** (no GC reduction) | `Quick120\c3ecf769...` / `37e2701d...` |
| `FastFrustumCull` in Dense Center | `34.25 FPS` (`29.20 ms`, `GpuActive 20.38 ms`) vs prior `35.09 FPS` (`28.50 ms`). Compatible with `FPSBooster`, no conflict found. | **OFF by default** (no gain) | `FastFrustumAB\41500cd305ea` |
| `4 vs 2 Shadow Cascades` in Dense Center (zero camera drift, paused) | `36.07 → 37.11 FPS` (**+1.04 FPS**, `-0.78 ms`, `GpuActive 18.89 → 18.14 ms`). Visually nearly identical. | **Not implemented** (`DenseCenterShadowCascades` skipped — gain below threshold) | `ShadowAB\b32a6371cefd` |
| `BuildingLodMultiplier 1.00 → 0.65` in Dense Center | Building Default `-70 %` (`204 → 62`), but only `34.29 → 35.73 FPS` (**+1.44 FPS**, `-1.17 ms`), `1% Low` `0.00`, `P99 +0.52 ms`, visible mid-distance LOD flattening. | **Not implemented** (`DenseCenterLodAssist` skipped) | `BuildingLodAB\d98fdf4f07db` |

### C. Key Diagnostic Findings
- **Full GC Spike Correlation (`CS1Turbo_Spikes.csv`):** All >100 ms frames in `V122` and `V122_PhaseA` coincided with Full GC (`Gen0/1/2 = 1/1/1`, heap dropping `~1371 → ~995 MB` every `~40–42 s`, implying `~9 MB/s` churn).
- **Allocation Profiling (`AllocProfile v2`, `Quick120\9c9dc463...`):**
  - Causal A/B in Paused: `PausedBase = 10,327 KB/s`, disabling 6 `WatchIt.*` panels dropped churn to **`8,493 KB/s` (`-1,834 KB/s`, -17.8 %)**; disabling 4 other UI widgets (`FindIt`/`UUI`/`MoveIt`/`TMPE`) dropped `361 KB/s` (-3.5 %).
  - Simulation thread + `IThreadingExtension` mods: `< 60 KB/s` (< 0.7 %).
  - `CS1TurboBehaviour.Update` 2Hz reading was proven via IL to be a Mono Boehm block-granularity artifact (`WriteFloat` boxes ~64 B/s; all other hot methods have zero direct IL allocations).
- **Outskirts vs Dense Center (`ZoneDiag\c3596e2eb44a`):**
  - `Outskirts`: `68.06 FPS` (`14.69 ms`, `CpuEst 14.18 ms`, `GpuActive 9.93 ms`, `Cam/Rnd 2.97 ms`, `Default = 59`, `Batched = 35,804`).
  - `Center`: `35.09 FPS` (`28.50 ms`, `CpuEst 28.00 ms`, `GpuActive 19.59 ms` / P99 `27.62 ms`, `Cam/Rnd 7.83 ms`, `Default = 534`, `Batched = 108,108`).
  - Both CPU render-submit and GPU active time doubled (~+97 %) with identical `Present` wait (`0.49 ms`) and unchanged VRAM (`3,906 MB` ded / `383 MB` shared).

---

## 3. Known Issues

1. **Pre-existing CS1 teardown crash (`exit=-1073741819` / `0xC0000005`, `exit=-805306369`):**
   - Reproduced identically on stable **`v1.1.1`** (`ExitCheck111`, `Quick120\4087e31a...`).
   - `CS1Turbo_Session.state` is cleanly removed (`False`). Not a `v1.2.x` regression.
2. **~8.5–10 MB/s managed heap churn (~40–42 s Full GC pauses):**
   - Driven primarily by vanilla CS1 / ColossalFramework UI and active UI mods (`WatchItRevisited` ~1.83 MB/s).
3. **Dense city center frame-time ceiling (~35 FPS native in MaxQuality):**
   - Joint CPU render-submit + GPU active cost in Unity 5.6 DX11 on Ryzen 5 3600 + RX 6500 XT. Deeper render-pipeline work is deferred to a future major version.
4. **Workshop duplicate (`3864345967`):**
   - Keep `-noWorkshop` in Steam Launch Options while testing local `v1.2.3-clean` RC so two versions never load simultaneously.

---

## 4. `WatchItConfig.xml` Assessment (Untouched, Backed Up)

- **Verified unit of `RefreshInterval` (from `WatchItRevisited.dll` IL):** `GaugePanel.Update`, `WarningPanel.Update`, and `LimitPanel.Update` accumulate **`Time.deltaTime`** and compare against `ModConfig.get_RefreshInterval()` → unit is **seconds**.
- **Current config (`Cities_Skylines\WatchItConfig.xml`):** `RefreshInterval = 10` (s), `LimitAutoRefresh = true`, `ShowWarningPanel = true`, `WarningAutoOpenClose = true`, `ProblemAutoRefresh = false`, 26 active gauges.
- **Verified backup:** `benchmarks\backup\rc123_rollback_v111\WatchItConfig.xml` (SHA256 `7D39753056BD66B2DFE7969D709DE3258D7ECEA41278AE62A3FA77B5A6B6629F`).
- **Safe optional tweaks (for user to test independently, not yet applied):**
  - Raise `RefreshInterval` from `10` to `30` (or `60`) seconds, and/or
  - Set `LimitAutoRefresh` to `false` (manual refresh only).
  - *(Biggest single allocation spike inside WatchIt is `WarningPanel.RefreshWarnings`, which allocates `List`, `Predicate×2`, and `Func×2` on every refresh.)*
