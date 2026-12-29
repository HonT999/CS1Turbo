# Step 2.1 — `BuildingPropsCache` Live A/B Results (`Dense Center`, `Active1x`)

**Source run (raw backup, untouched):** `benchmarks/backup/BuildingPropsAB/a6d072ce95d3`  
**Config:** Locked Dense Center camera (`CS1Turbo_DiagCamera.json`), `MaximumQuality + CrispNordic`, Lossless Scaling **OFF**, `BPC_OFF_Active1x` (1,363 frames, 45,501.42 ms) vs `BPC_ON_Active1x` (1,402 frames, 45,596.59 ms).  
**Reprocessed via:** `scripts/BenchBuildingProps130.ps1 -ReprocessDir benchmarks/backup/BuildingPropsAB/a6d072ce95d3` (read-only).

> Note: `exit.txt` recorded `BPC_OFF exit -1073741819` (`0xC0000005` on quit) and `BPC_ON exit 1`; both PresentMon CSVs and `RenderDiag` JSONs completed full ~45.5 s captures with `stack_mismatches: 0` and `stack_overflows: 0` prior to process exit.

## 1. Exact Rescued A/B Comparison (`Active1x`)

| Metric | `BPC_OFF` | `BPC_ON` | Delta | % |
|---|---:|---:|---:|---:|
| **FPS** | `29.96` | `30.80` | `+0.84` | `+2.8%` |
| **FrameTimeMs** | `33.38` | `32.47` | `-0.91` | `-2.7%` |
| **GpuActiveMs** | `19.00` | `18.66` | `-0.34` | `-1.8%` |
| **PresentApiMs** | `0.75` | `0.61` | `-0.14` | `-18.7%` |
| **1% Low (FPS)** | `16.18` | `16.93` | `+0.75` | `+4.6%` |
| **0.1% Low (FPS)** | `8.71` | `9.24` | `+0.53` | `+6.1%` |
| **P99 FrameTime (ms)** | `49.97` | `47.98` | `-1.99` | `-4.0%` |
| **Frames > 33.33 ms** | `535` | `464` | `-71` | `-13.3%` |
| **MainCpuExecMs** | `16.82` | `15.79` | `-1.03` | `-6.1%` |
| **MainWaitMs** | `16.57` | `16.73` | `+0.16` | `+1.0%` |
| **MainCpuUtilPct** | `50.4%` | `48.6%` | `-1.8%` | `-3.6%` |
| **ProcAllThreadsCpuMs** | `52.24` | `50.08` | `-2.16` | `-4.1%` |
| **`BuildingAI.RenderProps` avg (ms)** | `3.2615` | `2.4728` | `-0.7887` | `-24.2%` |
| **`BuildingAI.RenderProps` P99 (ms)** | `5.0026` | `4.0398` | `-0.9628` | `-19.2%` |
| **`BuildingAI.RenderProps` max (ms)** | `7.0060` | `4.9464` | `-2.0596` | `-29.4%` |
| **`BuildingAI.RenderProps` calls/frame** | `1326.05` | `1326.32` | `+0.27` | `0.0%` |
| **`BuildingManager.EndRendering` incl (ms)** | `5.6543` | `4.8721` | `-0.7822` | `-13.8%` |
| **`BuildingManager.EndRendering` excl (ms)** | `2.3928` | `2.3993` | `+0.0065` | `+0.3%` |
| **RealSubmissions** | `1713` | `1714` | `+1` | `+0.1%` |
| **BatchedSavedInstances** | `30951` | `30964` | `+13` | `0.0%` |

### Visual / Draw-Call Parity Sanity Check

| Manager / Zone | `BPC_OFF` | `BPC_ON` |
|---|---:|---:|
| `PropManager` (default / lod / real_submissions) | `27 / 195 / 222` | `27 / 196 / 223` |
| `PropManager.EndRendering` avg (ms) | `0.3638` | `0.3653` |
| `TreeManager` (default / lod / real_submissions) | `102 / 175 / 277` | `102 / 175 / 277` |
| `TreeManager.EndRendering` avg (ms) | `0.4538` | `0.4470` |
| `BuildingManager` (default / lod / real_submissions) | `204 / 208 / 412` | `202 / 206 / 408` |
| `NetManager.EndRendering` avg (ms) | `3.4618` | `3.4618` |
| `VehicleManager.EndRendering` avg (ms) | `2.0445` | `2.0859` |
| `CitizenManager.EndRendering` avg (ms) | `1.6358` | `1.6475` |
| `UIView` draw calls / rendered components | `53 / 124` | `53 / 124` |

`BuildingAI.RenderProps` dropped by **`-0.7887 ms` (`-24.2%`)**, matching the **`-0.7822 ms` (`-13.8%`)** drop in `BuildingManager.EndRendering` inclusive time (while exclusive `BuildingManager.EndRendering` stayed flat at `2.3928 -> 2.3993 ms`). Overall `MainCpuExecMs` improved by `-1.03 ms` (`-6.1%`), translating to `+0.84 FPS` (`+2.8%`), `-0.91 ms` frame time, and `-71` frames over 33.33 ms (`-13.3%`) because **`MainWaitMs` remained `16.57 -> 16.73 ms`** and **`GpuActiveMs` stayed `19.00 -> 18.66 ms`**.

## 2. Root Cause of Originally Zeroed Columns

1. **`BenchBuildingProps130.ps1` schema mismatch:**
   - Original `Get-ZoneMetric` looked up `$_.name` instead of `$_.zone`.
   - Original `Format-AbSummary` queried `'BuildingAI_RenderProps'`, `'BuildingManager_EndRendering'`, and `'calls_per_frame'` instead of the real `RenderDiagProfiler` schema (`'BuildingAI.RenderProps'`, `'BuildingManager.EndRendering'`, `'calls_frame'`).
   - **Fixed** in `scripts/BenchBuildingProps130.ps1` (along with `-SelfTest` mock JSONs and read-only `-ReprocessDir`).
2. **Mono 2.0 `Process.Threads` limitation (`os_threads_summary.method = "unavailable"`):**
   - In Unity 5.6's Mono 2.0 runtime, `Process.GetCurrentProcess().Threads` throws `NotImplementedException`, resulting in `thread_count_start: 0`, `thread_count_end: 0`, and all `52.24` / `50.08 ms/frame` landing in `unaccounted_short_lived_cpu_ms_frame`.
   - **Fixed** in `src/Diagnostics/RenderDiagProfiler.cs` (`#if RENDER_DIAG` only) via pure Win32 `CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD)` + `Thread32First`/`Thread32Next` + `OpenThread`/`GetThreadTimes`/`QueryThreadCycleTime`, keeping optional `Process.Threads` state enrichment strictly isolated inside `try/catch`.

## 3. Invalidation & Transform Edge Cases

- **Matrix fingerprint hardening (Wave 2):** Extended from 5 fields (`m00, m02, m03, m13, m23`) to **all 12 affine elements (`m00..m23`)** of `instance.m_dataMatrix1` so exotic pitch/roll/scale mods never serve stale cached prop transforms.
- **Remaining edge case:** Runtime mods that mutate fields inside an existing `BuildingInfo.Prop` element **in place** (without swapping the `m_props` array reference or calling `RefreshInstance` / `UpdateBuildingInfo` / `UpdateBuildingRenderer`) are not detected by the O(1) reference/value fingerprint.
- **Release status:** Because of that mod edge case, modest end-to-end FPS gain (`+2.8%`) while `MainWaitMs` remains ~`16.7 ms`, and pending visual/soak testing, `BuildingPropsCache` remains **`[Experimental]`** and **default `false`**.

## 4. Per-OS-Thread Attribution Caveat

Because this capture predated the Win32 Toolhelp32 fix, `os_threads_top` is empty and `non_main_cpu_ms_frame` is `0.000` (with `52.24` / `50.08 ms/frame` unaccounted). **Do not attribute aggregate `ProcAllThreadsCpuMs - MainCpuExecMs` solely to Unity's RenderThread.** One future `-RenderDiag` capture using the Toolhelp32 build is required before making definitive per-thread conclusions (RenderThread vs simulation/job workers vs driver threads).
