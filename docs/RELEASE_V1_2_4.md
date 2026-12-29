# CS1 Turbo — `v1.2.4` Hotfix Release Package (Offline RC Ready for Review)

> **Status:** Offline ověřený Release Candidate. **Zatím nemergováno do `main`, nenasazeno do živé složky hry, nepushnuto na GitHub a nenahráno na Steam Workshop.**
> Žádná živá konfigurace, savy ani vývojová větev `v1.3-rendering` nebyly změněny.

- **Verze:** `1.2.4.0` (`AssemblyVersion` / `AssemblyFileVersion`)
- **Zdrojová větev / základ:** `v1.2.4-hotfix` (z tagu `v1.2.3` / `57ebacb`)
- **Izolovaná RC DLL:** `build\clean-124\off\CS1Turbo.dll` (`143360 B` / `140 KB`)
- **SHA256 `CS1Turbo.dll` (`v1.2.4.0`):** `EB2D16DE89B08C3083FC7EC2229B30FA015EEB1F3C435152D0F80FD373EE961C`
- **Stabilní baseline (`v1.2.3`):** tag `v1.2.3` (`57ebacb`, SHA256 `693C373D74723C83581291A95BA53D5A40D2F63A5FE409F2122468DD1C698EEE`)
- **Steam Workshop Item ID:** `3864345967` (AppID `255710`)
- **Povinná závislost:** Harmony `2.2.2-0` (Workshop ID `2040656402`)

---

## 1. GitHub Release Notes (`v1.2.4`)

```markdown
## CS1 Turbo v1.2.4 — Compatibility, Ownership & Preset Consistency Hotfix

Focused compatibility and stability hotfix addressing Workshop reports involving **Render It!**, **Visibility Control**, **ACME**, **ULOD**, and **Dynamic Resolution**, plus a clean overhaul of all five presets.

### Fixed
- **Render It! / Render It! Plus / Light & Shade / Theme Mixer lighting conflicts:** introduced `ModCompatRegistry` with explicit per-domain ownership. When an external lighting or shadow mod is active, CS1 Turbo now keeps its hands off `QualitySettings` shadows/resolution/pixel lights/reflections/vegetation, `softParticles`, post-FX chain (`TiltShift`/`FilmGrain`), `DayNightProperties`, fog, and bloom — even on rollback.
- **Close-distance prop & surface culling:**
  - Added detection and full hands-off ownership for **Visibility Control** and **Prop Control**.
  - Fixed **ULOD / ULOD Updated** detection (now matches `TrueLodToggler` assembly and `IUserMod.Name`).
  - Decoupled `PropLodMultiplier` (LOD transition) from `PropMaxDistanceMultiplier` (visibility distance) with safe floors (`180 m` props / `150 m` building props) and preserved `0f` `m_lodRenderDistance` used by decals and surface props.
  - Raised `Balanced` `PropCullDistance` to `1000 m` and added `RenderGroup` refresh on prefab LOD changes/restores.
- **ACME (Another Camera Mod Enhanced) compatibility:** added word-bounded detection (`ACME`, `com.github.algernon-A.csl.cam`, `2778750497`) so CS1 Turbo never overwrites ACME's `farClipPlane` or shadow distances.
- **Dynamic Resolution & Render It! Plus scaler safety:** detected Render It! Plus's built-in scaler as an external Dynamic Resolution owner and switched camera targeting to `CameraController.m_camera` (avoiding dummy/presenter `Camera.main` cameras).
- **Per-property ownership & Golden Rollback Rule:** `GpuOptimizer` and `VisualEnhancer` lazily capture before first write and restore **only** properties CS1 Turbo actually changed and still owns. Switching to `Vanilla` or unloading never overwrites external mods.
- **Lifecycle & Harmony hygiene:** compat detection now runs before attaching `DynamicResolution`; `Vanilla` does not capture prefabs or attach `DynamicResolution`; added `ResetPatchState()` and duplicate-patch guards to `UiGcOptimizer` and `FastFrustumCull`; atomic XML save (`.tmp` + replace) and `ConfigVersion = 4` migration + full `Clamp()`.

### Preset Overhaul
- **MaximumQuality:** zero hidden visual compromises (only CPU throttles & async upload tuning; shadows, LOD, post-FX, reflections, vegetation, culling, far clip, VRAM Saver, DynRes, Adaptive, and High Priority are all OFF).
- **Balanced:** deterministic defaults matching `new TurboConfig()` 1:1, gentle LOD transitions (`0.85×`), `PropMaxDistanceMultiplier = 1.0`, `PropCullDistance = 1000 m`; no automatic VRAM Saver, DynRes, or High Process Priority.
- **MaximumPerformance:** aggressive yet predictable (`ShadowBase 400 m`, `PropCull 550 m`, `PropMaxDist 0.85×`, `FarClip 5500 m`); VRAM Saver, DynRes, Adaptive, and High Process Priority remain explicit opt-ins.
- **Custom:** dedicated `Custom` button in F10 / `Ctrl+Shift+Y` panel, full sliders for key distances/multipliers, proper saving on every toggle/slider (`TargetFps`, `Lock*`, overlays, compat overrides).
- **Vanilla:** complete deactivation of all optimizations and safe restoration of Turbo-owned settings only.

### Requirements
- **Harmony 2.2.2-0** (`2040656402`)
- **Cities: Skylines** (1.17+ / Unity 5.6 DX11)
```

---

## 2. Steam Workshop Changelog (`v1.2.4`)

### Jednořádkový `changenote` pro SteamCMD
```text
v1.2.4 - Compatibility & preset hotfix: full hands-off ownership for Render It!/Plus, Visibility Control, Prop Control, ULOD/Updated (TrueLodToggler), ACME, Dynamic Resolution, Theme Mixer & Light and Shade; fixed close-distance prop/surface culling; clean MaximumQuality/Balanced/MaximumPerformance/Custom/Vanilla presets with no hidden VRAM Saver/DynRes/HighPriority; safe per-property rollback & real city camera targeting.
```

### Formátovaný BBCode text (Workshop „Poznámky ke změnám“)
```bbcode
[b]v1.2.4 — Compatibility, Ownership & Preset Consistency Hotfix[/b]
[list]
[*][b]Explicit external-mod ownership:[/b] CS1 Turbo now detects and hands off settings owned by [i]Render It![/i], [i]Render It! Plus[/i] (incl. its resolution scaler), [i]Visibility Control[/i], [i]Prop Control[/i], [i]ULOD / ULOD Updated[/i] (TrueLodToggler), [i]ACME[/i] (camera draw/shadow distance), [i]Dynamic Resolution[/i], [i]Theme Mixer 2.5[/i], [i]Light and Shade[/i], and [i]Lumina / Relight / Daylight Classic[/i]. [i]FPS Booster[/i] remains fully compatible.
[*][b]No more close-distance prop/surface culling:[/b] decoupled prop LOD transition from max render distance, preserved decal [i]0f[/i] LOD distance, raised Balanced prop cull to 1000 m, and refreshed RenderGroups on prefab updates.
[*][b]Safe Golden Rollback & city camera fix:[/b] CS1 Turbo only restores properties it actually changed and still owns (never overwrites external mods when switching to Vanilla or unloading), and targets [i]CameraController.m_camera[/i] instead of dummy/presenter cameras.
[*][b]Clean, honest presets:[/b] [b]MaximumQuality[/b] has zero visual compromises; [b]Balanced[/b] is deterministic; [b]MaximumPerformance[/b] stays visually safe; [b]Custom[/b] exposes full controls with reliable saving; [b]Vanilla[/b] cleanly steps aside. VRAM Saver, Dynamic Resolution, and High Process Priority are never auto-enabled.
[*][b]Offline verified:[/b] zero direct IL allocations preserved in all 6 hot methods, XML v1.2.3 migration + full Clamp(), and automated compatibility/preset regression suite passed.
[/list]
```

---

## 3. Matice kompatibility a vlastnictví

| Externí mod | Detekce (`ModCompatRegistry`) | Převzatá doména (CS1 Turbo hands-off) | Stav ověření | Poznámka |
|---|---|---|---|---|
| **Render It!** (`keallu`) | `RenderIt`, `Render It!` | Lighting, Shadows/PostFX, ShadowDistance | Offline ✅ / Živě ⏳ *(není lokálně nainstalován)* | Respektováno při `Apply`, `UpdatePerFrame` i `RestoreVanilla`; nutno živě ověřit s uživatelem/Workshopem. |
| **Render It! Plus** (`AndreaGhirardi83`) | `RenderItPlus`, `Render It! Plus` | Lighting, Shadows/PostFX, ShadowDistance, Dynamic Resolution | Offline ✅ / Živě ⏳ *(není lokálně nainstalován)* | Zabráněno přetahování s `OtherModsGuard` i konfliktu interního scaleru. |
| **Visibility Control** (`algernon-A`) | `VisibilityControl`, `Visibility Control`, `com.github.algernon-A.csl.visibilitycontrol` | LOD/Visibility, Props, ShadowDistance | Offline ✅ / Živě ⏳ *(není lokálně nainstalován)* | Úplný hands-off na `layerCullDistances`, `lodBias`, prefaby a shadow distance. |
| **Prop Control** (`algernon-A`) | `PropControl`, `Prop Control`, `com.github.algernon-A.csl.propcontrol`, `AdaptivePropVisibilityDistance` | Props (`Props` layer cull, `PropInfo`, `m_maxPropDistance`) | Offline ✅ / Živě ⏳ *(není lokálně nainstalován)* | Nepropové optimalizace zůstávají dostupné. |
| **ULOD / ULOD Updated** | `TrueLodToggler`, `ULOD`, `UltimateLevelOfDetail`, `Ultimate Level Of Detail`, `com.ex409phoenix.ulod`, `boformer.TrueLodToggler` | LOD/Visibility, Props, ShadowDistance | Offline ✅ / Živě ⏳ *(není lokálně nainstalován)* | Opravena detekce pro Workshop instalace (`TrueLodToggler` + `IUserMod.Name`). |
| **ACME** (`algernon-A`) | slovní `ACME`, `ACME.Mod`, `ACME, A Camera Mod`, `com.github.algernon-A.csl.cam`, `2778750497` | FarClip (`farClipPlane`), ShadowDistance | Offline ✅ / Živě ⏳ *(není lokálně nainstalován)* | Žádný false-positive na podřetězce typu `PlacementMod`. |
| **Dynamic Resolution** (oba forky) | `DynamicResolution`, `Dynamic Resolution`, `812713438`, `406629464` | Dynamic Resolution | Offline ✅ / Živě ⏳ *(není lokálně nainstalován)* | Vlastní DynRes nepřipojen, panel dostupný přes `Ctrl+Shift+Y`. |
| **Theme Mixer 2.5** | `ThemeMixer`, `Theme Mixer` | Lighting (`VisualEnhancer`) | Offline ✅ / Živě ⏳ *(není lokálně nainstalován)* | `GpuOptimizer` stíny/LOD neblokuje zbytečně. |
| **Light and Shade** | `LightAndShade`, `Light and Shade`, `RealLight.Mod`, `reallight.light` | Lighting, Shadows/PostFX, ShadowDistance | Offline ✅ / Živě ⏳ *(není lokálně nainstalován)* | Plný hands-off na osvětlení, stíny i post-FX. |
| **Lumina / Relight / Daylight Classic / Softer Shadows / Fog** | názvy sestavení/modů | Lighting, Shadows/PostFX, ShadowDistance | Offline ✅ / Živě ⏳ *(není lokálně nainstalován)* | Respektováno bez zásahu do `VisualEnhancer` i `GpuOptimizer`. |
| **FPS Booster** | `FPS_Booster`, `FPSBooster`, `FPS Booster`, `2105755179` | Žádná (plně kompatibilní) | Offline ✅ / **Nainstalován lokálně (připraven k živému testu)** | Neduplikuje patche `BehaviourUpdater`; UI zobrazí `[detected - compatible]`. |
| **MOREFPS / MultiCoreSimBoost** | `MoreFPS`, `CullingIntelligente` / `MultiCoreSimulationBoost`, `Watki`, `3850568136` | FastFrustum / Phase A | Offline ✅ / Živě ⏳ *(není lokálně nainstalován)* | Stávající ochrana zachována + self-exclusion pro `CS1Turbo`. |

---

## 4. Doporučení pro postup vydání (až po schválení a živém testu)

1. Proveď krátký jednorázový živý test pomocí `scripts\LiveTest124RC.ps1` (viz `docs/V1_2_4_RC_SUMMARY.md`).
2. Teprve po schválení uživatelem nasaď `build\clean-124\off\CS1Turbo.dll` (SHA256 `EB2D16DE89B08C3083FC7EC2229B30FA015EEB1F3C435152D0F80FD373EE961C`), merge do `main`, tag `v1.2.4` a SteamCMD upload.
3. Pro bezpečné zpětné navázání s `v1.3-rendering` postupuj podle **[V1_3_INTEGRATION_PLAN.md](V1_3_INTEGRATION_PLAN.md)**.
