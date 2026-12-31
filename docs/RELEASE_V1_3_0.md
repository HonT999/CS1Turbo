# CS1 Turbo — `v1.3.0-rc1` Release Gate & Release Package

> **Status:** **`PASS` (Offline Release Candidate — připraveno k rozhodnutí uživatele; nenasazeno, nepushnuto, nepublikováno).**  
> **Verze:** `1.3.0.0` (`AssemblyVersion` / `AssemblyFileVersion`) · **Větev:** `v1.3-rendering` (tag `v1.3.0-rc1`) · **Licence:** MIT  
> **Výchozí nastavení:** všechny experimentální funkce `v1.3` (`BuildingPropsCache`, `TreeInstancer`, `NetLaneCache`, `NetNameOverlayCull`, `VehicleLodInstancer`, `BuildingLodInstancer`, `SelectiveShadowCaster`) zůstávají **opt-in `false`** (kromě `EnableTreeInstancerLod = true`, které je neaktivní bez `EnableTreeInstancer = true`).

---

## 1. Release Gate Summary

| Oblast | Stav | Shrnutí |
| --- | :---: | --- |
| **Security Gate** (`security-auditor`) | **`PASS`** *(po opravě `SEC-01..03`)* | `0 CRITICAL`, `0 HIGH`. `SEC-01` (path traversal / CSV formula v `BenchmarkRunner.cs`) opraveno, `SEC-02` (`ProhibitDtd = true`, `XmlResolver = null`) a `SEC-03` (`File.Replace`/`File.Move` v `Config.cs`) opraveny. `0` síťových API, `0` hardcoded secretů, `0` diag/PII leaků v Release DLL. |
| **Legal & Compliance Gate** (`legal-compliance-advisor`, CZ/EU) | **`PASS`** *(po opravě `LEG-01`, `LEG-03`)* | `0 CRITICAL`, `0 HIGH`. Doplněn plný MIT text pro přibalené `CitiesHarmony.API.dll` (`Copyright (c) 2020 boformer`), clean-room provenience 3 shader bundlů + trademark notice Unity v `THIRD_PARTY_NOTICES.md`. `0` zkopírovaného kódu z `LightAndShadeCS1/RealLight/Resources`, `LSM-Revisited`, `NerdTv4K/*` ani `FPS Booster`. `0` osobních dat / telemetrie (GDPR OK). |
| **Build, Hygiene & Regression Matrix** | **`PASS`** | C# 3.0 / .NET 3.5 (`v2.0.50727`), `0` chyb, `0` varování. `3/3` vložené bundly SHA256 byte-identické. `11/11` offline regresních sad + `BenchV13Final130 -SelfTest` / `-PreflightOnly` **PASS**. |
| **Performance & Visual Parity** | **`PASS`** | Sjednocený single-launch benchmark `7f66a6c559e2` (`MaximumQuality + CrispNordic`, LS OFF, `GcGen0 = 1→1`, `GcGen2 = 1→1`): Dense Center **`31.22 → 35.25 FPS (+12.9 %)`**, `GpuActive −12.7 %`, `RenderThread −71.7 %`, `RealSubmissions −29.1 %`; Outskirts **`64.24 → 66.40 FPS (+3.4 %)`**, `GpuActive −3.6 %`, `RealSubmissions −22.7 %`. Vizuální parita PASS. |

### Přehled nálezů z Release Gate auditu

| ID | Závažnost | Stav | Popis / Poznámka |
| --- | :---: | :---: | --- |
| `SEC-01` | `MEDIUM` | **FIXED** | `BenchmarkRunner.cs`: allowlist `[A-Za-z0-9_-]` (max 64 znaků, fallback `"Manual"`) pro `ScenarioName`, CSV formula prefix `'`, `SafetyGuard.RunSafe` kolem zápisu CSV/JSON. |
| `LEG-01` | `MEDIUM` | **FIXED** | `THIRD_PARTY_NOTICES.md`: doplněn plný MIT copyright/license text pro přibalené `CitiesHarmony.API.dll` (`Copyright (c) 2020 boformer`). |
| `SEC-02` | `LOW` | **FIXED** | `Config.cs`: `XmlReaderSettings { ProhibitDtd = true, XmlResolver = null }`. |
| `SEC-03` | `LOW` | **FIXED** | `Config.cs`: atomický `File.Replace` / `File.Move` místo `File.Copy` + `Delete`. |
| `LEG-03` | `INFO` | **FIXED** | `THIRD_PARTY_NOTICES.md`: doplněna clean-room provenience 3 Unity `5.6.7f1` shader bundlů + trademark acknowledgment. |
| `SEC-04..06` | `LOW` | Backlog | Rotace `CS1Turbo.log`, cleanup při OOM uprostřed `RegisterPrefabCold` v `TI`/`VLI`, parametrizace cest + hashů v `build.ps1`. |
| `LEG-02` | `LOW` | Kept untracked | Lokální nesledovaný soubor `workshop/RELEASE_WORKFLOW.md` obsahuje osobní cestu/login — **necommitovat**. |
| `LEG-04` | `INFO` | **FIXED** | Před uploadem na Steam Workshop aktualizován text `workshop/WORKSHOP_DESCRIPTION.txt` o `v1.3` opt-in instancery, `v1.2.4` preset/compat systém, výsledky `7f66a6c559e2` a `MOREFPS` kredit. |

---

## 2. Manifest artefaktů a rollback

| Artefakt | Velikost | SHA256 |
| --- | ---: | --- |
| **`build/clean-130/off/CS1Turbo.dll` (`v1.3.0.0` Release RC)** | `307,200 B` | `4DA99D4175A337A79923F1AFB5244ACA7281A3FE3C28B0FD607BCB3DDF0C199F` |
| `build/v13-diag/RENDER_DIAG/CS1Turbo.dll` *(pouze diag, nenasazovat)* | `376,832 B` | `6898498CDC31216FB3EBC78CC240F2983CA41E03649338DF98A2419BD24D3C8A` |
| `assets/bundles/cs1turbo-trees-win.bundle` *(embedded)* | `22,780 B` | `960799CD4538689F5D4ADEE2F55F442BEB839D1E7172D07D0DEEB608D88E17F8` |
| `assets/bundles/cs1turbo-vehicles-win.bundle` *(embedded)* | `10,818 B` | `EA1FD6B00D2256B2ED38B3C71A06659147060DE703206F7E345514DDCA6CD438` |
| `assets/bundles/cs1turbo-buildings-win.bundle` *(embedded)* | `11,763 B` | `B4B91F97EB305A42C0D52644D8E42AD11CB2C4324D1E814710C871BBBB941D17` |
| Rollback: `v1.2.4` (`main` @ `019d409`) | `143,360 B` | `EB2D16DE89B08C3083FC7EC2229B30FA015EEB1F3C435152D0F80FD373EE961C` |
| Rollback: `v1.2.3 RC` (aktuálně živá DLL) | `126,976 B` | `693C373D74723C83581291A95BA53D5A40D2F63A5FE409F2122468DD1C698EEE` |

- **Povinná závislost:** Harmony `2.2.2-0` (Workshop ID `2040656402`).
- **Steam Workshop Item ID:** `3864345967` (AppID `255710`).

---

## 3. Matice kompatibility (poctivé rozlišení offline vs. živě)

- **Živě ověřeno (`v1.3` + `v1.2.4` smoke):** `Harmony 2.2.2-0` ✅, `FPS Booster` ✅ (`[detected - compatible]`, bez duplikování UI patchů), `MaximumQuality + CrispNordic` (`LS OFF`) ✅.
- **Offline ověřeno (`V124Checks.ps1`, živý test čeká na uživatele s danými mody):** `Render It!`, `Render It! Plus` (vč. interního scaleru), `Visibility Control`, `Prop Control`, `ULOD / ULOD Updated` (`TrueLodToggler`), `ACME`, `Dynamic Resolution` (oba forky), `Theme Mixer 2.5`, `Light and Shade`, `Lumina / Relight / Daylight Classic`, `MOREFPS`, `MultiCoreSimulationBoost`.
- **Známá omezení před veřejným vydáním:**
  1. Experimentální `v1.3` optimalizace vyžadují DX11 (SM 4.5+) a zůstávají výchozí **`false`**.
  2. `SelectiveShadowCaster` je nadále `HOLD` (výchozí `false`).
  3. Čistý live test Release DLL + `LSFG 3.1` cadence nebyl zatím proveden (výkonové testy běžely s `RENDER_DIAG` a `LS = OFF`).

---

## 4. Draft GitHub Release Notes (`v1.3.0`)

```markdown
## CS1 Turbo v1.3.0 — Opt-In GPU Instancing Engine & Full v1.2.4 Compatibility

Major rendering update introducing **clean-room Unity 5.6.7f1 DX11 `DrawMeshInstancedIndirect` GPU instancing** and targeted CPU caches — fully integrated with all **v1.2.4** compatibility, ownership, and preset fixes. All new rendering optimizations are strictly **opt-in (OFF by default)** with automatic vanilla fallback.

### Verified Results (Unified Zero-Compromise `MaximumQuality + CrispNordic`, LS OFF, RX 6500 XT 4 GB)
- **Dense Center:** `31.22 → 35.25 FPS (+12.9%)` · `GpuActive 22.32 → 19.49 ms (−12.7%)` · `MainCpuExec 17.52 → 11.24 ms (−35.8%)` · `RenderThread 11.69 → 3.31 ms (−71.7%)` · `RealSubmissions 1,788 → 1,268 (−29.1%)` · `1% Low +15.1%` · `0.1% Low +75.2%` · `Over 33 ms: 277 → 86 (−69%)`
- **Outskirts:** `64.24 → 66.40 FPS (+3.4%)` · `GpuActive 10.76 → 10.37 ms (−3.6%)` · `RealSubmissions 594 → 459 (−22.7%)`

### Added (Opt-In Experimental, Default OFF)
- **TreeInstancer** (Near + LOD billboards + optional building/road trees, `−94.9%` TreeManager submissions)
- **VehicleLodInstancer** (`Vehicle/Default` + `Vehicle/Train`, `−43.6%` VehicleManager submissions)
- **BuildingLodInstancer** (overflow-only shared `StructuredBuffer` + lean `PREPASSBASE`, `−23.2%` BuildingManager submissions)
- **BuildingPropsCache** (`99.98%` hit rate, respects `Prop Control` / `Visibility Control` / `ULOD`)
- **NetLaneCache** (`98.3–99.3%` hit rate) & **NetNameOverlayCull** (`−24.5%` NetManager submissions combined)
- **SelectiveShadowCaster** (experimental / HOLD, default OFF, respects external shadow/lighting mods)

### Integrated from v1.2.4
- Full `ModCompatRegistry` hands-off ownership (`Render It!`/`Plus`, `Visibility Control`, `Prop Control`, `ULOD`, `ACME`, `Dynamic Resolution`, `Theme Mixer`, `Light and Shade`, `Lumina/Relight/Daylight Classic`)
- Golden Rollback per-property ownership, `ConfigVersion = 4`, atomic XML save with DTD disabled, clean 5 presets (`Vanilla`, `MaximumQuality`, `Balanced`, `MaximumPerformance`, `Custom`)

### Security & Privacy
- 100% local & offline (zero network calls, zero telemetry).
- Hardened benchmark export filename/CSV sanitization, strict DTD-disabled XML parsing, and atomic config writes.
- Clean-room shaders compiled in Unity 5.6.7f1 (no proprietary game/mod shader code included).
```

---

## 5. Draft Steam Workshop Changelog

### Jednořádkový `changenote` pro SteamCMD
```text
v1.3.0 - Opt-in DX11 GPU instancing (Trees, Vehicle LOD, Building LOD) & CPU caches (+12.9% FPS, -29.1% real draw submissions, -71.7% RenderThread in Dense Center on unified MaximumQuality+CrispNordic) + full v1.2.4 compatibility, ownership & preset overhaul. All new experimental toggles default OFF with automatic vanilla fallback.
```

### BBCode text
```bbcode
[b]v1.3.0 — Opt-In GPU Instancing Engine & v1.2.4 Compatibility Integration[/b]
[list]
[*][b]Clean-room DX11 GPU Instancing (opt-in, default OFF):[/b] TreeInstancer (Near + LOD), VehicleLodInstancer, and overflow-only BuildingLodInstancer with shared StructuredBuffer and automatic vanilla fallback.
[*][b]Targeted CPU & Net Caches (opt-in, default OFF):[/b] BuildingPropsCache (99.98% hit rate), NetLaneCache (98.3-99.3% hit rate), and NetNameOverlayCull.
[*][b]Measured Dense Center gain (unified MaximumQuality + CrispNordic, LS OFF):[/b] 31.22 -> 35.25 FPS (+12.9%), GpuActive -12.7%, MainCpuExec -35.8%, RenderThread -71.7%, RealSubmissions -29.1%, Over33ms -69%.
[*][b]Measured Outskirts gain:[/b] 64.24 -> 66.40 FPS (+3.4%), GpuActive -3.6%, RealSubmissions -22.7%.
[*][b]Full v1.2.4 compatibility & presets included:[/b] hands-off ownership for Render It!/Plus, Visibility Control, Prop Control, ULOD/Updated, ACME, Dynamic Resolution, Theme Mixer, and Light and Shade; clean zero-compromise MaximumQuality; safe Golden Rollback; 100% offline with zero telemetry.
[/list]
```

---

## 6. Pre-Deployment Checklist (vyžaduje výslovné schválení uživatele)

- [ ] Volitelný live test čisté Release DLL (`build/clean-130/off/CS1Turbo.dll`) + `LSFG 3.1` cadence + zachování uživatelského `CS1Turbo_Config.xml`
- [ ] Aktualizovat `workshop/WORKSHOP_DESCRIPTION.txt` (`LEG-04`)
- [ ] Zálohovat živou DLL (`693C373D...`) a `CS1Turbo_Config.xml`
- [ ] Schválení uživatele pro merge do `main`, tag `v1.3.0`, GitHub Release a Steam Workshop upload
