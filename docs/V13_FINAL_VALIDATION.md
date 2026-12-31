# CS1 Turbo v1.3 — Final Unified-Quality Validation (`7f66a6c559e2`)

**Branch:** `v1.3-rendering` (integration base: `cdee7aa`, tag `v1.3-124-integrated`)  
**Verdict:** **`PASS` (tag `v1.3-verified`, all experimental toggles default `false`)**  
**Benchmark run:** `benchmarks/backup/V13FinalAB/7f66a6c559e2` (`scripts/BenchV13Final130.ps1 -Run -CaptureScreenshots`, single-launch, **VALID**)  
**Hardware / Profile:** Ryzen 5 3600 | RX 6500 XT 4 GB (PCIe 3.0 ×4) | 32 GB RAM | 1080p / 144 Hz | **Unified zero-compromise `v1.2.4/v1.3` `MaximumQuality + CrispNordic`** | `LS = OFF` | active 1× sim (10 s warmup + 30 s capture per arm).

> **Unified baseline note:** Because `v1.2.4` converted `MaximumQuality` to a true zero-compromise preset (`4` cascades, `UnityLodBias=2.0`, all `*LodMultiplier=1.0`, `PropMaxDistanceMultiplier=1.0`, all culling/PostFX trims OFF), earlier `v1.2.3 MaximumQuality` numbers are **not** directly comparable raw against `V124_BASE`. Both arms in `7f66a6c559e2` ran identical unified settings inside one `Cities.exe` launch.

---

## 1. Dense Center (`V124_BASE` vs `V13_FULL` = `TI+BPC+NLC+NNO+VLI+BLI, SSC=0`)

Symmetric Boehm GC: **`GcGen0Delta = 1 → 1`**, **`GcGen2Delta = 1 → 1`**.

| Metric | `V124_BASE` | `V13_FULL` | Delta | Pct |
|---|---:|---:|---:|---:|
| **FPS** | `31.22` | **`35.25`** | **`+4.03`** | **`+12.9 %`** |
| **FpsNoGc** *(heuristic)* | `31.36` | **`35.38`** | **`+4.02`** | **`+12.8 %`** |
| **FrameTimeMs** | `32.03` | **`28.37`** | **`−3.66`** | **`−11.4 %`** |
| **P50ms** | `31.20` | **`27.72`** | **`−3.48`** | **`−11.2 %`** |
| **P99ms** | `44.42` | **`39.89`** | **`−4.53`** | **`−10.2 %`** |
| **P999ms** | `163.26` | **`44.80`** | **`−118.46`** | **`−72.6 %`** |
| **Low1** | `16.98` | **`19.54`** | **`+2.56`** | **`+15.1 %`** |
| **Low01** | `6.13` | **`10.74`** | **`+4.61`** | **`+75.2 %`** |
| **Over33** | `277` | **`86`** | **`−191`** | **`−69.0 %`** |
| **GpuActiveMs** | `22.32` | **`19.49`** | **`−2.83`** | **`−12.7 %`** |
| **GpuSpanMs** | `32.03` | **`28.37`** | **`−3.66`** | **`−11.4 %`** |
| **GpuBubbleMs** | `9.71` | **`8.88`** | **`−0.83`** | **`−8.5 %`** |
| **PresentApiMs** | `0.70` | `0.90` | `+0.20` | `+28.6 %` |
| **MainCpuCyclesM** | `111.70` | **`99.88`** | **`−11.82`** | **`−10.6 %`** |
| **MainCpuExecMs** | `17.52` | **`11.24`** | **`−6.28`** | **`−35.8 %`** |
| **OsNonMainCpuMs** | `25.01` | **`15.41`** | **`−9.60`** | **`−38.4 %`** |
| **RenderThread (`tid 28368`)** | `11.694` | **`3.313`** | **`−8.381`** | **`−71.7 %`** |
| **CameraMainMs** | `8.8401` | **`7.0141`** | **`−1.8260`** | **`−20.7 %`** |
| **RealSubmissions** | `1,788` | **`1,268`** | **`−520`** | **`−29.1 %`** |
| — `TreeRealSubmissions` | `293` | **`15`** | **`−278`** | **`−94.9 %`** |
| — `VehRealSubmissions` | `117` | **`66`** | **`−51`** | **`−43.6 %`** |
| — `BldRealSubmissions` | `396` | **`304`** | **`−92`** | **`−23.2 %`** |
| — `NetRealSubmissions` | `404` | **`305`** | **`−99`** | **`−24.5 %`** |
| **TopSpikeMs** | `163.16` | **`148.73`** | **`−14.43`** | **`−8.8 %`** |
| **AdapterDedAvgMB** | `3,873.9` | `3,882.9` | `+9.0` | `+0.2 %` |
| **CitiesLocalAvgMB** | `1,609.0` | `1,618.6` | `+9.6` | `+0.6 %` |
| **CitiesEvictedAvgMB** | `1,065.4` | `1,059.1` | `−6.3` | `−0.6 %` |
| **CitiesSharedAvgMB** | `62.8` | `62.8` | `0.0` | `0.0 %` |
| **CitiesCopyMaxPct** | `0` | `0` | `0` | `0.0 %` |

**Module telemetry (`DC_V13_FULL`, `0` flush errors, `0` trips):**
- `TreeInstancer`: `Indirect`, `117` near (`6` batches) + `2,676` lod (`9` batches), `0` fallbacks.
- `VehicleLodInstancer`: `Indirect`, `1,028` insts (`32` batches), `51` overflows eliminated, `0` fallbacks.
- `BuildingLodInstancer`: `Indirect`, `876` insts (`35` batches, avg `25.03`/batch, `shared_buf=1024`), `97` overflows eliminated, `78` fallbacks.
- `BuildingPropsCache`: `1,131,162` hits / `231` misses (**`99.98 %`**, `0` evictions).
- `NetLaneCache`: `1,564,261` hits / `26,489` misses (**`98.3 %`**, `1,479` lanes / `1,767` entries, `0` evictions).

---

## 2. Outskirts (`V124_BASE` vs `V13_FULL`)

Symmetric Boehm GC: **`GcGen0Delta = 1 → 1`**, **`GcGen2Delta = 1 → 1`**.

| Metric | `V124_BASE` | `V13_FULL` | Delta | Pct |
|---|---:|---:|---:|---:|
| **FPS** | `64.24` | **`66.40`** | **`+2.16`** | **`+3.4 %`** |
| **FpsNoGc** *(heuristic)* | `64.51` | **`66.69`** | **`+2.18`** | **`+3.4 %`** |
| **FrameTimeMs** | `15.57` | **`15.06`** | **`−0.51`** | **`−3.3 %`** |
| **P50ms** | `15.25` | **`14.57`** | **`−0.68`** | **`−4.5 %`** |
| **P99ms** | `19.70` | `21.29` | `+1.59` | `+8.1 %` |
| **P999ms** | `26.86` | `35.86` | `+9.00` | `+33.5 %` |
| **Low1** | `37.04` | `33.07` | `−3.97` | `−10.7 %` |
| **Low01** | `11.85` | `10.98` | `−0.87` | `−7.3 %` |
| **Over33** | `1` | `2` | `+1` | `+100.0 %` |
| **GpuActiveMs** | `10.76` | **`10.37`** | **`−0.39`** | **`−3.6 %`** |
| **GpuBubbleMs** | `4.81` | `4.69` | `−0.12` | `−2.5 %` |
| **PresentApiMs** | `0.59` | `0.69` | `+0.10` | `+16.9 %` |
| **MainCpuCyclesM** | `55.41` | **`53.61`** | **`−1.80`** | **`−3.2 %`** |
| **MainCpuExecMs** | `4.74` | **`4.58`** | **`−0.16`** | **`−3.4 %`** |
| **OsNonMainCpuMs** | `4.23` | `4.73` | `+0.50` | `+11.8 %` |
| **CameraMainMs** | `3.5973` | **`2.9836`** | **`−0.6137`** | **`−17.1 %`** |
| **RealSubmissions** | `594` | **`459`** | **`−135`** | **`−22.7 %`** |
| — `TreeRealSubmissions` | `96` | **`7`** | **`−89`** | **`−92.7 %`** |
| — `VehRealSubmissions` | `31` | **`25`** | **`−6`** | **`−19.4 %`** |
| — `BldRealSubmissions` | `129` | **`124`** | **`−5`** | **`−3.9 %`** |
| — `NetRealSubmissions` | `146` | **`107`** | **`−39`** | **`−26.7 %`** |
| **TopSpikeMs** | `144.83` | `146.01` | `+1.18` | `+0.8 %` |
| **CitiesEvictedAvgMB** | `946.3` | **`931.0`** | **`−15.3`** | **`−1.6 %`** |
| **CitiesSharedAvgMB** | `62.8` | `62.8` | `0.0` | `0.0 %` |
| **CitiesCopyMaxPct** | `0` | `0` | `0` | `0.0 %` |

**Outskirts tail-spike trace:** `P99` (`+1.59 ms`), `P99.9` (`+9.00 ms`), and `Low1` (`37.04 → 33.07`) in `OUT_V13_FULL` were caused by background vanilla chunk rebuild spikes (`f461: 35.0 ms`, `f202: 26.7 ms`, `f201: 25.7 ms`, `f1271: 25.2 ms`, all inside **`RenderGroup.Render(Cam)`**) during active 1× simulation — tracked as `v1.4.3` (`B-03`) rebuild pacing, not caused by `v1.3` modules.

**Module telemetry (`OUT_V13_FULL`, `0` flush errors, `0` trips):**
- `TreeInstancer`: `Indirect`, `1,432` lod (`7` batches), `0` fallbacks.
- `VehicleLodInstancer`: `Indirect`, `246` insts (`24` batches), `9` overflows eliminated, `0` fallbacks.
- `BuildingLodInstancer`: `Indirect`, `70` insts (`7` batches, avg `10.00`/batch, `shared_buf=1024`), `7` overflows eliminated, `102` fallbacks.
- `BuildingPropsCache`: `565,459` hits / `85` misses (**`99.98 %`**, `0` evictions).
- `NetLaneCache`: `1,063,062` hits / `7,965` misses (**`99.3 %`**, `535` lanes / `641` entries, `0` evictions).

---

## 3. Visual Parity Audit (Frozen-Tick Day & Night)

- **Dense Center:** `VisualDiff(day=3.4522, night=1.8874)` | `noHudMAD`: day **`3.790`** (`pct>30: 2.36 %`), night **`2.029`** (`pct>30: 1.16 %`). Visually inspected 1:1 clean — zero missing buildings, trees, vehicles, props, or night-window regressions.
- **Outskirts:** `VisualDiff(day=5.5967, night=1.5540)` | `noHudMAD`: day **`6.338`** (`pct>30: 5.13 %`), night **`1.696`** (`pct>30: 0.33 %`). Visually verified zero missing trees/buildings/vehicles; higher daytime MAD stems solely from the known slightly deeper shading contrast on `1,432` foreground LOD tree billboards spanning ~45% of the frame, while night is virtually pixel-identical (`0.33 % > 30`).

---

## 4. Artifacts, Hashes & Known Caveats

- **Release DLL (`v1.3.0.0`, no `RENDER_DIAG`):** `build/clean-130/off/CS1Turbo.dll` (`307,200 B`, `B671E002FC424E6D8A8978A4D2559E25F5C3842601C55F7DA89805E75609596E`)
- **Diag DLL used for `7f66a6c559e2`:** `build/v13-diag/RENDER_DIAG/CS1Turbo.dll` (`376,832 B`, `99DDA37EBF17EA9B875D309A59899D45E0BD81C5038B0135035D137921E3DB86`)
- **Embedded clean-room shader bundles:**
  - `cs1turbo-trees-win.bundle`: `22,780 B` | `960799CD4538689F5D4ADEE2F55F442BEB839D1E7172D07D0DEEB608D88E17F8`
  - `cs1turbo-vehicles-win.bundle`: `10,818 B` | `EA1FD6B00D2256B2ED38B3C71A06659147060DE703206F7E345514DDCA6CD438`
  - `cs1turbo-buildings-win.bundle`: `11,763 B` | `B4B91F97EB305A42C0D52644D8E42AD11CB2C4324D1E814710C871BBBB941D17`
- **Known caveats / pending before public release:**
  1. External graphics mods (`Render It!`, `Render It! Plus`, `Visibility Control`, `Prop Control`, `ULOD`, `ACME`, `Theme Mixer`, `Light and Shade`, `Dynamic Resolution`) are offline-verified via `V124Checks.ps1`, not yet live-tested with those mods installed.
  2. All experimental `v1.3` optimizations remain opt-in **`false`** by default.
  3. Optional follow-ups: clean Release-DLL / `LSFG 3.1` cadence verification, and 3 minor `LOW` review notes (`!SafeModeActive` in `BuildingLodInstancer.UpdateConfig`, `_isPatched` check in `BuildingPropsCache.UpdateConfig`, `RenderDiagProfiler.AttachCameraCallbacks()` in `ApplyAll()`).
