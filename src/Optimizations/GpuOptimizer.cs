using System;
using System.Collections.Generic;
using CS1Turbo.Collections;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    public class GpuOptimizer
    {
        private readonly CompatDetectionResult _compat = new CompatDetectionResult();
        private bool _compatDetectionLogged = false;
        private TurboConfig _lastCfg;

        // Per-property baseline capture flags
        private bool _capturedAsyncUpload = false;
        private bool _capturedSoftParticles = false;
        private bool _capturedPostFx = false;
        private bool _capturedLayerCull = false;
        private bool _capturedFarClip = false;
        private bool _capturedPixelLightCount = false;
        private bool _capturedReflectionProbes = false;
        private bool _capturedSoftVegetation = false;
        private bool _capturedShadowResolution = false;
        private bool _capturedMasterTextureLimit = false;
        private bool _capturedLodBias = false;
        private bool _capturedShadowCascades = false;
        private bool _capturedShadowDist = false;
        private bool _capturedCamShadowDist = false;

        // Per-property ownership flags (true ONLY when CS1 Turbo actually changed the value)
        private bool _appliedAsyncUpload = false;
        private bool _appliedSoftParticles = false;
        private bool _appliedPostFx = false;
        private bool _appliedLayerCull = false;
        private bool _appliedPropLayerCull = false;
        private bool _appliedFarClip = false;
        private bool _appliedPixelLightCount = false;
        private bool _appliedReflectionProbes = false;
        private bool _appliedSoftVegetation = false;
        private bool _appliedShadowResolution = false;
        private bool _appliedMasterTextureLimit = false;
        private bool _appliedLodBias = false;
        private bool _appliedShadowCascades = false;
        private bool _appliedShadowDist = false;
        private bool _appliedBuildingLod = false;
        private bool _appliedTreeLod = false;
        private bool _appliedPropLod = false;
        private bool _appliedVehicleLod = false;
        private bool _appliedBuildingMaxPropDist = false;

        // Cached vanilla QualitySettings / Camera values
        private int _origShadowCascades;
        private float _origShadowCascade2Split;
        private float _origShadowDistance;
        private float _origLodBias;
        private bool _origSoftParticles;
        private int _origAsyncUploadBuf;
        private int _origAsyncUploadSlice;
        private int _origMaxQueuedFrames;
        private float _origCamMaxShadowDist = -1f;
        private float[] _origLayerCullDistances;
        private bool _origLayerCullSpherical;
        private float _origFarClipPlane = 10000f;
        private int _origPixelLightCount;
        private bool _origRealtimeReflectionProbes;
        private bool _origSoftVegetation;
        private ShadowResolution _origShadowResolution;
        private int _origMasterTextureLimit = 0;

        // Cached vanilla PostFX enabled state (track ONLY components Turbo disabled)
        private readonly Dictionary<MonoBehaviour, bool> _origPostFxState = new Dictionary<MonoBehaviour, bool>();
        private readonly TurboFastList<MonoBehaviour> _disabledPostFx = new TurboFastList<MonoBehaviour>();

        // Cached vanilla Prefab LOD distances (restorable at any time)
        private bool _prefabsCaptured = false;
        private readonly Dictionary<BuildingInfo, Vector3> _origBuildingLod = new Dictionary<BuildingInfo, Vector3>(); // x=min, y=max, z=maxProp
        private readonly Dictionary<TreeInfo, float> _origTreeLod = new Dictionary<TreeInfo, float>();
        private readonly Dictionary<PropInfo, Vector2> _origPropLod = new Dictionary<PropInfo, Vector2>(); // x=lod, y=max
        private readonly Dictionary<VehicleInfo, Vector2> _origVehicleLod = new Dictionary<VehicleInfo, Vector2>(); // x=lod, y=max

        private float _lastAppliedBuildMult = -1f;
        private float _lastAppliedTreeMult = -1f;
        private float _lastAppliedPropLodMult = -1f;
        private float _lastAppliedPropMaxMult = -1f;
        private float _lastAppliedVehMult = -1f;

        // Adaptive override multipliers (1.0 = no adaptive tightening)
        public float AdaptiveShadowDistMult = 1.0f;
        public float AdaptiveLodMult = 1.0f;
        public int AdaptiveShadowCascadesOverride = 0; // 0 = use config

        // Compatibility detection exposure
        public CompatDetectionResult CompatDetection { get { return _compat; } }
        public bool UlodDetected { get { return _compat.UlodDetected; } }
        public bool ThemeMixerDetected
        {
            get
            {
                return _compat.ThemeMixerDetected || _compat.RenderItDetected || _compat.RenderItPlusDetected ||
                    _compat.LightAndShadeDetected || _compat.OtherLightingModDetected;
            }
        }
        public bool DynamicResModDetected { get { return _compat.DynamicResModDetected; } }
        public bool MoreFpsDetected { get { return _compat.MoreFpsDetected; } }
        public bool McsbDetected { get { return _compat.McsbDetected; } }
        public bool RenderItDetected { get { return _compat.RenderItDetected; } }
        public bool RenderItPlusDetected { get { return _compat.RenderItPlusDetected; } }
        public bool VisibilityControlDetected { get { return _compat.VisibilityControlDetected; } }
        public bool PropControlDetected { get { return _compat.PropControlDetected; } }
        public bool LightAndShadeDetected { get { return _compat.LightAndShadeDetected; } }
        public bool AcmeDetected { get { return _compat.AcmeDetected; } }
        public bool FpsBoosterDetected { get { return _compat.FpsBoosterDetected; } }

        public bool IsUlodCompatActive(TurboConfig cfg)
        {
            return IsLodVisibilityCompatActive(cfg);
        }

        public bool IsLodVisibilityCompatActive(TurboConfig cfg)
        {
            return ModCompatRegistry.IsLodVisibilityOwnedExternally(cfg, _compat);
        }

        public bool IsThemeMixerCompatActive(TurboConfig cfg)
        {
            return ModCompatRegistry.IsLightingOwnedExternally(cfg, _compat);
        }

        public bool IsShadowLightingCompatActive(TurboConfig cfg)
        {
            return ModCompatRegistry.IsShadowLightingOwnedExternally(cfg, _compat);
        }

        public bool IsPropVisibilityCompatActive(TurboConfig cfg)
        {
            return ModCompatRegistry.IsPropVisibilityOwnedExternally(cfg, _compat);
        }

        public bool IsDynResCompatActive(TurboConfig cfg)
        {
            return ModCompatRegistry.IsDynResOwnedExternally(cfg, _compat);
        }

        public bool IsFarClipCompatActive(TurboConfig cfg)
        {
            return ModCompatRegistry.IsFarClipOwnedExternally(cfg, _compat);
        }

        public bool IsShadowDistanceCompatActive(TurboConfig cfg)
        {
            return ModCompatRegistry.IsShadowDistanceOwnedExternally(cfg, _compat);
        }

        public bool IsMoreFpsCompatActive(TurboConfig cfg)
        {
            return ModCompatRegistry.IsMoreFpsOwnedExternally(cfg, _compat);
        }

        public bool IsMcsbCompatActive(TurboConfig cfg)
        {
            return ModCompatRegistry.IsMcsbOwnedExternally(cfg, _compat);
        }

        public string GetOwnershipSummary(TurboConfig cfg)
        {
            return ModCompatRegistry.FormatSummary(cfg, _compat);
        }

        public void DetectCompatMods()
        {
            CompatDetectionResult scanned = ModCompatRegistry.ScanInstalledPlugins();
            _compat.RenderItDetected = scanned.RenderItDetected;
            _compat.RenderItPlusDetected = scanned.RenderItPlusDetected;
            _compat.VisibilityControlDetected = scanned.VisibilityControlDetected;
            _compat.PropControlDetected = scanned.PropControlDetected;
            _compat.UlodDetected = scanned.UlodDetected;
            _compat.DynamicResModDetected = scanned.DynamicResModDetected;
            _compat.ThemeMixerDetected = scanned.ThemeMixerDetected;
            _compat.LightAndShadeDetected = scanned.LightAndShadeDetected;
            _compat.OtherLightingModDetected = scanned.OtherLightingModDetected;
            _compat.AcmeDetected = scanned.AcmeDetected;
            _compat.FpsBoosterDetected = scanned.FpsBoosterDetected;
            _compat.MoreFpsDetected = scanned.MoreFpsDetected;
            _compat.McsbDetected = scanned.McsbDetected;

            if (!_compatDetectionLogged && _compat.AnyDetected())
            {
                _compatDetectionLogged = true;
                SafetyGuard.Log("Compatibility mods detected: " +
                    "RenderIt=" + _compat.RenderItDetected +
                    ", RenderItPlus=" + _compat.RenderItPlusDetected +
                    ", VisibilityControl=" + _compat.VisibilityControlDetected +
                    ", PropControl=" + _compat.PropControlDetected +
                    ", ULOD=" + _compat.UlodDetected +
                    ", DynRes=" + _compat.DynamicResModDetected +
                    ", ThemeMixer=" + _compat.ThemeMixerDetected +
                    ", LightAndShade=" + _compat.LightAndShadeDetected +
                    ", OtherLighting=" + _compat.OtherLightingModDetected +
                    ", ACME=" + _compat.AcmeDetected +
                    ", FPSBooster=" + _compat.FpsBoosterDetected +
                    ", MoreFPS=" + _compat.MoreFpsDetected +
                    ", MCSB=" + _compat.McsbDetected);
                SafetyGuard.Log(ModCompatRegistry.FormatSummary(_lastCfg, _compat));
            }
        }

        public void ResetAdaptiveOverrides()
        {
            AdaptiveShadowDistMult = 1.0f;
            AdaptiveLodMult = 1.0f;
            AdaptiveShadowCascadesOverride = 0;
        }

        public void ResetSessionCaptures()
        {
            _lastCfg = null;
            _capturedAsyncUpload = false;
            _capturedSoftParticles = false;
            _capturedPostFx = false;
            _capturedLayerCull = false;
            _capturedFarClip = false;
            _capturedPixelLightCount = false;
            _capturedReflectionProbes = false;
            _capturedSoftVegetation = false;
            _capturedShadowResolution = false;
            _capturedMasterTextureLimit = false;
            _capturedLodBias = false;
            _capturedShadowCascades = false;
            _capturedShadowDist = false;
            _capturedCamShadowDist = false;

            _appliedAsyncUpload = false;
            _appliedSoftParticles = false;
            _appliedPostFx = false;
            _appliedLayerCull = false;
            _appliedPropLayerCull = false;
            _appliedFarClip = false;
            _appliedPixelLightCount = false;
            _appliedReflectionProbes = false;
            _appliedSoftVegetation = false;
            _appliedShadowResolution = false;
            _appliedMasterTextureLimit = false;
            _appliedLodBias = false;
            _appliedShadowCascades = false;
            _appliedShadowDist = false;
            _appliedBuildingLod = false;
            _appliedTreeLod = false;
            _appliedPropLod = false;
            _appliedVehicleLod = false;
            _appliedBuildingMaxPropDist = false;

            _prefabsCaptured = false;
            _compat.Reset();
            _compatDetectionLogged = false;
            _origPostFxState.Clear();
            _disabledPostFx.Clear();
            _origBuildingLod.Clear();
            _origTreeLod.Clear();
            _origPropLod.Clear();
            _origVehicleLod.Clear();
            _lastAppliedBuildMult = -1f;
            _lastAppliedTreeMult = -1f;
            _lastAppliedPropLodMult = -1f;
            _lastAppliedPropMaxMult = -1f;
            _lastAppliedVehMult = -1f;
        }

        private void EnsureAsyncUploadCaptured()
        {
            if (_capturedAsyncUpload) return;
            _origAsyncUploadBuf = QualitySettings.asyncUploadBufferSize;
            _origAsyncUploadSlice = QualitySettings.asyncUploadTimeSlice;
            _origMaxQueuedFrames = QualitySettings.maxQueuedFrames;
            _capturedAsyncUpload = true;
        }

        private void EnsureSoftParticlesCaptured()
        {
            if (_capturedSoftParticles) return;
            _origSoftParticles = QualitySettings.softParticles;
            _capturedSoftParticles = true;
        }

        private void EnsurePostFxCaptured()
        {
            if (_capturedPostFx) return;
            CameraController cc = CameraControllerRef.Get();
            if (cc == null || cc.m_NormalPostChain == null) return;
            for (int i = 0; i < cc.m_NormalPostChain.Length; i++)
            {
                MonoBehaviour mb = cc.m_NormalPostChain[i];
                if (mb != null && !_origPostFxState.ContainsKey(mb))
                    _origPostFxState[mb] = mb.enabled;
            }
            _capturedPostFx = true;
        }

        private void EnsureLayerCullCaptured(Camera cam)
        {
            if (_capturedLayerCull || cam == null) return;
            _origLayerCullDistances = (float[])cam.layerCullDistances.Clone();
            _origLayerCullSpherical = cam.layerCullSpherical;
            _capturedLayerCull = true;
        }

        private void EnsureFarClipCaptured(Camera cam)
        {
            if (_capturedFarClip || cam == null) return;
            _origFarClipPlane = cam.farClipPlane;
            _capturedFarClip = true;
        }

        private void EnsurePixelLightCaptured()
        {
            if (_capturedPixelLightCount) return;
            _origPixelLightCount = QualitySettings.pixelLightCount;
            _capturedPixelLightCount = true;
        }

        private void EnsureReflectionProbesCaptured()
        {
            if (_capturedReflectionProbes) return;
            _origRealtimeReflectionProbes = QualitySettings.realtimeReflectionProbes;
            _capturedReflectionProbes = true;
        }

        private void EnsureSoftVegetationCaptured()
        {
            if (_capturedSoftVegetation) return;
            _origSoftVegetation = QualitySettings.softVegetation;
            _capturedSoftVegetation = true;
        }

        private void EnsureShadowResolutionCaptured()
        {
            if (_capturedShadowResolution) return;
            _origShadowResolution = QualitySettings.shadowResolution;
            _capturedShadowResolution = true;
        }

        private void EnsureMasterTextureLimitCaptured()
        {
            if (_capturedMasterTextureLimit) return;
            _origMasterTextureLimit = QualitySettings.masterTextureLimit;
            _capturedMasterTextureLimit = true;
        }

        private void EnsureLodBiasCaptured()
        {
            if (_capturedLodBias) return;
            _origLodBias = QualitySettings.lodBias;
            _capturedLodBias = true;
        }

        private void EnsureShadowCascadesCaptured()
        {
            if (_capturedShadowCascades) return;
            _origShadowCascades = QualitySettings.shadowCascades;
            _origShadowCascade2Split = QualitySettings.shadowCascade2Split;
            _capturedShadowCascades = true;
        }

        private void EnsureShadowDistCaptured(CameraController cc)
        {
            if (!_capturedShadowDist)
            {
                _origShadowDistance = QualitySettings.shadowDistance;
                _capturedShadowDist = true;
            }
            if (!_capturedCamShadowDist && cc != null)
            {
                _origCamMaxShadowDist = cc.m_maxShadowDistance;
                _capturedCamShadowDist = true;
            }
        }

        public void CaptureVanilla()
        {
            // Read-only baseline helper kept for backward compatibility; mutations also lazy-capture before first write.
            EnsureShadowCascadesCaptured();
            EnsureShadowDistCaptured(CameraControllerRef.Get());
            EnsureLodBiasCaptured();
            EnsureSoftParticlesCaptured();
            EnsureAsyncUploadCaptured();
            EnsurePixelLightCaptured();
            EnsureReflectionProbesCaptured();
            EnsureSoftVegetationCaptured();
            EnsureShadowResolutionCaptured();
            EnsureMasterTextureLimitCaptured();
            EnsurePostFxCaptured();
            Camera cam = CameraControllerRef.GetCityCamera();
            if (cam != null)
            {
                EnsureLayerCullCaptured(cam);
                EnsureFarClipCaptured(cam);
            }
            SafetyGuard.Log("Captured baseline GPU state: cascades=" + _origShadowCascades +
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
            if (cfg == null) return;
            _lastCfg = cfg;

            if (!cfg.Enabled)
            {
                RestoreVanilla(cfg);
                return;
            }

            bool shadowLightCompat = IsShadowLightingCompatActive(cfg);
            bool lodCompat = IsLodVisibilityCompatActive(cfg);
            bool propCompat = IsPropVisibilityCompatActive(cfg);
            bool farClipCompat = IsFarClipCompatActive(cfg);

            // Release Turbo ownership flags immediately if an external mod now owns a domain (never overwrite external values).
            if (shadowLightCompat) ReleaseShadowLightingOwnership();
            if (lodCompat) ReleaseLodVisibilityOwnership();
            else if (propCompat) ReleasePropVisibilityOwnership();
            if (farClipCompat) ReleaseFarClipOwnership();

            // 1. PCIe 3.0 x4 / async upload tuning (safe across lighting/LOD mods)
            if (cfg.EnablePcieUploadTuning && !SafetyGuard.IsTripped("GpuOptimizer.PcieUpload"))
            {
                SafetyGuard.RunSafe("GpuOptimizer.PcieUpload", delegate
                {
                    EnsureAsyncUploadCaptured();
                    QualitySettings.asyncUploadBufferSize = cfg.AsyncUploadBufferSizeMB;
                    QualitySettings.asyncUploadTimeSlice = cfg.AsyncUploadTimeSliceMs;
                    QualitySettings.maxQueuedFrames = cfg.MaxQueuedFrames;
                    _appliedAsyncUpload = true;
                });
            }
            else if (_appliedAsyncUpload)
            {
                RestoreAsyncUpload();
            }

            // 2. Post-processing trim (hands off when lighting/shadow mod is active)
            if (!shadowLightCompat && !cfg.LockPostProcessing)
            {
                SafetyGuard.RunSafe("GpuOptimizer.PostFx", delegate
                {
                    bool disableSoftParticles = cfg.EnablePostFxTrim && cfg.DisableSoftParticles;
                    if (disableSoftParticles)
                    {
                        EnsureSoftParticlesCaptured();
                        QualitySettings.softParticles = false;
                        _appliedSoftParticles = true;
                    }
                    else if (_appliedSoftParticles)
                    {
                        RestoreSoftParticles();
                    }

                    bool wantAnyPostTrim = cfg.EnablePostFxTrim && (cfg.DisableTiltShift || cfg.DisableFilmGrain);
                    if (wantAnyPostTrim)
                    {
                        EnsurePostFxCaptured();
                        bool anyDisabled = false;
                        foreach (KeyValuePair<MonoBehaviour, bool> kv in _origPostFxState)
                        {
                            MonoBehaviour mb = kv.Key;
                            if (mb == null) continue;
                            string typeName = mb.GetType().Name;
                            bool shouldDisable =
                                (cfg.DisableTiltShift && typeName.IndexOf("TiltShift", StringComparison.OrdinalIgnoreCase) >= 0) ||
                                (cfg.DisableFilmGrain && typeName.IndexOf("FilmGrain", StringComparison.OrdinalIgnoreCase) >= 0);
                            if (shouldDisable && kv.Value)
                            {
                                mb.enabled = false;
                                if (!_disabledPostFx.Contains(mb)) _disabledPostFx.Add(mb);
                                anyDisabled = true;
                            }
                            else if (_disabledPostFx.Contains(mb))
                            {
                                mb.enabled = kv.Value;
                                _disabledPostFx.Remove(mb);
                            }
                        }
                        _appliedPostFx = anyDisabled || _disabledPostFx.Count > 0;
                    }
                    else if (_appliedPostFx)
                    {
                        RestorePostFx();
                    }
                });
            }

            // 3. Spherical layer culling + farClipPlane trim (real city camera)
            SafetyGuard.RunSafe("GpuOptimizer.LayerCull", delegate
            {
                Camera cam = CameraControllerRef.GetCityCamera();
                if (cam == null) return;

                if (!lodCompat && cfg.EnableLayerCulling)
                {
                    EnsureLayerCullCaptured(cam);
                    float[] dists = (float[])(_origLayerCullDistances != null ? _origLayerCullDistances.Clone() : new float[32]);
                    int propsLayer = LayerMask.NameToLayer("Props");
                    int citizensLayer = LayerMask.NameToLayer("Citizens");
                    int vehiclesLayer = LayerMask.NameToLayer("Vehicles");
                    int treesLayer = LayerMask.NameToLayer("Trees");
                    if (!propCompat && propsLayer >= 0 && propsLayer < 32)
                    {
                        dists[propsLayer] = cfg.PropCullDistance * AdaptiveLodMult;
                        _appliedPropLayerCull = true;
                    }
                    else
                    {
                        _appliedPropLayerCull = false;
                    }
                    if (citizensLayer >= 0 && citizensLayer < 32) dists[citizensLayer] = cfg.CitizenCullDistance * AdaptiveLodMult;
                    if (vehiclesLayer >= 0 && vehiclesLayer < 32) dists[vehiclesLayer] = cfg.VehicleCullDistance * AdaptiveLodMult;
                    if (treesLayer >= 0 && treesLayer < 32) dists[treesLayer] = cfg.TreeCullDistance * AdaptiveLodMult;
                    cam.layerCullDistances = dists;
                    cam.layerCullSpherical = true;
                    _appliedLayerCull = true;
                }
                else if (!lodCompat && _appliedLayerCull)
                {
                    RestoreLayerCull();
                }

                if (!farClipCompat)
                {
                    if (cfg.EnableFarClipTrim)
                    {
                        EnsureFarClipCaptured(cam);
                        cam.farClipPlane = Mathf.Min(_origFarClipPlane, cfg.FarClipDistance);
                        _appliedFarClip = true;
                    }
                    else if (_appliedFarClip)
                    {
                        RestoreFarClip();
                    }
                }
            });

            // 3b. Explicit Iter2 GPU/VRAM toggles (hands off when lighting/shadow mod is active)
            if (!shadowLightCompat)
            {
                SafetyGuard.RunSafe("GpuOptimizer.Iter2", delegate
                {
                    if (cfg.EnablePixelLightTuning)
                    {
                        EnsurePixelLightCaptured();
                        QualitySettings.pixelLightCount = cfg.PixelLightCount;
                        _appliedPixelLightCount = true;
                    }
                    else if (_appliedPixelLightCount)
                    {
                        RestorePixelLight();
                    }

                    if (cfg.DisableRealtimeReflectionProbes)
                    {
                        EnsureReflectionProbesCaptured();
                        QualitySettings.realtimeReflectionProbes = false;
                        _appliedReflectionProbes = true;
                    }
                    else if (_appliedReflectionProbes)
                    {
                        RestoreReflectionProbes();
                    }

                    if (cfg.DisableSoftVegetation)
                    {
                        EnsureSoftVegetationCaptured();
                        QualitySettings.softVegetation = false;
                        _appliedSoftVegetation = true;
                    }
                    else if (_appliedSoftVegetation)
                    {
                        RestoreSoftVegetation();
                    }

                    if (cfg.CapShadowResolutionHigh && !cfg.LockShadowQuality)
                    {
                        EnsureShadowResolutionCaptured();
                        if (QualitySettings.shadowResolution == ShadowResolution.VeryHigh)
                        {
                            QualitySettings.shadowResolution = ShadowResolution.High;
                            _appliedShadowResolution = true;
                        }
                    }
                    else if (_appliedShadowResolution)
                    {
                        RestoreShadowResolution();
                    }
                });
            }

            // 3c. VRAM Saver (explicit opt-in; never auto-enabled)
            SafetyGuard.RunSafe("GpuOptimizer.VramSaver", delegate
            {
                if (cfg.EnableVramSaver)
                {
                    EnsureMasterTextureLimitCaptured();
                    if (QualitySettings.masterTextureLimit != 1)
                        QualitySettings.masterTextureLimit = 1;
                    _appliedMasterTextureLimit = true;
                }
                else if (_appliedMasterTextureLimit)
                {
                    RestoreMasterTextureLimit();
                }
            });

            // 4. Unity & Prefab LOD tuning (hands off when ULOD / Visibility Control is active)
            if (!lodCompat && !cfg.LockLodBias)
            {
                if (cfg.EnableLodTuning)
                {
                    EnsureLodBiasCaptured();
                    QualitySettings.lodBias = Mathf.Clamp(cfg.UnityLodBias * AdaptiveLodMult, 0.6f, 3.0f);
                    _appliedLodBias = true;
                    ApplyPrefabLod(
                        cfg.BuildingLodMultiplier * AdaptiveLodMult,
                        cfg.TreeLodMultiplier * AdaptiveLodMult,
                        cfg.PropLodMultiplier * AdaptiveLodMult,
                        cfg.PropMaxDistanceMultiplier,
                        cfg.VehicleLodMultiplier * AdaptiveLodMult,
                        !propCompat);
                }
                else
                {
                    RestoreLodBias();
                    RestorePrefabLod(true, !propCompat);
                }
            }

            bool allowSmartShadowRestore = cfg.OverrideExternalShadows || (!shadowLightCompat && !lodCompat && !farClipCompat);
            bool allowCascadeRestore = cfg.OverrideExternalShadows || !shadowLightCompat;
            if (allowSmartShadowRestore && !cfg.EnableSmartShadows && _appliedShadowDist)
                RestoreShadowDistance();
            if (allowCascadeRestore && !cfg.EnableSmartShadows && _appliedShadowCascades)
                RestoreShadowCascades();
        }

        public void UpdatePerFrame(TurboConfig cfg)
        {
            if (cfg == null) return;
            _lastCfg = cfg;
            if (SafetyGuard.IsTripped("GpuOptimizer.Shadows")) return;

            bool overrideShadows = cfg.OverrideExternalShadows;
            bool shadowLightCompat = IsShadowLightingCompatActive(cfg);
            if (shadowLightCompat && !overrideShadows)
            {
                ReleaseShadowLightingOwnership();
                return;
            }

            bool lodCompat = IsLodVisibilityCompatActive(cfg);
            bool farClipCompat = IsFarClipCompatActive(cfg);
            bool shadowDistBlocked = !overrideShadows && (shadowLightCompat || lodCompat || farClipCompat);
            bool shadowCascadesBlocked = !overrideShadows && shadowLightCompat;
            if (!cfg.Enabled || !cfg.EnableSmartShadows)
            {
                if (!shadowDistBlocked && _appliedShadowDist) RestoreShadowDistance();
                if (!shadowCascadesBlocked && _appliedShadowCascades) RestoreShadowCascades();
                return;
            }
            if (shadowDistBlocked && _appliedShadowDist)
            {
                _appliedShadowDist = false;
            }

            try
            {
                ApplyFrameShadows(cfg, shadowDistBlocked, shadowCascadesBlocked);
                SafetyGuard.RecordSuccess("GpuOptimizer.Shadows");
            }
            catch (Exception ex) { SafetyGuard.RecordError("GpuOptimizer.Shadows", ex); }
        }

        private void ApplyFrameShadows(TurboConfig cfg, bool shadowDistBlocked, bool shadowCascadesBlocked)
        {
            CameraController cc = CameraControllerRef.Get();
            if (cc == null) return;

            // Scale shadow distance smoothly with camera altitude (zoom level)
            float zoom = Mathf.Clamp(cc.m_currentSize, 40f, 3000f);
            float t = Mathf.InverseLerp(80f, 1400f, zoom);

            if (!shadowDistBlocked)
            {
                EnsureShadowDistCaptured(cc);
                float targetDist = Mathf.Lerp(cfg.ShadowBaseDistance, cfg.ShadowMaxZoomDistance, t) * AdaptiveShadowDistMult;
                targetDist = Mathf.Clamp(targetDist, 140f, 2500f);
                if (Mathf.Abs(QualitySettings.shadowDistance - targetDist) > 1f)
                    QualitySettings.shadowDistance = targetDist;
                cc.m_maxShadowDistance = targetDist;
                _appliedShadowDist = true;
            }

            // Adaptive locks live in AdaptiveQualityEngine so manual Smart Shadows remain responsive.
            if (!shadowCascadesBlocked)
            {
                EnsureShadowCascadesCaptured();
                int wantCascades = AdaptiveShadowCascadesOverride > 0 ? AdaptiveShadowCascadesOverride : cfg.ShadowCascades;
                if (zoom > 1000f && wantCascades > 2 && cfg.Profile != TurboProfile.MaximumQuality)
                    wantCascades = 2;
                if (QualitySettings.shadowCascades != wantCascades)
                {
                    QualitySettings.shadowCascades = wantCascades;
                    if (wantCascades == 2) QualitySettings.shadowCascade2Split = cfg.ShadowCascade2Split;
                }
                _appliedShadowCascades = true;
            }
        }

        private void ApplyPrefabLod(float buildMult, float treeMult, float propLodMult, float propMaxMult, float vehMult, bool allowProps)
        {
            if (!_prefabsCaptured) CapturePrefabs();
            if (!_prefabsCaptured) return;

            bool needPropChange = allowProps && (
                !_appliedPropLod ||
                !_appliedBuildingMaxPropDist ||
                Mathf.Abs(propLodMult - _lastAppliedPropLodMult) >= 0.02f ||
                Mathf.Abs(propMaxMult - _lastAppliedPropMaxMult) >= 0.02f);

            bool needNonPropChange =
                !_appliedBuildingLod ||
                !_appliedTreeLod ||
                !_appliedVehicleLod ||
                Mathf.Abs(buildMult - _lastAppliedBuildMult) >= 0.02f ||
                Mathf.Abs(treeMult - _lastAppliedTreeMult) >= 0.02f ||
                Mathf.Abs(vehMult - _lastAppliedVehMult) >= 0.02f;

            if (!needPropChange && !needNonPropChange) return;

            bool dirtyBuildings = false;
            bool dirtyTrees = false;
            bool dirtyProps = false;
            bool dirtyVehicles = false;

            SafetyGuard.RunSafe("GpuOptimizer.PrefabLod", delegate
            {
                foreach (KeyValuePair<BuildingInfo, Vector3> kv in _origBuildingLod)
                {
                    if (kv.Key == null) continue;
                    kv.Key.m_minLodDistance = Mathf.Max(60f, kv.Value.x * buildMult);
                    kv.Key.m_maxLodDistance = Mathf.Max(120f, kv.Value.y * buildMult);
                    if (allowProps)
                    {
                        float maxProp = propMaxMult >= 1.0f
                            ? (kv.Value.z * propMaxMult)
                            : Mathf.Max(Mathf.Min(kv.Value.z, 150f), kv.Value.z * propMaxMult);
                        kv.Key.m_maxPropDistance = maxProp;
                        _appliedBuildingMaxPropDist = true;
                        dirtyProps = true;
                    }
                    dirtyBuildings = true;
                }
                _appliedBuildingLod = true;

                foreach (KeyValuePair<TreeInfo, float> kv in _origTreeLod)
                {
                    if (kv.Key == null) continue;
                    kv.Key.m_lodRenderDistance = Mathf.Max(50f, kv.Value * treeMult);
                    dirtyTrees = true;
                }
                _appliedTreeLod = true;

                if (allowProps)
                {
                    foreach (KeyValuePair<PropInfo, Vector2> kv in _origPropLod)
                    {
                        if (kv.Key == null) continue;
                        // Preserve 0f m_lodRenderDistance used by decals / no-LOD surface props.
                        kv.Key.m_lodRenderDistance = kv.Value.x > 0f
                            ? Mathf.Max(Mathf.Min(kv.Value.x, 40f), kv.Value.x * propLodMult)
                            : 0f;
                        float maxDist = propMaxMult >= 1.0f
                            ? (kv.Value.y * propMaxMult)
                            : Mathf.Max(Mathf.Min(kv.Value.y, 180f), kv.Value.y * propMaxMult);
                        kv.Key.m_maxRenderDistance = maxDist;
                        dirtyProps = true;
                    }
                    _appliedPropLod = true;
                    _lastAppliedPropLodMult = propLodMult;
                    _lastAppliedPropMaxMult = propMaxMult;
                }

                foreach (KeyValuePair<VehicleInfo, Vector2> kv in _origVehicleLod)
                {
                    if (kv.Key == null) continue;
                    kv.Key.m_lodRenderDistance = Mathf.Max(40f, kv.Value.x * vehMult);
                    kv.Key.m_maxRenderDistance = Mathf.Max(120f, kv.Value.y * vehMult);
                    dirtyVehicles = true;
                }
                _appliedVehicleLod = true;

                _lastAppliedBuildMult = buildMult;
                _lastAppliedTreeMult = treeMult;
                _lastAppliedVehMult = vehMult;

                RefreshRenderGroups(dirtyBuildings, dirtyTrees, dirtyProps, dirtyVehicles);
            });
        }

        private void RestorePrefabLod(bool restoreNonProps, bool restoreProps)
        {
            bool dirtyBuildings = false;
            bool dirtyTrees = false;
            bool dirtyProps = false;
            bool dirtyVehicles = false;

            if (restoreNonProps && _appliedBuildingLod)
            {
                foreach (KeyValuePair<BuildingInfo, Vector3> kv in _origBuildingLod)
                {
                    if (kv.Key == null) continue;
                    kv.Key.m_minLodDistance = kv.Value.x;
                    kv.Key.m_maxLodDistance = kv.Value.y;
                    if (restoreProps && _appliedBuildingMaxPropDist)
                        kv.Key.m_maxPropDistance = kv.Value.z;
                    dirtyBuildings = true;
                }
                _appliedBuildingLod = false;
                if (restoreProps && _appliedBuildingMaxPropDist)
                {
                    _appliedBuildingMaxPropDist = false;
                    dirtyProps = true;
                }
            }
            else if (restoreProps && _appliedBuildingMaxPropDist)
            {
                foreach (KeyValuePair<BuildingInfo, Vector3> kv in _origBuildingLod)
                {
                    if (kv.Key == null) continue;
                    kv.Key.m_maxPropDistance = kv.Value.z;
                    dirtyProps = true;
                }
                _appliedBuildingMaxPropDist = false;
            }

            if (restoreNonProps && _appliedTreeLod)
            {
                foreach (KeyValuePair<TreeInfo, float> kv in _origTreeLod)
                {
                    if (kv.Key == null) continue;
                    kv.Key.m_lodRenderDistance = kv.Value;
                    dirtyTrees = true;
                }
                _appliedTreeLod = false;
            }

            if (restoreProps && _appliedPropLod)
            {
                foreach (KeyValuePair<PropInfo, Vector2> kv in _origPropLod)
                {
                    if (kv.Key == null) continue;
                    kv.Key.m_lodRenderDistance = kv.Value.x;
                    kv.Key.m_maxRenderDistance = kv.Value.y;
                    dirtyProps = true;
                }
                _appliedPropLod = false;
                _lastAppliedPropLodMult = -1f;
                _lastAppliedPropMaxMult = -1f;
            }

            if (restoreNonProps && _appliedVehicleLod)
            {
                foreach (KeyValuePair<VehicleInfo, Vector2> kv in _origVehicleLod)
                {
                    if (kv.Key == null) continue;
                    kv.Key.m_lodRenderDistance = kv.Value.x;
                    kv.Key.m_maxRenderDistance = kv.Value.y;
                    dirtyVehicles = true;
                }
                _appliedVehicleLod = false;
            }

            if (restoreNonProps)
            {
                _lastAppliedBuildMult = -1f;
                _lastAppliedTreeMult = -1f;
                _lastAppliedVehMult = -1f;
            }

            if (dirtyBuildings || dirtyTrees || dirtyProps || dirtyVehicles)
                RefreshRenderGroups(dirtyBuildings, dirtyTrees, dirtyProps, dirtyVehicles);
        }

        private static void RefreshRenderGroups(bool buildings, bool trees, bool props, bool vehicles)
        {
            if (!buildings && !trees && !props && !vehicles) return;
            SafetyGuard.RunSafe("GpuOptimizer.RefreshRenderGroups", delegate
            {
                if (!RenderManager.exists) return;
                RenderGroup[] groups = RenderManager.instance.m_groups;
                if (groups == null) return;

                int buildingsLayer = buildings ? LayerMask.NameToLayer("Buildings") : -1;
                int treesLayer = trees ? LayerMask.NameToLayer("Trees") : -1;
                int propsLayer = props ? LayerMask.NameToLayer("Props") : -1;
                int vehiclesLayer = vehicles ? LayerMask.NameToLayer("Vehicles") : -1;

                if (buildingsLayer < 0 && treesLayer < 0 && propsLayer < 0 && vehiclesLayer < 0) return;

                for (int i = 0; i < groups.Length; i++)
                {
                    RenderGroup group = groups[i];
                    if (group == null) continue;
                    bool touched = false;
                    if (buildingsLayer >= 0) { group.SetLayerDataDirty(buildingsLayer); touched = true; }
                    if (treesLayer >= 0) { group.SetLayerDataDirty(treesLayer); touched = true; }
                    if (propsLayer >= 0) { group.SetLayerDataDirty(propsLayer); touched = true; }
                    if (vehiclesLayer >= 0) { group.SetLayerDataDirty(vehiclesLayer); touched = true; }
                    if (touched) group.UpdateMeshData();
                }
            });
        }

        private void ReleaseShadowLightingOwnership()
        {
            _appliedSoftParticles = false;
            _appliedPostFx = false;
            _disabledPostFx.Clear();
            _appliedPixelLightCount = false;
            _appliedReflectionProbes = false;
            _appliedSoftVegetation = false;
            _appliedShadowResolution = false;
            _appliedShadowCascades = false;
            _appliedShadowDist = false;
        }

        private void ReleaseLodVisibilityOwnership()
        {
            _appliedLayerCull = false;
            _appliedPropLayerCull = false;
            _appliedLodBias = false;
            _appliedShadowDist = false;
            _appliedBuildingLod = false;
            _appliedTreeLod = false;
            _appliedPropLod = false;
            _appliedVehicleLod = false;
            _appliedBuildingMaxPropDist = false;
            _lastAppliedBuildMult = -1f;
            _lastAppliedTreeMult = -1f;
            _lastAppliedPropLodMult = -1f;
            _lastAppliedPropMaxMult = -1f;
            _lastAppliedVehMult = -1f;
        }

        private void ReleasePropVisibilityOwnership()
        {
            _appliedPropLayerCull = false;
            _appliedPropLod = false;
            _appliedBuildingMaxPropDist = false;
            _lastAppliedPropLodMult = -1f;
            _lastAppliedPropMaxMult = -1f;
        }

        private void ReleaseFarClipOwnership()
        {
            _appliedFarClip = false;
            _appliedShadowDist = false;
        }

        private void RestoreAsyncUpload()
        {
            if (!_appliedAsyncUpload || !_capturedAsyncUpload) return;
            QualitySettings.asyncUploadBufferSize = _origAsyncUploadBuf;
            QualitySettings.asyncUploadTimeSlice = _origAsyncUploadSlice;
            QualitySettings.maxQueuedFrames = _origMaxQueuedFrames;
            _appliedAsyncUpload = false;
        }

        private void RestoreSoftParticles()
        {
            if (!_appliedSoftParticles || !_capturedSoftParticles) return;
            QualitySettings.softParticles = _origSoftParticles;
            _appliedSoftParticles = false;
        }

        private void RestorePostFx()
        {
            if (!_appliedPostFx) return;
            for (int i = 0; i < _disabledPostFx.Count; i++)
            {
                MonoBehaviour mb = _disabledPostFx[i];
                if (mb == null) continue;
                bool orig;
                if (_origPostFxState.TryGetValue(mb, out orig))
                    mb.enabled = orig;
            }
            _disabledPostFx.Clear();
            _appliedPostFx = false;
        }

        private void RestoreLayerCull()
        {
            if (!_appliedLayerCull) return;
            Camera cam = CameraControllerRef.GetCityCamera();
            if (cam == null) return;
            if (_origLayerCullDistances != null)
            {
                float[] restore = (float[])_origLayerCullDistances.Clone();
                int propsLayer = LayerMask.NameToLayer("Props");
                // Keep external Prop Control / props layer cull untouched when Turbo does not own it.
                if (!_appliedPropLayerCull && propsLayer >= 0 && propsLayer < 32)
                {
                    float[] live = cam.layerCullDistances;
                    if (live != null && live.Length > propsLayer)
                        restore[propsLayer] = live[propsLayer];
                }
                cam.layerCullDistances = restore;
            }
            cam.layerCullSpherical = _origLayerCullSpherical;
            _appliedLayerCull = false;
            _appliedPropLayerCull = false;
        }

        private void RestoreFarClip()
        {
            if (!_appliedFarClip || !_capturedFarClip) return;
            Camera cam = CameraControllerRef.GetCityCamera();
            if (cam == null) return;
            cam.farClipPlane = _origFarClipPlane;
            _appliedFarClip = false;
        }

        private void RestorePixelLight()
        {
            if (!_appliedPixelLightCount || !_capturedPixelLightCount) return;
            QualitySettings.pixelLightCount = _origPixelLightCount;
            _appliedPixelLightCount = false;
        }

        private void RestoreReflectionProbes()
        {
            if (!_appliedReflectionProbes || !_capturedReflectionProbes) return;
            QualitySettings.realtimeReflectionProbes = _origRealtimeReflectionProbes;
            _appliedReflectionProbes = false;
        }

        private void RestoreSoftVegetation()
        {
            if (!_appliedSoftVegetation || !_capturedSoftVegetation) return;
            QualitySettings.softVegetation = _origSoftVegetation;
            _appliedSoftVegetation = false;
        }

        private void RestoreShadowResolution()
        {
            if (!_appliedShadowResolution || !_capturedShadowResolution) return;
            QualitySettings.shadowResolution = _origShadowResolution;
            _appliedShadowResolution = false;
        }

        private void RestoreMasterTextureLimit()
        {
            if (!_appliedMasterTextureLimit || !_capturedMasterTextureLimit) return;
            QualitySettings.masterTextureLimit = _origMasterTextureLimit;
            _appliedMasterTextureLimit = false;
        }

        private void RestoreLodBias()
        {
            if (!_appliedLodBias || !_capturedLodBias) return;
            QualitySettings.lodBias = _origLodBias;
            _appliedLodBias = false;
        }

        private void RestoreShadowCascades()
        {
            if (!_appliedShadowCascades || !_capturedShadowCascades) return;
            QualitySettings.shadowCascades = _origShadowCascades;
            QualitySettings.shadowCascade2Split = _origShadowCascade2Split;
            _appliedShadowCascades = false;
        }

        private void RestoreShadowDistance()
        {
            if (!_appliedShadowDist) return;
            if (_capturedShadowDist)
                QualitySettings.shadowDistance = _origShadowDistance;
            CameraController cc = CameraControllerRef.Get();
            if (cc != null && _capturedCamShadowDist && _origCamMaxShadowDist > 0f)
                cc.m_maxShadowDistance = _origCamMaxShadowDist;
            _appliedShadowDist = false;
        }

        public void RestoreVanilla()
        {
            RestoreVanilla(_lastCfg);
        }

        public void RestoreVanilla(TurboConfig cfg)
        {
            bool shadowLightCompat = IsShadowLightingCompatActive(cfg);
            bool lodCompat = IsLodVisibilityCompatActive(cfg);
            bool propCompat = IsPropVisibilityCompatActive(cfg);
            bool farClipCompat = IsFarClipCompatActive(cfg);

            // Golden Rollback Rule: release ownership flags for externally-owned domains WITHOUT writing over them.
            if (shadowLightCompat) ReleaseShadowLightingOwnership();
            if (lodCompat) ReleaseLodVisibilityOwnership();
            else if (propCompat) ReleasePropVisibilityOwnership();
            if (farClipCompat) ReleaseFarClipOwnership();

            // Always safe for Turbo-owned non-conflicting properties
            if (_appliedAsyncUpload) RestoreAsyncUpload();
            if (!farClipCompat && _appliedFarClip) RestoreFarClip();
            if (_appliedMasterTextureLimit) RestoreMasterTextureLimit();

            if (!shadowLightCompat)
            {
                if (_appliedShadowCascades) RestoreShadowCascades();
                if (_appliedSoftParticles) RestoreSoftParticles();
                if (_appliedPostFx) RestorePostFx();
                if (_appliedPixelLightCount) RestorePixelLight();
                if (_appliedReflectionProbes) RestoreReflectionProbes();
                if (_appliedSoftVegetation) RestoreSoftVegetation();
                if (_appliedShadowResolution) RestoreShadowResolution();
            }

            if (!lodCompat)
            {
                if (!shadowLightCompat && !farClipCompat && _appliedShadowDist) RestoreShadowDistance();
                if (_appliedLodBias) RestoreLodBias();
                if (_appliedLayerCull) RestoreLayerCull();
                if (_appliedBuildingLod || _appliedTreeLod || _appliedPropLod || _appliedVehicleLod || _appliedBuildingMaxPropDist)
                    RestorePrefabLod(true, !propCompat);
            }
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

        public static Camera GetCityCamera()
        {
            CameraController cc = Get();
            if (cc != null)
            {
                if (cc.m_camera != null) return cc.m_camera;
                Camera attached = cc.GetComponent<Camera>();
                if (attached != null) return attached;
            }
            return Camera.main;
        }

        public static void Clear() { _cached = null; }
    }
}
