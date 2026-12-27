# CS1 Turbo – Performance Engine pro Cities: Skylines 1

Modulární C#/.NET 3.5 optimalizační mod a benchmarkovací sada navržená přesně pro tvůj hardware a existující modpack.

## 1. Audit prostředí a hardwaru
- **CPU:** AMD Ryzen 5 3600 (6C/12T)
- **GPU:** AMD Radeon RX 6500 XT (**4051 MB VRAM**, Driver `32.0.21045.35002`, 1920×1080 @ 144 Hz)
- **Základní deska:** ASUS PRIME B450M-A II (**PCIe 3.0 ×4** – při překročení ~3.5–4 GB VRAM klesá FPS kvůli přenosům přes ~3.94 GB/s sběrnici!)
- **RAM:** 32 GB DDR4
- **Hra / engine:** Cities: Skylines 1 (`1.21.1-f7-steam-win`), Unity `5.6.7f1`, Direct3D 11 (`-force-d3d11`), Mono `.NET 3.5` (`v2.0.50727`)
- **Existující mody (žádná duplicita):**
  - `FPS Booster 0.9.2` již optimalizuje `UIComponent.Update`/`LateUpdate` přes `PatchLoader` – CS1 Turbo do toho nezasahuje.
  - `Loading Screen Mod Revisited` již má zapnuté `shareTextures`, `shareMaterials`, `shareMeshes`, `optimizeThumbs`.
  - Kompatibilní s `CSM v2603.307`, `CSM.ModSyncFix`, `TM:PE`, `Move It`, `81 Tiles 2`, `Network Anarchy`.

## 2. Architektura projektu
```
CS1Turbo/
├── src/
│   ├── Mod.cs                          # IUserMod, LoadingExtensionBase, hotkeys, Options UI
│   ├── SafetyGuard.cs                  # Watchdog (auto-disable modulu po 3 chybách) + logování
│   ├── Config.cs                       # XML konfigurace, profily, zámky nastavení
│   ├── Profiler.cs                     # Zero-alloc ring buffer (2048), 1%/0.1% low, DrawCalls, Sim/Render čas, GC, sidecar HW telemetrie
│   ├── AdaptiveQualityEngine.cs        # Uzavřená smyčka s hysterezí a žebříčkem priorit
│   ├── BenchmarkRunner.cs              # Fixní kamera, Paused + Active 1x, CSV/JSON export, auto-load
│   ├── Optimizations/
│   │   ├── CpuOptimizer.cs             # Doplňkové k FPS Boosteru: throttle NetManager.UpdateNameVisibilities & ChirpPanel
│   │   ├── GpuOptimizer.cs             # Smart stíny dle výšky kamery, sférický layer cull, Prefab LOD tuning, PostFX trim, PCIe 3.0 x4 async upload
│   │   └── DynamicResolution.cs        # Volitelný Unity 5.6 RenderTexture scaler (UI zůstává na 100 % native)
│   └── UI/
│       ├── TurboOverlay.cs             # Lehký HUD overlay (4 Hz)
│       └── TurboPanel.cs               # In-game okno (Ctrl+Shift+Y)
├── scripts/
│   ├── build.ps1                       # Kompilace přes csc.exe v3.5 (/noconfig /nostdlib+) + deploy
│   ├── telemetry_collector.ps1         # Sběr CPU jader, GPU 3D %, Dedicated & Shared VRAM přes CIM
│   ├── run_benchmark.ps1               # Spuštění jednoho benchmark scénáře
│   ├── run_all_benchmarks.ps1          # Orchestrátor všech 5 scénářů + obnova gameSettings.cgs
│   └── generate_dashboard.ps1          # Generátor HTML dashboardu (pouze ze skutečných CSV)
├── colab/
│   └── CS1Turbo_Colab_Optimizer.ipynb  # Offline analýza a Pareto optimalizace v Google Colabu
└── benchmarks/
    ├── backup/                         # Zálohy gameSettings.cgs a AutoSave.crp (SHA256)
    └── CS1Turbo_Benchmark_Dashboard.html
```

## 3. Ovládání ve hře
- **`Ctrl + Shift + T`** – zobrazit/skrýt výkonnostní overlay
- **`Ctrl + Shift + Y`** – otevřít/zavřít ovládací panel (Profily, Target FPS, jednotlivé přepínače, zámky, Export JSON, spuštění benchmarku)
- **Options → CS1 Turbo** – základní nastavení, profily a reset Watchdogu

### Profily
- `Vanilla` – vše vypnuto, přesně obnoví původní herní hodnoty
- `MaximumQuality` – konzervativní optimalizace s minimální vizuální změnou
- `Balanced` – doporučený výchozí profil pro High kvalitu + RX 6500 XT
- `MaximumPerformance` – agresivnější LOD/stíny + volitelné dynamické rozlišení (85 %)
- `Custom` – jakákoli ruční kombinace

## 4. Frame Generation & Upscaling na RX 6500 XT
Tvoje RX 6500 XT (RDNA 2) podporuje oficiálně přímo v ovladači **AMD Software: Adrenalin Edition**:
1. **AMD Fluid Motion Frames (AFMF / AFMF 2):**
   - Vyžaduje **Exclusive Fullscreen** (u RX 6000 série nepodporuje Borderless!) a **VSync OFF**.
   - Aktivace: Adrenalin → Gaming → Cities: Skylines → *AMD Fluid Motion Frames*.
   - **Důležité:** AFMF pouze interpoluje obraz (zdvojnásobuje zobrazené FPS, např. 50 reálných → ~100 zobrazených). **Nezrychluje simulaci města** (`Sim ticks/s` v overlayi zůstává reálné).
2. **Radeon Super Resolution (RSR):**
   - Prostorový upscaler na úrovni ovladače (např. hra na 1600×900 → ostrých 1080p). Funguje také v Exclusive Fullscreen.
3. **Lossless Scaling (LSFG):**
   - Externí placený nástroj (Steam), alternativa pokud chceš Borderless režim.

## 5. Jak spustit automatizované benchmarky (reálná měření)
1. Spusť Steam a Cities: Skylines → **Content Manager → Mods** → zapni **`CS1 Turbo Performance Engine`** → hru zase ukonči.
2. V PowerShellu spusť (při běžícím Steamu):
```powershell
powershell -ExecutionPolicy Bypass -File "C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo\scripts\run_all_benchmarks.ps1" -UseSteamLaunch
```
Skript automaticky otestuje 5 scénářů (vždy 2 iterace × Paused + Active 1× na `AutoSave`), hlídá SHA256 savu, po skončení obnoví původní `gameSettings.cgs` a vygeneruje `benchmarks\CS1Turbo_Benchmark_Dashboard.html`.

## 6. Výsledky Iterace 1 (reálně naměřená data na `AutoSave`, ~7 000 obyv.)
| Scénář | Avg FPS (nejlepší běh) | Průměr všech běhů | Draw Calls | VRAM Ded / Shared |
|--------|------------------------|-------------------|------------|-------------------|
| `2_Vanilla_High` | **55.0 FPS** (`1% Low: 42.8`) | 51.3 FPS | 23 249 | 3 840 / 292 MB |
| `3_High_CS1Turbo_MaxQual` | **61.3 FPS** (`1% Low: 48.5`) | 54.6 FPS | 18 769 (−19 %) | 3 833 / 315 MB |
| `4_High_CS1Turbo_Balanced` | **62.9 FPS** (`1% Low: 50.6`) | 56.8 FPS | 18 318 (−21 %) | 3 843 / 398 MB |
| `5_High_CS1Turbo_Adaptive75` | **63.2 FPS** (`1% Low: 41.7`) | 59.3 FPS | 18 194 (−22 %) | 3 847 / 304 MB |

> `1_Vanilla_Low` dosáhl 240s timeoutu při studeném startu (3 ze 4 měření měla 45.7–58.0 FPS). V Iteraci 2 byl přidán **Visual Realism Engine** (`VisualEnhancer.cs` — realistické osvětlení, odstranění mléčné mlhy, kontrast stínů, bloom trim, vynucený Anisotropic Filtering, presety `Vanilla` / `Daylight` / `Golden` / `Nordic`), `FarClipTrim`, `Trees` layer cull, cap `VeryHigh -> High` shadow resolution, `TimeoutSec=300` a oprava pořadí `SetQualityLevel` + `SimulationPaused` v benchmarku.

## 7. Bezpečnost a odinstalace
- Originální herní soubory ani původní save soubory se neupravují.
- Každý modul má Watchdog (`SafetyGuard`) – po 3 po sobě jdoucích chybách se sám vypne a zapíše chybu do `CS1Turbo.log`.
- **Odinstalace:** smaž složku `%LOCALAPPDATA%\Colossal Order\Cities_Skylines\Addons\Mods\CS1Turbo` a případně `%LOCALAPPDATA%\Colossal Order\Cities_Skylines\CS1Turbo`.
