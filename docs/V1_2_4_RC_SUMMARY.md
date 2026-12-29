# CS1 Turbo — `v1.2.4-hotfix` Release Candidate Summary

**Status:** Offline-verified Release Candidate (izolovaný build, **není** nasazen, spuštěn ve hře, mergován, pushnut ani publikován).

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

## 3. Krátký plán živého testu (až po schválení uživatelem)

1. **Test 1 — Jonova kombinace (`Render It!` + `Visibility Control` + `ACME` + `Dynamic Resolution`):**
   - Načti město se zapnutými lighting volbami CS1 Turbo OFF → ověř v `CS1Turbo.log` řádek `Compatibility mods detected:` a `External ownership: lighting, shadows/PostFX, LOD/visibility, props, camera draw/shadow distance, dynamic resolution`.
   - Ověř, že osvětlení z `Render It!` sedí okamžitě bez nutnosti měnit nastavení v `Render It!`.
   - Ověř, že se propy ani povrchy (decals) neztrácí při mírném odzoomování a že `ACME` drží svůj `farClipPlane` i `shadowDistance`.
   - Otevři panel přes `Ctrl+Shift+Y` (`F10` je přenecháno `Dynamic Resolution`) a ověř zobrazené `[detected]` badge a `OwnershipSummary`.
2. **Test 2 — `MaximumQuality` vs `Vanilla` bez konfliktních grafických modů:**
   - Přepni `Balanced` → `MaximumQuality` → `Vanilla` → `Balanced` a ověř, že `MaximumQuality` zachovává stíny, `VeryHigh` shadow resolution, reflections, soft vegetation a post-FX.
3. **Test 3 — `MaximumPerformance` + opt-in přepínače:**
   - Ověř, že přepnutí na `MaximumPerformance` **nezapne** `VRAM Saver`, `Dynamic Resolution` ani `High Process Priority`, a že propy zůstávají viditelné až do `550 m` / `0.85×`.
4. **Test 4 — `Custom` + persistence:**
   - Změň `TargetFps`, `PropCullDistance`, `LockShadowDistance` a `CompatAcme`, ulož a znovu načti hru → ověř zachování hodnot v `CS1Turbo_Config.xml` (`ConfigVersion = 4`).
5. **Test 5 — `Render It! Plus` a `ULOD Updated` (pokud jsou k dispozici):**
   - Ověř žádné blikání z `OtherModsGuard`, žádné připojení CS1 Turbo `DynamicResolution`, a korektní detekci `TrueLodToggler`.

---

## 4. Pokyny pro bezpečnou integraci do `v1.3-rendering`

1. **Nový soubor:** přenes `src/Optimizations/ModCompatRegistry.cs` bez úprav (čisté statické API bez vazeb na `v1.3` render pipeline).
2. **`src/Config.cs`:** přenes `ConfigVersion`, `MigrateIfNeeded()`, atomické `Save()`, nové `Compat*` a `Iter2`/`PropMaxDistanceMultiplier` volby, sjednocené presety a kompletní `Clamp()` (případná nová `v1.3` pole pouze doplň a zarovnej do `Balanced` + `Vanilla`).
3. **`src/Optimizations/GpuOptimizer.cs`:** přenes `CameraControllerRef.GetCityCamera()`, per-property `_captured*`/`_applied*` flagy, call-site guardy v `RestoreVanilla(TurboConfig cfg)`, `ModCompatRegistry` doménové guardy (včetně `ACME` a decal `0f` LOD guardu) a `RefreshRenderGroups()`.
4. **`src/Optimizations/VisualEnhancer.cs`, `src/AdaptiveQualityEngine.cs`, `src/Mod.cs`, `src/UI/TurboPanel.cs`:** přenes ownership guardy a nové UI sekce (zvláště `GetCityCamera()` před `DynamicResolution` a `DetectCompatMods()` před capture).
5. **Testy:** přidej `tests/V124Checks.ps1` (uprav cílovou cestu/verzi DLL pro `v1.3`) jako povinnou regresní bránu před dalším vydáním `v1.3`.
