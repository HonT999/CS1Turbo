# Step 3.1 – `SelectiveShadowCaster` (Opt-In Shadow-Caster Optimization)

Isolated experimental optimization built on checkpoint `a3b613d` (`v1.3-combined-ab-verified`) to reduce RX 6500 XT GPU Active time (`19.14 ms -> target < 18.0 ms`) across CS1's 4 shadow cascades (`839 m`) without modifying global shadow settings, custom shaders, AssetBundles, VRAM usage, or `MaximumQuality` presets.

## 1. Safety & Opt-In Policy

- **Config flag:** `TurboConfig.EnableSelectiveShadowCaster` — **default `false`** across ALL presets (reset to `false` on every `ApplyProfile`, `SafeMode`, `DisableExperimentalOptimizations`, Full Rollback, and unclean shutdown).
- **Zero global shadow changes:** `QualitySettings.shadowDistance`, `QualitySettings.shadowCascades`, `shadowResolution`, and Visual Realism Engine are untouched.
- **`receiveShadows` invariant:** ALWAYS `true` on every replaced draw call so objects remain grounded inside building/tree shadows.
- **Hot-path zero-alloc:** All 14 `SelectiveShadowCaster` hot methods compile with `0 newobj / newarr / box` and zero string/reflection work on hot paths.
- **Circuit breaker:** Automatic 3-error fallback (`_tripped = true`, instant vanilla 7-arg `Graphics.DrawMesh`).
- **Mod compatibility:** Harmony **Transpilers** replace ONLY the 7-arg `Graphics.DrawMesh` call sites (`TreeInstancer`, `BuildingPropsCache`, FPSBooster, CSM, ULOD, Prop Anarchy, visual mods stay intact).

## 2. Exact IL-Verified Target Sites & Policy Rules

Verified against CS1 `Assembly-CSharp.dll` (`8` total 7-arg `Graphics.DrawMesh` sites across `6` methods; the two shorter `PropInstance.RenderInstance` overloads only forward):

| Method | Draw Sites | Policy (`castShadows = false, receiveShadows = true`) |
| --- | ---: | --- |
| `CitizenInstance.RenderLod(CameraInfo, CitizenInfo)` | `1` | `m_height <= 2.5 m` AND unpadded batch distance **`>= 45 m`** (`2025 m²`). |
| `PropInstance.RenderLod(CameraInfo, PropInfo)` | `1` | `ClassFlatOrDecal` (`m_isDecal \|\| m_isMarker \|\| decalShader \|\| height <= 0.35 m`): all LOD distances. `ClassSmallProp` (`maxDim <= 3.5 m && height <= 3.0 m`): **`>= 55 m`** (`3025 m²`). `ClassMediumProp` (`maxDim <= 6.5 m && height <= 5.5 m`): **`>= 180 m`** (`32400 m²`). `ClassLargeProp` (larger/taller or null `m_generatedInfo`): **ALWAYS casts shadows**. |
| `PropInstance.RenderInstance` (4 direct overloads) | `6` (`2+2+1+1`) | **3D near props ALWAYS cast shadows.** Only `IsNearFlat` (`m_isDecal \|\| m_isMarker \|\| decalShader \|\| height <= 0.25 m`) skips shadow casting. |

### Verified `mesh.bounds` Unpadding (`±100 m`)
Mono.Cecil inspection confirmed both `CitizenInstance.RenderLod` and `PropInstance.RenderLod` assign `mesh.bounds` via `Bounds.SetMinMax(m_lodMin - (100,100,100), m_lodMax + (100,100,100))` right before `DrawMesh`, then reset `m_lodMin/Max` to `±100000`. `ComputeUnpaddedSqrDist` subtracts `100f` from `bounds.extents` (clamped `>= 0f`) to recover the exact unpadded `[m_lodMin, m_lodMax]` AABB with zero extra hooks and zero allocations.

## 3. Single-Launch A/B Benchmark (`scripts/BenchShadowCaster130.ps1`)

Compares **`TI+BPC`** (`BPC=1 TI=2 ALLSRC=1 SSC=0`) vs **`TI+BPC+SSC`** (`BPC=1 TI=2 ALLSRC=1 SSC=1`) in **ONE** `Cities.exe` launch:
- **Identical frozen-tick screenshots (`-CaptureScreenshots`):** `SET_PAUSED 1`, `SNAP_CAMERA`, captures Day (`13.5h`) & Night (`23.0h`) for both arms on the exact same simulation tick, computes `VisualDiff(day=..., night=...)`.
- **Active 1× performance capture:** `45s` per arm (`10s` warmup), PresentMon + `-RenderDiag` (`selective_shadow_caster` counters, `gc_collections`, `top_frame_spikes`) + 1 Hz 5-column VRAM sampler.
- **Hard fail-fast:** verifies active `TI` (`Indirect`, `all_sources_enabled=true`, `0` errors) and `BPC` (`hits_delta>0`) in both arms, `ssc.enabled=false && total_skipped=0` in `BASE`, and `ssc.enabled=true && total_skipped>0` in `SSC`.

```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\BenchShadowCaster130.ps1 -Run -CaptureScreenshots
```

*(Append `-IncludeOutskirts` to also measure Outskirts in the same launch.)*
