# CS1 Turbo v1.3 — Fáze 1: Read-Only Analýza Renderovací Pipeline & GPU Instancingu

> **Stav:** Fáze 1 dokončena (read-only audit, bez změn v `src/`, bez nasazení DLL, bez spuštění hry).  
> **Větev / základ:** `v1.3-rendering` založená přímo z oficiálního tagu `v1.2.3` (`57ebacbda2a53044cdf82a4a86feb1a99ba7f390`). Publikovaná `main` i lokálně nasazená `v1.2.3` DLL zůstávají nedotčeny.  
> **Cílové prostředí:** Unity `5.6.7f1` DX11 (`Cities.exe` `5.6.7.15207619`) | Ryzen 5 3600 | RX 6500 XT 4 GB (PCIe 3.0 ×4) | 32 GB RAM | 1080p / 144 Hz | `MaximumQuality` + `CrispNordic` | LS OFF pro měření.

---

## 1. Exekutivní shrnutí & otevřený verdikt

**Přímý GPU instancing přes `Graphics.DrawMeshInstanced` na vanilla CS1 shaderech a materiálech NENÍ proveditelný.** Hlubší audit `Assembly-CSharp.dll`, `UnityEngine.dll` a všech 108 `ClassID 48` shader objektů v `Cities_Data\resources.assets` navíc ukázal **tři zásadní skutečnosti**, které mění původní předpoklady z `ROADMAP_V1_3.md`:

1. **Blokátor 1 — `0 / 108` vanilla shaderů obsahuje `INSTANCING_ON`:**  
   Žádný vanilla `Custom/*` shader v `resources.assets` (ani `unity_builtin_extra`) není zkompilován s `#pragma multi_compile_instancing` (pozitivní kontrola: `unity default resources` obsahuje `27` výskytů `INSTANCING_ON`). Vanilla hra místo toho používá vlastní pre-Unity-5.4 pseudo-instancing přes klíčová slova `SINGLE_INSTANCE` / `MULTI_INSTANCE` a předsloučené meshe (`1/4/8/16`, u budov a sítí `1/4/8`). Volání `Graphics.DrawMeshInstanced` na vanilla materiál buď vyhodí `InvalidOperationException` (pokud není nastaveno `enableInstancing = true`), nebo bez varianty `INSTANCING_ON` nedokáže předat per-instance matice.
2. **Blokátor 2 — Toolchain a licenční hranice pro vlastní shadery:**  
   Skutečný HW instancing (`Graphics.DrawMeshInstanced` nebo `Graphics.DrawMeshInstancedIndirect` se `StructuredBuffer` + `SV_InstanceID`) v CS1 **Legacy Deferred** pipeline (`RenderingPath.DeferredLighting`: `PrePassBase` + `PrePassFinal` + `ShadowCaster`) vyžaduje vlastní clean-room shadery zkompilované v **Unity 5.6.x Editoru** do AssetBundle. Na tomto PC Unity 5.6 Editor není nainstalován (k dispozici je pouze `fxc.exe` z Windows SDK `10.0.26100.0`). Z open-source projektu `LightAndShadeCS1` (`atianthony12/LightAndShadeCS1`, MIT pro C#) **nesmíme a nebudeme kopírovat** jejich předkompilované shader bundly ani `GameLight.cs`, protože jejich licence je výslovně vyjímá z MIT jako deriváty shaderů Colossal Order.
3. **Blokátor 3 — Skutečné renderovací příkazy jsou o 2 řády nižší než `m_drawCallData.m_batchedCalls` (většina objektů už je batchovaná):**  
   IL disassembly potvrdilo, že `m_drawCallData.m_batchedCalls` **nejsou draw calls**, ale počet **ušetřených instancí/objektů**. Skutečný počet `Graphics.DrawMesh` / `CommandBuffer.DrawMesh` volání v `Dense Center` (`snapshot_Center.json`) je **`1 647`** (`534 Default + 981 LOD + 132 Overlay`), nikoliv `109 755`! Po započtení 4 shadow kaskád, Legacy Deferred průchodů a `LightSystem` to odpovídá řádově **`~5 000–7 500` skutečným DX11 `DrawIndexed` voláním** na snímek. Samotný `PropManager` má v `Dense Center` overview pouze **`11` near (`Default`)** a `188` LOD draw calls (`1 549` propů, průměr `8,24` / batch) → samotný GPU instancing propů zde ušetří jen ~`70–110` draw calls (~5–6 % submitů, realisticky **`+0,5 až +1,5 FPS`**).

### Kde je skutečných +13,81 ms propadu v Dense Center (`14,69 → 28,50 ms`)?

| Metrika (`ZoneDiag/c3596e2eb44a`) | Outskirts | Dense Center | Delta | Co to přesně znamená |
|---|---:|---:|---:|---|
| `msBetweenPresents` (avg / med) | `14,693 / 14,170 ms` | `28,496 / 27,961 ms` | `+13,803 ms` | `68,06 → 35,09 FPS` (`-48,4 %`) |
| `msBetweenPresents` (P99 / max) | `21,284 / 143,998 ms` | `37,037 / 148,812 ms` | `+15,753 ms` | `Over33`: `1 → 59` snímků |
| `msInPresentAPI` (wait) | `0,509 ms` | `0,493 ms` | `-0,016 ms` | Nezměněno |
| `CpuEst` (`FrameTime − Present`) | `14,18 ms` | `28,00 ms` | `+13,82 ms` | **Primární limit: 1 CPU jádro (`CpuMaxCore = 100 %`)** |
| `Camera.main` (`onPreCull..onPostRender`) | `2,969 ms` | `7,829 ms` | `+4,860 ms` | Unity culling + 4 shadow kaskády + Deferred + DX11 submit |
| **Mimo `Camera.main`** (`CpuEst − Cam`) | **`11,21 ms`** | **`20,17 ms`** | **`+8,96 ms`** | **Téměř 2× větší nárůst než samotná `Camera.main`!** (`RenderManager.LateUpdate` C# průchody + ostatní kamery/UI/render-thread sync) |
| `msGPUActive` (avg / med / P99) | `9,928 / 9,694 / 14,698 ms` | **`19,592 / 19,119 / 27,622 ms`** | `+9,664 ms` | GPU běží ~`68,7 %` času → **aktuální GPU strop ≈ `51,0 FPS`** |
| `msUntilRenderComplete` (avg / P99) | `6,466 / 10,670 ms` | `8,167 / 12,064 ms` | `+1,701 ms` | Čas od začátku renderu po dokončení GPU |
| `SimStep` (`SimulationStep`) | `4,228 ms` (`59,82 t/s`) | `4,809 ms` (`59,80 t/s`) | `+0,581 ms` | Simulace běží na vlastním vlákně; viz pauza níže |
| `VRAM Dedicated / Shared` (avg) | `3 915 / 383 MB` | `3 906 / 383 MB` | `-9 / 0 MB` | **Shared VRAM je identická → nedokazuje aktivní PCIe spill** jako příčinu propadu 68 → 35 FPS |
| Skutečná `DrawMesh` volání (`Def + Lod + Ovl`) | `537` (`59 + 419 + 59`) | **`1 647`** (`534 + 981 + 132`) | `+1 110` (`3,07×`) | Interní `Total` (`36 341 → 109 755`) klame |

Kontrolní důkaz z dřívějších A/B testů v **pauze** (`SimStep ≈ 0,31–0,35 ms`):
- `ShadowAB` (`4 → 2` kaskády, nulový drift): `27,726 → 26,950 ms` (`36,07 → 37,11 FPS`, **`+1,04 FPS`**), `GpuActive 18,891 → 18,143 ms` (`-0,748 ms`), `Cam 8,082 → 7,575 ms` (`-0,507 ms`).
- `LodAB` (`1,00 → 0,65`, `BuildingManager Default 204 → 62`): `29,162 → 27,990 ms` (`34,29 → 35,73 FPS`, **`+1,44 FPS`**), `GpuActive 20,118 → 19,265 ms` (`-0,853 ms`), `Cam 8,162 → 7,801 ms` (`-0,361 ms`).

**Závěr:** Dense Center je **současně CPU single-thread limitovaný** (`28,00 ms`, z toho **`20,17 ms` mimo `Camera.main`!**) i s relativně těsným **GPU stropem `19,59 ms` (~`51,0 FPS`)**. Proto izolovaný GPU instancing propů nepřinese cílových 45–55+ FPS. Pro skutečný skok je nutné nejdříve přesně rozměřit a snížit CPU režii v `RenderManager.LateUpdate`, poté zacílit na `TreeManager` / `BuildingProps` / selektivní shadow casters a nakonec ve Fázi 3 snížit `GpuActive` pod `18,0 ms`.

*(Poznámka k VRAM/PCIe: hodnota `383 MB` shared VRAM je shodná v Outskirts i v Dense Center; samotný čítač shared GPU memory neprokazuje aktivní PCIe 3.0 ×4 thrashing během renderování. Přesto při alokaci jakýchkoli nových `ComputeBuffer` / `Mesh` / `RenderTexture` na 4 GB RX 6500 XT nesmíme vyvolat nový spill.)*

---

## 2. Audit Unity 5.6.7f1 & DX11 GPU Instancing API

Přímo ověřeno přes Mono.Cecil na `Cities_Data\Managed\UnityEngine.dll` (`5.6.7f1`):

| API / vlastnost | Dostupnost | IL / technické omezení v Unity 5.6.7f1 DX11 |
|---|---|---|
| `SystemInfo.supportsInstancing` | ANO | Tvrdý guard uvnitř `Graphics.DrawMeshInstancedImpl` — při `false` hází `InvalidOperationException`. |
| `Material.enableInstancing` | ANO | Povinný guard v `DrawMeshInstancedImpl` — bez `true` hází `InvalidOperationException("Material needs to enable instancing...")`. |
| `Graphics.DrawMeshInstanced` | ANO | Přijímá `Matrix4x4[]` nebo `List<Matrix4x4>`. **Hard cap `kMaxDrawMeshInstanceCount = 1023`** na jedno volání (`ArgumentOutOfRangeException` při překročení). Vyžaduje shader variantu `INSTANCING_ON`. |
| `Graphics.DrawMeshInstancedIndirect` | ANO | Přijímá `ComputeBuffer` (`IndirectArguments`, 5× `uint`) + `Bounds`. **Bez CPU limitu 1023**, nevyžaduje `INSTANCING_ON` (používá vlastní `StructuredBuffer` + `SV_InstanceID`). Funguje spolehlivě na DX11; *pozor: na OpenGL Core (Linux/macOS) v Unity 5.6 padá zápis do indirect args z compute shaderu.* |
| `CommandBuffer.DrawMeshInstanced` / `Indirect` | ANO | Stejná omezení; použitelné uvnitř `CameraEvent` passů (`LightSystem` používá `CameraEvent.AfterLighting = 7`). |
| `MaterialPropertyBlock` array API | ANO | `SetFloatArray`, `SetVectorArray`, `SetMatrixArray` (overload pro pole i `List<T>`), `SetBuffer`. Pro `DrawMeshInstanced` musí délka polí odpovídat počtu instancí a shader musí deklarovat `UNITY_INSTANCING_CBUFFER_START`. |
| Stíny (`ShadowCastingMode`) | ANO (podmíněno) | Instanced shadow pass vyžaduje platný `ShadowCaster` pass s podporou instancingu (jinak stíny zmizí nebo se vykreslí všechny instance na originu). |
| Per-instance frustum culling | **NE** | Unity culluje celý batch jako jeden AABB box. Pokud je 1 023 instancí rozptýlených po městě, GPU zpracuje všechny viditelné i neviditelné v batchi. Nutný vlastní spatial/chunk culling. |

### Rendering Path v Cities: Skylines
Ověřeno přes `Assembly-CSharp.dll` a `CameraEvent` enum:
- Hlavní kamera (`LoadingManager.Awake`), `DecorationRenderer.Awake` i `TreeManager.Awake` explicitně nastavují `renderingPath` (v IL hodnota `0` = `VertexLit` v defaultní inicializaci před přepnutím přes `CameraController` / `RenderProperties`, v runtime CS1 běží hlavní kamera v **Legacy Deferred** — `RenderingPath.DeferredLighting = 2`).
- `LightSystem.InitializeProperties` připojuje `m_lightBuffer` (`CommandBuffer`) na **`CameraEvent.AfterLighting` (`7`)**.
- Vlastní instanced shadery musí tedy obsahovat kompatibilní passy pro **Legacy Deferred (`PrePassBase`, `PrePassFinal`) + `ShadowCaster`** (a korektně zapsat G-Buffer normály/lesk, hloubku a osvětlení).

---

## 3. Audit vanilla CS1 shaderů (`resources.assets`, 108 Shader objektů)

Přímý parser binární tabulky objektů `resources.assets` (`version=17`, `Unity=5.6.7f1`, `ClassID == 48 = Shader`, `108` shaderů) + kontrola `unity_builtin_extra` a `unity default resources`:

- **`resources.assets` (108 shaderů):** `INSTANCING_ON = 0`.
- **`unity_builtin_extra`:** `INSTANCING_ON = 0`.
- **`unity default resources` (pozitivní kontrola):** `INSTANCING_ON = 27` (základní interní Unity shadery, nepoužívané pro CS1 objekty).

| Shader | Velikost | `SINGLE_INSTANCE` | `MULTI_INSTANCE` | `ANIMATED_INSTANCE` | `INSTANCING_ON` | Poznámka |
|---|---:|:---:|:---:|:---:|:---:|---|
| `Custom/Props/Prop/Default` | 250,5 KB | ANO | ANO | NE | **NE** | Vanilla batch cap `16` (přes `m_lodMeshCombined*`) |
| `Custom/Props/Prop/AnimUV`, `Fence`, `Flag`, `Floating`, `Rotating`, `TrafficLight`, `Billboard`, `Bollard`, `SequencedLight` | 235–637 KB | ANO | ANO | NE | **NE** | Speciální vertex/UV efekty, per-instance params |
| `Custom/Props/Decal/Blend`, `Solid` | 223–312 KB | ANO | ANO | NE | **NE** | Decaly už mají `4/8/16` batching (`InitMeshDataDecal`) |
| `Custom/Props/Decal/Scene` | 6,8 KB | NE | NE | NE | **NE** | Nebatchovaný scene decal |
| **`Custom/Trees/Default`** | **370,9 KB** | **NE** | **NE** | **NE** | **NE** | **Near stromy nepodporují ani `MULTI_INSTANCE`!** |
| `Custom/Trees/Group` | 276,4 KB | ANO | ANO | NE | **NE** | Vzdálené billboard stromy (`RenderGroup` + `TreeInfo.m_lodMesh*`) |
| `Custom/Trees/Render` | 22,5 KB | NE | NE | NE | **NE** | Generování tree atlasu (`TreeManager.OnPostRender`) |
| `Custom/Vehicles/Vehicle/Default`, `Train`, `Aircraft`, `Ship`, `Helicopter`, `Underground` | 8,9–84,2 KB | ANO | ANO | NE | **NE** | Plus `RaceVehicle*`, `Rotors`, `Billboard` (`MLT=1`, `INS=0`) |
| `Custom/Citizens/Citizen/Default`, `Multicolor`, `Underground` | 8,0–58,6 KB | ANO | ANO | NE | **NE** | `MLT=1`, `INS=0` |
| `Custom/Buildings/Building/Default`, `Basement` | 236–249 KB | ANO | ANO | ANO | **NE** | `ANIMATED_INSTANCE` + height/water mapy |
| `Custom/Buildings/Building/AnimUV`, `Construction`, `Fence`, `Floating`, `NoBase`, `Snow`, `Water`, `WaterFlow`, `WindTurbine` | 10,9–262,5 KB | ANO | ANO | NE | **NE** | Vysoká rozmanitost shaderů |
| `Custom/Buildings/Group/Default` | 54,5 KB | NE | NE | NE | **NE** | Sloučený `RenderGroup` / `MegaRenderGroup` mesh |
| `Custom/Net/Road`, `RoadBridge`, `TrainBridge`, `Fence`, `Electricity`, `Building`, `EventRoad*`, `Metro`, `Water` | 24–1 577 KB | ANO | ANO | NE | **NE** | Komplexní bezier/deformace maticemi (`m_leftMatrices`, `m_rightMatrices`) |
| `Custom/Net/Group/Road`, `Electricity`, `NetBuilding`, `Metro`, `Water` | 9,4–296 KB | NE | NE | NE | **NE** | Sloučený `RenderGroup` / `MegaRenderGroup` mesh |
| `Custom/Terrain/Default` | 261,8 KB | NE | NE | NE | **NE** | Heightmap terrain patche |
| `Custom/Lights/Group`, `GroupVolume`, `FloatingGroup`, `FloatingGroupVolume` | 19,4–27,0 KB | ANO | ANO | NE | **NE** | Deferred light volumes (`LightSystem`) |

> **Důsledek pro `m_material.enableInstancing`:** Pouhé zapnutí `enableInstancing = true` na vanilla CS1 materiálech **nefunguje**. Vanilla shadery používají vlastní `MULTI_INSTANCE` mechanismus (index kopie uložený ve vertex datech sloučeného meshe + `SetVectorArray`/`SetMatrixArray` v `MaterialPropertyBlock`).

---

## 4. Renderovací pipeline CS1 & `m_drawCallData` vs reálné DX11 příkazy

### Tok snímku (`RenderManager.LateUpdate`)
Ověřeno z IL `RenderManager::LateUpdate` (`IL=384`):
1. `InfoManager.UpdateInfoMode()`
2. `RenderManager.UpdateCameraInfo()`
3. `RenderManager.UpdateColorMap()`
4. `IRenderableManager.BeginRendering(cameraInfo)` (např. `TreeManager` zde obnovuje tree atlas)
5. `RenderGroup.Render(cameraInfo)` → plní `m_renderedGroups` a aktualizuje dirty `RenderGroup/MeshLayer`
6. `MegaRenderGroup.Render()` → spojuje vzdálené `RenderGroup` meshe přes `Mesh.CombineMeshes`
7. `RenderGroup.Render(groupMask)` → odesílá nesloučené vrstvy (`Graphics.DrawMesh` + případný `CommandBuffer.DrawMesh`)
8. `IRenderableManager.EndRendering(cameraInfo)` → iteruje viditelné `m_renderedGroups` gridy a volá `PropInstance`/`TreeInstance`/`Vehicle`/`CitizenInstance`/`Building`/`NetNode`/`NetSegment.RenderInstance(...)`, nakonec pro každý prefab spláchne `RenderLod(...)`
9. `LightSystem.EndRendering(cameraInfo)` → odesílá dynamická světla do `m_lightBuffer` (`CommandBuffer.DrawMesh`) a `Graphics.DrawMesh`
10. Teprve **poté** následuje Unity render pass hlavní kamery (`Camera.onPreCull .. Camera.onPostRender`, tj. `CS1Turbo` metrika `Cam/Rnd Submit` = `7,829 ms` v Dense Center).

### Co přesně počítá `m_drawCallData`? (IL důkaz)
- **`RenderGroup.RenderMesh`:** `m_lodCalls += calls`, `m_batchedCalls += m_objectCount - calls`.
- **`PropInstance.RenderLod` / `TreeInstance.RenderLod` / `Vehicle.RenderLod` / `CitizenInstance.RenderLod` / `Building.RenderLod` / `NetSegment.RenderLod` / `NetNode.RenderLod`:**
  - `m_lodCalls += 1` (skutečně **1** `Graphics.DrawMesh` volání pro celý batch),
  - `m_batchedCalls += m_lodCount - 1` (**počet ušetřených instancí**, nikoliv draw callů!).
- **`TerrainPatch.Render`:** `m_lodCalls += 1`, `m_batchedCalls += 255` (konstanta pro patch).
- **`m_defaultCalls`:** 1 skutečné `Graphics.DrawMesh` (near/default, nebo `m_lodMeshCombined1` fallback).
- **`m_overlayCalls`:** 1 skutečné `Graphics.DrawMeshNow` (např. názvy ulic, okraje mapy, notifikace).

### Rozpad skutečných `DrawMesh` volání v Dense Center (`snapshot_Center.json`)

| Manažer | Out Real (`Def+Lod`) | Ctr `Def` | Ctr `Lod` | Ctr `Ovl` | Ctr **Real** (`Def+Lod+Ovl`) | Ctr `Bat` (ušetř. inst.) | Celkem LOD instancí (`Lod+Bat`) | Vanilla Batch Cap | Průměr inst./LOD batch |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **BuildingManager** | `114` (`5+109`) | `204` | `170` | `0` | **`374`** | `713` | `883` | `8` | `5,19` |
| **NetManager** | `50` (`16+34`) | `161` | `83` | `122` | **`366`** (`244` mesh) | `482` | `565` | `8` | `6,81` |
| **TreeManager** | `90` (`0+90`) | `87` | `152` | `0` | **`239`** | `2 205` | `2 357` | `16` | **`15,51`** |
| **PropManager** | `12` (`0+12`) | **`11`** | **`188`** | `0` | **`199`** | `1 361` | `1 549` | `16` | `8,24` |
| **TerrainManager** | `98` (`38+60`) | `64` | `91` | `0` | **`155`** | `8 553` | — | — | — |
| **RenderManager** | `93` (`0+93`) | `0` | `105` | `0` | **`105`** | `92 964` | — | — | — |
| **CitizenManager** | `0` (`0+0`) | `0` | `102` | `0` | **`102`** | `911` | `1 013` | `16` | `9,93` |
| **VehicleManager** | `21` (`0+21`) | `7` | `90` | `0` | **`97`** | `919` | `1 009` | `16` | `11,21` |
| Ostatní overlays | `5` | `0` | `0` | `10` | `10` | `0` | — | — | — |
| **Celkem** | **`537`** (vč. `59` ovl) | **`534`** | **`981`** | **`132`** | **`1 647`** | **`108 108`** | — | — | — |

*(Poznámka: v `LodAB/Lod1.00` byl zoom o něco blíže a `CitizenManager` měl `58 Default` + `82 LOD`, `VehicleManager` `43 Default` + `85 LOD`, `PropManager` `28 Default` + `195 LOD`, `BuildingManager` `204 Default` + `201 LOD` — podíl `Default` tedy výrazně závisí na zoomu kamery!)*

**Přepočet na přibližný počet skutečných DX11 `DrawIndexed` příkazů:**
- `1 647` Unity draw submissions × (Legacy Deferred `PrePassBase` + `PrePassFinal` + shadow kaskády podle vzdálenosti/casting režimu + `LightSystem` volumes + UI) ⇒ řádově **`~5 000–7 500` DX11 draw calls** v Dense Center (přesné číslo lze ve Fázi 3 ověřit nástrojem RenderDoc / PIX; interní `m_drawCallData` `109 755` tuto hodnotu nadhodnocuje ~`15–20×`).

**Ostatní `DrawMesh` volání v `Assembly-CSharp.dll`:**
- `RenderGroup.RenderMesh` (4 volací místa — `CommandBuffer` + `Graphics.DrawMesh`, s/bez `MaterialPropertyBlock`)
- `MegaRenderGroup.RenderMesh` (4 volací místa)
- `LightSystem.EndRendering` a `LightSystem.DrawLight` (po 2 voláních — `CommandBuffer.DrawMesh` + `Graphics.DrawMesh`)
- `TreeManager.OnPostRender` (2× `DrawMeshNow`) — generuje billboardy do atlasu.

---

## 5. Open-Source průzkum & licenční hranice

### `atianthony12/LightAndShadeCS1`
- **Licence:** C# kód je pod **MIT** (`Copyright (c) 2026 ant8163`).  
- **Výslovná výjimka (NEKOPÍROVAT):** vestavěné shader bundly (`RealLight/Resources/reallight-performance-*.bundle`, ostatní game-standing-in shadery) a `RealLight/Lighting/GameLight.cs` jsou **vyjmuty z MIT**, protože vycházejí ze shaderů/kódu Colossal Order. Do CS1 Turbo **nesmí** být převzat žádný jejich shader bundle ani kód pod touto výjimkou.
- **Architektonické lekce (nezávisle ověřené proti `Assembly-CSharp.dll`):**
  1. **`PropBatcher`:** Near propy lze částečně sloučit pomocí vanilla `MULTI_INSTANCE` klíčového slova a kopie materiálu, ale jen u *readable* meshů bez height/water map a roll/billboard efektů (CPU memory budget, max 16 kopí/mesh).
  2. **`PropInstancer` / `TreeInstancer` / `GpuTrees`:** Skutečný GPU instancing v CS1 používá **`Graphics.DrawMeshInstancedIndirect`** + `StructuredBuffer` + vlastní shader zkompilovaný v **Unity 5.6** (ne `DrawMeshInstanced` na vanilla materiály!). Pro stromy existuje navíc compute-shader culling (`GpuTrees`), ale ten v Unity 5.6 na OpenGL Core padá — bezpečný je jen na DX11.
  3. **`BuildingProps`:** V `BuildingAI.RenderProps` hra pro **každou** budovu v pohledu **každý snímek** opakuje `Randomizer`, lookup districtu/parku, `GetVariation`, `GetColor`, maticový součin a virtuální volání — přestože se props na nezměněné budově nemění. Uložení seznamu per-building eliminuje CPU overhead bez jediného vlastního shaderu.
  4. **`FarBuildings` & `FarMeshes`:** Zkrácený průchod pro vzdálené LOD budovy a dřívější předání buněk (`RenderGroup`) sloučeným meshům — snižuje C# režii v `RenderManager.LateUpdate`.
  5. **`ShadowBudget`:** Selektivní vypnutí `ShadowCastingMode` pro malé/vzdálené propy a vzdálené near stromy (zachovává 4 kaskády i plné stíny budov a silnic).

### Lokálně nainstalovaný `FPSBooster` (`FPS_Booster.dll`, `AutoPatcher.dll`, `BehaviourUpdater.dll`)
- Inspekce typů potvrdila, že `FPSBooster` optimalizuje `MonoBehaviour`/UI update smyčky (`UiUpdater`, `UiInputUpdater`, `UpdateManager`, `DynamicFontService`).
- **Nezasahuje** do `RenderGroup`, `PropInstance`, `TreeInstance`, `BuildingAI`, `Vehicle`, `CitizenInstance` ani `NetSegment` renderování → nulová kolize s CS1 Turbo v1.3 render výzkumem.

---

## 6. Matice proveditelnosti, rizik a potenciálního přínosu

| Manažer | Ctr `Def` / `Lod` / `Real` | Vanilla Batching | `DrawMeshInstanced` (vanilla shader) | Vlastní `Indirect` shader (Unity 5.6) | Hlavní bottleneck | Odhad FPS zisku v Dense Center | Riziko / kompatibilita | Verdikt & priorita |
|---|---:|---|:---:|:---:|---|---:|---|---|
| **PropManager** | `11` / `188` / `199` | `1/4/8/16` (`8,24`/batch, `MULTI_INSTANCE`) | **NE** (`INS=0`) | ANO (`StructuredBuffer`) | Nízký počet `Default` (`11`); LOD už je slušně batchovaný; CPU `BuildingAI.RenderProps` | Vanilla batcher: `+0 až +0,5` (zoom-in `+1–3`)<br>`Indirect`: `+0,5 až +1,5` | Decaly, `m_rollLocation`, height/water mapy, event billboards, `Move It`, `Render It!` | **Nízký samostatný zisk v overview**; vysoký zisk u `BuildingProps` cache (viz BuildingManager) |
| **TreeManager** | `87` / `152` / `239` | Near **žádný** (`SGL=0, MLT=0`)!<br>LOD `1/4/8/16` (`15,51`/batch) | **NE** (`INS=0`) | ANO (nejvyšší ROI) | `87` nebatchovaných near stromů + CPU walk přes `m_treeGrid` (`540×540`) | **`+2,0 až +5,0 FPS`** (více v lesnatých pohledech) | Vítr, `TreeControl`/anarchie mody, `TreeInfo` barvy, `ULOD` | **Nejlepší kandidát pro skutečný GPU instancing** (po vyřešení Unity 5.6 shader buildu) |
| **VehicleManager** | `7` / `90` / `97` | `1/4/8/16` (`11,21`/batch) | **NE** (`INS=0`) | ANO (složitější) | Per-instance barvy, světla/směrovky, podzemí, vleky; malý podíl submitů | **`+0,3 až +1,0 FPS`** | Vysoké riziko rozbití světel, barev a custom vozidel (`VehicleEffects`, `TMPE`) | **Nízká priorita** (až po Trees/Props, pokud vůbec) |
| **CitizenManager** | `0` / `102` / `102` | `1/4/8/16` (`9,93`/batch) | **NE** (`INS=0`) | ANO (střední) | V zoom-in `58` Default (`LodAB`); `0` Default v overview; animace končetin | Overview: **`+0 až +0,5 FPS`**<br>Zoom-in: `+0,5–1,5` | Skinned/animated vertices, 4-channel barvy, davy | **Nízká priorita** |
| **BuildingManager** | **`204`** / `170` / **`374`** | `1/4/8` (`5,19`/batch, `ANIMATED_INSTANCE`) | **NE** (`INS=0`) | **Velmi obtížné** (sub-meshe, okna, animace, height/water mapy) | **Nejvíc `Default` draw calls (`204`)** + CPU režie v `BuildingAI.RenderProps` & `RenderMeshes` | Instancing: nepraktický<br>`BuildingProps` cache + `FarBuilding`: **`+2,0 až +6,0 FPS`** *(ověřit v Krok 2.0)* | `ULOD`, `Masterplan`, `Real Glass`, požáry, upgrade, district/park politiky | **Vysoká priorita pro CPU optimalizaci** (bez vlastních shaderů) |
| **NetManager** | **`161`** / `83` / **`244`** (+`122` ovl) | `1/4/8` (`6,81`/batch) | **NE** (`INS=0`) | **Nepraktické** (bezier deformace `m_left/rightMatrices`) | Unikátní deformovaná geometrie uzlů/segmentů + 122 overlayů | Instancing: **`~0` (nevhodné)**<br>CPU fast-path / culling: nutno změřit | `Network Anarchy`, `Adaptive Roads`, `IMT`, `TMPE` | **Mimo GPU instancing** |
| **RenderManager** (`RenderGroup` + `MegaRenderGroup`) | `0` / `105` / `105` | Už sloučeno (`CombineMeshes`, `92 964` ušetř.) | NE (každý chunk má unikátní mesh) | NE | CPU `LateUpdate` průchod + dirty group rebuildy + `MaterialPropertyBlock` `TerrainManager` state changes | Střední (závisí na Krok 2.0 měření) | `FarMeshes` handover musí zachovat objekty bez LOD (`NoLod`) | **Auditovat v Krok 2.0** (nezasahovat bez změřených ms) |
| **TerrainManager / LightSystem** | `155` / `LightBuf` | Terrain patche (`+255`); Light volumes `CommandBuffer` | NE | N/A | GPU fillrate/overdraw + shadow receiver/caster + noční světla | Fáze 3 (GPU audit) | `Theme Mixer`, `Lumina`, `Render It!` | **Fáze 3** |

---

## 7. Konkrétní návrh Fáze 2 & realistický odhad FPS

Protože `20,17 ms` z `28,00 ms` CPU času v Dense Center leží **mimo `Camera.main`**, doporučujeme **neimplementovat naslepo GPU instancing propů jako první kód**. Místo toho navrhujeme jasně sekvencovaný plán:

### Krok 2.0 — Krátká diagnostika `LateUpdate` (doporučeno první, compile-gated `-RenderDiag`, mimo release DLL)
- Dočasný compile-gated profiler (stejně izolovaný jako `SPIKE_DIAG` — v release DLL nulový kód), který v 1 krátkém běhu v Dense Center vypíše:
  - přesný CPU čas (`Stopwatch`) za snímek uvnitř: `RenderGroup.Render`, `MegaRenderGroup.Render`, `BuildingManager.EndRenderingImpl`, `BuildingAI.RenderProps`, `NetManager.EndRenderingImpl`, `PropManager.EndRenderingImpl`, `TreeManager.EndRenderingImpl`, `VehicleManager.EndRenderingImpl`, `CitizenManager.EndRenderingImpl`, `LightSystem.EndRendering`,
  - skutečný počet unikátních prefabů vs instancí a podíl `mesh.isReadable` u near propů/stromů.
- **Výsledek:** přesně odhalí, zda největší kus těch `20,17 ms` tvoří `BuildingAI.RenderProps`, `TreeManager` grid walk, `NetManager`, nebo mimo-`RenderManager` overhead.

### Varianta A (Doporučená — Pure C# High-ROI, bez instalace Unity 5.6 Editoru)
1. **Prototyp 2A-1 — `BuildingProps` Cache + `FarBuilding` Fast-Path** (opt-in checkbox, výchozí OFF, zero per-frame alloc, auto-fallback + audit shody):
   - Cílí přímo na `RenderManager.LateUpdate` CPU režii pro statické propy a vzdálené budovy.
   - Odhad přínosu v Dense Center: **`+2,0 až +6,0 FPS`** *(přesnější rozsah potvrdí Krok 2.0)*.
2. **Prototyp 2A-2 — Selektivní Shadow-Caster Budget + volitelný Near-Prop Vanilla `MULTI_INSTANCE` Batcher**:
   - Sub-pixel shadow filtr: vypnout `ShadowCastingMode` pouze pro drobné propy (např. `< 1,5–2,0 m`), vzdálené propy (`> 120–150 m`) a vzdálené near stromy (`> 200 m`), při zachování **4 kaskád a plných stínů budov, mostů i blízkých stromů/propů**. Snižuje zároveň `Camera.main` CPU submit i `GpuActive`!
   - Vanilla `MULTI_INSTANCE` Near-Prop Batcher: čisté C# bez vlastních shaderů (`+0 až +0,5 FPS` v overview, `+1 až +3 FPS` v zoom-in scénách).
   - Souhrnný odhad kroku 2A-2: **`+2,0 až +5,0 FPS`**.

### Varianta B (Skutečný HW GPU Instancing přes `Graphics.DrawMeshInstancedIndirect`)
- **Nutný předpoklad:** nainstalovat **Unity `5.6.7f1` Editor** pro kompilaci vlastních clean-room shaderů do AssetBundle (100 % naše kódy, nulové kopírování shader bundlů z `LightAndShadeCS1`).
- **Pořadí podle ROI:**
  1. **Prototyp 2B-1 (Props):** `CS1Turbo/PropInstanced` (`PrePassBase`, `PrePassFinal`, `ShadowCaster`, `StructuredBuffer<PropData>` + `SV_InstanceID`). Realistický zisk v Dense Center overview: **`+0,5 až +1,5 FPS`** (slouží hlavně jako ověření čisté shader pipeline, bez rizika pro stromy).
  2. **Prototyp 2B-2 (Trees — hlavní instancing cíl):** `CS1Turbo/TreeInstanced` + `TreeBillboardInstanced` (+ případný DX11 compute culling s fallbackem na CPU). Redukuje `239 → ~15–25` draw calls a odstraňuje CPU `m_treeGrid` průchod. Realistický zisk v Dense Center: **`+2,0 až +5,0 FPS`**.
- **Povinné ochrany pro jakýkoli prototyp (Varianta A i B):**
  - samostatný experimentální checkbox, **výchozí OFF**,
  - `0 B/frame` alokací v render smyčce,
  - automatický fallback na vanilla rendering při jakékoli chybě, nepodporovaném shaderu nebo nekompatibilním modu,
  - žádné duplicitní vykreslování, plná shoda osvětlení/stínů/barev/LOD, zachování Safe Mode a Full Rollback,
  - 1:1 PNG screenshot parita za dne i v noci + PresentMon validace + kontrola kompatibility s `FPSBooster`, `Harmony`, `CSM` a `Lossless Scaling`.

### Realistický souhrnný odhad vs cíl `45–55+ FPS`

| Scénář | Odhad nativního FPS (Dense Center) | Poznámka |
|---|---:|---|
| Baseline `v1.2.3` | **`35,09 FPS`** (`28,50 ms`, GPU `19,59 ms`) | Ověřeno PresentMon |
| Samotný GPU Instancing Propů (`2B-1`) | `~35,6–36,6 FPS` | **Nestačí** (v overview jen 11 near + 188 LOD batchů) |
| CPU `LateUpdate` optimalizace + Shadow-Caster Budget (`A`) | `~39–45 FPS` | Překonává předchozí strop `+1,4 FPS`, bez Unity 5.6 Editoru |
| Kombinace `A` + `TreeInstancer` (`B-2`) | **`~42–50 FPS`** | Blíží se současnému GPU stropu `51,0 FPS` |
| Cíl `50–55+ FPS` | Vyžaduje **Fázi 3 (`GpuActive < 18,0 ms`)** | Nutné snížit `19,59 ms → ~16,5–17,8 ms` bez degradace `MaximumQuality` (shadow casters, audit `LightSystem` volumes / overdraw / `RenderGroup` handoffu) |

---

## 8. Offline ověření (bez nasazení a bez spuštění hry)

Všechny níže uvedené příkazy pracují přísně offline (žádné nasazení DLL, žádné spuštění `Cities.exe`, žádný push):

```powershell
$repo = 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$repo\scripts\build.ps1" -NoDeploy -Isolated
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$repo\tests\V123Checks.ps1"
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$repo\tests\Safety.ps1" -Dll "$repo\build\clean-123\off\CS1Turbo.dll"
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "$repo\tests\V13Phase1Checks.ps1"
```
