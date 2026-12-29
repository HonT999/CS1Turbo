# CS1 Turbo v1.3 — Step 3.3: `VehicleLodInstancer` (`DrawMeshInstancedIndirect`)

Status: **Implemented & RX 6500 XT lab-verified — awaiting live Smoke Test & A/B Benchmark** (opt-in `EnableVehicleLodInstancer = false`, default OFF across all presets, `SafeMode`, and Full Rollback).

Target: Break **`GpuActive < 18.0 ms`** (from `19.48 ms` in `TI+BPC+NLC+NNO`) and eliminate `~5,618–8,600` vanilla 16-vehicle LOD buffer overflows without visible visual regression.

---

## 1. IL Audit Summary (`Assembly-CSharp.dll`, Unity `5.6.7f1`)

1. **Single Choke Point:** `Vehicle.RenderLod(RenderManager.CameraInfo, VehicleInfoBase)` handles every distant vehicle LOD flush:
   - `Vehicle.RenderInstance(16 args)` (main mesh + sub-mesh 16-vehicle overflows)
   - `VehicleParked.RenderInstance(2 args)` (main mesh + sub-mesh 16-vehicle overflows)
   - `VehicleManager.EndRenderingImpl(CameraInfo)` (final flush per prefab & `m_subMeshes`)
   - `VortexAI.RenderExtraStuff` (outside `VehicleManager.EndRenderingImpl` → bypassed to vanilla)
2. **LOD Data Layout (`VehicleInfoBase`):**
   - `m_lodMeshCombined1`: single vehicle copy with UVs already remapped into `atlasRect` (`InitMeshData`).
   - `m_lodMaterialCombined`: binds `_MainTex` (`m_lodRgbAtlas`), `_XYSMap` (`m_lodXysAtlas`), `_ACIMap` (`m_lodAciAtlas`), `_AtlasRect`.
   - `m_lodTransforms[0..m_lodCount-1]`: pure 3×4 affine `Matrix4x4` (`Vehicle.Flags.Inverted` applies `scale=(-1,1,-1)`, `det=+1`, and already swaps `lightState (x,y,z,w) -> (y,x,w,z)`).
   - `m_lodLightStates[0..m_lodCount-1]`:
     - `Custom/Vehicles/Vehicle/Default`: `x=5` headlights (`+Z`), `y=5` brake / `0.5` tail (`-Z`), `z=5` left blinker (`-X`), `w=5` right blinker (`+X`). Parked = `(0,0,0,0)`.
     - `Custom/Vehicles/Vehicle/Train`: `x=5, y=0` forward or `x=0, y=5` reversed, `z=w=0`.
   - `m_lodColors[0..m_lodCount-1]`: `.rgb` already `.linear`; `.w = Frame.m_blinkState` (`10.0` active emergency siren, `0.0` otherwise).
3. **Verified Texture Channel Inversions (`AssetImporterTextureLoader.BuildTexture` + `CombineChannels`):**
   - **`_XYSMap`:** `RG` = straight tangent-space normal XY; **`B` = INVERTED specular (`spec = 1 - xys.b`)**.
   - **`_ACIMap`:** `R` = inverted alpha (opaque `Geometry`); **`G` = INVERTED color mask (`colorMask = 1 - aci.g`)**; **`B` = STRAIGHT illumination** (`~0.502` neutral, `>0.55` head/tail/brake, `<0.45` blinkers/sirens for `Default` or night-only passenger windows for `Train`).
4. **Night Factor Global (`_CS1VehNightFactor`):**
   - Computed once per frame in `EndRenderingFinalizer` from `DayNightProperties.instance.m_TimeOfDay`: `dl = (tod < 12) ? (tod - 6) : (18 - tod)` (`+6` noon, `0` horizon, `-6` midnight), `nightFactor = Clamp01((0.5 - dl) * 0.5)`.
   - Zero reflection, zero allocations.
5. **Installed Mod Overlap:** `TM:PE`, `Network Anarchy`, `MoveIt`, `FPS Booster` have no hooks on `Vehicle.RenderLod`. `CSM.BaseGame.dll` references `EndRenderingImpl` (safe: Harmony prefix/finalizer preserves exceptions untouched).

---

## 2. Clean-Room Unity `5.6.7f1` Shader & RX 6500 XT Lab Results

- **Shader:** `unity-lab/Assets/Shaders/CS1Turbo_VehicleLodIndirect.shader` (`CS1Turbo/VehicleLodInstancedIndirect`, SM 4.5, `StructuredBuffer` stride `80 B`, 5 passes: `PrePassBase`, `PrePassFinal` with `#pragma multi_compile_prepassfinal`, `Deferred`, `ForwardBase`, `ShadowCaster` with explicit world-space normal-offset bias + `UNITY_MATRIX_VP`).
- **Bundle:** `assets/bundles/cs1turbo-vehicles-win.bundle` (`10,600 B`, SHA256 `52BF32F6C3A3CFAAC8FB1C460C8FD8D978EB2A8D37D6AB1A059F8186DE9186B7`). Loaded via `bundle.LoadAllAssets<Shader>()`.
- **Tree bundle untouched:** `assets/bundles/cs1turbo-trees-win.bundle` (`22,780 B`, SHA256 `960799CD4538689F5D4ADEE2F55F442BEB839D1E7172D07D0DEEB608D88E17F8`).

### Lab Verification (`AMD Radeon RX 6500 XT`, DX11 SM 50, `4051 MB` VRAM)

- **Bundle checks:** `asset_bundle_ok: true` (`4/4`), `tree_bundle_ok: true` (`3/3`), `vehicle_bundle_ok: true` (`1/1`).
- **All 10/10 `vehicle_checks` supported & visually verified:**
  - `DeferredLighting_Day`: `Default` (`visible=29.50%`, `shadow=5.47%`, `lum=97.7`), `Train` (`lum=97.1`).
  - `DeferredLightingHDR_Day`: `Default` (`visible=29.51%`, `shadow=5.48%`, `lum=97.8`), `Train` (`lum=97.2`).
  - `DeferredLightingHDR_Night`: `Default` (`visible=7.14%`, `bright=0.49%` — warm headlights, coral/red brake & taillights, amber blinkers & siren bar, parked vehicle dark, zero HDR blow-out); `Train` (`visible=7.72%`, `bright=3.44%`, `lum=101.7` — directional cab headlights + warm glowing passenger windows, zero HDR blow-out).
  - `DeferredShading_Day` & `Forward_Day`: parity within ~1–4/255.
- **Synthetic 1,024-vehicle throughput (`DeferredLighting`):**

| Mode | Draws | Submit ms | Total ms | Speedup vs Classic |
| --- | ---: | ---: | ---: | ---: |
| `Classic_DrawMesh` | `1,025` | `0.5536` | `3.3122` | `1.00×` |
| `VanillaStyle_Batch16` | `65` | `0.0921` | `0.5758` | `5.75×` |
| **`VehicleLodIndirect`** | **`2`** | **`0.0046`** | **`0.3716`** | **`8.91×` total / `120×` submit** |

*(Note: Synthetic lab results prove shader/hardware correctness and draw-call collapse only — they do NOT automatically prove in-game CS1 FPS gains.)*

---

## 3. Architecture (`src/Optimizations/VehicleLodInstancer.cs`)

- **Opt-in flag:** `EnableVehicleLodInstancer = false` (reset to `false` in `ApplyProfile`, `ApplyVisualPreset`, `SafeMode`, `DisableExperimentalOptimizations`, and `FullRollbackToVanilla`).
- **Eligibility:** Accepts only `Custom/Vehicles/Vehicle/Default` (`57/81` loaded prefabs) and `Custom/Vehicles/Vehicle/Train` (`20/81`) — covering **`77/81` (`95%`)** of loaded vehicles. Ships, aircraft, underground LODs, four-color LODs, InfoModes, and calls outside `VehicleManager.EndRenderingImpl` automatically fall back to vanilla.
- **Pools:** Bounded `MaxTrackedPrefabs = 128`, `MaxInstancesPerFrame = 16,384`, `InitialPerPrefab = 64` → `MaxPerPrefab = 2,048` with delayed buffer retirement (`8` frames).
- **Safety:** Zero hot-path allocations (`10` hot methods: `0 newobj/newarr/box`), `ReplayUnflushedToVanilla` on flush exception (no disappearing vehicles), 3-error circuit breaker, and proven 5-step DX11 `ReleaseAllBuffers()`.
- **Diagnostics (`#if RENDER_DIAG` only, excluded from Release DLL):** `SET_OPT ... VLI=0|1`, `vehicle_lod_instancer` JSON section (incl. `overflows_eliminated` & `fallbacks_by_reason`), one-shot `ATLAS DIAG` logger.

---

## 4. Next Live Validation Commands (Run Smoke First!)

### Step 3.3d-1 — Short Fail-Fast Smoke Test (Dense Center, Frozen Day/Night PNGs + 15s active 1×)
Also reports `NetLaneCache` `0e61aa4` live verification (`mismatches_delta`, `cached_entries`):

```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\SmokeVehicleLodInstancer130.ps1 -Run -CaptureScreenshots
```

### Step 3.3d-2 — Single-Launch A/B Benchmark (Only After Smoke Passes)
Compares `BASE` (`TI+BPC+NLC+NNO, SSC=0`) vs `VLI` (`+VehicleLodInstancer`):

```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\BenchVehicleLodInstancer130.ps1 -Run -CaptureScreenshots
```

*(Append `-IncludeOutskirts` to also capture the saved Outskirts pose in the same launch.)*
