# Unity 5.6.7f1 DX11 Instancing Lab Results (AMD Radeon RX 6500 XT)

> [!WARNING]
> **Synthetic Lab Disclaimer:** These results were measured in an isolated, minimal Unity `5.6.7f1` DX11 test scene (`2,048` faceted 108-triangle proxy meshes, 1 ground plane, 1 directional light, 2 shadow cascades, `512x512` render target, `60` warmup + `120` measured frames). They **prove GPU/driver/shader/AssetBundle feasibility, draw-call reduction, and visual parity** on this machine — they do **NOT** prove in-game *Cities: Skylines* FPS gains.

## 1. Environment & AssetBundle Verification

| Property | Value |
| --- | --- |
| Unity Editor / Player | `5.6.7f1` (`e80cc3114ac1`), `IsPro: 0` (Unity Personal) |
| License Check | Official `C:\ProgramData\Unity\Unity_v5.x.ulf` accepted cleanly in batchmode |
| GPU | `AMD Radeon RX 6500 XT` (`ID=0x743f`, Driver `32.0.21045.35002`) |
| Graphics API / Shader Model | `Direct3D11` (`level 11.1`), SM `50`, VRAM `4051 MB` |
| Instancing / Compute Support | `supports_instancing: true`, `supports_compute: true` |
| DX11 AssetBundle | `unity-lab\Builds\Bundles\cs1turbo-lab-win.bundle` (**`18,778` bytes**) |
| Runtime Bundle Verification | `asset_bundle_check: "loaded(4/4_supported)"`, `asset_bundle_ok: true` |
| Build Diagnostics | `0` C# compiler errors, `0` shader compiler errors, `0` C# warnings |
| Player Timing | Complete build + run finished in `26s` (no hang). Note: Unity 5.6 DX11 player exited with `0xC0000005` (`-1073741819`) *after* writing `lab_results.json` and all 8 PNGs during native `Application.Quit()` teardown. |

*Variant preservation:* `CS1TurboLabBuilder.BuildAssetBundle()` embeds a dummy instanced material (`Assets/Generated/CS1Turbo_InstancedKeepVariant.mat`, `enableInstancing = true`) so Unity `5.6` does not strip `INSTANCING_ON` variants from `CS1Turbo_DrawMeshInstanced.shader`.

## 2. RX 6500 XT Benchmark Results (`2,048` instances + `1` ground plane)

All values below are exact from `unity-lab\Builds\Player\LabResults\lab_results.json` (run `task-110`):

### A. `DeferredLighting` (CS1 Legacy Deferred)

| Mode | C# `submitted_draws` | Est. DX11 HW Batches (incl. 1 ground) | `avg_submit_ms` | `avg_total_ms` | Implied FPS (`1000/total`) | Speedup vs Classic | `mean_abs_diff` | `max_channel_diff` | `pct_within_tol6` | `lit_pct` | `shadow_pct` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `Classic_DrawMesh` | 2,049 | 2,049 | 1.0516 | 7.6080 | 131.4 | 1.00× | 0.000 | 0 | 100.00% | 31.81% | 17.95% |
| `VanillaStyle_Batch16` | 129 | 129 | 0.2155 | 1.1153 | 896.6 | 6.82× | 0.000 | 54 | 100.00% | 31.81% | 17.95% |
| `GPU_DrawMeshInstanced` | 4 | 8 (`7`+`1`)* | 0.0853 | 0.6825 | 1,465.2 | **11.15×** | 0.000 | 2 | 100.00% | 31.81% | 17.95% |
| `GPU_DrawMeshInstancedIndirect` | 2 | 2 (`1`+`1`) | **0.0020** | **0.3579** | **2,794.1** | **21.26×** | 0.000 | 54 | 100.00% | 31.81% | 17.95% |

### B. `Forward`

| Mode | C# `submitted_draws` | Est. DX11 HW Batches (incl. 1 ground) | `avg_submit_ms` | `avg_total_ms` | Implied FPS (`1000/total`) | Speedup vs Classic | `mean_abs_diff` | `max_channel_diff` | `pct_within_tol6` | `lit_pct` | `shadow_pct` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `Classic_DrawMesh` | 2,049 | 2,049 | 1.1136 | 6.3582 | 157.3 | 1.00× | 0.000 | 0 | 100.00% | 33.59% | 16.79% |
| `VanillaStyle_Batch16` | 129 | 129 | 0.2195 | 1.2208 | 819.1 | 5.21× | 0.000 | 54 | 100.00% | 33.59% | 16.79% |
| `GPU_DrawMeshInstanced` | 4 | 8 (`7`+`1`)* | 0.0799 | 0.7839 | 1,275.7 | **8.11×** | 0.000 | 1 | 100.00% | 33.59% | 16.79% |
| `GPU_DrawMeshInstancedIndirect` | 2 | 2 (`1`+`1`) | **0.0017** | **0.3489** | **2,866.2** | **18.22×** | 0.000 | 54 | 100.00% | 33.59% | 16.79% |

*\*Unity 5.6 `UNITY_MAX_INSTANCE_COUNT = 500` note:* On DX11 in Unity `5.6.7f1`, `Graphics.DrawMeshInstanced` internally splits arrays larger than `500` instances into `500`-element shader-constant chunks. Because the lab pre-sliced `2,048` into `1023 + 1023 + 2` (`3` C# calls + `1` ground = `4`), Unity splits those into `3 + 3 + 1 = 7` hardware chunks (+ `1` ground = **`8`**); optimal `500`-aligned slicing (`500×4 + 48`) uses **`5`** hardware chunks (+ `1` ground = **`6`**). By contrast, `DrawMeshInstancedIndirect` issues **`1`** hardware instanced draw for all `2,048` instances regardless of count.

*(Also measured across an earlier run `task-97` with identical parity and matching rankings: `DeferredLighting` `Classic 6.6834 ms` → `Batch16 2.2084 ms` → `DMI 0.7875 ms` → `Indirect 0.3622 ms`; `Forward` `Classic 6.8877 ms` → `Batch16 1.9262 ms` → `DMI 0.8224 ms` → `Indirect 0.3732 ms`.)*

## 3. Pixel Parity & Visual Inspection Notes

All 6 required PNGs (`512×512` = `262,144` pixels each) were visually inspected directly:
- `DeferredLighting_Classic_DrawMesh.png`
- `DeferredLighting_VanillaStyle_Batch16.png`
- `DeferredLighting_GPU_DrawMeshInstanced.png`
- `DeferredLighting_GPU_DrawMeshInstancedIndirect.png`
- `Forward_Classic_DrawMesh.png`
- `Forward_GPU_DrawMeshInstanced.png`

**Visual verdict:** All 6 frames are visually indistinguishable — identical silhouettes, faceted shading, per-instance HSV colors, crisp directional ground shadows, and identical `lit_pct` / `shadow_pct` (`31.81% / 17.95%` Deferred, `33.59% / 16.79%` Forward).

**Why `max_channel_diff = 54` despite `mean_abs_diff = 0.000`:** Exact per-pixel comparison against `DeferredLighting_Classic_DrawMesh.png`:

| Image | Pixels with `diff > 0` | Pixels with `diff > 6` | `max_channel_diff` |
| --- | ---: | ---: | ---: |
| `DeferredLighting_GPU_DrawMeshInstanced.png` | `14 / 262,144` (`0.005%`) | `0` (`0.000%`) | `2` |
| `DeferredLighting_VanillaStyle_Batch16.png` | `64 / 262,144` (`0.024%`) | `3` (`0.001%`) | `54` |
| `DeferredLighting_GPU_DrawMeshInstancedIndirect.png` | `65 / 262,144` (`0.025%`) | `3` (`0.001%`) | `54` |

`Classic_DrawMesh` and `GPU_DrawMeshInstanced` pass full C# `Matrix4x4.TRS(pos, Quaternion.Euler(...), scale)` matrices, matching to `max_channel_diff <= 2` (`0` pixels above tolerance `6`). Both `VanillaStyle_Batch16` and `GPU_DrawMeshInstancedIndirect` reconstruct Y-rotation on the GPU via HLSL `sin(yaw)/cos(yaw)`, producing **3 grazing edge pixels out of 262,144 (`0.001%`)** with sub-pixel raster coverage tie-breaking — completely imperceptible visually and identical between `Batch16` and `Indirect`.

## 4. Unity 5.6.7f1 Lab Fixes Applied (Root Causes Discovered)

1. **`InstancingLabRunner.cs` API compatibility:** Fixed 4-arg `Path.Combine` (not in .NET 2.0/3.5), replaced `Mesh.GetBaseVertex(0)` (added in Unity 2017.3) with `0u`, replaced obsolete `Camera.hdr` with `Camera.allowHDR`, and removed unused `_done`.
2. **`CS1TurboLabBuilder.cs` startup dialog:** Disabled Unity 5.6's default `displayResolutionDialog` so automated player runs never stall on `"unity-lab Configuration"`.
3. **`CS1Turbo_DrawMeshInstancedIndirect.shader` `SHADOWCASTER` fix:** Initial RX 6500 XT run produced `mean_abs_diff = 27.404` (Deferred) / `8.469` (Forward) because `UnityClipSpaceShadowCasterPos()` multiplies its input by `unity_ObjectToWorld`, which Unity `5.6` does **not** reset to identity for `DrawMeshInstancedIndirect` without `procedural:setup`. Computing the normal-offset shadow bias directly in world space and projecting via `UNITY_MATRIX_VP` dropped `mean_abs_diff` to **`0.000`** (`100.00%` within tolerance `6`) across both `DeferredLighting` and `Forward`.
4. **Clean coroutine execution & timeout guard:** Converted `Start()` / `RunSuite()` to coroutines yielding once per mode (keeping the Windows message pump alive) and replaced `Environment.Exit()` with `Application.Quit()`, plus added a `60s` `WaitForExit` timeout and JSON parity/bundle assertions in `scripts\SetupUnity567Lab.ps1`.

## 5. `TreeInstancer` Feasibility Verdict

**FEASIBLE (HIGH CONFIDENCE at shader/GPU/API level; modest expected whole-game impact until GPU/Net/Building bottlenecks are addressed):**
- Both `DrawMeshInstanced` and `DrawMeshInstancedIndirect` work cleanly under Unity `5.6.7f1` **Legacy Deferred (`DeferredLighting`)** with full shadow casting/receiving and `mean_abs_diff = 0.000` on the RX 6500 XT.
- `DrawMeshInstancedIndirect` achieved **`0.0020 ms` CPU submit** (`42.7×` faster than DMI's `0.0853 ms`, `525.8×` faster than Classic's `1.0516 ms`) and **`0.3579 ms` total** (`1.91×` faster than DMI's `0.6825 ms`, **`21.26×`** faster than Classic), avoiding Unity 5.6's `500`-instance chunking entirely — at the cost of a `ComputeBuffer` (`32 B/instance`), custom SM 4.5 shader, and manual world-space `SHADOWCASTER` bias (verified working above!).
- `DrawMeshInstanced` is simpler (`SM 3.5`, no `ComputeBuffer`, `max_channel_diff <= 2`, zero shadow-caster workaround) and already delivers **`11.15×`** faster Deferred rendering (`0.6825 ms`) in the synthetic lab.
- Because the user's real Dense Center CS1 frame is constrained by `GpuActive ~18.7–22.8 ms`, `NetManager`, and `BuildingManager` (with `TreeManager` being a smaller share across `~9` prefabs / `~2,750` LOD instances), `TreeInstancer` should remain an isolated, **default-OFF** experimental feature designed strictly in `docs/TREE_INSTANCING_DESIGN.md` with automatic vanilla fallback.
