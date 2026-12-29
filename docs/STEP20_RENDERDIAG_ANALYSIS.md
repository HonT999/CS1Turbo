# CS1 Turbo v1.3 — Step 2.0 Live `-RenderDiag` Analysis (Dense Center)

> **Capture directory:** `benchmarks/backup/RenderDiag130/0bfa379c1b75/` (local backup; untracked)  
> **Raw exports:** `%LOCALAPPDATA%\Colossal Order\Cities_Skylines\CS1Turbo\exports\renderdiag_Center_Active1x.json`, `renderdiag_Center_Paused.json`  
> **Build:** Isolated `-RenderDiag` DLL (`A1CBA27FFC38B2C45A59381C262B2E5A5431449690991B4B7B47112893CCB36E`); live `v1.2.3 RC` DLL (`693C373D74723C83581291A95BA53D5A40D2F63A5FE409F2122468DD1C698EEE`) and original `CS1Turbo_Config.xml` were restored and verified after capture.  
> **Settings:** `CS1Turbo_Bench_Copy`, `MaximumQuality` + `CrispNordic`, Lossless Scaling OFF, 1080p, `SyncInterval = 0`, `PresentMode = Composed: Flip`, locked Dense Center camera pose.

## 1. Frame & Thread Decomposition

| Metric | `Center_Active1x` (45 s, 1,353 frames) | `Center_Paused` (30 s, 983 frames) |
| --- | ---: | ---: |
| Avg FPS (PresentMon `msBetweenPresents`) | **29.83** | **32.37** |
| Frame time avg / P50 | **33.53 ms** / 32.04 ms | **30.89 ms** / 29.76 ms |
| Frame time P99 / P99.9 / max | 54.04 ms / 160.46 ms / 160.46 ms | 41.35 ms / 146.40 ms / 146.40 ms |
| 1% Low / 0.1% Low | 15.47 FPS / 8.92 FPS | 18.42 FPS / 6.83 FPS |
| `msGPUActive` avg / P50 / P99 / max | **22.80** / 21.60 / 34.15 / 37.69 ms | **21.03** / 20.11 / 30.25 / 32.14 ms |
| GPU busy share (`GpuActive / FrameTime`) | ~68.0% (ceiling ~43.9 FPS) | ~68.1% (ceiling ~47.6 FPS) |
| `msUntilRenderStart` avg | -24.37 ms | -15.26 ms |
| `msUntilRenderComplete` avg / P99 | 9.16 ms / 16.40 ms | 8.64 ms / 15.75 ms |
| `msInPresentAPI` avg / P99 | 0.56 ms / 2.47 ms | 0.49 ms / 0.77 ms |
| Main-Thread CPU exec (`user + kernel`) | **16.73 ms** (16.49 + 0.24) | **12.81 ms** (12.40 + 0.41) |
| Main-Thread blocked/wait time | **16.89 ms** (50.2% of frame) | **18.13 ms** (58.6% of frame) |
| Main-Thread CPU utilization | 49.8% | 41.4% |
| Process all-threads CPU (`ProcAllThreadsCpu`) | **56.64 ms / frame** | **43.01 ms / frame** |
| **Non-main-thread CPU per frame** | **39.91 ms** / 33.53 ms frame | **30.20 ms** / 30.89 ms frame |
| Real Unity submissions (`Def + LOD + Ovl`) | **1,713** (`592 + 963 + 158`) | **1,708** (`589 + 962 + 157`) |
| `m_batchedCalls` (saved instances, NOT DX11 draws) | 30,975 | 30,967 |

### Root Cause Conclusion

Neither the **GPU alone** (`21.03–22.80 ms` = ~44–47.6 FPS ceiling, ~68% active) nor **Main-Thread C# CPU execution alone** (`12.81–16.73 ms`) explains the `30.89–33.53 ms` frame time:

- Even with the simulation completely **paused** (`Center_Paused`), non-main-thread CPU consumes **30.20 ms per 30.89 ms frame** (~1 full CPU core saturated).
- Simultaneously, the Main Thread spends **18.13 ms (58.6%) blocked/waiting** (`Camera.main` takes `9.43 ms` wall, plus `EndRendering` backpressure and a `3.69 ms` `postrender_to_next_update` gap).
- **Primary wall-time limiter:** Unity's **Render Thread (`GfxDeviceWorker`) + DX11 driver command submission saturation** processing `1,708–1,713` real Unity submissions multiplied across shadow cascades and Legacy Deferred passes (`PrePassBase`, `PrePassFinal`, `ShadowCaster`, overlays).
- **Secondary limiter (ceiling):** GPU Active (`21.03–22.80 ms`), which caps pure CPU-side wins at ~44–48 FPS unless shadow/fragment/geometry work is also trimmed.
- **Note on baseline comparison:** This fresh locked camera pose is slightly heavier (`1,713` submissions, `GpuActive 22.80 ms`) than the earlier `v1.2.3` reference pose (`1,647` submissions, `GpuActive 19.59 ms`). `-RenderDiag` Harmony prefix/finalizer hooks also add minor CPU overhead. Do not treat `29.83 vs 35.09 FPS` as a regression of `v1.2.3`.

## 2. Zone Breakdown (Inclusive vs Exclusive, Main Thread Wall Time)

| Zone | Calls/frame (`Active` / `Paused`) | Incl avg ms (`Active` / `Paused`) | Excl avg ms (`Active` / `Paused`) | Excl P99 ms (`Active` / `Paused`) | Incl max ms (`Active` / `Paused`) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `Camera.main(PreCull..Post)` | 1.00 / 1.00 | 9.6030 / 9.4292 | 9.6030 / 9.4292 | 14.3379 / 13.3850 | 31.5241 / 133.0781 |
| `BuildingManager.EndRendering` | 1.00 / 1.00 | 5.8525 / 5.4111 | 2.4336 / 2.3164 | 4.3909 / 3.7619 | 129.0638 / 9.8376 |
| `NetManager.EndRendering` | 1.00 / 1.00 | 3.5104 / 3.2060 | 3.5104 / 3.2060 | 5.8769 / 4.8055 | 11.0130 / 6.2192 |
| `BuildingAI.RenderProps` | 1325.80 / 1328.35 | 3.4188 / 3.0947 | 3.4188 / 3.0947 | 5.5822 / 4.6122 | 126.5088 / 5.6871 |
| `VehicleManager.EndRendering` | 1.00 / 1.00 | 2.1012 / 2.0095 | 2.1012 / 2.0095 | 3.4684 / 3.0243 | 6.6980 / 3.7136 |
| `CitizenManager.EndRendering` | 1.00 / 1.00 | 1.6555 / 1.5680 | 1.6555 / 1.5680 | 2.6368 / 2.3010 | 4.9976 / 3.0076 |
| `UIView.Render` | 1.00 / 1.00 | 1.5265 / 1.4088 | 1.5265 / 1.4088 | 2.4021 / 2.0178 | 4.7339 / 2.7753 |
| `RenderGroup.Render(Cam)` | 1024.76 / 1025.04 | 0.6351 / 0.4142 | 0.6351 / 0.4142 | 7.7860 / 0.5429 | 23.7390 / 0.7660 |
| `TreeManager.EndRendering` | 1.00 / 1.00 | 0.4570 / 0.4266 | 0.4570 / 0.4266 | 0.7189 / 0.6280 | 1.3213 / 0.8258 |
| `PropManager.EndRendering` | 1.00 / 1.00 | 0.3695 / 0.3375 | 0.3695 / 0.3375 | 0.6971 / 0.6120 | 1.1975 / 1.0934 |
| `TerrainManager.EndRendering` | 1.00 / 1.00 | 0.3425 / 0.2872 | 0.3425 / 0.2872 | 0.7102 / 0.4462 | 1.2284 / 0.5919 |
| `TreeManager.BeginRendering` | 1.00 / 1.00 | 0.0691 / 0.0641 | 0.0691 / 0.0641 | 0.1127 / 0.0987 | 0.2121 / 0.1522 |
| `MegaRenderGroup.Render` | 12.01 / 12.01 | 0.0588 / 0.0353 | 0.0588 / 0.0353 | 1.0932 / 0.0548 | 3.3352 / 0.0732 |
| `RenderGroup.Render(Mask)` | 49.04 / 49.05 | 0.0363 / 0.0336 | 0.0363 / 0.0336 | 0.0685 / 0.0593 | 0.1296 / 0.1473 |
| `LightSystem.EndRendering` | 1.00 / 1.00 | 0.0113 / 0.0004 | 0.0113 / 0.0004 | 0.0225 / 0.0009 | 0.0865 / 0.0014 |
| `RenderManager.LateUpdate` | 0.00 / 0.00 | 0.0000 / 0.0000 | 0.0000 / 0.0000 | 0.0000 / 0.0000 | 0.0000 / 0.0000 |
| `UIView.LateUpdate` | 0.00 / 0.00 | 0.0000 / 0.0000 | 0.0000 / 0.0000 | 0.0000 / 0.0000 | 0.0000 / 0.0000 |
| `TreeManager.OnPostRender` | 0.00 / 0.00 | 0.0000 / 0.0000 | 0.0000 / 0.0000 | 0.0000 / 0.0000 | 0.0000 / 0.0000 |

- Other cameras: `UIView` only (`1.00` call/frame, `0.6287 ms` avg / `1.1638 ms` max in Active; `0.6171 ms` avg / `0.9945 ms` max in Paused).
- `UIView` stats: `53` draw calls across `124–125` rendered components.
- Gaps: `postrender_to_next_update` = `3.900 ms` (Active) / `3.694 ms` (Paused).

### Instrumentation Transparency Notes

- `stack_mismatches = 0`, `stack_overflows = 0` in both captures.
- `RenderManager.LateUpdate`, `UIView.LateUpdate`, and `TreeManager.OnPostRender` reported `0` calls (likely native Unity dispatch or `FPSBooster` `BehaviourUpdater` bypass).
- `index_overflow_calls` occurred on `Buildings` (`847` Active / `984` Paused) and `Vehicles` (`7,343` Active / `4,920` Paused) where `m_prefabDataIndex >= 2048`. Their `unique_prefabs_frame` counts are therefore conservative lower bounds. `Props`, `Trees`, and `Citizens` had **`0` overflows**.

## 3. `RenderLod` Instancing Headroom & Manager Draw Breakdown

| Category | Real `Default` / `LOD` / `Overlay` (`Active`) | `actual_lod_draws_frame` (`Active`) | `lod_instances_frame` (`Active`) | `unique_prefabs_frame` (`Active`) | Theoretical LOD draws saved | `index_overflow_calls` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| **Trees** | `102 / 175 / 0` (**277**) | 176.10 | 2,749.14 | **9.00** | **167.10** (+ `102` unbatched near) | 0 |
| **Buildings** | `203 / 208 / 0` (**411**) | 207.18 | 1,127.45 | 106.59* | ~100.58* | 847 |
| **Props** | `27 / 195 / 0` (**222**) | 195.62 | 1,532.59 | 142.47 | 53.14 | 0 |
| **Vehicles** | `28 / 81 / 0` (**109**) | 81.16 | 991.68 | 31.16* | ~50.00* | 7,343 |
| **Citizens** | `19 / 90 / 0` (**109**) | 90.88 | 861.95 | 58.22 | 32.66 | 0 |
| **NetManager** | `154 / 104 / 152` (**410**) | — | — | — | — | — |
| **TerrainManager** | `59 / 62 / 0` (**121**) | — | — | — | — | — |
| **RenderManager** | `0 / 48 / 0` (**48**) | — | — | — | — | — |

*\*Lower bound on unique prefabs / upper bound on saved draws due to `m_prefabDataIndex >= 2048` table overflow.*

**Prefab census (one-shot):**
- **Props:** `640` loaded, `640` with mesh, `69` CPU-readable, `462` `Custom/Props/Prop/Default`, `29` decal shader.
- **Trees:** `45` loaded, `45` with mesh, `0` CPU-readable (not a blocker for GPU instancing — `DrawMeshInstanced` consumes GPU mesh buffers directly), `45/45` `Custom/Trees/Default`.

## 4. Data-Driven Priority Ranking (Step 2.1 & Step 2.2)

1. **Selective Shadow-Caster Optimization** *(Highest combined ROI)*
   - Simultaneously reduces the **30.2 ms non-main Render Thread DX11 draw multiplier** AND the **21.0–22.8 ms GPU Active ceiling**.
   - Must preserve visible shadows on key structures/trees; only prune tiny or distant shadow casters below visual significance.
2. **`TreeInstancer` + `TreeBillboardInstanced`** *(Highest single-manager draw-call ROI)*
   - `TreeManager` submits **277** real Unity draws/frame (`102` near unbatched + `175` LOD across just **9 unique prefabs** = `~16%` of all `1,713` scene submissions and `~1,000+` DX11 draws after cascades/deferred passes).
   - `45/45` tree prefabs share a single shader (`Custom/Trees/Default`). See [`docs/TREE_INSTANCING_DESIGN.md`](TREE_INSTANCING_DESIGN.md).
3. **`BuildingProps` Cache (`BuildingAI.RenderProps`)** *(Top Main-Thread CPU hotspot)*
   - `3.42 ms` excl (`Active`) / `3.09 ms` (`Paused`) across `1,326–1,328` calls/frame, with a `126.5 ms` max spike.
   - Strong win for CPU headroom and stutter/frame pacing, though unlikely to lift average FPS substantially by itself while Render Thread (~30.2 ms) and GPU Active (21–22.8 ms) dominate wall time.
4. **`FarBuilding` Fast-Path** *(Secondary candidate)*
   - `BuildingManager` owns `411` submissions (`203` Def + `208` LOD) and `2.43 ms` excl CPU.
5. **SKIP / Deprioritize Vanilla `MULTI_INSTANCE` Near-Prop Batching**
   - `PropManager` Default is only **`27` draws/frame** (`0.37 ms` total `PropManager.EndRendering`). Not worth complexity or risk.

> **Decision gate:** No Step 2.1 runtime optimizations have been implemented yet. Awaiting user approval on which priority item to build first (each isolated, default OFF, own checkpoint & offline tests).
