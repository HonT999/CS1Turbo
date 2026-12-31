# Plán bez ztráty integrace `v1.2.4-hotfix` do `v1.3-rendering`

Cíl: přenést všechny opravy kompatibility, vlastnictví nastavení, presetů, `ACME` a bezpečného rollbacku z větve `v1.2.4-hotfix` (`c926941`+) do paralelní větve `v1.3-rendering` **bez ztráty jediné nové renderovací optimalizace z `v1.3`**.

Základ porovnání: `git diff v1.2.3..HEAD --stat -- src/ tests/ scripts/` ve worktree `v1.3-rendering` (`+21 330 / -12` řádků).

---

## Kategorie A — Přímé převzetí bez konfliktu (7 souborů)

Většina těchto souborů v `v1.3-rendering` nebyla vůbec změněna nebo je zcela izolovaná:

| Soubor | Změna z `v1.2.4` | Riziko konfliktu v `v1.3` |
|---|---|---|
| `src/Optimizations/ModCompatRegistry.cs` | Nový čistý registr 12+ modů (vč. `ACME`, `Visibility Control`, `Prop Control`, `Render It! Plus`, `ULOD`/`TrueLodToggler`, `Light and Shade`, `FPS Booster`) | **Žádné** (nový soubor) |
| `src/Optimizations/GpuOptimizer.cs` | Per-property ownership, lazy capture, call-site guardy v `RestoreVanilla(cfg)`, `CameraControllerRef.GetCityCamera()`, decal `0f` guard, `RefreshRenderGroups()`, `ACME` guard | **Žádné** (nezměněno v `v1.3`) |
| `src/Optimizations/VisualEnhancer.cs` | `IsExternallyOwned(cfg)` + Golden Rollback Rule, 0 IL allocs | **Žádné** (nezměněno v `v1.3`) |
| `src/AdaptiveQualityEngine.cs` | Respektování všech externích ownership locků (vč. `ACME` a `PropControl`), nemění locked override pole | **Žádné** (nezměněno v `v1.3`) |
| `src/Optimizations/UiGcOptimizer.cs` | Guard proti duplicitní instalaci + `ResetPatchState()` | **Žádné** (nezměněno v `v1.3`) |
| `src/Optimizations/FastFrustumCull.cs` | `_isPatched` guard + `ResetPatchState()` | **Žádné** (nezměněno v `v1.3`) |
| `src/UI/TurboOverlay.cs` | `DynRes: Ext` zobrazení při externím scaleru | **Žádné** (nezměněno v `v1.3`) |

---

## Kategorie B — Cílený 3-way merge (4 soubory)

| Soubor | Zachovat z `v1.3-rendering` | Přenést z `v1.2.4-hotfix` |
|---|---|---|
| `src/Config.cs` | Všech 25 přidaných řádků / `v1.3` přepínačů instancování a diagnostiky | `ConfigVersion`, `MigrateIfNeeded()`, atomické `Save()`, nové `Compat*`/`Iter2`/`PropMaxDistanceMultiplier` volby, 5 čistých presetů, kompletní `Clamp()`. Zarovnat všechna `v1.3` pole do `Balanced` inicializátorů a vypnutí ve `Vanilla`. |
| `src/Mod.cs` | Všech ~130 řádků registrace/teardownu `v1.3` instancerů, cachí a `RenderDiagProfiler` | Pořadí v `OnGameLevelLoaded()` (`DetectCompatMods()` **před** attachnutím `DynamicResolution` na `GetCityCamera()`), hands-off ve `Vanilla`, předávání `Config` do `RestoreVanilla(Config)`, reset patch stavů v `RemoveHarmony()`, `SafeModeLatched` a `FullRollbackToVanilla()` pro `Vanilla` dropdown. |
| `src/UI/TurboPanel.cs` | Všech 21 přidaných řádků pro `v1.3` volby | Tlačítko `Custom`, `*` indikace aktivního presetu, adaptivní titulek `(Ctrl+Shift+Y)`, sekce všech `Compat*` toggle + `OwnershipSummary` + `FPS Booster [detected - compatible]`, opt-in štítky pro VRAM Saver / DynRes / High Priority, kompletní `Save()` na všech ovládacích prvcích. |
| `scripts/build.ps1` | Všechny `v1.3` build varianty, defines a asset/shader kroky | Pouze zachovat čistou izolovanou cestu (`clean-13x`) — nic z `v1.3` neubírat. |

---

## Kategorie C — Chráněné nové `v1.3` moduly (žádná regrese, doporučené napojení)

Tyto soubory **ponechat 100 % zachované** a po merge doplnit pouze tenké ownership guardy (1–3 řádky tam, kde to dává smysl):

1. `src/Optimizations/BuildingPropsCache.cs` — doplnit guard `IsPropVisibilityCompatActive(cfg)` (pokud je aktivní `Visibility Control` / `Prop Control` / `ULOD`, nezasahovat do vzdáleností propů).
2. `src/Optimizations/SelectiveShadowCaster.cs` — doplnit guard `IsShadowLightingCompatActive(cfg)` (hands-off při `Render It!` / `Render It! Plus` / `Light and Shade`).
3. `src/Optimizations/BuildingLodInstancer.cs`, `TreeInstancer.cs`, `VehicleLodInstancer.cs` — ověřit, že čtou aktuální vzdálenosti/culling z externího modu (ne starou před-mod snapshot hodnotu) a nepředstírají vlastní `m_maxRenderDistance`, když je aktivní `IsLodVisibilityCompatActive(cfg)`.
4. `src/Optimizations/NetLaneCache.cs`, `src/Optimizations/NetNameOverlayCull.cs`, `src/Diagnostics/RenderDiagProfiler.cs` — bez konfliktu, pouze otestovat přes `V13*.ps1`.

---

## Doporučené pořadí integrace (po ověření `v1.2.4` RC)

1. Na větvi `v1.3-rendering` vytvořit checkpoint / zálohu a novou pracovní větev `v1.3-merge-124`.
2. Překopírovat / cherry-picknout soubory **Kategorie A** + přidat `tests/V124Checks.ps1` (upravit verzi a cestu na `v1.3` build).
3. Provést ruční 3-way merge **Kategorie B** (`Config.cs` → `Mod.cs` → `TurboPanel.cs` → `build.ps1`).
4. Doplnit tenké ownership guardy v `BuildingPropsCache.cs` a `SelectiveShadowCaster.cs` (**Kategorie C**).
5. **Ověřovací brána před mergem do `v1.3-rendering`:**
   - `scripts\build.ps1 -Isolated` (0 errors, 0 warnings, C# 3.0)
   - `tests\Safety.ps1` (upravený version allowlist)
   - `tests\V124Checks.ps1` (kompatibilita, ownership, Golden Rollback, presety, 0 IL allocs)
   - **Všechny** testy `tests\V13Phase1Checks.ps1` a `tests\V13Step20Checks.ps1` .. `tests\V13Step34Checks.ps1`
   - Krátký srovnávací benchmark `v1.3` (ověření, že žádná nová renderovací optimalizace neztratila výkon).
