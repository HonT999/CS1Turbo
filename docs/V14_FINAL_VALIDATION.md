# CS1 Turbo v1.4-pacing — Final Validation Report (`1ae0327d36eb`)

**Branch:** `v1.4-pacing` (base tag: `v1.3.0` @ `7f0fc31`)  
**Verdict:** **`PASS` (local tag `v1.4-verified`, all experimental toggles default `false`)**  
**Final combined run:** `benchmarks/backup/V14FinalAB/1ae0327d36eb` (`scripts/BenchV14Final140.ps1 -Run -CaptureScreenshots`, single-launch, 1× F8, monotonic `MQF 2 → 3`, **VALID**)  
**Hardware / Profile:** Ryzen 5 3600 | RX 6500 XT 4 GB (PCIe 3.0 ×4) | 32 GB RAM | 1080p / 144 Hz | `MaximumQuality + CrispNordic` | `LS = OFF` | active 1× sim (8 s warmup + 30 s capture per arm).  
**Baseline vs Candidate:** Both arms run on the unified `v1.3.0` opt-in stack (`TI=2 + ALLSRC=1 + BPC=1 + NLC=1 + NNO=1 + VLI=1 + BLI=1, SSC=0, UIGC=0`) hosted on `B-05` (`RenderLoop` + `ComputeBufferPool`). `V13_BASE` uses `MQF=2, RBP=0, TAT=0, BDLC=0`; `V14_PACING` uses `MQF=3, RBP=1, TAT=1, BDLC=1`.

> **DX11 queue ordering note:** Run `B03PacingAB/51c9721404b0` revealed that Unity 5.6 DX11 does not shrink its internal frame-latency ring when `QualitySettings.maxQueuedFrames` is lowered from `3` back to `2` at runtime. Therefore `BenchV14Final140.ps1` captured screenshots first at `MQF=2`, then BOTH `V13_BASE` arms at `MQF=2`, and transitioned monotonically `2 → 3` exactly once for both `V14_PACING` arms.

---

## 1. Outskirts (`OUT_V13_BASE` vs `OUT_V14_PACING`)

Symmetric Boehm GC: **`GcGen0Delta = 1 → 1`**, **`GcGen2Delta = 1 → 1`** (`150.5 ms` vs `152.8 ms`).

| Metric | `V13_BASE` (`MQF=2`) | `V14_PACING` (`MQF=3+RBP+TAT+BDLC`) | Delta | Pct |
|---|---:|---:|---:|---:|
| **FPS** | `63.08` | **`65.17`** | **`+2.09`** | **`+3.3 %`** |
| **FpsNoGc** *(heuristic)* | `63.36` | **`65.17`** | **`+1.81`** | **`+2.9 %`** |
| **FrameTimeMs** | `15.85` | **`15.34`** | **`−0.51`** | **`−3.2 %`** |
| **P50ms** | `14.76` | **`14.69`** | `−0.07` | `−0.5 %` |
| **P99ms** | `24.73` | **`21.97`** | **`−2.76`** | **`−11.2 %`** |
| **P999ms** | `65.00` | **`24.11`** | **`−40.89`** | **`−62.9 %`** |
| **Low1** | `28.51` | **`43.55`** | **`+15.04`** | **`+52.8 %`** |
| **Low01** | `9.31` | **`38.51`** | **`+29.20`** | **`+313.6 %`** |
| **Over33** | `2` | **`0`** | **`−2`** | **`−100.0 %`** |
| **GpuActiveMs** | `10.83` | **`10.56`** | `−0.27` | `−2.5 %` |
| **GpuSpanMs** | `15.50` | **`13.61`** | **`−1.89`** | **`−12.2 %`** |
| **GpuBubbleMs** | `4.66` | **`3.06`** | **`−1.60`** | **`−34.3 %`** |
| **PresentApiMs** | `0.96` | **`0.88`** | `−0.08` | `−8.3 %` |
| **UntilDispMs** | `13.59` | **`13.54`** | `−0.05` | `−0.4 %` |
| **MainCpuExecMs** | `4.28` | **`3.70`** | **`−0.58`** | **`−13.6 %`** |
| **RenderThreadMs** | `0.869` | `0.977` | `+0.108` | `+12.4 %` |
| **CameraMainMs** | `3.1278` | **`3.1098`** | `−0.0180` | `−0.6 %` |
| **RgCamAvgMs** | `0.3978` | **`0.3415`** | **`−0.0563`** | **`−14.2 %`** |
| **RgCamP99Ms** | `0.9743` | **`0.5935`** | **`−0.3808`** | **`−39.1 %`** |
| **RgCamMaxMs** | `36.7291` | **`9.7722`** | **`−26.9569`** | **`−73.4 %`** |
| **TreeBeginAvgMs** | `0.1339` | **`0.0587`** | **`−0.0752`** | **`−56.2 %`** |
| **TreeBeginP99Ms** | `1.0022` | **`0.0921`** | **`−0.9101`** | **`−90.8 %`** |
| **TreeBeginMaxMs** | `9.7410` | **`1.3398`** | **`−8.4012`** | **`−86.2 %`** |
| **RealSubmissions** | `454` | `459` | `+5` | `+1.1 %` |
| **TopSpikeMs** | `150.51` | `152.84` | `+2.33` | `+1.5 %` |
| **CitiesEvictedAvgMB** | `1,149.2` | `1,203.3` | `+54.1` | `+4.7 %` |
| **CitiesSharedAvgMB** | `64.4` | `66.0` | `+1.6` | `+2.5 %` |
| **CitiesCopyMaxPct** | `0` | `0` | `0` | `0.0 %` |

**`OUT_V14_PACING` module counters:** `RBP completed=104, deferred=10, treeCollisions=0`; `TAT shadowSkipped=1,873, camSkipped=1,968`; `BDLC skippedTotal=681`.

---

## 2. Dense Center (`DC_V13_BASE` vs `DC_V14_PACING`)

Asymmetric Boehm GC: **`GcGen0Delta = 0 → 1`**, **`GcGen2Delta = 0 → 1`** (`V13_BASE` had `0` GC pauses; `V14_PACING` hit `1× 178.4 ms` GC pause at frame `f105`).

| Metric | `V13_BASE` (`MQF=2`) | `V14_PACING` (`MQF=3+RBP+TAT+BDLC`) | Delta | Pct |
|---|---:|---:|---:|---:|
| **FPS** | `35.88` | `35.85` | `−0.03` | `−0.1 %` |
| **FpsNoGc** *(heuristic)* | `35.88` | **`36.03`** | **`+0.15`** | **`+0.4 %`** |
| **FrameTimeMs** | `27.87` | `27.89` | `+0.02` | `+0.1 %` |
| **P50ms** | `26.61` | `26.75` | `+0.14` | `+0.5 %` |
| **P99ms** | `41.72` | **`39.99`** | **`−1.73`** | **`−4.1 %`** |
| **P999ms** | `52.33` | **`45.94`** | **`−6.39`** | **`−12.2 %`** |
| **Low1** *(unfiltered)* | `21.54` | `18.23`† | `−3.31` | `−15.4 %` |
| **Low01** *(unfiltered)* | `18.35` | `8.91`† | `−9.44` | `−51.4 %` |
| **Over33** | `119` | **`106`** | **`−13`** | **`−10.9 %`** |
| **GpuActiveMs** | `18.94` | **`18.75`** | `−0.19` | `−1.0 %` |
| **GpuSpanMs** | `27.85` | **`27.23`** | `−0.62` | `−2.2 %` |
| **GpuBubbleMs** | `8.90` | **`8.48`** | **`−0.42`** | **`−4.7 %`** |
| **PresentApiMs** | `0.94` | `0.97` | `+0.03` | `+3.2 %` |
| **UntilDispMs** | `13.89` | `14.07` | `+0.18` | `+1.3 %` |
| **MainCpuExecMs** | `10.72` | `11.40` | `+0.68` | `+6.3 %` |
| **RenderThreadMs** | `2.662` | `2.961` | `+0.299` | `+11.2 %` |
| **CameraMainMs** | `6.8907` | **`6.8437`** | `−0.0470` | `−0.7 %` |
| **RgCamAvgMs** | `0.5514` | **`0.5369`** | `−0.0145` | `−2.6 %` |
| **RgCamP99Ms** | `6.8645` | **`5.4772`** | **`−1.3873`** | **`−20.2 %`** |
| **RgCamMaxMs** | `9.7588` | `10.4290` | `+0.6702` | `+6.9 %` |
| **TreeBeginAvgMs** | `0.3081` | **`0.0763`** | **`−0.2318`** | **`−75.2 %`** |
| **TreeBeginP99Ms** | `4.4640` | **`0.1348`** | **`−4.3292`** | **`−97.0 %`** |
| **TreeBeginMaxMs** | `11.1350` | **`4.6498`** | **`−6.4852`** | **`−58.2 %`** |
| **RealSubmissions** | `1,241` | **`1,218`** | `−23` | `−1.9 %` |
| **TopSpikeMs** *(unfiltered)* | `55.33` | `178.37`† | `+123.04` | `+222.4 %` |
| **Worst non-GC spike** | `55.33 ms` | **`44.05 ms`** | **`−11.28 ms`** | **`−20.4 %`** |
| **CitiesEvictedAvgMB** | `1,147.5` | **`1,137.2`** | `−10.3` | `−0.9 %` |
| **CitiesSharedAvgMB** | `64.0` | `66.0` | `+2.0` | `+3.1 %` |
| **CitiesCopyMaxPct** | `0` | `0` | `0` | `0.0 %` |

*†Unfiltered `Low1`/`Low01`/`TopSpikeMs` in `DC_V14_PACING` reflect the single asymmetric `178.4 ms` Boehm GC STW pause (`f105`) absent in `DC_V13_BASE`. Even with that pause, `P99`, `P99.9`, and `Over33` all improved, and the worst non-GC frame dropped from `55.33 ms` to **`44.05 ms`** (`−20.4 %`).*

**`DC_V14_PACING` module counters:** `RBP completed=83, deferred=3, treeCollisions=1`; `TAT shadowSkipped=1,027, camSkipped=1,088`; `BDLC skippedTotal=681`.

---

## 3. Per-Item Summary (`B-01`–`B-05`)

| Item | Commit(s) | Live Run | Result & Status |
|---|---|---|---|
| **B-04** (`MOREFPS UpdateMesh` bounds cache) | — | — | **Deferred to `v1.6.1` (`B-11` `OccCore`).** IL audit proved rev 31 cache only serves `OccCore`'s `PrefixMega`, never vanilla CS1. |
| **B-01** (`BuildingDuplicateLodCull`, MIT `MOREFPS Doppi`) | `78bba22` | `B01DoppiAB/543382a3d686` + `1ae0327d36eb` | **PASS (opt-in OFF).** `0` errors, `1,768` skips on wide post-load view (`681` in `1ae0327d36eb`), `0` skips on tight DC pose. `VisualDiff day=1.4528 / night=0.5077`. |
| **B-02** (Boehm GC Smoothness: `TurboFastList<T>`, alloc diag, zero-box `UiGcOptimizer`, `WatchIt` tip) | `a7d6843` | `B02GcAB/f8917e7f9de7` | **PASS (opt-in OFF).** `149,184` ShaderEqual hits, `106,848` zero-box `DynamicMethod` tri reuses, `0` fallbacks. `AllocKbPerSec 9,194.6→9,022.4` (`−1.9 %`); proved `UIView.Render` is only `~2.5 %` of `~9.2 MB/s` background sim churn. |
| **B-03** (`RenderGroupRebuildPacer` + zero-box `TreeAtlasThrottle` + `MaxQueuedFrames 0..4`) | `fd8bb65`, `70bde30` | `B03PacingAB/51c9721404b0` + `1ae0327d36eb` | **PASS (opt-in OFF).** `FPS Booster` compatible via `RenderManager.UpdateColorMap` + `LightSystem.EndRendering`. `MQF=0` rejected (`Over33 34→185`). `MQF=3` cuts `GpuBubble` (`−1.60 ms` OUT, `−2.25 ms` DC in B-03). `TAT` cuts `TreeBegin P99` **`−90.8 %` to `−97.0 %`**. `RBP` cuts Outskirts `RgCamMax` `36.73→9.77 ms` (`−73.4 %`). |
| **B-05** (`ComputeBufferPool` + `RenderLoop`, MIT `LightAndShadeCS1` pattern) | `775221d` | `1ae0327d36eb` | **PASS (active infrastructure for instancers/pacer).** `11,562` live frames, `0` errors, `0` trips, `12` pool hits (`26` retired → `23` pooled, `3` immediately released over bucket cap), `11` idle buffers = **`226 KB`** (`5.5 %` of `4 MB` cap), atomic 5-step DX11 teardown. |

---

## 4. Visual Parity, Artifact Hashes, Offline Suites & Known Caveats

- **Visual parity (`1ae0327d36eb`, frozen-tick day & night at `MQF=2`):**
  - Dense Center: `VisualDiff(day=1.5560, night=0.5091)` — 1:1 parity, zero holes or missing geometry.
  - Outskirts: `VisualDiff(day=1.7817, night=0.6582)` — 1:1 parity, zero holes or missing geometry.
- **Release DLL (`v1.3.0.0` metadata on `v1.4-pacing`, no `RENDER_DIAG`):** `build/clean-130/off/CS1Turbo.dll` (`344,064 B`, `CD364CA0DF4714681A25B7C2FB577AF57F1748C78D594E2BC8AC583A899AF8AF`)
- **Diag DLL used for `1ae0327d36eb`:** `build/v13-diag/RENDER_DIAG/CS1Turbo.dll` (`417,792 B`, `F7B85F495C5F10EA3139445804FDC3B86899373D0BBA9DCA81CEA0E2A8C44361`)
- **Embedded clean-room shader bundles (unchanged from `v1.3.0`):**
  - `cs1turbo-trees-win.bundle`: `22,780 B` | `960799CD4538689F5D4ADEE2F55F442BEB839D1E7172D07D0DEEB608D88E17F8`
  - `cs1turbo-vehicles-win.bundle`: `10,818 B` | `EA1FD6B00D2256B2ED38B3C71A06659147060DE703206F7E345514DDCA6CD438`
  - `cs1turbo-buildings-win.bundle`: `11,763 B` | `B4B91F97EB305A42C0D52644D8E42AD11CB2C4324D1E814710C871BBBB941D17`
- **Offline verification (`EXIT=0` across all 7 suites):** `V14StepB05Checks.ps1` (47/47 zero-alloc hot methods, 5-step DX11 teardown order, 3× idempotence, 3× load/cycle/unload), `V14StepB03Checks.ps1`, `V14StepB02Checks.ps1`, `V14StepB01Checks.ps1`, `V14FinalBenchChecks.ps1`, `V124Checks.ps1`, `Allocations.ps1`.
- **Known caveats / optional follow-ups before public release:**
  1. Clean Release-DLL + `LSFG 3.1` cadence run (`.\scripts\BenchV14Final140.ps1 -Run -Mode ReleaseCheck -AllowLosslessScaling`) has not been executed yet.
  2. External graphics mods (`Render It!`, `ULOD`, `Visibility Control`, `Prop Control`, `ACME`, `Theme Mixer`, `Light and Shade`, `Dynamic Resolution`) remain offline-verified via `V124Checks.ps1` rather than live-tested together.
  3. Live `v1.3.0` DLL (`4DA99D41...`) and `main` (`7f0fc31`) remain completely untouched; all new `v1.4` optimizations remain opt-in `false` by default.
