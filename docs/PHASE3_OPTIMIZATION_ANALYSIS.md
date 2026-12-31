# Phase 3 Optimization Analysis & Concrete Next-Step Blueprint

Grounded strictly in `Assembly-CSharp.dll` IL inspection (Unity `5.6.7f1`) and the formally verified 45s Dense Center `TreeInstancer` A/B benchmark (`benchmarks/backup/TreeInstancerAB/a6380bb1f175`, checkpoint `54c94b4`).

## 1. Current Baseline (`TI_ON` in `a6380bb1f175`, RX 6500 XT, `MaximumQuality + CrispNordic`)

- **FPS / Frame Time:** `34.55 FPS` / `28.94 ms` (`+8.4%` vs `31.86 FPS` baseline).
- **GPU Active:** **`19.35 ms`** (target: **`< 18.0 ms`** on RX 6500 XT 4 GB).
- **CPU (`Camera.main`):** `7.46 ms` | `main_thread_cycles_frame`: `101.48 M` | `OsNonMainCpuMs`: `23.90 ms`.
- **Total Real Submissions:** `1,430` (`TreeManager` already solved: `270 -> 15`, `0` fallbacks).
- **VRAM (in-game HUD):** `3,934 MB` dedicated / `345 MB` shared (Day), `3,931 MB` / `345 MB` (Night).

## 2. LOD Tree Visual Residual Check (`a6380bb1f175`)

- **Full-frame pixel parity:** Day `MAD = 2.76` (down from `2.88`), Night `MAD = 1.03`.
- **Verified regions:** `FlowerAvenueLeft` (`69.6,69.8,52.5 -> 69.9,68.7,52.2`), `CherryTopRight` (`95.6,88.1,84.7 -> 96.7,88.8,85.4`), `GreenLODRight` (`77.0,78.9,54.7 -> 77.7,79.3,56.1`), and `GreenLODMidLeft` (`59.1,64.8,60.2 -> 59.8,65.4,61.0`) match vanilla within ~1/255 channel average.
- **Localized residual (`FlowerAvenueCurve`):** `DIFF_ONLY` improved from `ON=(75.0,59.7,54.2)` (`d86a99ae1713`) to `ON=(85.4,66.9,58.3)` vs `OFF=(101.6,84.1,72.6)` — a uniform ~`0.76×` luminance dip without hue shift caused by neighboring billboard shadow casters (`-wNrm * backPush`) overlapping inside a tightly packed curved avenue. Subtle enough that altering `backPush` further risks detaching ground shadows; leave as-is and re-check only during `BenchCombined130.ps1`.

## 3. Root Cause of Remaining Frame Spikes (`Low01` & `P99.9` in `a6380bb1f175`)

1. **Single Mono 2.0 Boehm GC STW Pause (`147.3 ms` `TI_OFF` / `168.7 ms` `TI_ON`):**
   - `UIView.Render excl_max_ms = 138.27 ms` with normal `22.9 ms` GPU — classic stop-the-world GC pause on ~1 GB heap at `~7–8 MB/s` allocation rate (every ~20–25 s).
   - `RenderDiagProfiler` now logs exact `gc_collections` and `top_frame_spikes` per frame in `BenchCombined130.ps1` to confirm directly.
2. **Mid-tier Stutters (`45–61 ms`, `P99` / `P99.9`):**
   - `RenderGroup.Render(Cam)` chunk mesh rebuilds: `17.9–21.7 ms` max (`6.8–7.1 ms` P99).
   - `TreeManager.BeginRendering` 3-pass atlas rebakes (sun/camera rotation delta > 0.1°): `8.9–10.0 ms` max (`4.5–6.6 ms` P99).
   - Occasional synchronized GPU/Present hitches: `33.6 ms` `msGPUActive` and `12.9–15.5 ms` `msInPresentAPI`.

## 4. 4-Way Phase 3 & Next-Optimization Feasibility Matrix

| Candidate | Live `TI_ON` Cost | IL-Verified Key Finding | Est. Gain (GPU / CPU) | Visual Risk & Complexity | Rank |
| --- | --- | --- | --- | --- | :---: |
| **Selective Shadow-Caster** | `4` cascades / `839 m` over `1,430` subs (`Prop` `189` LOD, `Citizen` `93` LOD) | `PropInstance.RenderLod`, `CitizenInstance.RenderLod`, and `PropInstance.RenderInstance` ALL call 7-arg `Graphics.DrawMesh` (`castShadows=true` default!) | **`−1.5 to −3.0 ms` GPU** (`19.35 -> ~16.5–17.8 ms`) / **`−1.0 to −2.0 ms` CPU** | **Very Low** (no custom shaders, no AssetBundle, no VRAM, instant toggle) | **#1** |
| **`BuildingManager` LOD Instancing** | `398` subs (`202` LOD), `4.63 ms` incl (`2.16 ms` excl) | `Building.RenderLod` caps at `m_lodMeshCombined8` → `99` saved draws + `1,428` overflows across `104` prefabs | `−0.5 to −1.2 ms` GPU / `−0.5 to −1.0 ms` CPU | **High** (`_BuildingStates`, night windows `_XYSMap`/`_ACIMap`, height/water maps, `104` prefab buffers) | **#2** |
| **`VehicleManager` LOD Instancing** | `108` subs (`80` LOD), `1.95 ms` excl | `Vehicle.RenderLod` caps at `m_lodMeshCombined16` → `49` saved draws + **`8,572` overflows** across `31` prefabs | `−0.3 to −0.7 ms` GPU / `−0.3 to −0.6 ms` CPU | **Medium** (headlights/brakelights/sirens via `m_lodLightStates`) | **#3** |
| **`NetManager` Overhead** | **`404` subs** (`153` def, `102` lod, **`149` ovl**), `3.11 ms` excl | `NetSegment` (`814` IL) / `NetNode` (`1919` IL) use 2–4 Bezier matrices (unsuitable for simple instancing); `NetLane` (`686` IL) calls `PropInstance`/`TreeInstance`; `149` overlays come from `NetManager.RenderName` | `−0.2 to −0.5 ms` GPU / **`−0.8 to −1.5 ms` CPU** (`NetLane` prop/tree cache + street-name cull) | **Low–Medium** (cache invalidation on road edits; keep zoomed-in street names visible) | **#4** |

## 5. Concrete Blueprint for Recommended Next Step: **Step 3.1 – `SelectiveShadowCaster`**

Why **#1**: Only optimization that directly attacks **`GpuActive 19.35 ms -> < 18.0 ms`** across all 4 shadow cascades (`839 m`) with **zero custom shaders, zero AssetBundles, zero extra VRAM, and reversible Day/Night visual verification**.

- **Opt-in Config (default `false`):**
  - `EnableSelectiveShadowCaster = false` in `TurboConfig` (guarded by `SafeMode`, Full Rollback, and `SafetyGuard`).
- **Exact IL-Verified Harmony Targets (`Assembly-CSharp.dll`):**
  1. `CitizenInstance.RenderLod(CameraInfo, CitizenInfo)` — distant citizen LOD quads (`93` batched draws / `~861` peds) cast invisible 1–2 px shadows across 4 cascades; replace 7-arg `Graphics.DrawMesh` with 9-arg `Graphics.DrawMesh(..., ShadowCastingMode.Off, receiveShadows: true)` *(or `castShadows: false, receiveShadows: true`)*.
  2. `PropInstance.RenderLod(CameraInfo, PropInfo)` — distant/small props (`189` batched draws / `~1,471` props); skip shadow casting when `PropInfo.m_generatedInfo.m_size` max dimension `< threshold` (e.g., `2.5–3.5 m`, tuned by screenshot diff) while keeping tall/large landmark props casting shadows.
  3. `PropInstance.RenderInstance(...)` — decal/flat props (`Custom/Props/Decal/*` or `m_size.y < 0.35 m`); never need shadow-caster passes.
- **Safety & Hot-Path Contract:**
  - Pre-computed per-prefab bit/flag table (zero string compares, zero allocations on hot path: `0 newobj/newarr/box`).
  - Keep `receiveShadows = true` everywhere so objects remain grounded in building/tree shadows.
  - Strictly preserve `MaximumQuality`, Visual Realism Engine, `TreeInstancer`, `BuildingPropsCache`, FPSBooster, and CSM compatibility.
- **Validation Gate:** Short 30s single-launch A/B (`OFF` vs `ON`) on locked Dense Center + Outskirts poses with Day/Night screenshots (`Full MAD` target `< 2.0`), verifying `GpuActive < 18.0 ms` and no missing building/tree/large-prop shadows.

## 6. Verified Single-Launch Combined Benchmark (2935e8f70cc5) — Dense Center & Outskirts PASS

The archived run `benchmarks/backup/CombinedAB/2935e8f70cc5` recorded **`VALID`** and `Cities exit 1`. A single `Cities.exe` launch covered all six phases with a `10s` warmup and `30s` capture per phase, `MaximumQuality + CrispNordic`, and LS OFF. The 1 Hz, 5-column VRAM telemetry worked in every phase.

Each location ran with both optimizations off (`OFF`), then `TreeInstancer` alone (`TI`), then `TreeInstancer` and `BuildingPropsCache` together (`TI_BPC`). The change column compares the combined phase with `OFF`.

### 6.1 Dense Center

| Metric | `DC_OFF` | `DC_TI` | `DC_TI_BPC` | Combined vs OFF |
| --- | ---: | ---: | ---: | ---: |
| **FPS** | **30.62** | **34.15 (+11.5%)** | **35.31** | **+4.69 FPS (+15.3%)** |
| `FrameTimeMs` | 32.66 | 29.28 | 28.32 | −4.34 ms (−13.3%) |
| `GpuActiveMs` | 21.59 | 19.57 | 19.14 | −2.45 ms (−11.3%) |
| `PresentApiMs` | 0.97 | 1.06 | 1.02 | — |
| `P99ms` | 48.79 | 42.49 | 41.16 | −7.63 ms (−15.6%) |
| `P999ms` | 164.81 | 55.13 | 45.08 | — |
| `Over33` | 300 | 135 | 104 | −65.3% |
| `Low1` / `Low01` (FPS) | 15.03 / 6.07 (`gc0=1`) | 17.31 / 8.69 (`gc0=1`) | 23.09 / 21.84 (`gc0=0`) | — |
| `BuildingPropsExclMs` | 3.1460 | 2.4068 | 1.6636 | −47.1% |
| `CameraMainMs` | 9.3659 | 7.6666 | 7.6318 | −18.5% |
| `MainCpuCyclesM` | 113.43 | 102.01 | 99.51 | −12.3% |
| `MainCpuExecMs` | 16.19 | 11.60 | 10.03 | −38.0% |
| `OsNonMainCpuMs` | 36.93 | 27.06 | 24.94 | −32.5% |
| `TreeRealSubmissions` | 271 | 15 | 15 | −94.5% |
| `RealSubmissions` | 1,686 | 1,422 | 1,409 | −277 (−16.4%) |
| `HwVramDedAvgMB` | 3944.4 | 3938.6 | 3930.4 | −14.0 MB |
| `HwVramSharedAvgMB` | 691.2 | 687.7 | 687.9 | — |
| `HwGpu3dAvgPct` | 65.4% | 68.0% | 66.6% | — |

Adding `BuildingPropsCache` to `TreeInstancer` gained **1.16 FPS** over `DC_TI`. The cache recorded 1,093,257 hits, 120 misses, 0 evictions, and 0 mismatches.

### 6.2 Outskirts

| Metric | `OUT_OFF` | `OUT_TI` | `OUT_TI_BPC` | Combined vs OFF |
| --- | ---: | ---: | ---: | ---: |
| **FPS** | **59.04** | **63.82 (+8.1%)** | **63.14** | **+6.9%** |
| `GpuActiveMs` | 11.53 | 10.69 | 10.65 | −7.6% |
| `P99ms` | 25.87 | 24.54 | 23.95 | −7.4% |
| `P999ms` | 31.63 | 35.32 | 28.76 | — |
| `BuildingPropsExclMs` | 0.8427 | 0.6345 | 0.4193 | −50.2% |
| `TreeRealSubmissions` | 95 | 7 | 7 | −92.6% |
| `RealSubmissions` | 570 | 479 | 475 | −95 (−16.7%) |
| `HwVramDedAvgMB` | 3910.9 | 3912.3 | 3874.2 | −36.7 MB |

The **0.68 FPS drop** from `OUT_TI` to `OUT_TI_BPC` was due to one 142.1 ms Boehm GC pause in the combined phase. `OUT_TI` had no collections. Excluding GC frames, the maximum frame time fell from 35.93 to 28.20 ms. The cache recorded 523,509 hits, 27 misses, 0 evictions, and 0 mismatches.

### 6.3 Direct spike proof

Across all six phases, `top_frame_spikes` and `gc_collections` showed a one-to-one match between the four 140–186 ms spikes and Mono Boehm stop-the-world GC pauses. Each spike had `gc0_delta=1`. The allocation rate was approximately 10 MB/s on a 1.1–1.4 GB heap.

| Phase | Frame | Frame time | `gc0_delta` |
| --- | ---: | ---: | ---: |
| `DC_OFF` | f663 | 174.344 ms | 1 |
| `DC_TI` | f616 | 186.479 ms | 1 |
| `OUT_OFF` | f949 | 140.265 ms | 1 |
| `OUT_TI_BPC` | f1683 | 142.104 ms | 1 |

The two GC-free phases peaked at 46.757 ms in `DC_TI_BPC` (`Low01` 21.84 FPS) and 35.929 ms in `OUT_TI` (`Low01` 27.42 FPS). Secondary non-GC stutters (28–73 ms) traced to `RenderGroup.Render(Cam)` (7.6–25.0 ms) and `TreeManager.BeginRendering` (10.7 ms).

### 6.4 Visual check and conclusion

`VisualDiff(day=7.18, night=5.79)` reflects changes in the running simulation. Inspection of `DC_OFF_day.png` (29/01/2037, population 15,139) and `DC_TI_BPC_day.png` (08/02/2037, population 15,177) confirmed that 10 in-game days elapsed. A building gained construction scaffolding as it leveled up, and cars and clouds moved. No props or trees were missing or corrupted.

**Both locations passed.** Step 2.1 (`BuildingPropsCache`) and Step 2.2 (`TreeInstancer`) stack cleanly. Together they raised Dense Center FPS by **15.3%** and reduced dedicated VRAM use by **14–37 MB** across the two locations. Outskirts FPS improved by **6.9–8.1%** over `OFF`, with the combined phase at +6.9% and `TI` alone at +8.1%. Dense Center `GpuActive = 19.14 ms` remains the primary bottleneck. The next step is **Step 3.1 – `SelectiveShadowCaster`**, targeting GPU Active **`< 18.0 ms`**.
