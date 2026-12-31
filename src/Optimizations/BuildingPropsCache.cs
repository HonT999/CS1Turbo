using System;
using System.Reflection;
using System.Threading;
using ColossalFramework;
using ColossalFramework.Math;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    /// <summary>
    /// Isolated, opt-in cache for BuildingAI.RenderProps static per-building prop computation.
    /// Verified against Assembly-CSharp.dll (docs/STEP21_BUILDINGPROPS_DESIGN.md).
    /// Strictly C# 3.0 / .NET 3.5, bounded pre-allocated pools, zero heap allocations on hot paths.
    /// </summary>
    public static class BuildingPropsCache
    {
        public const int MaxCachedBuildings = 4096;
        public const int MaxPooledEntries = 65536;
        public const int MaxPropsPerBuilding = 256;
        private const int DefaultBuildingCapacity = 65536;
        private const int MaxBuildingTableCapacity = 262144;
        private const int MaxAiTypeCache = 128;

        private const byte FlagIsTree = 1;
        private const byte FlagIsFixed = 2;

        private const float ExtraYScale = 0.015625f; // 1 / 64f
        private const string SafetyModule = "BuildingPropsCache";

        private delegate Vector4 GetEventBillboardRectDel(BuildingAI instance, InstanceID id, ref Building data);
        private delegate Color GetPropColorDel(BuildingAI instance, ushort buildingID, ref Building data, int propIndex);

        private struct CachedPropEntry
        {
            public PropInfo FinalProp;
            public TreeInfo FinalTree;
            public Vector3 WorldPos;
            public float Scale;
            public float AngleOrBrightness;
            public Color StaticColor;
            public short PropArrayIndex;
            public byte Flags;
        }

        private struct CachedBuildingSlot
        {
            public int BuildingId;
            public int DistrictEpoch;

            // O(1) CSM / mod-safe fingerprint
            public BuildingInfo Info;
            public BuildingInfo.Prop[] PropsArray;
            public Vector3 DataPos;
            public float DataAngle;
            public int DataLength;
            public ushort DirectParentId;
            public ushort RootParentId;
            public Vector3 RootParentPos;
            public Vector3 InstancePos;
            public float MatM00;
            public float MatM01;
            public float MatM02;
            public float MatM03;
            public float MatM10;
            public float MatM11;
            public float MatM12;
            public float MatM13;
            public float MatM20;
            public float MatM21;
            public float MatM22;
            public float MatM23;
            public bool RequireHeightMap;
            public bool ColorizeEverything;
            public bool RandomEffectTiming;

            // Partitioned flat pool slice: [PoolStart .. PoolStart + FixedCount) = fixed,
            // [PoolStart + FixedCount .. PoolStart + TotalCount) = non-fixed.
            public int PoolStart;
            public int FixedCount;
            public int TotalCount;
            public int FixedLayerMask;
            public int NonFixedLayerMask;
            public bool FixedHasEffects;
            public bool NonFixedHasEffects;
            public bool NeedsBillboardDel;
            public bool NeedsDynamicColorDel;
        }

        // Pre-allocated bounded pools (zero steady-state heap allocations)
        private static int[] _buildingToSlot = new int[DefaultBuildingCapacity];
        private static readonly CachedBuildingSlot[] _slots = new CachedBuildingSlot[MaxCachedBuildings];
        private static readonly CachedPropEntry[] _pool = new CachedPropEntry[MaxPooledEntries];
        private static readonly CachedPropEntry[] _scratchFixed = new CachedPropEntry[MaxPropsPerBuilding];
        private static readonly CachedPropEntry[] _scratchNonFixed = new CachedPropEntry[MaxPropsPerBuilding];

        // Flat AI subclass override cache for BuildingAI.GetPropRenderID (zero reflection on hot path)
        private static readonly Type[] _aiTypes = new Type[MaxAiTypeCache];
        private static readonly bool[] _aiOverridesRenderId = new bool[MaxAiTypeCache];
        private static int _aiTypeCount = 0;

        // Open-instance virtual delegates bound once during InstallPatches
        private static GetEventBillboardRectDel _getEventBillboardRect;
        private static GetPropColorDel _getPropColor;

        private static int _slotCursor = 0;
        private static int _poolCursor = 0;
        private static int _districtEpoch = 1;
        private static int _mainThreadId = -1;
        private static bool _runtimeEnabled = false;
        private static bool _isPatched = false;
        private static bool _tripped = false;

        // Diagnostics counters (read by tests / diagnostics only)
        private static long _cacheHits = 0;
        private static long _cacheMisses = 0;
        private static long _fingerprintMismatches = 0;
        private static long _evictions = 0;

        public static int CacheCapacity { get { return MaxCachedBuildings; } }
        public static int PoolCapacity { get { return MaxPooledEntries; } }
        public static int CachedBuildingCount { get { return _slotCursor; } }
        public static int CachedEntryCount { get { return _poolCursor; } }
        public static int DistrictEpoch { get { return _districtEpoch; } }
        public static long CacheHits { get { return _cacheHits; } }
        public static long CacheMisses { get { return _cacheMisses; } }
        public static long FingerprintMismatches { get { return _fingerprintMismatches; } }
        public static long Evictions { get { return _evictions; } }
        public static bool IsTripped { get { return _tripped; } }
        public static bool IsPatched { get { return _isPatched; } }
        public static bool IsRuntimeEnabled { get { return _runtimeEnabled; } }

        static BuildingPropsCache()
        {
            ClearMappingsAndPools();
        }

        private static void ClearMappingsAndPools()
        {
            for (int i = 0; i < _buildingToSlot.Length; i++)
                _buildingToSlot[i] = -1;
            Array.Clear(_slots, 0, MaxCachedBuildings);
            for (int i = 0; i < MaxCachedBuildings; i++)
                _slots[i].BuildingId = -1;
            Array.Clear(_pool, 0, MaxPooledEntries);
            Array.Clear(_scratchFixed, 0, MaxPropsPerBuilding);
            Array.Clear(_scratchNonFixed, 0, MaxPropsPerBuilding);
            _slotCursor = 0;
            _poolCursor = 0;
        }

        private static void ClearActiveSlotsOnly()
        {
            int sc = _slotCursor;
            int pc = _poolCursor;
            int mapLen = _buildingToSlot.Length;
            for (int i = 0; i < sc; i++)
            {
                int bid = _slots[i].BuildingId;
                if ((uint)bid < (uint)mapLen)
                    _buildingToSlot[bid] = -1;
                _slots[i].BuildingId = -1;
                _slots[i].Info = null;
                _slots[i].PropsArray = null;
                _slots[i].TotalCount = 0;
                _slots[i].FixedCount = 0;
            }
            if (pc > 0)
            {
                for (int i = 0; i < pc; i++)
                {
                    _pool[i].FinalProp = null;
                    _pool[i].FinalTree = null;
                }
            }
            _slotCursor = 0;
            _poolCursor = 0;
            _evictions++;
        }

        public static void UpdateConfig(TurboConfig cfg)
        {
            bool enable = cfg != null && cfg.Enabled && cfg.EnableBuildingPropsCache && !_tripped &&
                !CS1TurboRuntime.SafeModeActive &&
                !(CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsPropVisibilityCompatActive(cfg));
            if (!enable && _runtimeEnabled)
            {
                ResetSessionCache();
            }
            _runtimeEnabled = enable;
        }

        public static void EnsureTableCapacity()
        {
            try
            {
                if (!BuildingManager.exists) return;
                Array16<Building> arr = BuildingManager.instance.m_buildings;
                if (arr == null || arr.m_buffer == null) return;
                int needed = arr.m_buffer.Length;
                if (arr.m_size > (uint)needed && arr.m_size <= (uint)MaxBuildingTableCapacity)
                    needed = (int)arr.m_size;
                if (needed <= _buildingToSlot.Length || needed > MaxBuildingTableCapacity) return;

                ResetSessionCache();
                int[] grown = new int[needed];
                for (int i = 0; i < needed; i++) grown[i] = -1;
                _buildingToSlot = grown;
                SafetyGuard.Log("BuildingPropsCache resized building lookup table to " + needed + " (Limit Changer safe).");
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("BuildingPropsCache.EnsureTableCapacity", ex);
            }
        }

        public static void ResetSessionCache()
        {
            ClearMappingsAndPools();
            Interlocked.Increment(ref _districtEpoch);
        }

        internal static void ResetPatchState()
        {
            _isPatched = false;
            _runtimeEnabled = false;
            _tripped = false;
            _getEventBillboardRect = null;
            _getPropColor = null;
            Array.Clear(_aiTypes, 0, MaxAiTypeCache);
            Array.Clear(_aiOverridesRenderId, 0, MaxAiTypeCache);
            _aiTypeCount = 0;
            ClearMappingsAndPools();
        }

        public static void InstallPatches(Harmony harmony, TurboConfig cfg)
        {
            if (_isPatched || harmony == null || cfg == null || !cfg.Enabled || !cfg.EnableBuildingPropsCache) return;

            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _tripped = false;
            ClearMappingsAndPools();
            _isPatched = SafetyGuard.RunSafe("BuildingPropsCache.Install", delegate
            {
                const BindingFlags instFlags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic;
                const BindingFlags statFlags = BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic;

                // Bind open-instance virtual delegates for protected BuildingAI hooks (zero alloc per frame).
                MethodInfo billboardMi = typeof(BuildingAI).GetMethod("GetEventBillboardRect", instFlags, null,
                    new Type[] { typeof(InstanceID), typeof(Building).MakeByRefType() }, null);
                MethodInfo propColorMi = typeof(BuildingAI).GetMethod("GetPropColor", instFlags, null,
                    new Type[] { typeof(ushort), typeof(Building).MakeByRefType(), typeof(int) }, null);
                _getEventBillboardRect = TryBindBillboardDelegate(billboardMi);
                _getPropColor = TryBindPropColorDelegate(propColorMi);

                // Core 8-arg RenderProps target (DummyBuildingAI & 7-arg overload both funnel here).
                MethodInfo renderProps = typeof(BuildingAI).GetMethod("RenderProps", instFlags | BindingFlags.DeclaredOnly, null,
                    new Type[]
                    {
                        typeof(RenderManager.CameraInfo),
                        typeof(ushort),
                        typeof(Building).MakeByRefType(),
                        typeof(int),
                        typeof(RenderManager.Instance).MakeByRefType(),
                        typeof(bool),
                        typeof(bool),
                        typeof(bool)
                    }, null);
                if (renderProps == null || renderProps.ReturnType != typeof(void))
                    throw new MissingMethodException("BuildingAI", "RenderProps(8-arg)");

                HarmonyMethod prefix = new HarmonyMethod(typeof(BuildingPropsCache).GetMethod("RenderPropsPrefix", BindingFlags.Static | BindingFlags.Public));
                // Low priority so RenderDiagProfiler (Normal) wraps outside and measures cached execution time.
                prefix.priority = Priority.Low;
                harmony.Patch(renderProps, prefix, null, null, null);

                // Verified building-level invalidation hooks (docs/STEP21_BUILDINGPROPS_DESIGN.md Section 5.1)
                int hooksOk = 0;
                if (PatchPostfix(harmony, typeof(BuildingAI), "RefreshInstance", statFlags | BindingFlags.DeclaredOnly,
                    new Type[] { typeof(BuildingInfo), typeof(RenderManager.CameraInfo), typeof(ushort), typeof(Building).MakeByRefType(), typeof(int), typeof(RenderManager.Instance).MakeByRefType(), typeof(bool) },
                    "Post_RefreshInstance")) hooksOk++;
                if (PatchPostfix(harmony, typeof(BuildingManager), "ReleaseBuildingImplementation", instFlags | BindingFlags.DeclaredOnly,
                    new Type[] { typeof(ushort), typeof(Building).MakeByRefType() },
                    "Post_InvalidateBuildingArg0")) hooksOk++;
                if (PatchPostfix(harmony, typeof(BuildingManager), "RelocateBuildingImpl", instFlags | BindingFlags.DeclaredOnly,
                    new Type[] { typeof(ushort), typeof(Building).MakeByRefType(), typeof(Vector3), typeof(float), typeof(bool) },
                    "Post_InvalidateBuildingArg0")) hooksOk++;
                if (PatchPostfix(harmony, typeof(BuildingManager), "UpdateBuildingInfo", instFlags | BindingFlags.DeclaredOnly,
                    new Type[] { typeof(ushort), typeof(Building).MakeByRefType(), typeof(BuildingInfo) },
                    "Post_InvalidateBuildingArg0")) hooksOk++;
                if (PatchPostfix(harmony, typeof(BuildingManager), "UpdateBuildingRenderer", instFlags | BindingFlags.DeclaredOnly,
                    new Type[] { typeof(ushort), typeof(Building).MakeByRefType(), typeof(bool), typeof(bool) },
                    "Post_InvalidateBuildingArg0")) hooksOk++;
                if (PatchPostfix(harmony, typeof(Building), "TerrainUpdated", instFlags | BindingFlags.DeclaredOnly,
                    new Type[] { typeof(ushort), typeof(float), typeof(float), typeof(float), typeof(float) },
                    "Post_InvalidateBuildingArg0")) hooksOk++;

                // Verified district/park/policy/varsity invalidation hooks (O(1) epoch bump)
                if (PatchPostfix(harmony, typeof(DistrictManager), "AreaModified", instFlags | BindingFlags.DeclaredOnly,
                    new Type[] { typeof(int), typeof(int), typeof(int), typeof(int), typeof(bool) },
                    "Post_BumpDistrictEpoch")) hooksOk++;
                if (PatchPostfix(harmony, typeof(DistrictManager), "ParksAreaModified", instFlags | BindingFlags.DeclaredOnly,
                    new Type[] { typeof(int), typeof(int), typeof(int), typeof(int), typeof(bool) },
                    "Post_BumpDistrictEpoch")) hooksOk++;
                if (PatchPostfix(harmony, typeof(DistrictManager), "RefreshHiddenCampusPolicies", instFlags | BindingFlags.DeclaredOnly,
                    Type.EmptyTypes,
                    "Post_BumpDistrictEpoch")) hooksOk++;
                if (PatchPostfix(harmony, typeof(DistrictManager), "ReleaseDistrictImplementation", instFlags | BindingFlags.DeclaredOnly,
                    new Type[] { typeof(byte), typeof(District).MakeByRefType() },
                    "Post_BumpDistrictEpoch")) hooksOk++;
                if (PatchPostfix(harmony, typeof(DistrictManager), "ReleaseParkImplementation", instFlags | BindingFlags.DeclaredOnly,
                    new Type[] { typeof(byte), typeof(DistrictPark).MakeByRefType() },
                    "Post_BumpDistrictEpoch")) hooksOk++;
                if (PatchPostfix(harmony, typeof(DistrictPark), "ResetVarsity", instFlags | BindingFlags.DeclaredOnly,
                    new Type[] { typeof(byte) },
                    "Post_BumpDistrictEpoch")) hooksOk++;

                SafetyGuard.Log("BuildingPropsCache installed (hooks=" + hooksOk + "/12, billboardDel=" +
                    (_getEventBillboardRect != null) + ", propColorDel=" + (_getPropColor != null) + ").");
            });

            if (_isPatched) UpdateConfig(cfg);
            else _runtimeEnabled = false;
        }

        private static GetEventBillboardRectDel TryBindBillboardDelegate(MethodInfo mi)
        {
            if (mi == null) return null;
            try
            {
                return (GetEventBillboardRectDel)Delegate.CreateDelegate(typeof(GetEventBillboardRectDel), null, mi);
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("BuildingPropsCache.BindBillboardDel", ex);
                return null;
            }
        }

        private static GetPropColorDel TryBindPropColorDelegate(MethodInfo mi)
        {
            if (mi == null) return null;
            try
            {
                return (GetPropColorDel)Delegate.CreateDelegate(typeof(GetPropColorDel), null, mi);
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("BuildingPropsCache.BindPropColorDel", ex);
                return null;
            }
        }

        private static bool PatchPostfix(Harmony harmony, Type owner, string methodName, BindingFlags flags, Type[] paramTypes, string postfixName)
        {
            try
            {
                MethodInfo target = owner.GetMethod(methodName, flags, null, paramTypes, null);
                if (target == null)
                {
                    SafetyGuard.Log("BuildingPropsCache: Invalidation hook not found: " + owner.Name + "." + methodName);
                    return false;
                }
                MethodInfo post = typeof(BuildingPropsCache).GetMethod(postfixName, BindingFlags.Static | BindingFlags.NonPublic);
                harmony.Patch(target, null, new HarmonyMethod(post), null, null);
                return true;
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("BuildingPropsCache.Hook(" + owner.Name + "." + methodName + ")", ex);
                return false;
            }
        }

        // =====================================================================
        // Invalidation Hooks (zero heap allocations)
        // =====================================================================
        private static void Post_RefreshInstance(ushort __2)
        {
            InvalidateBuilding(__2);
        }

        private static void Post_InvalidateBuildingArg0(ushort __0)
        {
            InvalidateBuilding(__0);
        }

        private static void Post_BumpDistrictEpoch()
        {
            BumpDistrictEpoch();
        }

        public static void InvalidateBuilding(int buildingId)
        {
            if ((uint)buildingId >= (uint)_buildingToSlot.Length) return;
            int slotIdx = _buildingToSlot[buildingId];
            if (slotIdx < 0) return;
            _buildingToSlot[buildingId] = -1;
            if ((uint)slotIdx >= (uint)MaxCachedBuildings) return;
            _slots[slotIdx].BuildingId = -1;
            _slots[slotIdx].Info = null;
            _slots[slotIdx].PropsArray = null;
            int start = _slots[slotIdx].PoolStart;
            int total = _slots[slotIdx].TotalCount;
            if (start >= 0 && total > 0 && start + total <= MaxPooledEntries)
            {
                for (int i = 0; i < total; i++)
                {
                    _pool[start + i].FinalProp = null;
                    _pool[start + i].FinalTree = null;
                }
            }
            _slots[slotIdx].FixedCount = 0;
            _slots[slotIdx].TotalCount = 0;
        }

        public static void BumpDistrictEpoch()
        {
            Interlocked.Increment(ref _districtEpoch);
        }

        // =====================================================================
        // Hot Render Path (zero newobj / newarr / box)
        // =====================================================================
        public static bool RenderPropsPrefix(
            BuildingAI __instance,
            RenderManager.CameraInfo cameraInfo,
            ushort buildingID,
            ref Building data,
            int layerMask,
            ref RenderManager.Instance instance,
            bool renderFixed,
            bool renderNonfixed,
            bool isActive)
        {
            if (!_runtimeEnabled || _tripped) return true;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId) return true;
            if (__instance == null || cameraInfo == null) return true;

            try
            {
                BuildingInfo info = __instance.m_info;
                if (info == null) return true;
                BuildingInfo.Prop[] props = info.m_props;
                if (props == null || props.Length == 0) return true;

                // Exact vanilla coarse distance gate (MUST stay live every frame).
                if ((layerMask & info.m_treeLayers) == 0 &&
                    !cameraInfo.CheckRenderDistance(instance.m_position, info.m_maxPropDistance + 72f))
                {
                    return false;
                }

                // Floating buildings use 10-arg Matrix4x4 overload with live water normal sampling.
                if (info.m_isFloating) return true;
                if (props.Length > MaxPropsPerBuilding) return true;
                if ((uint)buildingID >= (uint)_buildingToSlot.Length) return true;
                if (HasGetPropRenderIdOverride(__instance)) return true;

                ushort directParentId = data.m_parentBuilding;
                ushort rootParentId = 0;
                Vector3 rootParentPos = data.m_position;
                if (directParentId != 0)
                {
                    if (!TryResolveRootParent(buildingID, out rootParentId, out rootParentPos))
                        return true;
                }

                int slotIdx = TryMatchSlot(
                    buildingID, info, props,
                    data.m_position, data.m_angle, data.Length,
                    directParentId, rootParentId, rootParentPos,
                    instance.m_position, ref instance.m_dataMatrix1,
                    info.m_requireHeightMap, info.m_colorizeEverything, info.m_randomEffectTiming);

                if (slotIdx >= 0)
                {
                    _cacheHits++;
                }
                else
                {
                    _cacheMisses++;
                    slotIdx = BuildSlot(buildingID, ref data, ref instance, info, props, directParentId, rootParentId, rootParentPos);
                    if (slotIdx < 0) return true;
                }

                return !RenderSlot(ref _slots[slotIdx], __instance, cameraInfo, buildingID, ref data, layerMask, ref instance, renderFixed, renderNonfixed, isActive);
            }
            catch (Exception ex)
            {
                RecordHotError(ex);
                return true;
            }
        }

        private static bool TryResolveRootParent(ushort buildingID, out ushort rootParentId, out Vector3 rootParentPos)
        {
            rootParentId = 0;
            rootParentPos = Vector3.zero;
            if (!BuildingManager.exists) return false;
            Building[] buffer = BuildingManager.instance.m_buildings.m_buffer;
            if (buffer == null) return false;
            ushort parent = Building.FindParentBuilding(buildingID);
            if (parent == 0) return true;
            if ((uint)parent >= (uint)buffer.Length) return false;
            rootParentId = parent;
            rootParentPos = buffer[parent].m_position;
            return true;
        }

        private static int TryMatchSlot(
            int buildingId,
            object info,
            object propsArray,
            Vector3 dataPos,
            float dataAngle,
            int dataLength,
            ushort directParentId,
            ushort rootParentId,
            Vector3 rootParentPos,
            Vector3 instancePos,
            ref Matrix4x4 mat,
            bool requireHeightMap,
            bool colorizeEverything,
            bool randomEffectTiming)
        {
            if ((uint)buildingId >= (uint)_buildingToSlot.Length) return -1;
            int slotIdx = _buildingToSlot[buildingId];
            if ((uint)slotIdx >= (uint)MaxCachedBuildings) return -1;

            if (_slots[slotIdx].BuildingId != buildingId) return -1;
            if (_slots[slotIdx].DistrictEpoch != _districtEpoch)
            {
                _fingerprintMismatches++;
                return -1;
            }

            if (!ReferenceEquals(_slots[slotIdx].Info, info) ||
                !ReferenceEquals(_slots[slotIdx].PropsArray, propsArray) ||
                _slots[slotIdx].DataPos.x != dataPos.x ||
                _slots[slotIdx].DataPos.y != dataPos.y ||
                _slots[slotIdx].DataPos.z != dataPos.z ||
                _slots[slotIdx].DataAngle != dataAngle ||
                _slots[slotIdx].DataLength != dataLength ||
                _slots[slotIdx].DirectParentId != directParentId ||
                _slots[slotIdx].RootParentId != rootParentId ||
                (rootParentId != 0 && (
                    _slots[slotIdx].RootParentPos.x != rootParentPos.x ||
                    _slots[slotIdx].RootParentPos.y != rootParentPos.y ||
                    _slots[slotIdx].RootParentPos.z != rootParentPos.z)) ||
                _slots[slotIdx].InstancePos.x != instancePos.x ||
                _slots[slotIdx].InstancePos.y != instancePos.y ||
                _slots[slotIdx].InstancePos.z != instancePos.z ||
                _slots[slotIdx].MatM00 != mat.m00 ||
                _slots[slotIdx].MatM01 != mat.m01 ||
                _slots[slotIdx].MatM02 != mat.m02 ||
                _slots[slotIdx].MatM03 != mat.m03 ||
                _slots[slotIdx].MatM10 != mat.m10 ||
                _slots[slotIdx].MatM11 != mat.m11 ||
                _slots[slotIdx].MatM12 != mat.m12 ||
                _slots[slotIdx].MatM13 != mat.m13 ||
                _slots[slotIdx].MatM20 != mat.m20 ||
                _slots[slotIdx].MatM21 != mat.m21 ||
                _slots[slotIdx].MatM22 != mat.m22 ||
                _slots[slotIdx].MatM23 != mat.m23 ||
                _slots[slotIdx].RequireHeightMap != requireHeightMap ||
                _slots[slotIdx].ColorizeEverything != colorizeEverything ||
                _slots[slotIdx].RandomEffectTiming != randomEffectTiming)
            {
                _fingerprintMismatches++;
                return -1;
            }

            return slotIdx;
        }

        private static int BuildSlot(
            ushort buildingID,
            ref Building data,
            ref RenderManager.Instance instance,
            BuildingInfo info,
            BuildingInfo.Prop[] props,
            ushort directParentId,
            ushort rootParentId,
            Vector3 rootParentPos)
        {
            if (!DistrictManager.exists) return -1;
            DistrictManager dm = DistrictManager.instance;
            if (dm == null || dm.m_districts.m_buffer == null) return -1;

            int length = data.Length;
            byte district = dm.GetDistrict(data.m_position);
            if ((uint)district >= (uint)dm.m_districts.m_buffer.Length) return -1;
            byte park = dm.GetPark(rootParentId != 0 ? rootParentPos : data.m_position);

            int fixedCount = 0;
            int nonFixedCount = 0;
            int fixedMask = 0;
            int nonFixedMask = 0;
            bool fixedHasEffects = false;
            bool nonFixedHasEffects = false;
            bool needsBillboardDel = false;
            bool needsDynamicColorDel = false;

            int propCount = props.Length;
            bool reqHeight = info.m_requireHeightMap;
            RenderInstanceData extraData = instance.m_extraData;

            for (int i = 0; i < propCount; i++)
            {
                BuildingInfo.Prop prop = props[i];
                if (prop == null) continue;
                Randomizer r;
                // Bit-identical to Randomizer(int) without emitting a newobj opcode (strict zero-newobj IL check).
                r.seed = unchecked(0x5851F42D4C957F2DUL * (ulong)(long)((buildingID << 6) | prop.m_index) + 0x14057B7EF767814FUL);
                if (r.Int32(100u) >= prop.m_probability || length < prop.m_requiredLength) continue;

                PropInfo rawProp = prop.m_finalProp;
                if (rawProp != null)
                {
                    PropInfo finalProp = rawProp.GetVariation(ref r, ref dm.m_districts.m_buffer[district], park);
                    if (finalProp == null) continue;
                    float scale = finalProp.m_minScale + (float)r.Int32(10000u) * (finalProp.m_maxScale - finalProp.m_minScale) * 0.0001f;
                    Color color = finalProp.GetColor(ref r);
                    Vector3 pos = instance.m_dataMatrix1.MultiplyPoint(prop.m_position);
                    if (!prop.m_fixedHeight || reqHeight)
                    {
                        pos.y = (float)extraData.GetUShort(i) * ExtraYScale;
                    }
                    int layerBit = 1 << (finalProp.m_prefabDataLayer & 31);
                    if (finalProp.m_eventBillboard) needsBillboardDel = true;
                    if (finalProp.m_dynamicColor) needsDynamicColorDel = true;

                    CachedPropEntry entry;
                    entry.FinalProp = finalProp;
                    entry.FinalTree = null;
                    entry.WorldPos = pos;
                    entry.Scale = scale;
                    entry.AngleOrBrightness = data.m_angle + prop.m_radAngle;
                    entry.StaticColor = color;
                    entry.PropArrayIndex = (short)i;

                    if (prop.m_fixedHeight)
                    {
                        entry.Flags = FlagIsFixed;
                        _scratchFixed[fixedCount++] = entry;
                        fixedMask |= layerBit;
                        if (finalProp.m_hasEffects) fixedHasEffects = true;
                    }
                    else
                    {
                        entry.Flags = 0;
                        _scratchNonFixed[nonFixedCount++] = entry;
                        nonFixedMask |= layerBit;
                        if (finalProp.m_hasEffects) nonFixedHasEffects = true;
                    }
                }
                else
                {
                    TreeInfo rawTree = prop.m_finalTree;
                    if (rawTree == null) continue;
                    TreeInfo finalTree = rawTree.GetVariation(ref r);
                    if (finalTree == null) continue;
                    float scale = finalTree.m_minScale + (float)r.Int32(10000u) * (finalTree.m_maxScale - finalTree.m_minScale) * 0.0001f;
                    float brightness = finalTree.m_minBrightness + (float)r.Int32(10000u) * (finalTree.m_maxBrightness - finalTree.m_minBrightness) * 0.0001f;
                    Vector3 pos = instance.m_dataMatrix1.MultiplyPoint(prop.m_position);
                    if (!prop.m_fixedHeight || reqHeight)
                    {
                        pos.y = (float)extraData.GetUShort(i) * ExtraYScale;
                    }
                    int layerBit = 1 << (finalTree.m_prefabDataLayer & 31);

                    CachedPropEntry entry;
                    entry.FinalProp = null;
                    entry.FinalTree = finalTree;
                    entry.WorldPos = pos;
                    entry.Scale = scale;
                    entry.AngleOrBrightness = brightness;
                    entry.StaticColor = Color.white;
                    entry.PropArrayIndex = (short)i;

                    if (prop.m_fixedHeight)
                    {
                        entry.Flags = (byte)(FlagIsTree | FlagIsFixed);
                        _scratchFixed[fixedCount++] = entry;
                        fixedMask |= layerBit;
                    }
                    else
                    {
                        entry.Flags = FlagIsTree;
                        _scratchNonFixed[nonFixedCount++] = entry;
                        nonFixedMask |= layerBit;
                    }
                }
            }

            // If required virtual delegates aren't bound, bypass cleanly to vanilla.
            if ((needsBillboardDel && _getEventBillboardRect == null) ||
                (needsDynamicColorDel && _getPropColor == null))
            {
                return -1;
            }

            int totalCount = fixedCount + nonFixedCount;

            // Release any prior slot for this buildingID first.
            InvalidateBuilding(buildingID);

            // O(1) bounded pool eviction when either array fills up.
            if (_slotCursor >= MaxCachedBuildings || _poolCursor + totalCount > MaxPooledEntries)
            {
                ClearActiveSlotsOnly();
                if (totalCount > MaxPooledEntries) return -1;
            }

            int slotIdx = _slotCursor++;
            int poolStart = _poolCursor;
            for (int i = 0; i < fixedCount; i++)
            {
                _pool[poolStart + i] = _scratchFixed[i];
                _scratchFixed[i].FinalProp = null;
                _scratchFixed[i].FinalTree = null;
            }
            for (int i = 0; i < nonFixedCount; i++)
            {
                _pool[poolStart + fixedCount + i] = _scratchNonFixed[i];
                _scratchNonFixed[i].FinalProp = null;
                _scratchNonFixed[i].FinalTree = null;
            }
            _poolCursor += totalCount;

            _slots[slotIdx].BuildingId = buildingID;
            _slots[slotIdx].DistrictEpoch = _districtEpoch;
            _slots[slotIdx].Info = info;
            _slots[slotIdx].PropsArray = props;
            _slots[slotIdx].DataPos = data.m_position;
            _slots[slotIdx].DataAngle = data.m_angle;
            _slots[slotIdx].DataLength = length;
            _slots[slotIdx].DirectParentId = directParentId;
            _slots[slotIdx].RootParentId = rootParentId;
            _slots[slotIdx].RootParentPos = rootParentPos;
            _slots[slotIdx].InstancePos = instance.m_position;
            _slots[slotIdx].MatM00 = instance.m_dataMatrix1.m00;
            _slots[slotIdx].MatM01 = instance.m_dataMatrix1.m01;
            _slots[slotIdx].MatM02 = instance.m_dataMatrix1.m02;
            _slots[slotIdx].MatM03 = instance.m_dataMatrix1.m03;
            _slots[slotIdx].MatM10 = instance.m_dataMatrix1.m10;
            _slots[slotIdx].MatM11 = instance.m_dataMatrix1.m11;
            _slots[slotIdx].MatM12 = instance.m_dataMatrix1.m12;
            _slots[slotIdx].MatM13 = instance.m_dataMatrix1.m13;
            _slots[slotIdx].MatM20 = instance.m_dataMatrix1.m20;
            _slots[slotIdx].MatM21 = instance.m_dataMatrix1.m21;
            _slots[slotIdx].MatM22 = instance.m_dataMatrix1.m22;
            _slots[slotIdx].MatM23 = instance.m_dataMatrix1.m23;
            _slots[slotIdx].RequireHeightMap = reqHeight;
            _slots[slotIdx].ColorizeEverything = info.m_colorizeEverything;
            _slots[slotIdx].RandomEffectTiming = info.m_randomEffectTiming;
            _slots[slotIdx].PoolStart = poolStart;
            _slots[slotIdx].FixedCount = fixedCount;
            _slots[slotIdx].TotalCount = totalCount;
            _slots[slotIdx].FixedLayerMask = fixedMask;
            _slots[slotIdx].NonFixedLayerMask = nonFixedMask;
            _slots[slotIdx].FixedHasEffects = fixedHasEffects;
            _slots[slotIdx].NonFixedHasEffects = nonFixedHasEffects;
            _slots[slotIdx].NeedsBillboardDel = needsBillboardDel;
            _slots[slotIdx].NeedsDynamicColorDel = needsDynamicColorDel;

            _buildingToSlot[buildingID] = slotIdx;
            return slotIdx;
        }

        private static bool RenderSlot(
            ref CachedBuildingSlot slot,
            BuildingAI ai,
            RenderManager.CameraInfo cameraInfo,
            ushort buildingID,
            ref Building data,
            int layerMask,
            ref RenderManager.Instance instance,
            bool renderFixed,
            bool renderNonfixed,
            bool isActive)
        {
            if ((slot.NeedsBillboardDel && _getEventBillboardRect == null) ||
                (slot.NeedsDynamicColorDel && _getPropColor == null))
            {
                return false;
            }

            int total = slot.TotalCount;
            if (total == 0) return true;

            Texture waterHeightMap = null;
            Vector4 waterHeightMapping = Vector4.zero;
            Vector4 waterSurfaceMapping = Vector4.zero;

            bool colorizeEverything = slot.ColorizeEverything;
            bool randomEffectTiming = slot.RandomEffectTiming;
            Vector4 baseObjectIndex = instance.m_dataVector3;
            int poolStart = slot.PoolStart;
            int fixedCount = slot.FixedCount;

            if (renderFixed && fixedCount > 0 && ((layerMask & slot.FixedLayerMask) != 0 || slot.FixedHasEffects))
            {
                RenderSlice(
                    poolStart, fixedCount, false,
                    ai, cameraInfo, buildingID, ref data, layerMask, ref instance, isActive,
                    colorizeEverything, randomEffectTiming, baseObjectIndex,
                    ref waterHeightMap, ref waterHeightMapping, ref waterSurfaceMapping);
            }

            int nonFixedCount = total - fixedCount;
            if (renderNonfixed && nonFixedCount > 0 && ((layerMask & slot.NonFixedLayerMask) != 0 || slot.NonFixedHasEffects))
            {
                RenderSlice(
                    poolStart + fixedCount, nonFixedCount, true,
                    ai, cameraInfo, buildingID, ref data, layerMask, ref instance, isActive,
                    colorizeEverything, randomEffectTiming, baseObjectIndex,
                    ref waterHeightMap, ref waterHeightMapping, ref waterSurfaceMapping);
            }

            return true;
        }

        private static void RenderSlice(
            int start,
            int count,
            bool isNonFixed,
            BuildingAI ai,
            RenderManager.CameraInfo cameraInfo,
            ushort buildingID,
            ref Building data,
            int layerMask,
            ref RenderManager.Instance instance,
            bool isActive,
            bool colorizeEverything,
            bool randomEffectTiming,
            Vector4 baseObjectIndex,
            ref Texture waterHeightMap,
            ref Vector4 waterHeightMapping,
            ref Vector4 waterSurfaceMapping)
        {
            int end = start + count;
            for (int idx = start; idx < end; idx++)
            {
                if ((_pool[idx].Flags & FlagIsTree) == 0)
                {
                    PropInfo finalProp = _pool[idx].FinalProp;
                    if (finalProp == null) continue;
                    if ((layerMask & (1 << (finalProp.m_prefabDataLayer & 31))) == 0 && !finalProp.m_hasEffects) continue;
                    if (!cameraInfo.CheckRenderDistance(_pool[idx].WorldPos, finalProp.m_maxRenderDistance)) continue;

                    Vector4 objectIndex = baseObjectIndex;
                    // Exact vanilla rule: non-fixed props clear objectIndex.z if !m_colorizeEverything || m_isDecal.
                    // Fixed props never clear z.
                    if (isNonFixed && (!colorizeEverything || finalProp.m_isDecal))
                        objectIndex.z = 0f;

                    int propIndex = _pool[idx].PropArrayIndex;
                    InstanceID id = default(InstanceID);
                    if (randomEffectTiming)
                        id.SetBuildingProp(buildingID, propIndex);
                    else
                        id.Building = buildingID;

                    Vector4 billboardRect = finalProp.m_eventBillboard
                        ? _getEventBillboardRect(ai, id, ref data)
                        : Vector4.zero;
                    Color color = finalProp.m_dynamicColor
                        ? _getPropColor(ai, buildingID, ref data, propIndex)
                        : _pool[idx].StaticColor;

                    if (finalProp.m_requireWaterMap)
                    {
                        if (waterHeightMap == null && TerrainManager.exists)
                        {
                            TerrainManager.instance.GetWaterMapping(data.m_position, out waterHeightMap, out waterHeightMapping, out waterSurfaceMapping);
                        }
                        PropInstance.RenderInstance(
                            cameraInfo, finalProp, id, _pool[idx].WorldPos, _pool[idx].Scale,
                            _pool[idx].AngleOrBrightness, color, objectIndex, isActive,
                            instance.m_dataTexture0, instance.m_dataVector1, instance.m_dataVector2,
                            waterHeightMap, waterHeightMapping, waterSurfaceMapping);
                    }
                    else if (finalProp.m_requireHeightMap)
                    {
                        PropInstance.RenderInstance(
                            cameraInfo, finalProp, id, _pool[idx].WorldPos, _pool[idx].Scale,
                            _pool[idx].AngleOrBrightness, color, objectIndex, isActive,
                            instance.m_dataTexture0, instance.m_dataVector1, instance.m_dataVector2);
                    }
                    else
                    {
                        PropInstance.RenderInstance(
                            cameraInfo, finalProp, id, _pool[idx].WorldPos, _pool[idx].Scale,
                            _pool[idx].AngleOrBrightness, color, objectIndex, isActive,
                            billboardRect);
                    }
                }
                else
                {
                    TreeInfo finalTree = _pool[idx].FinalTree;
                    if (finalTree == null) continue;
                    if ((layerMask & (1 << (finalTree.m_prefabDataLayer & 31))) == 0) continue;

                    Vector4 objectIndex = baseObjectIndex;
                    // Exact vanilla rule: ALL trees (fixed and non-fixed) clear objectIndex.z if !m_colorizeEverything.
                    if (!colorizeEverything)
                        objectIndex.z = 0f;

                    TreeInstance.RenderInstance(
                        cameraInfo, finalTree, _pool[idx].WorldPos, _pool[idx].Scale,
                        _pool[idx].AngleOrBrightness, objectIndex, false);
                }
            }
        }

        private static bool HasGetPropRenderIdOverride(BuildingAI ai)
        {
            Type t = ai.GetType();
            if (ReferenceEquals(t, typeof(BuildingAI)) ||
                ReferenceEquals(t, typeof(CommonBuildingAI)) ||
                ReferenceEquals(t, typeof(DummyBuildingAI)))
            {
                return false;
            }
            int cnt = _aiTypeCount;
            for (int i = 0; i < cnt; i++)
            {
                if (ReferenceEquals(_aiTypes[i], t))
                    return _aiOverridesRenderId[i];
            }
            return ResolveAndCacheAiOverride(t);
        }

        private static bool ResolveAndCacheAiOverride(Type t)
        {
            bool overridden = false;
            try
            {
                MethodInfo mi = t.GetMethod("GetPropRenderID",
                    BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic,
                    null,
                    new Type[] { typeof(ushort), typeof(int), typeof(Building).MakeByRefType() },
                    null);
                if (mi != null && !ReferenceEquals(mi.DeclaringType, typeof(BuildingAI)))
                    overridden = true;
            }
            catch
            {
                overridden = true;
            }
            if (_aiTypeCount < MaxAiTypeCache)
            {
                int idx = _aiTypeCount;
                _aiTypes[idx] = t;
                _aiOverridesRenderId[idx] = overridden;
                _aiTypeCount = idx + 1;
            }
            return overridden;
        }

        private static void RecordHotError(Exception ex)
        {
            if (SafetyGuard.RecordError(SafetyModule, ex))
            {
                _tripped = true;
                _runtimeEnabled = false;
                ResetSessionCache();
            }
        }

        // =====================================================================
        // Offline Unit-Test Helpers (used by tests/V13Step21Checks.ps1)
        // =====================================================================
        internal static void ResetTestState()
        {
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _tripped = false;
            _runtimeEnabled = true;
            _cacheHits = 0;
            _cacheMisses = 0;
            _fingerprintMismatches = 0;
            _evictions = 0;
            ClearMappingsAndPools();
            _districtEpoch = 1;
            SafetyGuard.ResetAll();
        }

        internal static bool SimulateInsertForTest(
            int buildingId,
            object info,
            object propsArray,
            Vector3 dataPos,
            float dataAngle,
            int dataLength,
            ushort directParentId,
            ushort rootParentId,
            Vector3 rootParentPos,
            Vector3 instancePos,
            Matrix4x4 mat,
            int entryCount,
            bool requireHeightMap,
            bool colorizeEverything,
            bool randomEffectTiming)
        {
            if ((uint)buildingId >= (uint)_buildingToSlot.Length || entryCount < 0 || entryCount > MaxPooledEntries)
                return false;

            InvalidateBuilding(buildingId);
            if (_slotCursor >= MaxCachedBuildings || _poolCursor + entryCount > MaxPooledEntries)
            {
                ClearActiveSlotsOnly();
            }

            int slotIdx = _slotCursor++;
            int poolStart = _poolCursor;
            _poolCursor += entryCount;

            _slots[slotIdx].BuildingId = buildingId;
            _slots[slotIdx].DistrictEpoch = _districtEpoch;
            _slots[slotIdx].Info = info as BuildingInfo;
            _slots[slotIdx].PropsArray = propsArray as BuildingInfo.Prop[];
            _slots[slotIdx].DataPos = dataPos;
            _slots[slotIdx].DataAngle = dataAngle;
            _slots[slotIdx].DataLength = dataLength;
            _slots[slotIdx].DirectParentId = directParentId;
            _slots[slotIdx].RootParentId = rootParentId;
            _slots[slotIdx].RootParentPos = rootParentPos;
            _slots[slotIdx].InstancePos = instancePos;
            _slots[slotIdx].MatM00 = mat.m00;
            _slots[slotIdx].MatM01 = mat.m01;
            _slots[slotIdx].MatM02 = mat.m02;
            _slots[slotIdx].MatM03 = mat.m03;
            _slots[slotIdx].MatM10 = mat.m10;
            _slots[slotIdx].MatM11 = mat.m11;
            _slots[slotIdx].MatM12 = mat.m12;
            _slots[slotIdx].MatM13 = mat.m13;
            _slots[slotIdx].MatM20 = mat.m20;
            _slots[slotIdx].MatM21 = mat.m21;
            _slots[slotIdx].MatM22 = mat.m22;
            _slots[slotIdx].MatM23 = mat.m23;
            _slots[slotIdx].RequireHeightMap = requireHeightMap;
            _slots[slotIdx].ColorizeEverything = colorizeEverything;
            _slots[slotIdx].RandomEffectTiming = randomEffectTiming;
            _slots[slotIdx].PoolStart = poolStart;
            _slots[slotIdx].FixedCount = entryCount;
            _slots[slotIdx].TotalCount = entryCount;
            _buildingToSlot[buildingId] = slotIdx;
            return true;
        }

        internal static bool SimulateLookupForTest(
            int buildingId,
            object info,
            object propsArray,
            Vector3 dataPos,
            float dataAngle,
            int dataLength,
            ushort directParentId,
            ushort rootParentId,
            Vector3 rootParentPos,
            Vector3 instancePos,
            Matrix4x4 mat,
            bool requireHeightMap,
            bool colorizeEverything,
            bool randomEffectTiming)
        {
            if (!_runtimeEnabled || _tripped) return false;
            int slotIdx = TryMatchSlot(
                buildingId, info, propsArray,
                dataPos, dataAngle, dataLength,
                directParentId, rootParentId, rootParentPos,
                instancePos, ref mat,
                requireHeightMap, colorizeEverything, randomEffectTiming);
            if (slotIdx >= 0)
            {
                _cacheHits++;
                return true;
            }
            _cacheMisses++;
            return false;
        }

        internal static bool SimulateErrorForTest(Exception ex)
        {
            RecordHotError(ex);
            return _tripped;
        }
    }
}
