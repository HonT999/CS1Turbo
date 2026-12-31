using System;
using System.Collections.Generic;
using System.Reflection;
using System.Reflection.Emit;
using ColossalFramework.UI;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    // Clean-room implementation based on the installed game's API and IL contracts.
    // UIView rendering and these reusable buffers are confined to Unity's main thread.
    public static class UiGcOptimizer
    {
        public static bool IsPatched { get; private set; }
        private static bool _runtimeEnabled = false;
        private static readonly Dictionary<int, string> _shaderNameCache = new Dictionary<int, string>();
        private static int[] _triBuffer = new int[1 << 14];
        private static int _triLen = 0;
        private static readonly List<int> _triList = new List<int>();
        private static readonly FieldInfo _listItemsField = typeof(List<int>).GetField("_items", BindingFlags.Instance | BindingFlags.NonPublic);
        private static readonly FieldInfo _listSizeField = typeof(List<int>).GetField("_size", BindingFlags.Instance | BindingFlags.NonPublic);
        private static Queue<UIRenderData> _renderDataPool;
        private static UIRenderData _releaseBuffer;
        private static readonly Action _releaseEmptyAction = ReleaseEmptyBuffer;
        private static Func<int, int[]> _originalObtain;
        private static bool _renderReplacementApplied;

        public static void UpdateConfig(TurboConfig cfg)
        {
            _runtimeEnabled = cfg != null && cfg.Enabled && cfg.EnableUiGcReduction &&
                !(CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsMcsbCompatActive(cfg));
        }

        public static void ResetSessionCache()
        {
            _shaderNameCache.Clear();
            _releaseBuffer = null;
        }

        internal static void ResetPatchState()
        {
            IsPatched = false;
            _runtimeEnabled = false;
            _renderReplacementApplied = false;
            _originalObtain = null;
            _renderDataPool = null;
            ResetSessionCache();
        }

        public static void InstallPatches(Harmony harmony, TurboConfig cfg)
        {
            if (IsPatched) return;
            if (harmony == null || cfg == null || !cfg.Enabled || !cfg.EnableUiGcReduction || cfg.CompatMcsb ||
                (CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsMcsbCompatActive(cfg))) return;

            _runtimeEnabled = true;
            bool shader = SafetyGuard.RunSafe("UiGcOptimizer.ShaderEqual.Install", delegate
            {
                MethodInfo target = RequireViewMethod("ShaderEqual", new Type[] { typeof(Shader), typeof(Shader) });
                harmony.Patch(target, PatchMethod("ShaderEqualPrefix"), null, null, null);
            });
            bool empty = SafetyGuard.RunSafe("UiGcOptimizer.IsEmptyBuffer.Install", delegate
            {
                // Release() unconditionally enqueues; empty lists/material alone cannot detect a double release.
                // Checking the current pool allows a dequeued instance to be released again in the same frame.
                FieldInfo pool = typeof(UIRenderData).GetField("m_Pool", BindingFlags.Static | BindingFlags.NonPublic);
                if (pool == null || pool.FieldType != typeof(Queue<UIRenderData>))
                    throw new MissingFieldException("UIRenderData.m_Pool: empty-buffer patch skipped safely.");
                _renderDataPool = pool.GetValue(null) as Queue<UIRenderData>;
                if (_renderDataPool == null) throw new InvalidOperationException("UIRenderData pool unavailable.");
                MethodInfo target = RequireViewMethod("IsEmptyBuffer", new Type[] { typeof(UIRenderData) });
                harmony.Patch(target, null, PatchMethod("IsEmptyBufferPostfix"), null, null);
            });
            _renderReplacementApplied = false;
            bool render = SafetyGuard.RunSafe("UiGcOptimizer.Render.Install", delegate
            {
                MethodInfo target = RequireViewMethod("Render", Type.EmptyTypes);
                harmony.Patch(target, null, null, PatchMethod("RenderTranspiler"), null);
            });
            IsPatched = true;
            SafetyGuard.Log("UiGcOptimizer installed: ShaderEqual=" + shader + ", IsEmptyBuffer=" + empty +
                ", Render triangle replacement=" + (render && _renderReplacementApplied));
        }

        private static MethodInfo RequireViewMethod(string name, Type[] parameters)
        {
            MethodInfo method = typeof(UIView).GetMethod(name,
                BindingFlags.Instance | BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic,
                null, parameters, null);
            if (method == null) throw new MissingMethodException(typeof(UIView).FullName, name);
            return method;
        }

        private static HarmonyMethod PatchMethod(string name)
        {
            return new HarmonyMethod(typeof(UiGcOptimizer).GetMethod(name, BindingFlags.Static | BindingFlags.NonPublic));
        }

        private static bool ShaderEqualPrefix(Shader __0, Shader __1, ref bool __result)
        {
            if (!_runtimeEnabled) return true;
            try
            {
                if (ReferenceEquals(__0, __1))
                {
                    __result = true;
                    return false;
                }
                // Use Unity's overloaded equality before accessing potentially destroyed objects.
                if (__0 == null || __1 == null) return true;
                string ln = GetShaderName(__0);
                string rn = GetShaderName(__1);
                __result = string.Equals(ln, rn, StringComparison.Ordinal);
                return false;
            }
            catch { return true; }
        }

        private static string GetShaderName(Shader shader)
        {
            int id = shader.GetInstanceID();
            string name;
            if (!_shaderNameCache.TryGetValue(id, out name))
            {
                name = shader.name;
                if (_shaderNameCache.Count >= 512) _shaderNameCache.Clear();
                _shaderNameCache.Add(id, name);
            }
            return name;
        }

        private static void IsEmptyBufferPostfix(UIRenderData __0, bool __result)
        {
            if (!_runtimeEnabled || !__result || __0 == null) return;
            // Cache the action to avoid allocating a closure for each empty buffer.
            _releaseBuffer = __0;
            try { SafetyGuard.RunSafe("UiGcOptimizer.ReleaseEmpty", _releaseEmptyAction); }
            finally { _releaseBuffer = null; }
        }

        private static void ReleaseEmptyBuffer()
        {
            UIRenderData buffer = _releaseBuffer;
            if (_runtimeEnabled && buffer != null && buffer.vertices != null && buffer.vertices.Count == 0 &&
                (buffer.triangles == null || buffer.triangles.Count == 0) &&
                _renderDataPool != null && !_renderDataPool.Contains(buffer))
                buffer.Release();
        }

        private static IEnumerable<CodeInstruction> RenderTranspiler(IEnumerable<CodeInstruction> instructions)
        {
            List<CodeInstruction> original = new List<CodeInstruction>(instructions);
            _renderReplacementApplied = false;
            try
            {
                int obtainCount = 0, trianglesCount = 0, obtainIndex = -1, trianglesIndex = -1;
                for (int i = 0; i < original.Count; i++)
                {
                    CodeInstruction instruction = original[i];
                    if (instruction.opcode != OpCodes.Call && instruction.opcode != OpCodes.Callvirt) continue;
                    MethodInfo method = instruction.operand as MethodInfo;
                    if (method == null) continue;
                    Type owner = method.DeclaringType;
                    ParameterInfo[] args = method.GetParameters();
                    if (owner != null && owner.Name == "TempArray`1" && owner.IsGenericType &&
                        owner.GetGenericArguments().Length == 1 && owner.GetGenericArguments()[0] == typeof(int) &&
                        method.Name == "Obtain" && method.IsStatic && method.ReturnType == typeof(int[]) &&
                        args.Length == 1 && args[0].ParameterType == typeof(int))
                    {
                        obtainCount++;
                        obtainIndex = i;
                    }
                    if (owner == typeof(Mesh) && method.Name == "SetTriangles" && !method.IsStatic &&
                        method.ReturnType == typeof(void) && args.Length == 2 &&
                        args[0].ParameterType == typeof(int[]) && args[1].ParameterType == typeof(int))
                    {
                        trianglesCount++;
                        trianglesIndex = i;
                    }
                }
                if (obtainCount != 1 || trianglesCount != 1)
                {
                    SafetyGuard.Log("UiGcOptimizer.Render unchanged: Obtain matches=" + obtainCount +
                        ", SetTriangles matches=" + trianglesCount + ". Expected exactly one each.");
                    return original;
                }

                // TempArray is internal. Bind its original method once for runtime disable/compat fallback.
                _originalObtain = (Func<int, int[]>)Delegate.CreateDelegate(typeof(Func<int, int[]>),
                    (MethodInfo)original[obtainIndex].operand);
                MethodInfo obtain = typeof(UiGcOptimizer).GetMethod("GetTriBuffer");
                MethodInfo triangles = typeof(UiGcOptimizer).GetMethod("SetMeshTriangles");
                List<CodeInstruction> patched = new List<CodeInstruction>(original.Count);
                foreach (CodeInstruction instruction in original) patched.Add(new CodeInstruction(instruction));
                // Copying instructions preserves labels and exception blocks, including the callvirt target.
                patched[obtainIndex].opcode = OpCodes.Call;
                patched[obtainIndex].operand = obtain;
                patched[trianglesIndex].opcode = OpCodes.Call;
                patched[trianglesIndex].operand = triangles;
                _renderReplacementApplied = true;
                return patched;
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("UiGcOptimizer.Render unchanged", ex);
                return original;
            }
        }

        public static int[] GetTriBuffer(int len)
        {
            if (!_runtimeEnabled) return _originalObtain != null ? _originalObtain(len) : new int[len];
            if (len < 0) throw new ArgumentOutOfRangeException("len");
            if (len > _triBuffer.Length)
            {
                int capacity = _triBuffer.Length;
                while (capacity < len)
                {
                    if (capacity > int.MaxValue / 2) throw new ArgumentOutOfRangeException("len");
                    capacity *= 2;
                }
                _triBuffer = new int[capacity];
            }
            _triLen = len;
            return _triBuffer;
        }

        public static void SetMeshTriangles(Mesh mesh, int[] tris, int submesh)
        {
            if (!ReferenceEquals(tris, _triBuffer))
            {
                mesh.SetTriangles(tris, submesh);
                return;
            }
            if (_listItemsField != null && _listSizeField != null)
            {
                try
                {
                    _listItemsField.SetValue(_triList, _triBuffer);
                    _listSizeField.SetValue(_triList, _triLen);
                }
                catch
                {
                    // A runtime rejecting private-field writes still gets exactly the valid triangle range.
                    int[] exact = new int[_triLen];
                    Array.Copy(tris, exact, _triLen);
                    mesh.SetTriangles(exact, submesh);
                    return;
                }
            }
            else
            {
                _triList.Clear();
                for (int i = 0; i < _triLen; i++) _triList.Add(tris[i]);
            }
            mesh.SetTriangles(_triList, submesh);
        }
    }
}
