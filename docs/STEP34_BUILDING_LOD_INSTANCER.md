# CS1 Turbo v1.3 — Step 3.4: `BuildingLodInstancer`

**Branch:** `v1.3-rendering` (base checkpoint: `31d0aa8`, tag `v1.3-step33-ab-verified`; Step 3.4e refactor: `fb319de`)  
**Status:** **`PASS` (opt-in experimental OFF)** — final single-launch locked-camera A/B (`132c8638555f`, bundle `11,763 B` / `B4B91F97...`) verified **+3.2% FPS (`37.76 → 38.98`)**, **`GpuActive 17.99 → 17.61 ms (−2.1%, sub-18 ms achieved!)`**, `BldRealSubmissions 397 → 305 (−23.2%)`, `avg 25.03 insts/batch`, and clean day/night visual parity (`DAY 1.009× / 1.002×`, `NIGHT 1.007× / 0.995×`, `BRIGHT >=160 cov=1.076`).  
**Default:** **OFF** (`EnableBuildingLodInstancer = false`), opt-in experimental toggle, reset on `ApplyProfile` / `ApplyVisualPreset` / `SafeMode` / `FullRollbackToVanilla`.

---

## 3.4a — IL, Shader & Mod Audit

- **Live headroom (`003c9ac8bcb5`):** `BuildingManager` LOD `203.49` draws/frame vs `105.41` unique prefabs (`~98` draws saved, `2.4×` `VehicleLodInstancer`), `1,094` overflows / 30 s. `621/685 (90.7%)` loaded LOD prefabs use `Custom/Buildings/Building/Default` (`51` require heightMap, `1` requires waterMap).
- **Choke point:** `Building.RenderLod(CameraInfo, BuildingInfoBase)` (vanilla batch cap = `8`: `m_lodMeshCombined1/4/8`). Callers: `BuildingAI.RenderMesh` (8-building overflow flushes), `BuildingManager.EndRenderingImpl` (final flushes), `NetSegment.RenderDestroyedBuilding` (outside `EndRenderingImpl` → automatic vanilla fallback).
- **Instance struct & textures:**
  - `m_lodLocations[i]`: pure 3×4 affine transform.
  - `m_lodStates[i]`: `x = fireDamage (0..1)`, `y = constructHeight` (`1000` normal; `< 999` constructing/collapsing → whole batch falls back to vanilla), `z = abandoned (0/1)`, `w = m_baseHeight` (foundation skirt stretch).
  - `m_lodObjectIndices[i]`: `xy = RenderManager.GetColorLocation` UV into global `_ObjectColorMap`, `z = 1.0`, `w = productionState (0..1)`.
  - `m_lodColors[i]`: fallback linear color.
  - Verified in `RenderManager.Awake` IL: `m_objectColorMap` is `Texture2D(OBJECT_COLORMAP_WIDTH, OBJECT_COLORMAP_HEIGHT, ARGB32, mipmap=false, linear=false)` with `FilterMode.Point`, bound globally via `Shader.SetGlobalTexture("_ObjectColorMap", m_objectColorMap)`.
  - Verified in `BuildingProperties.InitializeShaderProperties` IL: engine globals `_BuildingBaseDiffuse`, `_BuildingBaseNormal`, `_BuildingFloorDiffuse`, `_BuildingBurnedDiffuse`, `_BuildingAbandonedDiffuse`, `_BuildingLightColorPalette`.
- **Skirt & eligibility:** Foundation skirt (`p.y < -0.05`, bottom `y = -1.0`, `uv.y = -0.125`) stretched downward by `max(1.0, state.w)` in all 5 passes incl. `ShadowCaster`. Eligible prefabs: `shader == "Custom/Buildings/Building/Default"`, `!m_requireHeightMap`, `!m_requireWaterMap`, `!m_hasVertexAnimation`, `!m_lodHasDifferentShader`.
- **Mod compatibility:** Local mod scan confirmed `0` mods hook `Building.RenderLod`; `CSM.BaseGame.dll` references `EndRenderingImpl` (safe with `Priority.Low` Prefix + `Priority.High` Finalizer).

---

## 3.4b — Clean-Room Unity `5.6.7f1` Shader, Bundle & RX 6500 XT Lab

- **Shader:** `unity-lab/Assets/Shaders/CS1Turbo_BuildingLodIndirect.shader` (`CS1Turbo/BuildingLodInstancedIndirect`, SM 4.5, DX11 `StructuredBuffer<BuildingLodInstance>` exact **96 B** stride: `m0`, `m1`, `m2`, `state`, `objectIndex`, `color`).
  - Engine globals (`_ObjectColorMap`, `_BuildingBaseDiffuse`, `_BuildingBaseNormal`, `_BuildingBurnedDiffuse`, `_BuildingAbandonedDiffuse`, `_BuildingLightColorPalette`) intentionally omitted from `Properties { ... }` so Unity 5.6 does not shadow `Shader.SetGlobalTexture`.
  - Vertex-shader `_ObjectColorMap` lookup (0 extra fragment fetches).
  - 5 passes (`PREPASSBASE`, `PREPASSFINAL` with `#pragma multi_compile_prepassfinal`, `DEFERRED`, `FORWARDBASE`, `SHADOWCASTER` with skirt stretch + explicit world-space normal-offset bias + `UNITY_MATRIX_VP`).
  - Emission: neon (`0.015..0.475`) scaled proportionally with `illum`; night windows (`>= 0.502`, excluding neutral `0.753 ± 0.008`) hashed by `floor(illum * 24 + 0.5)`, `floorIdx`, and `objectIndex.xy` (no diagonal pane slicing), multiplied by `productionState` (`objectIndex.w`) and `_CS1BldNightFactor`.
  - Skirt branch keeps `hasNormal = 0.0` to avoid `UnpackNormal` format mismatch on `_BuildingBaseNormal`.
- **Shipped AssetBundle:** `assets/bundles/cs1turbo-buildings-win.bundle`
  - Size: **`10,593 B`** (post A/B #1 DXT1 5-bit fix)
  - SHA256: **`B96A3EA373E0E676F4E43ECD31283974CA7C39F1F06109A9497D579D4822131E`**
  - Earlier bundles: `936b4f8` (`10,556 B`, `DE9FDA6B...`), `00b248d` (`10,631 B`, `2A0D2284...`).
  - Existing tree (`960799CD...`) and vehicle (`EA1FD6B0...`) bundles verified **unchanged**.
- **RX 6500 XT Lab Results (DXT1-safe, `unity-lab/Builds/Player/LabResults/lab_results.json`):**
  - `building_bundle_check = loadAll(1/1_found)`, **`building_bundle_ok = true`** (6/6 checks PASS): `shader_load`, `indirect_support`, `structured_buffer_bind` (`28.23%`), `skirt_stretch` (`1.35%`), `night_emission` (`2.01%`), `object_color_map_lookup` (`14.34%`).
  - Visual inspection of `BuildingBundle_DeferredLightingHDR_Day.png` and `_Night.png`: balanced shaded day faces, natural un-clipped solid warm night windows, neutral `0.753` dark, proportional cool-white neon, stretched concrete skirts with matching shadows, burned/abandoned buildings darkened and unlit.
  - Synthetic `1,024`-building benchmark (`building_bench`, DeferredLighting HDR):
    - `Classic_DrawMesh`: `1,024` draws | `0.5432 ms` submit | `6.5863 ms` total
    - `VanillaStyle_Batch8`: `128` draws | `0.2234 ms` submit | `6.5594 ms` total
    - `BuildingLodIndirect`: **`1` draw** | **`0.0083 ms` submit (`65.4×` vs Classic, `26.9×` vs Batch8)** | `6.5694 ms` total *(synthetic full-screen HDR test; does NOT prove in-game CS1 FPS gains)*
  - Note: standalone `InstancingLab.exe` hit the known intermittent native DX11 teardown `exit=-1073741819` *after* flushing `lab_results.json` and both PNGs cleanly.

---

## 3.4c — Opt-In Implementation & Safeguards

- `src/Optimizations/BuildingLodInstancer.cs` (C# 3.0 / `.NET 3.5`, zero hot-path allocations across all 10 hot methods):
  - Pools: `MaxTrackedPrefabs = 512`, `MaxInstancesPerFrame = 16384`, `InitialPerPrefab = 16` *(lowered from `32` after A/B #1 to reduce sparse-prefab PCIe upload volume)*, `MaxPerPrefab = 2048`, `MaxRetiredBuffers = 512`, `RetireDelayFrames = 8`, `InstanceDataStride = 96`, `VanillaBatchCap = 8`.
  - Embedded resource `CS1Turbo.Resources.cs1turbo-buildings-win.bundle` (+ sidecar fallback), loaded via `LoadAllAssets<Shader>()`.
  - Harmony hooks: `BuildingManager.EndRenderingImpl` (Prefix `Low` / Finalizer `High`) + `Building.RenderLod` (Prefix `High`).
  - Whole-batch fallback when any `m_lodStates[k].y < 999f`, `InfoMode != None`, camera mismatch, outside window, rejected prefab, or capacity exceeded; clears `m_lodCount/m_lodMin/m_lodMax` only after full batch staging.
  - `ReplayUnflushedToVanilla` replays chunks `<= 8` and clears `m_lodCount/m_lodMin/m_lodMax` on catch.
  - `SafetyGuard.RecordSuccess(SafetyModule)` called on successful flush (`lodBatches > 0`), `TryGrowCold` allocates `newBuf` before committing `Staging`, `RegisterPrefabCold` releases partial allocations on exception, 5-step DX11 `ReleaseAllBuffers()`.
  - Wired into `scripts/build.ps1`, `src/Config.cs`, `src/Mod.cs` (bit `4096`), `src/UI/TurboPanel.cs`, `src/BenchmarkRunner.cs` (`buildingLodInstancer`), and `src/Diagnostics/RenderDiagProfiler.cs` (`SET_OPT ... BLI=0|1`, `building_lod_instancer` JSON, `#if RENDER_DIAG` 1-time `ATLAS DIAG`).

---

## 3.4d — Independent Review, Offline Tests & Live Commands

- **Independent read-only review (`research` subagent):** 0 CRITICAL / 0 HIGH issues. Fixed 5 review items (3 `BuildingLodInstancer.cs` exception/allocation guards, `SafetyGuard.RecordSuccess`, and Outskirts `requireOverflows` flag in `BenchBuildingLodInstancer130.ps1`). Remaining INFO/LOW notes: full-capacity `ComputeBuffer.SetData` (Unity 5.6 API limitation; monitor PCIe upload in live bench), verify live `ATLAS DIAG` `_FloorParams`, minor `_vanillaFallbacksCur` unit mixing (calls vs replay instances).
- **Offline regression suites:** **6/6 PASS** (`V13Step34Checks`, `V13Step33Checks`, `V13Step32bChecks`, `V13Step22Checks`, `V13Step20Checks`, `V123Checks`).

### Live Smoke #1 Results (`640127fad023`, 15 s 1× Dense Center, pre-polish bundle)
- **Status:** **`SMOKE VALID`** — `backend=Indirect`, `lod_instances=1024`, `lod_batches=95`, `intercepted=187`, **`overflows_eliminated=97`**, `bld_real_sub 397 → 307 (−22.7%)`, `total_real_submissions 1291 → 1195 (−96)`, `reg=100`, `rej=6`, `fallbacks=17` (`constructing=10`, `rej=7`, `outside/null/cam_mis/info/cap/exc/replay=0`).
- **Performance hint (smoke only, no PresentMon yet):** `frames 465 → 514 (+10.5%)`, `mainCpu 17.68 → 14.59 ms (−17.5%)`, `nonMain 35.65 → 27.91 ms (−21.7%)`, **Unity RenderThread (`Cities.exe+0x6E1E40`) `8.401 → 4.286 ms (−49.0%)`**, `Camera.main 8.5518 → 7.3148 ms (−14.5%)`, `gcGen0=0` in both arms.
- **ATLAS DIAG:** `4096×4096` RGB/XYS/ACI atlases, `floorParams=(0.00, 3.10, 3.00)`, `hasObjColor=1`, `hasBase=1`, `hasGlobals=1`.
- **Visual audit & shader polish fixes (rebuilt into `2A0D2284...`):**
  1. `NIGHT_LOD_ZONE Lit 127.4 → 81.4 (ratio 0.639)`: `BuildingEmission` erroneously gated windows on `m_productionState` (`objectIndex.z`), which `CommonBuildingAI.RenderInstance` IL proves is a wrapping animation phase (`0` for idle/residential/office/civic buildings), NOT a powered flag. Removed gate, widened neutral `0.753 ± 0.016` exclusion for DXT5 noise, tuned occupancy `0.72` / floor `0.60` / multiplier `1.95`.
  2. `DAY_LOD_ZONE Shaded 36.9 → 49.0 (+32.7%, Lit 118.5 → 121.3)`: attenuated `ShadeSH9` ambient to `0.58×` and `envRefl` `0.25 → 0.15` across `PREPASSFINAL`, `DEFERRED`, and `FORWARDBASE`.
  - Post-polish verification: `V13Step34Checks`, `V13Step33Checks`, `V123Checks` ALL PASS (`exit 0`).

### Live A/B #1 Results (`4fd1c156732c`, 30 s 1× Dense Center, bundle `2A0D2284...`)
- **Caveat:** Camera drifted during the last ~10 s (`20–30 s`). Both clean locked `0–20 s` and full `0–30 s` PresentMon windows are reported below:
  - **Clean locked `0–20 s`:** `FPS 32.24 → 33.11 (+0.87 / +2.7%, noGC 32.49 → 33.11)`, `FT 31.02 → 30.20 ms`, `P99 56.91 → 52.16 ms (−8.3%)`, `GpuActive 18.82 → 18.58 ms (−0.24 ms)`.
  - **Full `0–30 s` (unfiltered):** `FPS 32.68 → 33.56 (+0.88 / +2.7%, noGC 32.85 → 33.56)`, `FT 30.60 → 29.80 ms`, `P99 54.87 → 50.49 ms (−8.0%)`, `P99.9 183.15 → 58.69 ms` (`GcGen0 1 → 0`), `GpuActive 18.83 → 18.22 ms (−0.61 ms)`, `MainCpuExec 13.44 → 12.03 ms (−10.5%)`, **Unity RenderThread `4.698 → 3.703 ms (−21.2%)`**, `Camera.main 7.8832 → 7.1623 ms (−9.1%)`.
  - **Submissions & instancing:** `bld_real_sub 399 → 304 (−23.8%)`, `total_real_submissions 1293 → 1191 (−102)`, `lod_instances=1053`, `lod_batches=99`, `overflows_eliminated=98`, `fallbacks=11` (`constr=4`, `rej=7`, `cap/exc/replay=0`), `reg=122`, `rej=10`.
  - **VRAM:** `AdapterDed 3877.1 → 3877.7 MB`, `CitiesLocal 1878.1 → 1646.6 MB`, `CitiesEvicted 404.0 → 627.2 MB`, `CitiesShared 46.7 MB` flat, `CitiesCopyMax 0% → 2%`.
- **Visual audit:**
  - **Daytime parity PASS:** `DAY_LOD Shaded 42.3 → 43.9 (1.037×)`, `Lit 120.7 → 118.9 (0.985×)`. Ambient (`0.58×`) and `envRefl` (`0.15`) left untouched.
  - **Night bug caught & fixed (`B96A3EA3...`):** `NIGHT_LOD Shaded 43.2 → 101.3 (2.346×)`, `Lit 123.3 → 138.6 (1.125×)`. Root cause verified in `BuildingManager.<InitRenderDataImpl>c__Iterator1` IL: `m_lodAciAtlas` is **`DXT1`** (5-bit Blue channel, step `0.0323`), so neutral `192/255 = 0.753` quantizes to `23/31` or **`24/31 = 0.7742` (`|Δ| = 0.0212 > 0.016`)**, lighting up neutral unlit walls. Fixed via `smoothstep(0.065, 0.14, abs(illum - 0.753))`, neon threshold `0.04`, floor `0.50`, multiplier `1.55`. Also lowered `InitialPerPrefab` `32 → 16`.
  - Post-fix verification: `V13Step34Checks`, `V13Step33Checks`, `V123Checks` ALL PASS (`exit 0`).

### Live Clean Locked-Camera A/B #2 Results (`89c0ad631846`, 30 s 1× Dense Center, bundle `B96A3EA3...`)
- **Verdict:** **`HOLD` (opt-in experimental OFF)** — visuals PASS (DXT1 glowing walls completely eliminated), submissions & RenderThread dropped, **but net FPS regressed `−2.8%` (`GpuActive +0.52 ms`)**.
- **Unfiltered metrics (`BASE = TI+BPC+NLC+NNO+VLI, SSC=0, BLI=0` vs `+BLI`):**
  - `FPS`: **`33.29 → 32.36` (`−0.93`, `−2.8%`)** | `FrameTime`: `30.04 → 30.91 ms` (`+0.87 ms`) | `P50`: `28.34 → 29.92 ms` (`+5.6%`)
  - `P99`: `48.01 → 44.27 ms` (`−7.8%`) | `P99.9`: `234.79 → 148.50 ms` | `Low1`: `14.17 → 17.64` | `Low01`: `4.26 → 6.73` | `Over33`: `193 → 267` (`+38.3%`)
  - `GpuActive`: **`18.73 → 19.25 ms` (`+0.52 ms`, `+2.8%`)** | `GpuSpan`: `30.04 → 30.88 ms` | `GpuBubble`: `11.31 → 11.64 ms` | `PresentApi`: `0.89 → 1.00 ms`
  - `MainCpuCycles`: `105.87M → 109.03M` (`+3.0%`) | `MainCpuExec`: `10.25 → 12.39 ms` (`+20.9%`) | `MainWait`: `20.06 → 18.67 ms` | `OsNonMainCpu`: `18.80 → 20.45 ms`
  - **OS Threads:** Unity RenderThread (`Cities.exe+0x6E1E40`): **`4.816 → 4.173 ms` (`−13.4%`)** | AMD driver (`amdxx64.dll+0xDA7D30`): **`1.843 → 2.039 ms` (`+0.20 ms`, `+10.6%`)** | `Camera.main`: `8.0416 → 7.5643 ms` (`−5.9%`) | `BuildingMgrEnd`: `4.123 → 4.265 ms` (`+3.4%`)
  - **Submissions & instancing:** `BldRealSubmissions 398 → 307 (−91, −22.9%)` | `RealSubmissions 1,289 → 1,197 (−92, −7.1%)` | `lod_batches=100` | `lod_instances=1,037` | `overflows_eliminated=96` | `fallbacks=15`
  - **VRAM:** `AdapterDed 3862.5 → 3851.7 MB` | `CitiesLocal 1559.5 → 1573.8 MB` | `CitiesEvicted 674.7 → 653.2 MB` | `CitiesShared 62.7 MB` flat | `CitiesCopyMax 0%`
- **GC-separated metrics:** `FpsNoGc`: **`33.52 → 32.48` (`−1.04`, `−3.1%`)** | `GcGen0Delta`: `1 → 1` (symmetric!) | `TopSpikeMs`: `242.80 → 153.79 ms`
- **Visual audit PASS:** `DC VisualDiff(day=2.1009, night=1.4077)`. `DAY_LOD`: `Shaded 42.4 → 44.3 (1.046×)`, `Lit 120.3 → 118.3 (0.984×)`. `NIGHT_LOD`: **`Shaded 44.1 → 42.5 (0.964×)`** (DXT1 `24/31` glowing walls completely gone!), `Lit 128.2 → 98.0 (0.765×)`.

### Why `HOLD` — Instancing Efficiency Comparison

| Instancer | Instances | Batches | Avg insts/batch | Saved draws | `GpuActive` delta | `FPS` delta | Status |
|---|---|---|---|---|---|---|---|
| `TreeInstancer` | `2,803` | `15` | **`187`** | `−255 (−94.4%)` | **`−1.76 ms`** | **`+8.4%`** | **PASS** |
| `VehicleLodInstancer` | `930` | `34` | **`27.4`** | `−41 (−38.3%)` | **`−0.67 ms`** | **`+3.9%`** | **PASS** |
| `BuildingLodInstancer` (3.4e) | **`876`** | **`35`** | **`25.03`** | **`−92 (−23.2%)`** | **`−0.38 ms`** | **`+3.2%`** | **`PASS`** |
| `BuildingLodInstancer` (pre-refactor) | `1,037` | `100` | `10.4` | `−91 (−22.9%)` | `+0.52 ms` | `−2.8%` | `HOLD` (superseded) |

- **Root cause:** With `~10.4` buildings/prefab across `100` prefabs, `BuildingLodInstancer` performs **`200` `ComputeBuffer.SetData` uploads/frame** (vertex + indirect args per prefab, Unity 5.6 lacks partial `SetData`) plus `100` indirect shader binds and full `EvaluateBuilding` inside `PREPASSBASE` (where only normal + smoothness are needed) — outweighing the `91` saved draw calls.
- **If revisited later (3 levers):**
  1. **Overflow-only gate:** only instance prefabs with `> 8` buildings/frame (leaving small `1–8` batches in vanilla's existing single combined draw with zero upload overhead).
  2. **Single shared `StructuredBuffer`:** 1 upload/frame + `baseInstance` offset instead of `100` separate `ComputeBuffer`/`ArgsBuffer` uploads.
  3. **Lean `PREPASSBASE`:** skip albedo/damage/emission evaluation in G-buffer normal+smoothness pass.

### Reproduce A/B Benchmark (elevated PowerShell)
```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\BenchBuildingLodInstancer130.ps1 -Run -CaptureScreenshots
```

---

## 3.4e — Option B Targeted Refactor (base `7d1e0f8`)

### Root Cause of Night Bright-Window Deficit (`89c0ad631846`)
- `Night LOD lit pixels (>=95)`: `OFF=34,707 (mean=138.4)` vs `ON=34,288 (mean=132.4)` (`coverageRatio=0.988`).
- **`Night LOD bright (>=160)`: `OFF=8,870` vs `ON=6,164` (`coverageRatio=0.695`).**
- Cause: `smoothstep(0.065, 0.14, winDist)` attenuated dimmer-but-real night windows. Daytime ambient (`0.58`) and `envRefl` (`0.15`) were left untouched.

### Unity `5.6.7f1` DX11 Shader & Lab Verification (`unity-lab/`)
- **Shader refactor (`unity-lab/Assets/Shaders/CS1Turbo_BuildingLodIndirect.shader`):**
  - Added global uniform `float _CS1BldBaseInstance;` (omitted from `Properties`) indexed via `(uint)(_CS1BldBaseInstance + 0.5)` across `vert`, `vertPrePassBase`, and `vertShadow`.
  - Added lean `vertPrePassBase` / `fragPrePassBase` with slim `v2fPrePass` (`pos`, `uv`, `worldNormal`, `worldTangent`, `localY` only — skips `_ObjectColorMap`, `_MainTex`, damage textures, `lightUV`, shadows, fog, emission).
  - `[branch]` skips cold burned/abandoned fetches when `state.x <= 0.001 && state.z <= 0.001`; wave-uniform `[branch]` skips night-window math when `_CS1BldNightFactor <= 0.001`; `_XYSMap` gated on `_HasXysMap > 0.5`.
  - Fixed unreported `SHADOWS_DEPTH` compiler error in `unity_build.log` (`unrecognized identifier 'SHADOW_COORDS' at line 77`) by guarding `SHADOW_COORDS(9)` with `#if defined(SHADOWS_SCREEN) || (defined(SHADOWS_DEPTH) && defined(SPOT)) || defined(SHADOWS_CUBE)`.
  - Eliminated branch-nested implicit `tex2D` gradient hazards: hoisted `ddx`/`ddy` and switched to `tex2Dgrad` across `ClipBuilding`, `EvaluateBuilding` (`_BuildingBaseDiffuse`, `_MainTex`, `_XYSMap`, `_ACIMap`, `_BuildingBurnedDiffuse`, `_BuildingAbandonedDiffuse`), and `fragPrePassBase` (`_ACIMap`, `_XYSMap`), plus `tex2Dlod` for `_BuildingLightColorPalette`; removed unused helper `EvaluateBuildingPrePass`.
  - DXT1-safe bright-window fix: `winStrength = smoothstep(0.048, 0.095, winDist)` (neutral DXT1 `22–24/31` stays strictly `0.000`), occupancy `0.78`, floor `0.62`, multiplier `1.85`.
  - `unity_build.log` verified: **0 shader errors, 0 shader warnings** (`SHADOWS_DEPTH` compiles cleanly).
- **Unity `5.6.7f1` `Shader.SetGlobalBuffer` rule:** Calling `mat.SetBuffer("_CS1BuildingLodInstances", null)` permanently shadows `Shader.SetGlobalBuffer` on that material. Fresh `Material` instances without any `SetBuffer` call read the global buffer alongside shared `ArgsBuffer` (`argsOffset = 0, 20`) and `_CS1BldBaseInstance` with **`0.0000%` pixel diff**.
- **Lab checks (`building_bundle_check = loadAll(1/1_found)`, `building_bundle_ok = true` — 7/7 PASS):**
  - `shader_load`, `indirect_support`, `structured_buffer_bind` (`28.1487%`), `skirt_stretch` (`1.3386%`), `night_emission` (`2.1282%`, up from `2.0096%`; abandoned #7 dark), `object_color_map_lookup` (`14.3353%`), **`shared_buffer_offset` (`0.0000%` pixel-exact)**.
  - Day & Night PNGs visually verified crisp (real `SHADOWS_DEPTH` shadows, no acne, dark neutral walls, bright warm night windows, dark abandoned #7).
- **100-prefab RX 6500 XT synthetic benchmark** (60 small `1..6` + 40 overflow `~20.3` = `1,024` buildings):
  - **Final post-`SHADOWS_DEPTH`/`tex2Dgrad` run (`task-2573`):** `Classic_DrawMesh` `1024` draws / `0.5407 ms` / `6.6201 ms`; `VanillaStyle_Batch8` `128` draws / `0.1945 ms` / `6.6161 ms`; `BuildingLodIndirect` `1` draw / `0.0068 ms` / `6.6517 ms`; `Batch8_100Prefabs` `180` draws / `0.2774 ms` / `6.5076 ms`; `Indirect_PerPrefab100` `100` draws / `0.2165 ms` / `6.4735 ms`; **`Indirect_Shared_OverflowOnly` `100` draws / `0.1716 ms` (`−38.1%` vs `Batch8_100Prefabs`, `−20.7%` vs `Indirect_PerPrefab100`) / `6.4952 ms`**.
  - *(Note: `InstancingLab.exe` hit the known intermittent DX11 teardown `exit=-1073741819` after writing `lab_results.json` and both PNGs cleanly. Earlier pre-`SHADOWS_DEPTH` runs: Run 1 `task-2452` `0.2866 → 0.1968 → 0.1841 ms`, Run 2 `task-2469` transient jitter `0.3503 ms`.)*
- **Final shipped bundle (`assets/bundles/cs1turbo-buildings-win.bundle`):** **`11,763 B`**, SHA256 **`B4B91F97EB305A42C0D52644D8E42AD11CB2C4324D1E814710C871BBBB941D17`**. Tree (`960799CD...`) and vehicle (`EA1FD6B0...`) bundles unchanged.

### C# Refactor, Diagnostics & Verification
- `src/Optimizations/BuildingLodInstancer.cs`: overflow-only gate (`(slotIdx < 0 || Count == 0) && m_lodCount < VanillaBatchCap` bypasses to vanilla and increments `below_threshold`; tail batches keep staging if `Count > 0`), single shared `_sharedInstanceBuffer` (`InitialSharedCapacity = 1024`, grows power-of-2 up to `16384`) + single shared `_sharedArgsBuffer` (`MaxTrackedPrefabs * 20 B`, `IndirectArguments`), **`2` `SetData` uploads + `1` `Shader.SetGlobalBuffer` bind per frame total**, `LastBaseInstance` cache, never calls `dstMat.SetBuffer(..., null)`, 5-step DX11 `ReleaseGpuResources()`, `GetFallbackTelemetrySnapshot` 12-arg (`belowThreshold` at index 9), `SharedBufferCapacity` property.
- `src/Diagnostics/RenderDiagProfiler.cs`: `WriteBuildingLodInstancerJson` exports `below_threshold`, `avg_instances_per_batch`, `shared_buffer_capacity`.
- `scripts/SmokeBuildingLodInstancer130.ps1` prints `below_thresh=...`; `scripts/BenchBuildingLodInstancer130.ps1` prints `BliAvgInstsPerBatch`, `BliSharedBufCap`, `BliBelowThreshold`.
- `tests/V13Step34Checks.ps1`: checks `FindSlotFast` zero-alloc (11/11 hot methods), standalone `<8` bypass (`below_threshold=1`), and `4×8+3=35 → 1 batch / 4 overflows eliminated`.
- **Offline regression suites & embedding verification:**
  - Embedded `CS1Turbo.Resources.cs1turbo-buildings-win.bundle` SHA256 verified byte-identical to disk (`11,763 B`, `B4B91F97EB305A42C0D52644D8E42AD11CB2C4324D1E814710C871BBBB941D17`) in both:
    - Release `build/clean-123/off/CS1Turbo.dll` (`290,816 B`, `6A18EE5215E6BC7838EC1993855B7E82F8A025D71152E5C932D48284C4FA4739`)
    - Diag `build/v13-diag/RENDER_DIAG/CS1Turbo.dll` (`356,352 B`, `4DB1F29AF0ADF9F0077A6F818644D45E1178989F2E2A1443BE795B5CCF1FC5B6`)
  - `V13Step32bChecks`, `V13Step22Checks`, `V123Checks`: **PASS (exit 0)**.
  - `V13Step34Checks`, `V13Step33Checks`, `V13Step20Checks` + `BenchBuildingLodInstancer130 -SelfTest`: all build, exclusion, IL zero-alloc (`11/11` hot methods in BLI), unit, protocol, and SelfTest checks **PASS** *(only live preflight blocked by running `LosslessScaling` PID `2996` in tray — close before running live A/B)*.
- **Independent read-only review (`8b1e2db4-84c9-432a-8b27-b71701d99be3`):** **0 CRITICAL / 0 HIGH**.
  - Resolved after review: branch-nested `tex2D` → `tex2Dgrad`/`tex2Dlod`, removed unused `EvaluateBuildingPrePass`, plus `SHADOW_COORDS(9)` guard fixing `SHADOWS_DEPTH`.
  - `LOW` (optional follow-up): cold-path `dstMat` leak on exception in `RegisterPrefabCold`; `PSObject.Properties` guards on `flush_errors`/`overflows_eliminated` in `SmokeBuildingLodInstancer130.ps1`.
  - `INFO`: overflow-only gate runs before `_rejectedPrefabs` scan (minor telemetry skew); Unity 5.6 full-buffer `SetData` uploads up to allocated capacity (`1.57 MB` if grown to `16,384`).

### Live Final A/B Results (`132c8638555f`, 30 s 1× Dense Center, bundle `B4B91F97...`, commit `fb319de`)
- **Verdict:** **`PASS` (opt-in experimental OFF)** — Option B overflow-only shared-buffer refactor reversed the pre-refactor `−2.8%` regression into a clean **`+3.2%` FPS** win, pushed **`GpuActive` below `18.0 ms` (`17.61 ms`)**, and restored full night bright-window parity.
- **Unfiltered metrics (`BASE = TI+BPC+NLC+NNO+VLI, SSC=0, BLI=0` vs `+BLI`):**
  - `FPS`: **`37.76 → 38.98` (`+1.22`, `+3.2%`)** | `FrameTime`: `26.48 → 25.66 ms` (`−0.82 ms`, `−3.1%`) | `P50`: `25.82 → 25.00 ms` (`−3.2%`)
  - `P99`: `34.80 → 35.54 ms` (`+0.74 ms`, `+2.1%`) | `P99.9`: `42.63 → 39.20 ms` (`−3.43 ms`, `−8.0%`) | `Low1`: `21.21 → 21.51` (`+1.4%`) | `Low01`: `9.93 → 10.42` (`+4.9%`) | `Over33`: `20 → 29`
  - `GpuActive`: **`17.99 → 17.61 ms` (`−0.38 ms`, `−2.1%`)** | `GpuSpan`: `26.36 → 25.54 ms` | `GpuBubble`: `8.38 → 7.93 ms` (`−5.4%`) | `PresentApi`: `0.77 → 0.78 ms`
  - `MainCpuCycles`: `94.13M → 91.19M` (`−3.1%`) | `MainCpuExec`: `6.31 → 6.53 ms` (`+3.5%`) | `MainWait`: `20.28 → 19.19 ms` (`−5.4%`) | `OsNonMainCpu`: `22.16 → 21.81 ms` (`−1.6%`)
  - `Camera.main`: **`6.8147 → 6.2442 ms` (`−8.4%`)** | `BuildingMgrEnd`: `3.7207 → 3.6355 ms` (`−2.3%`)
  - **OS Threads:** `tid 14228` `14.855 → 13.929 ms`, `tid 21616 (main)` `6.313 → 6.573 ms`, `tid 28664` `2.655 → 3.075 ms`.
  - **Submissions & shared-buffer overflow-only telemetry:** `BldRealSubmissions 397 → 305 (−92, −23.2%)` | `RealSubmissions 1,281 → 1,193 (−88, −6.9%)` | `lod_batches = 35` (`avg = 25.03` insts/batch, up from `10.4`) | `lod_instances = 876` | `shared_buffer_capacity = 1024` | `below_threshold = 73` | `overflows_eliminated = 96` | `fallbacks = 78` (`below_threshold=73, constructing=4, prefab_rejected=1, capacity/exc/replay=0`) | `flush_errors = 0` | `tripped = false`
  - **VRAM:** `AdapterDed 3844.4 → 3849.3 MB` | `CitiesLocal 2110.2 → 2115.4 MB` | `CitiesEvicted 290.9 → 290.2 MB` | `CitiesShared 50.8 → 51.0 MB` | `CitiesCopyMaxPct = 0%`
- **GC-separated metrics:** `FpsNoGc`: **`37.93 → 39.14` (`+1.21`, `+3.2%`)** | `GcGen0Delta`: `1 → 1` (symmetric!) | `TopSpikeMs`: `160.96 → 152.80 ms` (`−5.1%`)
- **Visual audit PASS:** `DC VisualDiff(day=2.2093, night=1.2909)`. Quantitative LOD-band audit (`x=5%..95%, y=12%..58%`):
  - `DAY_LOD`: `MAD = 2.302` | `Shaded 46.1 → 46.5 (1.009×)` | `Lit 128.2 → 128.4 (1.002×)`
  - `NIGHT_LOD`: `MAD = 1.235` | `Shaded 45.1 → 45.4 (1.007×)` | `Lit 149.6 → 148.9 (0.995×)`
  - `NIGHT_LIT (>=95)`: `OFF=12,141 (mean=149.6)` vs `ON=12,732 (mean=149.6, cov=1.049)` | **`BRIGHT (>=160)`: `OFF=4,403` vs `ON=4,738` (`cov=1.076`, fully recovered from `0.695`)**
