using System;
using System.Reflection;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    public enum VisualPreset
    {
        Vanilla = 0,
        RealisticDaylight = 1,
        GoldenHour = 2,
        CrispNordic = 3
    }

    /// <summary>
    /// Zero-VRAM, ~0% FPS-cost visual realism engine inspired by Daylight Classic / Relight / Lumina.
    /// Tunes sun lighting, removes milky vanilla fog, polishes shadow contrast & bloom, and forces Anisotropic Filtering.
    /// Fully restorable to exact vanilla state at any time.
    /// </summary>
    public class VisualEnhancer
    {
        private bool _captured = false;
        private bool _appliedLighting = false;
        private bool _appliedFog = false;
        private bool _appliedShadowBloom = false;
        private float _refreshTimer = 0f;
        private TurboConfig _lastCfg;

        // Cached DayNightProperties
        private float _origExposure;
        private float _origSunIntensity;
        private float _origRayleigh;
        private float _origMie;
        private Color _origSkyTint;
        private Color _origGroundColor;
        private bool _hasDnp = false;

        // Cached sun Light
        private Light _sunLight;
        private float _origShadowStrength = 0.6f;
        private float _origShadowBias = 0.05f;
        private float _origShadowNormalBias = 0.4f;
        private bool _hasSunLight = false;

        // Cached Bloom (via reflection so we stay compatible across Unity/CS1 variants)
        private object _bloomObj;
        private MemberInfo _bloomIntensityMember;
        private MemberInfo _bloomThresholdMember;
        private float _origBloomIntensity = -1f;
        private float _origBloomThreshold = -1f;

        // Cached FogProperties
        private FogProperties _fog;
        private bool _origEdgeFog;
        private float _origEdgeFogDist;
        private float _origFogDensity;
        private float _origFogStart;
        private float _origFogDistance;
        private float _origColorDecay;
        private float _origScattering;
        private bool _hasFog = false;

        // Cached RenderProperties
        private RenderProperties _rp;
        private bool _origUseVolumeFog;
        private float _origVolumeFogDensity;
        private float _origRpEdgeFogDist;
        private float _origInscattering;
        private float _origPollutionFog;
        private bool _hasRp = false;

        // Cached QualitySettings
        private AnisotropicFiltering _origAniso;

        public void ResetSessionCapture()
        {
            _captured = false;
            _appliedLighting = false;
            _appliedFog = false;
            _appliedShadowBloom = false;
            _lastCfg = null;
            _hasDnp = false;
            _hasSunLight = false;
            _sunLight = null;
            _hasFog = false;
            _hasRp = false;
            _fog = null;
            _rp = null;
            _bloomObj = null;
            _origBloomIntensity = -1f;
            _origBloomThreshold = -1f;
            _refreshTimer = 0f;
        }

        public void CaptureVanilla()
        {
            if (_captured) return;
            _captured = true;
            _origAniso = QualitySettings.anisotropicFiltering;

            SafetyGuard.RunSafe("VisualEnhancer.Capture", delegate
            {
                DayNightProperties dnp = DayNightProperties.instance;
                if (dnp != null)
                {
                    _hasDnp = true;
                    _origExposure = dnp.m_Exposure;
                    _origSunIntensity = dnp.m_SunIntensity;
                    _origRayleigh = dnp.m_RayleighScattering;
                    _origMie = dnp.m_MieScattering;
                    _origSkyTint = dnp.m_SkyTint;
                    _origGroundColor = dnp.m_GroundColor;

                    Light sl = dnp.m_SunLight != null ? dnp.m_SunLight.GetComponent<Light>() : null;
                    if (sl != null)
                    {
                        _sunLight = sl;
                        _hasSunLight = true;
                        _origShadowStrength = sl.shadowStrength;
                        _origShadowBias = sl.shadowBias;
                        _origShadowNormalBias = sl.shadowNormalBias;
                    }

                    // m_Bloom may be a component reference on DayNightProperties
                    FieldInfo bf = typeof(DayNightProperties).GetField("m_Bloom", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
                    if (bf != null)
                    {
                        _bloomObj = bf.GetValue(dnp);
                        if (_bloomObj != null)
                        {
                            Type bt = _bloomObj.GetType();
                            _bloomIntensityMember = FindFloatMember(bt, new string[] { "bloomIntensity", "intensity", "m_bloomIntensity" });
                            _bloomThresholdMember = FindFloatMember(bt, new string[] { "bloomThreshold", "threshold", "m_bloomThreshold" });
                            if (_bloomIntensityMember != null) _origBloomIntensity = ReadFloat(_bloomObj, _bloomIntensityMember);
                            if (_bloomThresholdMember != null) _origBloomThreshold = ReadFloat(_bloomObj, _bloomThresholdMember);
                        }
                    }
                }

                _fog = UnityEngine.Object.FindObjectOfType<FogProperties>();
                if (_fog != null)
                {
                    _hasFog = true;
                    _origEdgeFog = _fog.m_edgeFog;
                    _origEdgeFogDist = _fog.m_EdgeFogDistance;
                    _origFogDensity = _fog.m_FogDensity;
                    _origFogStart = _fog.m_FogStart;
                    _origFogDistance = _fog.m_FogDistance;
                    _origColorDecay = _fog.m_ColorDecay;
                    _origScattering = _fog.m_Scattering;
                }

                _rp = UnityEngine.Object.FindObjectOfType<RenderProperties>();
                if (_rp != null)
                {
                    _hasRp = true;
                    _origUseVolumeFog = _rp.m_useVolumeFog;
                    _origVolumeFogDensity = _rp.m_volumeFogDensity;
                    _origRpEdgeFogDist = _rp.m_edgeFogDistance;
                    _origInscattering = _rp.m_inscatteringIntensity;
                    _origPollutionFog = _rp.m_pollutionFogIntensity;
                }

                SafetyGuard.Log("VisualEnhancer captured vanilla state (DNP=" + _hasDnp + ", Sun=" + _hasSunLight + ", Fog=" + _hasFog + ", RP=" + _hasRp + ", Bloom=" + (_origBloomIntensity >= 0f) + ", origExp=" + _origExposure.ToString("F2") + ", origSun=" + _origSunIntensity.ToString("F2") + ", origShadow=" + _origShadowStrength.ToString("F2") + ")");
            });
        }

        private static bool IsExternallyOwned(TurboConfig cfg)
        {
            return cfg != null && CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsThemeMixerCompatActive(cfg);
        }

        public void Apply(TurboConfig cfg)
        {
            if (cfg == null) return;
            _lastCfg = cfg;

            if (IsExternallyOwned(cfg))
            {
                // Release ownership without overwriting the external mod's live values.
                _appliedLighting = false;
                _appliedFog = false;
                _appliedShadowBloom = false;
                return;
            }

            if (!cfg.Enabled || cfg.VisualPreset == VisualPreset.Vanilla
                || !(cfg.EnableRealisticLighting || cfg.EnableCleanFog || cfg.EnableShadowBloomPolish))
            {
                RestoreVanilla(cfg);
                return;
            }

            if (!_captured) CaptureVanilla();

            // Relative multipliers against vanilla so brightness/reflections never blow out
            float rayleighMult = 0.92f;
            float mieMult = 0.55f;
            Color skyTint = new Color(0.46f, 0.53f, 0.65f, 1.0f);

            if (cfg.VisualPreset == VisualPreset.GoldenHour)
            {
                rayleighMult = 1.08f;
                mieMult = 0.78f;
                skyTint = new Color(0.58f, 0.49f, 0.42f, 1.0f);
            }
            else if (cfg.VisualPreset == VisualPreset.CrispNordic)
            {
                rayleighMult = 0.84f;
                mieMult = 0.45f;
                skyTint = new Color(0.42f, 0.50f, 0.62f, 1.0f);
            }

            if (cfg.EnableRealisticLighting && _hasDnp)
            {
                SafetyGuard.RunSafe("VisualEnhancer.Lighting", delegate
                {
                    DayNightProperties dnp = DayNightProperties.instance;
                    if (dnp == null) return;
                    dnp.m_Exposure = _origExposure * cfg.VisualExposureMult;
                    dnp.m_SunIntensity = _origSunIntensity * cfg.VisualSunMult;
                    dnp.m_RayleighScattering = _origRayleigh * rayleighMult;
                    dnp.m_MieScattering = _origMie * mieMult;
                    dnp.m_SkyTint = Color.Lerp(_origSkyTint, skyTint, 0.55f);
                    _appliedLighting = true;
                });
            }
            else if (_appliedLighting)
            {
                RestoreLighting();
                _appliedLighting = false;
            }

            if (cfg.EnableCleanFog)
            {
                SafetyGuard.RunSafe("VisualEnhancer.Fog", delegate
                {
                    if (_hasFog && _fog != null)
                    {
                        _fog.m_edgeFog = false;
                        _fog.m_EdgeFogDistance = Mathf.Max(8000f, _origEdgeFogDist);
                        _fog.m_FogDensity = _origFogDensity * cfg.VisualFogScale;
                        _fog.m_FogStart = Mathf.Max(_origFogStart, 500f);
                        _fog.m_FogDistance = Mathf.Max(_origFogDistance, 7500f);
                        _fog.m_ColorDecay = Mathf.Min(_origColorDecay, 0.22f);
                        _fog.m_Scattering = _origScattering * 0.45f;
                        _appliedFog = true;
                    }
                    if (_hasRp && _rp != null)
                    {
                        _rp.m_useVolumeFog = false;
                        _rp.m_volumeFogDensity = _origVolumeFogDensity * cfg.VisualFogScale;
                        _rp.m_edgeFogDistance = Mathf.Max(8000f, _origRpEdgeFogDist);
                        _rp.m_inscatteringIntensity = _origInscattering * 0.35f;
                        _rp.m_pollutionFogIntensity = _origPollutionFog * 0.6f;
                        _appliedFog = true;
                    }
                });
            }
            else if (_appliedFog)
            {
                RestoreFog();
                _appliedFog = false;
            }

            if (cfg.EnableShadowBloomPolish)
            {
                SafetyGuard.RunSafe("VisualEnhancer.ShadowBloom", delegate
                {
                    if (_hasSunLight && _sunLight != null)
                    {
                        _sunLight.shadowStrength = cfg.VisualShadowStrength;
                        _sunLight.shadowBias = 0.04f;
                        _sunLight.shadowNormalBias = 0.35f;
                    }
                    ApplySmartBloom(cfg);
                    QualitySettings.anisotropicFiltering = AnisotropicFiltering.ForceEnable;
                    _appliedShadowBloom = true;
                });
            }
            else if (_appliedShadowBloom)
            {
                RestoreShadowBloom();
                _appliedShadowBloom = false;
            }
        }

        private void ApplySmartBloom(TurboConfig cfg)
        {
            if (_bloomObj == null || _bloomIntensityMember == null || _origBloomIntensity < 0f) return;
            float night = 0f;
            if (DayNightProperties.instance != null)
                night = Mathf.Clamp01(DayNightProperties.instance.NightTime);
            float targetBloom = Mathf.Lerp(cfg.VisualDayBloom, cfg.VisualNightBloom, night);
            WriteFloat(_bloomObj, _bloomIntensityMember, targetBloom);
            if (_bloomThresholdMember != null && _origBloomThreshold >= 0f)
            {
                float targetThresh = Mathf.Lerp(1.35f, 0.95f, night);
                WriteFloat(_bloomObj, _bloomThresholdMember, targetThresh);
            }
        }

        public void UpdatePeriodic(float dt, TurboConfig cfg)
        {
            if (cfg == null) return;
            _lastCfg = cfg;
            if (IsExternallyOwned(cfg))
            {
                _appliedLighting = false;
                _appliedFog = false;
                _appliedShadowBloom = false;
                return;
            }
            if (!cfg.Enabled || cfg.VisualPreset == VisualPreset.Vanilla || !cfg.EnableShadowBloomPolish) return;
            _refreshTimer += dt;
            if (_refreshTimer < 0.5f) return; // 2 Hz guard against CS1 day/night loop overwriting shadowStrength/bloom
            _refreshTimer = 0f;
            if (SafetyGuard.IsTripped("VisualEnhancer.Periodic")) return;
            try
            {
                RefreshLighting(cfg);
                SafetyGuard.RecordSuccess("VisualEnhancer.Periodic");
            }
            catch (Exception ex) { SafetyGuard.RecordError("VisualEnhancer.Periodic", ex); }
        }

        private void RefreshLighting(TurboConfig cfg)
            {
                if (_hasSunLight && _sunLight != null)
                {
                    if (Mathf.Abs(_sunLight.shadowStrength - cfg.VisualShadowStrength) > 0.02f)
                        _sunLight.shadowStrength = cfg.VisualShadowStrength;
                }
                ApplySmartBloom(cfg);
        }

        private void RestoreLighting()
        {
            if (!_hasDnp || DayNightProperties.instance == null) return;
            DayNightProperties dnp = DayNightProperties.instance;
            dnp.m_Exposure = _origExposure;
            dnp.m_SunIntensity = _origSunIntensity;
            dnp.m_RayleighScattering = _origRayleigh;
            dnp.m_MieScattering = _origMie;
            dnp.m_SkyTint = _origSkyTint;
            dnp.m_GroundColor = _origGroundColor;
        }

        private void RestoreFog()
        {
            if (_hasFog && _fog != null)
            {
                _fog.m_edgeFog = _origEdgeFog;
                _fog.m_EdgeFogDistance = _origEdgeFogDist;
                _fog.m_FogDensity = _origFogDensity;
                _fog.m_FogStart = _origFogStart;
                _fog.m_FogDistance = _origFogDistance;
                _fog.m_ColorDecay = _origColorDecay;
                _fog.m_Scattering = _origScattering;
            }
            if (_hasRp && _rp != null)
            {
                _rp.m_useVolumeFog = _origUseVolumeFog;
                _rp.m_volumeFogDensity = _origVolumeFogDensity;
                _rp.m_edgeFogDistance = _origRpEdgeFogDist;
                _rp.m_inscatteringIntensity = _origInscattering;
                _rp.m_pollutionFogIntensity = _origPollutionFog;
            }
        }

        private void RestoreShadowBloom()
        {
            if (_hasSunLight && _sunLight != null)
            {
                _sunLight.shadowStrength = _origShadowStrength;
                _sunLight.shadowBias = _origShadowBias;
                _sunLight.shadowNormalBias = _origShadowNormalBias;
            }
            if (_bloomObj != null && _bloomIntensityMember != null && _origBloomIntensity >= 0f)
                WriteFloat(_bloomObj, _bloomIntensityMember, _origBloomIntensity);
            if (_bloomObj != null && _bloomThresholdMember != null && _origBloomThreshold >= 0f)
                WriteFloat(_bloomObj, _bloomThresholdMember, _origBloomThreshold);
            if (_captured)
                QualitySettings.anisotropicFiltering = _origAniso;
        }

        public void RestoreVanilla()
        {
            RestoreVanilla(_lastCfg);
        }

        public void RestoreVanilla(TurboConfig cfg)
        {
            if (IsExternallyOwned(cfg))
            {
                _appliedLighting = false;
                _appliedFog = false;
                _appliedShadowBloom = false;
                return;
            }
            if (!_captured) return;
            if (_appliedLighting)
            {
                RestoreLighting();
                _appliedLighting = false;
            }
            if (_appliedFog)
            {
                RestoreFog();
                _appliedFog = false;
            }
            if (_appliedShadowBloom)
            {
                RestoreShadowBloom();
                _appliedShadowBloom = false;
            }
        }

        private static MemberInfo FindFloatMember(Type t, string[] names)
        {
            for (int i = 0; i < names.Length; i++)
            {
                FieldInfo f = t.GetField(names[i], BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
                if (f != null && f.FieldType == typeof(float)) return f;
                PropertyInfo p = t.GetProperty(names[i], BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
                if (p != null && p.PropertyType == typeof(float) && p.CanRead && p.CanWrite) return p;
            }
            return null;
        }

        private static float ReadFloat(object obj, MemberInfo mi)
        {
            if (mi is FieldInfo) return (float)((FieldInfo)mi).GetValue(obj);
            return (float)((PropertyInfo)mi).GetValue(obj, null);
        }

        private static void WriteFloat(object obj, MemberInfo mi, float val)
        {
            if (mi is FieldInfo) ((FieldInfo)mi).SetValue(obj, val);
            else ((PropertyInfo)mi).SetValue(obj, val, null);
        }
    }
}
