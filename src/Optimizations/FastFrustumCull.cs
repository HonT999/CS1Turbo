/*
 * MIT License
 * Copyright (c) 2026 Andrea Ghirardi
 *
 * Adapted from MOREFPS/Source/Inquadratura.cs:
 * https://github.com/AndreaGhirardi83/MOREFPS/blob/main/Source/Inquadratura.cs
 * CS1 Turbo adaptation: opt-in lifecycle, thread guards, exact staleness checks,
 * finite-input validation and guarded Harmony installation.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */
using System;
using System.Collections.Generic;
using System.Reflection;
using System.Reflection.Emit;
using System.Threading;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    public static class FastFrustumCull
    {
        private static bool _runtimeEnabled = false;
        private static int _mainThreadId = -1;
        public static RenderManager.CameraInfo PreparedCamera = null;

        private const int Outside = 0, Inside = 1, Doubt = -1;
        private const float MaxRadius = 4000f;
        private static float ax, ay, az, ad, aux, auy, auz, ak;
        private static float bx, by, bz, bd, bux, buy, buz, bk;
        private static float cx, cy, cz, cd, cux, cuy, cuz, ck;
        private static float dx, dy, dz, dd, dux, duy, duz, dk;
        private static float ex, ey, ez, ed, eux, euy, euz, ek;
        private static float fx, fy, fz, fd, fux, fuy, fuz, fk;
        private static float minX, minY, minZ, maxX, maxY, maxZ, margin;
        private static Plane oA, oB, oC, oD, oE, oF;
        private static Bounds oBounds;
        private static Vector3 oShadowOffset;

        public static void UpdateConfig(TurboConfig cfg)
        {
            _runtimeEnabled = cfg != null && cfg.Enabled && cfg.EnableFastFrustumCull &&
                !(CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsMoreFpsCompatActive(cfg));
            if (!_runtimeEnabled) PreparedCamera = null;
        }

        public static void ResetSessionCache()
        {
            PreparedCamera = null;
        }

        public static void InstallPatches(Harmony harmony, TurboConfig cfg)
        {
            if (harmony == null || cfg == null || !cfg.Enabled || !cfg.EnableFastFrustumCull || cfg.CompatMoreFps ||
                (CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsMoreFpsCompatActive(cfg))) return;

            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _runtimeEnabled = true;
            PreparedCamera = null;
            if (!SafetyGuard.RunSafe("FastFrustumCull.Install", delegate
            {
                MethodInfo update = RequireMethod(typeof(RenderManager), "UpdateCameraInfo", Type.EmptyTypes, typeof(void));
                MethodInfo sphere = RequireMethod(typeof(RenderManager.CameraInfo), "Intersect",
                    new Type[] { typeof(Vector3), typeof(float) }, typeof(bool));
                MethodInfo box = RequireMethod(typeof(RenderManager.CameraInfo), "Intersect",
                    new Type[] { typeof(Bounds) }, typeof(bool));
                HarmonyMethod transpiler = PatchMethod("IntersectTranspiler");
                harmony.Patch(update, null, PatchMethod("UpdateCameraInfoPostfix"), null, null);
                harmony.Patch(sphere, null, null, transpiler, null);
                harmony.Patch(box, null, null, transpiler, null);
            }))
            {
                _runtimeEnabled = false;
                PreparedCamera = null;
            }
        }

        private static MethodInfo RequireMethod(Type owner, string name, Type[] parameters, Type result)
        {
            MethodInfo method = owner.GetMethod(name, BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic,
                null, parameters, null);
            if (method == null || method.ReturnType != result)
                throw new MissingMethodException(owner.FullName, name);
            return method;
        }

        private static HarmonyMethod PatchMethod(string name)
        {
            return new HarmonyMethod(typeof(FastFrustumCull).GetMethod(name, BindingFlags.Static | BindingFlags.NonPublic));
        }

        private static void UpdateCameraInfoPostfix(RenderManager __instance)
        {
            PreparedCamera = null;
            if (!_runtimeEnabled || __instance == null || Thread.CurrentThread.ManagedThreadId != _mainThreadId) return;
            try
            {
                RenderManager.CameraInfo c = __instance.CurrentCameraInfo;
                if (c == null) return;
                oA = c.m_planeA; oB = c.m_planeB; oC = c.m_planeC;
                oD = c.m_planeD; oE = c.m_planeE; oF = c.m_planeF;
                oBounds = c.m_bounds; oShadowOffset = c.m_shadowOffset;
                Vector3 center = oBounds.center, extents = oBounds.extents;
                if (!ValidVector(center) || !ValidVector(extents) || !ValidVector(oShadowOffset) ||
                    extents.x < 0f || extents.y < 0f || extents.z < 0f) return;

                float distances = 0f;
                if (!PreparePlane(ref oA, ref distances, out ax, out ay, out az, out ad, out aux, out auy, out auz, out ak) ||
                    !PreparePlane(ref oB, ref distances, out bx, out by, out bz, out bd, out bux, out buy, out buz, out bk) ||
                    !PreparePlane(ref oC, ref distances, out cx, out cy, out cz, out cd, out cux, out cuy, out cuz, out ck) ||
                    !PreparePlane(ref oD, ref distances, out dx, out dy, out dz, out dd, out dux, out duy, out duz, out dk) ||
                    !PreparePlane(ref oE, ref distances, out ex, out ey, out ez, out ed, out eux, out euy, out euz, out ek) ||
                    !PreparePlane(ref oF, ref distances, out fx, out fy, out fz, out fd, out fux, out fuy, out fuz, out fk)) return;

                Vector3 mn = oBounds.min, mx = oBounds.max;
                minX = mn.x - Mathf.Max(0f, oShadowOffset.x); maxX = mx.x - Mathf.Min(0f, oShadowOffset.x);
                minY = mn.y - Mathf.Max(0f, oShadowOffset.y); maxY = mx.y - Mathf.Min(0f, oShadowOffset.y);
                minZ = mn.z - Mathf.Max(0f, oShadowOffset.z); maxZ = mx.z - Mathf.Min(0f, oShadowOffset.z);
                if (!Valid(minX) || !Valid(minY) || !Valid(minZ) || !Valid(maxX) || !Valid(maxY) || !Valid(maxZ)) return;
                float p = Mathf.Max(Mathf.Max(Mathf.Max(Mathf.Abs(minX), Mathf.Abs(maxX)),
                    Mathf.Max(Mathf.Abs(minY), Mathf.Abs(maxY))), Mathf.Max(Mathf.Abs(minZ), Mathf.Abs(maxZ)));
                float shadow = Mathf.Abs(oShadowOffset.x) + Mathf.Abs(oShadowOffset.y) + Mathf.Abs(oShadowOffset.z);
                // Bound all terms after the AABB test, including the largest supported extents.
                // Twice the upstream allowance also covers normalizing the near-unit game planes.
                margin = 0.001f + 4E-06f * (3f * p + distances + 3f * shadow + 4f * MaxRadius);
                if (!(margin >= 0f && margin < 5f)) return;
                PreparedCamera = c;
            }
            catch (Exception error)
            {
                PreparedCamera = null;
                if (SafetyGuard.RecordError("FastFrustumCull.Prepare", error)) _runtimeEnabled = false;
            }
        }

        private static bool PreparePlane(ref Plane plane, ref float distances,
            out float x, out float y, out float z, out float d,
            out float ux, out float uy, out float uz, out float k)
        {
            x = y = z = d = ux = uy = uz = k = 0f;
            Vector3 n = plane.normal;
            if (!ValidVector(n) || !Valid(plane.distance)) return false;
            float lengthSquared = n.x * n.x + n.y * n.y + n.z * n.z;
            // Unexpected/non-unit mod planes fall back; the error bound assumes unit normals.
            if (!(lengthSquared >= 0.99f && lengthSquared <= 1.01f)) return false;
            float inverseLength = (float)(1.0 / Math.Sqrt(lengthSquared));
            x = n.x * inverseLength; y = n.y * inverseLength; z = n.z * inverseLength;
            ux = Mathf.Abs(x); uy = Mathf.Abs(y); uz = Mathf.Abs(z); k = ux + uy + uz;
            // Vanilla expands each side of the object's AABB independently (verified in both
            // Intersect overloads). Sum positive component products, NOT max(0, dot(n, offset)):
            // mixed-sign products would cancel in a dot product and cause false culling.
            d = plane.distance * inverseLength + Mathf.Max(0f, x * oShadowOffset.x) +
                Mathf.Max(0f, y * oShadowOffset.y) + Mathf.Max(0f, z * oShadowOffset.z);
            distances += Mathf.Abs(plane.distance) + Mathf.Abs(plane.distance * inverseLength);
            return Valid(d) && k < 2f;
        }

        private static bool Valid(float value)
        {
            return value >= -1E7f && value <= 1E7f;
        }

        private static bool ValidVector(Vector3 value)
        {
            return Valid(value.x) && Valid(value.y) && Valid(value.z);
        }

        private static bool SameVector(Vector3 a, Vector3 b)
        {
            // Unity's Vector3 == is approximate; even small external edits must invalidate.
            return a.x == b.x && a.y == b.y && a.z == b.z;
        }

        private static bool SamePlane(ref Plane a, ref Plane b)
        {
            return a.distance == b.distance && SameVector(a.normal, b.normal);
        }

        private static bool IsCurrent()
        {
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId || !_runtimeEnabled) return false;
            RenderManager.CameraInfo c = PreparedCamera;
            if (c == null) return false;
            if (SamePlane(ref oA, ref c.m_planeA) && SamePlane(ref oB, ref c.m_planeB) &&
                SamePlane(ref oC, ref c.m_planeC) && SamePlane(ref oD, ref c.m_planeD) &&
                SamePlane(ref oE, ref c.m_planeE) && SamePlane(ref oF, ref c.m_planeF) &&
                SameVector(oBounds.center, c.m_bounds.center) && SameVector(oBounds.extents, c.m_bounds.extents) &&
                SameVector(oShadowOffset, c.m_shadowOffset)) return true;
            PreparedCamera = null;
            return false;
        }

        public static int TestSphere(Vector3 point, float radius)
        {
            if (!IsCurrent() || !(radius >= 0f && radius <= MaxRadius) || !ValidVector(point)) return Doubt;
            float x = point.x, y = point.y, z = point.z, m = margin;
            int aabb = TestAabb(x, y, z, radius, radius, radius);
            if (aabb != Inside) return aabb;
            // Vanilla tests the cube around the sphere, hence L1 normal length * radius.
            float v = ax * x + ay * y + az * z + ad + ak * radius; if (!(v > m)) return v < -m ? Outside : Doubt;
            v = bx * x + by * y + bz * z + bd + bk * radius; if (!(v > m)) return v < -m ? Outside : Doubt;
            v = cx * x + cy * y + cz * z + cd + ck * radius; if (!(v > m)) return v < -m ? Outside : Doubt;
            v = dx * x + dy * y + dz * z + dd + dk * radius; if (!(v > m)) return v < -m ? Outside : Doubt;
            v = ex * x + ey * y + ez * z + ed + ek * radius; if (!(v > m)) return v < -m ? Outside : Doubt;
            v = fx * x + fy * y + fz * z + fd + fk * radius; if (!(v > m)) return v < -m ? Outside : Doubt;
            return Inside;
        }

        public static int TestBox(ref Bounds b)
        {
            if (!IsCurrent()) return Doubt;
            Vector3 c = b.center, e = b.extents;
            float rx = e.x, ry = e.y, rz = e.z;
            if (!ValidVector(c) || !(rx >= 0f && rx <= MaxRadius && ry >= 0f && ry <= MaxRadius && rz >= 0f && rz <= MaxRadius)) return Doubt;
            float x = c.x, y = c.y, z = c.z, m = margin;
            int aabb = TestAabb(x, y, z, rx, ry, rz);
            if (aabb != Inside) return aabb;
            float v = ax * x + ay * y + az * z + ad + aux * rx + auy * ry + auz * rz; if (!(v > m)) return v < -m ? Outside : Doubt;
            v = bx * x + by * y + bz * z + bd + bux * rx + buy * ry + buz * rz; if (!(v > m)) return v < -m ? Outside : Doubt;
            v = cx * x + cy * y + cz * z + cd + cux * rx + cuy * ry + cuz * rz; if (!(v > m)) return v < -m ? Outside : Doubt;
            v = dx * x + dy * y + dz * z + dd + dux * rx + duy * ry + duz * rz; if (!(v > m)) return v < -m ? Outside : Doubt;
            v = ex * x + ey * y + ez * z + ed + eux * rx + euy * ry + euz * rz; if (!(v > m)) return v < -m ? Outside : Doubt;
            v = fx * x + fy * y + fz * z + fd + fux * rx + fuy * ry + fuz * rz; if (!(v > m)) return v < -m ? Outside : Doubt;
            return Inside;
        }

        private static int TestAabb(float x, float y, float z, float rx, float ry, float rz)
        {
            float sx = rx - margin, sy = ry - margin, sz = rz - margin;
            if (x + sx > minX && x - sx < maxX && y + sy > minY && y - sy < maxY && z + sz > minZ && z - sz < maxZ) return Inside;
            sx = rx + margin; sy = ry + margin; sz = rz + margin;
            return x + sx < minX || x - sx > maxX || y + sy < minY || y - sy > maxY || z + sz < minZ || z - sz > maxZ ? Outside : Doubt;
        }

        private static IEnumerable<CodeInstruction> IntersectTranspiler(IEnumerable<CodeInstruction> instructions,
            ILGenerator il, MethodBase __originalMethod)
        {
            List<CodeInstruction> original = new List<CodeInstruction>(instructions);
            List<CodeInstruction> patched = null;
            bool success = SafetyGuard.RunSafe("FastFrustumCull.Transpiler", delegate
            {
                MethodInfo target = __originalMethod as MethodInfo;
                if (target == null || target.IsStatic || target.DeclaringType != typeof(RenderManager.CameraInfo) ||
                    target.Name != "Intersect" || target.ReturnType != typeof(bool) || original.Count == 0)
                    throw new InvalidOperationException("Unexpected CameraInfo.Intersect method.");
                ParameterInfo[] args = target.GetParameters();
                bool box = args.Length == 1 && args[0].ParameterType == typeof(Bounds);
                bool sphere = args.Length == 2 && args[0].ParameterType == typeof(Vector3) && args[1].ParameterType == typeof(float);
                if (!box && !sphere) throw new InvalidOperationException("Unexpected Intersect arguments.");
                MethodInfo test = typeof(FastFrustumCull).GetMethod(box ? "TestBox" : "TestSphere");
                FieldInfo prepared = typeof(FastFrustumCull).GetField("PreparedCamera");
                if (test == null || prepared == null) throw new MissingMemberException("FastFrustumCull helpers unavailable.");
                Label vanilla = il.DefineLabel();
                LocalBuilder result = il.DeclareLocal(typeof(int));
                List<CodeInstruction> output = new List<CodeInstruction>(original.Count + 16);
                output.Add(new CodeInstruction(OpCodes.Ldarg_0, null));
                output.Add(new CodeInstruction(OpCodes.Ldsfld, prepared));
                output.Add(new CodeInstruction(OpCodes.Bne_Un, vanilla));
                if (box) output.Add(new CodeInstruction(OpCodes.Ldarga_S, (byte)1));
                else
                {
                    output.Add(new CodeInstruction(OpCodes.Ldarg_1, null));
                    output.Add(new CodeInstruction(OpCodes.Ldarg_2, null));
                }
                output.Add(new CodeInstruction(OpCodes.Call, test));
                output.Add(new CodeInstruction(OpCodes.Stloc, result));
                output.Add(new CodeInstruction(OpCodes.Ldloc, result));
                output.Add(new CodeInstruction(OpCodes.Ldc_I4_0, null));
                output.Add(new CodeInstruction(OpCodes.Blt, vanilla));
                output.Add(new CodeInstruction(OpCodes.Ldloc, result));
                // After rejecting Doubt, the only values are the valid boolean IL values 0/1.
                output.Add(new CodeInstruction(OpCodes.Ret, null));
                // Both branches arrive with an empty stack. A separate nop keeps all original
                // labels/exception blocks intact, including a try block at the first instruction.
                CodeInstruction fallback = new CodeInstruction(OpCodes.Nop, null);
                fallback.labels.Add(vanilla);
                output.Add(fallback);
                output.AddRange(original);
                patched = output;
            });
            return success ? patched : original;
        }
    }
}
