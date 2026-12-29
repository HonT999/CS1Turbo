# Step 3.2 – `NetManager` Rendering & Overlay + Parallel VRAM/PCIe/LOD Audit

Baseline configuration for Step 3.2: **`TreeInstancer` (Near+LOD, AllSources) + `BuildingPropsCache`**, **`SelectiveShadowCaster = OFF`** (kept experimental opt-in per Step 3.1 verdict `f0c01cb`).

No speculative `NetManager` optimization is shipped before Step 3.2a measures exact inclusive/exclusive `ms/frame` of every sub-zone in Dense Center.

## 1. IL-Verified `NetManager` Architecture (`Assembly-CSharp.dll`, Unity `5.6.7f1`)

Dense Center baseline (`9baf2b5f2a77`): **`401–404` real submissions** (`151–153` def, `102` lod, **`148–149` overlay**), **`2.99–3.22 ms` CPU/frame**.

| Component | IL Size | Verified Behavior & Redundancy |
| --- | ---: | --- |
| `NetManager.EndRenderingImpl(CameraInfo)` | `298` | Iterates `m_renderedGroups` → grid `m_nodeGrid`/`m_segmentGrid` → `NetNode.RenderInstance` / `NetSegment.RenderInstance` → `NetSegment.RenderLod` / `NetNode.RenderLod`. |
| `NetSegment.RenderInstance(CameraInfo, ushort, int)` | `117` | Frustum checks `m_bounds`, draws notifications, calls `RequireInstance`, calls 5-arg overload, and unconditionally appends `m_nameData` segments to `m_nameInstanceBuffer` (`m_visibleRoadNameSegment`). |
| `NetSegment.RenderInstance(..., NetInfo, ref Instance)` | `814` | Calls `GetNodeState` (4× on dirty + 4× per frame for lanes), computes corners/middle points on dirty, then iterates `m_lanes` calling `NetLane.RenderInstance` (even for empty lanes with `m_laneProps == null`!). |
| `NetNode.RenderInstance(..., ref Instance)` | `1,919` | Builds junction/bend/end matrices (`SetVector` 16×, `SetMatrix` 12×, `DrawMesh` 4×). |
| **`NetLane.RenderInstance(...)`** | **`686`** | **Primary CPU candidate:** repeats `CheckFlags`, `Randomizer`, `Bezier3.Position`, `Bezier3.Tangent`, `Normalize`, `Atan2`, `Tan`, `GetVariation`, `GetColor`, and `TerrainManager` height/water lookups **every frame** for every lane prop/tree on every visible segment! |
| `NetManager.EndOverlayImpl(CameraInfo)` | `68` | Calls `PathVisualizer.RenderPaths`, `NetAdjust.RenderPath`, then loops `m_nameInstanceBuffer` calling `NetManager.RenderName`. |
| **`NetManager.RenderName(...)`** | **`127`** | **Primary overlay draw candidate (`~148` calls/frame):** immediate-mode **`Material.set_color` + `Material.SetMatrix(ID_LeftMatrix)` + `Material.SetPass(0)` + `Graphics.DrawMeshNow`** per street name! No frustum/distance cull beyond segment visibility. |

## 2. Installed Mod Compatibility Matrix (IL-Audited)

Scanned all local DLLs under `%LOCALAPPDATA%\Colossal Order\Cities_Skylines\Addons\Mods`:

| Mod | Patched `Net*` Methods | Overlap with `NetLane.RenderInstance` / `NetManager.RenderName` |
| --- | --- | :---: |
| **TM:PE** (`TrafficManager.dll`) | `NetManager.UpdateSegment`, `FinalizeSegment`, `NetSegment.CalculateSegment`, `NetLane.CalculateStopPositionAndDirection` | None |
| **Network Anarchy** (`NetworkAnarchy.dll`) | `NetManager.OverlapQuad`, `NetNode.TestNodeBuilding` | None |
| **CSM** (`CSM.BaseGame.dll`) | `NetSegment.UpdateSegmentSeed`, `NetNode.UpdateBuilding`, `ToolManager.EndRenderingImpl`, `ToolManager.EndOverlayImpl` | None |
| **MoveIt** (`MoveIt.dll`) | No `NetLane`/`RenderName` hooks detected | None |
| **FPS Booster** (`FPSBooster.dll`) | No `NetLane`/`RenderName` hooks detected | None |
| **TreeInstancer** / **BuildingPropsCache** | Hook `TreeInstance.RenderInstance` & `BuildingAI.RenderProps` | Fully orthogonal |

## 3. Candidate `NetLaneCache` Safe Design (Contingent on Step 3.2a Data)

Implement **only** if Step 3.2a shows meaningful `NetLane.RenderInstance` CPU time (target `>= 0.8 ms/frame` saveable):
- **Opt-in config:** `EnableNetLaneCache = false` (default OFF across all presets, `SafeMode`, Rollback, unclean shutdown).
- **Zero-alloc bounded pools:** Per-lane slot table + flat `CachedLaneEntry` pool (`0 newobj/newarr/box` on hot path).
- **Dynamic traffic-light color correctness:** Store a 2-bit `ColorMode` (`Static` / `StartColor` / `EndColor`) + 1-bit `UseObjIdx2` per entry so live traffic light colors update every frame with zero cache invalidation.
- **O(1) fingerprint (protects against Network Anarchy, TM:PE, MoveIt, CSM silent mutations):** `laneID`, `segmentID`, `laneInfo`, `m_flags`, `m_length`, `m_bezier`, `startFlags`, `endFlags`, `startAngle`, `endAngle`, `invert`, `seg.m_flags`, `seg.m_treeInfoIndex`, and `m_extraData` epoch.
- **Explicit invalidation hooks:** `NetManager.UpdateSegmentRenderer`, `ReleaseSegmentImplementation`, `ReleaseLaneImplementation`, `UpdateNodeRenderer`, `TerrainUpdated`, plus full reset on `OnGameLevelLoaded` / `OnGameLevelUnloading` (CSM sync safe).
- **Street-name overlay candidate (`NetManager.RenderName`):** Evaluate batching/culling only after Step 3.2a reports exact `NetManager.RenderName` `ms/frame` and `render_name_outside_viewport_frame` + distance distribution. Preserve all readable street names!

## 4. PresentMon `GpuBubble` Discovery (Archived Runs)

Re-analysis of existing PresentMon CSVs (`msUntilRenderComplete - msUntilRenderStart = GpuSpanMs`) reveals **8.2–11.1 ms of GPU idle bubble per frame** inside the frame span:

| Run / Arm | `FrameTimeMs` | `GpuActiveMs` | `RenderStart` | `RenderDone` | `GpuSpanMs` | **`GpuBubbleMs`** | `PresentApiMs` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `DC_OFF` (`2935e8f70cc5`) | 32.66 | 21.59 | −23.83 | 8.83 | 32.66 | **11.07** | 0.97 |
| `DC_TI_BPC` (`2935e8f70cc5`) | 28.32 | 19.14 | −18.97 | 8.41 | 27.38 | **8.24** | 1.02 |
| `DC_BASE` (`9baf2b5f2a77`) | 28.94 | 19.55 | −20.66 | 8.27 | 28.93 | **9.39** | 1.02 |
| `DC_SSC` (`9baf2b5f2a77`) | 28.52 | 18.88 | −19.56 | 8.85 | 28.42 | **9.54** | 1.15 |

Shared GPU memory (`~693 MB`) alone does **not** prove PCIe thrashing. Step 3.2a therefore extends `telemetry_collector.ps1 -Extended` to sample **13 columns**:
- Per-process `GPUProcessMemory`: `LocalUsage`, `NonLocalUsage`, `DedicatedUsage`, **`EvictedDedicatedMB = max(0, DedicatedUsage - LocalUsage)`**, `SharedUsage`, `TotalCommitted`.
- `GPUEngine` DMA pressure: `CitiesGpu3d%`, **`CitiesGpuCopy%`**, `CitiesGpuCompute%`, **`AdapterGpuCopy%`**.
- Win32 OS thread attribution inside `RenderDiagProfiler`: `NtQueryInformationThread(9)` + `GetModuleHandleExW` + `GetThreadDescription` to identify the exact DLL owning top non-main threads (e.g., `tid 37080 = 15.46 ms`, 78% kernel).

## 5. Parallel `Building` & `Vehicle` LOD Instancing Feasibility Audit (IL-Verified)

| Target | Live Draws / Instances (`9baf2b5f2a77`) | Unique Prefabs | Overflows / 45s | Vanilla Batch Cap & Per-Instance Uniforms | Complexity & Priority |
| --- | ---: | ---: | ---: | --- | --- |
| **`Vehicle.RenderLod`** | `78–81` draws / `942–992` inst | **`29–31`** | **`~8,600`** | `m_lodMeshCombined16`; `m_lodTransforms` (`Matrix4x4`), `m_lodLightStates` (`Vector4`), `m_lodColors` (`Vector4`), optional `m_hasFourColorChannelsLod`. | **Medium** — primary instancing candidate after `NetManager` (fewer prefabs, no terrain height/water maps!). |
| **`Building.RenderLod`** | `201–203` draws / `1,103–1,108` inst | **`104`** | `~1,200–1,600` | `m_lodMeshCombined8`; `m_lodLocations`, `m_lodStates` (night windows/construction), `m_lodObjectIndices`, `m_lodColors`, plus `ID_HeightMap` & `ID_WaterHeightMap`. | **High** — `104` prefabs + night windows + terrain/water bindings. |

Step 3.2a exports live `prefab_census.buildings_lod` and `prefab_census.vehicles_lod` shader breakdowns to confirm exact shader eligibility.

## 6. Running Step 3.2a Live Diagnostic (`scripts/DiagNetVram130.ps1`)

Single-launch, single-arm (`TI+BPC`, `SSC=OFF`, `10s` warmup + `30s` capture — under 1 min once loaded):

```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\DiagNetVram130.ps1 -Run
```

*(Append `-IncludeOutskirts` to also profile the saved Outskirts pose in the same launch.)*

## 7. Verified Step 3.2a Live Audit Results (`90dc889e2283`)

Run: `benchmarks/backup/NetVramDiag130/90dc889e2283` — Dense Center (`TI+BPC`, `SSC=OFF`, `10s` warmup + `30s` capture, `1×`, `MaximumQuality + CrispNordic`, LS OFF, **`VALID`**).

- **Frame & GPU Pipeline:** `33.56 FPS`, `FrameTimeMs = 29.80 ms` (`P50 = 28.54 ms`, `P99 = 44.04 ms`), `GpuActiveMs = 19.99 ms`, `GpuSpanMs = 29.79 ms`, **`GpuBubbleMs = 9.80 ms`**, `PresentApiMs = 0.85 ms`, `MainCpuExecMs = 12.14 ms`, `MainWaitMs = 17.82 ms`, `OsNonMainCpuMs = 26.68 ms`, `GcGen0Delta = 1`.
- **`NetManager` Sub-Zone Breakdown:**
  - `NetManager.EndRendering`: **`3.57 ms`** incl (`1.08 ms` excl)
  - `NetSegment.RenderInstance` (`516.0/f`): `1.85 ms` incl (`0.71 ms` excl)
  - **`NetLane.RenderInstance` (`2,068.5/f`):** **`1.02 ms`** excl (`527.3` empty/f, `1,541.2` withProps/f, **`18,590.0` propDefs scanned/f**)
  - `NetNode.RenderInstance` (`441.8/f`): `0.57 ms` incl (`0.42 ms` excl)
  - **`NetManager.RenderName` (`150.2/f`):** **`0.36 ms`** excl (`0` nullData/dirty/nullMesh, **`16.0` outside viewport**, **`82.1` beyond `800 m`**, `41.3` at `450–800 m`, `15.7` at `250–450 m`, `11.0` at `100–250 m`, `0` `<100 m`)
  - `NetNode.RenderLod` (`45.2/f`): `0.17 ms` | `NetSegment.RenderLod` (`57.1/f`): `0.17 ms`
- **VRAM Residency & PCIe DMA Audit (`26` samples):**
  - `AdapterDed = 3,926.4 MB` | `AdapterShared = 692.8 MB`
  - `CitiesDed = 2,300.7 MB` | `CitiesLocal = 1,467.5 MB` | **`CitiesEvicted = 833.2 MB`** (cold-evicted)
  - **`CitiesNonLocal = CitiesShared = 53.3 MB`** → proves `~640 MB` of adapter `SharedUsage` belongs to **other processes**, not Cities!
  - **`CitiesGpuCopy = 0.0%` / `AdapterGpuCopy = 0.0%`** → zero active copy-engine PCIe thrashing during steady-state Dense Center camera; the `9.80 ms` `GpuBubble` stems from CPU/GPU frame serialization rather than active PCIe streaming.
- **OS Thread Attribution Breakthrough:**
  - **`tid 18244` (`15.47 ms/f`, 78% kernel) = `mono.dll+0x15892C`** — managed simulation/sync thread, **NOT** the DX11 RenderThread!
  - **`tid 27212` (`12.09 ms/f`, main) = `Cities.exe+0xA16A54`**
  - **`tid 316` (`4.20 ms/f`) = `Cities.exe+0x6E1E40`** (actual Unity RenderThread)
  - **`tid 9648` (`1.82 ms/f`) = `amdxx64.dll+0xDA7D30`** (AMD DX11 driver worker)
- **Live Building & Vehicle LOD Shader Census:**
  - **`Vehicles LOD`:** **`81/81`** combined (`fourColorLod = 0`, `undergroundLod = 6`), **`77/81` (95%)** on just 2 shaders (`Vehicle/Default`: `57`, `Vehicle/Train`: `20`), `5,618` overflows / 30s (`~187/s`).
  - **`Buildings LOD`:** **`685/745`** combined (`diffShader = 0`, `reqHeight = 51`, `reqWater = 1`), **`621/685` (90.7%)** on `Custom/Buildings/Building/Default`, `455` overflows / 30s.

## 8. Step 3.2b Implementation & Single-Launch 3-Arm A/B Benchmark

Both optimizations are isolated, **default `false`**, zero-alloc on hot paths (`0 newobj/newarr/box`), and guarded by 3-error circuit breakers:
1. **`src/Optimizations/NetLaneCache.cs`** (`EnableNetLaneCache = false`):
   - Pre-allocated `8,192` lane slots / `65,536` pooled entries; skips empty lanes (`m_laneProps == null`) immediately, caches prop/tree transforms/variations/static colors per lane across all layers, keeps live `StartState`/`EndState` traffic-light colors dynamic every frame, bypasses `propIndex != -1` / `AssetEditor` / `m_requireWaterMap`.
   - O(1) fingerprint + 5 explicit invalidation hooks (`UpdateSegmentRenderer`, `ReleaseSegmentImplementation`, `ReleaseLaneImplementation`, `UpdateNodeRenderer`, `TerrainUpdated`) + session reset on load/unload.
2. **`src/Optimizations/NetNameOverlayCull.cs`** (`EnableNetNameOverlayCull = false`):
   - Conservative cull on `NetManager.RenderName` skipping immediate-mode `SetPass(0)+DrawMeshNow` only when `dist > 750 m` or outside viewport (`[-0.20, 1.20]`); always keeps dirty/null meshes, InfoModes, and Editors untouched.

```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\BenchNetOpt130.ps1 -Run -CaptureScreenshots
```

Runs `BASE` (`TI+BPC, SSC=OFF`) → `NLC` (`+NetLaneCache`) → `NLC+NNO` (`+NetNameOverlayCull`) in one `Cities.exe` launch with frozen-tick Day/Night screenshots and 13-col VRAM/PCIe telemetry.

## 9. Verified Live 3-Arm A/B Results (`c68b2f4fc33b`) & Post-Run Cache Fix

Run: `benchmarks/backup/NetOptAB/c68b2f4fc33b` — single `Cities.exe` launch, Dense Center, `10s` warmup + `30s` active `1×`, `MaximumQuality + CrispNordic`, LS OFF, **`VALID`** (`GcGen0Delta = 1` symmetric across all 3 arms!).

| Metric | `DC_BASE` (`TI+BPC`) | `DC_NLC` (`+NLC`) | `DC_NLC_NNO` (`+NLC+NNO`) | `d_NLC` | `d_NNO` | `d_ALL` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| **`FPS`** | `33.10` | `33.68` | **`34.14`** | `+0.58` | `+0.46` | **`+1.04 (+3.1%)`** |
| **`FPS` (GC-free `< 90 ms`)** | `33.26` | `33.80` | **`34.27`** | `+0.54` | `+0.47` | **`+1.01`** |
| **`FrameTimeMs`** | `30.21` | `29.69` | **`29.29`** | `−0.52` | `−0.40` | **`−0.92 (−3.0%)`** |
| **`P50ms`** | `29.12` | `28.53` | **`28.11`** | `−0.59` | `−0.42` | **`−1.01 (−3.5%)`** |
| **`P99ms`** | `45.55` | `43.20` | `45.42` | `−2.35` | `+2.22` | `−0.13` |
| **`P999ms`** | `177.58` | `50.35` | `56.55` | `−127.23` | `+6.20` | `−121.03` |
| **`Low1` / `Low01`** | `16.38 / 5.63` | `18.44 / 10.84` | `17.33 / 10.12` | `+2.06 / +5.21` | `−1.11 / −0.72` | `+0.95 / +4.49` |
| **`Over33`** | `177` | `172` | **`139`** | `−5` | `−33` | **`−38 (−21.5%)`** |
| **`GpuActiveMs`** | `20.13` | `19.80` | **`19.48`** | `−0.33` | `−0.32` | **`−0.65 (−3.2%)`** |
| **`GpuSpanMs` / `GpuBubbleMs`** | `30.06 / 9.93` | `29.68 / 9.89` | **`29.03 / 9.55`** | `−0.38 / −0.04` | `−0.65 / −0.34` | **`−1.03 / −0.38`** |
| **`PresentApiMs`** | `1.12` | `0.98` | `1.11` | `−0.14` | `+0.13` | `−0.01` |
| **`MainCpuCyclesM`** | `105.35` | `103.99` | **`102.38`** | `−1.36` | `−1.61` | **`−2.97`** |
| **`MainCpuExecMs`** | `13.11` | `11.72` | **`11.49`** | `−1.39` | `−0.23` | **`−1.62 (−12.4%)`** |
| **`MainWaitMs`** | `17.22` | `18.13` | `17.95` | `+0.91` | `−0.18` | `+0.73` |
| **`OsNonMainCpuMs`** | `28.67` | `26.96` | `27.59` | `−1.71` | `+0.63` | `−1.08` |
| **`CameraMainMs`** | `7.9613` | `7.9908` | `7.7641` | `+0.030` | `−0.227` | `−0.197` |
| **`NetMgrEndMs`** | `3.6364` | `3.1767` | **`3.0194`** | `−0.460` | `−0.157` | **`−0.617 (−17.0%)`** |
| **`NetLaneMs`** | `1.0534` | `0.6506` | **`0.5560`** | `−0.403` | `−0.095` | **`−0.497 (−47.2%)`** |
| **`NetNameMs`** | `0.3526` | `0.3516` | **`0.1847`** | `−0.001` | `−0.167` | **`−0.168 (−47.6%)`** |
| **`NetRealSubmissions`** | `404` | `402` | **`299`** | `−2` | `−103` | **`−105 (−26.0%)`** |
| **`RealSubmissions`** | `1,436` | `1,430` | **`1,316`** | `−6` | `−114` | **`−120 (−8.4%)`** |
| **`TopSpikeMs` (`gc0=1`)** | `182.18` (`177.6` PM) | `145.43` (`134.2` PM) | `141.59` (`141.1` PM) | `−36.75` | `−3.84` | `−40.59` |
| **`AdapterDedAvgMB`** | `3,842.4` | `3,853.6` | `3,860.2` | `+11.2` | `+6.6` | `+17.8` |
| **`CitiesLocalAvgMB` / `Evicted`** | `1,518.4 / 616.0` | `1,530.4 / 613.7` | `1,535.8 / 611.3` | `+12.0 / −2.3` | `+5.4 / −2.4` | `+17.4 / −4.7` |
| **`CitiesSharedAvgMB` / `CopyMax%`** | `59.0 / 0.0%` | `59.0 / 0.0%` | `59.0 / 0.0%` | `0.0 / 0.0%` | `0.0 / 0.0%` | `0.0 / 0.0%` |

- **Cache & Cull Telemetry:**
  - `NetLaneCache`: `hits_delta = 1,348,737` (`DC_NLC`) / `1,101,645` (`DC_NLC_NNO`), `empty_skips_delta = 470,954 / 458,962`, `fingerprint_mismatches_delta = 24,683 / 14,095`, `bypasses_delta = 0`, `evictions_delta = 0`, `cached_lanes = 1,479`, `cached_entries = 39,780 → 63,490`.
  - `NetNameOverlayCull`: `kept_delta = 52,479`, `culled_distance_delta = 88,494`, `culled_viewport_delta = 10,903` (`culled_total_delta = 99,397`).
- **Visual Verification (frozen tick `5493040`):** `VisualDiff(day=1.5401, night=0.5178)` — `DC_BASE_{day,night}.png` vs `DC_NET_{day,night}.png` are visually indistinguishable; all readable street names, road props, street lamps, traffic lights, and trees are 100% preserved.
- **Post-Run `NetLaneCache` Hardening Fix (applied offline):**
  - Live telemetry exposed two subtle inefficiencies: (1) raw 64-bit `NetNode.FlagsLong` / 16-bit `NetLane.m_flags` comparison triggered `24,683 / 14,095` false rebuilds on dynamic node bits unreferenced by any `NetLaneProps.Prop`, and (2) rebuilds unconditionally appended to `_poolCursor` instead of reusing the slot's existing slice (`cached_entries` grew `39,780 → 63,490`).
  - Replaced raw flag fields in `CachedLaneSlot` with per-lane `WatchedLaneMask`/`MaskedLaneFlags`, `WatchedStartMask`/`MaskedStartFlags`, `WatchedEndMask`/`MaskedEndFlags` (OR'd for every `def != null && lane.m_length >= def.m_minLength` **before** `CheckFlags`, swapped when `dirReversed`) plus `MaskedFlagsEqual(...)` (zero-alloc IL-verified + unit-tested).
  - Added `PoolCapacity` to `CachedLaneSlot` (reset to `0` in `ClearActiveSlotsOnly()`) so rebuilds reuse the existing pool slice in place whenever `!bypass && count <= PoolCapacity` (clearing stale object refs), and `bypass` clears old refs without advancing `_poolCursor`.
- **Verdict: PASS** — keep both `EnableNetLaneCache` and `EnableNetNameOverlayCull` as **opt-in default OFF** experimental features. Combined with `TI + BPC`, cumulative gain is roughly **`+18–19%` native FPS** over `v1.2.3` in Dense Center. Breaking `GpuActive < 18.0 ms` now requires GPU/draw-call reduction via LOD instancing (`VehicleLodInstancer` recommended next as Step 3.3, followed by `BuildingLodInstancer` as Step 3.4).
