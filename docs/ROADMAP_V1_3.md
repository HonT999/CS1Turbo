# CS1 Turbo — Roadmapa `v1.3` (GPU Instancing & Rendering Pipeline)

> **Cíl:** Výrazně zlepšit nativní FPS, frame pacing a 1% lows v **hustě zastavěných centrech měst** bez výrazné ztráty vizuální kvality, bez duplikování `FPSBooster` a bez regresí oproti stabilnímu checkpointu `v1.2.3`.

---

## 1. Ověřená baseline (`v1.2.3-clean` RC)

Hardware: **Ryzen 5 3600 | RX 6500 XT (4 GB VRAM, PCIe 3.0 ×4) | 32 GB RAM | 1080p 144 Hz | `MaximumQuality` + `CrispNordic`, LS OFF**.
Zdroj: `benchmarks\backup\ZoneDiag\c3596e2eb44a` (`zone_comparison.csv`, `drawcalls_comparison.csv`).

### Srovnání zón (mimo centrum vs husté centrum)

| Metrika | Outskirts | Dense Center | Delta / poměr |
|---|---:|---:|---|
| **FPS** | 68.06 | **35.09** | **-32.97 FPS (-48.4%)** |
| **FrameTime** | 14.69 ms | **28.50 ms** | +13.81 ms (+94.0%) |
| **CpuEst** | 14.18 ms | **28.00 ms** | +13.82 ms (+97.5%) |
| **GpuActive (avg / P99)** | 9.93 / 14.70 ms | **19.59 / 27.62 ms** | +9.66 ms (+97.3%) |
| **PresentAPI wait** | 0.51 ms | 0.49 ms | -0.02 ms |
| **Cam / Render Submit** | 2.969 ms | **7.829 ms** | +4.860 ms (+163.7%) |
| **SimStep** | 4.228 ms | 4.809 ms | +0.581 ms (+13.7%) |
| **Shadows** | 4c / 968.3 m | 4c / 848.5 m | — |
| **VRAM (ded / shared)** | 3,915 / 383 MB | **3,906 / 383 MB** | PCIe spill zůstává |
| **1% / 0.1% Low** | 36.36 / 17.20 | **21.19 / 10.07** | — |
| **P99 / Over 33 ms** | 21.28 ms / 1 | **37.04 ms / 59** | — |
| **Interní `m_drawCallData` Total** | 36,341 | **109,755** | +73,414 (+202.0%) |

### Rozpad podle manažerů (`drawcalls_comparison.csv`)

| Manager | Out Def | Out Lod | Out Bat | Out Tot | Ctr Def | Ctr Lod | Ctr Bat | Ctr Tot | Delta Tot |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **RenderManager** | 0 | 93 | 31,517 | 31,610 | 0 | 105 | 92,964 | **93,069** | +61,459 |
| **TerrainManager** | 38 | 60 | 2,484 | 2,582 | 64 | 91 | 8,553 | **8,708** | +6,126 |
| **TreeManager** | 0 | 90 | 1,298 | 1,388 | 87 | 152 | 2,205 | **2,444** | +1,056 |
| **PropManager** | 0 | 12 | 37 | 49 | 11 | 188 | 1,361 | **1,560** | +1,511 |
| **BuildingManager** | 5 | 109 | 203 | 317 | **204** | 170 | 713 | **1,087** | +770 |
| **VehicleManager** | 0 | 21 | 78 | 99 | 7 | 90 | 919 | **1,016** | +917 |
| **CitizenManager** | 0 | 0 | 0 | 0 | 0 | 102 | 911 | **1,013** | +1,013 |
| **NetManager** | 16 | 34 | 187 | 291 | **161** | 83 | 482 | **848** | +557 |

> **Poznámka k číslům:** `Batched` hodnoty (např. `92,964` v `RenderManager`) jsou **interní čítače hry** (`m_drawCallData`), nikoliv nutně stejný počet skutečných DX11 `DrawIndexed` volání. Fáze 1 musí oddělit reálné submit volání od agregovaných čítačů (např. počítáním instancí v `RenderGroup` vs skutečných `Graphics.DrawMesh`).

### Proč drobné parametrové zásahy narazily na strop
V sérii `v1.2.3/v1.2.4` A/B testů přinesly jednoduché úpravy jen malý zisk:
- **`FastFrustumCull`:** `34.25 FPS` (`29.20 ms`) — bez měřitelného přínosu (ponecháno OFF).
- **`4 → 2` Shadow Cascades (pauza, nulový drift):** `+1.04 FPS` (`-0.78 ms`, `GpuActive 18.89 → 18.14 ms`) — pod prahem přínosu.
- **`BuildingLodMultiplier 1.00 → 0.65`:** `Building Default -70 %` (`204 → 62`), ale jen **`+1.44 FPS`** (`-1.17 ms`), `1% Low 0.00`, `P99 +0.52 ms` a viditelné zploštění středně vzdálených budov.

**Závěr:** V hustém centru roste souběžně CPU submit (`2.97 → 7.83 ms`) i GPU Active (`9.93 → 19.59 ms`). Další smysluplný posun vyžaduje snížit skutečnou **režii draw submission a GPU vertex/state overhead** přes instancing a čistší renderovací pipeline.

---

## 2. Architektura a fáze `v1.3`

```mermaid
flowchart TD
    B["Baseline v1.2.3 (Center: 35.09 FPS / Cam 7.83 ms / GPU 19.59 ms)"] --> P1["Fáze 1: Read-only audit shaderů, materiálů a RenderManageru"]
    P1 --> G1{"Gate 1: Které shadery podporují Unity 5.6 instancing?"}
    G1 -- "Ne / vyžadují přepis" --> S1["Zdokumentovat blokátory / náhradní řešení"]
    G1 -- "Ano" --> P2["Fáze 2: Opt-in GPU Instancing prototyp (Matrix4x4[1023] + MPB)"]
    P2 --> G2{"Gate 2: Reálný zisk nad šum + 1:1 PNG parita?"}
    G2 -- "Ne" --> R1["Vyřadit konkrétní manažer, zapsat nález"]
    G2 -- "Ano" --> P3["Fáze 3: Stíny, state-change batching a VRAM/PCIe 3.0 x4 efektivita"]
    P3 --> G3{"Gate 3: PresentMon + Zero GC regrese + Mod compat"}
    G3 -- "PASS" --> REL["v1.3-rc opt-in release candidate"]
    G3 -- "BLOCKED" --> R2["Ponechat vypnuté ve výchozím nastavení"]
```

### Fáze 1 — Read-only audit proveditelnosti (žádné hot draw hooky)
1. **Hardwarový a engine základ (Unity 5.6 DX11):**
   - Ověřit `SystemInfo.supportsInstancing` a skutečná omezení `Graphics.DrawMeshInstanced` v Unity `5.6.x` (max **`1023`** instancí na jedno volání, podpora `MaterialPropertyBlock` a per-instance properties, stíny a culling).
2. **Audit vanilla shaderů a materiálů (CS1 asset pipeline):**
   - Zjistit, které CS1 shadery obsahují instancing varianty (`#pragma multi_compile_instancing` / `Material.enableInstancing`) pro:
     - `PropManager` (`Custom/Props/*`),
     - `TreeManager` (`Custom/Trees/*`),
     - `VehicleManager` (`Custom/Vehicles/*`),
     - `CitizenManager` (`Custom/Citizens/*`),
     - `BuildingManager` (`Custom/Buildings/*`),
     - `NetManager` (`Custom/Net/*`).
   - Rozlišit, kde je potřeba pouze zapnout `enableInstancing = true` a kde shader instancing vůbec nemá (nutná bezpečná alternativa nebo vlastní shader variant / vyřazení manažeru).
3. **Audit `RenderManager` (`92,964` batched counters):**
   - Zmapovat, co přesně `RenderManager.UpdateGroups` a `LateUpdate` odesílají na DX11 a proč `Cam/Rnd Submit` skáče z `2.969 ms` na `7.829 ms`.
   - Rozlišit interní `m_drawCallData.m_batchedCalls` od reálných `Graphics.DrawMesh` / `DrawMeshInstanced` volání.
4. **Výstup Fáze 1:** Matice proveditelnosti (shader → instancing OK / blokátor / odhad počtu skutečných draw calls v centru / riziko kompatibility).

### Fáze 2 — Cílený opt-in prototyp GPU instancingu
**Pořadí podle poměru přínos / složitost / riziko:**
1. **`PropManager` & `TreeManager`** — vysoký podíl opakovaných identických meshů + materiálů (`1,560` + `2,444` v centru), nízká variabilita shader parametrů.
2. **`VehicleManager` & `CitizenManager`** — `1,016` + `1,013` v centru; pozor na per-instance barvy a `MaterialPropertyBlock` (světla, směrovky, barevné variace).
3. **`BuildingManager` & `NetManager`** — až jako poslední krok, pokud Fáze 1 a první dva kroky prokážou reálný přínos (vysoké `Default` počty `204` a `161`, ale komplexní animace, okna, sub-meshe a `Prop`/decal vrstvy).

**Inženýrská pravidla pro prototyp:**
- **Zero per-frame alokace:** předalokované `Matrix4x4[1023]`, `Vector4[1023]` a sdílený pool `MaterialPropertyBlock` bez `new` v render smyčce.
- **Přísně opt-in (`EnableGpuInstancing* = false` ve výchozím nastavení)** až do projití všech gate kontrol.
- **Bezpečný fallback:** pokud shader/materiál nebo typ objektu nepodporuje instancing (např. modované assety, transparentní průchody, vlastní shadery), plynule propadne zpět na vanilla vykreslování bez zmizelých objektů.
- **Respekt k `CameraInfo` a layer maskám:** žádné vynechání vrstvy nebo rozbití `ULOD` / `Render It!` / `Theme Mixer`.

### Fáze 3 — Renderovací pipeline, stínové průchody a 4 GB VRAM / PCIe 3.0 ×4
- **Redukce VRAM / PCIe spillu (`3,906 MB ded` + `383 MB shared`) bez `masterTextureLimit = 1` rozmazání:**
  - Prověřit, zda lze snížit redundantní render targety, nepoužívané LOD textury mimo view frustum nebo zbytečné staging kopie (stávající `shared VRAM 383 MB` brzdí PCIe 3.0 ×4 na RX 6500 XT).
- **Efektivita stínových průchodů:**
  - Místo plošného snížení na 2 kaskády (+1.04 FPS) prověřit **overhead samotného shadow-caster submitu** u malých propů/stromů/občanů v nejvzdálenějších kaskádách (kde na obrazovce zabírají <1–2 px, bez viditelné ztráty stínů budov a blízkých objektů).
- **Redukce redundantních `RenderManager` state switches:**
  - Změřit náklad sortování podle materiálu/shaderu před odesláním (CPU cache locality vs cena sortu v Managed C# 3.0).

### Fáze 4 — Ověřovací brány (Release Gates pro `v1.3`)
Každá optimalizace musí samostatně projít všemi branami, jinak zůstane mimo výchozí nastavení:
1. **Výkon (PresentMon, stejná kamera v Outskirts + Dense Center, LS OFF, 30 s warmup + 60–120 s capture):**
   - Měřitelné snížení `Cam/Rnd Submit` a/nebo `GpuActive`, a zisk FPS / 1% lows jasně nad šumem i předchozím stropem `+1.4 FPS`.
   - Žádná regrese v `Outskirts` (`68.06 FPS`).
2. **Vizuální parita:**
   - Bezeztrátové 1:1 PNG porovnání (den/noc, přiblížení + celek centra): žádné chybějící objekty, blikání, špatné barvy vozidel, zlomené stíny ani nechtěné zploštění LOD.
3. **GC a stabilita:**
   - Nulová regrese managed heap alokací oproti `v1.2.3` (`0 B/frame` přidaných v hot path).
   - Žádné nové pády nebo chyby při load/unload města.
4. **Kompatibilita s mody:**
   - Ověřit s `Harmony 2.2.2-0`, `FPS Booster`, `LSM Revisited`, `ULOD`, `Theme Mixer 2/2.5`, `Lumina`, `Render It!`, `WatchItRevisited` a `Lossless Scaling` (LSFG 3.1).

---

## 3. Mimo rozsah `v1.3` (Non-Goals)
- **Žádné plošné snižování kvality obrazu** jako náhrada za engine optimalizaci (`masterTextureLimit = 1`, násilné snížení stínů/LOD/rozlišení zůstávají jen volitelné presety).
- **Žádné duplikování `FPSBooster` patchů** ani přepis vanilla UI smyček (`BehaviourUpdater` / `UIView.Render` — samostatná kapitola pro GC mody).
- **Žádné spekulativní zásahy do `EndRenderingImpl`** bez změřené instrukční/IL příčiny a přínosu.
- **Žádné nové diagnostické režimy v release binarce** (profilovací nástroje vždy striktně za compile flagem mimo standardní build).
