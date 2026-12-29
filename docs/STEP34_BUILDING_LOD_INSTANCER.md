# CS1 Turbo v1.3 — Step 3.4: `BuildingLodInstancer`

**Branch:** `v1.3-rendering` (base checkpoint: `31d0aa8`, tag `v1.3-step33-ab-verified`)  
**Status:** Steps **3.4a–3.4d COMPLETE (offline & RX 6500 XT lab verified)** — awaiting live Smoke Test (`SmokeBuildingLodInstancer130.ps1`).  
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
  - Size: **`10,556 B`**
  - SHA256: **`DE9FDA6B258C4C63CC19537B161500F76B8CAA6D774741710D87F99775339F84`**
  - Existing tree (`960799CD...`) and vehicle (`EA1FD6B0...`) bundles verified **unchanged**.
- **RX 6500 XT Lab Results (`unity-lab/Builds/Player/LabResults/lab_results.json`):**
  - `building_bundle_check = loadAll(1/1_found)`, **`building_bundle_ok = true`** (6/6 checks PASS): `shader_load`, `indirect_support`, `structured_buffer_bind` (`28.15%`), `skirt_stretch` (`1.44%`), `night_emission` (`1.84%`), `object_color_map_lookup` (`14.34%`).
  - Visual inspection of `BuildingBundle_DeferredLightingHDR_Day.png` and `_Night.png`: crisp solid un-sliced warm night windows, neutral `0.753` dark, proportional cool-white neon, stretched concrete skirts with matching shadows, burned/abandoned buildings properly darkened and unlit.
  - Synthetic `1,024`-building benchmark (`building_bench`, DeferredLighting HDR):
    - `Classic_DrawMesh`: `1,024` draws | `0.6192 ms` submit | `6.5628 ms` total
    - `VanillaStyle_Batch8`: `128` draws | `0.2324 ms` submit | `6.4908 ms` total
    - `BuildingLodIndirect`: **`1` draw** | **`0.0113 ms` submit (`54.8×` vs Classic, `20.6×` vs Batch8)** | `6.8417 ms` total *(synthetic full-screen HDR test; does NOT prove in-game CS1 FPS gains)*
  - Note: standalone `InstancingLab.exe` hit the known intermittent native DX11 teardown `exit=-1073741819` *after* flushing `lab_results.json` and both PNGs cleanly.

---

## 3.4c — Opt-In Implementation & Safeguards

- `src/Optimizations/BuildingLodInstancer.cs` (C# 3.0 / `.NET 3.5`, zero hot-path allocations across all 10 hot methods):
  - Pools: `MaxTrackedPrefabs = 512`, `MaxInstancesPerFrame = 16384`, `InitialPerPrefab = 32`, `MaxPerPrefab = 2048`, `MaxRetiredBuffers = 512`, `RetireDelayFrames = 8`, `InstanceDataStride = 96`, `VanillaBatchCap = 8`.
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

### Live Smoke Test (run FIRST)
```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\SmokeBuildingLodInstancer130.ps1 -Run -CaptureScreenshots
```

### Live Single-Launch A/B Benchmark (run AFTER Smoke passes, in elevated PowerShell)
```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\BenchBuildingLodInstancer130.ps1 -Run -CaptureScreenshots
```
Baseline = `BPC=1 TI=2 ALLSRC=1 SSC=0 NLC=1 NNO=1 VLI=1 BLI=0`; toggles only `BLI=1`. Reports both complete unfiltered metrics and GC-separated metrics (`FpsNoGc`, `GcGen0Delta`, `TopSpikeMs`).
