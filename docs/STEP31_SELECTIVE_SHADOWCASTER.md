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

## 4. Verified Live Single-Launch A/B Results (`9baf2b5f2a77`)

- **Run:** `benchmarks/backup/ShadowCasterAB/9baf2b5f2a77` — Dense Center (`10s` warmup + `45s` active `1×` capture, `MaximumQuality + CrispNordic`, LS OFF, RX 6500 XT 4 GB), frozen-tick (`5493040`) Day/Night screenshots, status **`VALID`**.
- **Teardown note:** `Cities exit -1073741819` occurred **after** clean `[CS1Turbo] Mod disabled.` and `PatchLoader disabled` (unrelated `MoveIt.MoveItLoader.UninstallMod` NRE logged during unload alongside Unity 5.6 native DX11 teardown).

| Metric | `TI+BPC` (`DC_BASE`) | `TI+BPC+SSC` (`DC_SSC`) | Delta | Pct |
| --- | ---: | ---: | ---: | ---: |
| **FPS** | 34.55 | **35.06** | +0.51 | +1.5% |
| FPS (GC-free `< 90 ms`) | 34.64 | **35.30** | +0.66 | +1.9% |
| `FrameTimeMs` | 28.94 | **28.52** | −0.42 | −1.5% |
| FrameTime P50 | 27.88 | **27.24** | −0.64 | −2.3% |
| **`GpuActiveMs`** | 19.55 | **18.88** | **−0.67** | **−3.4%** |
| `GpuActiveMs` P50 | 18.66 | **18.03** | −0.63 | −3.4% |
| `P99ms` | 44.30 | **41.87** | −2.43 | −5.5% |
| `P99ms` (GC-free `< 90 ms`) | 43.99 | **41.53** | −2.46 | −5.6% |
| `Over33` | 195 | **177** | −18 | −9.2% |
| `Low1` / `Low01` (FPS) | 18.93 / 10.16 | 15.70 / 5.51 | −3.23 / −4.65 | GC spikes |
| `P999ms` | 49.55 | 136.25 | +86.70 | GC spikes |
| `GcGen0Delta` (STW spikes) | 1 (`147.2 ms`) | 2 (`227.0 + 136.3 ms`) | +1 | Boehm GC |
| `MainCpuCyclesM` | 101.62 | **99.45** | −2.17 | −2.1% |
| `OsNonMainCpuMs` | 25.69 | **24.04** | −1.65 | −6.4% |
| `SscTotalSkipped` (`0` errors) | 0 | **344,497** | +344,497 | — |
| `SscPropLodSkipped` | 0 | 200,535 (`66.7%`) | +200,535 | — |
| `SscCitizenLodSkipped` | 0 | 143,962 (`99.8%`) | +143,962 | — |
| `SscNearFlatSkipped` | 0 | 0 | 0 | — |
| `HwVramDedAvgMB` *(reprocessed)* | 3911.1 | 3913.8 | +2.7 | +0.1% |
| `HwVramSharedAvgMB` *(reprocessed)* | 693.1 | 695.4 | +2.3 | +0.3% |
| `HwGpu3dAvgPct` | 67.3% | 67.3% | 0.0 | 0.0% |

### Telemetry Artifacts Verified & Explained

1. **`Low1 / Low01 / P999ms` drop:** 1:1 caused by Mono Boehm GC stop-the-world pauses (`1` × `147.2 ms` in `DC_BASE` vs `2` × `227.0 ms` + `136.3 ms` in `DC_SSC`). `SelectiveShadowCaster` itself has `0` hot-path allocations.
2. **`TreeRealSubmissions 150 -> 15`:** NOT a `TreeInstancer` regression. Both arms ran identical `Indirect` instancing (`6 near + 9 lod`, `0` fallbacks, `0.20` atlas updates/frame); the single-frame snapshot at the end of `DC_BASE` happened to land on a 1-in-5 `TreeManager` billboard-atlas refresh frame (`+135` atlas draws).
3. **Initial console `HwVramDedAvgMB = 24682.2`:** Caused by PowerShell `[double]"3917,4"` interpreting Czech decimal commas as thousands separators after `Import-Csv`. Fixed in `Summarize-HwSamples` via `Parse-Num` (with Czech-comma regression test in `-SelfTest`) and verified by offline `-ReprocessDir` (`3911.1 -> 3913.8 MB`).

### Visual Verification (Frozen Tick `5493040`)

- **`VisualDiff(day=1.5989, night=0.5210)`** (3D-only excluding UI: day `1.9273`, night `0.5826`).
- Spatial diff grid confirmed foreground near shadows (buildings, trees, vehicles, near props) are 100% preserved; foreground variance comes from 0.6 s tree wind sway (`~50/50` brighter/darker), while distant prop/citizen shadow softening affects only `~0.3–0.5%` of mid/far pixels.

### Verdict

**HOLD / KEEP EXPERIMENTAL OPT-IN ONLY (default `false`, do NOT integrate into standard build).** The optimization is safe, zero-alloc, and visually clean (`-0.67 ms` GPU Active, `-2.43 ms` P99, `+1.5–1.9%` FPS), but falls short of the **`GpuActive < 18.0 ms`** target and does not justify enabling by default.
