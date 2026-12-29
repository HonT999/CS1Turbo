# CS1 Turbo v1.3 — Izolovaná Unity 5.6.7f1 Laboratoř (Clean-Room Shaders & GPU Instancing)

Tento projekt slouží **výhradně** pro izolované testování kompilace čistých (clean-room) shaderů, tvorby `AssetBundle` pro **Direct3D 11** a porovnání 4 způsobů vykreslování `2 048` instancí v **Unity `5.6.7f1`** (stejná verze enginu jako Cities: Skylines):

1. `Classic_DrawMesh` — `2 048` samostatných `Graphics.DrawMesh` volání (baseline).
2. `VanillaStyle_Batch16` — `128` volání se sloučeným 16-kopiovým meshem (`_BatchLocations[16]` / `_BatchScales[16]` / `_BatchColors[16]`).
3. `GPU_DrawMeshInstanced` — `3` volání (`1023 + 1023 + 2`) pomocí `#pragma multi_compile_instancing` a Unity 5.6 `UNITY_ACCESS_INSTANCED_PROP(_Color)`.
4. `GPU_DrawMeshInstancedIndirect` — `1` volání pomocí `StructuredBuffer` + `SV_InstanceID` + `ComputeBufferType.IndirectArguments`.

Testy běží **v obou rendering pathech**:
- `RenderingPath.DeferredLighting` (Legacy Deferred — `PrePassBase` + `PrePassFinal` + `ShadowCaster`, odpovídá CS1),
- `RenderingPath.Forward` (`ForwardBase` + `ShadowCaster`).

## Důležité upozornění

- **Žádný kód ani shadery nejsou kopírovány** z Cities: Skylines ani `LightAndShadeCS1`.
- Výsledky v izolované syntetické scéně ověřují podporu na **RX 6500 XT**, pixelovou paritu, stíny, AssetBundle loading a redukci submit příkazů — **nejsou automatickým důkazem výkonnostního zisku přímo ve hře**.
- Nezasahuje do instalace Cities: Skylines ani stabilní CS1 Turbo `v1.2.3`.

## Aktivace licence a spuštění

Oficiální Unity Personal licenci nelze pro Unity `5.6` aktivovat přes starý manuální web portál (`license.unity3d.com/manual`); je nutné ji aktivovat oficiálně přes **Unity Hub** (přihlášení k free Unity ID → *Preferences → Licenses → Add → Get a free personal license*) a poté spustit:

```powershell
Set-Location -LiteralPath 'C:\Users\orand\.gemini\antigravity\scratch\CS1Turbo'
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\SetupUnity567Lab.ps1 -Install
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\SetupUnity567Lab.ps1 -BuildAndRun
```

*(Parametr `-Install` vyžaduje elevated PowerShell, pokud instalátor vyžaduje oprávnění správce.)*
