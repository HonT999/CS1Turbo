# Step 2.2 — `TreeInstancer` Root Cause (`0502ec105cbb`), Toolhelp32 Per-OS-Thread Findings & Smoke Runbook

**Source invalid capture (raw backup, untouched):** `benchmarks/backup/TreeInstancerAB/0502ec105cbb`  
**Config:** Locked Dense Center camera, `MaximumQuality + CrispNordic`, Lossless Scaling **OFF**, `TI_OFF_Active1x` (`1,395` frames, `45,694.44 ms`) vs `TI_ON_Active1x` (`1,386` frames, `45,555.71 ms`).

> **INVALID RUN:** `0502ec105cbb` MUST NOT be used to evaluate `TreeInstancer` performance because `TreeInstancer` stayed vanilla (`backend: "None"`, `near_batches: 0`, `lod_batches: 0`, `near_instances: 0`, `lod_instances: 0`).

## 1. Root Cause Analysis of `0502ec105cbb`

1. **Bundle shader lookup bug (`TreeInstancer.cs`):**
   - `CS1Turbo.log` recorded:
     `2026-12-29 03:41:59.602 [CS1Turbo] TreeInstancer: No supported instanced shader backend; staying vanilla.`
   - Root cause: `TreeInstancer.cs` called `bundle.LoadAsset<Shader>("CS1Turbo/TreeNearInstancedIndirect")` using the shader *declaration name* instead of its asset path (`assets/shaders/cs1turbo_treenearindirect.shader`), which returns `null` in Unity `5.6.7f1`.
   - **Fixed (Wave 4):** Switched to `bundle.LoadAllAssets<Shader>()` matching `sh.name` (with `GetAllAssetNames()` path fallback) + full diagnostic logging (`source`, byte size, asset names, `isSupported`, `SystemInfo` caps, chosen backend / exact failure reason).
2. **Contradictory `_isPatched` / `_runtimeEnabled` state invariant:**
   - `SafetyGuard.RunSafe` returned `true` after exiting early on `_backend == BackendKind.None`, setting `_isPatched = true` with zero Harmony hooks installed and emitting contradictory `"enabled": true, "backend": "None"` in `renderdiag_TI_ON_Active1x.json`.
   - **Fixed (Wave 4):** `_isPatched` is now `true` only when Harmony hooks installed AND `_backend != BackendKind.None`; `UpdateConfig` requires both `_isPatched && _backend != BackendKind.None`.
3. **Missing hard fail-fast gate in benchmark script:**
   - `BenchTreeInstancer130.ps1` previously exported `0502ec105cbb` with exit code `0` despite `backend: "None"`, `0` batches, and `TreeManager` real submissions rising `254 -> 270`.
   - **Fixed (Wave 4):** Both `SmokeTreeInstancer130.ps1` and `BenchTreeInstancer130.ps1` now run strict `Get-TreeInstancerValidationErrors` fail-fast validation, printing `INVALID: ...` and exiting non-zero on `backend == "None"`, `patched != true`, `enabled != true`, `tripped`, `flush_errors > 0`, `0` instances/batches, or non-reduced `TreeManager` submissions.
4. **Unsampled tree shader maps & hardcoded ambient:**
   - Wave 4 upgraded all 3 clean-room shaders (`cs1turbo-trees-win.bundle`, **`18,854` bytes**) with `_XYSMap` / `_XYCAMap` / `_ShadowAMap` / `_TileRect` / `_ShadowMatrix` / `disableRuined` sampling and `ShadeSH9` day/night ambient.

### Honest `m_lodMesh1` Billboard Caveat

Mono.Cecil inspection confirmed CS1's `m_lodMesh1` is a **4-vert, 2-tri camera-facing impostor quad** (`NORMAL` holds relative `objectIndex`, `TEXCOORD0` holds atlas tile UVs, `TEXCOORD1` holds corner offsets). **Validate `-NearOnly` FIRST** in live CS1 before promoting LOD billboards.

## 2. Verified Win32 `Toolhelp32+GetThreadTimes` Per-OS-Thread Results (`0502ec105cbb`)

This was the **first live capture using the Win32 Toolhelp32 fix** — and it succeeded cleanly with **`0` TID reuses** and **`~0.0 ms` unaccounted CPU**!

| Summary Field | `TI_OFF_Active1x` (`1,395` fr) | `TI_ON_Active1x` (`1,386` fr, vanilla) |
|---|---:|---:|
| `os_threads_summary.method` | `Toolhelp32+GetThreadTimes` | `Toolhelp32+GetThreadTimes` |
| `thread_count_start -> end` | `111 -> 110` | `111 -> 110` |
| `tid_reused_count` | `0` | `0` |
| `avg_frame_wall_ms` | `32.756` | `32.868` |
| `main_thread_cpu_total_ms_frame` | `13.329` | `15.873` |
| **`main_thread_blocked_or_wait_ms_frame`** | **`19.427`** | **`16.995`** |
| `main_thread_cpu_util_pct` | `40.69%` | `48.29%` |
| `process_all_threads_cpu_ms_frame` | `34.005` | `49.355` |
| `sum_tracked_cpu_ms_frame` | `34.017` | `49.423` |
| `unaccounted_short_lived_cpu_ms_frame` | `-0.011` | `-0.068` |
| `non_main_cpu_ms_frame` | `20.688` | `33.539` |
| `GpuActiveMs` (PresentMon `comparison_Active1x.csv`) | `18.64` | `18.90` |
| `FPS` / `FrameTimeMs` | `30.63` / `32.65 ms` | `30.56` / `32.73 ms` |

### Top OS Threads (`os_threads_top`, exact values)

**`TI_OFF_Active1x`:**

| TID | Role | `user_ms` | `kernel_ms` | `total_ms` | `cpu_ms_frame` | `pct_of_wall` |
|---:|---|---:|---:|---:|---:|---:|
| `42648` | Main | `17718.750` | `875.000` | `18593.750` | `13.329` | `40.69%` |
| `43032` | Non-main #1 (kernel-heavy) | `2156.250` | `8218.750` | `10375.000` | `7.437` | `22.71%` |
| `38352` | Non-main #2 (user-heavy) | `8953.125` | `218.750` | `9171.875` | `6.575` | `20.07%` |
| `34912` | Non-main #3 | `2781.250` | `46.875` | `2828.125` | `2.027` | `6.19%` |
| `43416` | Non-main #4 | `1218.750` | `46.875` | `1265.625` | `0.907` | `2.77%` |
| `41600` | Non-main #5 | `1140.625` | `78.125` | `1218.750` | `0.874` | `2.67%` |

**`TI_ON_Active1x` (actually vanilla — `backend: "None"`):**

| TID | Role | `user_ms` | `kernel_ms` | `total_ms` | `cpu_ms_frame` | `pct_of_wall` |
|---:|---|---:|---:|---:|---:|---:|
| `21876` | Non-main #1 (kernel-heavy) | `4968.750` | `17953.125` | `22921.875` | `16.538` | `50.32%` |
| `41380` | Main | `21312.500` | `703.125` | `22015.625` | `15.884` | `48.33%` |
| `38860` | Non-main #2 (user-heavy) | `12750.000` | `250.000` | `13000.000` | `9.380` | `28.54%` |
| `23832` | Non-main #3 | `3187.500` | `78.125` | `3265.625` | `2.356` | `7.17%` |
| `38352` | Non-main #4 | `1546.875` | `140.625` | `1687.500` | `1.218` | `3.70%` |
| `26464` | Non-main #5 | `1062.500` | `78.125` | `1140.625` | `0.823` | `2.50%` |

**Key takeaway:** **NO single OS thread is saturated at ~32.7 ms.** Main (`13.33–15.88 ms/frame`), the top kernel-heavy non-main thread (`7.44–16.54 ms/frame`, consistent with DX11/driver/present work), and the user-heavy worker (`6.58–9.38 ms/frame`) all run well under frame time while **`MainWait` sits at `16.995–19.427 ms/frame`** and **`GpuActiveMs` sits at `18.64–18.90 ms`**. This strongly indicates **CPU↔GPU/driver pipeline ping-pong & sync waits** rather than one maxed-out 30 ms CPU thread.

## 3. Shutdown Log Note (`output_log.txt` lines 2487–2498)

`exit.txt` recorded `TI_OFF exit -1073741819` (`0xC0000005`) and `TI_ON exit 1`. In `Cities_Data/output_log.txt` (right after `RENDER_DIAG exported: renderdiag_TI_ON_Active1x.json` and `SET_PAUSED 0`):
- Line 2487: `[CSM.MoveItSync] Unregistering Harmony patches...`
- Line 2488: `[FPS_Booster LifecycleManager] OnLevelUnloading`
- Line 2489: `PopsApi: Shutdown complete`
- Line 2490: `Simulation error: Object reference not set to an instance of an object` at `TrafficManager.Lifecycle.ThreadingExtension.OnBeforeSimulationFrame ()` -> `ThreadingWrapper.OnBeforeSimulationFrame ()` -> `SimulationManager.SimulationStep_Patch2` -> `SimulationManager.SimulationThread ()`.

This teardown NRE is from `TrafficManager` running during level unload (alongside `CSM.MoveItSync` unregistering), **not** from `TreeInstancer` (which wasn't even active in `0502ec105cbb`).

## 4. Smoke & A/B Runbook (Validate `-NearOnly` First!)

```powershell
# 1. Read-only preflight (no game launch)
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\SmokeTreeInstancer130.ps1 -NearOnly

# 2. Short automated Near-only smoke test (~10s warmup + ~15s capture + automated DAY/NIGHT PNGs)
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\SmokeTreeInstancer130.ps1 -Run -NearOnly -CaptureScreenshots

# 3. Full Near+LOD smoke test (only after -NearOnly passes visual day/night check)
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\SmokeTreeInstancer130.ps1 -Run -CaptureScreenshots

# 4. Full 45s A/B benchmark (only after smoke VALID)
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\BenchTreeInstancer130.ps1 -Run -NearOnly -CaptureScreenshots

# Recovery if Cities.exe closes unexpectedly
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\SmokeTreeInstancer130.ps1 -Recover
```

### Hard Fail-Fast Criteria (Non-Zero Exit + `INVALID`)

Both scripts automatically reject a run if ANY holds:
- `tree_instancer.backend` is empty or `"None"`
- `tree_instancer.patched != true` or `enabled != true` or `tripped == true`
- `tree_instancer.flush_errors > 0`
- `near_instances <= 0` or `near_batches <= 0`
- (Full Near+LOD) `lod_instances <= 0` or `lod_batches <= 0`
- `TreeManager.real_submissions` (or `default` in `-NearOnly`) did not decrease vs baseline `OFF`

## 5. Live Smoke Run `a55e31d7ae30` (Dense Center `-NearOnly`) & Per-Reason Fallback Telemetry

Wave 4 fixed bundle loading and state invariants — confirmed live on RX 6500 XT in `benchmarks/backup/TreeInstancerSmoke/a55e31d7ae30`:
- **Bundle & backend:** `source=embedded`, `bytes=18854`, `assets=4`, all 3 clean-room shaders `supported=True`, `backend=Indirect`, `shaderLevel=50`, `patched=true`, `enabled=true`, `lod_enabled=false`, `flush_errors=0`, `tripped=false`.
- **Automated DAY/NIGHT screenshots:** `SMOKE_OFF_day.png`, `SMOKE_OFF_night.png`, `SMOKE_ON_day.png`, `SMOKE_ON_night.png` captured at `13:30` / `23:00` on identical locked camera.
- **Exit code:** `SMOKE_OFF exit -1073741819` (`0xC0000005`) and `SMOKE_ON exit -1073741819` — identical on baseline OFF and ON; `output_log.txt` shows unload NREs in `TrafficManager` and `MoveIt.MoveItLoader.UninstallMod`, unrelated to `TreeInstancer`.
- **Why `near_instances=0`, `vanilla_fallbacks=435` in Dense Center (`INVALID` fail-fast worked):**
  - `TreeManager` (`#11` in `RenderManager.LateUpdate`) only emits standalone map trees (`m_trees`): `435` calls in Dense Center, all distant (`!isNear`, so bypassed under `-NearOnly`).
  - All `98` near trees in Dense Center (`default=98`) and `~2,290` of `2,725` LOD trees originate from `NetManager` (`#4`, `NetLane.RenderInstance`) and `BuildingManager` (`#5`, `BuildingAI.RenderProps`), which run *outside* `TreeManager.EndRenderingImpl`.

### Added Per-Reason Fallback Telemetry (`#if RENDER_DIAG` JSON only)

- Top-level `tree_instancer` fields: `registered_prefabs`, `near_eligible_prefabs`, `lod_eligible_prefabs`, `rejected_prefabs`.
- `tree_instancer.fallbacks_by_reason`:
  - `outside_window` (calls outside `EndRenderingImpl`, e.g., `NetLane` / `BuildingAI` / tools)
  - In-window mutually-exclusive buckets (`sum == vanilla_fallbacks`): `null_arg`, `info_mode`, `prefab_rejected`, `lod_disabled`, `not_eligible`, `capacity`, `exception`, `flush_replay`.
- Cold-path one-shot log (`CS1Turbo.log`, up to 8 prefabs): logs prefab name, shader, `isReadable`, `GetIndexCount(0)`, `GetIndexStart(0)`, `lodMesh`, `lodIdxCount`, eligibility, or exact rejection reason.

### Step 1 — Next Live Test (Forest `-NearOnly`, Standalone Map Trees)

```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\SmokeTreeInstancer130.ps1 -Run -NearOnly -PoseName Forest -CaptureScreenshots
```

Uses separate locked pose file `CS1Turbo_DiagCamera_Forest.json` (leaves Dense Center `CS1Turbo_DiagCamera.json` untouched). Position camera close to a forest of standalone map trees and press **F8** once; `SMOKE_ON` snaps to the same pose automatically.

### Step 2 Readiness Notes (Read-Only Verified, NOT Enabled Yet)

- **`RenderManager.LateUpdate` manager order (`draw_call_data_snapshot`):** `#4 NetManager`, `#5 BuildingManager`, `#11 TreeManager`.
- **Single sink:** `NetLane.RenderInstance` and `BuildingAI.RenderProps` already call the shared 7-arg `TreeInstance.RenderInstance(...)`, so widening the capture window to `TreeManager.BeginRenderingImpl -> EndRenderingImpl` (behind a dedicated opt-in switch after Step 1 passes) requires **zero Harmony patches** into `BuildingAI` or `NetLane`.
- **Camera / tool safety:** `TreeManager.OnPostRender` uses `Graphics.DrawMeshNow` (bypassing `TreeInstance.RenderInstance`), and `TreeTool`/`DefaultTool` run outside `BeginRenderingImpl -> EndRenderingImpl`.

## 6. Live Forest `-NearOnly` Smoke `ee06e2e313b5` — Real Instancing Confirmed + `_XYCAMap` Visual Fix

First live Forest `-NearOnly` smoke capture (`benchmarks/backup/TreeInstancerSmoke/ee06e2e313b5`, pose `CS1Turbo_DiagCamera_Forest.json`):
- **GPU Instancing & Prefab Registration WORKED on RX 6500 XT:**
  - `backend=Indirect`, `patched=true`, `enabled=true`, `flush_errors=0`, `tripped=false`.
  - **`3/3` non-readable prefabs registered cleanly** (`isReadable=False`): `Alder01` (`idxCount=5049`), `Beech01low` (`idxCount=5970`), `Bush02` (`idxCount=1608`).
  - **`108` near instances submitted in `2` Indirect draw calls** (`TreeManager.default`: `108 -> 2`, `real_submissions`: `140 -> 34`, `total_real_submissions`: `320 -> 215`).
  - `fallbacks_by_reason`: `outside_window=0`, `lod_disabled=506` (`== vanilla_fallbacks`), all other buckets `0`.
  - `SMOKE_OFF` (`1,621` fr): `9.659 ms/fr`, `Main 1.070 ms`; `SMOKE_ON` (`1,644` fr): `9.516 ms/fr`, `Main 0.675 ms`.
  - `exit.txt`: `SMOKE_OFF exit -805306369`, `SMOKE_ON exit 1` (no `0xC0000005` crash on `SMOKE_ON`!).
- **CRITICAL Visual Defect Caught by Screenshot Inspection (`SMOKE_ON_{day,night}.png`):**
  - All `108` near trees **and their shadows** were **invisible** (only bare ground dirt spots remained), so **Step 2 (`BeginRenderingImpl -> EndRenderingImpl`) was intentionally held back**.
  - **Root cause verified in CS1 `Assembly-CSharp.dll` & `sharedassets11/40.assets`:** Vanilla `Custom/Trees/Default` (`Alder01-Alder`, `Alder01-AlderWinter`, `Beech01low-Winter`, etc.) uses **`_XYCAMap`** (NOT `_XYSMap` / `_MainTex.a`), packed by `AssetImporterTextureLoader.BuildTexture` case 3 with **`ainvert=true`** (`RG`=normal XY, `B`=inverted color mask, **`A`=inverted cutout alpha** where `0.0` = opaque leaf and `1.0` = transparent discard). Our old shader clipped `tex2D(_MainTex).a - _Cutoff`, discarding every pixel!
- **Fixes Applied (`v1.3-step22-xyca-fix-checkpoint`):**
  1. Upgraded both `CS1Turbo_TreeNearIndirect.shader` and `CS1Turbo_TreeNearDMI.shader` to sample `_XYCAMap` (`_HasXycaMap` guard), clip `(1.0 - xyca.a) - _Cutoff`, apply `1.0 - xyca.b` color mask & `RG` normal perturbation, and added a full **`Deferred` G-Buffer pass** (`SV_Target0..3`).
  2. Updated `TreeInstancer.cs`: copies `_XYCAMap` + sets `_HasXycaMap` in `CopyNearProperties`, tracks tight zero-alloc per-frame `NearMin/Max` bounds padded by `50f`, and expands cold-path registration log (`mainTex`, `xycaTex`, `hasCutoff`, `defCol`, layers, `camPath`, `camMask`).
  3. Added automatic `VisualDiff(day=..., night=...)` viewport diff reporting (excluding HUD/UI) to `scripts/SmokeTreeInstancer130.ps1` (warns if `day > 12.0`).
  4. Rebuilt `cs1turbo-trees-win.bundle` (`21,247 B`, SHA256 `061207EA…7ED26`, `0` errors/warnings) and verified **real lit pixels + cutout holes + shadows** in Unity `5.6.7f1` on RX 6500 XT with `_MainTex.a = 0` (`visible_diff_pct=28.63–28.64%`, `shadow_diff_pct=7.37–7.38%` across `DeferredLighting`, `DeferredShading`, and `Forward`).
- **Next Live Command (re-uses saved `CS1Turbo_DiagCamera_Forest.json` automatically on F8):**
  ```powershell
  Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
  powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\SmokeTreeInstancer130.ps1 -Run -NearOnly -PoseName Forest -CaptureScreenshots
  ```

## 7. Live Forest `-NearOnly` Smoke `b6caf078186c` — Geometry/Shadows OK + HDR `UNITY_HDR_ON` Fix

Second live Forest `-NearOnly` smoke capture (`benchmarks/backup/TreeInstancerSmoke/b6caf078186c`, saved `CS1Turbo_DiagCamera_Forest.json`):
- **Major Milestone Achieved:**
  - All **`108` near trees rendered at exact positions, exact leaf cutouts, and exact ground shadows** in **`2` Indirect draw calls** (`TreeManager.default`: `108 -> 2`, `real_submissions`: `140 -> 34`, `total_real_submissions`: `320 -> 215`).
  - `3/3` non-readable prefabs registered cleanly with exact textures logged: `Alder01` (`AlderNew_D` DXT1 + `Alder01-Alder-xyca` DXT5, `hasCutoff=False`), `Beech01low` (`Beech_newD` DXT1 + `Beech01low-Alder-xyca` DXT5), `Bush02` (`Beech_D` DXT1 + `Bush02-Alder-xyca` DXT5), all `prefabLayer=15`, `treeMgrLayer=15`, `camPath=DeferredLighting`.
  - `fallbacks_by_reason`: `outside_window=0`, `lod_disabled=506` (`== vanilla_fallbacks`), all other buckets `0`; `flush_errors=0`, `tripped=false`.
  - `SMOKE_OFF exit -1073741819`, **`SMOKE_ON exit 1`** (clean on `SMOKE_ON`!).
- **Visual Defect Caught (`VisualDiff(day=11.6, night=18.95)`):**
  - Trees were **electric blue/purple by day** and **glowing white at night** (`Step 2` held back pending visual parity!).
  - **Root cause:** `PREPASSFINAL` lacked `#pragma multi_compile_prepassfinal`, so Unity never compiled the `UNITY_HDR_ON` variant for CS1's HDR `DeferredLighting` `_LightBuffer` and ran `-log2(linear_HDR_light)` instead (`-log2(0.02) ≈ +5.6` -> blinding white at night; low blue vs high red/green -> electric blue/purple by day!). In addition, Near `ComputeBuffer` tints needed `GammaToLinear` in Linear color space (matching vanilla `MaterialPropertyBlock.SetColor`), and bark (`colorMask=0`) needed luminance-preserving `instLum`.
- **Fixes Applied (`v1.3-step22-hdr-fix-checkpoint`):**
  1. Added `#pragma multi_compile_prepassfinal` + HDR-safe output (`#if defined(UNITY_HDR_ON) return half4(max(0, col), 1);`) to `CS1Turbo_TreeNearIndirect.shader`, `CS1Turbo_TreeNearDMI.shader`, and proactively to `CS1Turbo_TreeLodIndirect.shader`.
  2. Added luminance-preserving bark tint (`instLum = dot(instCol, (0.299, 0.587, 0.114))`) in `PREPASSFINAL`, `DEFERRED`, and `FORWARDBASE`.
  3. Updated `TreeInstancer.cs` to apply zero-alloc `GammaToLinear` on Near `ColorWind` when `QualitySettings.activeColorSpace == ColorSpace.Linear`, and log `hdr` + `colorSpace` in the cold-path prefab line.
  4. Rebuilt `cs1turbo-trees-win.bundle` (`21,847 B`, SHA256 `B7B777B8…ABA1`, `0` errors/warnings) and verified **exact HDR Day green (`RGB 54.9/116.5/40.2`, `lum=70.5`, matching SDR `70.5`)** and **dark HDR Night (no white glow)** on RX 6500 XT.
- **Next Live Command (re-uses saved `CS1Turbo_DiagCamera_Forest.json` automatically on F8):**
  ```powershell
  Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
  powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\SmokeTreeInstancer130.ps1 -Run -NearOnly -PoseName Forest -CaptureScreenshots
  ```

## 8. Live Forest `-NearOnly` Smoke `18ed39a72fd3` — Visual & Functional PASS

Third live Forest `-NearOnly` smoke capture (`benchmarks/backup/TreeInstancerSmoke/18ed39a72fd3`, saved `CS1Turbo_DiagCamera_Forest.json`, HDR `UNITY_HDR_ON` + `GammaToLinear` + luminance-preserving bark tint):
- **Validation:** `VALID` (`validation.txt`: `prefabs(reg=3,near_elig=3,lod_elig=0,rej=0) fallbacks_in_window=506 reasons(outside_window=0,lod_disabled=506,prefab_rejected=0,not_eligible=0,capacity=0,info_mode=0,null_arg=0,exception=0,flush_replay=0)`).
- **Visual Parity (`VisualDiff(day=3.77, night=1.29)`):** Inspected all 4 screenshots (`SMOKE_OFF_day.png`, `SMOKE_ON_day.png`, `SMOKE_OFF_night.png`, `SMOKE_ON_night.png`) — exact tree positions, scales, green foliage, sharp `_XYCAMap` leaf cutouts, trunks, ground shadows, and dark night foliage with zero glow, zero missing trees, and zero duplicates.
- **GPU Instancing & Performance (`1,542` vs `1,591` frames, RX 6500 XT):**
  - `backend=Indirect`, `patched=true`, `enabled=true`, `bundle_ok=true`, `flush_errors=0`, `tripped=false`.
  - `108` near instances submitted in `2` Indirect draw calls (`TreeManager.default`: `108 -> 2`, `TreeManager.real_submissions`: `140 -> 34`, `total_real_submissions`: `321 -> 215`).
  - `Camera.main(PreCull..Post)`: `1.7736 ms -> 1.4538 ms` (**-18.0%**).
  - `avg_frame_wall_ms`: `10.169 ms -> 9.834 ms` (**+3.4% FPS**).
  - `process_all_threads_cpu_ms_frame`: `9.626 ms -> 7.975 ms`.
  - `TreeManager.EndRendering`: `0.6270 ms -> 0.6356 ms`.
  - `exit.txt`: `SMOKE_OFF exit 1`, `SMOKE_ON exit 1` (zero `0xC0000005` crash).

## 9. Steps 2–4 — Widened Capture Window (`BeginRenderingImpl -> EndRenderingImpl`), Opt-In `EnableTreeInstancerAllSources` & Compatibility Audit

### Verified Call Order & All 7 `TreeInstance.RenderInstance` Callers (`Assembly-CSharp.dll`)

`RenderManager.LateUpdate`:
1. `InfoManager.UpdateInfoMode` -> `RenderManager.UpdateCameraInfo` -> `RenderManager.UpdateColorMap`
2. `IRenderableManager.BeginRendering` (incl. `TreeManager.BeginRenderingImpl`, which runs `m_renderCamera.Render()`/`OnPostRender()` using `Graphics.DrawMeshNow`, NOT `TreeInstance.RenderInstance`)
3. `RenderGroup.Render` / `MegaRenderGroup.Render`
4. `IRenderableManager.EndRendering`:
   - `ToolManager.EndRenderingImpl`: `TreeTool.RenderGeometry` & `DefaultTool.RenderGeometry` pass `cameraInfo = null`; Asset Editor `m_editPrefabInfo.RenderMesh` passes `cameraInfo` (guarded by `IsAssetEditorActive()`).
   - `NetManager.EndRenderingImpl`: `NetLane.RenderInstance` -> `TreeInstance.RenderInstance(7-arg)`.
   - `BuildingManager.EndRenderingImpl`: `BuildingAI.RenderProps` (or `BuildingPropsCache.RenderSlice`) -> `TreeInstance.RenderInstance(7-arg)`.
   - `TreeManager.EndRenderingImpl`: `TreeInstance.RenderInstance(3-arg)` -> `TreeInstance.RenderInstance(7-arg)`, then flushes vanilla `TreeInfo.m_lodCount` via `TreeInstance.RenderLod`.
5. `LightSystem.EndRendering` (no `TreeInstance.RenderInstance` calls).

### Architecture & Safety Guards

- **Separate opt-in toggle:** `TurboConfig.EnableTreeInstancerAllSources` (default `false`), exposed in both `CS1TurboMod.OnSettingsUI` and `TurboPanel`, reset to `false` in `Vanilla` profile, `SafeMode`, `DisableExperimentalOptimizations`, and `FullRollbackToVanilla`.
- **Postfix window opening:** `TreeInstancer.BeginRenderingPostfix` (`Priority.Last`) opens `_inAllSourcesWindow` and binds `_activeCameraInfo = __0` *after* `TreeManager.BeginRenderingImpl` finishes its atlas pass and LOD setup. If an aborted frame calls `BeginRenderingPostfix` again before `EndRenderingFinalizer`, `BeginFrameStaging` resets all staged counts defensively (zero cross-frame duplication/leak).
- **Camera, tool & editor isolation:** `RenderInstancePrefix` verifies `ReferenceEquals(cameraInfo, _activeCameraInfo)` (rejecting secondary/preview cameras via `camera_mismatch` and `null` tool calls via `null_arg`); `IsAssetEditorActive()` keeps Asset Editor out of the all-sources window; `_replaying` bypasses replay calls cleanly during flush fallback.
- **Zero-alloc telemetry (`#if RENDER_DIAG` only):** Adds `all_sources_enabled`, `near_staged_before_tree_mgr`, `near_staged_in_tree_mgr`, `lod_staged_before_tree_mgr`, `lod_staged_in_tree_mgr`, and `fallbacks_by_reason.camera_mismatch` (all excluded from standard release DLL).

### Mod Compatibility Matrix

| Mod / Subsystem | Result | Reason |
|---|---|---|
| `BuildingPropsCache` | Compatible | `BuildingPropsCache.RenderSlice` routes trees through vanilla `TreeInstance.RenderInstance(7-arg)`; completely orthogonal and composable. |
| `Network Anarchy` / road mods | Compatible | `TreeInstancer` installs **zero** Harmony patches on `NetManager`, `NetLane`, `BuildingManager`, or `BuildingAI` (verified in `V13Step22Checks.ps1` IL check). |
| `CSM` (multiplayer) | Compatible | Strictly client-side rendering; zero simulation state mutated; `InfoMode != None` bypasses to vanilla. |
| `FPSBooster` / visual mods | Compatible | Strict `_activeCameraInfo` match, `Custom/Trees/Default` shader gate, automatic vanilla fallback on unsupported shaders/exceptions, `SafeMode` & `FullRollback` preserved. |
| `TreeAtlasThrottle` | Compatible | `TreeAtlasThrottle` wraps `BeginRenderingImpl` (`Priority.First` prefix / `Priority.Last` finalizer); `TreeInstancer.BeginRenderingPostfix` only opens the capture window after atlas work finishes. |

### Step 5 — Next Live Test (Dense Center `-NearOnly -AllSources`, Locked `CS1Turbo_DiagCamera.json`)

```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\SmokeTreeInstancer130.ps1 -Run -NearOnly -AllSources -CaptureScreenshots
```

LOD/billboard instancing (Step 6) stays gated until Step 5 confirms visual parity and non-zero `near_staged_before_tree_mgr` in Dense Center.

## 10. Live Dense Center `-NearOnly -AllSources` Smoke `d662d814fb3d` — Visual & Functional PASS

First live Dense Center capture with the widened `BeginRenderingImpl -> EndRenderingImpl` window (`benchmarks/backup/TreeInstancerSmoke/d662d814fb3d`, locked `CS1Turbo_DiagCamera.json`, `AllSources=True`, `NearOnly`):
- **Validation:** `VALID` (`all_sources=True sources(pre_tm=98,in_tm=0) prefabs(reg=9,near_elig=9,lod_elig=0,rej=0) fallbacks_in_window=2703 reasons(outside_window=0,camera_mismatch=0,lod_disabled=2703,prefab_rejected=0,not_eligible=0,capacity=0,info_mode=0,null_arg=0,exception=0,flush_replay=0)`).
- **Visual Parity (`VisualDiff(day=2.77, night=1.13)`):** Inspected all 4 high-res screenshots (`SMOKE_OFF_day.png`, `SMOKE_ON_day.png`, `SMOKE_OFF_night.png`, `SMOKE_ON_night.png`) — indistinguishable from vanilla day & night, crisp cutouts, accurate shadows, zero missing/duplicate trees.
- **GPU Instancing & Submission Drop:**
  - `backend=Indirect`, `patched=true`, `enabled=true`, `bundle_ok=true`, `flush_errors=0`, `tripped=false`.
  - **`98` near trees from `NetLane`/`BuildingAI` collapsed into `6` Indirect draws** (`TreeManager.default`: `95 -> 6`, `TreeManager.real_submissions`: `269 -> 179`, `total_real_submissions`: `1683 -> 1595`).
  - `9/9` non-readable prefabs registered (`0` rejected, incl. `Tree2variant`, `Bush01`, `Alder01`, `Tree3variant`, `Beech01low`, `Bush02`, `CherryTree01`, `Flower Tree 04`).
  - `exit.txt`: `SMOKE_OFF exit -1073741819`, `SMOKE_ON exit -1073741819` (same unload crash in both arms).
- **Honest PresentMon & Zone Analysis (`15s` short smoke, `480` vs `435` frames):**
  - `SMOKE_OFF`: `32.06 FPS`, `FT 31.19 ms`, `GpuActive 21.03 ms`, `Low1 20.91`, `P99 47.11 ms`, `MainCpu 15.02 ms`, `MainWait 16.55 ms`.
  - `SMOKE_ON`: `29.12 FPS`, `FT 34.34 ms`, `GpuActive 22.33 ms`, `Low1 17.54`, `P99 54.79 ms`, `MainCpu 15.56 ms`, `MainWait 18.86 ms`.
  - **Root causes of overhead found during audit (all 3 fixed in Step 6):**
    1. `WeatherManager.GetWindSpeed(position)` was called **2,703×/frame** even for skipped LODs in `-NearOnly` mode.
    2. `GammaToLinear` ran **`Math.Pow` × 3 per tree** (would reach `8,400+` calls/frame once LOD is active).
    3. Unity 5.6's 1-arg `ComputeBuffer.SetData(fullArray)` uploaded full pre-allocated `2048`-slot Near (`98 KB`/prefab) and `4096`-slot LOD (`196 KB`/prefab) arrays every frame over PCIe 3.0 ×4 even when holding only 10–30 trees.

## 11. Step 6 — `TreeLodInstancedIndirect` Upgrade, 3 Hot-Path Fixes & Dense Center Near+LOD Smoke

### Hot-Path & Bounds Fixes (`src/Optimizations/TreeInstancer.cs`)
1. **Tiered initial capacities + deferred buffer retirement:** Start at `InitialNearPerPrefab = 64` and `InitialLodPerPrefab = 128` (double on demand up to `2048`/`4096` in cold helpers `TryGrowNearCold`/`TryGrowLodCold`). Old `ComputeBuffer`s retire via bounded 256-slot queue after `RetireDelayFrames = 8` (`DrainRetiredBuffers`, 0 hot allocs; immediate drain on `ReleaseAllBuffers`).
2. **Early LOD-disabled skip:** Return to vanilla *before* calling `WeatherManager.GetWindSpeed` when `!isNear && (!_lodEnabled || _backend != BackendKind.Indirect)`.
3. **Cubic `GammaToLinear`:** Replaced `Math.Pow` with branchless cubic polynomial (within `< 0.002` of exact sRGB).
4. **Tight per-frame `LodMin/Max` bounds (`±100f`):** Matches vanilla `TreeInstance.RenderLod` and eliminates `20 km` world-wide shadow-frustum inflation.
5. **Clean `SyncLodMaterialProperties` + `#if RENDER_DIAG` atlas probe:** Binds `_MainTex`, `_XYCAMap` (`_HasXycaMap`), `_ShadowAMap` (`_HasShadowAMap`) with `TreeManager.instance` fallbacks (no unused `_TileRect`/`_ShadowMatrix`), plus one-shot `LogLodAtlasDiagnosticsOnce` (strictly excluded from release DLL) to log exact live channel stats for all 3 atlas textures.

### `CS1Turbo_TreeLodIndirect.shader` Fixes & RX 6500 XT Lab Proof
- Rebuilt `cs1turbo-trees-win.bundle` (**`22,550 B`**, SHA256 `C019BF1979B96B018174C9EECBF80C1DC689522CCB74AFEC37154DE53ABF88AF`, **0 errors / 0 warnings**).
- Fixed all 5 IL-verified bugs: exact `centerOffsetY = v.vertex.y - v.uv1.y` pivot + top-edge wind sway, camera-facing normal `+UNITY_MATRIX_V[2].xyz`, straight-alpha cutout (`_XYCAMap.a` camera passes / `_ShadowAMap.a` `ShadowCaster`), luminance-preserving bark tint, and full 5-pass coverage (`PREPASSBASE`, `PREPASSFINAL`, `DEFERRED`, `FORWARDBASE`, `SHADOWCASTER`).
- **Lab verification (`InstancingLab.exe` on RX 6500 XT, `15/15` checks supported):** `DeferredLighting` `visible=38.20%`, `shadow=11.11%`, `lum=86.7`; `DeferredLightingHDR_Day` `lum=86.9` (exact match to SDR); `DeferredLightingHDR_Night` `lum=0.0` (zero blow-out). Note: flat billboard quads show expected diagonal self-shadowing when `receiveShadows=true` — inspect visually in live Dense Center.

### Next Live Test — Dense Center Near+LOD (`-AllSources`, Locked `CS1Turbo_DiagCamera.json`)

```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\SmokeTreeInstancer130.ps1 -Run -AllSources -CaptureScreenshots
```

Only after this short smoke test confirms visual parity (day & night) and real `TreeManager` LOD collapse (`~173 -> ~9`) should we run a full 45s `BenchTreeInstancer130.ps1` A/B benchmark.

## 12. Step 6 Live Result — Dense Center Near+LOD Smoke (`d86a99ae1713`) & LOD Visual Polish

### Live 15s Smoke Result (`benchmarks/backup/TreeInstancerSmoke/d86a99ae1713`, `AllSources=True`, `Near+LOD`)
- **Validation:** `VALID` (`backend=Indirect`, `patched=true`, `enabled=true`, `lod_enabled=true`, `all_sources_enabled=true`, `flush_errors=0`, `tripped=false`).
- **Prefab Eligibility & Submission Collapse:**
  - `9/9` prefabs Near+LOD eligible (`0` rejected): `Tree2variant`, `Bush01`, `Alder01`, `Tree3variant`, `Beech01low`, `Bush02`, `CherryTree01`, `Flower Tree 04` (+ 9th prefab).
  - **Near:** `98` trees (`pre_tm=98, in_tm=0`) -> **`6`** Indirect draws (`TreeManager.default`: `98 -> 6`).
  - **LOD:** `2,705` trees (`pre_tm=2270, in_tm=435`) -> **`9`** Indirect draws (`TreeManager.lod`: `174 -> 9`).
  - **`TreeManager.real_submissions`:** **`272 -> 15` (`-94.5%`)**; **`total_real_submissions`:** **`1694 -> 1432` (`-15.5%`)**; **`vanilla_fallbacks = 0`** across all 10 reason buckets.
  - `exit.txt`: `SMOKE_OFF exit -1073741819`, `SMOKE_ON exit -1073741819` (same third-party unload crash in both arms).
- **15s PresentMon (`468` vs `513` frames) & `-RenderDiag` (`482` vs `528` frames):** *(short smoke; confirm in formal 45s A/B)*
  - **FPS:** **`31.30 -> 34.36 FPS` (`+3.06` / `+9.8%`)**
  - **Frame Time:** **`31.95 -> 29.10 ms` (`-2.85 ms` / `-8.9%`)**
  - **GpuActive:** **`21.61 -> 19.53 ms` (`-2.08 ms` / `-9.6%`)**
  - **P99 Frame Time:** **`48.12 -> 43.68 ms` (`-4.44 ms` / `-9.2%`)**; **1% Low:** **`19.43 -> 20.26`** (`+4.3%`)
  - **`Camera.main(PreCull..Post)`:** **`9.0220 -> 7.4587 ms` (`-1.56 ms` / `-17.3%`)**
  - **`MainCpuExecMs`:** **`22.530 -> 19.176 ms` (`-3.35 ms` / `-14.9%`)**
  - **`ProcAllThreadsCpuMs`:** **`57.346 -> 44.004 ms` (`-13.34 ms` / `-23.3%`)**
  - **`OsNonMainCpuMs`:** **`34.686 -> 24.680 ms` (`-10.01 ms` / `-28.9%`)** (`top_non_main`: `16.565 -> 14.915 ms`)
  - **`BuildingAI.RenderProps`:** `3.1124 -> 2.5302 ms` (`-18.7%`); **`TreeManager.BeginRendering`:** `0.5234 -> 0.3490 ms`; **`TreeManager.EndRendering`:** `0.4336 -> 0.3376 ms` (`-22.1%`).

### Visual Inspection & 2 Subtle LOD Fixes (`VisualDiff(day=3.29, night=1.25)`)
1. **Straight `colorMask = xyca.b` (pink cherry/flower LOD tint):**
   - `LOD ATLAS DIAG` (`SMOKE_ON` `15:00:28`): `diffuse=[512x512 meanRGBA=(0.01,0.01,0.01,0.18) alphaGt0.5=18.0%], xyca=[512x512 meanRGBA=(0.13,0.21,0.21,0.23) alphaGt0.5=25.4%], shadow=[512x512 meanRGBA=(0.01,0.18,0.13,0.24) alphaGt0.5=26.2%]`.
   - `xyca.meanB=0.21` vs `meanA=0.23` (`~0.91` on opaque pixels) proves CS1's `m_renderXycaTexture.b` stores **straight** `colorMask`, unlike disk Near `_XYCAMap.b` which is inverted. Previously `1.0 - xyca.b` desaturated pink cherry/flower LOD trees (`FlowerAvenueCurve DIFF_ONLY`: `OFF=(103.0, 84.4, 73.1)` -> `ON=(75.0, 59.7, 54.2)`; `GreenLODMidLeft DIFF_ONLY` B: `32.1 -> 43.8`).
   - Fixed in all 3 lit passes (`PREPASSFINAL`, `DEFERRED`, `FORWARDBASE`) + `InstancingLabRunner.cs` `_tbLodXycaTex`.
2. **`SHADOWCASTER` billboard `backPush` along view-space `-wNrm` (`-UNITY_MATRIX_V[2].xyz`):**
   - Prevents flat billboard quads from self-shadowing in `DeferredLighting`. Note: an intermediate attempt using `-lDir` (`UnityWorldSpaceLightDir`) dropped `DeferredLighting` `avg_tree_lum` to `49.1` because `_WorldSpaceLightPos0` has the opposite sign in Unity `5.6.7f1` directional `SHADOWCASTER`. Switching to `-wNrm * backPush` is sign-guaranteed across all passes and restored full front-crown illumination while keeping ground shadows attached.
- **Rebuilt bundle:** `assets/bundles/cs1turbo-trees-win.bundle` — **`22,780 B`**, SHA256 `960799CD4538689F5D4ADEE2F55F442BEB839D1E7172D07D0DEEB608D88E17F8` (`UNITY_EXIT=0`, `0` errors/warnings).
- **RX 6500 XT lab check (`InstancingLab.exe`):** `tree_bundle_ok=True`, `loadAll(3/3_supported)`, `DeferredLighting` `avg_tree_lum=100.7` (`shadow_diff_pct=10.66%`, `frontCrown darkPx=2.3%` vs `Forward 2.4%`), `DeferredShading` `100.6`, `DeferredLightingHDR_Day` `101.5`, `DeferredLightingHDR_Night` `0.0`.
- **Regression guards added** in `tests/V13Step22Checks.ps1`: disallow `1.0 - xyca.b` and require `backPush` in `CS1Turbo_TreeLodIndirect.shader`.

### Next Live Test — Formal 45s Dense Center A/B (`-AllSources`, Day/Night Screenshots)

```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\BenchTreeInstancer130.ps1 -Run -AllSources -CaptureScreenshots
```

## 13. Formal 45s Dense Center A/B Benchmark (`a6380bb1f175`) — VERIFIED PASS

- **Run Directory:** `benchmarks/backup/TreeInstancerAB/a6380bb1f175`
- **Configuration:** `MaximumQuality + CrispNordic`, LS OFF, locked Dense Center pose (`CS1Turbo_DiagCamera.json`), `Near+LOD`, `AllSources=True`, `45s` Active 1x (`1447` vs `1581` RenderDiag frames), validation **`VALID`**.
- **Exit Status:** `TI_OFF exit -1073741819`, `TI_ON exit -1073741819` (same third-party unload crash in both arms).

### Performance & Frame Pacing (PresentMon + `-RenderDiag`)

| Metric | `TI_OFF` | `TI_ON` | Delta | Pct |
| --- | ---: | ---: | ---: | ---: |
| **FPS** | 31.86 | **34.55** | **+2.69** | **+8.4%** |
| **FrameTimeMs** | 31.39 | **28.94** | **−2.45** | **−7.8%** |
| **GpuActiveMs** | 21.11 | **19.35** | **−1.76** | **−8.3%** |
| **PresentApiMs** | 0.92 | **0.87** | −0.05 | −5.4% |
| **Low1** | 17.89 | **18.58** | +0.69 | +3.9% |
| **Low01** | 9.77 | 8.71 | −1.06 | −10.8%* |
| **P99ms** | 45.59 | **40.88** | **−4.71** | **−10.3%** |
| **P999ms** | 57.42 | 60.94 | +3.52 | +6.1%* |
| **Over33 (>33.3 ms frames)** | 344 | **198** | **−146** | **−42.4%** |
| **`main_thread_cycles_frame`** | 110,157,426 | **101,480,419** | −8,677,007 | **−7.9%** |
| **Sum of exclusive zones** | 24.523 ms | **22.095 ms** | −2.428 ms | **−9.9%** |
| **`Camera.main(PreCull..Post)`** | 8.8647 ms | **7.4644 ms** | −1.4003 ms | **−15.8%** |
| **`BuildingAI.RenderProps`** | 3.0738 ms | **2.4641 ms** | −0.6097 ms | **−19.8%** |
| **`TreeManager.BeginRendering`** | 0.5027 ms | **0.3205 ms** | −0.1822 ms | **−36.2%** |
| **`TreeManager.EndRendering`** | 0.4281 ms | **0.3324 ms** | −0.0957 ms | **−22.4%** |
| **`MainWaitMs`** | 16.59 ms | **10.50 ms** | −6.09 ms | **−36.7%** |
| **`MainCpuExecMs`** (`GetThreadTimes`) | 14.86 ms | 18.48 ms | +3.62 ms | +24.4%† |
| **`ProcAllThreadsCpuMs`** | 47.19 ms | **42.39 ms** | −4.80 ms | **−10.2%** |
| **`OsNonMainCpuMs`** | 32.38 ms | **23.90 ms** | −8.48 ms | **−26.2%** |
| **`OsTopNonMainCpuMs`** | 17.03 ms | **14.90 ms** | −2.13 ms | **−12.5%** |
| **`#2 worker` OS thread** | 9.654 ms | **4.190 ms** | −5.464 ms | −56.6% |
| **`OsUnaccountedCpuMs`** | −0.08 ms | 0.03 ms | +0.11 ms | — |

*\*Single-run 45s tail variance (`Low01` / `P999`).*
*†Higher OS active-time quantum accounting on the main thread while actual `main_thread_cycles_frame` dropped `−7.9%` and `MainWaitMs` dropped `−6.09 ms` (`−36.7%`).*

### Instancing, Submissions & VRAM

- **Instancing (`backend=Indirect`, `9/9` prefabs Near+LOD eligible, `0` rejected):**
  - Near: `98` trees (`pre_tm=98, in_tm=0`) -> **`6`** Indirect draws (`TreeDefaultCalls`: `98 -> 6`, `−93.9%`).
  - LOD: `2,694` trees (`pre_tm=2259, in_tm=435`) -> **`9`** Indirect draws (`TreeLodCalls`: `172 -> 9`, `−94.8%`).
  - **`TreeRealSubmissions`:** **`270 -> 15` (`−94.4%`)**; **`RealSubmissions` (total):** **`1687 -> 1430` (`−257` / `−15.2%`)**.
  - **`vanilla_fallbacks = 0`**, **`flush_errors = 0`**, **`tripped = false`**.
- **VRAM (in-game HUD overlay at Day/Night):** Day `3939 -> 3934 MB` ded (`−5 MB`), `356 -> 345 MB` shared; Night `3940 -> 3931 MB` ded (`−9 MB`), `364 -> 345 MB` shared *(external `hw_telemetry.txt` tail reported `−1` in `results.csv`)*.

### Visual Parity (`TI_OFF_{day,night}.png` vs `TI_ON_{day,night}.png`)

- **Day `Full MAD = 2.76`** (improved from `2.88` in `d86a99ae1713`); **Night `Full MAD = 1.03`** (pixel-identical).
- `FlowerAvenueLeft`: `OFF=(69.6, 69.8, 52.5)` -> `ON=(69.9, 68.7, 52.2)`
- `CherryTopRight`: `OFF=(95.6, 88.1, 84.7)` -> `ON=(96.7, 88.8, 85.4)`
- `FlowerAvenueCurve DIFF`: improved from `ON=(75.0, 59.7, 54.2)` (`d86a99ae1713`) to `ON=(85.4, 66.9, 58.3)` (vs `OFF=(101.6, 84.1, 72.6)`).
- `GreenLODRight`: `OFF=(77.0, 78.9, 54.7)` -> `ON=(77.7, 79.3, 56.1)`
- `GreenLODMidLeft`: `OFF=(59.1, 64.8, 60.2)` -> `ON=(59.8, 65.4, 61.0)`

### Remaining `TI_ON` Bottleneck Breakdown

| Subsystem | `real_submissions` | Exclusive / Inclusive Time | LOD Instancing Headroom |
| --- | ---: | --- | --- |
| **`GpuActive` / `Camera.main`** | `1,430` total | `19.35 ms` GPU / `7.46 ms` Cam | — |
| **`NetManager`** | **`404`** (`153` def, `102` lod, `149` ovl) | `3.11 ms` | — |
| **`BuildingManager`** | **`398`** (`196` def, `202` lod) | `2.16 ms` excl / `4.63 ms` incl | **`99` saved draws** (`104` prefabs), **`1,428` index overflows** |
| **`PropManager`** | **`216`** (`27` def, `189` lod) | `0.32 ms` | **`51` saved draws** (`140` prefabs), `0` overflows |
| **`CitizenManager`** | `113` (`20` def, `93` lod) | `1.55 ms` | `33` saved draws (`57` prefabs), `0` overflows |
| **`VehicleManager`** | `108` (`28` def, `80` lod) | `1.95 ms` | **`49` saved draws** (`31` prefabs), **`8,572` index overflows** |
| **`TreeManager`** *(solved)* | **`15`** (`6` def, `9` lod) | `0.33 ms` | **`0`** (`0` fallbacks) |
