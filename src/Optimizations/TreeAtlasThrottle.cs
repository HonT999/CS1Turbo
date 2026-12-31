using System;
using System.Reflection;
using System.Reflection.Emit;
using System.Runtime.CompilerServices;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    // Clean-room implementation: temporarily reuse the last atlas rotations.
    // B-03 (v1.4): DynamicMethod getters eliminate Quaternion reflection boxing on every frame.
    public static class TreeAtlasThrottle
    {
        private delegate Quaternion GetQuaternionFieldDelegate(TreeManager instance);

        public const float SunDeadzoneDeg = 2.0f;
        public const float CameraDeadzoneDeg = 1.0f;
        private const float MinChangeDeg = 0.1f;
        private static bool _runtimeEnabled = false;
        private static bool _isPatched = false;
        public static bool IsPatched { get { return _isPatched; } }
        public static bool IsRuntimeEnabled { get { return _runtimeEnabled; } }
        public static bool UsesZeroAllocGetters { get { return _getLastShadowRotation != null && _getLastCameraRotation != null; } }

        private static readonly FieldInfo _lastShadowRotation = typeof(TreeManager).GetField(
            "m_lastShadowRotation", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
        private static readonly FieldInfo _lastCameraRotation = typeof(TreeManager).GetField(
            "m_lastCameraRotation", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
        private static readonly GetQuaternionFieldDelegate _getLastShadowRotation = BuildQuaternionGetter(_lastShadowRotation, "CS1Turbo_GetTreeLastShadowRot");
        private static readonly GetQuaternionFieldDelegate _getLastCameraRotation = BuildQuaternionGetter(_lastCameraRotation, "CS1Turbo_GetTreeLastCameraRot");

        private static long _calls = 0L;
        private static long _shadowThrottled = 0L;
        private static long _cameraThrottled = 0L;

        private static GetQuaternionFieldDelegate BuildQuaternionGetter(FieldInfo field, string name)
        {
            if (field == null || field.FieldType != typeof(Quaternion)) return null;
            try
            {
                DynamicMethod dm = new DynamicMethod(
                    name,
                    typeof(Quaternion),
                    new Type[] { typeof(TreeManager) },
                    typeof(TreeManager),
                    true);
                ILGenerator il = dm.GetILGenerator();
                il.Emit(OpCodes.Ldarg_0);
                il.Emit(OpCodes.Ldfld, field);
                il.Emit(OpCodes.Ret);
                return (GetQuaternionFieldDelegate)dm.CreateDelegate(typeof(GetQuaternionFieldDelegate));
            }
            catch
            {
                return null;
            }
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static Quaternion ReadFieldFallback(FieldInfo fi, TreeManager inst)
        {
            return (Quaternion)fi.GetValue(inst);
        }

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
                _isPatched && !CS1TurboRuntime.SafeModeActive &&
                !cfg.CompatMcsb &&
                !(CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsMcsbCompatActive(cfg));
        }

        public static void ResetSessionCache()
        {
            _calls = 0L;
            _shadowThrottled = 0L;
            _cameraThrottled = 0L;
        }

        internal static void ConfigureForTest(bool patched, bool runtimeEnabled)
        {
            _isPatched = patched;
            _runtimeEnabled = patched && runtimeEnabled;
        }

        internal static void ResetTestState()
        {
            _isPatched = false;
            _runtimeEnabled = false;
            ResetSessionCache();
        }

        public static void GetStatsSnapshot(
            out bool enabled,
            out bool patched,
            out bool zeroAllocGetters,
            out long calls,
            out long shadowThrottled,
            out long cameraThrottled)
        {
            enabled = _runtimeEnabled;
            patched = _isPatched;
            zeroAllocGetters = UsesZeroAllocGetters;
            calls = _calls;
            shadowThrottled = _shadowThrottled;
            cameraThrottled = _cameraThrottled;
        }

        public static void InstallPatches(Harmony harmony, TurboConfig cfg)
        {
            if (_isPatched || harmony == null || cfg == null || !cfg.Enabled || !cfg.EnableTreeAtlasThrottle ||
                CS1TurboRuntime.SafeModeActive || cfg.CompatMcsb ||
                (CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsMcsbCompatActive(cfg))) return;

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
            ResetSessionCache();
        }

        public static void Prefix(TreeManager __instance, RenderManager.CameraInfo cameraInfo, out SavedRotations __state)
        {
            __state = new SavedRotations();
            // ReferenceEquals avoids Unity's native Object.op_Equality icall on an active instance method.
            if (!_runtimeEnabled || ReferenceEquals(__instance, null) || cameraInfo == null) return;
            _calls++;
            Quaternion lastShadow = (_getLastShadowRotation != null)
                ? _getLastShadowRotation(__instance)
                : ReadFieldFallback(_lastShadowRotation, __instance);
            Quaternion lastCam = (_getLastCameraRotation != null)
                ? _getLastCameraRotation(__instance)
                : ReadFieldFallback(_lastCameraRotation, __instance);
            __state.Cam = cameraInfo;
            float shadowAngle = Quaternion.Angle(lastShadow, cameraInfo.m_shadowRotation);
            if (shadowAngle > MinChangeDeg && shadowAngle < SunDeadzoneDeg)
            {
                __state.OrigShadow = cameraInfo.m_shadowRotation;
                __state.ModifiedShadow = true;
                cameraInfo.m_shadowRotation = lastShadow;
                _shadowThrottled++;
            }
            float cameraAngle = Quaternion.Angle(lastCam, cameraInfo.m_rotation);
            if (cameraAngle > MinChangeDeg && cameraAngle < CameraDeadzoneDeg)
            {
                __state.OrigCamera = cameraInfo.m_rotation;
                __state.ModifiedCamera = true;
                cameraInfo.m_rotation = lastCam;
                _cameraThrottled++;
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
