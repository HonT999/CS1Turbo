# Step 2.2 Tree Shaders & Unity 5.6.7f1 Bundle Report (Wave 4 Upgraded)

## 1. Clean-Room Tree AssetBundle Summary

| Item | Value |
| --- | --- |
| Bundle Path (repo) | `assets/bundles/cs1turbo-trees-win.bundle` |
| Bundle Path (lab build) | `unity-lab/Builds/Bundles/cs1turbo-trees-win.bundle` |
| Byte Size | **`21,247` bytes** (upgraded with `_XYCAMap` inverted alpha + `Deferred` pass; previously `18,854` B) |
| SHA256 | `061207EA4AC8DD5F5264F6E48803B272D27B19787AFF75FEC6CE7D5E93C7ED26` |
| Unity Version | `5.6.7f1 (e80cc3114ac1)`, Target `StandaloneWindows64` (DX11) |
| Build Diagnostics | `0` C# errors, `0` shader errors, `0` shader warnings, `0` C# warnings |
| Runtime RX 6500 XT Check | `tree_bundle_check: "loadAll(3/3_supported)"`, `tree_bundle_ok: true`; all 6 live render checks PASS (`visible_diff_pct = 28.63–28.64%`, `shadow_diff_pct = 7.37–7.38%` with `_MainTex.a = 0`) |
| Variant Keep Material | `Assets/Generated/CS1Turbo_TreeDmiKeepVariant.mat` (`enableInstancing = true` for `CS1Turbo/TreeNearInstancedDMI`) |

*No vanilla or third-party shader source was copied. All three shaders are clean-room Unity `5.6.7f1` implementations.*

## 2. Exact `GetAllAssetNames()` & `LoadAllAssets<Shader>()` Verification

Verified live in Unity `5.6.7f1` player (`InstancingLab.exe`) on `AMD Radeon RX 6500 XT` (`Direct3D11`, SM `50`):

```text
CS1TurboLab tree bundle assets (4):
  assets/generated/cs1turbo_treedmikeepvariant.mat
  assets/shaders/cs1turbo_treelodindirect.shader
  assets/shaders/cs1turbo_treeneardmi.shader
  assets/shaders/cs1turbo_treenearindirect.shader

CS1TurboLab LoadAllAssets<Shader>: CS1Turbo/TreeNearInstancedIndirect found=True isSupported=True
CS1TurboLab LoadAllAssets<Shader>: CS1Turbo/TreeNearInstancedDMI found=True isSupported=True
CS1TurboLab LoadAllAssets<Shader>: CS1Turbo/TreeLodInstancedIndirect found=True isSupported=True
CS1TurboLab tree bundle check: loadAll(3/3_supported)
```

> [!IMPORTANT]
> **Root Cause Confirmed (`0502ec105cbb`):** Calling `bundle.LoadAsset<Shader>("CS1Turbo/TreeNearInstancedIndirect")` passes a shader *declaration* name instead of an asset path (`assets/shaders/cs1turbo_treenearindirect.shader`), so Unity `5.6.7f1` returns `null`. `TreeInstancer` MUST use `bundle.LoadAllAssets<Shader>()` and match `sh.name` (with fallback matching `bundle.GetAllAssetNames()`).

## 3. Exact Shader Names, Struct Layout & Wave 4 Upgrades

### Shared 48-Byte Per-Instance `StructuredBuffer` (`_CS1TreeInstances`)

Used by **both** `CS1Turbo/TreeNearInstancedIndirect` and `CS1Turbo/TreeLodInstancedIndirect`:

```hlsl
struct CS1TreeInstanceData
{
    float4 posScale;    // xyz = world pos (LOD includes m_generatedInfo.m_center.y * (scale - 1.0)), w = uniform scale
    float4 colorWind;   // rgb = tint color (m_defaultColor * brightness; LOD uses .linear), a = WeatherManager.GetWindSpeed(pos)
    float4 indexRuined; // xyz = objectIndex.xyz, w = disableRuined (0.0 or 1.0)
};
```

Stride: **`48` bytes** (`3 × 16` B).

### Shader Matrix (Wave 4 Upgrades)

| Shader Name | Asset Path in Bundle | Target / Backend | Passes | Wave 4 Sampling & Lighting |
| --- | --- | --- | --- | --- |
| `CS1Turbo/TreeNearInstancedIndirect` | `assets/shaders/cs1turbo_treenearindirect.shader` | SM `4.5` / `DrawMeshInstancedIndirect` | `PrePassBase`, `PrePassFinal`, `Deferred`, `ForwardBase`, `ShadowCaster` | Samples `_MainTex` (RGB) + **`_XYCAMap`** (`RG`=normal XY, `B`=inverted color mask `1.0 - xyca.b`, **`A`=inverted cutout alpha `1.0 - xyca.a`** when `_HasXycaMap > 0.5`; falls back to `_MainTex.a` otherwise), `indexRuined.w` root AO hook, **`ShadeSH9(half4(wn, 1.0))`** day/night ambient, explicit world-space normal-offset shadow bias + `UNITY_MATRIX_VP` in `SHADOWCASTER`. |
| `CS1Turbo/TreeNearInstancedDMI` | `assets/shaders/cs1turbo_treeneardmi.shader` | SM `3.5` / `DrawMeshInstanced` (`#pragma multi_compile_instancing`, 1-arg `UNITY_ACCESS_INSTANCED_PROP`) | `PrePassBase`, `PrePassFinal`, `Deferred`, `ForwardBase`, `ShadowCaster` | Same `_XYCAMap` inverted-alpha cutout, normal perturbation, inverted color mask, `_DisableRuined` root AO hook, **`ShadeSH9(half4(wn, 1.0))`** day/night ambient, fog, wind sway. |
| `CS1Turbo/TreeLodInstancedIndirect` | `assets/shaders/cs1turbo_treelodindirect.shader` | SM `4.5` / `DrawMeshInstancedIndirect` | `PrePassBase`, `PrePassFinal`, `ShadowCaster` | Camera-facing billboard expansion using `TEXCOORD1` (`m_renderUv0B..3B` corner offset) along `UNITY_MATRIX_V[0..1]`; samples `_MainTex`, `_XYCAMap` (view-space normal XY -> world normal, `.b` AO mask, `.a` cutout mask — **note: verify `clip(0.5 - xyca.a)` vs `clip(xyca.a - _Cutoff)` before testing LOD**), `_ShadowAMap`, safe `_TileRect` remap, `indexRuined.w` hook, **`ShadeSH9`** ambient. |

## 4. `m_lodMesh1` vs `m_renderMaterial` / `m_lodMaterial` Honesty Assessment (Mono.Cecil Verified)

Inspected `TreeInfo::InitializePrefab`, `TreeInfo::GenerateLodMesh`, `TreeInfo::SetRenderParameters`, `TreeManager::Awake`, `TreeManager::BeginRenderingImpl`, `TreeManager::OnPostRender`, `TreeInstance::CalculateGroupData(4)`, `TreeInstance::PopulateGroupData(13)`, `TreeInstance::RenderInstance(7)`, and `TreeInstance::RenderLod(2)` in `Assembly-CSharp.dll`:

- **Near (`TreeInfo.m_mesh`, `TreeInfo.m_material`):** Standard 3D mesh with real geometric normals and `Custom/Trees/Default` shader; rendered with `Quaternion.identity`, uniform `scale`, `_Color` (`rgb = m_defaultColor * brightness`, `a = GetWindSpeed(pos)`), `_ObjectIndex`, `_DisableRuined`. **High confidence for clean-room parity.**
- **LOD (`TreeInfo.m_lodMesh1`, `TreeInfo.m_lodMaterial`):**
  - `m_lodMaterial` is NOT a `Custom/Trees/Default` clone — it uses `RenderManager.m_properties.m_groupLayerShaders[m_treeLayer]` with keyword `MULTI_INSTANCE`, bound to the atlas `RenderTexture`s (`_MainTex = m_renderDiffuseTexture`, `_XYCAMap = m_renderXycaTexture`, `_ShadowAMap = m_renderShadowTexture`) rendered by `TreeManager::OnPostRender` using `m_renderMaterial`.
  - `m_lodMesh1` is a **4-vertex, 2-triangle (6-index) camera-facing impostor quad**, NOT a 3D mesh:
    - `POSITION`: `pos + (m_renderUv{k}B.x * scale, m_renderUv{k}B.y * scale, 0)` (in `GenerateLodMesh`, centered at `pos = 0, scale = 1`).
    - `NORMAL`: **stores relative `objectIndex` (`objectIndex - groupPosition`), NOT a geometric normal!**
    - `TEXCOORD0`: `m_renderUv0..3` (baked atlas tile UV corners).
    - `TEXCOORD1`: `m_renderUv0B..3B * scale` (camera-XY billboard corner offsets).
    - `COLOR`: `Color32` = `(m_defaultColor * brightness).linear`, `a = clamp(round(wind * 128), 0, 255)`.
  - **Honest Recommendation:** Validate **`-NearOnly` (`SmokeTreeInstancer130.ps1 -NearOnly`) FIRST** with automated day/night screenshots in live CS1 to lock in Near parity and `TreeManager` submission reduction. Treat `TreeLodInstancedIndirect` as higher visual risk (atlas packing, billboard pivot/lighting orientation, and `_ShadowMatrix` exact conventions in CS1's `m_groupLayerShaders`) until visually verified day & night in-game!

## 5. Safe DX11 Teardown Order & Lab Results

### Recommended `ReleaseAllBuffers()` Order for `TreeInstancer.cs`
1. Detach any active `RenderTexture` (`RenderTexture.active = null; cam.targetTexture = null;`).
2. Unbind every `ComputeBuffer` (`mat.SetBuffer("_CS1TreeInstances", (ComputeBuffer)null)`), then destroy cloned instanced materials.
3. Flush queued DX11 commands (`GL.Flush()`).
4. Call `.Release()` on all `ComputeBuffer`s and null out references (idempotent guard across `OnLevelUnloading` / `RemoveHarmony` / `OnDisable` / `OnDestroy` / `OnApplicationQuit`).
5. Release/destroy any owned `RenderTexture`, `Texture2D`, or procedural `Mesh`.

### Live AssetBundle Tree Shader Render Proof (RX 6500 XT DX11, `_MainTex.a = 0` + CS1 `_XYCAMap`)

Loaded `cs1turbo-trees-win.bundle` (`21,247 B`) via `AssetBundle.LoadFromMemory` -> `LoadAllAssets<Shader>()` -> `Unload(false)` (exact `TreeInstancer.cs` path) with 64 instances, `_MainTex.alpha = 0` everywhere, and `_XYCAMap` inverted cutout alpha (`0` opaque / `255` hole):

| Rendering Path | Mode | Supported | `visible_diff_pct` | `shadow_diff_pct` |
| --- | --- | :---: | ---: | ---: |
| `DeferredLighting` | `TreeNearIndirect` | `True` | `28.63%` | `7.37%` |
| `DeferredLighting` | `TreeNearDMI` | `True` | `28.64%` | `7.37%` |
| `DeferredShading` | `TreeNearIndirect` | `True` | `28.64%` | `7.38%` |
| `DeferredShading` | `TreeNearDMI` | `True` | `28.64%` | `7.38%` |
| `Forward` | `TreeNearIndirect` | `True` | `28.64%` | `7.38%` |
| `Forward` | `TreeNearDMI` | `True` | `28.64%` | `7.38%` |

Visual inspection of rendered PNGs confirmed lit green proxy trees, cutout holes from `_XYCAMap.a`, and sharp ground shadows across all 3 rendering paths.

### Lab Run Status (`task-741`, RX 6500 XT DX11)
- `asset_bundle_check: "loaded(4/4_supported)"`, `asset_bundle_ok: true`
- `tree_bundle_check: "loadAll(3/3_supported)"`, `tree_bundle_ok: true`
- All 8 synthetic lab modes (`DeferredLighting` & `Forward`): `mean_abs_diff = 0.000`, `100.00%` within tol `6` (`DeferredLighting`: `Classic 7.4497 ms` -> `Batch16 1.2678 ms` -> `DMI 0.8691 ms` -> `Indirect 0.3153 ms`; `Forward`: `Classic 6.2535 ms` -> `Batch16 1.1935 ms` -> `DMI 0.9398 ms` -> `Indirect 0.4011 ms`).
- **Known Unity `5.6.7f1` lab teardown crash:** `InstancingLab.exe` still exits with `0xC0000005` (`-1073741819`) *after* flushing `lab_results.json` and all PNGs during native `Application.Quit()` teardown. Live CS1 unload/quit is monitored via `SmokeTreeInstancer130.ps1`'s `exit.txt` (which recorded clean `SMOKE_ON exit 1` vs `SMOKE_OFF exit -805306369` in `ee06e2e313b5`).
