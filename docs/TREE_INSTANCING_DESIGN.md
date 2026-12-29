# CS1 Turbo v1.3 — Krok 2.2: Technický návrh `TreeInstancer` & `TreeBillboardInstanced` (Unity 5.6.7f1 DX11)

> **Stav:** Technický návrh (čistě clean-room). Implementace ve hře je podmíněna výsledky **Kroku 2.0 (`-RenderDiag`)** a **Varianty A** — nenasazovat před potvrzením skutečného ROI.  
> **Cíl:** Nahradit nebatchované near stromy (`Custom/Trees/Default`, `SGL=0, MLT=0, INS=0`) a vzdálené LOD batche (`TreeInfo.m_lodMesh1/4/8/16`, max 16/draw) skutečným **DX11 GPU instancingem** (`Graphics.DrawMeshInstancedIndirect`) s vlastními clean-room shadery.

---

## 1. Ověřený vanilla stav (`Assembly-CSharp.dll` + `resources.assets`)

- **`TreeManager.EndRenderingImpl(CameraInfo)`:**
  - Iteruje viditelné `RenderGroup` buňky a v nich grid `540 × 540` (`TreeManager.m_treeGrid`, linked list přes `TreeInstance.m_nextGridTree`).
  - Pro každý **near** strom volá `TreeInstance.RenderInstance` → `Graphics.DrawMesh` (1 draw call na každý strom, protože shader `Custom/Trees/Default` **nepodporuje ani `MULTI_INSTANCE`**!).
  - Pro **LOD** stromy ukládá pozice/barvy/objectIndices/disableRuined do `TreeInfo.m_lod*` a splachuje `TreeInstance.RenderLod` po dávkách **`1/4/8/16`**.
- **Dense Center baseline (`snapshot_Center.json`):** `87` near (`Default`) + `152` LOD (`2 357` LOD instancí, průměr `15,51`/batch) = **`239` reálných `DrawMesh` volání** (v zalesněných pohledech násobně víc).
- **`TreeManager.OnPostRender()`:** generuje tree billboard atlas (`Custom/Trees/Render`). Ten zůstane plně zachován (včetně kompatibility s `TreeAtlasThrottle` a `Theme Mixer`).

---

## 2. Clean-room architektura (`TreeInstancer` + `TreeBillboardInstanced`)

### A. Datový layout instance (`48 B`, zarovnáno na `float4`)

```hlsl
struct CS1TreeInstanceData
{
    float4 posScale;     // xyz = world position, w = uniform scale
    float4 colorWind;    // rgb = linear tint * brightness, a = wind sway factor
    float4 dataRotRuined;// x = disableRuined, y = sin(yaw), z = cos(yaw), w = lodBlend
};
```

- **Near 3D stromy (`TreeInstancer`):** `Graphics.DrawMeshInstancedIndirect(treeInfo.m_mesh, 0, instMaterial, bounds, argsBuffer, 0, null, castMode, receiveShadows, treeLayer, null)`.
  - Dva `ComputeBuffer`y na aktivní `TreeInfo` (nebo sdílený pool): **casters** a **non-casters** (pro integraci se selektivním shadow-caster filtrem).
  - Počet draw calls na viditelný druh stromu: **`1` (bez stínů) nebo `2` (se shadow-budget splitem)** místo desítek `Default` volání.
- **Vzdálené billboardy (`TreeBillboardInstanced`):** stejný `CS1TreeInstanceData` buffer, sdílený `treeInfo.m_lodMaterial` atlas texture (`_MainTex`), vykreslený přes quad/cross-card mesh v jediném `DrawMeshInstancedIndirect` volání pro každý druh stromu místo `m_lodMesh16` (`152` → `~10–20` volání).

### B. Clean-room Unity `5.6.7f1` Legacy Deferred shadery

Žádné kopírování shaderů z `LightAndShadeCS1` ani Colossal Order. Oba shadery (`CS1Turbo/TreeInstanced`, `CS1Turbo/TreeBillboardInstanced`) se zkompilují v izolovaném projektu `unity-lab/` pro **Direct3D 11 (`#pragma target 4.5`)**:

1. **`Pass { Tags { "LightMode" = "PrePassBase" } }`** — transformace `SV_InstanceID` z `StructuredBuffer<CS1TreeInstanceData>`, rotace kolem osy Y (`sin/cos`), jednoduchý deterministický sway větru z `_Time.y` × `colorWind.a`, alpha-clip (`clip(alpha - _Cutoff)`), zápis packed world normal + specular power.
2. **`Pass { Tags { "LightMode" = "PrePassFinal" } }`** — vzorkování `_MainTex`, násobení lineární `colorWind.rgb`, ruined terrain tint podle `dataRotRuined.x` (pokud není zakázáno), kombinace s `_LightBuffer` a `UNITY_LIGHTMODEL_AMBIENT`, fog podpora (`#pragma multi_compile_fog`).
3. **`Pass { Tags { "LightMode" = "ShadowCaster" } }`** — stejná vertex transformace + `clip()`, bez zbytečných texture/lighting výpočtů.
4. **Kompatibilita s `CS1` Legacy Deferred:** nevyžaduje `INSTANCING_ON` ani `#pragma multi_compile_instancing` (používá přímo `StructuredBuffer` + `SV_InstanceID`), čímž odpadá riziko stripped variant v AssetBundle.

---

## 3. Spatial Culling (DX11-only gate)

- **Etapa 1 (CPU group visibility — bezpečná, zero compute dependency):**
  - Sbírá stromy pouze z viditelných `RenderGroup` buněk (`RenderManager.m_renderedGroups`).
  - Plní předalokovaná `TreeInstanceData[]` pole (zero per-frame alloc) a jednou za snímek volá `buffer.SetData(...)` jen pro aktivní druhy.
- **Etapa 2 (volitelný DX11 ComputeShader cull):**
  - Ukládá celé město v chunkových `ComputeBuffer`ech (reupload jen při změně checksumu chunku → např. `Move It`, stavba/kácení).
  - Na GPU počítá frustum + distance + LOD split a zapisuje `IndirectArguments`.
  - **Bezpečnostní omezení:** výhradně `SystemInfo.graphicsDeviceType == GraphicsDeviceType.Direct3D11 && SystemInfo.supportsComputeShaders` (v Unity 5.6 na OpenGL Core zápis do `IndirectArguments` z compute shaderu padá).

---

## 4. Rozpočet VRAM & PCIe 3.0 ×4 (RX 6500 XT 4 GB)

| Položka | Velikost | Poznámka |
|---|---:|---|
| `10 000` near stromů (`48 B`) | `~0,47 MB` | Triviální |
| `50 000` billboard stromů (`48 B`) | `~2,29 MB` | Při uploadu celého města |
| `262 144` max stromů CS1 (`48 B`) | `12,0 MB` | Absolutní teoretické maximum |
| `IndirectArguments` buffery (`20 B`/druh) | `< 0,01 MB` | Zanedbatelné |
| AssetBundle (`2` shadery DX11) | `< 0,2 MB` | Uvolněn hned po načtení shaderů (`bundle.Unload(false)`) |

- **Idle eviction:** buffery pro nepoužívané druhy stromů uvolnit po `60 s`; kompletní `Release()` při `OnLevelUnloading` a `Full Rollback`.
- **PCIe šířka pásma:** Etapa 1 uploaduje jen viditelné stromy (~`100–300 KB/frame` = `< 0,02 ms` přes PCIe 3.0 ×4); Etapa 2 jen při editaci chunku.

---

## 5. Invalidace, fallback & kompatibilita

- **Fallback:** při `!SystemInfo.supportsInstancing`, non-DX11, chybějícím AssetBundle, shader `!isSupported`, nepodporovaném vlastním shaderu na assetu (custom modovaný strom s jiným shaderem) nebo výjimce plynule propadne zpět na vanilla `TreeInstance.RenderInstance` / `RenderLod` bez zmizení jediného stromu.
- **Výjimky ze zkratky:** hořící stromy (`m_burningTrees` fire efekt), stromy na budovách/silnicích (pokud nejsou v `m_treeGrid`), Info views (`InfoManager.CurrentMode != None`), editory a snow varianta (pokud není implementována v shaderu).
- **Kompatibilita:**
  - `FPSBooster`: nulový překryv (nezasahuje do `TreeManager`).
  - `ULOD` / `Render It!` / `Theme Mixer` / `Lumina`: respektuje `m_lodRenderDistance`, `TreeInfo` barvy, `RenderSettings` a aktivní info režim.
  - `Move It` / `TreeAnarchy` / `CSM` (multiplayer sync): při Etapě 1 čte živý `m_trees` každý snímek (nulové zastaralé cache!); při Etapě 2 přepočítává checksum chunku bez potřeby hooků na mutační API.
- **Default:** samostatný experimentální checkbox **`OFF`**, respektuje `Safe Mode` a `Full Rollback`.

---

## 6. Rozhodovací brána před implementací

1. Dokončit živý běh **Kroku 2.0 (`DiagRender130.ps1 -Run`)** a ověřit přesné `incl_avg_ms` / `excl_avg_ms` pro `TreeManager.EndRendering`, `TreeManager.BeginRendering` a `unique_prefabs_frame`.
2. Vyhodnotit výsledky **Varianty A** (`BuildingProps` cache, `FarBuilding`, selektivní shadow-caster budget).
3. Ověřit výsledky izolovaného **Unity `5.6.7f1` testovacího prostředí (`unity-lab/`)** na RX 6500 XT (podpora `PrePassBase`/`PrePassFinal`/`ShadowCaster`, pixelová parita a DX11 stabilita).
4. Teprve pokud `TreeManager` vykazuje jasný přínos (`>= 1,5–2 ms` v Dense Center), přikročit k čistému prototypu `TreeInstancer`.
