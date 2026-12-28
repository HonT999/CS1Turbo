using System;
using System.Collections.Generic;
using ColossalFramework.Plugins;
using ICities;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    public class GpuOptimizer
    {
        // Cached vanilla QualitySettings
        private bool _vanillaCaptured = false;
        private int _origShadowCascades;
        private float _origShadowCascade2Split;
        private float _origShadowDistance;
        private float _origLodBias;
        private bool _origSoftParticles;
        private int _origAsyncUploadBuf;
        private int _origAsyncUploadSlice;
        private int _origMaxQueuedFrames;
        private float _origCamMaxShadowDist = -1f;
        private float _origCamMinShadowDist = -1f;
        private float[] _origLayerCullDistances;
        private bool _origLayerCullSpherical;
        private float _origFarClipPlane = 10000f;
        private int _origPixelLightCount;
        private bool _origRealtimeReflectionProbes;
        private bool _origSoftVegetation;
        private ShadowResolution _origShadowResolution;
        private int _origMasterTextureLimit = 0;

        // Cached vanilla PostFX enabled state
        private readonly Dictionary<MonoBehaviour, bool> _origPostFxState = new Dictionary<MonoBehaviour, bool>();

        // Cached vanilla Prefab LOD distances (restorable at any time)
        private bool _prefabsCaptured = false;
        private readonly Dictionary<BuildingInfo, Vector3> _origBuildingLod = new Dictionary<BuildingInfo, Vector3>(); // x=min, y=max, z=maxProp
        private readonly Dictionary<TreeInfo, float> _origTreeLod = new Dictionary<TreeInfo, float>();
        private readonly Dictionary<PropInfo, Vector2> _origPropLod = new Dictionary<PropInfo, Vector2>(); // x=lod, y=max
        private readonly Dictionary<VehicleInfo, Vector2> _origVehicleLod = new Dictionary<VehicleInfo, Vector2>(); // x=lod, y=max

        private bool _lodCurrentlyApplied = false;
        private bool _appliedLayerCull = false;
        private bool _appliedLodBias = false;
        private bool _appliedShadowDist = false;
        private bool _ulodDetected = false;
        private bool _themeMixerDetected = false;
        private bool _dynamicResModDetected = false;
        private bool _moreFpsDetected = false;
        private bool _mcsbDetected = false;
        private bool _compatDetectionLogged = false;

        public bool UlodDetected { get { return _ulodDetected; } }
        public bool ThemeMixerDetected { get { return _themeMixerDetected; } }
        public bool DynamicResModDetected { get { return _dynamicResModDetected; } }
        public bool MoreFpsDetected { get { return _moreFpsDetected; } }
        public bool McsbDetected { get { return _mcsbDetected; } }

        public bool IsUlodCompatActive(TurboConfig cfg)
        {
            return cfg != null && (cfg.CompatUlod || (cfg.AutoDetectCompatMods && UlodDetected));
        }

        public bool IsThemeMixerCompatActive(TurboConfig cfg)
        {
            return cfg != null && (cfg.CompatThemeMixer || (cfg.AutoDetectCompatMods && ThemeMixerDetected));
        }

        public bool IsDynResCompatActive(TurboConfig cfg)
        {
            return cfg != null && (cfg.CompatDynamicResolution || (cfg.AutoDetectCompatMods && DynamicResModDetected));
        }

        public bool IsMoreFpsCompatActive(TurboConfig cfg)
        {
            return cfg != null && (cfg.CompatMoreFps || (cfg.AutoDetectCompatMods && MoreFpsDetected));
        }

        public bool IsMcsbCompatActive(TurboConfig cfg)
        {
            return cfg != null && (cfg.CompatMcsb || (cfg.AutoDetectCompatMods && McsbDetected));
        }

        public void DetectCompatMods()
        {
            _ulodDetected = false;
            _themeMixerDetected = false;
            _dynamicResModDetected = false;
            _moreFpsDetected = false;
            _mcsbDetected = false;
            try
            {
                foreach (PluginManager.PluginInfo plugin in PluginManager.instance.GetPluginsInfo())
                {
                    if (!plugin.isEnabled) continue;
                    try
                    {
                        string identity = (plugin.name ?? "") + " " + (plugin.modPath ?? "") + " " + plugin.publishedFileID;
                        IUserMod mod = plugin.userModInstance as IUserMod;
                        if (mod != null)
                        {
                            Type type = mod.GetType();
                            identity += " " + type.FullName + " " + type.Assembly.GetName().Name;
                        }
                        DetectCompatIdentity(identity);
                    }
                    catch (Exception ex)
                    {
                        // A broken mod instance must not prevent detection of other plugins.
                        DetectCompatIdentity((plugin.name ?? "") + " " + (plugin.modPath ?? ""));
                        SafetyGuard.LogError("GpuOptimizer.DetectCompatPlugin", ex);
                    }
                }
            }
            catch (Exception ex) { SafetyGuard.LogError("GpuOptimizer.DetectCompatMods", ex); }
            if (!_compatDetectionLogged && (_ulodDetected || _themeMixerDetected || _dynamicResModDetected || _moreFpsDetected || _mcsbDetected))
            {
                _compatDetectionLogged = true;
                SafetyGuard.Log("Compatibility mods detected: ULOD=" + _ulodDetected +
                    ", Theme Mixer / visual mods=" + _themeMixerDetected + ", Dynamic Resolution=" + _dynamicResModDetected +
                    ", MOREFPS=" + _moreFpsDetected + ", MultiCoreSimBoost=" + _mcsbDetected);
            }
        }

        private void DetectCompatIdentity(string identity)
        {
            if (ContainsCompatName(identity, "ULOD") || ContainsCompatName(identity, "UltimateLevelOfDetail") ||
                ContainsCompatName(identity, "Ultimate Level Of Detail")) _ulodDetected = true;
            if (ContainsCompatName(identity, "ThemeMixer") || ContainsCompatName(identity, "Theme Mixer") ||
                ContainsCompatName(identity, "Lumina") || ContainsCompatName(identity, "RenderIt") ||
                ContainsCompatName(identity, "CloudAndFogToggler") || ContainsCompatName(identity, "Relight")) _themeMixerDetected = true;
            if (!ContainsCompatName(identity, "CS1Turbo") &&
                (ContainsCompatName(identity, "DynamicResolution") || ContainsCompatName(identity, "Dynamic Resolution") ||
                 ContainsCompatName(identity, "812713438"))) _dynamicResModDetected = true;
            if (!ContainsCompatName(identity, "CS1Turbo"))
            {
                if (ContainsCompatName(identity, "MoreFPS") || ContainsCompatName(identity, "CullingIntelligente"))
                    _moreFpsDetected = true;
                if (ContainsCompatName(identity, "MultiCoreSimulationBoost") || ContainsCompatName(identity, "Watki") ||
                    ContainsCompatName(identity, "3850568136")) _mcsbDetected = true;
            }
        }

        private static bool ContainsCompatName(string value, string name)
        {
            return value.IndexOf(name, StringComparison.OrdinalIgnoreCase) >= 0;
        }
        private float _lastAppliedBuildMult = -1f;
        private float _lastAppliedTreeMult = -1f;
        private float _lastAppliedPropMult = -1f;
        private float _lastAppliedVehMult = -1f;

        // Adaptive override multipliers (1.0 = no adaptive tightening)
        public float AdaptiveShadowDistMult = 1.0f;
        public float AdaptiveLodMult = 1.0f;
        public int AdaptiveShadowCascadesOverride = 0; // 0 = use config

        public void ResetAdaptiveOverrides()
        {
            AdaptiveShadowDistMult = 1.0f;
            AdaptiveLodMult = 1.0f;
            AdaptiveShadowCascadesOverride = 0;
        }

        public void ResetSessionCaptures()
        {
            _vanillaCaptured = false;
            _prefabsCaptured = false;
            _lodCurrentlyApplied = false;
            _appliedLayerCull = false;
            _appliedLodBias = false;
            _appliedShadowDist = false;
            _ulodDetected = false;
            _themeMixerDetected = false;
            _dynamicResModDetected = false;
            _moreFpsDetected = false;
            _mcsbDetected = false;
            _compatDetectionLogged = false;
            _origPostFxState.Clear();
            _origBuildingLod.Clear();
            _origTreeLod.Clear();
            _origPropLod.Clear();
            _origVehicleLod.Clear();
        }

        public void CaptureVanilla()
        {
            if (_vanillaCaptured) return;
            _vanillaCaptured = true;
            _origShadowCascades = QualitySettings.shadowCascades;
            _origShadowCascade2Split = QualitySettings.shadowCascade2Split;
            _origShadowDistance = QualitySettings.shadowDistance;
            _origLodBias = QualitySettings.lodBias;
            _origSoftParticles = QualitySettings.softParticles;
            _origAsyncUploadBuf = QualitySettings.asyncUploadBufferSize;
            _origAsyncUploadSlice = QualitySettings.asyncUploadTimeSlice;
            _origMaxQueuedFrames = QualitySettings.maxQueuedFrames;
            _origPixelLightCount = QualitySettings.pixelLightCount;
            _origRealtimeReflectionProbes = QualitySettings.realtimeReflectionProbes;
            _origSoftVegetation = QualitySettings.softVegetation;
            _origShadowResolution = QualitySettings.shadowResolution;
            _origMasterTextureLimit = QualitySettings.masterTextureLimit;

            CameraController cc = UnityEngine.Object.FindObjectOfType<CameraController>();
            if (cc != null)
            {
                _origCamMaxShadowDist = cc.m_maxShadowDistance;
                _origCamMinShadowDist = cc.m_minShadowDistance;
                if (cc.m_NormalPostChain != null)
                {
                    for (int i = 0; i < cc.m_NormalPostChain.Length; i++)
                    {
                        MonoBehaviour mb = cc.m_NormalPostChain[i];
                        if (mb != null && !_origPostFxState.ContainsKey(mb))
                        {
                            _origPostFxState[mb] = mb.enabled;
                        }
                    }
                }
            }
            Camera cam = Camera.main;
            if (cam != null)
            {
                _origLayerCullDistances = (float[])cam.layerCullDistances.Clone();
                _origLayerCullSpherical = cam.layerCullSpherical;
                _origFarClipPlane = cam.farClipPlane;
            }
            SafetyGuard.Log("Captured vanilla GPU state: cascades=" + _origShadowCascades +
                ", shadowDist=" + _origShadowDistance + ", lodBias=" + _origLodBias +
                ", asyncBuf=" + _origAsyncUploadBuf + "MB, maxQueued=" + _origMaxQueuedFrames);
        }

        public void CapturePrefabs()
        {
            if (_prefabsCaptured) return;
            SafetyGuard.RunSafe("GpuOptimizer.CapturePrefabs", delegate
            {
                int bCount = PrefabCollection<BuildingInfo>.LoadedCount();
                int tCount = PrefabCollection<TreeInfo>.LoadedCount();
                if (bCount == 0 && tCount == 0) return;
                _prefabsCaptured = true;
                for (uint i = 0; i < bCount; i++)
                {
                    BuildingInfo bi = PrefabCollection<BuildingInfo>.GetLoaded(i);
                    if (bi != null && !_origBuildingLod.ContainsKey(bi))
                        _origBuildingLod[bi] = new Vector3(bi.m_minLodDistance, bi.m_maxLodDistance, bi.m_maxPropDistance);
                }
                for (uint i = 0; i < tCount; i++)
                {
                    TreeInfo ti = PrefabCollection<TreeInfo>.GetLoaded(i);
                    if (ti != null && !_origTreeLod.ContainsKey(ti))
                        _origTreeLod[ti] = ti.m_lodRenderDistance;
                }
                int pCount = PrefabCollection<PropInfo>.LoadedCount();
                for (uint i = 0; i < pCount; i++)
                {
                    PropInfo pi = PrefabCollection<PropInfo>.GetLoaded(i);
                    if (pi != null && !_origPropLod.ContainsKey(pi))
                        _origPropLod[pi] = new Vector2(pi.m_lodRenderDistance, pi.m_maxRenderDistance);
                }
                int vCount = PrefabCollection<VehicleInfo>.LoadedCount();
                for (uint i = 0; i < vCount; i++)
                {
                    VehicleInfo vi = PrefabCollection<VehicleInfo>.GetLoaded(i);
                    if (vi != null && !_origVehicleLod.ContainsKey(vi))
                        _origVehicleLod[vi] = new Vector2(vi.m_lodRenderDistance, vi.m_maxRenderDistance);
                }
                SafetyGuard.Log("Captured prefab LOD baselines: B=" + _origBuildingLod.Count +
                    ", T=" + _origTreeLod.Count + ", P=" + _origPropLod.Count + ", V=" + _origVehicleLod.Count);
            });
        }

        public void ApplyStaticSettings(TurboConfig cfg)
        {
            if (!_vanillaCaptured) CaptureVanilla();

            if (!cfg.Enabled)
            {
                RestoreVanilla();
                return;
            }

            // 1. PCIe 3.0 x4 / 4 GB VRAM async upload tuning
            if (cfg.EnablePcieUploadTuning && !SafetyGuard.IsTripped("GpuOptimizer.PcieUpload"))
            {
                SafetyGuard.RunSafe("GpuOptimizer.PcieUpload", delegate
                {
                    QualitySettings.asyncUploadBufferSize = cfg.AsyncUploadBufferSizeMB;
                    QualitySettings.asyncUploadTimeSlice = cfg.AsyncUploadTimeSliceMs;
                    QualitySettings.maxQueuedFrames = cfg.MaxQueuedFrames;
                });
            }
            else if (_vanillaCaptured)
            {
                QualitySettings.asyncUploadBufferSize = _origAsyncUploadBuf;
                QualitySettings.asyncUploadTimeSlice = _origAsyncUploadSlice;
                QualitySettings.maxQueuedFrames = _origMaxQueuedFrames;
            }

            // 2. Post-processing trim
            if (!cfg.LockPostProcessing)
            {
                SafetyGuard.RunSafe("GpuOptimizer.PostFx", delegate
                {
                    QualitySettings.softParticles = (cfg.EnablePostFxTrim && cfg.DisableSoftParticles) ? false : _origSoftParticles;
                    foreach (KeyValuePair<MonoBehaviour, bool> kv in _origPostFxState)
                    {
                        if (kv.Key == null) continue;
                        string typeName = kv.Key.GetType().Name;
                        if (cfg.EnablePostFxTrim && cfg.DisableTiltShift && typeName.IndexOf("TiltShift", StringComparison.OrdinalIgnoreCase) >= 0)
                            kv.Key.enabled = false;
                        else if (cfg.EnablePostFxTrim && cfg.DisableFilmGrain && typeName.IndexOf("FilmGrain", StringComparison.OrdinalIgnoreCase) >= 0)
                            kv.Key.enabled = false;
                        else
                            kv.Key.enabled = kv.Value;
                    }
                });
            }

            // 3. Spherical layer culling + farClipPlane trim (cuts distant batched draw calls & VRAM)
            SafetyGuard.RunSafe("GpuOptimizer.LayerCull", delegate
            {
                Camera cam = Camera.main;
                if (cam == null) return;
                if (cfg.EnableLayerCulling && !IsUlodCompatActive(cfg))
                {
                    float[] dists = (float[])(_origLayerCullDistances != null ? _origLayerCullDistances.Clone() : new float[32]);
                    int propsLayer = LayerMask.NameToLayer("Props");
                    int citizensLayer = LayerMask.NameToLayer("Citizens");
                    int vehiclesLayer = LayerMask.NameToLayer("Vehicles");
                    int treesLayer = LayerMask.NameToLayer("Trees");
                    if (propsLayer >= 0 && propsLayer < 32) dists[propsLayer] = cfg.PropCullDistance * AdaptiveLodMult;
                    if (citizensLayer >= 0 && citizensLayer < 32) dists[citizensLayer] = cfg.CitizenCullDistance * AdaptiveLodMult;
                    if (vehiclesLayer >= 0 && vehiclesLayer < 32) dists[vehiclesLayer] = cfg.VehicleCullDistance * AdaptiveLodMult;
                    if (treesLayer >= 0 && treesLayer < 32) dists[treesLayer] = cfg.TreeCullDistance * AdaptiveLodMult;
                    cam.layerCullDistances = dists;
                    cam.layerCullSpherical = true;
                    _appliedLayerCull = true;
                }
                else if (_appliedLayerCull)
                {
                    RestoreLayerCull();
                }
                cam.farClipPlane = cfg.EnableFarClipTrim ? Mathf.Min(_origFarClipPlane, cfg.FarClipDistance) : _origFarClipPlane;
            });

            // 3b. Iteration 2 GPU/VRAM savings: cap VeryHigh shadow map (saves ~64-128MB VRAM on RX 6500 XT), pixel lights & vegetation
            SafetyGuard.RunSafe("GpuOptimizer.Iter2", delegate
            {
                QualitySettings.pixelLightCount = cfg.PixelLightCount;
                QualitySettings.realtimeReflectionProbes = false;
                QualitySettings.softVegetation = false;
                if (cfg.CapShadowResolutionHigh && !cfg.LockShadowQuality && QualitySettings.shadowResolution == ShadowResolution.VeryHigh)
                {
                    QualitySettings.shadowResolution = ShadowResolution.High;
                }
            });

            // 3c. VRAM Saver (Medium mipmap = masterTextureLimit 1 frees ~800-1400 MB VRAM on RX 6500 XT)
            SafetyGuard.RunSafe("GpuOptimizer.VramSaver", delegate
            {
                int wantLimit = cfg.EnableVramSaver ? 1 : _origMasterTextureLimit;
                if (QualitySettings.masterTextureLimit != wantLimit)
                    QualitySettings.masterTextureLimit = wantLimit;
            });

            // 4. Unity & Prefab LOD tuning
            if (IsUlodCompatActive(cfg))
            {
                RestoreLodBias();
                RestorePrefabLod();
            }
            else if (!cfg.LockLodBias)
            {
                if (cfg.EnableLodTuning)
                {
                    QualitySettings.lodBias = Mathf.Clamp(cfg.UnityLodBias * AdaptiveLodMult, 0.6f, 3.0f);
                    _appliedLodBias = true;
                    ApplyPrefabLod(cfg.BuildingLodMultiplier * AdaptiveLodMult,
                        cfg.TreeLodMultiplier * AdaptiveLodMult,
                        cfg.PropLodMultiplier * AdaptiveLodMult,
                        cfg.VehicleLodMultiplier * AdaptiveLodMult);
                }
                else
                {
                    RestoreLodBias();
                    RestorePrefabLod();
                }
            }
            if (IsUlodCompatActive(cfg) || !cfg.EnableSmartShadows)
                RestoreShadowDistance();
        }

        public void UpdatePerFrame(TurboConfig cfg)
        {
            if (!cfg.Enabled || !cfg.EnableSmartShadows)
            {
                RestoreShadowDistance();
                return;
            }
            bool ulodCompat = IsUlodCompatActive(cfg);
            if (ulodCompat) RestoreShadowDistance();
            if (cfg.LockShadowDistance && !ulodCompat) return;
            if (SafetyGuard.IsTripped("GpuOptimizer.Shadows")) return;

#if GC_SHADOWS
            try
            {
                ApplyFrameShadows(cfg, ulodCompat);
                SafetyGuard.RecordSuccess("GpuOptimizer.Shadows");
            }
            catch (Exception ex) { SafetyGuard.RecordError("GpuOptimizer.Shadows", ex); }
        }

        private void ApplyFrameShadows(TurboConfig cfg, bool ulodCompat)
#else
            SafetyGuard.RunSafe("GpuOptimizer.Shadows", delegate
#endif
            {
                CameraController cc = CameraControllerRef.Get();
                if (cc == null) return;

                // Scale shadow distance smoothly with camera altitude (zoom level)
                float zoom = Mathf.Clamp(cc.m_currentSize, 40f, 3000f);
                float t = Mathf.InverseLerp(80f, 1400f, zoom);
                if (!ulodCompat)
                {
                    float targetDist = Mathf.Lerp(cfg.ShadowBaseDistance, cfg.ShadowMaxZoomDistance, t) * AdaptiveShadowDistMult;
                    targetDist = Mathf.Clamp(targetDist, 140f, 2500f);
                    if (Mathf.Abs(QualitySettings.shadowDistance - targetDist) > 10f)
                        QualitySettings.shadowDistance = targetDist;
                    cc.m_maxShadowDistance = targetDist;
                    _appliedShadowDist = true;
                }

                if (!cfg.LockShadowQuality)
                {
                    int wantCascades = AdaptiveShadowCascadesOverride > 0 ? AdaptiveShadowCascadesOverride : cfg.ShadowCascades;
                    // When zoomed very far out (>1000m), 2 cascades give virtually identical visual fidelity at half shadow-pass cost
                    if (zoom > 1000f && wantCascades > 2) wantCascades = 2;
                    if (QualitySettings.shadowCascades != wantCascades)
                    {
                        QualitySettings.shadowCascades = wantCascades;
                        if (wantCascades == 2) QualitySettings.shadowCascade2Split = cfg.ShadowCascade2Split;
                    }
                }
#if GC_SHADOWS
            }
#else
            });
        }
#endif

        private void ApplyPrefabLod(float buildMult, float treeMult, float propMult, float vehMult)
        {
            if (!_prefabsCaptured) CapturePrefabs();
            if (_lodCurrentlyApplied &&
                Mathf.Abs(buildMult - _lastAppliedBuildMult) < 0.02f &&
                Mathf.Abs(treeMult - _lastAppliedTreeMult) < 0.02f &&
                Mathf.Abs(propMult - _lastAppliedPropMult) < 0.02f &&
                Mathf.Abs(vehMult - _lastAppliedVehMult) < 0.02f)
                return;

            SafetyGuard.RunSafe("GpuOptimizer.PrefabLod", delegate
            {
                foreach (KeyValuePair<BuildingInfo, Vector3> kv in _origBuildingLod)
                {
                    if (kv.Key == null) continue;
                    kv.Key.m_minLodDistance = Mathf.Max(60f, kv.Value.x * buildMult);
                    kv.Key.m_maxLodDistance = Mathf.Max(120f, kv.Value.y * buildMult);
                    kv.Key.m_maxPropDistance = Mathf.Max(80f, kv.Value.z * propMult);
                }
                foreach (KeyValuePair<TreeInfo, float> kv in _origTreeLod)
                {
                    if (kv.Key == null) continue;
                    kv.Key.m_lodRenderDistance = Mathf.Max(50f, kv.Value * treeMult);
                }
                foreach (KeyValuePair<PropInfo, Vector2> kv in _origPropLod)
                {
                    if (kv.Key == null) continue;
                    kv.Key.m_lodRenderDistance = Mathf.Max(40f, kv.Value.x * propMult);
                    kv.Key.m_maxRenderDistance = Mathf.Max(90f, kv.Value.y * propMult);
                }
                foreach (KeyValuePair<VehicleInfo, Vector2> kv in _origVehicleLod)
                {
                    if (kv.Key == null) continue;
                    kv.Key.m_lodRenderDistance = Mathf.Max(40f, kv.Value.x * vehMult);
                    kv.Key.m_maxRenderDistance = Mathf.Max(120f, kv.Value.y * vehMult);
                }
                _lodCurrentlyApplied = true;
                _lastAppliedBuildMult = buildMult;
                _lastAppliedTreeMult = treeMult;
                _lastAppliedPropMult = propMult;
                _lastAppliedVehMult = vehMult;
            });
        }

        private void RestorePrefabLod()
        {
            if (!_lodCurrentlyApplied) return;
            foreach (KeyValuePair<BuildingInfo, Vector3> kv in _origBuildingLod)
            {
                if (kv.Key == null) continue;
                kv.Key.m_minLodDistance = kv.Value.x;
                kv.Key.m_maxLodDistance = kv.Value.y;
                kv.Key.m_maxPropDistance = kv.Value.z;
            }
            foreach (KeyValuePair<TreeInfo, float> kv in _origTreeLod)
            {
                if (kv.Key == null) continue;
                kv.Key.m_lodRenderDistance = kv.Value;
            }
            foreach (KeyValuePair<PropInfo, Vector2> kv in _origPropLod)
            {
                if (kv.Key == null) continue;
                kv.Key.m_lodRenderDistance = kv.Value.x;
                kv.Key.m_maxRenderDistance = kv.Value.y;
            }
            foreach (KeyValuePair<VehicleInfo, Vector2> kv in _origVehicleLod)
            {
                if (kv.Key == null) continue;
                kv.Key.m_lodRenderDistance = kv.Value.x;
                kv.Key.m_maxRenderDistance = kv.Value.y;
            }
            _lodCurrentlyApplied = false;
        }

        private void RestoreLayerCull()
        {
            if (!_appliedLayerCull) return;
            Camera cam = Camera.main;
            if (cam == null) return;
            if (_origLayerCullDistances != null)
                cam.layerCullDistances = (float[])_origLayerCullDistances.Clone();
            cam.layerCullSpherical = _origLayerCullSpherical;
            _appliedLayerCull = false;
        }

        private void RestoreLodBias()
        {
            if (!_appliedLodBias) return;
            QualitySettings.lodBias = _origLodBias;
            _appliedLodBias = false;
        }

        private void RestoreShadowDistance()
        {
            if (!_appliedShadowDist) return;
            QualitySettings.shadowDistance = _origShadowDistance;
            CameraController cc = CameraControllerRef.Get();
            if (cc != null && _origCamMaxShadowDist > 0f)
                cc.m_maxShadowDistance = _origCamMaxShadowDist;
            _appliedShadowDist = false;
        }

        public void RestoreVanilla()
        {
            if (!_vanillaCaptured) return;
            QualitySettings.shadowCascades = _origShadowCascades;
            QualitySettings.shadowCascade2Split = _origShadowCascade2Split;
            RestoreShadowDistance();
            RestoreLodBias();
            RestoreLayerCull();
            QualitySettings.softParticles = _origSoftParticles;
            QualitySettings.asyncUploadBufferSize = _origAsyncUploadBuf;
            QualitySettings.asyncUploadTimeSlice = _origAsyncUploadSlice;
            QualitySettings.maxQueuedFrames = _origMaxQueuedFrames;
            QualitySettings.pixelLightCount = _origPixelLightCount;
            QualitySettings.realtimeReflectionProbes = _origRealtimeReflectionProbes;
            QualitySettings.softVegetation = _origSoftVegetation;
            QualitySettings.shadowResolution = _origShadowResolution;
            QualitySettings.masterTextureLimit = _origMasterTextureLimit;

            foreach (KeyValuePair<MonoBehaviour, bool> kv in _origPostFxState)
            {
                if (kv.Key != null) kv.Key.enabled = kv.Value;
            }
            Camera cam = Camera.main;
            if (cam != null)
            {
                cam.farClipPlane = _origFarClipPlane;
            }
            RestorePrefabLod();
        }
    }

    internal static class CameraControllerRef
    {
        private static CameraController _cached;
        public static CameraController Get()
        {
            if (_cached == null) _cached = UnityEngine.Object.FindObjectOfType<CameraController>();
            return _cached;
        }
        public static void Clear() { _cached = null; }
    }
}
