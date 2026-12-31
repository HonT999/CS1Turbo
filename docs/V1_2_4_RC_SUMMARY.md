# CS1 Turbo — `v1.2.4-hotfix` Release Candidate Summary

**Status:** Live smoke test PASS — připraveno/vydáno jako `v1.2.4` (`2026-12-29 22:26–22:31`, `Errors / Watchdog: 0`, `FPSBooster=True`, `Rollback entries: 3`, snapshot `MaximumQuality`: `37.25 FPS`, `Shd=4c/1142.9m`, `Bottleneck=Balanced`, savy `AutoSave.crp` i `CS1Turbo_Bench_Copy.crp` neporušené, zpětný rollback na `v1.2.3` proběhl čistě).

- **Branch:** `v1.2.4-hotfix` (vychází z tagu `v1.2.3` / `57ebacb`)
- **Version:** `1.2.4.0`
- **RC Binary:** `build\clean-124\off\CS1Turbo.dll` (`143360 bytes` / `140 KB`)
- **RC SHA256:** `EB2D16DE89B08C3083FC7EC2229B30FA015EEB1F3C435152D0F80FD373EE961C`
- **Live DLL status:** nedotčena tímto hotfixem (aktuálně `v1.2.3` `693C373D74723C83581291A95BA53D5A40D2F63A5FE409F2122468DD1C698EEE`, build nebyl nasazen)

---

## 1. Specifikace 5 presetů (`v1.2.4`)

| Volba | `Vanilla` | `MaximumQuality` | `Balanced` *(default)* | `MaximumPerformance` | `Custom` |
|---|---|---|---|---|---|
| `Enabled` | `false` | `true` | `true` | `true` | zachováno |
| `EnableCpuNameThrottle` / interval | `false` | `true` / `0.20 s` | `true` / `0.25 s` | `true` / `0.50 s` | zachováno |
| `EnableChirpThrottle` / `SceneTransitionGc` | `false` / `false` | `true` / `true` | `true` / `true` | `true` / `true` | zachováno |
| `EnablePcieUploadTuning` (`MB/ms/queued`) | `false` | `true` (`32/2/2`) | `true` (`16/2/2`) | `true` (`16/2/3`) | zachováno |
| `EnableSmartShadows` (`Base/Max/Casc`) | `false` | `false` (`Casc=4`) | `true` (`650/1200/2`) | `true` (`400/750/2`) | zachováno |
| `CapShadowResolutionHigh` | `false` | `false` | `true` | `true` | zachováno |
| `EnablePixelLightTuning` / `PixelLightCount` | `false` | `false` | `true` / `2` | `true` / `1` | zachováno |
| `DisableRealtimeReflectionProbes` / `SoftVeg` | `false` / `false` | `false` / `false` | `true` / `true` | `true` / `true` | zachováno |
| `EnablePostFxTrim` (`Tilt/Grain/SoftP`) | `false` | `false` | `true` (`T/T/T`) | `true` (`T/T/T`) | zachováno |
| `EnableLayerCulling` (`Prop/Cit/Veh/Tree`) | `false` | `false` | `true` (`1000/260/1000/2200`) | `true` (`550/180/750/1500`) | zachováno |
| `EnableFarClipTrim` / `FarClipDistance` | `false` | `false` | `true` / `7500 m` | `true` / `5500 m` | zachováno |
| `EnableLodTuning` (`B/T/P/V` + `PropMax`) | `false` | `false` (`1.0` všude) | `true` (`0.90/0.85/0.85/0.85`, `PropMax 1.0`) | `true` (`0.75/0.68/0.65/0.70`, `PropMax 0.85`) | zachováno |
| `UnityLodBias` | beze změny | `2.0` (neaktivní) | `1.5` | `1.15` | zachováno |
| `EnableVramSaver` *(opt-in)* | `false` | `false` | `false` | `false` | zachováno |
| `EnableDynamicResolution` *(opt-in)* | `false` | `false` | `false` | `false` | zachováno |
| `EnableHighProcessPriority` *(opt-in)* | `false` | `false` | `false` | `false` | zachováno |
| `EnableAdaptiveQuality` *(opt-in)* | `false` | `false` | `false` | `false` | zachováno |
| `VisualPreset` | reset na `Vanilla` | zachováno | zachováno | zachováno | zachováno |

---

## 2. Výsledky offline ověření

| Testovací skript | Výsledek | Rozsah |
|---|---|---|
| `scripts\build.ps1 -Isolated` | **PASS** (0 errors, 0 warnings) | C# 3.0 (`csc.exe` v3.5, `/warn:3`), `143360 B`, `1.2.4.0` |
| `tests\Safety.ps1 -Dll build\clean-124\off\CS1Turbo.dll` | **PASS** | 20 XML round-tripů, 9 telemetrických případů, 7 RenderTexture ownership testů |
| `tests\V124Checks.ps1` | **PASS** | 0 direct IL allocs v 6 hot metodách, 45 percentil parit, GUI izolace, Win32 WorkingSet (`_selfProc=null`), exclusion diagnostiky, Phase A default `false`, 20 identit v `ModCompatRegistry` vč. `ACME`, `PlacementMod` negativní test a `CS1Turbo` self-exclusion, 10 manuálních `Compat*` override polí, všech 5 presetů vč. 89-polové parity `Balanced`, legacy XML migrace + `Clamp` + reject `Profile=99`, 11 hysterezních kroků, externí lock v `AdaptiveQualityEngine`, Golden Rollback Rule (`RenderIt`, `ULOD`, `ACME`, `VisualEnhancer`) |

---

## 3. Krátký jednorázový živý test (`scripts\LiveTest124RC.ps1`)

Skript `scripts\LiveTest124RC.ps1` automaticky zazálohuje `v1.2.3` DLL + konfigurace, ověří hashe savů a připraví nejrychlejší test na jediné spuštění hry (~3 min):

```powershell
# 1. Read-only preflight + inventář nainstalovaných modů
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\LiveTest124RC.ps1

# 2. Bezpečný deploy RC + záloha v1.2.3 a hashů savů
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\LiveTest124RC.ps1 -Deploy

# (Spustit hru s -noWorkshop, projet 5 presetů + manuální Compat přepínače + Export JSON + Rollback, ukončit)

# 3. Vyhodnocení nového úseku CS1Turbo.log, configu, snapshotu a hashů savů
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\LiveTest124RC.ps1 -VerifyLog

# 4. Okamžitý rollback zpět na stabilní v1.2.3 + původní konfiguraci
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\LiveTest124RC.ps1 -Rollback -RestoreConfig
```

---

## 4. Integrace do `v1.3-rendering`

Kompletní bezkolizní plán (Kategorie A/B/C a povinná ověřovací brána `V124Checks` + `V13*.ps1`) je v **[V1_3_INTEGRATION_PLAN.md](V1_3_INTEGRATION_PLAN.md)**.
