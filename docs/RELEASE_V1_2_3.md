# CS1 Turbo — `v1.2.3` Release Package (Ready for Approval)

> **Status:** Připraveno ke schválení. **Zatím nemergováno do `main`, nepushnuto na GitHub a nenahráno na Steam Workshop.**
> Lokálně zůstává nasazena identická binárka `v1.2.3-clean` RC pro běžné hraní.

- **Verze:** `1.2.3.0` (`AssemblyVersion` / `AssemblyFileVersion`)
- **Zdrojová větev / tag:** `v1.2-clean` / `v1.2.3-clean` (cíl vydání: `main` / tag `v1.2.3`)
- **SHA256 `CS1Turbo.dll` (`v1.2.3.0`):** `693C373D74723C83581291A95BA53D5A40D2F63A5FE409F2122468DD1C698EEE` (`124 KB`)
- **Stabilní baseline (`v1.1.1`):** `main` (`be5f02b`, SHA256 `69CA22D2555082FB27212F9BBA430765F3B83B083A2C49FDFBEFE1DC7D9CACD5`)
- **Steam Workshop Item ID:** `3864345967` (AppID `255710`)
- **Povinná závislost:** Harmony `2.2.2-0` (Workshop ID `2040656402`)

---

## 1. GitHub Release Notes (`v1.2.3`)

```markdown
## CS1 Turbo v1.2.3

Stable performance, safety, and overhead-reduction release building on `v1.1.1`.
All verified GC and overhead fixes from the `v1.2.0–v1.2.2` cycle are integrated into the standard build with zero diagnostic overhead.

### Highlights
- **+8.20 FPS avg (+13.7%)**, **+4.80 1% Low**, **+4.83 0.1% Low**, and **-2.22 ms P99** vs `v1.1.1` (native, Lossless Scaling OFF, `MaximumQuality` + `CrispNordic`, fixed 60 s PresentMon capture).
- **24,903× faster process memory query:** replaced `Process.Refresh() + WorkingSet64` (`5.84 ms` / call) with Win32 `GetProcessMemoryInfo` (`0.0002 ms` / call, `0 B` heap alloc).
- **Zero-alloc live percentiles & per-frame dispatch:** reused `_sortScratch` buffer in `Profiler.ComputeInto` and removed closure/delegate allocations in shadow/lighting dispatch.
- **Isolated `OnGUI` & gated telemetry:** moved `OnGUI()` onto `CS1TurboGuiBehaviour` (disabled while F9 overlay and F10 panel are closed) and skipped extended polling when hidden outside active benchmarks.
- **Stronger runtime safety:** transactional `RenderTexture` ownership in `DynamicResolution`, isolated subsystem cleanup/Harmony unpatch on shutdown, and strict 5-column `hw_telemetry.txt` mtime/range validation.

### Verified Benchmark Progression
Hardware: Ryzen 5 3600 | RX 6500 XT (4 GB VRAM, PCIe 3.0 ×4) | 32 GB RAM | 1080p 144 Hz | `MaximumQuality` + `CrispNordic`, LS OFF, 60 s native capture.

| Version | Avg FPS | 1% Low | 0.1% Low | P99 | P99.9 | >100 ms |
|---|---:|---:|---:|---:|---:|---:|
| `v1.1.1` (baseline) | 59.86 | 39.08 | 17.14 | 20.98 ms | 22.37 ms | 1 |
| `v1.2.0-clean` | 68.03 | 39.67 | 14.94 | 18.56 ms | 21.98 ms | 2 |
| `v1.2.1-clean` | 68.89 | 45.59 | 22.66 | 18.30 ms | 20.40 ms | 1 |
| **`v1.2.3` (`v1.2.2` build)** | **68.06** | **43.88** | **21.97** | **18.76 ms** | **21.66 ms** | **1** |

*(With Lossless Scaling LSFG 3.1 active, native `Cities.exe` cadence measured `67.86 FPS` on `v1.2.1`.)*

### Safety & Defaults
- Experimental Phase A toggles (`UiGcReduction`, `FastFrustumCull`, `TreeAtlasThrottle`) remain **OFF by default** after controlled A/B tests showed no meaningful net gain.
- Diagnostic modes (`SPIKE_DIAG`, `ALLOC_DIAG`) are **excluded** from the release binary.
- `EndRenderingImpl`, `BehaviourUpdater`, and vanilla UI pipelines remain untouched.
- `DenseCenterShadowCascades` and `DenseCenterLodAssist` were evaluated via A/B tests and **not implemented** (gains `+1.04` / `+1.44 FPS` did not justify complexity or visual trade-offs).

### Requirements
- **Harmony 2.2.2-0** (`2040656402`)
- **Cities: Skylines** (1.17+ / Unity 5.6 DX11)
- Always keep only **one** copy of `CS1Turbo.dll` enabled (do not load both local `Addons\Mods\CS1Turbo` and Workshop `3864345967` simultaneously).

### Known Issues
- **Pre-existing CS1 teardown crash (`0xC0000005` / `-1073741819` / `-805306369`):** reproduced identically on stable `v1.1.1`. `CS1Turbo_Session.state` is cleaned up properly; not a `v1.2.3` regression.
- **Periodic ~40–42 s Full GC spikes (~130–150 ms):** driven by ~8.5–10 MB/s managed heap churn from vanilla UI and active UI mods (e.g., `WatchItRevisited`).
- **Dense city center ceiling (~35 FPS native on `MaximumQuality`):** joint CPU render-submit + GPU active load in Unity 5.6 DX11. Addressed in the planned `v1.3` GPU instancing roadmap.
```

---

## 2. Steam Workshop Changelog (`v1.2.3`)

### Jednořádkový `changenote` pro `cs1turbo_update.vdf`
*(Doporučeno pro SteamCMD, kde víceřádkový řetězec Steam někdy spojí na jeden řádek.)*

```text
v1.2.3 - +8.2 FPS & better 1%/0.1% lows vs v1.1.1: Win32 memory query (no stutter), isolated OnGUI, zero-alloc live percentiles & shadow/lighting dispatch, safer RenderTexture/shutdown cleanup, gated telemetry. Experimental Phase A flags remain OFF by default.
```

### Formátovaný BBCode text (pro ruční vložení na stránce Workshopu „Poznámky ke změnám“)

```bbcode
[b]v1.2.3 — Performance, Low-Overhead & Safety Release[/b]
[list]
[*][b]Measured gains vs v1.1.1[/b] (60 s native, MaximumQuality, LS OFF): [b]68.06 vs 59.86 FPS (+8.20)[/b], 1% Low [b]43.88 (+4.80)[/b], 0.1% Low [b]21.97 (+4.83)[/b], P99 [b]18.76 ms (-2.22 ms)[/b].
[*][b]Low-overhead telemetry & UI:[/b] Win32 [i]GetProcessMemoryInfo[/i] replaces slow [i]Process.Refresh()[/i] (24,903x faster, 0 B alloc), [i]OnGUI[/i] isolated onto a separate component disabled while F9/F10 are closed, and extended polling is gated outside active benchmarks.
[*][b]Reduced GC pressure:[/b] zero-alloc live percentiles ([i]_sortScratch[/i] reuse) and allocation-free shadow/lighting dispatch integrated into the standard build.
[*][b]Hardened safety:[/b] transactional [i]RenderTexture[/i] ownership in Dynamic Resolution, isolated subsystem cleanup and Harmony unpatch on shutdown, strict 5-column telemetry validation.
[*][b]Clean defaults:[/b] diagnostic code excluded; experimental [i]UiGcReduction[/i], [i]FastFrustumCull[/i], and [i]TreeAtlasThrottle[/i] remain OFF by default; no changes to visual quality or save data.
[/list]
[i]Known issues:[/i] pre-existing CS1 exit crash (0xC0000005, also reproduced on v1.1.1), ~40–42 s Full GC spikes caused by vanilla/third-party UI churn (e.g. WatchIt), and dense city center CPU+GPU ceiling (~35 FPS native on MaximumQuality). Always keep only one copy of CS1 Turbo enabled.
```

---

## 3. Kompatibilita a známé problémy

### Kompatibilita s mody a nástroji
| Mod / nástroj | Stav | Poznámka |
|---|---|---|
| **Harmony `2.2.2-0` (`2040656402`)** | Povinná závislost | Správný unpatch i po částečné instalaci patchů. |
| **FPS Booster** | Kompatibilní | CS1 Turbo nedubluje patche `BehaviourUpdater` / UI smyček; ověřena kompatibilita s `FastFrustumCull` i standardním buildem. |
| **Loading Screen Mod Revisited** | Kompatibilní | Bez konfliktu; sdílení textur/assetů zůstává plně aktivní. |
| **Ultimate Level of Detail (ULOD)** | Kompatibilní | Respektuje uzamčená nastavení; `DenseCenterLodAssist` nebyl přidán. |
| **Theme Mixer 2 / 2.5** | Kompatibilní | Při vypnutém `Visual Realism` nezasahuje do témat a osvětlení. |
| **Lumina / Render It! / Cloud & Fog Toggler** | Kompatibilní | Bez konfliktů; `WriteFloat` ponechán beze změny kvůli kompatibilitě osvětlení. |
| **Dynamic Resolution** | Kompatibilní | Vlastní `RenderTexture` v CS1 Turbo odmítá přepisovat cizí camera target. |
| **MOREFPS / MCSB** | Kompatibilní | Viz `THIRD_PARTY_NOTICES.md` (MIT licence zachována). |
| **CSM (Multiplayer)** | Client-side | Ostatní hráči nemusí mít CS1 Turbo nainstalované. |
| **WatchItRevisited** | Kompatibilní | Doporučené snížení zátěže: `RefreshInterval` `10` → `30` s v `WatchItConfig.xml` (aplikováno lokálně, záloha zachována). |
| **Lossless Scaling (LSFG 3.1)** | Kompatibilní | Volitelné Frame Generation. Native `Cities.exe` cadence naměřena na `67.86 FPS` (`GC121_LS`). |

### Známé problémy
1. **Pád při ukončování CS1 (`exit=-1073741819` / `0xC0000005`, `exit=-805306369`):**
   - Stejný pád reprodukován i na stabilní **`v1.1.1`** (`ExitCheck111`, `benchmarks\backup\Quick120\4087e31af4fb472891d1a07e353ba082`).
   - `CS1Turbo_Session.state` je korektně odstraněn (`False`). Nejde o regresi `v1.2.x`.
2. **Periodické Full GC záseky (~40–42 s, ~130–150 ms):**
   - Všechny >100 ms snímky v `V122` a `V122_PhaseA` kolidovaly s Full GC (`Gen0/1/2 = 1/1/1`, heap `~1371 → ~995 MB`).
   - Kauzální A/B test (`AllocProfile v2`) ukázal ~10,3 MB/s churn v pauze, z toho **~1,83 MB/s (-17,8 %)** z panelů `WatchItRevisited` (hlavně `WarningPanel.RefreshWarnings`).
3. **Nižší nativní FPS v hustém centru (~35 FPS na `MaximumQuality`):**
   - Souběžný nárůst CPU render-submit (`2,969 → 7,829 ms`) a GPU Active (`9,93 → 19,59 ms`, P99 `27,62 ms`) v Unity 5.6 DX11 na Ryzen 5 3600 + RX 6500 XT. Plán řešení je v [ROADMAP_V1_3.md](ROADMAP_V1_3.md).
4. **Duplicitní kopie modu (lokální vs Workshop `3864345967`):**
   - Během lokálního testování ponech `-noWorkshop` ve Steam Launch Options nebo odhlaš vlastní Workshop položku, aby se nikdy nenačetly dvě verze `CS1Turbo.dll` najednou.

---

## 4. Přesný postup vydání (až po výslovném schválení)

### A. Kontrola před vydáním
- Ověř, že neběží `Cities.exe` ani neexistuje `benchmarks\backup\Quick120\pending.txt`.
- Ověř, že nasazená i připravená release DLL má `FileVersion = 1.2.3.0` a SHA256 `693C373D74723C83581291A95BA53D5A40D2F63A5FE409F2122468DD1C698EEE`.
- Ověř, že **necommitnuté soukromé/pracovní soubory** (`GEMINI_NEON_HANDOFF.md`, `benchmarks/runs/`) nejsou v `git add`.

### B. Merge, Tag a Push na GitHub
```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'

# 1. Přepnutí na main a fast-forward / no-ff merge z v1.2-clean
git checkout main
git merge --no-ff v1.2-clean -m "Release v1.2.3"

# 2. Tag v1.2.3 (tag v1.2.3-clean zůstává zachován)
git tag -a v1.2.3 -m "CS1 Turbo v1.2.3"

# 3. Push větve main a tagů
git -c http.postBuffer=52428800 push origin main
git push origin v1.2.3
```
Poté vytvoř na GitHubu (`https://github.com/HonT999/CS1Turbo/releases/new`) release pro tag `v1.2.3`, vlož text z **sekce 1** a přilož 5 release souborů ze staging složky (nebo zip balíček).

### C. Staging (přesně 5 release souborů) a SteamCMD upload
Podle [RELEASE_WORKFLOW.md](../workshop/RELEASE_WORKFLOW.md):

```powershell
$repo = 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
$stage = 'C:\Users\orand\AppData\Local\SteamCMD\cs1turbo_staging'
$rcDll = Join-Path $repo 'build\clean-123\off\CS1Turbo.dll'

# Ověření hashe release DLL
if ((Get-FileHash -LiteralPath $rcDll -Algorithm SHA256).Hash -ne '693C373D74723C83581291A95BA53D5A40D2F63A5FE409F2122468DD1C698EEE') {
    throw 'Unexpected RC DLL hash!'
}

# Čistá staging složka s přesně 5 release soubory
Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $stage | Out-Null
Copy-Item -LiteralPath $rcDll -Destination (Join-Path $stage 'CS1Turbo.dll')
Copy-Item -LiteralPath 'C:\Users\orand\AppData\Local\Colossal Order\Cities_Skylines\Addons\Mods\CS1Turbo\CitiesHarmony.API.dll' -Destination (Join-Path $stage 'CitiesHarmony.API.dll')
Copy-Item -LiteralPath (Join-Path $repo 'workshop\PreviewImage.png') -Destination (Join-Path $stage 'PreviewImage.png')
Copy-Item -LiteralPath (Join-Path $repo 'LICENSE') -Destination (Join-Path $stage 'LICENSE')
Copy-Item -LiteralPath (Join-Path $repo 'THIRD_PARTY_NOTICES.md') -Destination (Join-Path $stage 'THIRD_PARTY_NOTICES.md')
Get-ChildItem -LiteralPath $stage | Select-Object Name, Length
```

Uprav `C:\Users\orand\AppData\Local\SteamCMD\cs1turbo_update.vdf`:
```vdf
"workshopitem"
{
	"appid"		"255710"
	"publishedfileid"		"3864345967"
	"contentfolder"		"C:\\Users\\orand\\AppData\\Local\\SteamCMD\\cs1turbo_staging"
	"changenote"		"v1.2.3 - +8.2 FPS & better 1%/0.1% lows vs v1.1.1: Win32 memory query (no stutter), isolated OnGUI, zero-alloc live percentiles & shadow/lighting dispatch, safer RenderTexture/shutdown cleanup, gated telemetry. Experimental Phase A flags remain OFF by default."
}
```

Nahrání na Steam Workshop:
```powershell
& "C:\Users\orand\AppData\Local\SteamCMD\steamcmd.exe" +login plexisklo155955 +workshop_build_item "C:\Users\orand\AppData\Local\SteamCMD\cs1turbo_update.vdf" +quit
```
Počkej na `Committing update...Success.` a případně vlož BBCode changelog ze **sekce 2** přímo do Poznámek ke změnám na Steamu.

---

## 5. Okamžitý rollback

### A. Lokální PC — návrat na stabilní `v1.1.1`
```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\Deploy123RC.ps1 -Rollback
```
*(Chceš-li obnovit i původní `CS1Turbo_Config.xml`, přidej `-RestoreConfig`.)*

### B. `WatchItConfig.xml` — návrat `RefreshInterval` z `30` na `10` s
```powershell
$bak  = 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo\benchmarks\backup\rc123_rollback_v111\WatchItConfig.xml'
$live = 'C:\Program Files (x86)\Steam\steamapps\common\Cities_Skylines\WatchItConfig.xml'
if ((Get-FileHash -LiteralPath $bak -Algorithm SHA256).Hash -ne '7D39753056BD66B2DFE7969D709DE3258D7ECEA41278AE62A3FA77B5A6B6629F') {
    throw 'Backup WatchItConfig.xml hash mismatch!'
}
Copy-Item -LiteralPath $bak -Destination $live -Force
(Get-FileHash -LiteralPath $live -Algorithm SHA256).Hash
```

### C. GitHub a Steam Workshop (pokud by byl problém objeven až po publikaci)
1. **GitHub:** na stránce Releases označ `v1.2.3` jako pre-release/archived (případně `git revert -m 1 <merge_commit_sha>` na `main`, push). Neprováděj force-push nad publikovanou historií.
2. **Steam Workshop (`3864345967`):** vlož do `cs1turbo_staging\CS1Turbo.dll` ověřenou zálohu `v1.1.1` (`benchmarks\backup\rc123_rollback_v111\CS1Turbo.dll`, SHA256 `69CA22D2555082FB27212F9BBA430765F3B83B083A2C49FDFBEFE1DC7D9CACD5`), nastav `changenote` na rollback na `v1.1.1` a znovu spusť příkaz SteamCMD z sekce 4C.
