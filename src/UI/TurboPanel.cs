using System;
using CS1Turbo.Optimizations;
using UnityEngine;

namespace CS1Turbo.UI
{
    /// <summary>
    /// Interactive in-game control panel (Ctrl+Shift+Y).
    /// </summary>
    public class TurboPanel
    {
        public bool Visible = false;
        private Rect _windowRect = new Rect(345, 40, 420, 560);
        private Vector2 _scroll = Vector2.zero;
        private string _lastExportMsg = "";

        public void Draw(TurboConfig cfg, Profiler profiler, GpuOptimizer gpu, AdaptiveQualityEngine adaptive, DynamicResolution dynRes, BenchmarkRunner bench, Action applyChanges)
        {
            if (!Visible) return;
            _windowRect = GUI.Window(94821, _windowRect, delegate(int id)
            {
                DrawContents(cfg, profiler, gpu, adaptive, dynRes, bench, applyChanges);
            }, "CS1 Turbo Control Panel  (F10)");
        }

        private void DrawContents(TurboConfig cfg, Profiler profiler, GpuOptimizer gpu, AdaptiveQualityEngine adaptive, DynamicResolution dynRes, BenchmarkRunner bench, Action applyChanges)
        {
            _scroll = GUILayout.BeginScrollView(_scroll, GUILayout.Height(510));

            if (SafetyGuard.PreviousSessionUnclean)
                GUILayout.Label("WARNING: Previous session ended uncleanly (last: " + SafetyGuard.PreviousLastAction + "). Experimental patches auto-disabled.");
            bool newSafeMode = GUILayout.Toggle(cfg.SafeMode, "Safe Mode (disables experimental patches, restart)");
            if (newSafeMode != cfg.SafeMode)
            {
                cfg.SafeMode = newSafeMode;
                CS1TurboRuntime.ApplyAll();
                cfg.Save();
            }
            if (GUILayout.Button("Full Rollback to Vanilla")) CS1TurboRuntime.FullRollbackToVanilla();

            // Master & Overlay
            bool newEnabled = GUILayout.Toggle(cfg.Enabled, " Enable CS1 Turbo Engine");
            if (newEnabled != cfg.Enabled)
            {
                cfg.Enabled = newEnabled;
                applyChanges();
            }
            cfg.ShowOverlay = GUILayout.Toggle(cfg.ShowOverlay, " Show Performance Overlay (F9)");
            cfg.ShowCompactOverlay = GUILayout.Toggle(cfg.ShowCompactOverlay, " Compact Overlay Mode");
            bool newSuppress = GUILayout.Toggle(cfg.SuppressStartupPopups, " Suppress TM:PE & CSM Update Popups");
            if (newSuppress != cfg.SuppressStartupPopups) { cfg.SuppressStartupPopups = newSuppress; cfg.Save(); }

            GUILayout.Space(6);
            GUILayout.Label("--- Profiles ---");
            GUILayout.BeginHorizontal();
            if (GUILayout.Button("Vanilla")) { cfg.ApplyProfile(TurboProfile.Vanilla); adaptive.Reset(gpu, cfg, dynRes); applyChanges(); }
            if (GUILayout.Button("MaxQual")) { cfg.ApplyProfile(TurboProfile.MaximumQuality); adaptive.Reset(gpu, cfg, dynRes); applyChanges(); }
            if (GUILayout.Button("Balanced")) { cfg.ApplyProfile(TurboProfile.Balanced); adaptive.Reset(gpu, cfg, dynRes); applyChanges(); }
            if (GUILayout.Button("MaxPerf")) { cfg.ApplyProfile(TurboProfile.MaximumPerformance); adaptive.Reset(gpu, cfg, dynRes); applyChanges(); }
            GUILayout.EndHorizontal();

            GUILayout.Space(6);
            GUILayout.Label("Target FPS: " + cfg.TargetFps);
            GUILayout.BeginHorizontal();
            int[] presets = new int[] { 30, 60, 70, 80, 120 };
            for (int i = 0; i < presets.Length; i++)
            {
                if (GUILayout.Button(presets[i].ToString()))
                {
                    cfg.TargetFps = presets[i];
                    cfg.Save();
                }
            }
            GUILayout.EndHorizontal();
            cfg.TargetFps = Mathf.RoundToInt(GUILayout.HorizontalSlider(cfg.TargetFps, 24f, 144f));

            GUILayout.Space(6);
            GUILayout.Label("--- Adaptive Quality Engine ---");
            bool newAdp = GUILayout.Toggle(cfg.EnableAdaptiveQuality, " Enable Adaptive Quality (Status: " + adaptive.Status + ")");
            if (newAdp != cfg.EnableAdaptiveQuality) { cfg.EnableAdaptiveQuality = newAdp; applyChanges(); }

            GUILayout.Label("--- Optimization Toggles (Custom) ---");
            bool changed = false;
            bool b;
            b = GUILayout.Toggle(cfg.EnableSmartShadows, " Smart Camera-Height Shadows (Cascades: " + cfg.ShadowCascades + ")"); if (b != cfg.EnableSmartShadows) { cfg.EnableSmartShadows = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnableLayerCulling, " Spherical Layer Culling (Props/Citizens/Vehicles)"); if (b != cfg.EnableLayerCulling) { cfg.EnableLayerCulling = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnableLodTuning, " Prefab LOD Distance Tuning (High-preserving)"); if (b != cfg.EnableLodTuning) { cfg.EnableLodTuning = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnablePostFxTrim, " Trim Low-Value PostFX (TiltShift / Grain / SoftParticles)"); if (b != cfg.EnablePostFxTrim) { cfg.EnablePostFxTrim = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnablePcieUploadTuning, " Async Upload & Low-VRAM Buffer Tuning"); if (b != cfg.EnablePcieUploadTuning) { cfg.EnablePcieUploadTuning = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnableFarClipTrim, " Far Clip Trim (" + Mathf.RoundToInt(cfg.FarClipDistance) + "m)"); if (b != cfg.EnableFarClipTrim) { cfg.EnableFarClipTrim = b; changed = true; }
            b = GUILayout.Toggle(cfg.CapShadowResolutionHigh, " Cap VeryHigh ShadowRes -> High (saves VRAM)"); if (b != cfg.CapShadowResolutionHigh) { cfg.CapShadowResolutionHigh = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnableVramSaver, " VRAM Saver (Medium Mipmap — frees ~1 GB VRAM)"); if (b != cfg.EnableVramSaver) { cfg.EnableVramSaver = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnableHighProcessPriority, " CPU: High Process Priority"); if (b != cfg.EnableHighProcessPriority) { cfg.EnableHighProcessPriority = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnableCpuNameThrottle, " CPU: Throttle Street Name Updates (stationary cam)"); if (b != cfg.EnableCpuNameThrottle) { cfg.EnableCpuNameThrottle = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnableChirpThrottle, " CPU: Throttle ChirpPanel Poll (20 Hz)"); if (b != cfg.EnableChirpThrottle) { cfg.EnableChirpThrottle = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnableDynamicResolution, " Optional Dynamic Resolution (" + Mathf.RoundToInt(cfg.ResolutionScale * 100f) + "%)"); if (b != cfg.EnableDynamicResolution) { cfg.EnableDynamicResolution = b; changed = true; }
            if (cfg.EnableDynamicResolution)
            {
                float newScale = GUILayout.HorizontalSlider(cfg.ResolutionScale, 0.70f, 1.0f);
                if (Mathf.Abs(newScale - cfg.ResolutionScale) > 0.01f) { cfg.ResolutionScale = newScale; changed = true; }
            }

            GUILayout.Space(4);
            string visualLabel = (cfg.VisualPreset == VisualPreset.Vanilla) ? "Vanilla (Off)" : cfg.VisualPreset.ToString();
            GUILayout.Label("--- Visual Realism [" + visualLabel + "] (Off = Theme Mixer/Fog safe) ---");
            GUILayout.BeginHorizontal();
            if (GUILayout.Button("Vanilla")) { cfg.ApplyVisualPreset(VisualPreset.Vanilla); applyChanges(); }
            if (GUILayout.Button("Clean Cinema")) { cfg.ApplyVisualPreset(VisualPreset.RealisticDaylight); applyChanges(); }
            if (GUILayout.Button("Golden")) { cfg.ApplyVisualPreset(VisualPreset.GoldenHour); applyChanges(); }
            if (GUILayout.Button("Nordic")) { cfg.ApplyVisualPreset(VisualPreset.CrispNordic); applyChanges(); }
            GUILayout.EndHorizontal();
            bool vc = false;
            bool vToggle = false;
            b = GUILayout.Toggle(cfg.EnableRealisticLighting, " Clean Lighting (relative to vanilla)"); if (b != cfg.EnableRealisticLighting) { cfg.EnableRealisticLighting = b; vc = true; vToggle = true; }
            b = GUILayout.Toggle(cfg.EnableCleanFog, " Horizon Haze Only (remove milky fog)"); if (b != cfg.EnableCleanFog) { cfg.EnableCleanFog = b; vc = true; vToggle = true; }
            b = GUILayout.Toggle(cfg.EnableShadowBloomPolish, " Shadow Depth, Day/Night Bloom & Force Aniso"); if (b != cfg.EnableShadowBloomPolish) { cfg.EnableShadowBloomPolish = b; vc = true; vToggle = true; }
            if (vToggle)
            {
                bool anyOn = cfg.EnableRealisticLighting || cfg.EnableCleanFog || cfg.EnableShadowBloomPolish;
                if (anyOn && cfg.VisualPreset == VisualPreset.Vanilla)
                    cfg.VisualPreset = VisualPreset.RealisticDaylight;
                else if (!anyOn)
                    cfg.VisualPreset = VisualPreset.Vanilla;
                cfg.Save();
            }
            float f;
            GUILayout.Label("Exposure: " + Mathf.RoundToInt(cfg.VisualExposureMult * 100f) + "%");
            f = GUILayout.HorizontalSlider(cfg.VisualExposureMult, 0.45f, 1.30f);
            if (Mathf.Abs(f - cfg.VisualExposureMult) > 0.005f) { cfg.VisualExposureMult = f; vc = true; }
            GUILayout.Label("Sun Intensity: " + Mathf.RoundToInt(cfg.VisualSunMult * 100f) + "%");
            f = GUILayout.HorizontalSlider(cfg.VisualSunMult, 0.50f, 1.30f);
            if (Mathf.Abs(f - cfg.VisualSunMult) > 0.005f) { cfg.VisualSunMult = f; vc = true; }
            GUILayout.Label("Shadow Depth: " + Mathf.RoundToInt(cfg.VisualShadowStrength * 100f) + "%");
            f = GUILayout.HorizontalSlider(cfg.VisualShadowStrength, 0.40f, 1.00f);
            if (Mathf.Abs(f - cfg.VisualShadowStrength) > 0.005f) { cfg.VisualShadowStrength = f; vc = true; }
            GUILayout.Label("Horizon Fog: " + Mathf.RoundToInt(cfg.VisualFogScale * 100f) + "%");
            f = GUILayout.HorizontalSlider(cfg.VisualFogScale, 0.00f, 1.00f);
            if (Mathf.Abs(f - cfg.VisualFogScale) > 0.005f) { cfg.VisualFogScale = f; vc = true; }
            GUILayout.Label("Day Bloom (glare): " + cfg.VisualDayBloom.ToString("F2"));
            f = GUILayout.HorizontalSlider(cfg.VisualDayBloom, 0.00f, 0.35f);
            if (Mathf.Abs(f - cfg.VisualDayBloom) > 0.005f) { cfg.VisualDayBloom = f; vc = true; }
            GUILayout.Label("Night Bloom: " + cfg.VisualNightBloom.ToString("F2"));
            f = GUILayout.HorizontalSlider(cfg.VisualNightBloom, 0.00f, 0.45f);
            if (Mathf.Abs(f - cfg.VisualNightBloom) > 0.005f) { cfg.VisualNightBloom = f; vc = true; }
            if (vc && CS1TurboRuntime.Visual != null)
            {
                CS1TurboRuntime.Visual.Apply(cfg);
            }

            GUILayout.Space(4);
            GUILayout.Label("--- Mod Compatibility (hands-off when active) ---");
            bool compatChanged = false;
            b = GUILayout.Toggle(cfg.AutoDetectCompatMods, " Auto-detect Compatible Mods");
            if (b != cfg.AutoDetectCompatMods) { cfg.AutoDetectCompatMods = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatUlod, " ULOD Compat" + ((gpu != null && gpu.UlodDetected) ? " [detected]" : "") + " (keeps LOD/cull/shadowDist)");
            if (b != cfg.CompatUlod) { cfg.CompatUlod = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatThemeMixer, " Theme Mixer / Visual Mods Compat" + ((gpu != null && gpu.ThemeMixerDetected) ? " [detected]" : "") + " (keeps lighting/fog)");
            if (b != cfg.CompatThemeMixer) { cfg.CompatThemeMixer = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatDynamicResolution, " Dynamic Resolution Mod Compat" + ((gpu != null && gpu.DynamicResModDetected) ? " [detected]" : "") + " (no Turbo DynRes, panel = Ctrl+Shift+Y)");
            if (b != cfg.CompatDynamicResolution) { cfg.CompatDynamicResolution = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatMoreFps, " MOREFPS Compat" + ((gpu != null && gpu.MoreFpsDetected) ? " [detected]" : ""));
            if (b != cfg.CompatMoreFps) { cfg.CompatMoreFps = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatMcsb, " MultiCoreSimBoost Compat" + ((gpu != null && gpu.McsbDetected) ? " [detected]" : ""));
            if (b != cfg.CompatMcsb) { cfg.CompatMcsb = b; compatChanged = true; }
            if (compatChanged)
            {
                cfg.Save();
                applyChanges();
            }

            GUILayout.Space(4);
            GUILayout.Label("--- Phase A Optimizations (opt-in, off by default) ---");
            bool phaseAChanged = false;
            b = GUILayout.Toggle(cfg.EnableUiGcReduction, "UI Zero-Alloc GC Reduction (restart)");
            if (b != cfg.EnableUiGcReduction) { cfg.EnableUiGcReduction = b; phaseAChanged = true; }
            b = GUILayout.Toggle(cfg.EnableFastFrustumCull, "Fast Frustum Intersect [Experimental, MIT MOREFPS] (restart)");
            if (b != cfg.EnableFastFrustumCull) { cfg.EnableFastFrustumCull = b; phaseAChanged = true; }
            b = GUILayout.Toggle(cfg.EnableTreeAtlasThrottle, "Tree Atlas Redraw Deadzone (1 deg cam / 2 deg sun, restart)");
            if (b != cfg.EnableTreeAtlasThrottle) { cfg.EnableTreeAtlasThrottle = b; phaseAChanged = true; }
            b = GUILayout.Toggle(cfg.EnableBuildingPropsCache, "Building Props Cache [Experimental] (restart)");
            if (b != cfg.EnableBuildingPropsCache) { cfg.EnableBuildingPropsCache = b; phaseAChanged = true; }
            b = GUILayout.Toggle(cfg.EnableNetLaneCache, "Net Lane Prop/Tree Cache [Experimental] (restart)");
            if (b != cfg.EnableNetLaneCache) { cfg.EnableNetLaneCache = b; phaseAChanged = true; }
            b = GUILayout.Toggle(cfg.EnableNetNameOverlayCull, "Net Street-Name Overlay Cull [Experimental] (restart)");
            if (b != cfg.EnableNetNameOverlayCull) { cfg.EnableNetNameOverlayCull = b; phaseAChanged = true; }
            b = GUILayout.Toggle(cfg.EnableSelectiveShadowCaster, "Selective Shadow Caster [Experimental] (restart)");
            if (b != cfg.EnableSelectiveShadowCaster) { cfg.EnableSelectiveShadowCaster = b; phaseAChanged = true; }
            b = GUILayout.Toggle(cfg.EnableTreeInstancer, "GPU Tree Instancer [Experimental] (restart)");
            if (b != cfg.EnableTreeInstancer) { cfg.EnableTreeInstancer = b; phaseAChanged = true; }
            if (cfg.EnableTreeInstancer)
            {
                b = GUILayout.Toggle(cfg.EnableTreeInstancerAllSources, "  Include Building & Road Trees [Experimental] (restart)");
                if (b != cfg.EnableTreeInstancerAllSources) { cfg.EnableTreeInstancerAllSources = b; phaseAChanged = true; }
                b = GUILayout.Toggle(cfg.EnableTreeInstancerLod, "  Include Tree LOD Billboards (restart)");
                if (b != cfg.EnableTreeInstancerLod) { cfg.EnableTreeInstancerLod = b; phaseAChanged = true; }
            }
            b = GUILayout.Toggle(cfg.EnableVehicleLodInstancer, "GPU Vehicle LOD Instancer [Experimental] (restart)");
            if (b != cfg.EnableVehicleLodInstancer) { cfg.EnableVehicleLodInstancer = b; phaseAChanged = true; }
            b = GUILayout.Toggle(cfg.EnableBuildingLodInstancer, "GPU Building LOD Instancer [Experimental] (restart)");
            if (b != cfg.EnableBuildingLodInstancer) { cfg.EnableBuildingLodInstancer = b; phaseAChanged = true; }
            if (phaseAChanged)
            {
                cfg.Save();
                applyChanges();
            }

            GUILayout.Space(4);
            GUILayout.Label("--- Lock Settings (protect from Adaptive) ---");
            cfg.LockShadowQuality = GUILayout.Toggle(cfg.LockShadowQuality, " Lock Shadow Cascades / Quality");
            cfg.LockShadowDistance = GUILayout.Toggle(cfg.LockShadowDistance, " Lock Shadow Distance");
            cfg.LockLodBias = GUILayout.Toggle(cfg.LockLodBias, " Lock LOD Bias");
            cfg.LockResolutionScale = GUILayout.Toggle(cfg.LockResolutionScale, " Lock Resolution Scale");
            cfg.LockPostProcessing = GUILayout.Toggle(cfg.LockPostProcessing, " Lock Post-Processing");

            if (changed)
            {
                cfg.Profile = TurboProfile.Custom;
                applyChanges();
            }

            GUILayout.Space(6);
            GUILayout.Label("--- Diagnostics & Benchmark ---");
            ProfilerSnapshot s = profiler.Latest;
            GUILayout.Label("Bottleneck: " + s.Bottleneck);
            GUILayout.Label("Watchdog Tripped: " + SafetyGuard.GetTrippedSummary());
            if (cfg.BaselineAvgFps > 1f)
            {
                GUILayout.Label(string.Format("Baseline: {0:F1} FPS -> Now: {1:F1} FPS ({2:+0.0;-0.0})", cfg.BaselineAvgFps, s.AvgFps, s.AvgFps - cfg.BaselineAvgFps));
            }
            GUILayout.BeginHorizontal();
            if (GUILayout.Button("Set Baseline"))
            {
                cfg.BaselineAvgFps = s.AvgFps;
                cfg.BaselineOnePercentLow = s.OnePercentLowFps;
                cfg.BaselineLabel = cfg.Enabled ? cfg.Profile.ToString() : "Vanilla";
                cfg.Save();
            }
            if (GUILayout.Button("Export JSON"))
            {
                _lastExportMsg = profiler.ExportSnapshotJson(cfg.Enabled ? cfg.Profile.ToString() : "Vanilla");
            }
            if (GUILayout.Button(bench.IsRunning ? "Running..." : "Run Benchmark"))
            {
                if (!bench.IsRunning) bench.StartManual(cfg);
            }
            GUILayout.EndHorizontal();
            if (_lastExportMsg.Length > 0) GUILayout.Label("Exported: " + System.IO.Path.GetFileName(_lastExportMsg));

            if (GUILayout.Button("Save Config & Apply")) applyChanges();
            if (GUILayout.Button("Close")) Visible = false;

            GUILayout.EndScrollView();
            GUI.DragWindow(new Rect(0, 0, 10000, 22));
        }
    }
}
