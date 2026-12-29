using System;
using CS1Turbo.Optimizations;
using UnityEngine;

namespace CS1Turbo
{
    /// <summary>
    /// Closed-loop adaptive quality engine with hysteresis and stepped priority ladder.
    /// High visual impact items (dynamic res, shadow cascades) are adjusted last.
    /// </summary>
    public class AdaptiveQualityEngine
    {
        // Step 0 = full configured quality, Step 6 = max adaptive easing
        public const int MaxStep = 6;

        private int _currentStep = 0;
        private float _belowTimer = 0f;
        private float _aboveTimer = 0f;
        private string _status = "Idle";

        public int CurrentStep { get { return _currentStep; } }
        public string Status { get { return _status; } }

        public void Reset(GpuOptimizer gpu, TurboConfig cfg, DynamicResolution dynRes)
        {
            _currentStep = 0;
            _belowTimer = 0f;
            _aboveTimer = 0f;
            _status = "Idle";
            if (gpu != null) gpu.ResetAdaptiveOverrides();
            if (cfg == null) return;
            bool dynResCompat = gpu != null && gpu.IsDynResCompatActive(cfg);
            if (dynRes != null && cfg != null && !cfg.EnableDynamicResolution && !dynResCompat) dynRes.ApplyScale(1.0f);
        }

        public void Update(float dt, float smoothedFps, TurboConfig cfg, GpuOptimizer gpu, DynamicResolution dynRes)
        {
            if (!cfg.Enabled || !cfg.EnableAdaptiveQuality)
            {
                if (_currentStep != 0) Reset(gpu, cfg, dynRes);
                _status = "Off";
                return;
            }
            if (smoothedFps <= 1f) return;

            float lowThreshold = cfg.TargetFps - cfg.AdaptiveDowngradeMargin;
            float highThreshold = cfg.TargetFps + cfg.AdaptiveUpgradeMargin;

            int newStep = _currentStep;
            if (smoothedFps < lowThreshold)
            {
                _belowTimer += dt;
                _aboveTimer = 0f;
                if (_belowTimer >= cfg.AdaptiveDowngradeDelaySec && _currentStep < MaxStep)
                {
                    newStep = _currentStep + 1;
                    _belowTimer = 0f;
                }
            }
            else if (smoothedFps > highThreshold)
            {
                _aboveTimer += dt;
                _belowTimer = 0f;
                if (_aboveTimer >= cfg.AdaptiveUpgradeDelaySec && _currentStep > 0)
                {
                    newStep = _currentStep - 1;
                    _aboveTimer = 0f;
                }
            }
            else
            {
                _belowTimer = Mathf.Max(0f, _belowTimer - dt * 0.5f);
                _aboveTimer = Mathf.Max(0f, _aboveTimer - dt * 0.5f);
            }

            if (newStep != _currentStep)
            {
                _currentStep = newStep;
                ApplyStep(_currentStep, cfg, gpu, dynRes);
                SafetyGuard.Log("AdaptiveQuality step -> " + _currentStep + "/" + MaxStep + " (" + _status + ") @ " + smoothedFps.ToString("F1") + " FPS");
            }
        }

        public void ApplyStep(int step, TurboConfig cfg, GpuOptimizer gpu, DynamicResolution dynRes)
        {
            bool lodCompat = gpu != null && gpu.IsLodVisibilityCompatActive(cfg);
            bool propCompat = gpu != null && gpu.IsPropVisibilityCompatActive(cfg);
            bool shadowLightCompat = gpu != null && gpu.IsShadowLightingCompatActive(cfg);
            bool farClipCompat = gpu != null && gpu.IsFarClipCompatActive(cfg);
            bool dynResCompat = gpu != null && gpu.IsDynResCompatActive(cfg);
            bool lockShd = cfg.LockShadowDistance || lodCompat || shadowLightCompat || farClipCompat;
            bool lockCascades = cfg.LockShadowQuality || shadowLightCompat;
            bool lockLod = cfg.LockLodBias || lodCompat || propCompat;
            bool lockRes = cfg.LockResolutionScale || dynResCompat || !cfg.EnableDynamicResolution;

            float shadowMult = 1.0f;
            float lodMult = 1.0f;
            int cascadeOverride = 0;
            float resScale = (cfg.EnableDynamicResolution && !dynResCompat) ? cfg.ResolutionScale : 1.0f;

            // Priority ladder: lowest visual loss first
            if (step >= 1 && !lockShd) shadowMult = 0.80f;
            if (step >= 2 && !lockLod) lodMult = 0.85f;
            if (step >= 3 && !lockCascades) cascadeOverride = 2;
            if (step >= 3 && !lockShd) shadowMult = 0.65f;
            if (step >= 4 && !lockLod) lodMult = 0.72f;
            if (step >= 5 && cfg.EnableDynamicResolution && !lockRes)
                resScale = Mathf.Max(cfg.MinResolutionScale, 0.90f);
            if (step >= 6 && cfg.EnableDynamicResolution && !lockRes)
                resScale = Mathf.Max(cfg.MinResolutionScale, 0.80f);

            if (gpu != null)
            {
                if (!lockShd) gpu.AdaptiveShadowDistMult = shadowMult;
                if (!lockLod) gpu.AdaptiveLodMult = lodMult;
                if (!lockCascades) gpu.AdaptiveShadowCascadesOverride = cascadeOverride;
                if (cfg.Enabled) gpu.ApplyStaticSettings(cfg);
            }
            if (dynRes != null && !dynResCompat && cfg.EnableDynamicResolution)
            {
                dynRes.ApplyScale(resScale);
            }

            if (step == 0)
                _status = "Full Target Quality";
            else
                _status = "Step " + step + " (Shd " + Mathf.RoundToInt(shadowMult * 100f) + "%, LOD " + Mathf.RoundToInt(lodMult * 100f) + "%, Res " + Mathf.RoundToInt(resScale * 100f) + "%)";
        }

        /// <summary>Pure helper for unit self-testing hysteresis logic.</summary>
        public static int StepHysteresis(int currentStep, float fps, float target, float downMargin, float upMargin)
        {
            if (fps < target - downMargin && currentStep < MaxStep) return currentStep + 1;
            if (fps > target + upMargin && currentStep > 0) return currentStep - 1;
            return currentStep;
        }
    }
}
