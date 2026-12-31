using System;
using System.Collections.Generic;
using System.Reflection;
using System.Reflection.Emit;
using ColossalFramework;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    /// <summary>Opt-in shadow casting policy for the verified vanilla draw sites.</summary>
    public static class SelectiveShadowCaster
    {
        internal const byte ClassFlatOrDecal = 1;
        internal const byte ClassSmallProp = 2;
        internal const byte ClassMediumProp = 3;
        internal const byte ClassLargeProp = 4;
        private static byte[] _propClass = new byte[65536];
        private static bool[] _propNearFlat = new bool[65536];
        private static PropInfo[] _propIdentity = new PropInfo[65536];
        private static bool _runtimeEnabled;
        private static bool _isPatched;
        private static bool _tripped;
        private static int _errors;
        public static long SkippedPropLod { get; private set; }
        public static long KeptPropLod { get; private set; }
        public static long SkippedCitizenLod { get; private set; }
        public static long KeptCitizenLod { get; private set; }
        public static long SkippedPropNearFlat { get; private set; }
        public static long KeptPropNear { get; private set; }
        public static bool IsRuntimeEnabled { get { return _runtimeEnabled; } }
        public static bool IsPatched { get { return _isPatched; } }
        public static bool IsTripped { get { return _tripped; } }

        public static void UpdateConfig(TurboConfig cfg)
        {
            bool enabled = _isPatched && cfg != null && cfg.Enabled && cfg.EnableSelectiveShadowCaster &&
                !cfg.SafeMode && !CS1TurboRuntime.SafeModeActive && !_tripped &&
                !(CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsShadowLightingCompatActive(cfg));
            if (enabled && !_runtimeEnabled) RefreshPrefabCache();
            _runtimeEnabled = enabled && !_tripped;
        }

        public static void ResetSessionCache()
        {
            Array.Clear(_propClass, 0, _propClass.Length);
            Array.Clear(_propNearFlat, 0, _propNearFlat.Length);
            Array.Clear(_propIdentity, 0, _propIdentity.Length);
        }

        internal static void ResetPatchState()
        {
            _runtimeEnabled = false;
            _isPatched = false;
            _tripped = false;
            _errors = 0;
            SkippedPropLod = KeptPropLod = SkippedCitizenLod = KeptCitizenLod = 0;
            SkippedPropNearFlat = KeptPropNear = 0;
            ResetSessionCache();
        }

        // Cold lifecycle work only. Unknown or replaced prefabs retain vanilla shadows.
        public static void RefreshPrefabCache()
        {
            try
            {
                int count = PrefabCollection<PropInfo>.LoadedCount();
                for (uint i = 0; i < count; i++)
                {
                    PropInfo info = PrefabCollection<PropInfo>.GetLoaded(i);
                    if (info == null) continue;
                    int index = info.m_prefabDataIndex;
                    if (index < 0 || index >= 1048576) continue;
                    if (index >= _propClass.Length)
                    {
                        int capacity = Math.Max(index + 1, _propClass.Length * 2);
                        Array.Resize(ref _propClass, capacity);
                        Array.Resize(ref _propNearFlat, capacity);
                        Array.Resize(ref _propIdentity, capacity);
                    }
                    bool generated = info.m_generatedInfo != null;
                    Vector3 size = generated ? info.m_generatedInfo.m_size : default(Vector3);
                    bool decalShader = info.m_material != null && info.m_material.shader != null &&
                        info.m_material.shader.name.StartsWith("Custom/Props/Decal/", StringComparison.Ordinal);
                    _propClass[index] = ClassifyProp(generated, info.m_isDecal, info.m_isMarker, decalShader,
                        size.x, size.y, size.z, info.m_maxScale);
                    _propNearFlat[index] = IsNearFlat(generated, info.m_isDecal, info.m_isMarker, decalShader,
                        size.y, info.m_maxScale);
                    _propIdentity[index] = info;
                }
            }
            catch { RecordError(); }
        }

        public static void InstallPatches(Harmony harmony, TurboConfig cfg)
        {
            if (_isPatched || harmony == null || cfg == null || !cfg.Enabled ||
                !cfg.EnableSelectiveShadowCaster || cfg.SafeMode || CS1TurboRuntime.SafeModeActive || _tripped) return;
            List<MethodBase> targets = new List<MethodBase>();
            MethodInfo transpiler = typeof(SelectiveShadowCaster).GetMethod("Transpile", BindingFlags.NonPublic | BindingFlags.Static);
            try
            {
                targets.Add(typeof(CitizenInstance).GetMethod("RenderLod", BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Static,
                    null, new Type[] { typeof(RenderManager.CameraInfo), typeof(CitizenInfo) }, null));
                targets.Add(typeof(PropInstance).GetMethod("RenderLod", BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Static,
                    null, new Type[] { typeof(RenderManager.CameraInfo), typeof(PropInfo) }, null));
                foreach (MethodInfo method in typeof(PropInstance).GetMethods(BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Static | BindingFlags.Instance))
                {
                    if (method.Name == "RenderInstance" && ExpectedDrawCount(method) > 0)
                        targets.Add(method);
                }
                if (targets.Count != 6 || targets[0] == null || targets[1] == null)
                    throw new InvalidOperationException("SSC target signature mismatch");
                foreach (MethodBase method in targets) harmony.Patch(method, null, null, new HarmonyMethod(transpiler), null);
                _isPatched = true;
                UpdateConfig(cfg);
                SafetyGuard.Log("SelectiveShadowCaster: six isolated draw transpilers installed.");
            }
            catch (Exception ex)
            {
                _runtimeEnabled = false;
                _isPatched = false;
                _tripped = true;
                foreach (MethodBase method in targets)
                {
                    if (method == null) continue;
                    try { harmony.Unpatch(method, transpiler); }
                    catch (Exception cleanupError) { SafetyGuard.LogError("SelectiveShadowCaster.Unpatch", cleanupError); }
                }
                SafetyGuard.LogError("SelectiveShadowCaster.Install", ex);
            }
        }

        // The two short RenderInstance overloads only forward to these four direct draw methods.
        internal static int ExpectedDrawCount(MethodBase method)
        {
            if (method == null || !method.IsStatic) return 0;
            ParameterInfo[] args = method.GetParameters();
            if (args.Length < 2 || args[0].ParameterType != typeof(RenderManager.CameraInfo)) return 0;
            if (method.Name == "RenderLod" && args.Length == 2)
            {
                if (method.DeclaringType == typeof(CitizenInstance) && args[1].ParameterType == typeof(CitizenInfo)) return 1;
                if (method.DeclaringType == typeof(PropInstance) && args[1].ParameterType == typeof(PropInfo)) return 1;
            }
            if (method.DeclaringType != typeof(PropInstance) || method.Name != "RenderInstance" ||
                args[1].ParameterType != typeof(PropInfo) || args.Length < 10) return 0;
            if (args.Length == 10 && args[3].ParameterType == typeof(Matrix4x4)) return 2;
            if (args[3].ParameterType != typeof(Vector3)) return 0;
            if (args.Length == 11 && args[4].ParameterType == typeof(Quaternion)) return 2;
            return args.Length == 12 || args.Length == 15 ? 1 : 0;
        }

        private static IEnumerable<CodeInstruction> Transpile(IEnumerable<CodeInstruction> instructions, MethodBase __originalMethod)
        {
            MethodBase original = __originalMethod;
            List<CodeInstruction> result = new List<CodeInstruction>(instructions);
            MethodInfo vanilla = typeof(Graphics).GetMethod("DrawMesh", new Type[] { typeof(Mesh), typeof(Matrix4x4),
                typeof(Material), typeof(int), typeof(Camera), typeof(int), typeof(MaterialPropertyBlock) });
            string wrapperName = original.Name == "RenderLod" ?
                (original.DeclaringType == typeof(CitizenInstance) ? "DrawCitizenLodMesh" : "DrawPropLodMesh") : "DrawPropNearMesh";
            MethodInfo wrapper = typeof(SelectiveShadowCaster).GetMethod(wrapperName, BindingFlags.NonPublic | BindingFlags.Static);
            int replaced = 0;
            for (int i = 0; i < result.Count; i++)
            {
                CodeInstruction instruction = result[i];
                if (instruction.opcode != OpCodes.Call || !vanilla.Equals(instruction.operand)) continue;
                // Retain original branch labels/exception boundaries on the first added argument load.
                instruction.opcode = OpCodes.Ldarg;
                instruction.operand = (short)(original.IsStatic ? 0 : 1);
                result.Insert(++i, new CodeInstruction(OpCodes.Ldarg, (short)(original.IsStatic ? 1 : 2)));
                result.Insert(++i, new CodeInstruction(OpCodes.Call, wrapper));
                replaced++;
            }
            int expected = ExpectedDrawCount(original);
            if (expected == 0 || replaced != expected) throw new InvalidOperationException("SSC draw call count mismatch: " + original + " = " + replaced);
            return result;
        }

        internal static byte ClassifyProp(bool hasGeneratedInfo, bool isDecal, bool isMarker, bool decalShader,
            float sizeX, float sizeY, float sizeZ, float maxScale)
        {
            if (!hasGeneratedInfo) return ClassLargeProp;
            float scale = Math.Max(1f, maxScale);
            float height = sizeY * scale;
            float maxDim = Math.Max(sizeX, Math.Max(sizeY, sizeZ)) * scale;
            if (isDecal || isMarker || decalShader || height <= 0.35f) return ClassFlatOrDecal;
            if (maxDim <= 3.5f && height <= 3.0f) return ClassSmallProp;
            if (maxDim <= 6.5f && height <= 5.5f) return ClassMediumProp;
            return ClassLargeProp;
        }

        internal static bool IsNearFlat(bool hasGeneratedInfo, bool isDecal, bool isMarker, bool decalShader, float sizeY, float maxScale)
        {
            return hasGeneratedInfo && (isDecal || isMarker || decalShader || sizeY * Math.Max(1f, maxScale) <= 0.25f);
        }

        internal static bool ShouldSkipCitizenLod(float height, float sqrDistance) { return height <= 2.5f && sqrDistance >= 2025f; }
        internal static bool ShouldSkipPropLod(byte propClass, float sqrDistance)
        {
            return propClass == ClassFlatOrDecal || (propClass == ClassSmallProp && sqrDistance >= 3025f) ||
                (propClass == ClassMediumProp && sqrDistance >= 32400f);
        }
        internal static bool ShouldSkipPropNear(bool nearFlat) { return nearFlat; }
        internal static bool ReceiveShadows() { return true; }
        internal static void RecordError() { if (++_errors >= 3) { _tripped = true; _runtimeEnabled = false; } }

        // Both CitizenInstance.RenderLod and PropInstance.RenderLod pad mesh.bounds by +/-100 m on every axis.
        // Removing that exact padding recovers the true [m_lodMin, m_lodMax] batch AABB without extra hooks.
        internal static float ComputeUnpaddedSqrDist(
            float cx, float cy, float cz,
            float ex, float ey, float ez,
            float px, float py, float pz)
        {
            float ux = ex - 100f; if (ux < 0f) ux = 0f;
            float uy = ey - 100f; if (uy < 0f) uy = 0f;
            float uz = ez - 100f; if (uz < 0f) uz = 0f;
            float dx = px - cx; if (dx < 0f) dx = -dx; dx -= ux; if (dx < 0f) dx = 0f;
            float dy = py - cy; if (dy < 0f) dy = -dy; dy -= uy; if (dy < 0f) dy = 0f;
            float dz = pz - cz; if (dz < 0f) dz = -dz; dz -= uz; if (dz < 0f) dz = 0f;
            return dx * dx + dy * dy + dz * dz;
        }

        private static float ComputeBatchSqrDist(Mesh mesh, Vector3 camPos)
        {
            Bounds b = mesh.bounds;
            Vector3 c = b.center;
            Vector3 e = b.extents;
            return ComputeUnpaddedSqrDist(c.x, c.y, c.z, e.x, e.y, e.z, camPos.x, camPos.y, camPos.z);
        }

        private static bool CanSelect(RenderManager.CameraInfo cameraInfo)
        {
            return _runtimeEnabled && !_tripped && cameraInfo != null &&
                (!InfoManager.exists || InfoManager.instance.CurrentMode == InfoManager.InfoMode.None) &&
                (!ToolManager.exists || ToolManager.instance.m_properties == null ||
                 (ToolManager.instance.m_properties.m_mode & ItemClass.Availability.AssetEditor) == 0);
        }

        private static byte GetPropClass(PropInfo info)
        {
            int index = info.m_prefabDataIndex;
            return (uint)index < (uint)_propClass.Length && ReferenceEquals(_propIdentity[index], info) ? _propClass[index] : ClassLargeProp;
        }

        private static void DrawCitizenLodMesh(Mesh mesh, Matrix4x4 matrix, Material material, int layer, Camera camera,
            int submeshIndex, MaterialPropertyBlock properties, RenderManager.CameraInfo cameraInfo, CitizenInfo info)
        {
            bool skip = false;
            try
            {
                if (CanSelect(cameraInfo) && info != null && mesh != null)
                    // RenderLod assigns pooled bounds from world m_lodMin/Max +/- 100 m, then draws with identity.
                    skip = ShouldSkipCitizenLod(info.m_height, ComputeBatchSqrDist(mesh, cameraInfo.m_position));
            }
            catch { RecordError(); }
            if (skip) { SkippedCitizenLod++; Graphics.DrawMesh(mesh, matrix, material, layer, camera, submeshIndex, properties, false, ReceiveShadows()); }
            else { KeptCitizenLod++; Graphics.DrawMesh(mesh, matrix, material, layer, camera, submeshIndex, properties); }
        }

        private static void DrawPropLodMesh(Mesh mesh, Matrix4x4 matrix, Material material, int layer, Camera camera,
            int submeshIndex, MaterialPropertyBlock properties, RenderManager.CameraInfo cameraInfo, PropInfo info)
        {
            bool skip = false;
            try
            {
                if (CanSelect(cameraInfo) && info != null && mesh != null)
                    skip = ShouldSkipPropLod(GetPropClass(info), ComputeBatchSqrDist(mesh, cameraInfo.m_position));
            }
            catch { RecordError(); }
            if (skip) { SkippedPropLod++; Graphics.DrawMesh(mesh, matrix, material, layer, camera, submeshIndex, properties, false, ReceiveShadows()); }
            else { KeptPropLod++; Graphics.DrawMesh(mesh, matrix, material, layer, camera, submeshIndex, properties); }
        }

        private static void DrawPropNearMesh(Mesh mesh, Matrix4x4 matrix, Material material, int layer, Camera camera,
            int submeshIndex, MaterialPropertyBlock properties, RenderManager.CameraInfo cameraInfo, PropInfo info)
        {
            bool skip = false;
            try
            {
                if (CanSelect(cameraInfo) && info != null)
                {
                    int index = info.m_prefabDataIndex;
                    skip = (uint)index < (uint)_propNearFlat.Length && ReferenceEquals(_propIdentity[index], info) &&
                        ShouldSkipPropNear(_propNearFlat[index]);
                }
            }
            catch { RecordError(); }
            if (skip) { SkippedPropNearFlat++; Graphics.DrawMesh(mesh, matrix, material, layer, camera, submeshIndex, properties, false, ReceiveShadows()); }
            else { KeptPropNear++; Graphics.DrawMesh(mesh, matrix, material, layer, camera, submeshIndex, properties); }
        }
    }
}
