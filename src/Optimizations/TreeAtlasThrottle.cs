using System;
using System.Reflection;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    // Clean-room implementation: temporarily reuse the last atlas rotations.
    public static class TreeAtlasThrottle
    {
        public const float SunDeadzoneDeg = 2.0f;
        public const float CameraDeadzoneDeg = 1.0f;
        private const float MinChangeDeg = 0.1f;
        private static bool _runtimeEnabled = false;
        private static bool _isPatched = false;
        public static bool IsPatched { get { return _isPatched; } }

        private static readonly FieldInfo _lastShadowRotation = typeof(TreeManager).GetField(
            "m_lastShadowRotation", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
        private static readonly FieldInfo _lastCameraRotation = typeof(TreeManager).GetField(
            "m_lastCameraRotation", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);

        public struct SavedRotations
        {
            public bool ModifiedShadow;
            public bool ModifiedCamera;
            public Quaternion OrigShadow;
            public Quaternion OrigCamera;
            public RenderManager.CameraInfo Cam;
        }

        public static void UpdateConfig(TurboConfig cfg)
        {
            _runtimeEnabled = cfg != null && cfg.Enabled && cfg.EnableTreeAtlasThrottle &&
                !(CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsMcsbCompatActive(cfg));
        }

        public static void InstallPatches(Harmony harmony, TurboConfig cfg)
        {
            if (_isPatched || harmony == null || cfg == null || !cfg.Enabled || !cfg.EnableTreeAtlasThrottle ||
                cfg.CompatMcsb || (CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsMcsbCompatActive(cfg))) return;

            _isPatched = SafetyGuard.RunSafe("TreeAtlasThrottle.Install", delegate
            {
                if (_lastShadowRotation == null || _lastCameraRotation == null ||
                    _lastShadowRotation.FieldType != typeof(Quaternion) || _lastCameraRotation.FieldType != typeof(Quaternion))
                    throw new MissingFieldException("TreeManager atlas rotation fields unavailable.");
                MethodInfo target = typeof(TreeManager).GetMethod("BeginRenderingImpl",
                    BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic,
                    null, new Type[] { typeof(RenderManager.CameraInfo) }, null);
                if (target == null || target.ReturnType != typeof(void))
                    throw new MissingMethodException("TreeManager", "BeginRenderingImpl");
                HarmonyMethod prefix = new HarmonyMethod(typeof(TreeAtlasThrottle).GetMethod("Prefix"));
                prefix.priority = Priority.First;
                HarmonyMethod finalizer = new HarmonyMethod(typeof(TreeAtlasThrottle).GetMethod("Finalizer"));
                finalizer.priority = Priority.Last;
                harmony.Patch(target, prefix, null, null, finalizer);
            });
            if (_isPatched) UpdateConfig(cfg);
            else _runtimeEnabled = false;
        }

        internal static void ResetPatchState()
        {
            _isPatched = false;
            _runtimeEnabled = false;
        }

        public static void Prefix(TreeManager __instance, RenderManager.CameraInfo cameraInfo, out SavedRotations __state)
        {
            __state = new SavedRotations();
            if (!_runtimeEnabled || __instance == null || cameraInfo == null) return;
            Quaternion lastShadow = (Quaternion)_lastShadowRotation.GetValue(__instance);
            Quaternion lastCam = (Quaternion)_lastCameraRotation.GetValue(__instance);
            __state.Cam = cameraInfo;
            float shadowAngle = Quaternion.Angle(lastShadow, cameraInfo.m_shadowRotation);
            if (shadowAngle > MinChangeDeg && shadowAngle < SunDeadzoneDeg)
            {
                __state.OrigShadow = cameraInfo.m_shadowRotation;
                __state.ModifiedShadow = true;
                cameraInfo.m_shadowRotation = lastShadow;
            }
            float cameraAngle = Quaternion.Angle(lastCam, cameraInfo.m_rotation);
            if (cameraAngle > MinChangeDeg && cameraAngle < CameraDeadzoneDeg)
            {
                __state.OrigCamera = cameraInfo.m_rotation;
                __state.ModifiedCamera = true;
                cameraInfo.m_rotation = lastCam;
            }
        }

        // A void Harmony finalizer preserves the original exception. Returning null
        // from an Exception-returning finalizer would suppress that exception.
        public static void Finalizer(SavedRotations __state)
        {
            if (__state.Cam == null) return;
            if (__state.ModifiedShadow) __state.Cam.m_shadowRotation = __state.OrigShadow;
            if (__state.ModifiedCamera) __state.Cam.m_rotation = __state.OrigCamera;
        }
    }
}
