# Third-Party Notices

This mod bundles, adapts, or interacts with the following third-party open-source software:

## CitiesHarmony.API (`CitiesHarmony.API.dll`)
- **Author:** boformer and CitiesHarmony contributors
- **License:** MIT License (`Copyright (c) 2020 boformer`)
- **Repository:** https://github.com/boformer/CitiesHarmony
- **Distribution:** Bundled alongside `CS1Turbo.dll`.

> MIT License
>
> Copyright (c) 2020 boformer
>
> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the "Software"), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all
> copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
> SOFTWARE.

## Harmony (`0Harmony` / `CitiesHarmony.Harmony.dll`)
- **Author:** Andreas Pardeike (`Copyright (c) 2017 Andreas Pardeike`)
- **License:** MIT License
- **Repository:** https://github.com/pardeike/Harmony
- **Distribution:** Not bundled directly in CS1 Turbo; required as a Steam Workshop dependency (ID `2040656402`).

## MOREFPS (`Source/Inquadratura.cs` & `Source/Culling.cs` `Doppi` rev 29)
- **Author:** Andrea Ghirardi
- **License:** MIT License (`Copyright (c) 2026 Andrea Ghirardi`)
- **Repository:** https://github.com/AndreaGhirardi83/MOREFPS (commit `29a0d67`)
- **Usage:** CS1 Turbo's optional `FastFrustumCull.cs` adapts the prepared camera-plane intersection algorithm from `Source/Inquadratura.cs`. CS1 Turbo's optional `BuildingDuplicateLodCull.cs` adapts the 4-hook duplicate distant building LOD suppression (`Doppi`, rev 29) from `Source/Culling.cs` and `Source/Patch.cs`, with additional Harmony priority coordination, `MegaRenderGroup` readiness checks, and zero-alloc scalar bounds math.

> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the "Software"), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all
> copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
> SOFTWARE.

## TransferManagerCE (`Source/TransferManagerCE 3.0/Common/FastList.cs`)
- **Author:** pcfantasy (TransferManagerCE); original gist by Yuri Tikhomirov @ VRARLab
- **License:** MIT License (`Copyright (c) 2019 pcfantasy`; original gist `(c) 2015 Yuri Tikhomirov @ VRARLab`)
- **Repository:** https://github.com/Sleepy334/TransferManagerCE (commit `cbcbdb0`)
- **Usage:** CS1 Turbo's `src/Collections/TurboFastList.cs` adapts `FastList<T>` (cached reference-type enumerator avoiding Mono 2.x `List<T>.Enumerator` boxing in single-thread `foreach` loops, with C# 3.0 compatibility and safe nested-iteration fallback).

## LightAndShadeCS1 (MIT C# Lifecycle Pattern Only)
- **Author:** ant8163
- **License:** MIT License (`Copyright (c) 2026 ant8163`)
- **Repository:** https://github.com/atianthony12/LightAndShadeCS1 (commit `c5e575f`)
- **Usage:** CS1 Turbo's `src/Rendering/RenderLoop.cs` draws clean-room architectural inspiration from `RealLight/Performance/RenderLoop.cs` and `PerfController.cs` (centralized render-loop framing and lifecycle teardown coordination), adapted to hook `RenderManager.UpdateColorMap` / `LightSystem.EndRendering` for `FPS Booster` compatibility. No shader bundles (`RealLight/Resources`) and no `GameLight.cs` code are copied or included.

> *MIT License Terms:* All MIT-licensed components listed above (`CitiesHarmony.API`, `MOREFPS`, `TransferManagerCE`, and `LightAndShadeCS1` architectural pattern) are governed by the full MIT License permission text reproduced in `LICENSE` (and in `CitiesHarmony.API` / `MOREFPS` above).

## MultiCoreSimulationBoost (Clean-Room Compatibility Notice)
- **Author:** NerdTV4K
- **License:** Source-Available, All Rights Reserved (no source code copied or redistributed).
- **Repository:** https://github.com/NerdTv4K/MultiCoreSimulationBoost (Workshop ID `3850568136`).
- **Usage:** No source code from MultiCoreSimulationBoost is included in CS1 Turbo. Features addressing similar vanilla CS1/Unity bottlenecks (UI GC reduction, tree atlas redraw deadzone) are independently implemented from vanilla game assembly behavior and include automatic compatibility detection.

## Clean-Room Shader Bundles (`assets/bundles/cs1turbo-*-win.bundle`)
- **Provenance:** The embedded DirectX 11 shader bundles (`cs1turbo-trees-win.bundle`, `cs1turbo-vehicles-win.bundle`, `cs1turbo-buildings-win.bundle`) are compiled from original clean-room shader sources in `unity-lab/Assets/Shaders/` using Unity `5.6.7f1` Editor. No proprietary Colossal Order Ltd., vanilla game, `LightAndShadeCS1/RealLight/Resources`, `LSM-Revisited`, or `NerdTv4K` shader/source code is included.

## Trademark Notice
*Cities: Skylines* is a registered trademark of Paradox Interactive AB / Colossal Order Ltd.
*Unity* is a trademark or registered trademark of Unity Technologies or its affiliates.
CS1 Turbo is an independent, unofficial community modification and is not affiliated with or endorsed by Paradox Interactive, Colossal Order, or Unity Technologies.
