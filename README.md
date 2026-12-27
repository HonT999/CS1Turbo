# CS1 Turbo — Performance Engine & Clean Lighting

![Cities: Skylines 1](https://img.shields.io/badge/Cities%3A%20Skylines-1.21.x-38bdf8?style=flat-square)
![License: MIT](https://img.shields.io/badge/License-MIT-34d399?style=flat-square)
![Target: .NET 3.5](https://img.shields.io/badge/Target-.NET%203.5%20%2F%20Unity%205.6-6366f1?style=flat-square)
![Multiplayer: CSM Client-Side](https://img.shields.io/badge/CSM%20Multiplayer-Client--Side-f59e0b?style=flat-square)

![CS1 Turbo Preview](workshop/PreviewImage.png)

A lightweight, modular, save-safe performance optimization mod for **Cities: Skylines 1** featuring a zero-allocation profiler, low-VRAM / draw-call optimizations, a closed-loop Adaptive Quality Engine, and a ~0% FPS-cost clean lighting & fog engine.

Designed to complement **FPS Booster** and **Loading Screen Mod Revisited** without duplicating their patches.

---

## Features

- **Zero-Alloc In-Game Profiler (`F9`):** Current / Avg / Min / **1% Low** / **0.1% Low** FPS, Frame Time, `SimulationStep` vs Render Submit time, per-manager Draw Calls (`RenderManager.m_renderables`), Managed Heap, GC allocation rate, external CPU/GPU/VRAM sidecar support, and automatic bottleneck classification.
- **GPU & Low-VRAM Optimizations:**
  - Camera-height adaptive shadow distance & cascade scaling (`2c` / `4c`)
  - Spherical layer culling (`Props`, `Citizens`, `Vehicles`, `Trees`) & far-clip trim
  - Restorable prefab LOD distance tuning (`BuildingInfo`, `TreeInfo`, `PropInfo`, `VehicleInfo`)
  - Async upload buffer tuning & shadow-map cap (`VeryHigh -> High`)
  - **Auto-Detected VRAM Saver:** Enables `masterTextureLimit = 1` automatically in the `Balanced` profile on GPUs with **<= 4 GB VRAM** (8 GB+ GPUs keep full textures by default).
- **Complementary CPU Tuning:** Stationary-camera street name throttling (`NetManager.UpdateNameVisibilities`), 20 Hz `ChirpPanel.Update` polling, scene-transition GC cleanup, and optional High Process Priority. Does **not** touch `UIComponent.Update`/`LateUpdate` (handled by *FPS Booster*).
- **Adaptive Quality Engine:** Closed-loop controller targeting `30 / 60 / 70 / 80 / 120 / custom` FPS with hysteresis and per-setting locks (`LockShadowQuality`, `LockShadowDistance`, `LockLodBias`, `LockResolutionScale`, `LockPostProcessing`).
- **Visual Realism Engine (~0% FPS cost):** Presets (`Vanilla`, `Clean Cinema`, `Golden`, `Nordic`) + **6 live sliders** (Exposure, Sun Intensity, Shadow Depth, Horizon Fog, Day Bloom, Night Bloom) + forced Anisotropic Filtering.
- **Safety Watchdog (`SafetyGuard`):** Fault-isolates every module and automatically disables any module after 3 consecutive errors instead of crashing the game.
- **Built-in Benchmark Runner:** Fixed camera pose, Paused + Active phases, exports CSV & JSON telemetry.
- **Optional Google Colab Notebook:** Offline bottleneck & Pareto parameter optimizer in `colab/CS1Turbo_Colab_Optimizer.ipynb`.

---

## Real Measured Benchmarks

Tested on **AMD Ryzen 5 3600 | RX 6500 XT (4 GB VRAM, PCIe 3.0 x4) | 32 GB DDR4 | 1080p** (city ~7,000 pop, repeatable fixed camera, 2 iterations × Paused/Active):

| Scenario | Avg FPS (steady) | 1% Low | Draw Calls | VRAM (Ded / Shared) |
|----------|-----------------:|-------:|-----------:|--------------------:|
| Vanilla Low | 56.8 FPS | 21.4–43.9 FPS | 19,098 | 3,754 / 320 MB |
| Vanilla High | 55.7 FPS | 21.9–39.7 FPS | 19,097 | 3,810 / 317 MB |
| High + CS1 Turbo `Balanced` | **62.0 FPS (+11%)** | 25.4–40.7 FPS | 18,317 | 3,826 / 309 MB |
| High + CS1 Turbo `Adaptive` (Target 75) | **62.5–63.1 FPS (+13%)** | **45.5–47.0 FPS** | **18,194 (−22% vs iter-1 base)** | 3,834 / 339 MB |

> **Tip — Frame Generation:** Unity 5.6's legacy DX11 swapchain does not reliably hook driver-level frame generation (e.g. AMD AFMF 2). With optional **Lossless Scaling** (`LSFG 3.1`, Fixed `2×`, Performance `On`, Capture `DXGI`, FreeSync `On`, CS1 built-in AA `Off`), 50–60 real FPS becomes a smooth **100–120 FPS** (note: frame generation does not accelerate simulation ticks).

---

## Controls & Profiles

- **`F9`** — Toggle Performance Overlay
- **`F10`** (or **`Ctrl+Shift+Y`**) — Open Control Panel
- **Options → CS1 Turbo** — Profiles, Target FPS, Watchdog Reset, JSON Export
- Profiles: `Vanilla`, `MaximumQuality`, `Balanced`, `MaximumPerformance`, `Custom`

---

## Required Dependency

- **Harmony 2.2.2-0** — [Steam Workshop #2040656402](https://steamcommunity.com/sharedfiles/filedetails/?id=2040656402)

## Compatibility & Privacy

- **100% Save-Safe:** Never modifies vanilla game files or save formats.
- **CSM Multiplayer:** Client-side compatible (other players do not need CS1 Turbo installed).
- **Zero Telemetry / Zero Network Calls:** All logs and exports remain strictly local in `%LOCALAPPDATA%\Colossal Order\Cities_Skylines\CS1Turbo\`.
- **Optional Startup Popup Silencer:** Disabled by default; toggle in `F10` if desired.

---

## Build from Source (Windows)

Requires only the built-in .NET Framework 3.5 compiler (`C:\Windows\Microsoft.NET\Framework64\v3.5\csc.exe`), a local Cities: Skylines 1 install, and `CitiesHarmony.API.dll` + `CitiesHarmony.Harmony.dll`:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\build.ps1
```

---

## License

Released under the [MIT License](LICENSE). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for attributions.  
*Cities: Skylines* is a trademark of Paradox Interactive AB / Colossal Order Ltd.
