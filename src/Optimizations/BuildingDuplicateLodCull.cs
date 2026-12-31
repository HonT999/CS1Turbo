/*
 * MIT License
 * Copyright (c) 2026 Andrea Ghirardi
 *
 * Adapted from MOREFPS (commit 29a0d67, Source/Culling.cs `Doppi` rev 29 & Source/Patch.cs):
 * https://github.com/AndreaGhirardi83/MOREFPS
 * CS1 Turbo adaptations:
 *   - Strict Harmony priority envelope around BuildingLodInstancer on BuildingManager.EndRenderingImpl
 *     (Prefix: Priority.First, Finalizer: Priority.Last).
 *   - All-or-nothing installation rolling back ONLY this module's exact MethodInfo patches on failure
 *     (never removes sibling patches sharing CS1TurboRuntime.HarmonyId).
 *   - Forward-safe MegaRenderGroup layer readiness guard when (m_groupMask & bit) == 0.
 *   - Conservative guards for m_lodMeshData == null, m_lodHasDifferentShader, and followTerrain sub-meshes.
 *   - Pure scalar corner-bounds math (zero newobj / newarr / box in hot IL paths).
 *   - SafetyGuard 3-error circuit breaker, opt-in default OFF, ModCompatRegistry MoreFPS auto-OFF.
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
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Threading;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    /// <summary>
    /// Opt-in B-01 optimization (MIT MOREFPS Doppi, rev 29):
    /// Inside BuildingManager.EndRenderingImpl loop 1 (squares kept "near" by another layer such as props),
    /// skips drawing a building's LOD model a second time when its building layer is already rendered via
    /// the merged RenderGroup / MegaRenderGroup mesh and the model fits within the block bounds (+2 m).
    /// Props, problem icons, full close-up models, upgrading/collapsed buildings, followTerrain sub-meshes,
    /// different-shader LODs, and loop 2 (m_buildingGrid2) are left untouched on the vanilla path.
    /// Strictly C# 3.0 / .NET 3.5 with zero heap allocations on hot paths.
    /// </summary>
    public static class BuildingDuplicateLodCull
    {
        private const string SafetyModule = "BuildingDuplicateLodCull";
        private const float BlockMargin = 2f;
        private const int GridResolution = 270;
        private const int GroupResolution = 45;
        private const int MegaGroupResolution = 9;
        private const int CellsPerGroup = 6;
        private const int GroupsPerMega = 5;
        private const int MaxLayerWalk = 32;

        // Harmony priority contract with BuildingLodInstancer (Prefix=Low/300, Finalizer=High/600)
        // and RenderDiagProfiler (Prefix/Finalizer=Normal/400) on BuildingManager.EndRenderingImpl.
        public const int EndRenderingPrefixPriority = Priority.First;       // 800 (outermost)
        public const int EndRenderingFinalizerPriority = Priority.Last;     // 0   (outermost)
        public const int RenderInstancePrefixPriority = Priority.VeryHigh;  // 700
        public const int RenderInstanceFinalizerPriority = Priority.VeryLow;// 100
        public const int RenderMeshPrefixPriority = Priority.High;          // 600 (before m_lodLocations append)

        private static bool _isPatched = false;
        private static bool _runtimeEnabled = false;
        private static bool _tripped = false;
        private static bool _inBuildingManager = false;
        private static bool _skipLod = false;
        private static int _mainThreadId = -1;

        private static float _blockMinX;
        private static float _blockMinZ;
        private static float _blockMaxX;
        private static float _blockMaxY;
        private static float _blockMaxZ;

        private static string _installStatus = "not_installed";
        private static int _errorCount = 0;

        // Current-frame accumulators and last-completed-frame snapshots
        private static int _skippedCur = 0;
        private static int _skippedLast = 0;
        private static int _mainSkippedCur = 0;
        private static int _mainSkippedLast = 0;
        private static int _subSkippedCur = 0;
        private static int _subSkippedLast = 0;
        private static int _evaluatedCur = 0;
        private static int _evaluatedLast = 0;
        private static int _megaCheckedCur = 0;
        private static int _megaCheckedLast = 0;
        private static long _skippedTotal = 0;

        // Offline test seams (never used in normal gameplay)
        private static bool _useTestGroups = false;
        private static RenderGroup[] _testGroups = null;
        private static MegaRenderGroup[] _testMegaGroups = null;
        private static bool _useTestCanUseGroupMesh = false;
        private static bool _testCanUseGroupMeshResult = false;

        public static bool IsPatched { get { return _isPatched; } }
        public static bool IsTripped { get { return _tripped; } }
        public static bool IsRuntimeEnabled { get { return _runtimeEnabled; } }
        public static int SkippedLastFrame { get { return _skippedLast; } }
        public static int EvaluatedLastFrame { get { return _evaluatedLast; } }
        public static long SkippedTotal { get { return _skippedTotal; } }
        public static string InstallStatus { get { return _installStatus; } }

        public static void UpdateConfig(TurboConfig cfg)
        {
            bool enable = cfg != null &&
                cfg.Enabled &&
                cfg.EnableBuildingDuplicateLodCull &&
                _isPatched &&
                !_tripped &&
                !CS1TurboRuntime.SafeModeActive &&
                !cfg.CompatMoreFps &&
                !(CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsMoreFpsCompatActive(cfg));

            if (!enable)
            {
                _runtimeEnabled = false;
                _inBuildingManager = false;
                _skipLod = false;
                return;
            }
            _runtimeEnabled = true;
        }

        public static void ResetSessionCache()
        {
            _inBuildingManager = false;
            _skipLod = false;
            _blockMinX = 0f;
            _blockMinZ = 0f;
            _blockMaxX = 0f;
            _blockMaxY = 0f;
            _blockMaxZ = 0f;
            _skippedCur = 0;
            _skippedLast = 0;
            _mainSkippedCur = 0;
            _mainSkippedLast = 0;
            _subSkippedCur = 0;
            _subSkippedLast = 0;
            _evaluatedCur = 0;
            _evaluatedLast = 0;
            _megaCheckedCur = 0;
            _megaCheckedLast = 0;
            _skippedTotal = 0;
        }

        internal static void ResetPatchState()
        {
            _isPatched = false;
            _runtimeEnabled = false;
            _tripped = false;
            _errorCount = 0;
            _installStatus = "not_installed";
            ResetSessionCache();
        }

        public static void InstallPatches(Harmony harmony, TurboConfig cfg)
        {
            if (_isPatched || harmony == null || cfg == null || !cfg.Enabled || !cfg.EnableBuildingDuplicateLodCull ||
                CS1TurboRuntime.SafeModeActive || cfg.CompatMoreFps ||
                (CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsMoreFpsCompatActive(cfg)))
                return;

            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _tripped = false;
            _inBuildingManager = false;
            _skipLod = false;
            bool patchesInstalled = false;

            bool runOk = SafetyGuard.RunSafe("BuildingDuplicateLodCull.Install", delegate
            {
                const BindingFlags instFlags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
                const BindingFlags instPubFlags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.DeclaredOnly;
                const BindingFlags statPubFlags = BindingFlags.Static | BindingFlags.Public | BindingFlags.DeclaredOnly;
                const BindingFlags patchFlags = BindingFlags.Static | BindingFlags.Public;

                // Resolve and validate ALL 4 targets + 6 hook methods before patching anything.
                MethodInfo endRender = typeof(BuildingManager).GetMethod("EndRenderingImpl", instFlags, null,
                    new Type[] { typeof(RenderManager.CameraInfo) }, null);
                MethodInfo renderInstance = typeof(Building).GetMethod("RenderInstance", instPubFlags, null,
                    new Type[] { typeof(RenderManager.CameraInfo), typeof(ushort), typeof(int) }, null);
                MethodInfo renderMainMesh = typeof(BuildingAI).GetMethod("RenderMesh", statPubFlags, null,
                    new Type[] { typeof(RenderManager.CameraInfo), typeof(ushort), typeof(Building).MakeByRefType(), typeof(BuildingInfo), typeof(RenderManager.Instance).MakeByRefType() }, null);
                MethodInfo renderSubMesh = typeof(BuildingAI).GetMethod("RenderMesh", statPubFlags, null,
                    new Type[] { typeof(RenderManager.CameraInfo), typeof(Building).MakeByRefType(), typeof(BuildingInfo), typeof(BuildingInfoBase), typeof(Matrix4x4), typeof(RenderManager.Instance).MakeByRefType(), typeof(bool) }, null);

                if (endRender == null || endRender.ReturnType != typeof(void))
                    throw new MissingMethodException("BuildingManager", "EndRenderingImpl");
                if (renderInstance == null || renderInstance.ReturnType != typeof(void))
                    throw new MissingMethodException("Building", "RenderInstance(CameraInfo,ushort,int)");
                if (renderMainMesh == null || renderMainMesh.ReturnType != typeof(void))
                    throw new MissingMethodException("BuildingAI", "RenderMesh(5-arg)");
                if (renderSubMesh == null || renderSubMesh.ReturnType != typeof(void))
                    throw new MissingMethodException("BuildingAI", "RenderMesh(7-arg)");

                MethodInfo endPreMi = typeof(BuildingDuplicateLodCull).GetMethod("EndRenderingPrefix", patchFlags);
                MethodInfo endFinMi = typeof(BuildingDuplicateLodCull).GetMethod("EndRenderingFinalizer", patchFlags);
                MethodInfo riPreMi = typeof(BuildingDuplicateLodCull).GetMethod("RenderInstancePrefix", patchFlags);
                MethodInfo riFinMi = typeof(BuildingDuplicateLodCull).GetMethod("RenderInstanceFinalizer", patchFlags);
                MethodInfo mainPreMi = typeof(BuildingDuplicateLodCull).GetMethod("RenderMainMeshPrefix", patchFlags);
                MethodInfo subPreMi = typeof(BuildingDuplicateLodCull).GetMethod("RenderSubMeshPrefix", patchFlags);

                if (endPreMi == null || endFinMi == null || riPreMi == null || riFinMi == null || mainPreMi == null || subPreMi == null)
                    throw new MissingMethodException("BuildingDuplicateLodCull", "patch hook method missing");

                bool pMain = false;
                bool pSub = false;
                bool pInst = false;
                bool pEnd = false;
                try
                {
                    HarmonyMethod mainPre = new HarmonyMethod(mainPreMi);
                    mainPre.priority = RenderMeshPrefixPriority;
                    harmony.Patch(renderMainMesh, mainPre, null, null, null);
                    pMain = true;

                    HarmonyMethod subPre = new HarmonyMethod(subPreMi);
                    subPre.priority = RenderMeshPrefixPriority;
                    harmony.Patch(renderSubMesh, subPre, null, null, null);
                    pSub = true;

                    HarmonyMethod riPre = new HarmonyMethod(riPreMi);
                    riPre.priority = RenderInstancePrefixPriority;
                    HarmonyMethod riFin = new HarmonyMethod(riFinMi);
                    riFin.priority = RenderInstanceFinalizerPriority;
                    harmony.Patch(renderInstance, riPre, null, null, riFin);
                    pInst = true;

                    HarmonyMethod endPre = new HarmonyMethod(endPreMi);
                    endPre.priority = EndRenderingPrefixPriority;
                    HarmonyMethod endFin = new HarmonyMethod(endFinMi);
                    endFin.priority = EndRenderingFinalizerPriority;
                    harmony.Patch(endRender, endPre, null, null, endFin);
                    pEnd = true;

                    patchesInstalled = true;
                    _installStatus = "ok";
                    SafetyGuard.Log("BuildingDuplicateLodCull installed (4-hook MIT MOREFPS Doppi envelope: EndPre=" +
                        EndRenderingPrefixPriority + ", EndFin=" + EndRenderingFinalizerPriority +
                        ", RIPre=" + RenderInstancePrefixPriority + ", RIFin=" + RenderInstanceFinalizerPriority +
                        ", MeshPre=" + RenderMeshPrefixPriority + ").");
                }
                catch (Exception ex)
                {
                    // Roll back ONLY this module's exact patch methods so sibling patches sharing HarmonyId stay intact.
                    if (pEnd) { TryUnpatchExact(harmony, endRender, endPreMi); TryUnpatchExact(harmony, endRender, endFinMi); }
                    if (pInst) { TryUnpatchExact(harmony, renderInstance, riPreMi); TryUnpatchExact(harmony, renderInstance, riFinMi); }
                    if (pSub) { TryUnpatchExact(harmony, renderSubMesh, subPreMi); }
                    if (pMain) { TryUnpatchExact(harmony, renderMainMesh, mainPreMi); }
                    _installStatus = "error: " + ex.Message;
                    throw;
                }
            });

            _isPatched = runOk && patchesInstalled;
            if (_isPatched) UpdateConfig(cfg);
            else _runtimeEnabled = false;
        }

        private static void TryUnpatchExact(Harmony harmony, MethodBase target, MethodInfo patchMethod)
        {
            if (harmony == null || target == null || patchMethod == null) return;
            try { harmony.Unpatch(target, patchMethod); } catch { }
        }

        // =====================================================================
        // Hot Rendering Hooks (STRICTLY ZERO newobj / newarr / box)
        // =====================================================================
        public static void EndRenderingPrefix()
        {
            _inBuildingManager = false;
            _skipLod = false;
            if (!_runtimeEnabled || _tripped) return;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId) return;

            _skippedCur = 0;
            _mainSkippedCur = 0;
            _subSkippedCur = 0;
            _evaluatedCur = 0;
            _megaCheckedCur = 0;
            _inBuildingManager = true;
        }

        public static void EndRenderingFinalizer()
        {
            _skipLod = false;
            if (!_inBuildingManager) return;
            _inBuildingManager = false;

            _skippedLast = _skippedCur;
            _mainSkippedLast = _mainSkippedCur;
            _subSkippedLast = _subSkippedCur;
            _evaluatedLast = _evaluatedCur;
            _megaCheckedLast = _megaCheckedCur;
            _skippedTotal += _skippedCur;
            if (_skippedCur > 0)
                SafetyGuard.RecordSuccess(SafetyModule);
        }

        public static void RenderInstancePrefix(ref Building __instance, ushort buildingID, int layerMask, out bool __state)
        {
            __state = _skipLod;
            _skipLod = false;
            if (!_inBuildingManager || !_runtimeEnabled || _tripped) return;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId) return;

            try
            {
                EvaluateBuildingForSkip(ref __instance, buildingID, layerMask);
            }
            catch (Exception ex)
            {
                _skipLod = false;
                RecordHotError(ex);
            }
        }

        internal static void EvaluateBuildingForSkip(ref Building building, ushort buildingID, int layerMask)
        {
            if ((building.m_flags & (Building.Flags.Collapsed | Building.Flags.Upgrading)) != Building.Flags.None)
                return;

            BuildingInfo info = building.Info;
            if (ReferenceEquals(info, null)) return;

            int layer = info.m_prefabDataLayer;
            if ((uint)layer >= 32u) return;

            int bit = 1 << layer;
            if ((layerMask & bit) == 0) return;

            RenderGroup[] groups;
            MegaRenderGroup[] megas;
            if (_useTestGroups)
            {
                groups = _testGroups;
                megas = _testMegaGroups;
            }
            else
            {
                if (!RenderManager.exists) return;
                RenderManager rm = RenderManager.instance;
                groups = rm.m_groups;
                megas = rm.m_megaGroups;
            }
            if (groups == null) return;

            Vector3 pos = building.m_position;
            int cx = (int)(pos.x / 64f + 135f);
            if (cx < 0) cx = 0;
            else if (cx >= GridResolution) cx = GridResolution - 1;
            int cz = (int)(pos.z / 64f + 135f);
            if (cz < 0) cz = 0;
            else if (cz >= GridResolution) cz = GridResolution - 1;

            int gx = cx / CellsPerGroup;
            int gz = cz / CellsPerGroup;
            int gi = gz * GroupResolution + gx;
            if ((uint)gi >= (uint)groups.Length) return;

            RenderGroup g = groups[gi];
            if (g == null) return;

            // Layer must be rendered as a block (not near) AND this call must come from loop 1 (has a near layer in mask).
            if ((g.m_layersRendered & bit) == 0 || (g.m_instanceMask & bit) != 0) return;
            if ((layerMask & g.m_instanceMask) == 0) return;

            RenderGroup.MeshLayer ml = g.GetLayer(layer);
            if (ml == null || ml.m_dataDirty || ml.m_meshDirty || ml.m_triangleCount <= 0) return;
            if (ml.m_mesh == null || ReferenceEquals(ml.m_mesh.m_mesh, null)) return;

            // When the layer is drawn via MegaRenderGroup (bit clear in m_groupMask), verify its merged mesh is ready.
            int mi = (gz / GroupsPerMega) * MegaGroupResolution + (gx / GroupsPerMega);
            if (megas == null || (uint)mi >= (uint)megas.Length) return;
            MegaRenderGroup mg = megas[mi];
            if (mg == null) return;
            if ((mg.m_groupMask & bit) == 0)
            {
                _megaCheckedCur++;
                if (!IsMegaLayerReady(mg, layer)) return;
            }

            if (_useTestCanUseGroupMesh)
            {
                if (!_testCanUseGroupMeshResult) return;
            }
            else
            {
                BuildingAI ai = info.m_buildingAI;
                if (ReferenceEquals(ai, null) || !ai.CanUseGroupMesh(buildingID, ref building)) return;
            }

            Vector3 mn = ml.m_bounds.min;
            Vector3 mx = ml.m_bounds.max;
            _blockMinX = mn.x;
            _blockMinZ = mn.z;
            _blockMaxX = mx.x;
            _blockMaxY = mx.y;
            _blockMaxZ = mx.z;
            _skipLod = true;
            _evaluatedCur++;
        }

        internal static bool IsMegaLayerReady(MegaRenderGroup mg, int layer)
        {
            MegaRenderGroup.MeshLayer mml = mg.m_layers;
            int guard = 0;
            while (mml != null && guard < MaxLayerWalk)
            {
                if (mml.m_layer == layer)
                    return !mml.m_meshDirty && mml.m_triangleCount > 0 && !ReferenceEquals(mml.m_mesh, null);
                mml = mml.m_nextLayer;
                guard++;
            }
            return false;
        }

        public static void RenderInstanceFinalizer(bool __state)
        {
            _skipLod = __state;
        }

        public static bool RenderMainMeshPrefix(RenderManager.CameraInfo cameraInfo, BuildingInfo info, ref RenderManager.Instance instance)
        {
            if (!_skipLod) return true;
            try
            {
                if (ReferenceEquals(info, null) || cameraInfo == null) return true;
                if (info.m_lodMeshData == null || info.m_lodHasDifferentShader) return true;
                if (cameraInfo.CheckRenderDistance(instance.m_position, info.m_minLodDistance)) return true;
                if (!IsInsideBlock(ref instance.m_dataMatrix1, info.m_generatedInfo)) return true;
            }
            catch (Exception ex)
            {
                RecordHotError(ex);
                return true;
            }
            _skippedCur++;
            _mainSkippedCur++;
            return false;
        }

        public static bool RenderSubMeshPrefix(RenderManager.CameraInfo cameraInfo, BuildingInfoBase subInfo, Matrix4x4 matrix, ref RenderManager.Instance instance, bool followTerrain)
        {
            if (!_skipLod || followTerrain) return true;
            try
            {
                if (ReferenceEquals(subInfo, null) || cameraInfo == null) return true;
                if (subInfo.m_lodMeshData == null || subInfo.m_lodHasDifferentShader) return true;
                if (cameraInfo.CheckRenderDistance(instance.m_position, subInfo.m_minLodDistance)) return true;
                Matrix4x4 combined = instance.m_dataMatrix1 * matrix;
                if (!IsInsideBlock(ref combined, subInfo.m_generatedInfo)) return true;
            }
            catch (Exception ex)
            {
                RecordHotError(ex);
                return true;
            }
            _skippedCur++;
            _subSkippedCur++;
            return false;
        }

        internal static bool IsInsideBlock(ref Matrix4x4 m, BuildingInfoGen gi)
        {
            if (ReferenceEquals(gi, null)) return false;
            float ax = gi.m_min.x;
            float az = gi.m_min.z;
            float bx = gi.m_max.x;
            float by = gi.m_max.y;
            float bz = gi.m_max.z;

            float minX = _blockMinX - BlockMargin;
            float maxX = _blockMaxX + BlockMargin;
            float maxY = _blockMaxY + BlockMargin;
            float minZ = _blockMinZ - BlockMargin;
            float maxZ = _blockMaxZ + BlockMargin;

            // Unrolled 4 top corners transformed by m (equivalent to MultiplyPoint3x4, zero newobj).
            if (!CornerInside(
                m.m00 * ax + m.m01 * by + m.m02 * az + m.m03,
                m.m10 * ax + m.m11 * by + m.m12 * az + m.m13,
                m.m20 * ax + m.m21 * by + m.m22 * az + m.m23,
                minX, maxX, maxY, minZ, maxZ)) return false;

            if (!CornerInside(
                m.m00 * bx + m.m01 * by + m.m02 * az + m.m03,
                m.m10 * bx + m.m11 * by + m.m12 * az + m.m13,
                m.m20 * bx + m.m21 * by + m.m22 * az + m.m23,
                minX, maxX, maxY, minZ, maxZ)) return false;

            if (!CornerInside(
                m.m00 * ax + m.m01 * by + m.m02 * bz + m.m03,
                m.m10 * ax + m.m11 * by + m.m12 * bz + m.m13,
                m.m20 * ax + m.m21 * by + m.m22 * bz + m.m23,
                minX, maxX, maxY, minZ, maxZ)) return false;

            if (!CornerInside(
                m.m00 * bx + m.m01 * by + m.m02 * bz + m.m03,
                m.m10 * bx + m.m11 * by + m.m12 * bz + m.m13,
                m.m20 * bx + m.m21 * by + m.m22 * bz + m.m23,
                minX, maxX, maxY, minZ, maxZ)) return false;

            return true;
        }

        private static bool CornerInside(float px, float py, float pz, float minX, float maxX, float maxY, float minZ, float maxZ)
        {
            // Implicitly returns false if any coordinate or bound is NaN.
            return px >= minX && px <= maxX && pz >= minZ && pz <= maxZ && py <= maxY;
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static void RecordHotError(Exception ex)
        {
            _errorCount++;
            SafetyGuard.RecordError(SafetyModule, ex);
            if (SafetyGuard.IsTripped(SafetyModule))
            {
                _tripped = true;
                _runtimeEnabled = false;
                _skipLod = false;
                _inBuildingManager = false;
            }
        }

        public static void GetStatsSnapshot(
            out bool enabled,
            out bool patched,
            out bool tripped,
            out int skippedLastFrame,
            out int mainSkippedLastFrame,
            out int subSkippedLastFrame,
            out int evaluatedLastFrame,
            out int megaCheckedLastFrame,
            out long skippedTotal,
            out int errorCount,
            out string status)
        {
            enabled = _runtimeEnabled;
            patched = _isPatched;
            tripped = _tripped;
            skippedLastFrame = _skippedLast;
            mainSkippedLastFrame = _mainSkippedLast;
            subSkippedLastFrame = _subSkippedLast;
            evaluatedLastFrame = _evaluatedLast;
            megaCheckedLastFrame = _megaCheckedLast;
            skippedTotal = _skippedTotal;
            errorCount = _errorCount;
            status = _installStatus;
        }

        // =====================================================================
        // Offline Test Seams
        // =====================================================================
        internal static void ResetTestState()
        {
            SafetyGuard.ResetAll();
            _isPatched = false;
            _runtimeEnabled = false;
            _tripped = false;
            _inBuildingManager = false;
            _skipLod = false;
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _errorCount = 0;
            _installStatus = "test";
            _useTestGroups = false;
            _testGroups = null;
            _testMegaGroups = null;
            _useTestCanUseGroupMesh = false;
            _testCanUseGroupMeshResult = false;
            ResetSessionCache();
        }

        internal static void ConfigureForTest(bool patched, bool enabled, bool inBuildingManager)
        {
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _isPatched = patched;
            _runtimeEnabled = enabled;
            _inBuildingManager = inBuildingManager;
            _skipLod = false;
            _tripped = false;
        }

        internal static void SetTestGroups(RenderGroup[] groups, MegaRenderGroup[] megas)
        {
            _useTestGroups = true;
            _testGroups = groups;
            _testMegaGroups = megas;
        }

        internal static void SetTestCanUseGroupMesh(bool allow)
        {
            _useTestCanUseGroupMesh = true;
            _testCanUseGroupMeshResult = allow;
        }

        internal static bool SimulateErrorForTest(Exception ex)
        {
            RecordHotError(ex);
            return _tripped;
        }
    }
}
