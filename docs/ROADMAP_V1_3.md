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

---

## 4. Aktuální stav vývoje `v1.3-rendering` (k 31. 12. 2026, tag `v1.3.0-rc1`)

> **Stabilní vydání nedotčena:** `v1.2.3 == 57ebacb...`, `main == v1.2.4 == 019d409...` (`v1.2.4-hotfix` worktree čistý na `7a602ba`). Živá `v1.2.3 RC` DLL (`693C373D...`) i savy (`66E63563...`) jsou nedotčeny. Všechny experimentální přepínače `v1.3` jsou **výchozí `false`**.
> **Release Gate `v1.3.0-rc1` PASS** (podrobnosti a draft GitHub/Workshop poznámek viz [RELEASE_V1_3_0.md](RELEASE_V1_3_0.md)): Security Gate `PASS` (`0 CRITICAL / 0 HIGH`, `SEC-01..03` opraveny), Legal/Compliance Gate `PASS` (`LEG-01` + `LEG-03` v `THIRD_PARTY_NOTICES.md`), Build/Hygiene/11/11 testů `PASS`, `build/clean-130/off/CS1Turbo.dll` (`307,200 B`, `C6891571...`).
> **Finální validace `v1.3` dokončena (`7f66a6c559e2`, `v1.3-verified`, podrobnosti viz [V13_FINAL_VALIDATION.md](V13_FINAL_VALIDATION.md)):** jednotný zero-compromise `MaximumQuality + CrispNordic` (`V124_BASE` vs `V13_FULL = TI+BPC+NLC+NNO+VLI+BLI, SSC=0`, single-launch, `GcGen0 = 1→1`, `GcGen2 = 1→1`):
> - **Dense Center:** **`31.22 → 35.25 FPS (+4.03 / +12.9%)`**, **`GpuActive 22.32 → 19.49 ms (−12.7%)`**, **`MainCpuExec 17.52 → 11.24 ms (−35.8%)`**, **`RenderThread 11.694 → 3.313 ms (−71.7%)`**, **`RealSubmissions 1,788 → 1,268 (−29.1%)`**, `Low1 +15.1%`, `Low01 +75.2%`, `Over33 277 → 86 (−69.0%)`.
> - **Outskirts:** **`64.24 → 66.40 FPS (+2.16 / +3.4%)`**, **`GpuActive 10.76 → 10.37 ms (−3.6%)`**, **`RealSubmissions 594 → 459 (−22.7%)`** *(tail `P99/P99.9` z vanilla `RenderGroup.Render(Cam)` rebuild špiček `25.2–35.0 ms`, viz `v1.4.3`)*.

### 4.1 Dokončené etapy a naměřené výsledky

Hardware: Ryzen 5 3600 | RX 6500 XT 4 GB (PCIe 3.0 ×4) | 32 GB RAM | 1080p / 144 Hz | `MaximumQuality + CrispNordic` | **nativní FPS (LS OFF)**.

| Etapa / Commit / Tag | Stav | Měření (`Dense Center`, pokud není uvedeno jinak) | Klíčový závěr |
| --- | :---: | --- | --- |
| **Fáze 1** (`54261ad`, `v1.3-phase1-checkpoint`) | **DONE** | Read-only audit shaderů, `RenderManager`, matice proveditelnosti (`docs/PHASE1_RENDERING_RESEARCH.md`). | Vanilla CS1 shadery nemají `INSTANCING_ON` (`0` výskytů v `resources`), vlastní clean-room Unity `5.6.7f1` shadery nutné. |
| **Krok 2.0** (`af545de` / `6b5efe6`, `v1.3-step20-checkpoint`) | **DONE** | Compile-gated `-RenderDiag` (`0bfa379c1b75`): `NetManager 3.51 ms`, `BuildingAI.RenderProps 3.42 ms`, `VehicleManager 2.10 ms`. | Diagnostický kód zcela vyloučen z Release DLL. |
| **Krok 2.1 — `BuildingPropsCache`** (`01be3ae`, `v1.3-step21-verified`) | **PASS** (opt-in OFF) | `a6d072ce95d3` (45 s): `29.96 → 30.80 FPS (+2.8%)`, `BuildingAI.RenderProps 3.26 → 2.47 ms (−24.2%)`, `MainCpuExec 16.82 → 15.79 ms (−6.1%)`, `P99 49.97 → 47.98 ms`, `Over33 −13.3%`. | 12-float affine matrix fingerprint, `0` hot alokací. |
| **Unity `5.6.7f1` DX11 Lab** (`67d3324`, `v1.3-unity-lab-verified`) | **DONE** | `2,048` instancí (`DeferredLighting`): `Classic 7.608 ms` → `Batch16 1.115 ms` → `DMI 0.683 ms (11.15×)` → `Indirect 0.358 ms (21.26×, 0.0020 ms submit)`, `mean_abs_diff = 0.000`. | `Indirect` obchází Unity 5.6 limit `UNITY_MAX_INSTANCE_COUNT = 500`. |
| **Krok 2.2 — `TreeInstancer`** (`54c94b4`, `v1.3-step22-ab-verified`) | **PASS** (opt-in OFF) | `a6380bb1f175` (45 s, Near+LOD+`AllSources`): `31.86 → 34.55 FPS (+8.4%)`, `GpuActive 21.11 → 19.35 ms (−8.3%)`, `P99 45.59 → 40.88 ms (−10.3%)`, `Over33 344 → 198 (−42.4%)`, `TreeRealSubmissions 270 → 15 (−94.4%, 6 near + 9 lod, 0 fallbacků)`, `VisualDiff day=2.76 / night=1.03`. | Embedded clean-room bundle `assets/bundles/cs1turbo-trees-win.bundle` (`22,780 B`, 15/15 HDR/SDR lab testů). |
| **Kombinovaná validace (`TI + BPC`)** (`a3b613d`, `v1.3-combined-ab-verified`) | **PASS** | `2935e8f70cc5` (single-launch 6 fází): **DC** `30.62 → 34.15 (TI) → 35.31 FPS (+15.3%)`, `GpuActive 21.59 → 19.14 ms (−11.3%)`, `P99 48.79 → 41.16 ms (−15.6%)`, `Over33 300 → 104 (−65.3%)`, `HwVramDed −14.0 MB`; **Outskirts** `59.04 → 63.82 (+8.1%) → 63.14 FPS (+6.9%, 1× 142 ms Boehm GC)`, `GpuActive 11.53 → 10.65 ms`, `HwVramDed −36.7 MB`. | `TI` a `BPC` se čistě sčítají bez konfliktů i bez ztráty kvality. |
| **Krok 3.1 — `SelectiveShadowCaster`** (`f0c01cb`) | **HOLD** (exp. OFF) | `9baf2b5f2a77` (45 s, `TI+BPC` vs `TI+BPC+SSC`, frozen tick `5493040` `VisualDiff day=1.5989 / night=0.5210`): `34.55 → 35.06 FPS (+1.5%, bez GC 34.64 → 35.30)`, `GpuActive 19.55 → 18.88 ms (−0.67 ms / −3.4%)`, `P99 44.30 → 41.87 ms`, `SscTotalSkipped = 344,497`, VRAM `3911.1 → 3913.8 MB`. | Nedosáhl cíle `GpuActive < 18.0 ms` → ponechat jen experimentálně vypnuté, neintegrovat do standardního buildu. |
| **Krok 3.2a — Net/VRAM/PCIe/OS-Thread/LOD Audit** (`a70f3d3`) | **DONE** | `90dc889e2283` (30 s, `TI+BPC`, `SSC=OFF`): `33.56 FPS`, `GpuActive 19.99 ms`, `GpuSpan 29.79 ms`, **`GpuBubble 9.80 ms`**; `CitiesDed 2,300.7 MB`, `CitiesLocal 1,467.5 MB`, `CitiesEvicted 833.2 MB`, `CitiesShared = CitiesNonLocal = 53.3 MB`, `CitiesGpuCopy = 0.0%` / `AdapterGpuCopy = 0.0%`. | ~640 MB adapter `SharedUsage` patří jiným procesům; `tid 18244 (15.47 ms/f, 78% kernel) = mono.dll+0x15892C` (sim/sync, nikoli RenderThread), skutečný Unity RenderThread `Cities.exe+0x6E1E40 = 4.20 ms/f`, AMD driver `amdxx64.dll+0xDA7D30 = 1.82 ms/f`. **LOD census:** `Vehicles 81/81` combined (`0` four-color, **`77/81 = 95%`** na `Vehicle/Default=57` + `Vehicle/Train=20`, `5,618` overflowů/30 s); `Buildings 685/745` combined (`621/685 = 90.7%` na `Building/Default`, `455` overflowů/30 s). |
| **Krok 3.2b — `NetLaneCache` + `NetNameOverlayCull`** (`9256ef8` & `0e61aa4`) | **PASS** (opt-in OFF) | `c68b2f4fc33b` (single-launch 3 ramena, symetrická `1` GC Gen0 pauza, frozen tick `5493040` `VisualDiff day=1.5401 / night=0.5178`): `33.10 → 33.68 (+0.58) → 34.14 FPS (+1.04 / +3.1%, bez GC 33.26 → 34.27)`, `FrameTime 30.21 → 29.29 ms (−0.92 ms)`, `Over33 177 → 139 (−21.5%)`, `GpuActive 20.13 → 19.48 ms (−0.65 ms)`, `GpuBubble 9.93 → 9.55 ms`, `MainCpuExec 13.11 → 11.49 ms (−12.4%)`, `NetMgrEnd 3.636 → 3.019 ms (−17.0%)`, `NetLaneMs 1.053 → 0.556 ms (−47.2%)`, `NetNameMs 0.353 → 0.185 ms (−47.6%)`, `NetRealSubmissions 404 → 299 (−26.0%)`, `RealSubmissions 1,436 → 1,316 (−8.4%)`, `CitiesShared 59.0 MB` flat, `CitiesCopyMax = 0.0%`. | Kumulativní přínos `TI + BPC + NLC + NNO` ≈ **`+18–19 %` nativních FPS** nad `v1.2.3`. |
| **Krok 3.3 — `VehicleLodInstancer`** (`801036b`, `6c96e9f`, `c05573a`, `v1.3-step33-ab-verified`) | **PASS** (opt-in OFF) | `003c9ac8bcb5` (single-launch 30 s 1× proti `TI+BPC+NLC+NNO, SSC=0`, `VisualDiff day=1.7357 / night=0.6056` po polish shaderu): **`34.78 → 36.13 FPS (+1.35 / +3.9%, bez GC 34.78 → 36.26)`**, `FrameTime 28.75 → 27.68 ms (−1.07 ms)`, `P99 47.87 → 41.81 ms (−12.7%)`, `P99.9 59.72 → 53.45 ms (−10.5%)`, `Over33 126 → 87 (−31.0%)`, **`GpuActive 19.40 → 18.73 ms (−0.67 ms / −3.5%)`**, `MainCpuExec 11.39 → 10.35 ms (−9.1%)`, `OsNonMainCpu 28.23 → 24.24 ms (−14.1%)`, **RenderThread `4.861 → 2.702 ms (−44.4%)`**, `VehRealSubmissions 107 → 66 (−38.3%)`, `930` instancí / `34` batchů / `46` eliminovaných overflowů / `0` fallbacků, `CitiesEvicted −20.7 MB`, `CitiesShared 66.3 MB` flat, `CopyMax 0.0%`. | Clean-room bundle `cs1turbo-vehicles-win.bundle` (`10,818 B`). `Low01`/`TopSpike` ovlivněn `1` Boehm GC pauzou (frame `1010`). Bez započtení jednorázového `TreeManager` atlas snapshotu (`15 → 150`) klesly celkové `RealSubmissions 1,333 → 1,285 (−48)`. |
| **Krok 3.4 — `BuildingLodInstancer` (3.4e)** (`fb319de`, tag `v1.3-step34-ab-verified`) | **PASS** (opt-in OFF) | Finální čistý A/B `132c8638555f` (30 s 1× proti `TI+BPC+NLC+NNO+VLI, SSC=0`, bundle `11,763 B` / `B4B91F97...`, symetrické `GcGen0 = 1→1`, **`VisualDiff day=2.2093 / night=1.2909`**): **`37.76 → 38.98 FPS (+1.22 / +3.2%, bez GC 37.93 → 39.14)`**, `FT 26.48 → 25.66 ms (−3.1%)`, `P50 25.82 → 25.00 ms`, `P99 34.80 → 35.54 ms`, `P99.9 42.63 → 39.20 ms (−8.0%)`, `Low1 21.21 → 21.51`, `Low01 9.93 → 10.42`, **`GpuActive 17.99 → 17.61 ms (−0.38 ms / −2.1%)`**, `GpuBubble 8.38 → 7.93 ms`, `Camera.main 6.8147 → 6.2442 ms (−8.4%)`, `BldRealSubmissions 397 → 305 (−23.2%)`, `RealSubmissions 1,281 → 1,193 (−6.9%)`, **`35` batchů (`25.03` inst/batch) / `876` inst / `shared_buf=1024` / `below_thresh=73` / `96` overflowů / `0` chyb**, `CitiesCopyMax=0%`. `DAY 1.009× / 1.002×`, `NIGHT 1.007× / 0.995×`, `BRIGHT >=160 cov=1.076`. | Overflow-only gate + 1 sdílený `StructuredBuffer` + lean `PREPASSBASE` + `SHADOWS_DEPTH` + `tex2Dgrad` obrátily regresi `−2.8%` na čistý zisk **`+3.2%` FPS** a **`GpuActive < 18.0 ms`**. |

> **Poznámka k `0e61aa4` (`NetLaneCache` hardening):** Oprava falešných mismatchů a růstu poolu (`WatchedLaneMask` / `WatchedStartMask` / `WatchedEndMask` + `MaskedFlagsEqual(...)` + in-place `PoolCapacity` reuse) byla **úspěšně živě ověřena** jak ve Smoke testu `67f715b2ec94` (`cached_lanes=3,228`, `cached_entries=3,625`, `evictions_delta=0`, hit rate `99.1–99.3%`), tak v 30 s A/B benchmarku `003c9ac8bcb5` (`cached_lanes=2,960`, `cached_entries=3,273` konstantní v obou větvích, `evictions_delta=0`, hit rate `98.5%`; `23,392` / `22,826` změn semaforových flagů přepsáno na místě).

### 4.2 Úspěšné vs. pozastavené/zamítnuté experimenty a známá rizika

- **PASS (opt-in OFF):** `BuildingPropsCache`, `TreeInstancer` (Near+LOD+`AllSources`), `NetLaneCache`, `NetNameOverlayCull`, `VehicleLodInstancer`.
- **HOLD / nezahrnovat do standardního buildu:** `SelectiveShadowCaster` (`−0.67 ms` GPU Active, nedosahuje `< 18.0 ms`) a `BuildingLodInstancer` (`89c0ad631846`: `−22.9%` submissions a `−13.4%` RenderThread, ale **`+0.52 ms` GPU Active / `−2.8%` FPS** kvůli `10.4` inst/batch přes `100` prefabů). Dřívější zamítnuté `v1.2.x` experimenty (`FastFrustumCull`, `4 → 2` kaskády, `BuildingLodMultiplier 0.65`) nevracet bez nových důkazů.
- **Známá rizika a limity:**
  - **Mono 2.0 Boehm GC STW pauzy (`140–227 ms`)** způsobují většinu `Low1 / Low01 / P99.9` propadů (potvrzeno 1:1 přes `gc_collections` + `top_frame_spikes`).
  - **Unity 5.6 native DX11 teardown (`0xC0000005`):** objevuje se až po čistém vypnutí modu (`InstancingLab.exe` i občas při ukončení `Cities.exe` vedle `MoveIt` unload NRE).
  - **In-place mutace propů mody:** `BuildingPropsCache` nemusí zachytit tichou změnu polí uvnitř existující instance `BuildingInfo.Prop` bez výměny pole nebo invalidace.
  - **`FlowerAvenueCurve` drobné ztmavení (`~0.76×`):** jemný efekt `backPush` stínění těsně řazených LOD billboardů v aleji (nechat být, hlídat v dalším vizuálním porovnání).
  - **Skripty (PS 5.1):** používat `Parse-Num` proti české desetinné čárce z `Import-Csv` a nikdy nepočítat `@($genericList).Count`; `scripts/build.ps1` bez `-NoDeploy -Isolated` může nasadit DLL.

### 4.3 Aktualizovaný další postup

1. **Krok 3.3 — `VehicleLodInstancer`:** **DONE & VERIFIED (`v1.3-step33-ab-verified`, `003c9ac8bcb5`)**. `GpuActive` stažen z `19.40 → 18.73 ms` (`−0.67 ms`), RenderThread `−44.4%`, `VehRealSubmissions −38.3%`, `46` eliminovaných overflowů.
2. **Krok 3.4 — `BuildingLodInstancer` (Step 3.4e Option B refactor):** **DONE & VERIFIED (`v1.3-step34-ab-verified`, `132c8638555f`)**. **`37.76 → 38.98 FPS (+3.2%)`**, **`GpuActive 17.99 → 17.61 ms`**, `35` batchů (`25.03` inst/batch), `DAY 1.009× / 1.002×`, `NIGHT 1.007× / 0.995×`, `BRIGHT >=160 cov=1.076`.
   - Následující krok: integrace `v1.2.4-hotfix` (`main` `019d409` / `7a602ba`, `docs/V1_3_INTEGRATION_PLAN.md`) a sjednocená referenční baseline `v1.2.4` vs `v1.3` (`scripts/BenchV13Final130.ps1`).
3. **Krok 3.5 — Sloučení `v1.2.4-hotfix` & Sjednocená finální validace `v1.2.4` vs `v1.3`:** **DONE & VERIFIED (`v1.3-verified`, `7f66a6c559e2`)**.
   - **Sloučení `v1.2.4-hotfix`:** **DONE** (`cdee7aa`, tag `v1.3-124-integrated`, `build/clean-130/off/CS1Turbo.dll` `1.3.0.0`, `307,200 B`).
   - **Finální benchmark:** **`7f66a6c559e2` (`VALID`)** — Dense Center **`31.22 → 35.25 FPS (+12.9%)`, `GpuActive −12.7%`, `RealSubmissions −29.1%`**, Outskirts **`64.24 → 66.40 FPS (+3.4%)`, `GpuActive −3.6%`, `RealSubmissions −22.7%`**, day/night `VisualDiff` vizuálně čistý (`DC day=3.45 / night=1.89`, `OUT day=5.60 / night=1.55` z 1,432 LOD tree billboardů). Detailní záznam: [V13_FINAL_VALIDATION.md](V13_FINAL_VALIDATION.md).

---

## 5. Navazující dlouhodobá roadmapa (`v1.4` – `v1.7+`)

Rozsáhlé nové funkce z externího auditu (`CS1Turbo-ExternalResearch\CS1_TURBO_EXTERNAL_OPTIMIZATION_AUDIT.md`) **záměrně nejsou zařazeny do `v1.3`**. Kompletní plán verzí **`v1.4` (`Doppi`, `UpdateMesh` cache, `GpuBubble`, Boehm GC, sdílený pool), `v1.5` (`CommandBuffer` DR, `FSR 1.0`/`CAS`, `FSR 3.1`, `PropInstancer`, VRAM), `v1.6` (`OccCore` + `OmbraSuolo`, pixel-size culling, large-city scaling) a `v1.7+` (simulace & multithreading)** je udržován v:

- [../ROADMAP.md](../ROADMAP.md) — hlavní dlouhodobá roadmapa projektu.
- [LONG_TERM_BACKLOG.md](LONG_TERM_BACKLOG.md) — prioritizovaný backlog `B-00`–`B-16`, sekvence bran po `v1.3` a seznam zamítnutých technik.
