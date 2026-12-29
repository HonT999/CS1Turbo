using System;
using System.IO;
using System.Xml.Serialization;
using CS1Turbo.Optimizations;

namespace CS1Turbo
{
    public enum TurboProfile
    {
        Vanilla = 0,
        MaximumQuality = 1,
        Balanced = 2,
        MaximumPerformance = 3,
        Custom = 4
    }

    [Serializable]
    public class TurboConfig
    {
        public bool Enabled = true;
        public bool SafeMode = false;
        public TurboProfile Profile = TurboProfile.Balanced;
        public bool ShowOverlay = true;
        public bool ShowCompactOverlay = false;

        // Target & Adaptive Quality
        public int TargetFps = 75;
        public bool EnableAdaptiveQuality = false;
        public float AdaptiveDowngradeMargin = 4.0f;
        public float AdaptiveUpgradeMargin = 6.0f;
        public float AdaptiveDowngradeDelaySec = 2.0f;
        public float AdaptiveUpgradeDelaySec = 5.0f;

        // Setting locks
        public bool LockShadowQuality = false;
        public bool LockShadowDistance = false;
        public bool LockLodBias = false;
        public bool LockResolutionScale = false;
        public bool LockPostProcessing = false;

        // CPU Optimizations (complementary to FPS Booster)
        public bool EnableCpuNameThrottle = true;
        public float NameUpdateIntervalSec = 0.25f;
        public bool EnableChirpThrottle = true;
        public bool EnableSceneTransitionGc = true;
        public bool EnableHighProcessPriority = false;

        // GPU Optimizations (RX 6500 XT 4 GB VRAM + PCIe 3.0 x4)
        public bool EnableSmartShadows = true;
        public float ShadowBaseDistance = 550f;
        public float ShadowMaxZoomDistance = 1100f;
        public int ShadowCascades = 2;
        public float ShadowCascade2Split = 0.28f;
        public bool EnableLayerCulling = true;
        public float PropCullDistance = 550f;
        public float CitizenCullDistance = 240f;
        public float VehicleCullDistance = 900f;
        public bool EnableLodTuning = true;
        public bool AutoDetectCompatMods = true;
        public bool CompatUlod = false;
        public bool CompatThemeMixer = false;
        public bool CompatDynamicResolution = false;
        public bool CompatMoreFps = false;
        public bool CompatMcsb = false;

        // Phase A opt-ins and Safe Mode survive non-Vanilla profiles. SSC resets on every preset.
        public bool EnableUiGcReduction = false;
        public bool EnableFastFrustumCull = false;
        public bool EnableTreeAtlasThrottle = false;
        public bool EnableSelectiveShadowCaster = false;
        public bool EnableBuildingPropsCache = false;
        public bool EnableNetLaneCache = false;
        public bool EnableNetNameOverlayCull = false;
        public bool EnableTreeInstancer = false;
        public bool EnableTreeInstancerAllSources = false;
        public bool EnableTreeInstancerLod = true;
        public bool EnableVehicleLodInstancer = false;
        public bool EnableBuildingLodInstancer = false;
        public float BuildingLodMultiplier = 0.85f;
        public float TreeLodMultiplier = 0.78f;
        public float PropLodMultiplier = 0.65f;
        public float VehicleLodMultiplier = 0.75f;
        public float UnityLodBias = 1.4f;
        public bool EnablePostFxTrim = true;
        public bool DisableTiltShift = true;
        public bool DisableFilmGrain = true;
        public bool DisableSoftParticles = true;
        public bool EnablePcieUploadTuning = true;
        public int AsyncUploadBufferSizeMB = 16;
        public int AsyncUploadTimeSliceMs = 2;
        public int MaxQueuedFrames = 2;

        // Iteration 2 GPU / VRAM tuning (RX 6500 XT 4 GB VRAM + PCIe 3.0 x4)
        public bool EnableFarClipTrim = true;
        public float FarClipDistance = 6000f;
        public float TreeCullDistance = 1800f;
        public int PixelLightCount = 2;
        public bool CapShadowResolutionHigh = true;
        public bool EnableVramSaver = true;

        // Visual Realism Engine (Daylight Classic / Relight / Lumina inspired, ~0% FPS cost, opt-in)
        public VisualPreset VisualPreset = VisualPreset.Vanilla;
        public bool EnableRealisticLighting = false;
        public bool EnableCleanFog = false;
        public bool EnableShadowBloomPolish = false;
        public float VisualExposureMult = 0.92f;
        public float VisualSunMult = 0.95f;
        public float VisualShadowStrength = 0.72f;
        public float VisualFogScale = 0.22f;
        public float VisualDayBloom = 0.02f;
        public float VisualNightBloom = 0.16f;

        // Optional Dynamic Resolution (Unity 5.6 RenderTexture scaler)
        public bool EnableDynamicResolution = false;
        public float ResolutionScale = 1.0f;
        public float MinResolutionScale = 0.78f;

        // Profiling / Export / Cleanups
        public bool EnableDrawCallProfiler = true;
        public float TelemetryPollIntervalSec = 1.0f;
        public bool ExportFrameTimesInBenchmark = true;
        public bool SuppressStartupPopups = false;

        // Baseline comparison snapshot
        public float BaselineAvgFps = 0f;
        public float BaselineOnePercentLow = 0f;
        public string BaselineLabel = "";

        public static string ConfigPath
        {
            get { return Path.Combine(SafetyGuard.DataDir, "CS1Turbo_Config.xml"); }
        }

        public static TurboConfig Load()
        {
            try
            {
                if (File.Exists(ConfigPath))
                {
                    XmlSerializer ser = new XmlSerializer(typeof(TurboConfig));
                    using (FileStream fs = File.OpenRead(ConfigPath))
                    {
                        TurboConfig cfg = (TurboConfig)ser.Deserialize(fs);
                        cfg.Clamp();
                        return cfg;
                    }
                }
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("Config.Load", ex);
            }
            TurboConfig def = new TurboConfig();
            def.ApplyProfile(TurboProfile.Balanced);
            def.Save();
            return def;
        }

        public void Save()
        {
            try
            {
                Clamp();
                XmlSerializer ser = new XmlSerializer(typeof(TurboConfig));
                using (FileStream fs = File.Create(ConfigPath))
                {
                    ser.Serialize(fs, this);
                }
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("Config.Save", ex);
            }
        }

        public void Clamp()
        {
            if (TargetFps < 20) TargetFps = 20;
            if (TargetFps > 240) TargetFps = 240;
            if (ShadowBaseDistance < 120f) ShadowBaseDistance = 120f;
            if (ShadowBaseDistance > 2500f) ShadowBaseDistance = 2500f;
            if (ShadowMaxZoomDistance < ShadowBaseDistance) ShadowMaxZoomDistance = ShadowBaseDistance;
            if (ShadowMaxZoomDistance > 4000f) ShadowMaxZoomDistance = 4000f;
            if (ShadowCascades != 1 && ShadowCascades != 2 && ShadowCascades != 4) ShadowCascades = 2;
            if (ShadowCascade2Split < 0.08f) ShadowCascade2Split = 0.08f;
            if (ShadowCascade2Split > 0.6f) ShadowCascade2Split = 0.6f;
            if (BuildingLodMultiplier < 0.4f) BuildingLodMultiplier = 0.4f;
            if (BuildingLodMultiplier > 2.5f) BuildingLodMultiplier = 2.5f;
            if (TreeLodMultiplier < 0.3f) TreeLodMultiplier = 0.3f;
            if (TreeLodMultiplier > 2.5f) TreeLodMultiplier = 2.5f;
            if (PropLodMultiplier < 0.25f) PropLodMultiplier = 0.25f;
            if (PropLodMultiplier > 2.5f) PropLodMultiplier = 2.5f;
            if (VehicleLodMultiplier < 0.3f) VehicleLodMultiplier = 0.3f;
            if (VehicleLodMultiplier > 2.5f) VehicleLodMultiplier = 2.5f;
            if (UnityLodBias < 0.5f) UnityLodBias = 0.5f;
            if (UnityLodBias > 3.0f) UnityLodBias = 3.0f;
            if (ResolutionScale < 0.65f) ResolutionScale = 0.65f;
            if (ResolutionScale > 1.0f) ResolutionScale = 1.0f;
            if (MinResolutionScale < 0.65f) MinResolutionScale = 0.65f;
            if (MinResolutionScale > 1.0f) MinResolutionScale = 1.0f;
            if (AsyncUploadBufferSizeMB < 4) AsyncUploadBufferSizeMB = 4;
            if (AsyncUploadBufferSizeMB > 128) AsyncUploadBufferSizeMB = 128;
            if (AsyncUploadTimeSliceMs < 1) AsyncUploadTimeSliceMs = 1;
            if (AsyncUploadTimeSliceMs > 8) AsyncUploadTimeSliceMs = 8;
            if (MaxQueuedFrames < 1) MaxQueuedFrames = 1;
            if (MaxQueuedFrames > 4) MaxQueuedFrames = 4;
            if (NameUpdateIntervalSec < 0.05f) NameUpdateIntervalSec = 0.05f;
            if (NameUpdateIntervalSec > 2.0f) NameUpdateIntervalSec = 2.0f;
            if (FarClipDistance < 2500f) FarClipDistance = 2500f;
            if (FarClipDistance > 16000f) FarClipDistance = 16000f;
            if (TreeCullDistance < 600f) TreeCullDistance = 600f;
            if (TreeCullDistance > 6000f) TreeCullDistance = 6000f;
            if (PixelLightCount < 0) PixelLightCount = 0;
            if (PixelLightCount > 8) PixelLightCount = 8;
            if (VisualExposureMult < 0.45f) VisualExposureMult = 0.45f;
            if (VisualExposureMult > 1.30f) VisualExposureMult = 1.30f;
            if (VisualSunMult < 0.50f) VisualSunMult = 0.50f;
            if (VisualSunMult > 1.30f) VisualSunMult = 1.30f;
            if (VisualShadowStrength < 0.40f) VisualShadowStrength = 0.40f;
            if (VisualShadowStrength > 1.00f) VisualShadowStrength = 1.00f;
            if (VisualFogScale < 0.00f) VisualFogScale = 0.00f;
            if (VisualFogScale > 1.00f) VisualFogScale = 1.00f;
            if (VisualDayBloom < 0.00f) VisualDayBloom = 0.00f;
            if (VisualDayBloom > 0.35f) VisualDayBloom = 0.35f;
            if (VisualNightBloom < 0.00f) VisualNightBloom = 0.00f;
            if (VisualNightBloom > 0.45f) VisualNightBloom = 0.45f;
        }

        public void ApplyVisualPreset(VisualPreset preset)
        {
            VisualPreset = preset;
            EnableSelectiveShadowCaster = false;
            EnableNetLaneCache = false;
            EnableNetNameOverlayCull = false;
            EnableVehicleLodInstancer = false;
            EnableBuildingLodInstancer = false;
            if (preset == VisualPreset.Vanilla)
            {
                EnableRealisticLighting = false;
                EnableCleanFog = false;
                EnableShadowBloomPolish = false;
                VisualExposureMult = 1.00f;
                VisualSunMult = 1.00f;
                VisualShadowStrength = 0.65f;
                VisualFogScale = 1.00f;
                VisualDayBloom = 0.25f;
                VisualNightBloom = 0.25f;
            }
            else if (preset == VisualPreset.RealisticDaylight)
            {
                // Clean Cinema: balanced natural daylight, deeper-but-readable shadows, ~0 daytime glare
                EnableRealisticLighting = true;
                EnableCleanFog = true;
                EnableShadowBloomPolish = true;
                VisualExposureMult = 0.92f;
                VisualSunMult = 0.95f;
                VisualShadowStrength = 0.72f;
                VisualFogScale = 0.22f;
                VisualDayBloom = 0.02f;
                VisualNightBloom = 0.16f;
            }
            else if (preset == VisualPreset.GoldenHour)
            {
                EnableRealisticLighting = true;
                EnableCleanFog = true;
                EnableShadowBloomPolish = true;
                VisualExposureMult = 0.84f;
                VisualSunMult = 0.92f;
                VisualShadowStrength = 0.90f;
                VisualFogScale = 0.26f;
                VisualDayBloom = 0.05f;
                VisualNightBloom = 0.22f;
            }
            else if (preset == VisualPreset.CrispNordic)
            {
                EnableRealisticLighting = true;
                EnableCleanFog = true;
                EnableShadowBloomPolish = true;
                VisualExposureMult = 0.74f;
                VisualSunMult = 0.80f;
                VisualShadowStrength = 0.80f;
                VisualFogScale = 0.18f;
                VisualDayBloom = 0.01f;
                VisualNightBloom = 0.15f;
            }
            Clamp();
        }

        public void ApplyProfile(TurboProfile profile)
        {
            Profile = profile;
            EnableSelectiveShadowCaster = false;
            EnableNetLaneCache = false;
            EnableNetNameOverlayCull = false;
            EnableVehicleLodInstancer = false;
            EnableBuildingLodInstancer = false;
            if (profile == TurboProfile.Vanilla)
            {
                Enabled = false;
                SafeMode = false;
                EnableUiGcReduction = false;
                EnableFastFrustumCull = false;
                EnableTreeAtlasThrottle = false;
                EnableBuildingPropsCache = false;
                EnableTreeInstancer = false;
                EnableTreeInstancerAllSources = false;
                EnableTreeInstancerLod = false;
                EnableAdaptiveQuality = false;
                EnableCpuNameThrottle = false;
                EnableChirpThrottle = false;
                EnableSceneTransitionGc = false;
                EnableHighProcessPriority = false;
                EnableSmartShadows = false;
                EnableLayerCulling = false;
                EnableLodTuning = false;
                EnablePostFxTrim = false;
                EnablePcieUploadTuning = false;
                EnableFarClipTrim = false;
                CapShadowResolutionHigh = false;
                EnableVramSaver = false;
                VisualPreset = VisualPreset.Vanilla;
                EnableRealisticLighting = false;
                EnableCleanFog = false;
                EnableShadowBloomPolish = false;
                EnableDynamicResolution = false;
                ResolutionScale = 1.0f;
            }
            else if (profile == TurboProfile.MaximumQuality)
            {
                Enabled = true;
                EnableCpuNameThrottle = true;
                NameUpdateIntervalSec = 0.2f;
                EnableChirpThrottle = true;
                EnableSceneTransitionGc = true;
                EnableHighProcessPriority = false;
                EnableSmartShadows = true;
                ShadowBaseDistance = 850f;
                ShadowMaxZoomDistance = 1500f;
                ShadowCascades = 4;
                ShadowCascade2Split = 0.30f;
                EnableLayerCulling = true;
                PropCullDistance = 850f;
                CitizenCullDistance = 350f;
                VehicleCullDistance = 1300f;
                TreeCullDistance = 2600f;
                EnableFarClipTrim = true;
                FarClipDistance = 8500f;
                PixelLightCount = 3;
                CapShadowResolutionHigh = true;
                EnableVramSaver = false;
                EnableLodTuning = true;
                BuildingLodMultiplier = 1.0f;
                TreeLodMultiplier = 0.95f;
                PropLodMultiplier = 0.85f;
                VehicleLodMultiplier = 0.95f;
                UnityLodBias = 1.8f;
                EnablePostFxTrim = true;
                DisableTiltShift = true;
                DisableFilmGrain = true;
                DisableSoftParticles = false;
                EnablePcieUploadTuning = true;
                AsyncUploadBufferSizeMB = 32;
                AsyncUploadTimeSliceMs = 2;
                MaxQueuedFrames = 2;
                EnableDynamicResolution = false;
                ResolutionScale = 1.0f;
            }
            else if (profile == TurboProfile.Balanced)
            {
                Enabled = true;
                EnableCpuNameThrottle = true;
                NameUpdateIntervalSec = 0.25f;
                EnableChirpThrottle = true;
                EnableSceneTransitionGc = true;
                EnableHighProcessPriority = false;
                EnableSmartShadows = true;
                ShadowBaseDistance = 550f;
                ShadowMaxZoomDistance = 1000f;
                ShadowCascades = 2;
                ShadowCascade2Split = 0.28f;
                EnableLayerCulling = true;
                PropCullDistance = 420f;
                CitizenCullDistance = 200f;
                VehicleCullDistance = 750f;
                TreeCullDistance = 1800f;
                EnableFarClipTrim = true;
                FarClipDistance = 6000f;
                PixelLightCount = 2;
                CapShadowResolutionHigh = true;
                bool lowVram = false;
                try
                {
                    int vramMb = UnityEngine.SystemInfo.graphicsMemorySize;
                    lowVram = (vramMb > 0 && vramMb <= 4200);
                }
                catch { lowVram = false; }
                EnableVramSaver = lowVram;
                EnableLodTuning = true;
                BuildingLodMultiplier = 0.85f;
                TreeLodMultiplier = 0.78f;
                PropLodMultiplier = 0.65f;
                VehicleLodMultiplier = 0.75f;
                UnityLodBias = 1.4f;
                EnablePostFxTrim = true;
                DisableTiltShift = true;
                DisableFilmGrain = true;
                DisableSoftParticles = true;
                EnablePcieUploadTuning = true;
                AsyncUploadBufferSizeMB = 16;
                AsyncUploadTimeSliceMs = 2;
                MaxQueuedFrames = 2;
                EnableDynamicResolution = false;
                ResolutionScale = 1.0f;
            }
            else if (profile == TurboProfile.MaximumPerformance)
            {
                Enabled = true;
                EnableCpuNameThrottle = true;
                NameUpdateIntervalSec = 0.5f;
                EnableChirpThrottle = true;
                EnableSceneTransitionGc = true;
                EnableHighProcessPriority = true;
                EnableSmartShadows = true;
                ShadowBaseDistance = 320f;
                ShadowMaxZoomDistance = 600f;
                ShadowCascades = 2;
                ShadowCascade2Split = 0.22f;
                EnableLayerCulling = true;
                PropCullDistance = 340f;
                CitizenCullDistance = 150f;
                VehicleCullDistance = 600f;
                TreeCullDistance = 1300f;
                EnableFarClipTrim = true;
                FarClipDistance = 4500f;
                PixelLightCount = 1;
                CapShadowResolutionHigh = true;
                EnableVramSaver = true;
                EnableLodTuning = true;
                BuildingLodMultiplier = 0.68f;
                TreeLodMultiplier = 0.58f;
                PropLodMultiplier = 0.45f;
                VehicleLodMultiplier = 0.55f;
                UnityLodBias = 1.0f;
                EnablePostFxTrim = true;
                DisableTiltShift = true;
                DisableFilmGrain = true;
                DisableSoftParticles = true;
                EnablePcieUploadTuning = true;
                AsyncUploadBufferSizeMB = 16;
                AsyncUploadTimeSliceMs = 2;
                MaxQueuedFrames = 3;
                EnableDynamicResolution = true;
                ResolutionScale = 0.85f;
                MinResolutionScale = 0.75f;
            }
            Clamp();
        }
    }
}
