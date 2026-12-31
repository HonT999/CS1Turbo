# CS1 Turbo — `v1.4.0` Release Gate & Release Package

> **Status:** **`PASS` (Offline Release Candidate `1.4.0.0` — připraveno ke schválení uživatele před merge do `main`, pushem, GitHub Releasem, lokálním deployem a Steam Workshop uploadem).**  
> **Verze:** `1.4.0.0` (`AssemblyVersion` / `AssemblyFileVersion`) · **Větev:** `v1.4-pacing` · **Licence:** MIT  
> **Výchozí nastavení:** všechny experimentální optimalizace `v1.3` i `v1.4` (`BuildingPropsCache`, `TreeInstancer`, `NetLaneCache`, `NetNameOverlayCull`, `VehicleLodInstancer`, `BuildingLodInstancer`, `SelectiveShadowCaster`, `BuildingDuplicateLodCull`, `UiGcOptimizer`, `TreeAtlasThrottle`, `RenderGroupRebuildPacer`) zůstávají **opt-in `false`**.

---

## 1. Release Gate Summary

| Oblast | Stav | Shrnutí |
| --- | :---: | --- |
| **Security Gate** (`security-auditor`) | **`PASS`** | `0 CRITICAL`, `0 HIGH`. `0` síťových API, `0` hardcoded secretů/klíčů, `0` `RENDER_DIAG` / PII úniků v Release DLL (`build/clean-130/off/CS1Turbo.dll`). Opraveny `SEC-14-01` (`UiGcOptimizer` `_mainThreadId` guard) a `SEC-14-02` (`ComputeBufferPool` `long` overflow guard). |
| **Legal & Compliance Gate** (`legal-compliance-advisor`, CZ/EU) | **`PASS`** | `0 CRITICAL`, `0 HIGH`. Opraveny `LEG-14-01` (`workshop/WORKSHOP_DESCRIPTION.txt` aktualizován pro `v1.4.0`, `6,408` znaků / `6,432` UTF-8 B < `8,000` B limit), `LEG-14-02` (plný odkaz na MIT text v `THIRD_PARTY_NOTICES.md` + `Harmony` copyright), `LEG-14-03` (bump `1.4.0.0`). `0` zkopírovaného kódu Colossal Order, `RealLight/Resources`, `LSM-Revisited`, `NerdTv4K/*` ani `FPS Booster`. `0` osobních dat / telemetrie (GDPR OK). |
| **Build & 7-Suite Regression Matrix** | **`PASS`** | C# 3.0 / .NET 3.5 (`v2.0.50727`), `0` chyb, `3/3` embedded clean-room bundly, **7/7** offline sad `EXIT=0` (`V14StepB05Checks`, `V14StepB03Checks`, `V14StepB02Checks`, `V14StepB01Checks`, `V14FinalBenchChecks`, `V124Checks`, `Allocations`). |
| **Performance & Visual Parity** | **`PASS`** | Finální single-launch běh `V14FinalAB/1ae0327d36eb` (`MaximumQuality + CrispNordic`, LS OFF, monotónní `MQF 2 → 3`): Outskirts **`63.08 → 65.17 FPS (+3.3 %)`**, `P99.9 −62.9 %`, `1% Low +52.8 %`, `0.1% Low +313.6 %`, `Over33 2 → 0`, `RgCamMax 36.73 → 9.77 ms (−73.4 %)`, `TreeBegin P99 −90.8 %`; Dense Center `P99 −4.1 %`, `P99.9 −12.2 %`, `Over33 −10.9 %`, nejhorší ne-GC spike `55.33 → 44.05 ms (−20.4 %)`, `TreeBegin P99 −97.0 %`. Vizuální parita 1:1. |

### Přehled nálezů z Release Gate auditu (`v1.4.0`)

| ID | Závažnost | Stav | Popis / Poznámka |
| --- | :---: | :---: | --- |
| `LEG-14-01` | `MEDIUM` | **FIXED** | `workshop/WORKSHOP_DESCRIPTION.txt`: aktualizován pro `v1.4.0`, doplněny `TransferManagerCE` & `LightAndShadeCS1` kredity (`6,408` znaků / `6,432` B). |
| `SEC-14-03` | `MEDIUM` | **NOTED** | `ROADMAP.md` (trackovaný od dřívějška) a nesledované lokální soubory (`GEMINI_NEON_HANDOFF.md`, `docs/LONG_TERM_BACKLOG.md`, `workshop/RELEASE_WORKFLOW.md`) nejsou v `v1.4.0` commitech; necommitovat. |
| `SEC-14-04` | `MEDIUM` | **PRE-EXISTING** | Starší dokumentace (`docs/RELEASE_V1_2_3.md` aj.) obsahuje lokální cesty/login mimo diff `v1.3.0..HEAD`; případné vyčištění ponecháno jako samostatný commit. |
| `SEC-14-01` | `LOW` | **FIXED** | `UiGcOptimizer.cs`: přidán `_mainThreadId` guard na `GetTriBuffer` a `SetMeshTriangles`. |
| `LEG-14-02` | `LOW` | **FIXED** | `THIRD_PARTY_NOTICES.md`: přidán `Copyright (c) 2017 Andreas Pardeike` pro `Harmony` a explicitní odkaz na plný MIT text v `LICENSE`. |
| `LEG-14-03` | `LOW` | **FIXED** | `src/AssemblyInfo.cs` + `tests/V124Checks.ps1`: bump verze na `1.4.0.0`. |
| `SEC-14-02` | `INFO` | **FIXED** | `ComputeBufferPool.cs`: `(long)_idleBytes + (long)entry.Bytes <= MaxIdleBytes`. |
| `SEC-14-05` | `LOW` | **BACKLOG** | `RenderDiagProfiler.cs` (`#if RENDER_DIAG`, není v Release DLL): omezení `CAPTURE_PNG` / `SAVE_CAMERA` cest pod `SafetyGuard.DataDir`. |

---

## 2. Manifest artefaktů a rollback

| Artefakt | Velikost | SHA256 |
| --- | ---: | --- |
| **`build/clean-130/off/CS1Turbo.dll` (`1.4.0.0` Release)** | `344,064 B` | `400B49C1AD82744852B91C2C88F17A57513E9AD81FCADD935C15D45658546964` |
| `build/v13-diag/RENDER_DIAG/CS1Turbo.dll` *(pouze diag, nenasazovat)* | `417,792 B` | `14D9E356D6759911B7EEFFE071210F67E5BC11F5C8FDBECA4827F99A98DE934E` |
| `assets/bundles/cs1turbo-trees-win.bundle` *(embedded)* | `22,780 B` | `960799CD4538689F5D4ADEE2F55F442BEB839D1E7172D07D0DEEB608D88E17F8` |
| `assets/bundles/cs1turbo-vehicles-win.bundle` *(embedded)* | `10,818 B` | `EA1FD6B00D2256B2ED38B3C71A06659147060DE703206F7E345514DDCA6CD438` |
| `assets/bundles/cs1turbo-buildings-win.bundle` *(embedded)* | `11,763 B` | `B4B91F97EB305A42C0D52644D8E42AD11CB2C4324D1E814710C871BBBB941D17` |
| Rollback: `v1.3.0` (`main` @ `7f0fc31`, aktuálně živá DLL) | `307,200 B` | `4DA99D4175A337A79923F1AFB5244ACA7281A3FE3C28B0FD607BCB3DDF0C199F` |

- **Povinná závislost:** Harmony `2.2.2-0` (Workshop ID `2040656402`).
- **Steam Workshop Item ID:** `3864345967` (AppID `255710`).

---

## 3. Draft GitHub Release Notes (`v1.4.0`)

```markdown
## CS1 Turbo v1.4.0 — Frame Pacing, Zero-Box Hot Paths & Shared DX11 RenderLoop

Incremental stability and frame-pacing release built on `v1.3.0`. All new optimizations remain strictly **opt-in (default OFF)** with automatic vanilla fallback and full **FPS Booster** compatibility.

### Measured Results (`MaximumQuality + CrispNordic`, LS OFF, RX 6500 XT 4 GB, Run `1ae0327d36eb`)
- **Outskirts (sym. GC `1→1`):** `63.08 → 65.17 FPS (+3.3%)` · `P99.9 65.00 → 24.11 ms (−62.9%)` · `1% Low +52.8%` · `0.1% Low +313.6%` · `Over 33 ms: 2 → 0` · `GpuBubble −34.3%` · `RenderGroup.Render(Cam) Max 36.73 → 9.77 ms (−73.4%)` · `TreeManager.BeginRendering P99 −90.8%`
- **Dense Center:** `P99 41.72 → 39.99 ms (−4.1%)` · `P99.9 52.33 → 45.94 ms (−12.2%)` · `Over 33 ms: 119 → 106 (−10.9%)` · `Worst non-GC spike 55.33 → 44.05 ms (−20.4%)` · `TreeManager.BeginRendering P99 −97.0%`

### Added (Opt-In, Default OFF)
- **B-01 `BuildingDuplicateLodCull`** (MIT `MOREFPS Doppi`, rev 29): skips duplicate distant building LOD draws inside `RenderGroup`/`MegaRenderGroup`-covered blocks (MoreFPS auto-OFF).
- **B-02 Boehm GC Smoothness**: MIT `TransferManagerCE` `TurboFastList<T>`, zero-box `DynamicMethod` `UiGcOptimizer`, compile-gated `RENDER_DIAG` alloc diagnostics, and informational `Watch It!` tip.
- **B-03 Frame Pacing**: `RenderGroupRebuildPacer` (FPS Booster-safe via `UpdateColorMap` + `LightSystem.EndRendering`, anti-hole, tree-atlas collision avoidance), zero-box `TreeAtlasThrottle`, and `MaxQueuedFrames 0–3` control.
- **B-05 Shared DX11 Infrastructure**: `ComputeBufferPool` (8-frame delayed retirement, 4 MB idle VRAM cap) + centralized `RenderLoop` with atomic 5-step DX11 teardown.

### Release Notes & Safety
- `B-04` (`MOREFPS UpdateMesh` bounds cache) was audited as a standalone no-op and deferred to `v1.6.1`.
- 100% offline, zero telemetry, zero network calls, 47/47 hot methods audited for `0 newobj/newarr/box`.
- See `docs/V14_FINAL_VALIDATION.md` and `THIRD_PARTY_NOTICES.md` for full measurements and MIT attributions.
```

---

## 4. Draft Steam Workshop Changelog

### Jednořádkový `changenote` pro SteamCMD
```text
v1.4.0 - Frame pacing & DX11 lifecycle update: RenderGroupRebuildPacer (FPS Booster safe), zero-box TreeAtlasThrottle (-91% to -97% TreeBegin P99), MaxQueuedFrames 0-3, BuildingDuplicateLodCull (MIT MOREFPS Doppi), hardened UiGcOptimizer/TurboFastList, and shared ComputeBufferPool + RenderLoop (4 MB cap, 5-step teardown). Outskirts: P99.9 -62.9%, 1% Low +52.8%, Over33 2->0. All new toggles default OFF.
```

### BBCode text
```bbcode
[b]v1.4.0 — Frame Pacing, Zero-Box Hot Paths & Shared DX11 RenderLoop[/b]
[list]
[*][b]RenderGroupRebuildPacer (opt-in OFF):[/b] Time-sliced chunk rebuilds with tree-atlas collision avoidance, FPS Booster compatible. Outskirts max chunk spike: 36.73 -> 9.77 ms (-73.4%).
[*][b]Zero-Box TreeAtlasThrottle (opt-in OFF):[/b] Eliminates Quaternion reflection boxing via DynamicMethod getters (-90.8% to -97.0% TreeManager.BeginRendering P99).
[*][b]Max Queued Frames 0–3 control:[/b] Cuts DX11 GpuBubble (-34.3% Outskirts) without increasing display latency.
[*][b]BuildingDuplicateLodCull (opt-in OFF, MIT MOREFPS Doppi):[/b] Eliminates duplicate distant building LOD draws when already covered by merged meshes.
[*][b]Shared ComputeBufferPool & RenderLoop:[/b] 8-frame delayed DX11 retirement, 4 MB idle cap, atomic 5-step teardown across all GPU instancers.
[*][b]Boehm GC Smoothness:[/b] Hardened zero-box UiGcOptimizer, MIT TransferManagerCE TurboFastList, and Watch It! UI tip.
[/list]
[i]All new experimental optimizations remain OFF by default with automatic vanilla fallback.[/i]
```
