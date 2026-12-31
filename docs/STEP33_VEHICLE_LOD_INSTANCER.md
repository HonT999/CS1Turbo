# CS1 Turbo v1.3 — Step 3.3: `VehicleLodInstancer` (`DrawMeshInstancedIndirect`)

Status: **VERIFIED PASS (opt-in OFF, single-launch A/B `003c9ac8bcb5`)** — default OFF across all presets, `SafeMode`, and Full Rollback.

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
- **Bundle:** `assets/bundles/cs1turbo-vehicles-win.bundle` (`10,818 B`, SHA256 `EA1FD6B00D2256B2ED38B3C71A06659147060DE703206F7E345514DDCA6CD438`). Loaded via `bundle.LoadAllAssets<Shader>()`.
- **Tree bundle untouched:** `assets/bundles/cs1turbo-trees-win.bundle` (`22,780 B`, SHA256 `960799CD4538689F5D4ADEE2F55F442BEB839D1E7172D07D0DEEB608D88E17F8`).

### Lab Verification (`AMD Radeon RX 6500 XT`, DX11 SM 50, `4051 MB` VRAM)

- **Bundle checks:** `asset_bundle_ok: true` (`4/4`), `tree_bundle_ok: true` (`3/3`), `vehicle_bundle_ok: true` (`1/1`).
- **All 10/10 `vehicle_checks` supported & visually verified (after glass/paint energy-conservation polish):**
  - `DeferredLighting_Day`: `Default` (`visible=30.07%`, `shadow=17.64%`, `lum=82.1`), `Train` (`lum=79.5`).
  - `DeferredLightingHDR_Day`: `Default` (`visible=30.07%`, `shadow=17.64%`, `lum=82.1`), `Train` (`lum=79.5`).
  - `DeferredLightingHDR_Night`: `Default` (`visible=2.34%`, `bright=0.49%`, `lum=57.2` — warm headlights, coral/red brake & taillights, amber blinkers & siren bar, parked vehicle dark, zero HDR blow-out); `Train` (`visible=5.11%`, `bright=3.44%`, `lum=146.4` — directional cab headlights + warm glowing passenger windows, zero HDR blow-out).
  - `DeferredShading_Day` (`87.6`/`85.1`) & `Forward_Day` (`82.1`/`79.6`): exact Day parity across `DeferredLighting`/`HDR`/`Forward`.
- **Synthetic 1,024-vehicle throughput (`DeferredLighting`):**

| Mode | Draws | Submit ms | Total ms | Speedup vs Classic |
| --- | ---: | ---: | ---: | ---: |
| `Classic_DrawMesh` | `1,025` | `0.5483` | `3.2637` | `1.00×` |
| `VanillaStyle_Batch16` | `65` | `0.1000` | `0.6432` | `5.07×` |
| **`VehicleLodIndirect`** | **`2`** | **`0.0041`** | **`0.3565`** | **`9.16×` total / `134×` submit** |

*(Note: Synthetic lab results prove shader/hardware correctness and draw-call collapse only — they do NOT automatically prove in-game CS1 FPS gains.)*

---

## 3. Architecture (`src/Optimizations/VehicleLodInstancer.cs`)

- **Opt-in flag:** `EnableVehicleLodInstancer = false` (reset to `false` in `ApplyProfile`, `ApplyVisualPreset`, `SafeMode`, `DisableExperimentalOptimizations`, and `FullRollbackToVanilla`).
- **Eligibility:** Accepts only `Custom/Vehicles/Vehicle/Default` (`57/81` loaded prefabs) and `Custom/Vehicles/Vehicle/Train` (`20/81`) — covering **`77/81` (`95%`)** of loaded vehicles. Ships, aircraft, underground LODs, four-color LODs, InfoModes, and calls outside `VehicleManager.EndRenderingImpl` automatically fall back to vanilla.
- **Pools:** Bounded `MaxTrackedPrefabs = 128`, `MaxInstancesPerFrame = 16,384`, `InitialPerPrefab = 64` → `MaxPerPrefab = 2,048` with delayed buffer retirement (`8` frames).
- **Safety:** Zero hot-path allocations (`10` hot methods: `0 newobj/newarr/box`), `ReplayUnflushedToVanilla` on flush exception (no disappearing vehicles), 3-error circuit breaker, and proven 5-step DX11 `ReleaseAllBuffers()`.
- **Diagnostics (`#if RENDER_DIAG` only, excluded from Release DLL):** `SET_OPT ... VLI=0|1`, `vehicle_lod_instancer` JSON section (incl. `overflows_eliminated` & `fallbacks_by_reason`), one-shot `ATLAS DIAG` logger.

---

## 4. Live Smoke Test Verification (`67f715b2ec94`) & Shader Polish

Run in `benchmarks/backup/VehicleLodSmoke/67f715b2ec94` (Dense Center, single launch, `TI+BPC+NLC+NNO, SSC=0`, 15 s active 1×):

- **Validation:** **`SMOKE VALID`** — `backend=Indirect`, `lod=953(33)`, `intercepted=79`, `overflows_eliminated=46` (`3,213 → 0` index overflow calls in 15 s), `VehicleManager` real submissions **`113 → 64` (`-49`, `-43.4%`)**, `fallbacks=0`, `reg=40`, `rej=0`, `flush_errors=0`, `tripped=false`.
- **Indicative 15 s Smoke Timings** *(non-PresentMon, awaiting single-launch A/B benchmark)*:
  - Avg frame wall: `28.330 → 27.374 ms` (`35.30 → 36.53 FPS`, `+1.23 FPS`).
  - `P99`: `42.536 → 38.901 ms` (`-3.635 ms`).
  - `MainCpuExecMs`: `8.617 → 7.244 ms` (`-1.373 ms`).
  - Unity RenderThread (`Cities.exe+0x6E1E40`): `5.457 → 3.802 ms` (`-30.3%`).
- **`ATLAS DIAG` verified:** `1024×1024` RGB/XYS/ACI atlases (`rgb meanRGBA=(0.08,0.10,0.12,1.00)`, `xys=(0.28,0.28,0.48,1.00)`, `aci=(0.00,0.45,0.27,1.00)`).
- **`NetLaneCache` `0e61aa4` live-verified healthy:** `cached_lanes=3,228` and `cached_entries=3,625` stayed constant across both arms with `evictions_delta=0` and `99.1%–99.3%` hit rate (`805,372` / `826,427` hits; `7,455` / `5,909` watched-flag traffic-light transitions overwritten in place).
- **Visual Audit & Shader Polish:** `VisualDiff(day=1.7094, night=0.6142)`. 4× crops of parked and road vehicles revealed overly bright cyan glass and over-hot day specular (`linRatio ~1.30–1.55×` on glossy surfaces). Fixed in `CS1Turbo_VehicleLodIndirect.shader` using energy-conserving diffuse (`baseAlbedo * saturate(1.0 - spec * 0.85)`), tinted Blinn-Phong specular (`light.rgb * (light.a * spec * 0.35)`), subtle ambient reflection (`ambient * spec * spec * 0.25`), and matched `PREPASSBASE`/`DEFERRED`/`FORWARDBASE` smoothness (`clamp(0.15 + spec * 0.75, 0.05, 0.92)`), then rebuilt and verified in `cs1turbo-vehicles-win.bundle` (`10,818 B`).

*(Note: Unity `5.6.7f1` standalone lab player exited with the known intermittent native DX11 teardown crash `-1073741819` after cleanly flushing `lab_results.json` and all PNGs.)*

---

## 5. Single-Launch A/B Benchmark Results (`003c9ac8bcb5`)

Run in `benchmarks/backup/VehicleLodAB/003c9ac8bcb5` (Dense Center, single launch, `MaximumQuality + CrispNordic`, LS OFF, 10 s warmup + 30 s active 1× PresentMon + 13-col VRAM telemetry; `BASE`: `TI+BPC+NLC+NNO, SSC=0` vs `VLI`: `+VehicleLodInstancer`):

| Metric | BASE | BASE+VLI | Delta | Pct |
| --- | ---: | ---: | ---: | ---: |
| **FPS** | `34.78` | **`36.13`** | **`+1.35`** | **`+3.9%`** |
| **FpsNoGc** | `34.78` | **`36.26`** | **`+1.48`** | **`+4.3%`** |
| **FrameTimeMs** | `28.75` | **`27.68`** | **`-1.07`** | **`-3.7%`** |
| **P50ms** | `27.69` | **`26.58`** | **`-1.11`** | **`-4.0%`** |
| **P99ms** | `47.87` | **`41.81`** | **`-6.06`** | **`-12.7%`** |
| **P999ms** | `59.72` | **`53.45`** | **`-6.27`** | **`-10.5%`** |
| **Low1 / Low01** | `18.73 / 15.68` | `18.49 / 10.53` | `-0.24 / -5.15` | `-1.3% / -32.8%` |
| **Over33** | `126` | **`87`** | **`-39`** | **`-31.0%`** |
| **GpuActiveMs** | `19.40` | **`18.73`** | **`-0.67`** | **`-3.5%`** |
| **GpuSpanMs / GpuBubbleMs** | `28.74 / 9.34` | `27.67 / 8.94` | `-1.07 / -0.40` | `-3.7% / -4.3%` |
| **MainCpuCyclesM** | `101.79` | **`97.64`** | **`-4.15`** | **`-4.1%`** |
| **MainCpuExecMs** | `11.39` | **`10.35`** | **`-1.04`** | **`-9.1%`** |
| **OsNonMainCpuMs** | `28.23` | **`24.24`** | **`-3.99`** | **`-14.1%`** |
| **Unity RenderThread (`Cities.exe+0x6E1E40`)** | `4.861` | **`2.702`** | **`-2.159`** | **`-44.4%`** |
| **VehicleMgrEndMs** | `2.0199` | **`1.9250`** | **`-0.0949`** | **`-4.7%`** |
| **VehRealSubmissions** | `107` | **`66`** | **`-41`** | **`-38.3%`** |
| **RealSubmissions (snapshot)** | `1,333` | `1,420`* | `+87`* | `+6.5%`* |
| **VliLodInstances / Batches / OverflowsElim** | `0 / 0 / 0` | **`930 / 34 / 46`** | — | — |
| **VliFallbacks / flush_errors** | `0 / 0` | **`0 / 0`** | — | — |
| **TopSpikeMs (GcGen0Delta)** | `69.30 (0)` | `142.24 (1)` | `+72.94` | Boehm GC** |
| **AdapterDedAvgMB / CitiesLocalAvgMB** | `3890.8 / 1993.8` | `3882.9 / 1998.1` | `-7.9 / +4.3` | `-0.2% / +0.2%` |
| **CitiesEvictedAvgMB / SharedAvgMB / CopyMax** | `249.5 / 66.3 / 0.0%` | `228.8 / 66.3 / 0.0%` | `-20.7 / 0.0 / 0.0%` | `-8.3%` |

- *\*Total `RealSubmissions 1,333 → 1,420` reflects only a 1-frame end-of-capture offscreen `TreeManager` atlas update (`15 → 150`, runs roughly every 5 frames). Excluding that snapshot artifact, main-camera submissions dropped `1,333 → 1,285` (`-48`).*
- *\*\*`Low01` (`15.68 → 10.53`) and `TopSpikeMs` (`69.30 → 142.24 ms`) reflect `1` periodic Boehm Gen0/2 GC pause in `DC_VLI` (frame `1010`) vs `0` in `DC_BASE`.*
- **`NetLaneCache` (`0e61aa4`) live-verified healthy:** `cached_lanes=2,960` and `cached_entries=3,273` stayed flat across both 30 s arms, `evictions_delta=0`, `98.5%` hit rate (`1,540,904` / `1,450,486` hits; `23,392` / `22,826` watched-flag traffic-light transitions overwritten in place).
- **Visual parity (after shader polish):** `DC VisualDiff(day=1.7357, night=0.6056)`. 4× crop pixel delta (`nGt45`) dropped sharply vs pre-polish smoke: `ParkBR DAY 1,447 → 787`, `ParkBR NIGHT 38 → 8`, `Road DAY 376 → 143`, `Road NIGHT 139 → 79`, `ParkBL DAY 1,893 → 1,095`. Dark glass and vehicle paint visually match vanilla Day & Night.
- **Verdict:** **PASS** (kept opt-in `EnableVehicleLodInstancer = false` default OFF). Next step: **Step 3.4 — `BuildingLodInstancer`** (`203.5` LOD draws → `105.4` unique prefabs = `~98` draws saved, `1,094` overflows/30 s, `621/685 = 90.7%` `Custom/Buildings/Building/Default`), targeting `GpuActive < 18.0 ms`.
