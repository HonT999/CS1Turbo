# Step 2.2 Tree Shaders & Unity 5.6.7f1 Bundle Report

## 1. Clean-Room Tree AssetBundle Summary

| Item | Value |
| --- | --- |
| Bundle Path (repo) | `assets/bundles/cs1turbo-trees-win.bundle` |
| Bundle Path (lab build) | `unity-lab/Builds/Bundles/cs1turbo-trees-win.bundle` |
| Byte Size | **`14,690` bytes** |
| Unity Version | `5.6.7f1 (e80cc3114ac1)`, Target `StandaloneWindows64` (DX11) |
| Build Diagnostics | `0` C# errors, `0` shader errors, `0` warnings (`CS1TurboLabBuilder.BuildTreeBundle`) |
| Runtime RX 6500 XT Check | `tree_bundle_check: "loaded(3/3_supported)"`, `tree_bundle_ok: true` |
| Variant Keep Material | `Assets/Generated/CS1Turbo_TreeDmiKeepVariant.mat` (`enableInstancing = true` for `CS1Turbo/TreeNearInstancedDMI`) |

*No vanilla or third-party shader source was copied. All three shaders are clean-room Unity `5.6.7f1` implementations.*

## 2. Exact Shader Names & Property Bindings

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

### Shader Matrix

| Shader Name | Source File | Target / Backend | Passes | Properties |
| --- | --- | --- | --- | --- |
| `CS1Turbo/TreeNearInstancedIndirect` | `unity-lab/Assets/Shaders/CS1Turbo_TreeNearIndirect.shader` | SM `4.5` / `DrawMeshInstancedIndirect` | `PrePassBase`, `PrePassFinal`, `ForwardBase`, `ShadowCaster` | `_MainTex`, `_XYSMap`, `_Cutoff` (`0.5`), `_Shininess` (`0.20`), `_CS1TreeInstances` |
| `CS1Turbo/TreeNearInstancedDMI` | `unity-lab/Assets/Shaders/CS1Turbo_TreeNearDMI.shader` | SM `3.5` / `DrawMeshInstanced` (`#pragma multi_compile_instancing`, 1-arg `UNITY_ACCESS_INSTANCED_PROP`) | `PrePassBase`, `PrePassFinal`, `ShadowCaster` | `_MainTex`, `_XYSMap`, `_Color` (`rgb=tint, a=wind`), `_ObjectIndex`, `_DisableRuined`, `_Cutoff` (`0.5`), `_Shininess` (`0.20`) |
| `CS1Turbo/TreeLodInstancedIndirect` | `unity-lab/Assets/Shaders/CS1Turbo_TreeLodIndirect.shader` | SM `4.5` / `DrawMeshInstancedIndirect` | `PrePassBase`, `PrePassFinal`, `ShadowCaster` | `_MainTex`, `_XYCAMap`, `_ShadowAMap`, `_ShadowMatrix`, `_TileRect`, `_Cutoff` (`0.5`), `_Shininess` (`0.15`), `_CS1TreeInstances` |

*Both Indirect shaders use explicit world-space normal-offset shadow bias (`sqrt(max(0.0, 1.0 - shadowCos * shadowCos))`) + `mul(UNITY_MATRIX_VP, wp)` in `SHADOWCASTER` to bypass Unity `5.6`'s stale `unity_ObjectToWorld` bug in `UnityClipSpaceShadowCasterPos()`.*

*Note on Near & LOD mesh parity:* Verified via Mono.Cecil IL disassembly of `TreeManager::Awake`, `TreeManager::OnPostRender`, `TreeInstance::RenderInstance(7)`, and `TreeInstance::RenderLod(2)`:
- `TreeManager::Awake` shader IDs: `_XYCAMap`, `_ShadowAMap`, `_ShadowMatrix`, `_Color`, `_DisableRuined`, `_ObjectIndex`, `_TileRect`, `_TreeLocation`, `_TreeColor`, `_TreeObjectIndex`, `_TreeDisableRuined`.
- Near (`m_mesh`, `m_material`): rendered with `Quaternion.identity`, uniform `scale`, `_Color = m_defaultColor * brightness` with `.a = GetWindSpeed(pos)`, `_ObjectIndex`, `_DisableRuined` (`0`/`1`).
- LOD (`m_lodMesh1`, `m_lodMaterial`): `position.y += m_generatedInfo.m_center.y * (scale - 1f)`, color converted to `.linear` before upload, atlas textures baked by `TreeManager::OnPostRender` (`m_renderDiffuseTexture`, `m_renderXycaTexture`, `m_renderShadowTexture`).
- Fog (`#pragma multi_compile_fog`), alpha cutout (`clip(alpha - _Cutoff)`), wind sway (`_Time.y * colorWind.a`), ambient + `_LightBuffer` included.

## 3. Safe DX11 Teardown Order & `0xC0000005` Investigation

### Recommended `ReleaseAllBuffers()` Order for `TreeInstancer.cs`
1. Detach any active `RenderTexture` (`RenderTexture.active = null; cam.targetTexture = null;`).
2. Unbind every `ComputeBuffer` (`mat.SetBuffer("_CS1TreeInstances", (ComputeBuffer)null)`), then destroy cloned instanced materials.
3. Flush queued DX11 commands (`GL.Flush()`).
4. Call `.Release()` on all `ComputeBuffer`s and null out references (idempotent guard across `OnLevelUnloading` / `RemoveHarmony` / `OnDisable` / `OnDestroy` / `OnApplicationQuit`).
5. Release/destroy any owned `RenderTexture`, `Texture2D`, or procedural `Mesh`.

### `InstancingLab.exe` Shutdown Exception Status (2 attempts exhausted)
- **Symptom:** Player runs in `26–30s` with **zero hang**, writes `lab_results.json` (`asset_bundle_ok: true`, `tree_bundle_ok: true`, all 8 modes `mean_abs_diff = 0.000`, `100.00%` within tol `6`), logs `CS1TurboLab tree bundle check: loaded(3/3_supported)` and `CS1TurboLab results written to: ...`, and then crashes **only during native `Application.Quit()` teardown** with `0xC0000005`.
- **Event Log (identical across both attempts):**
  - Application: `InstancingLab.exe`, version `5.6.7.3267`, timestamp `0x5c73fc7c`
  - Faulting module: `InstancingLab.exe`
  - Exception code: `0xc0000005` (`-1073741819`)
  - Fault offset: **`0x00000000010b8314`**
- **Attempts made:**
  1. Coroutine `Start()`/`RunSuite()`, removed `Environment.Exit()`, added idempotent `ReleaseAllResources()` (`Destroy` + `.Release()` + `.Dispose()` + 1 drain frame) -> `0xC0000005` at `+0x010b8314`.
  2. Switched to `DestroyImmediate` on materials/RT/meshes/textures + `SetBuffer("_CS1TreeInstances"/"_CS1Instances", null)` + `GL.Flush()` + **2** drain frames before `Application.Quit()` -> identical `0xC0000005` at `+0x010b8314`.
- **Note for live CS1 testing:** `InstancingLab.exe` still exhibits Unity `5.6.7f1` DX11 native teardown `0xC0000005` at `+0x010b8314` *after* all output is written. When testing `TreeInstancer` live in `Cities.exe`, verify clean unload / quit explicitly before promoting out of `[Experimental]`.
