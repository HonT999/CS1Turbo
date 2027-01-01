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
            bool dynResCompat = gpu != null && gpu.IsDynResCompatActive(cfg);
            _windowRect = GUI.Window(94821, _windowRect, delegate(int id)
            {
                DrawContents(cfg, profiler, gpu, adaptive, dynRes, bench, applyChanges);
            }, dynResCompat ? "CS1 Turbo Control Panel  (Ctrl+Shift+Y)" : "CS1 Turbo Control Panel  (F10 | Ctrl+Shift+Y)");
        }

        private void DrawContents(TurboConfig cfg, Profiler profiler, GpuOptimizer gpu, AdaptiveQualityEngine adaptive, DynamicResolution dynRes, BenchmarkRunner bench, Action applyChanges)
        {
            _scroll = GUILayout.BeginScrollView(_scroll, GUILayout.Height(510));
            bool dynResCompat = gpu != null && gpu.IsDynResCompatActive(cfg);

            if (SafetyGuard.PreviousSessionUnclean)
                GUILayout.Label("WARNING: Previous session ended uncleanly (last: " + SafetyGuard.PreviousLastAction + "). Experimental patches auto-disabled.");
            bool newSafeMode = GUILayout.Toggle(cfg.SafeMode, "Safe Mode (disables experimental patches, restart)");
            if (newSafeMode != cfg.SafeMode)
            {
                cfg.SafeMode = newSafeMode;
                CS1TurboRuntime.ApplyAll();
                cfg.Save();
            }
            if (CS1TurboRuntime.SafeModeLatched && !cfg.SafeMode)
                GUILayout.Label("Safe Mode stays active until restart.");
            if (GUILayout.Button("Full Rollback to Vanilla")) CS1TurboRuntime.FullRollbackToVanilla();

            // Master & Overlay
            bool newEnabled = GUILayout.Toggle(cfg.Enabled, " Enable CS1 Turbo Engine");
            if (newEnabled != cfg.Enabled)
            {
                cfg.Enabled = newEnabled;
                applyChanges();
            }
            bool showOverlay = GUILayout.Toggle(cfg.ShowOverlay, " Show Performance Overlay (F9)");
            if (showOverlay != cfg.ShowOverlay) { cfg.ShowOverlay = showOverlay; cfg.Save(); }
            bool compactOverlay = GUILayout.Toggle(cfg.ShowCompactOverlay, " Compact Overlay Mode");
            if (compactOverlay != cfg.ShowCompactOverlay) { cfg.ShowCompactOverlay = compactOverlay; cfg.Save(); }
            bool newSuppress = GUILayout.Toggle(cfg.SuppressStartupPopups, " Suppress TM:PE & CSM Update Popups");
            if (newSuppress != cfg.SuppressStartupPopups) { cfg.SuppressStartupPopups = newSuppress; cfg.Save(); }

            GUILayout.Space(6);
            GUILayout.Label("--- Profiles [Active: " + cfg.Profile.ToString() + "] ---");
            GUILayout.BeginHorizontal();
            if (GUILayout.Button(cfg.Profile == TurboProfile.Vanilla ? "*Vanilla" : "Vanilla")) CS1TurboRuntime.FullRollbackToVanilla();
            if (GUILayout.Button(cfg.Profile == TurboProfile.MaximumQuality ? "*MaxQual" : "MaxQual")) { cfg.ApplyProfile(TurboProfile.MaximumQuality); adaptive.Reset(gpu, cfg, dynRes); applyChanges(); }
            if (GUILayout.Button(cfg.Profile == TurboProfile.Balanced ? "*Balanced" : "Balanced")) { cfg.ApplyProfile(TurboProfile.Balanced); adaptive.Reset(gpu, cfg, dynRes); applyChanges(); }
            if (GUILayout.Button(cfg.Profile == TurboProfile.MaximumPerformance ? "*MaxPerf" : "MaxPerf")) { cfg.ApplyProfile(TurboProfile.MaximumPerformance); adaptive.Reset(gpu, cfg, dynRes); applyChanges(); }
            if (GUILayout.Button(cfg.Profile == TurboProfile.Custom ? "*Custom" : "Custom")) { cfg.ApplyProfile(TurboProfile.Custom); applyChanges(); }
            GUILayout.EndHorizontal();

            GUILayout.Space(6);
            GUILayout.Label("Target FPS: " + cfg.TargetFps);
            GUILayout.BeginHorizontal();
            int[] presets = new int[] { 30, 60, 70, 80, 120 };
            for (int i = 0; i < presets.Length; i++)
            {
                if (GUILayout.Button(presets[i].ToString()) && presets[i] != cfg.TargetFps)
                {
                    cfg.TargetFps = presets[i];
                    cfg.Save();
                }
            }
            GUILayout.EndHorizontal();
            int targetFps = Mathf.RoundToInt(GUILayout.HorizontalSlider(cfg.TargetFps, 24f, 144f));
            if (targetFps != cfg.TargetFps) { cfg.TargetFps = targetFps; cfg.Save(); }

            GUILayout.Space(6);
            GUILayout.Label("--- Adaptive Quality Engine ---");
            bool newAdp = GUILayout.Toggle(cfg.EnableAdaptiveQuality, " Enable Adaptive Quality (Status: " + adaptive.Status + ")");
            if (newAdp != cfg.EnableAdaptiveQuality)
            {
                cfg.EnableAdaptiveQuality = newAdp;
                if (cfg.Enabled) cfg.Profile = TurboProfile.Custom;
                cfg.Save();
                applyChanges();
            }

            GUILayout.Label("--- Optimization Toggles (Custom) ---");
            bool changed = false;
            bool b;
            float f;
            b = GUILayout.Toggle(cfg.EnableSmartShadows, " Smart Camera-Height Shadows"); if (b != cfg.EnableSmartShadows) { cfg.EnableSmartShadows = b; changed = true; }
            if (cfg.EnableSmartShadows)
            {
                if (gpu != null && gpu.IsShadowDistanceCompatActive(cfg) && !cfg.OverrideExternalShadows)
                    GUILayout.Label("  [Paused by Render It!/ACME/ULOD compat - enable Override below]");
                b = GUILayout.Toggle(cfg.OverrideExternalShadows, "  Override External Shadow Control (Render It! / ACME)");
                if (b != cfg.OverrideExternalShadows) { cfg.OverrideExternalShadows = b; changed = true; }
                GUILayout.Label("Shadow Distance (Close): " + Mathf.RoundToInt(cfg.ShadowBaseDistance) + "m");
                f = GUILayout.HorizontalSlider(cfg.ShadowBaseDistance, 120f, 2500f);
                if (f != cfg.ShadowBaseDistance)
                {
                    cfg.ShadowBaseDistance = f;
                    if (cfg.ShadowMaxZoomDistance < f) cfg.ShadowMaxZoomDistance = f;
                    changed = true;
                }
                GUILayout.Label("Shadow Distance (Zoomed Out): " + Mathf.RoundToInt(cfg.ShadowMaxZoomDistance) + "m");
                f = GUILayout.HorizontalSlider(cfg.ShadowMaxZoomDistance, 120f, 4000f);
                if (f != cfg.ShadowMaxZoomDistance)
                {
                    cfg.ShadowMaxZoomDistance = f;
                    if (cfg.ShadowBaseDistance > f) cfg.ShadowBaseDistance = f;
                    changed = true;
                }
                if (GUILayout.Button("Shadow Cascades: " + cfg.ShadowCascades))
                {
                    cfg.ShadowCascades = cfg.ShadowCascades == 1 ? 2 : (cfg.ShadowCascades == 2 ? 4 : 1);
                    changed = true;
                }
            }
            b = GUILayout.Toggle(cfg.EnableLayerCulling, " Spherical Layer Culling (Props/Citizens/Vehicles)"); if (b != cfg.EnableLayerCulling) { cfg.EnableLayerCulling = b; changed = true; }
            if (cfg.EnableLayerCulling)
            {
                GUILayout.Label("Prop Cull Distance: " + Mathf.RoundToInt(cfg.PropCullDistance) + "m");
                f = GUILayout.HorizontalSlider(cfg.PropCullDistance, 350f, 2000f);
                if (f != cfg.PropCullDistance) { cfg.PropCullDistance = f; changed = true; }
            }
            b = GUILayout.Toggle(cfg.EnableLodTuning, " Prefab LOD Distance Tuning (High-preserving)"); if (b != cfg.EnableLodTuning) { cfg.EnableLodTuning = b; changed = true; }
            if (cfg.EnableLodTuning)
            {
                GUILayout.Label("Prop LOD Multiplier: " + cfg.PropLodMultiplier.ToString("F2"));
                f = GUILayout.HorizontalSlider(cfg.PropLodMultiplier, 0.40f, 2.00f);
                if (f != cfg.PropLodMultiplier) { cfg.PropLodMultiplier = f; changed = true; }
                GUILayout.Label("Prop Max Distance Multiplier: " + cfg.PropMaxDistanceMultiplier.ToString("F2"));
                f = GUILayout.HorizontalSlider(cfg.PropMaxDistanceMultiplier, 0.65f, 2.00f);
                if (f != cfg.PropMaxDistanceMultiplier) { cfg.PropMaxDistanceMultiplier = f; changed = true; }
            }
            b = GUILayout.Toggle(cfg.EnablePostFxTrim, " Trim Low-Value PostFX (TiltShift / Grain / SoftParticles)"); if (b != cfg.EnablePostFxTrim) { cfg.EnablePostFxTrim = b; changed = true; }
            if (cfg.EnablePostFxTrim)
            {
                b = GUILayout.Toggle(cfg.DisableTiltShift, " Disable Tilt Shift"); if (b != cfg.DisableTiltShift) { cfg.DisableTiltShift = b; changed = true; }
                b = GUILayout.Toggle(cfg.DisableFilmGrain, " Disable Film Grain"); if (b != cfg.DisableFilmGrain) { cfg.DisableFilmGrain = b; changed = true; }
                b = GUILayout.Toggle(cfg.DisableSoftParticles, " Disable Soft Particles"); if (b != cfg.DisableSoftParticles) { cfg.DisableSoftParticles = b; changed = true; }
            }
            b = GUILayout.Toggle(cfg.EnablePcieUploadTuning, " Async Upload & Low-VRAM Buffer Tuning"); if (b != cfg.EnablePcieUploadTuning) { cfg.EnablePcieUploadTuning = b; changed = true; }
            if (cfg.EnablePcieUploadTuning)
            {
                if (GUILayout.Button("  Max Queued Frames: " + cfg.MaxQueuedFrames + " (0..3)"))
                {
                    cfg.MaxQueuedFrames = (cfg.MaxQueuedFrames + 1) % 4;
                    changed = true;
                }
            }
            b = GUILayout.Toggle(cfg.EnableFarClipTrim, " Far Clip Trim (" + Mathf.RoundToInt(cfg.FarClipDistance) + "m)"); if (b != cfg.EnableFarClipTrim) { cfg.EnableFarClipTrim = b; changed = true; }
            if (cfg.EnableFarClipTrim)
            {
                f = GUILayout.HorizontalSlider(cfg.FarClipDistance, 2500f, 16000f);
                if (f != cfg.FarClipDistance) { cfg.FarClipDistance = f; changed = true; }
            }
            b = GUILayout.Toggle(cfg.EnablePixelLightTuning, " Pixel Light Tuning"); if (b != cfg.EnablePixelLightTuning) { cfg.EnablePixelLightTuning = b; changed = true; }
            if (cfg.EnablePixelLightTuning)
            {
                GUILayout.Label("Pixel Lights: " + cfg.PixelLightCount);
                int pixelLights = Mathf.RoundToInt(GUILayout.HorizontalSlider(cfg.PixelLightCount, 0f, 8f));
                if (pixelLights != cfg.PixelLightCount) { cfg.PixelLightCount = pixelLights; changed = true; }
            }
            b = GUILayout.Toggle(cfg.DisableRealtimeReflectionProbes, " Disable Realtime Reflection Probes"); if (b != cfg.DisableRealtimeReflectionProbes) { cfg.DisableRealtimeReflectionProbes = b; changed = true; }
            b = GUILayout.Toggle(cfg.DisableSoftVegetation, " Disable Soft Vegetation"); if (b != cfg.DisableSoftVegetation) { cfg.DisableSoftVegetation = b; changed = true; }
            b = GUILayout.Toggle(cfg.CapShadowResolutionHigh, " Cap VeryHigh ShadowRes -> High (saves VRAM)"); if (b != cfg.CapShadowResolutionHigh) { cfg.CapShadowResolutionHigh = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnableVramSaver, " VRAM Saver [opt-in] (Medium mipmap)"); if (b != cfg.EnableVramSaver) { cfg.EnableVramSaver = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnableHighProcessPriority, " CPU: High Process Priority [opt-in]"); if (b != cfg.EnableHighProcessPriority) { cfg.EnableHighProcessPriority = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnableCpuNameThrottle, " CPU: Throttle Street Name Updates (stationary cam)"); if (b != cfg.EnableCpuNameThrottle) { cfg.EnableCpuNameThrottle = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnableChirpThrottle, " CPU: Throttle ChirpPanel Poll (20 Hz)"); if (b != cfg.EnableChirpThrottle) { cfg.EnableChirpThrottle = b; changed = true; }
            b = GUILayout.Toggle(cfg.EnableSceneTransitionGc, " Scene Transition GC"); if (b != cfg.EnableSceneTransitionGc) { cfg.EnableSceneTransitionGc = b; changed = true; }
            bool guiEnabled = GUI.enabled;
            GUI.enabled = guiEnabled && !dynResCompat;
            b = GUILayout.Toggle(cfg.EnableDynamicResolution, " Dynamic Resolution [opt-in] (" + Mathf.RoundToInt(cfg.ResolutionScale * 100f) + "%)" + (dynResCompat ? " [disabled: external mod active]" : ""));
            if (!dynResCompat && b != cfg.EnableDynamicResolution) { cfg.EnableDynamicResolution = b; changed = true; }
            GUI.enabled = guiEnabled;
            if (cfg.EnableDynamicResolution && !dynResCompat)
            {
                f = GUILayout.HorizontalSlider(cfg.ResolutionScale, 0.70f, 1.0f);
                if (f != cfg.ResolutionScale) { cfg.ResolutionScale = f; changed = true; }
            }
            if (changed)
            {
                cfg.Profile = TurboProfile.Custom;
                cfg.Save();
                applyChanges();
            }

            GUILayout.Space(4);
            string visualLabel = (cfg.VisualPreset == VisualPreset.Vanilla) ? "Vanilla (Off)" : cfg.VisualPreset.ToString();
            GUILayout.Label("--- Visual Realism [" + visualLabel + "] (Off = Theme Mixer/Fog safe) ---");
            bool lightingCompat = gpu != null && gpu.IsThemeMixerCompatActive(cfg);
            if (lightingCompat) GUILayout.Label("[hands-off: external lighting mod active]");
            GUI.enabled = guiEnabled && !lightingCompat;
            GUILayout.BeginHorizontal();
            if (GUILayout.Button("Vanilla")) { cfg.ApplyVisualPreset(VisualPreset.Vanilla); cfg.Save(); applyChanges(); }
            if (GUILayout.Button("Clean Cinema")) { cfg.ApplyVisualPreset(VisualPreset.RealisticDaylight); cfg.Save(); applyChanges(); }
            if (GUILayout.Button("Golden")) { cfg.ApplyVisualPreset(VisualPreset.GoldenHour); cfg.Save(); applyChanges(); }
            if (GUILayout.Button("Nordic")) { cfg.ApplyVisualPreset(VisualPreset.CrispNordic); cfg.Save(); applyChanges(); }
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
            }
            if (cfg.VisualPreset == VisualPreset.Vanilla)
                GUILayout.Label("(Select a preset or toggle below to activate)");
            GUILayout.Label("Exposure: " + Mathf.RoundToInt(cfg.VisualExposureMult * 100f) + "%");
            f = GUILayout.HorizontalSlider(cfg.VisualExposureMult, 0.45f, 1.30f);
            if (f != cfg.VisualExposureMult) { cfg.VisualExposureMult = f; vc = true; }
            GUILayout.Label("Sun Intensity: " + Mathf.RoundToInt(cfg.VisualSunMult * 100f) + "%");
            f = GUILayout.HorizontalSlider(cfg.VisualSunMult, 0.50f, 1.30f);
            if (f != cfg.VisualSunMult) { cfg.VisualSunMult = f; vc = true; }
            GUILayout.Label("Shadow Depth: " + Mathf.RoundToInt(cfg.VisualShadowStrength * 100f) + "%");
            f = GUILayout.HorizontalSlider(cfg.VisualShadowStrength, 0.40f, 1.00f);
            if (f != cfg.VisualShadowStrength) { cfg.VisualShadowStrength = f; vc = true; }
            GUILayout.Label("Horizon Fog: " + Mathf.RoundToInt(cfg.VisualFogScale * 100f) + "%");
            f = GUILayout.HorizontalSlider(cfg.VisualFogScale, 0.00f, 1.00f);
            if (f != cfg.VisualFogScale) { cfg.VisualFogScale = f; vc = true; }
            GUILayout.Label("Day Bloom (glare): " + cfg.VisualDayBloom.ToString("F2"));
            f = GUILayout.HorizontalSlider(cfg.VisualDayBloom, 0.00f, 0.35f);
            if (f != cfg.VisualDayBloom) { cfg.VisualDayBloom = f; vc = true; }
            GUILayout.Label("Night Bloom: " + cfg.VisualNightBloom.ToString("F2"));
            f = GUILayout.HorizontalSlider(cfg.VisualNightBloom, 0.00f, 0.45f);
            if (f != cfg.VisualNightBloom) { cfg.VisualNightBloom = f; vc = true; }
            GUI.enabled = guiEnabled;
            if (vc)
            {
                cfg.Save();
                if (CS1TurboRuntime.Visual != null) CS1TurboRuntime.Visual.Apply(cfg);
            }

            GUILayout.Space(4);
            GUILayout.Label("--- Mod Compatibility (hands-off when active) ---");
            if (gpu != null) GUILayout.Label(gpu.GetOwnershipSummary(cfg));
            GUILayout.Label("FPS Booster: " + ((gpu != null && gpu.FpsBoosterDetected) ? "[detected - compatible]" : "not detected"));
            bool compatChanged = false;
            bool detectedMods = gpu != null && (gpu.RenderItDetected || gpu.RenderItPlusDetected || gpu.VisibilityControlDetected || gpu.PropControlDetected || gpu.UlodDetected || gpu.ThemeMixerDetected || gpu.LightAndShadeDetected || gpu.AcmeDetected || gpu.DynamicResModDetected || gpu.MoreFpsDetected || gpu.McsbDetected || gpu.FpsBoosterDetected);
            string detTag = cfg.AutoDetectCompatMods ? " [detected - auto]" : " [detected]";
            b = GUILayout.Toggle(cfg.AutoDetectCompatMods, " Auto-detect Compatible Mods" + (detectedMods ? " [detected]" : ""));
            if (b != cfg.AutoDetectCompatMods) { cfg.AutoDetectCompatMods = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatRenderIt, " Render It! / Render It! Plus Compat" + ((gpu != null && (gpu.RenderItDetected || gpu.RenderItPlusDetected)) ? detTag : ""));
            if (b != cfg.CompatRenderIt) { cfg.CompatRenderIt = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatVisibilityControl, " Visibility Control Compat" + ((gpu != null && gpu.VisibilityControlDetected) ? detTag : ""));
            if (b != cfg.CompatVisibilityControl) { cfg.CompatVisibilityControl = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatPropControl, " Prop Control Compat" + ((gpu != null && gpu.PropControlDetected) ? detTag : ""));
            if (b != cfg.CompatPropControl) { cfg.CompatPropControl = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatUlod, " ULOD / Updated Compat" + ((gpu != null && gpu.UlodDetected) ? detTag : ""));
            if (b != cfg.CompatUlod) { cfg.CompatUlod = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatThemeMixer, " Theme Mixer Compat" + ((gpu != null && gpu.ThemeMixerDetected) ? detTag : ""));
            if (b != cfg.CompatThemeMixer) { cfg.CompatThemeMixer = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatLightAndShade, " Light and Shade Compat" + ((gpu != null && gpu.LightAndShadeDetected) ? detTag : ""));
            if (b != cfg.CompatLightAndShade) { cfg.CompatLightAndShade = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatAcme, " ACME Camera Mod Compat" + ((gpu != null && gpu.AcmeDetected) ? detTag : "") + " (keeps draw/shadow dist)");
            if (b != cfg.CompatAcme) { cfg.CompatAcme = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatDynamicResolution, " Dynamic Resolution Mod Compat" + ((gpu != null && (gpu.DynamicResModDetected || gpu.RenderItPlusDetected)) ? detTag : ""));
            if (b != cfg.CompatDynamicResolution) { cfg.CompatDynamicResolution = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatMoreFps, " MOREFPS Compat" + ((gpu != null && gpu.MoreFpsDetected) ? detTag : ""));
            if (b != cfg.CompatMoreFps) { cfg.CompatMoreFps = b; compatChanged = true; }
            b = GUILayout.Toggle(cfg.CompatMcsb, " MultiCoreSimBoost Compat" + ((gpu != null && gpu.McsbDetected) ? detTag : ""));
            if (b != cfg.CompatMcsb) { cfg.CompatMcsb = b; compatChanged = true; }
            if (compatChanged)
            {
                cfg.Save();
                applyChanges();
            }

            GUILayout.Space(4);
            GUILayout.Label("--- Phase A & v1.3 Experimental Optimizations (opt-in, off by default) ---");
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
            b = GUILayout.Toggle(cfg.EnableBuildingDuplicateLodCull, "Skip Duplicate Distant Building LODs [Experimental, MIT MOREFPS] (restart)");
            if (b != cfg.EnableBuildingDuplicateLodCull) { cfg.EnableBuildingDuplicateLodCull = b; phaseAChanged = true; }
            b = GUILayout.Toggle(cfg.EnableRenderGroupRebuildPacer, "RenderGroup Chunk Rebuild Pacing [Experimental] (restart)");
            if (b != cfg.EnableRenderGroupRebuildPacer) { cfg.EnableRenderGroupRebuildPacer = b; phaseAChanged = true; }
            if (cfg.EnableRenderGroupRebuildPacer)
            {
                GUILayout.Label("  Rebuild Budget: " + cfg.RebuildBudgetMs.ToString("F1") + " ms");
                f = GUILayout.HorizontalSlider(cfg.RebuildBudgetMs, 1.0f, 16.0f);
                if (f != cfg.RebuildBudgetMs) { cfg.RebuildBudgetMs = f; phaseAChanged = true; }
            }
            if (phaseAChanged)
            {
                cfg.Save();
                applyChanges();
            }

            GUILayout.Space(4);
            GUILayout.Label("--- Adaptive Quality Locks (stop Adaptive from changing) ---");
            bool locksChanged = false;
            b = GUILayout.Toggle(cfg.LockShadowQuality, " Lock Shadow Cascades / Quality"); if (b != cfg.LockShadowQuality) { cfg.LockShadowQuality = b; locksChanged = true; }
            b = GUILayout.Toggle(cfg.LockShadowDistance, " Lock Shadow Distance"); if (b != cfg.LockShadowDistance) { cfg.LockShadowDistance = b; locksChanged = true; }
            b = GUILayout.Toggle(cfg.LockLodBias, " Lock LOD Bias"); if (b != cfg.LockLodBias) { cfg.LockLodBias = b; locksChanged = true; }
            b = GUILayout.Toggle(cfg.LockResolutionScale, " Lock Resolution Scale"); if (b != cfg.LockResolutionScale) { cfg.LockResolutionScale = b; locksChanged = true; }
            b = GUILayout.Toggle(cfg.LockPostProcessing, " Lock Post-Processing"); if (b != cfg.LockPostProcessing) { cfg.LockPostProcessing = b; locksChanged = true; }
            if (locksChanged)
            {
                cfg.Save();
                applyChanges();
            }

            GUILayout.Space(6);
            GUILayout.Label("--- Diagnostics & Benchmark ---");
            ProfilerSnapshot s = profiler.Latest;
            GUILayout.Label("Bottleneck: " + s.Bottleneck);
            GUILayout.Label("Watchdog Tripped: " + SafetyGuard.GetTrippedSummary());
            if (gpu != null && gpu.CompatDetection != null && gpu.CompatDetection.WatchItDetected)
                GUILayout.Label("GC Tip: Watch It! detected (can add ~1-2 MB/s UI alloc churn).");
            else if (s.GcAllocKBPerSec > 4000f)
                GUILayout.Label("GC Alloc: " + (s.GcAllocKBPerSec / 1024f).ToString("F1") + " MB/s (high churn increases Boehm STW pauses)");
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
