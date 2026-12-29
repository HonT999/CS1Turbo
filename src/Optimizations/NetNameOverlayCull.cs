using System;
using System.Reflection;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    /// <summary>
    /// Isolated, opt-in conservative cull for distant or off-viewport immediate-mode street-name overlays
    /// (NetManager.RenderName calls SetPass(0) + DrawMeshNow per street name).
    /// Strictly C# 3.0 / .NET 3.5 compatible with zero heap allocations on hot paths.
    /// </summary>
    public static class NetNameOverlayCull
    {
        public const float MaxVisibleDistance = 750f;
        public const float MaxVisibleDistanceSqr = 562500f;
        public const float ViewportMin = -0.20f;
        public const float ViewportMax = 1.20f;

        private static bool _runtimeEnabled = false;
        private static bool _isPatched = false;
        private static bool _tripped = false;
        private static int _errors = 0;

        public static long KeptCount { get; private set; }
        public static long CulledDistanceCount { get; private set; }
        public static long CulledViewportCount { get; private set; }
        public static bool IsRuntimeEnabled { get { return _runtimeEnabled; } }
        public static bool IsPatched { get { return _isPatched; } }
        public static bool IsTripped { get { return _tripped; } }

        public static void UpdateConfig(TurboConfig cfg)
        {
            _runtimeEnabled = _isPatched && cfg != null && cfg.Enabled && cfg.EnableNetNameOverlayCull &&
                !cfg.SafeMode && !CS1TurboRuntime.SafeModeActive && !_tripped;
        }

        internal static void ResetPatchState()
        {
            _runtimeEnabled = false;
            _isPatched = false;
            _tripped = false;
            _errors = 0;
            KeptCount = 0;
            CulledDistanceCount = 0;
            CulledViewportCount = 0;
        }

        internal static bool ShouldCullDistance(float px, float py, float pz, float cx, float cy, float cz)
        {
            float dx = px - cx;
            float dy = py - cy;
            float dz = pz - cz;
            return (dx * dx + dy * dy + dz * dz) > MaxVisibleDistanceSqr;
        }

        internal static bool ShouldCullViewport(float vx, float vy, float vz)
        {
            return vz <= 0f || vx < ViewportMin || vx > ViewportMax || vy < ViewportMin || vy > ViewportMax;
        }

        internal static void RecordError()
        {
            if (++_errors >= 3)
            {
                _tripped = true;
                _runtimeEnabled = false;
            }
        }

        public static void InstallPatches(Harmony harmony, TurboConfig cfg)
        {
            if (_isPatched || harmony == null || cfg == null || !cfg.Enabled ||
                !cfg.EnableNetNameOverlayCull || cfg.SafeMode || CS1TurboRuntime.SafeModeActive || _tripped)
                return;

            MethodInfo target = null;
            MethodInfo prefix = null;
            try
            {
                const BindingFlags flags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
                target = typeof(NetManager).GetMethod("RenderName", flags, null,
                    new Type[] { typeof(RenderManager.CameraInfo), typeof(RenderManager.Instance).MakeByRefType() }, null);
                prefix = typeof(NetNameOverlayCull).GetMethod("Pre_RenderName", BindingFlags.NonPublic | BindingFlags.Static);
                if (target == null || prefix == null)
                    throw new InvalidOperationException("NetManager.RenderName target signature mismatch");

                HarmonyMethod hm = new HarmonyMethod(prefix);
                hm.priority = Priority.Low;
                harmony.Patch(target, hm, null, null, null);
                _isPatched = true;
                UpdateConfig(cfg);
                SafetyGuard.Log("NetNameOverlayCull: installed conservative street-name overlay cull (>750m or outside viewport).");
            }
            catch (Exception ex)
            {
                _runtimeEnabled = false;
                _isPatched = false;
                _tripped = true;
                if (target != null && prefix != null)
                {
                    try { harmony.Unpatch(target, prefix); }
                    catch (Exception cleanupEx) { SafetyGuard.LogError("NetNameOverlayCull.Unpatch", cleanupEx); }
                }
                SafetyGuard.LogError("NetNameOverlayCull.Install", ex);
            }
        }

        private static bool Pre_RenderName(RenderManager.CameraInfo cameraInfo, ref RenderManager.Instance instanceData)
        {
            if (!_runtimeEnabled || _tripped || cameraInfo == null) return true;
            try
            {
                if (InfoManager.exists && InfoManager.instance.CurrentMode != InfoManager.InfoMode.None)
                    return true;
                if (ToolManager.exists && ToolManager.instance.m_properties != null &&
                    (ToolManager.instance.m_properties.m_mode & (ItemClass.Availability.AssetEditor | ItemClass.Availability.MapEditor)) != 0)
                    return true;

                InstanceManager.NameData nd = instanceData.m_nameData;
                if (nd == null || nd.m_dirty || ReferenceEquals(nd.m_mesh, null))
                    return true;

                if (ShouldCullDistance(
                    instanceData.m_position.x, instanceData.m_position.y, instanceData.m_position.z,
                    cameraInfo.m_position.x, cameraInfo.m_position.y, cameraInfo.m_position.z))
                {
                    CulledDistanceCount++;
                    return false;
                }

                Camera cam = cameraInfo.m_camera;
                if (!ReferenceEquals(cam, null))
                {
                    Vector3 vp = cam.WorldToViewportPoint(instanceData.m_position);
                    if (ShouldCullViewport(vp.x, vp.y, vp.z))
                    {
                        CulledViewportCount++;
                        return false;
                    }
                }

                KeptCount++;
                return true;
            }
            catch
            {
                RecordError();
                return true;
            }
        }
    }
}
