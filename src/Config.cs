using System;
using System.IO;
using System.Xml;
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
        public int ConfigVersion = 4;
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
        public bool OverrideExternalShadows = false;
        public float ShadowBaseDistance = 650f;
        public float ShadowMaxZoomDistance = 1200f;
        public int ShadowCascades = 2;
        public float ShadowCascade2Split = 0.30f;
        public bool EnableLayerCulling = true;
        public float PropCullDistance = 1000f;
        public float CitizenCullDistance = 260f;
        public float VehicleCullDistance = 1000f;
        public bool EnableLodTuning = true;
        public bool AutoDetectCompatMods = true;
        public bool CompatUlod = false;
        public bool CompatThemeMixer = false;
        public bool CompatDynamicResolution = false;
        public bool CompatMoreFps = false;
        public bool CompatMcsb = false;
        public bool CompatVisibilityControl = false;
        public bool CompatPropControl = false;
        public bool CompatRenderIt = false;
        public bool CompatLightAndShade = false;
        public bool CompatAcme = false;

        // Phase A & v1.3 opt-ins are preserved except in Vanilla; Balanced resets Safe Mode.
        // SSC, NetLaneCache, NetNameOverlayCull, VehicleLodInstancer, BuildingLodInstancer, BuildingDuplicateLodCull, RenderGroupRebuildPacer reset on non-Custom presets.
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
        public bool EnableBuildingDuplicateLodCull = false;
        public bool EnableRenderGroupRebuildPacer = false;
        public float RebuildBudgetMs = 4.0f;
        public float BuildingLodMultiplier = 0.90f;
        public float TreeLodMultiplier = 0.85f;
        public float PropLodMultiplier = 0.85f;
        public float PropMaxDistanceMultiplier = 1.0f;
        public float VehicleLodMultiplier = 0.85f;
        public float UnityLodBias = 1.5f;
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
        public float FarClipDistance = 7500f;
        public float TreeCullDistance = 2200f;
        public int PixelLightCount = 2;
        public bool EnablePixelLightTuning = true;
        public bool DisableRealtimeReflectionProbes = true;
        public bool DisableSoftVegetation = true;
        public bool CapShadowResolutionHigh = true;
        public bool EnableVramSaver = false;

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
                    using (XmlReader xr = XmlReader.Create(fs, new XmlReaderSettings { ProhibitDtd = true, XmlResolver = null }))
                    {
                        TurboConfig cfg = (TurboConfig)ser.Deserialize(xr);
                        cfg.MigrateIfNeeded();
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
                string tmp = ConfigPath + ".tmp";
                using (FileStream fs = File.Create(tmp))
                {
                    ser.Serialize(fs, this);
                    fs.Flush();
                }
                if (File.Exists(ConfigPath)) File.Replace(tmp, ConfigPath, null);
                else File.Move(tmp, ConfigPath);
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("Config.Save", ex);
            }
        }

        public void MigrateIfNeeded()
        {
            if (ConfigVersion < 4)
            {
                if (!Enum.IsDefined(typeof(TurboProfile), Profile)) Profile = TurboProfile.Balanced;
                if (!Enum.IsDefined(typeof(VisualPreset), VisualPreset)) VisualPreset = VisualPreset.Vanilla;
                if (PropMaxDistanceMultiplier <= 0f) PropMaxDistanceMultiplier = 1.0f;
                ConfigVersion = 4;
            }
        }

        public void Clamp()
        {
            if (ConfigVersion < 0) ConfigVersion = 0;
            if (TargetFps < 20) TargetFps = 20;
            if (TargetFps > 240) TargetFps = 240;
            if (!(AdaptiveDowngradeMargin >= 1f)) AdaptiveDowngradeMargin = 1f;
            if (AdaptiveDowngradeMargin > 30f) AdaptiveDowngradeMargin = 30f;
            if (!(AdaptiveUpgradeMargin >= 1f)) AdaptiveUpgradeMargin = 1f;
            if (AdaptiveUpgradeMargin > 40f) AdaptiveUpgradeMargin = 40f;
            if (!(AdaptiveDowngradeDelaySec >= 0.5f)) AdaptiveDowngradeDelaySec = 0.5f;
            if (AdaptiveDowngradeDelaySec > 30f) AdaptiveDowngradeDelaySec = 30f;
            if (!(AdaptiveUpgradeDelaySec >= 1f)) AdaptiveUpgradeDelaySec = 1f;
            if (AdaptiveUpgradeDelaySec > 60f) AdaptiveUpgradeDelaySec = 60f;
            if (!(ShadowBaseDistance >= 120f)) ShadowBaseDistance = 120f;
            if (ShadowBaseDistance > 2500f) ShadowBaseDistance = 2500f;
            if (!(ShadowMaxZoomDistance >= ShadowBaseDistance)) ShadowMaxZoomDistance = ShadowBaseDistance;
            if (ShadowMaxZoomDistance > 4000f) ShadowMaxZoomDistance = 4000f;
            if (ShadowCascades != 1 && ShadowCascades != 2 && ShadowCascades != 4) ShadowCascades = 2;
            if (!(ShadowCascade2Split >= 0.08f)) ShadowCascade2Split = 0.08f;
            if (ShadowCascade2Split > 0.6f) ShadowCascade2Split = 0.6f;
            if (!(PropCullDistance >= 350f)) PropCullDistance = 350f;
            if (PropCullDistance > 4000f) PropCullDistance = 4000f;
            if (!(CitizenCullDistance >= 120f)) CitizenCullDistance = 120f;
            if (CitizenCullDistance > 2000f) CitizenCullDistance = 2000f;
            if (!(VehicleCullDistance >= 400f)) VehicleCullDistance = 400f;
            if (VehicleCullDistance > 4000f) VehicleCullDistance = 4000f;
            if (!(BuildingLodMultiplier >= 0.4f)) BuildingLodMultiplier = 0.4f;
            if (BuildingLodMultiplier > 2.5f) BuildingLodMultiplier = 2.5f;
            if (!(TreeLodMultiplier >= 0.3f)) TreeLodMultiplier = 0.3f;
            if (TreeLodMultiplier > 2.5f) TreeLodMultiplier = 2.5f;
            if (!(PropLodMultiplier >= 0.25f)) PropLodMultiplier = 0.25f;
            if (PropLodMultiplier > 2.5f) PropLodMultiplier = 2.5f;
            if (!(PropMaxDistanceMultiplier >= 0.65f)) PropMaxDistanceMultiplier = 0.65f;
            if (PropMaxDistanceMultiplier > 2.5f) PropMaxDistanceMultiplier = 2.5f;
            if (!(VehicleLodMultiplier >= 0.3f)) VehicleLodMultiplier = 0.3f;
            if (VehicleLodMultiplier > 2.5f) VehicleLodMultiplier = 2.5f;
            if (!(UnityLodBias >= 0.5f)) UnityLodBias = 0.5f;
            if (UnityLodBias > 3.0f) UnityLodBias = 3.0f;
            if (!(ResolutionScale >= 0.65f)) ResolutionScale = 0.65f;
            if (ResolutionScale > 1.0f) ResolutionScale = 1.0f;
            if (!(MinResolutionScale >= 0.65f)) MinResolutionScale = 0.65f;
            if (MinResolutionScale > 1.0f) MinResolutionScale = 1.0f;
            if (AsyncUploadBufferSizeMB < 4) AsyncUploadBufferSizeMB = 4;
            if (AsyncUploadBufferSizeMB > 128) AsyncUploadBufferSizeMB = 128;
            if (AsyncUploadTimeSliceMs < 1) AsyncUploadTimeSliceMs = 1;
            if (AsyncUploadTimeSliceMs > 8) AsyncUploadTimeSliceMs = 8;
            if (MaxQueuedFrames < 0) MaxQueuedFrames = 0;
            if (MaxQueuedFrames > 4) MaxQueuedFrames = 4;
            if (float.IsNaN(RebuildBudgetMs) || float.IsInfinity(RebuildBudgetMs)) RebuildBudgetMs = 4.0f;
            else if (RebuildBudgetMs < 1.0f) RebuildBudgetMs = 1.0f;
            else if (RebuildBudgetMs > 16.0f) RebuildBudgetMs = 16.0f;
            if (!(NameUpdateIntervalSec >= 0.05f)) NameUpdateIntervalSec = 0.05f;
            if (NameUpdateIntervalSec > 2.0f) NameUpdateIntervalSec = 2.0f;
            if (!(FarClipDistance >= 2500f)) FarClipDistance = 2500f;
            if (FarClipDistance > 16000f) FarClipDistance = 16000f;
            if (!(TreeCullDistance >= 600f)) TreeCullDistance = 600f;
            if (TreeCullDistance > 6000f) TreeCullDistance = 6000f;
            if (PixelLightCount < 0) PixelLightCount = 0;
            if (PixelLightCount > 8) PixelLightCount = 8;
            if (!(TelemetryPollIntervalSec >= 0.25f)) TelemetryPollIntervalSec = 0.25f;
            if (TelemetryPollIntervalSec > 10f) TelemetryPollIntervalSec = 10f;
            if (!(BaselineAvgFps >= 0f)) BaselineAvgFps = 0f;
            if (BaselineAvgFps > float.MaxValue) BaselineAvgFps = float.MaxValue;
            if (!(BaselineOnePercentLow >= 0f)) BaselineOnePercentLow = 0f;
            if (BaselineOnePercentLow > float.MaxValue) BaselineOnePercentLow = float.MaxValue;
            if (!(VisualExposureMult >= 0.45f)) VisualExposureMult = 0.45f;
            if (VisualExposureMult > 1.30f) VisualExposureMult = 1.30f;
            if (!(VisualSunMult >= 0.50f)) VisualSunMult = 0.50f;
            if (VisualSunMult > 1.30f) VisualSunMult = 1.30f;
            if (!(VisualShadowStrength >= 0.40f)) VisualShadowStrength = 0.40f;
            if (VisualShadowStrength > 1.00f) VisualShadowStrength = 1.00f;
            if (!(VisualFogScale >= 0.00f)) VisualFogScale = 0.00f;
            if (VisualFogScale > 1.00f) VisualFogScale = 1.00f;
            if (!(VisualDayBloom >= 0.00f)) VisualDayBloom = 0.00f;
            if (VisualDayBloom > 0.35f) VisualDayBloom = 0.35f;
            if (!(VisualNightBloom >= 0.00f)) VisualNightBloom = 0.00f;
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
            EnableBuildingDuplicateLodCull = false;
            EnableRenderGroupRebuildPacer = false;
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
            if (profile != TurboProfile.Custom)
            {
                EnableSelectiveShadowCaster = false;
                EnableNetLaneCache = false;
                EnableNetNameOverlayCull = false;
                EnableVehicleLodInstancer = false;
                EnableBuildingLodInstancer = false;
                EnableBuildingDuplicateLodCull = false;
                EnableRenderGroupRebuildPacer = false;
            }
            if (profile == TurboProfile.Vanilla)
            {
                Enabled = false;
                SafeMode = false;
                EnableUiGcReduction = false;
                EnableFastFrustumCull = false;
                EnableTreeAtlasThrottle = false;
                EnableBuildingPropsCache = false;
                EnableBuildingDuplicateLodCull = false;
                EnableRenderGroupRebuildPacer = false;
                EnableTreeInstancer = false;
                EnableTreeInstancerAllSources = false;
                EnableTreeInstancerLod = false;
                EnableAdaptiveQuality = false;
                EnableCpuNameThrottle = false;
                EnableChirpThrottle = false;
                EnableSceneTransitionGc = false;
                EnableHighProcessPriority = false;
                EnableSmartShadows = false;
                OverrideExternalShadows = false;
                EnableLayerCulling = false;
                EnableLodTuning = false;
                EnablePostFxTrim = false;
                DisableTiltShift = false;
                DisableFilmGrain = false;
                DisableSoftParticles = false;
                EnablePcieUploadTuning = false;
                EnableFarClipTrim = false;
                EnablePixelLightTuning = false;
                DisableRealtimeReflectionProbes = false;
                DisableSoftVegetation = false;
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
                EnableAdaptiveQuality = false;
                EnableSmartShadows = false;
                OverrideExternalShadows = false;
                ShadowCascades = 4;
                EnableLayerCulling = false;
                EnableFarClipTrim = false;
                EnablePixelLightTuning = false;
                DisableRealtimeReflectionProbes = false;
                DisableSoftVegetation = false;
                CapShadowResolutionHigh = false;
                EnableVramSaver = false;
                EnableLodTuning = false;
                BuildingLodMultiplier = 1.0f;
                TreeLodMultiplier = 1.0f;
                PropLodMultiplier = 1.0f;
                PropMaxDistanceMultiplier = 1.0f;
                VehicleLodMultiplier = 1.0f;
                UnityLodBias = 2.0f;
                EnablePostFxTrim = false;
                DisableTiltShift = false;
                DisableFilmGrain = false;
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
                ConfigVersion = 4;
                Enabled = true;
                SafeMode = false;
                EnableAdaptiveQuality = false;
                EnableCpuNameThrottle = true;
                NameUpdateIntervalSec = 0.25f;
                EnableChirpThrottle = true;
                EnableSceneTransitionGc = true;
                EnableHighProcessPriority = false;
                EnableSmartShadows = true;
                ShadowBaseDistance = 650f;
                ShadowMaxZoomDistance = 1200f;
                ShadowCascades = 2;
                ShadowCascade2Split = 0.30f;
                EnableLayerCulling = true;
                PropCullDistance = 1000f;
                CitizenCullDistance = 260f;
                VehicleCullDistance = 1000f;
                TreeCullDistance = 2200f;
                EnableFarClipTrim = true;
                FarClipDistance = 7500f;
                EnablePixelLightTuning = true;
                PixelLightCount = 2;
                DisableRealtimeReflectionProbes = true;
                DisableSoftVegetation = true;
                CapShadowResolutionHigh = true;
                EnableVramSaver = false;
                EnableLodTuning = true;
                BuildingLodMultiplier = 0.90f;
                TreeLodMultiplier = 0.85f;
                PropLodMultiplier = 0.85f;
                PropMaxDistanceMultiplier = 1.0f;
                VehicleLodMultiplier = 0.85f;
                UnityLodBias = 1.5f;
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
                MinResolutionScale = 0.78f;
            }
            else if (profile == TurboProfile.MaximumPerformance)
            {
                Enabled = true;
                EnableCpuNameThrottle = true;
                NameUpdateIntervalSec = 0.5f;
                EnableChirpThrottle = true;
                EnableSceneTransitionGc = true;
                EnableHighProcessPriority = false;
                EnableAdaptiveQuality = false;
                EnableSmartShadows = true;
                ShadowBaseDistance = 400f;
                ShadowMaxZoomDistance = 750f;
                ShadowCascades = 2;
                ShadowCascade2Split = 0.24f;
                EnableLayerCulling = true;
                PropCullDistance = 550f;
                CitizenCullDistance = 180f;
                VehicleCullDistance = 750f;
                TreeCullDistance = 1500f;
                EnableFarClipTrim = true;
                FarClipDistance = 5500f;
                EnablePixelLightTuning = true;
                PixelLightCount = 1;
                DisableRealtimeReflectionProbes = true;
                DisableSoftVegetation = true;
                CapShadowResolutionHigh = true;
                EnableVramSaver = false;
                EnableLodTuning = true;
                BuildingLodMultiplier = 0.75f;
                TreeLodMultiplier = 0.68f;
                PropLodMultiplier = 0.65f;
                PropMaxDistanceMultiplier = 0.85f;
                VehicleLodMultiplier = 0.70f;
                UnityLodBias = 1.15f;
                EnablePostFxTrim = true;
                DisableTiltShift = true;
                DisableFilmGrain = true;
                DisableSoftParticles = true;
                EnablePcieUploadTuning = true;
                AsyncUploadBufferSizeMB = 16;
                AsyncUploadTimeSliceMs = 2;
                MaxQueuedFrames = 3;
                EnableDynamicResolution = false;
                ResolutionScale = 1.0f;
                MinResolutionScale = 0.78f;
            }
            Clamp();
        }
    }
}
