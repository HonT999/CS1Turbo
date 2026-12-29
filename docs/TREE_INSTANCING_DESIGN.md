# CS1 Turbo v1.3 — `TreeInstancer` & `TreeBillboardInstanced` Architecture (Unity 5.6.7f1 DX11)

> **Status:** Implementation-ready clean-room architecture, backed by verified **RX 6500 XT Unity `5.6.7f1` DX11 lab results** ([`UNITY567_LAB_RESULTS.md`](UNITY567_LAB_RESULTS.md)) and Mono.Cecil IL disassembly of `Assembly-CSharp.dll`.  
> **Not yet implemented in `src/`.** Must remain isolated, **`[Experimental]`**, and **default `false`**.  
> **Synthetic Lab Disclaimer:** Unity lab benchmarks measure `2,048` proxy meshes in a minimal scene (`512×512`, 1 dir light, 2 cascades). They **prove DX11/shader/AssetBundle/shadow feasibility and pixel parity**, NOT in-game *Cities: Skylines* FPS gains.

---

## 1. Feasibility Verdict (Grounded in Verified RX 6500 XT Lab Results)

**Verdict: FEASIBLE — HIGH confidence at DX11/shader/AssetBundle/DeferredLighting level.**

From `unity-lab\Builds\Player\LabResults\lab_results.json` (`AMD Radeon RX 6500 XT`, `Direct3D11`, SM `50`, Unity `5.6.7f1`, `2,048` instances + `1` ground plane, `DeferredLighting` = CS1 Legacy Deferred):

| Mode | C# `submitted_draws` | Est. DX11 HW Batches (incl. ground) | `avg_submit_ms` | `avg_total_ms` | Implied FPS | Speedup vs Classic | `mean_abs_diff` | `max_channel_diff` | `pct_within_tol6` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `Classic_DrawMesh` | 2,049 | 2,049 | 1.0516 | 7.6080 | 131.4 | 1.00× | 0.000 | 0 | 100.00% |
| `VanillaStyle_Batch16` | 129 | 129 | 0.2155 | 1.1153 | 896.6 | 6.82× | 0.000 | 54 | 100.00% |
| `GPU_DrawMeshInstanced` | 4 | 8 (`7`+`1`)* | 0.0853 | 0.6825 | 1,465.2 | **11.15×** | 0.000 | 2 | 100.00% |
| **`GPU_DrawMeshInstancedIndirect`** | **2** | **2 (`1`+`1`)** | **0.0020** | **0.3579** | **2,794.1** | **21.26×** | **0.000** | 54 | **100.00%** |

*\*Unity `5.6` `UNITY_MAX_INSTANCE_COUNT = 500`: `DrawMeshInstanced` internally splits arrays > 500 into `500`-element shader-constant chunks (`1023+1023+2` = `7` HW chunks + `1` ground = `8`; optimal `500`-aligned slicing = `5` chunks + `1` ground = `6`).*

### Primary Backend Decision: `Graphics.DrawMeshInstancedIndirect` (+ `DrawMeshInstanced` Optional Fallback)

- **Why `DrawMeshInstancedIndirect` wins as primary backend:**
  1. **`42.7×` lower CPU submit** than `DrawMeshInstanced` (`0.0020 ms` vs `0.0853 ms`; **`525.8×`** vs Classic `1.0516 ms`).
  2. **`1.91×` faster total frame time** than `DrawMeshInstanced` (`0.3579 ms` vs `0.6825 ms`; **`21.26×`** vs Classic `7.6080 ms`).
  3. **`1` DX11 hardware instanced draw per prefab** regardless of count — completely eliminates Unity `5.6`'s `500`-instance chunking.
  4. **Zero `INSTANCING_ON` variant stripping risk** — uses `StructuredBuffer<CS1TreeInstanceData>` + `SV_InstanceID` directly (no `#pragma multi_compile_instancing` dependency).
  5. **Shadow parity already solved & verified** — see Section 3 (`mean_abs_diff = 0.000`, `100.00%` within tol 6; only `3/262,144` grazing edge pixels differ >6 due to HLSL `sin/cos` vs C# `Quaternion.Euler`, matching `VanillaStyle_Batch16` identically).
- **When to keep `DrawMeshInstanced` as a secondary option:** Simpler SM 3.5 shader, no `ComputeBuffer`, `max_channel_diff <= 2` (`0` pixels > tol 6), zero custom shadow-bias workaround, already `11.15×` faster than Classic — useful as an automatic fallback if `!SystemInfo.supportsComputeShaders` or `shaderLevel < 45` (though RX 6500 XT supports SM 50 + compute).
- **Teardown safety lesson from the lab:** Unity `5.6` DX11 player exited with `0xC0000005` during native `Application.Quit()` teardown after flushing outputs. CS1 `TreeInstancer` **must** explicitly release all `ComputeBuffer`s and cloned `Material`s during `OnLevelUnloading`, `RemoveHarmony`, disable, and `OnApplicationQuit` — before DX11 device teardown.

---

## 2. Live Dense Center `-RenderDiag` Context

From [`STEP20_RENDERDIAG_ANALYSIS.md`](STEP20_RENDERDIAG_ANALYSIS.md) (`Center_Active1x`) and [`STEP21_BUILDINGPROPS_RESULTS.md`](STEP21_BUILDINGPROPS_RESULTS.md) (`BPC_OFF`/`BPC_ON`):

| Metric | Value | Notes |
| --- | ---: | --- |
| `TreeManager` real Unity submissions | **277** (`102` near `Default` + `175` LOD) | `~16.2%` of all `1,713–1,714` scene submissions |
| `actual_lod_draws_frame` / `lod_instances_frame` | `176.10` / **`2,749.14`** | `~15.6` instances/LOD draw (vanilla max `16`) |
| `unique_prefabs_frame` | **`9.00`** (`0` index overflows) | Near-ideal instancing ratio (`277` → `~18` draws, or `~9` combined!) |
| Loaded tree prefabs (census) | **`45 / 45`** `Custom/Trees/Default` | Single shared shader family across every loaded tree! |
| CPU-readable meshes (census) | `0 / 45` (`45/45` have mesh) | **Not a blocker** — GPU instancing consumes GPU mesh buffers directly |
| `TreeManager.EndRendering` (Main Thread) | `0.4570 ms` (Step 2.0) / `0.4470–0.4538 ms` (Step 2.1) | Small direct Main-Thread win; primary goal is RenderThread/DX11 submission reduction |
| `TreeManager.BeginRendering` (Main Thread) | `0.0691 ms` (Step 2.0) | Atlas generation untouched (`TreeAtlasThrottle` compatible) |

---

## 3. Clean-Room AssetBundle & Shader Pipeline

1. **Build in isolated `unity-lab/` with Unity `5.6.7f1` (`Direct3D11`):**
   - Verified baseline bundle: `unity-lab\Builds\Bundles\cs1turbo-lab-win.bundle` (**`18,778` bytes**, `asset_bundle_check: "loaded(4/4_supported)"`, `0` compile errors/warnings).
   - Production bundle: `cs1turbo-trees-win.bundle` containing clean-room shaders:
     - `CS1Turbo/TreeInstancedIndirect` (`#pragma target 4.5`, near 3D meshes)
     - `CS1Turbo/TreeBillboardInstancedIndirect` (`#pragma target 4.5`, LOD billboard meshes / cross-cards)
     - *(Optional)* `CS1Turbo/TreeInstancedDMI` (`#pragma target 3.5` + `#pragma multi_compile_instancing` fallback)
2. **Variant preservation:** Embed a dummy instanced material (`enableInstancing = true`, mirroring `Assets/Generated/CS1Turbo_InstancedKeepVariant.mat`) in the bundle so Unity `5.6` never strips `INSTANCING_ON` variants from the optional DMI fallback shader.
3. **Mandatory passes for CS1 Legacy Deferred (`DeferredLighting`):**
   - `Pass { Tags { "LightMode" = "PrePassBase" } }` — vertex transform via `StructuredBuffer<CS1TreeInstanceData>[SV_InstanceID]`, deterministic wind sway from `_Time.y * colorWind.a`, `clip(alpha - _Cutoff)`, write packed world normal + specular power.
   - `Pass { Tags { "LightMode" = "PrePassFinal" } }` — sample `_MainTex`, multiply linear `colorWind.rgb`, ruined-terrain tint (respecting `disableRuined`), combine `_LightBuffer` + `UNITY_LIGHTMODEL_AMBIENT`, fog (`#pragma multi_compile_fog`).
   - `Pass { Tags { "LightMode" = "ShadowCaster" } }` — **Critical Unity 5.6 `Indirect` fix (verified in lab!):** Do **NOT** call `UnityClipSpaceShadowCasterPos()`, because it multiplies input by `unity_ObjectToWorld` which Unity `5.6` does **not** reset to identity for `DrawMeshInstancedIndirect` without `procedural:setup`. Instead compute normal-offset shadow bias directly in **world space** and project via `UNITY_MATRIX_VP` (`mul(UNITY_MATRIX_VP, float4(biasedWorldPos, 1.0))` + `UnityApplyLinearShadowBias`).
4. **Runtime loading:** Load bundle once on feature enable, extract shaders, immediately call `bundle.Unload(false)`, validate `shader != null && shader.isSupported`. Cache one cloned `Material` per active `TreeInfo` copying `_MainTex`, `_Cutoff`, and required texture/color properties from `treeInfo.m_material` (near) or `treeInfo.m_lodMaterial` (LOD).

### Instance Data Layout (`48 B`, `float4`-aligned)

```hlsl
struct CS1TreeInstanceData
{
    float4 posScale;      // xyz = world position (LOD includes m_center.y*(scale-1)), w = uniform scale
    float4 colorWind;     // rgb = defaultColor * brightness (linear for LOD), a = windSpeed
    float4 indexRuined;   // xy = objectIndex.xy, z = objectIndex.z (-1 standalone), w = disableRuined (0/1)
};
```

*(Vanilla CS1 near trees use `Quaternion.identity` — NO per-tree yaw rotation! Removing unused `sin/cos` saves ALU and avoids edge rounding differences.)*

---

## 4. Exact CS1 Interception Points (Mono.Cecil Verified)

Verified directly in `Assembly-CSharp.dll`:

- **`TreeManager::EndRenderingImpl(RenderManager.CameraInfo cameraInfo)`**
  - Walks `RenderManager.instance.m_renderedGroups` (filtering `m_instanceMask & (1 << (m_treeLayer & 31))`) → `540×540` `m_treeGrid` linked lists → calls `TreeInstance::RenderInstance(cameraInfo, treeID, m_instanceMask)` (3-arg).
  - Flushes remaining `info.m_lodCount != 0` across `PrefabCollection<TreeInfo>.PrefabCount()` via `TreeInstance::RenderLod(cameraInfo, info)`.
  - If `InfoManager.CurrentMode == InfoMode.None`, renders `m_burningTrees` via `TreeManager::RenderFireEffect`.
- **`TreeInstance::RenderInstance(RenderManager.CameraInfo cameraInfo, uint treeID, int layerMask)` (3-arg)**
  - Skips `GrowState == 0`, `(m_flags & 4) != 0`, and `!cameraInfo.Intersect(pos, m_generatedInfo.m_size.y * m_maxScale)`.
  - Computes `scale`, `brightness` from `Randomizer(treeID)`, sets `objectIndex = RenderManager.DefaultColorLocation` with `z = -1f`, calls 7-arg `RenderInstance(..., disableRuined: false)`.
- **`TreeInstance::RenderInstance(RenderManager.CameraInfo cameraInfo, TreeInfo info, Vector3 position, float scale, float brightness, Vector4 objectIndex, bool disableRuined)` (7-arg static)** — **PRIMARY COLLECTION HOOK**
  - Called by **standalone map trees** (`TreeManager.EndRenderingImpl`), **building props/trees** (`BuildingAI.RenderProps` `IL_05dd`), AND **network lane trees**!
  - Near vs LOD condition (`IL_000c..IL_002f`):
    `isNear = (cameraInfo == null || info.m_lodMesh1 == null || cameraInfo.CheckRenderDistance(position, info.m_lodRenderDistance));`
  - **LOD Y-center adjustment (`IL_00f4..IL_0115`):** `position.y += info.m_generatedInfo.m_center.y * (scale - 1f);`
  - **Wind & color (`IL_005f..IL_0079`, `IL_011b..IL_0184`):**
    `c = info.m_defaultColor * brightness; c.a = WeatherManager.instance.GetWindSpeed(position);` (LOD stores `c.linear`!).

### Hook Strategy & Zero Double-Rendering Invariant

1. **Prefix on 7-arg `TreeInstance::RenderInstance`** (`Priority.Low`):
   - Eligibility gate: runtime enabled, `!tripped`, `InfoManager.CurrentMode == InfoMode.None`, `info != null && info.m_prefabInitialized`, `info.m_mesh != null`, `info.m_material != null`, `shader.name == "Custom/Trees/Default"`, `cameraInfo != null`, capacity available.
   - If **NOT** eligible → return `true` (pure vanilla path — handles modded custom shaders, info views, editors, overflow).
   - If eligible → append one `CS1TreeInstanceData` struct into that `TreeInfo`'s pre-allocated CPU staging array (zero heap allocation!) for either **Near** or **LOD**, and **return `false`** (skips `Graphics.DrawMesh` AND skips incrementing `info.m_lodCount`, guaranteeing **zero double-rendering**!).
   - *(Note: On `TreeManager.EndRenderingImpl` flush, reset staging counts immediately after issuing draws so any building/net trees submitted outside `EndRenderingImpl` are either flushed in a dedicated `EndRendering` hook or bypassed to vanilla — i.e., **gate interception to an active `_inTreeEndRendering` flag** in Phase 1 so building/net trees never stay buffered until next frame! Phase 2 can optionally include `BuildingAI.RenderProps` trees by flushing at `RenderManager.LateUpdate` / `Camera.onPreCull`.)*
2. **Postfix on `TreeManager::EndRenderingImpl`**:
   - For each active `TreeInfo` with staged count `> 0`:
     - Upload active slice via `ComputeBuffer.SetData(...)` (pre-allocated buffer; grow only when needed up to capped pool size).
     - Write `instanceCount` into `argsBuffer` (`uint[5] = { indexCount, instanceCount, startIndex, 0u, 0u }`).
     - Issue **1** `Graphics.DrawMeshInstancedIndirect` call for **Near** (`treeInfo.m_mesh`) and **1** for **LOD** (`treeInfo.m_lodMesh1` or clean-room quad/billboard mesh using `treeInfo.m_lodMaterial`), respecting `treeInfo.m_prefabDataLayer` and `castShadows` / `receiveShadows`.
     - Update `TreeManager.m_drawCallData` (`m_defaultCalls`/`m_lodCalls` += actual hardware draws, `m_batchedCalls` += `count - 1`) so `-RenderDiag` telemetry remains accurate.
     - Reset staging count to `0`.
   - Vanilla `m_burningTrees` → `RenderFireEffect` remains **100% untouched** inside `TreeManager::EndRenderingImpl`.

---

## 5. VRAM Budget, Invalidation, Compatibility & Safety

| Item | Size | Notes |
| --- | ---: | --- |
| `10,000` visible trees (`48 B`) | `~0.47 MB` | Typical Dense Center is `~3,000` (`~0.14 MB`) |
| `262,144` CS1 max trees (`48 B`) | `12.0 MB` | Theoretical cap (far below RX 6500 XT 4 GB) |
| `IndirectArguments` buffers (`20 B`/prefab) | `< 0.01 MB` | Negligible |
| AssetBundle (`cs1turbo-trees-win.bundle`) | `~20–40 KB` | Unloaded immediately (`Unload(false)`) |

- **Zero stale cache (Stage 1):** Reads live `TreeInstance.RenderInstance` stream each frame — zero cache invalidation needed for **`Move It`**, **`TreeAnarchy`**, terrain sculpting, or **`CSM` multiplayer sync**!
- **Mod compatibility:**
  - `ULOD` / `Render It!`: reads `info.m_lodRenderDistance` live every call.
  - `Lumina` / `Theme Mixer`: `TreeManager.OnPostRender` billboard atlas and `RenderSettings`/lighting stay untouched (`TreeAtlasThrottle` compatible).
  - `FPSBooster`: zero hook overlap (`FPSBooster` does not patch `TreeManager.EndRenderingImpl` or `TreeInstance.RenderInstance`).
  - Custom tree mods (non-`Custom/Trees/Default` shaders): automatically bypass to vanilla.
  - Snowfall / burning trees: `m_burningTrees` fire overlay untouched; check shader parity for snow variant before shipping.
- **Safety & lifecycle:**
  - Standalone **`[Experimental]`** checkbox, **default `false`**.
  - Disabled automatically by `Safe Mode`, Unclean Shutdown Guard, and `Full Rollback to Vanilla`.
  - Wrapped in `SafetyGuard` (`MaxConsecutiveErrors = 3` → permanent session trip back to pure vanilla).
  - Explicit `ReleaseAllBuffers()` on `OnLevelUnloading`, `RemoveHarmony`, disable, and `OnApplicationQuit`.
  - Split Near buffers into **casters** vs **non-casters** ready for future Selective Shadow-Caster integration (do NOT modify shadow casters inside `TreeInstancer` itself!).

---

## 6. Realistic Expected Impact vs Remaining Bottlenecks & Decision Gate

- **Do NOT expect `21×` FPS in-game.** The lab's `21.26×` applies only to the `2,048` tree draw loop in isolation.
- In real Dense Center captures ([`STEP20`](STEP20_RENDERDIAG_ANALYSIS.md), [`STEP21`](STEP21_BUILDINGPROPS_RESULTS.md)):
  - **What `TreeInstancer` directly attacks:** `TreeManager` submits **`277 / 1,713–1,714` (`~16.2%`)** of all real Unity submissions across only `9` unique prefabs (cutting `277` → `~18` submissions before shadow/deferred pass multiplication), plus `~0.45 ms` Main-Thread CPU.
  - **What remains untouched:**
    - `GpuActive`: **`18.66–22.80 ms`** (caps pure CPU/draw-submission wins at ~`44–53 FPS`)
    - `NetManager.EndRendering`: **`3.46–3.51 ms`** (`410` submissions)
    - `BuildingManager.EndRendering`: **`408–412` submissions** (`2.40 ms` excl + `2.47–3.26 ms` `RenderProps`)
    - `VehicleManager`: **`2.04–2.10 ms`** (`109` submissions)
    - `CitizenManager`: **`1.64–1.66 ms`** (`109` submissions)
    - **Unverified per-OS-thread CPU split:** Both `STEP20` and `STEP21` predated Wave 2's Win32 `Toolhelp32+GetThreadTimes` fix, so we still do **not** know how much of `ProcAllThreadsCpu - MainCpuExec` (`~30–34 ms/frame`) belongs to Unity's RenderThread (`GfxDeviceWorker`) vs sim/driver threads.

### Decision Gate Before Implementing `TreeInstancer`

1. Run **one** short live `-RenderDiag` capture using Wave 2's fixed **`Toolhelp32+GetThreadTimes`** build to measure true per-OS-thread CPU times (`RenderThread` vs `SimulationThread` vs driver workers).
2. If RenderThread (`GfxDeviceWorker`) is confirmed saturated, prototype **`TreeInstancer`** (`DrawMeshInstancedIndirect`, default OFF, standalone `[Experimental]` checkbox, full offline tests + locked Dense Center A/B benchmark with PresentMon + visual screenshot parity check) in its own Step 2.2 branch checkpoint.
3. Combine/compare against **Selective Shadow-Caster** (separate future step) to address the `18.66–22.80 ms` `GpuActive` ceiling.
