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
    /// Isolated, opt-in cache for NetLane.RenderInstance static per-lane prop & tree computation.
    /// Verified against Assembly-CSharp.dll IL (docs/STEP32_NET_VRAM_AUDIT_DESIGN.md).
    /// Strictly C# 3.0 / .NET 3.5, bounded pre-allocated pools, zero heap allocations on hot paths.
    /// </summary>
    public static class NetLaneCache
    {
        public const int MaxCachedLanes = 8192;
        public const int MaxPooledEntries = 65536;
        public const int MaxEntriesPerLane = 128;
        private const int DefaultLaneCapacity = 262144;
        private const int MaxLaneTableCapacity = 524288;

        private const byte FlagIsTree = 1;
        private const byte FlagUseObjIdx2 = 2;
        private const byte FlagDisableRuined = 4;
        private const int ColorModeShift = 3;
        private const float DegToRad = 0.0174532924f;
        private const int SegmentFlagBit22 = 4194304;

        private struct CachedLaneEntry
        {
            public PropInfo FinalProp;
            public TreeInfo FinalTree;
            public Vector3 Position;
            public float Scale;
            public float AngleOrBrightness;
            public float MaxRenderDistance;
            public Color StaticColor;
            public int LayerBit;
            public byte Flags;
        }

        private struct CachedLaneSlot
        {
            public uint LaneId;
            public ushort SegmentId;
            public int Epoch;

            // O(1) CSM / TM:PE / NetworkAnarchy / MoveIt safe fingerprint
            public NetInfo.Lane LaneInfo;
            public NetLaneProps LaneProps;
            public NetLaneProps.Prop[] PropsArray;
            public NetInfo.Direction FinalDirection;
            public int WatchedLaneMask;
            public int MaskedLaneFlags;
            public float LaneLength;
            public Vector3 BezA;
            public Vector3 BezB;
            public Vector3 BezC;
            public Vector3 BezD;
            public long WatchedStartMask;
            public long MaskedStartFlags;
            public long WatchedEndMask;
            public long MaskedEndFlags;
            public float StartAngle;
            public float EndAngle;
            public bool Invert;
            public ushort SegTreeInfoIndex;
            public bool SegBit22Set;

            public int PoolStart;
            public int PoolCapacity;
            public int EntryCount;
            public int CombinedLayerMask;
            public bool BypassToVanilla;
        }

        // Pre-allocated bounded pools (zero steady-state heap allocations)
        private static int[] _laneToSlot = new int[DefaultLaneCapacity];
        private static readonly CachedLaneSlot[] _slots = new CachedLaneSlot[MaxCachedLanes];
        private static readonly CachedLaneEntry[] _pool = new CachedLaneEntry[MaxPooledEntries];
        private static readonly CachedLaneEntry[] _scratch = new CachedLaneEntry[MaxEntriesPerLane];

        private static int _slotCursor = 0;
        private static int _poolCursor = 0;
        private static int _epoch = 1;
        private static int _mainThreadId = -1;
        private static bool _runtimeEnabled = false;
        private static bool _isPatched = false;
        private static bool _tripped = false;
        private static int _errors = 0;

        // Telemetry counters
        public static long CacheHits { get; private set; }
        public static long CacheMisses { get; private set; }
        public static long EmptySkips { get; private set; }
        public static long Bypasses { get; private set; }
        public static long FingerprintMismatches { get; private set; }
        public static long Evictions { get; private set; }
        public static long Invalidations { get; private set; }

        public static int CachedLaneCount { get { return _slotCursor; } }
        public static int CachedEntryCount { get { return _poolCursor; } }
        public static bool IsRuntimeEnabled { get { return _runtimeEnabled; } }
        public static bool IsPatched { get { return _isPatched; } }
        public static bool IsTripped { get { return _tripped; } }

        static NetLaneCache()
        {
            ClearAll();
        }

        private static void ClearAll()
        {
            for (int i = 0; i < _laneToSlot.Length; i++)
                _laneToSlot[i] = -1;
            Array.Clear(_slots, 0, MaxCachedLanes);
            Array.Clear(_pool, 0, MaxPooledEntries);
            Array.Clear(_scratch, 0, MaxEntriesPerLane);
            _slotCursor = 0;
            _poolCursor = 0;
        }

        private static void ClearActiveSlotsOnly()
        {
            int sc = _slotCursor;
            int pc = _poolCursor;
            int mapLen = _laneToSlot.Length;
            for (int i = 0; i < sc; i++)
            {
                uint lid = _slots[i].LaneId;
                if (lid < (uint)mapLen)
                    _laneToSlot[lid] = -1;
                _slots[i].LaneInfo = null;
                _slots[i].LaneProps = null;
                _slots[i].PropsArray = null;
                _slots[i].PoolStart = 0;
                _slots[i].PoolCapacity = 0;
                _slots[i].EntryCount = 0;
            }
            for (int i = 0; i < pc; i++)
            {
                _pool[i].FinalProp = null;
                _pool[i].FinalTree = null;
            }
            _slotCursor = 0;
            _poolCursor = 0;
            Evictions++;
        }

        public static void UpdateConfig(TurboConfig cfg)
        {
            bool enable = _isPatched && cfg != null && cfg.Enabled && cfg.EnableNetLaneCache &&
                !cfg.SafeMode && !CS1TurboRuntime.SafeModeActive && !_tripped;
            if (!enable && _runtimeEnabled)
                ResetSessionCache();
            _runtimeEnabled = enable;
        }

        public static void EnsureTableCapacity()
        {
            try
            {
                if (!NetManager.exists) return;
                Array32<NetLane> arr = NetManager.instance.m_lanes;
                if (arr == null || arr.m_buffer == null) return;
                int needed = arr.m_buffer.Length;
                if (arr.m_size > (uint)needed && arr.m_size <= (uint)MaxLaneTableCapacity)
                    needed = (int)arr.m_size;
                if (needed <= _laneToSlot.Length || needed > MaxLaneTableCapacity) return;

                ResetSessionCache();
                int[] grown = new int[needed];
                for (int i = 0; i < needed; i++) grown[i] = -1;
                _laneToSlot = grown;
                SafetyGuard.Log("NetLaneCache resized lane lookup table to " + needed + ".");
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("NetLaneCache.EnsureTableCapacity", ex);
            }
        }

        public static void ResetSessionCache()
        {
            ClearAll();
            Interlocked.Increment(ref _epoch);
        }

        internal static void ResetPatchState()
        {
            _isPatched = false;
            _runtimeEnabled = false;
            _tripped = false;
            _errors = 0;
            CacheHits = 0;
            CacheMisses = 0;
            EmptySkips = 0;
            Bypasses = 0;
            FingerprintMismatches = 0;
            Evictions = 0;
            Invalidations = 0;
            ClearAll();
        }

        internal static bool IsDirectionReversed(NetInfo.Direction finalDirection)
        {
            int d = (int)finalDirection;
            return (d & 3) == 2 || (d & 15) == 11;
        }

        internal static int ComputeRepeatCount(float laneLength, float repeatDistance)
        {
            int c = 2;
            if (repeatDistance > 1f)
            {
                int n = Mathf.RoundToInt(laneLength / repeatDistance);
                if (n < 1) n = 1;
                c *= n;
            }
            return c;
        }

        internal static float ComputeSegmentOffset(float segmentOffset, float posZ, float laneLength, bool flipSide)
        {
            float o = segmentOffset * 0.5f;
            if (laneLength != 0f)
                o = Mathf.Clamp(o + posZ / laneLength, -0.5f, 0.5f);
            return flipSide ? -o : o;
        }

        internal static float WrapPi(float angle)
        {
            if (angle > 3.14159274f) angle -= 6.28318548f;
            else if (angle < -3.14159274f) angle += 6.28318548f;
            return angle;
        }

        internal static Color SelectColor(byte colorMode, Color staticColor, Color startColor, Color endColor)
        {
            if (colorMode == 2) return endColor;
            if (colorMode == 1) return startColor;
            return staticColor;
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
                !cfg.EnableNetLaneCache || cfg.SafeMode || CS1TurboRuntime.SafeModeActive || _tripped)
                return;

            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _tripped = false;
            ClearAll();
            _isPatched = SafetyGuard.RunSafe("NetLaneCache.Install", delegate
            {
                const BindingFlags instFlags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
                const BindingFlags statFlags = BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic;

                MethodInfo renderMi = typeof(NetLane).GetMethod("RenderInstance", instFlags, null, new Type[]
                {
                    typeof(RenderManager.CameraInfo),
                    typeof(ushort),
                    typeof(uint),
                    typeof(NetInfo.Lane),
                    typeof(NetNode.FlagsLong),
                    typeof(NetNode.FlagsLong),
                    typeof(Color),
                    typeof(Color),
                    typeof(float),
                    typeof(float),
                    typeof(bool),
                    typeof(int),
                    typeof(Vector4),
                    typeof(Vector4),
                    typeof(RenderManager.Instance).MakeByRefType(),
                    typeof(int).MakeByRefType()
                }, null);
                if (renderMi == null) throw new InvalidOperationException("NetLane.RenderInstance signature mismatch");

                HarmonyMethod preRender = new HarmonyMethod(typeof(NetLaneCache).GetMethod("Pre_RenderInstance", statFlags));
                preRender.priority = Priority.Low;
                harmony.Patch(renderMi, preRender, null, null, null);

                MethodInfo updSegMi = typeof(NetManager).GetMethod("UpdateSegmentRenderer", instFlags, null,
                    new Type[] { typeof(ushort), typeof(bool) }, null);
                if (updSegMi != null)
                    harmony.Patch(updSegMi, null, new HarmonyMethod(typeof(NetLaneCache).GetMethod("Post_UpdateSegmentRenderer", statFlags)), null, null);

                MethodInfo relSegMi = typeof(NetManager).GetMethod("ReleaseSegmentImplementation", instFlags, null,
                    new Type[] { typeof(ushort), typeof(NetSegment).MakeByRefType(), typeof(bool) }, null);
                if (relSegMi != null)
                    harmony.Patch(relSegMi, new HarmonyMethod(typeof(NetLaneCache).GetMethod("Pre_ReleaseSegment", statFlags)), null, null, null);

                MethodInfo relLaneMi = typeof(NetManager).GetMethod("ReleaseLaneImplementation", instFlags, null,
                    new Type[] { typeof(uint), typeof(NetLane).MakeByRefType() }, null);
                if (relLaneMi != null)
                    harmony.Patch(relLaneMi, new HarmonyMethod(typeof(NetLaneCache).GetMethod("Pre_ReleaseLane", statFlags)), null, null, null);

                MethodInfo updNodeMi = typeof(NetManager).GetMethod("UpdateNodeRenderer", instFlags, null,
                    new Type[] { typeof(ushort), typeof(bool) }, null);
                if (updNodeMi != null)
                    harmony.Patch(updNodeMi, null, new HarmonyMethod(typeof(NetLaneCache).GetMethod("Post_UpdateNodeRenderer", statFlags)), null, null);

                MethodInfo terrainMi = typeof(NetManager).GetMethod("TerrainUpdated", instFlags, null,
                    new Type[] { typeof(TerrainArea), typeof(TerrainArea), typeof(TerrainArea) }, null);
                if (terrainMi != null)
                    harmony.Patch(terrainMi, null, new HarmonyMethod(typeof(NetLaneCache).GetMethod("Post_TerrainUpdated", statFlags)), null, null);

                SafetyGuard.Log("NetLaneCache: installed NetLane.RenderInstance cache + 5 invalidation hooks.");
            });
            if (!_isPatched) _tripped = true;
            UpdateConfig(cfg);
        }

        private static void InvalidateLane(uint laneID)
        {
            if (laneID >= (uint)_laneToSlot.Length) return;
            int slotIdx = _laneToSlot[laneID];
            if (slotIdx < 0 || slotIdx >= MaxCachedLanes) return;
            _slots[slotIdx].Epoch = -1;
            _laneToSlot[laneID] = -1;
            Invalidations++;
        }

        private static void InvalidateSegmentLanes(ushort segmentID)
        {
            if (!NetManager.exists) return;
            NetSegment[] segs = NetManager.instance.m_segments.m_buffer;
            NetLane[] lanes = NetManager.instance.m_lanes.m_buffer;
            if (segs == null || lanes == null || segmentID >= (uint)segs.Length) return;
            uint lane = segs[segmentID].m_lanes;
            int guard = 0;
            while (lane != 0u && guard < 64 && lane < (uint)lanes.Length)
            {
                InvalidateLane(lane);
                lane = lanes[lane].m_nextLane;
                guard++;
            }
        }

        private static void Post_UpdateSegmentRenderer(ushort segment) { if (_runtimeEnabled) InvalidateSegmentLanes(segment); }
        private static void Pre_ReleaseSegment(ushort segment) { if (_runtimeEnabled) InvalidateSegmentLanes(segment); }
        private static void Pre_ReleaseLane(uint lane) { if (_runtimeEnabled) InvalidateLane(lane); }
        private static void Post_TerrainUpdated() { if (_runtimeEnabled) Interlocked.Increment(ref _epoch); }

        private static void Post_UpdateNodeRenderer(ushort node)
        {
            if (!_runtimeEnabled || !NetManager.exists) return;
            NetNode[] nodes = NetManager.instance.m_nodes.m_buffer;
            if (nodes == null || node >= (uint)nodes.Length) return;
            for (int i = 0; i < 8; i++)
            {
                ushort seg = nodes[node].GetSegment(i);
                if (seg != 0) InvalidateSegmentLanes(seg);
            }
        }

        internal static bool MaskedFlagsEqual(
            int watchedLaneMask, int maskedLaneFlags, int laneFlags,
            long watchedStartMask, long maskedStartFlags, long startFlags,
            long watchedEndMask, long maskedEndFlags, long endFlags)
        {
            return (laneFlags & watchedLaneMask) == maskedLaneFlags &&
                (startFlags & watchedStartMask) == maskedStartFlags &&
                (endFlags & watchedEndMask) == maskedEndFlags;
        }

        private static bool MatchesFingerprint(
            ref CachedLaneSlot s,
            ref NetLane lane,
            uint laneID,
            ushort segmentID,
            NetInfo.Lane laneInfo,
            NetLaneProps lp,
            NetLaneProps.Prop[] propsArr,
            NetNode.FlagsLong startFlags,
            NetNode.FlagsLong endFlags,
            float startAngle,
            float endAngle,
            bool invert,
            ushort segTreeIdx,
            bool segBit22)
        {
            return s.Epoch == _epoch &&
                s.LaneId == laneID &&
                s.SegmentId == segmentID &&
                ReferenceEquals(s.LaneInfo, laneInfo) &&
                ReferenceEquals(s.LaneProps, lp) &&
                ReferenceEquals(s.PropsArray, propsArr) &&
                s.FinalDirection == laneInfo.m_finalDirection &&
                MaskedFlagsEqual(
                    s.WatchedLaneMask, s.MaskedLaneFlags, (int)lane.m_flags,
                    s.WatchedStartMask, s.MaskedStartFlags, (long)startFlags,
                    s.WatchedEndMask, s.MaskedEndFlags, (long)endFlags) &&
                s.LaneLength == lane.m_length &&
                s.BezA.x == lane.m_bezier.a.x && s.BezA.y == lane.m_bezier.a.y && s.BezA.z == lane.m_bezier.a.z &&
                s.BezB.x == lane.m_bezier.b.x && s.BezB.y == lane.m_bezier.b.y && s.BezB.z == lane.m_bezier.b.z &&
                s.BezC.x == lane.m_bezier.c.x && s.BezC.y == lane.m_bezier.c.y && s.BezC.z == lane.m_bezier.c.z &&
                s.BezD.x == lane.m_bezier.d.x && s.BezD.y == lane.m_bezier.d.y && s.BezD.z == lane.m_bezier.d.z &&
                s.StartAngle == startAngle &&
                s.EndAngle == endAngle &&
                s.Invert == invert &&
                s.SegTreeInfoIndex == segTreeIdx &&
                s.SegBit22Set == segBit22;
        }

        private static int BuildEntries(
            ref NetLane lane,
            ushort segmentID,
            uint laneID,
            NetInfo.Lane laneInfo,
            NetLaneProps.Prop[] propsArr,
            NetNode.FlagsLong startFlags,
            NetNode.FlagsLong endFlags,
            float startAngle,
            float endAngle,
            bool invert,
            ref NetSegment seg,
            out int combinedLayerMask,
            out bool bypassToVanilla,
            out int watchedLaneMask,
            out long watchedStartMask,
            out long watchedEndMask)
        {
            combinedLayerMask = 0;
            bypassToVanilla = false;
            watchedLaneMask = 0;
            watchedStartMask = 0L;
            watchedEndMask = 0L;
            int outCount = 0;

            bool dirReversed = IsDirectionReversed(laneInfo.m_finalDirection);
            bool flipSide = (dirReversed != invert);
            // Matches vanilla IL: ONLY startFlags/endFlags are swapped when dirReversed is true.
            NetNode.FlagsLong effStartFlags = dirReversed ? endFlags : startFlags;
            NetNode.FlagsLong effEndFlags = dirReversed ? startFlags : endFlags;
            bool segBit22 = (((int)seg.m_flags & SegmentFlagBit22) != 0);

            int propDefCount = propsArr.Length;
            for (int p = 0; p < propDefCount; p++)
            {
                NetLaneProps.Prop def = propsArr[p];
                if (def == null) continue;
                if (lane.m_length < def.m_minLength) continue;
                // Record every flag bit referenced by this prop/tree definition BEFORE CheckFlags
                // so future state transitions (false -> true or true -> false) always invalidate.
                watchedLaneMask |= ((int)def.m_flagsRequired | (int)def.m_flagsForbidden);
                long reqStart = (long)def.startFlagsRequired | (long)def.startFlagsForbidden;
                long reqEnd = (long)def.endFlagsRequired | (long)def.endFlagsForbidden;
                if (dirReversed)
                {
                    watchedStartMask |= reqEnd;
                    watchedEndMask |= reqStart;
                }
                else
                {
                    watchedStartMask |= reqStart;
                    watchedEndMask |= reqEnd;
                }
                if (!def.CheckFlags((NetLane.Flags)lane.m_flags, effStartFlags, effEndFlags)) continue;

                int repeat = ComputeRepeatCount(lane.m_length, def.m_repeatDistance);
                float segOff = ComputeSegmentOffset(def.m_segmentOffset, def.m_position.z, lane.m_length, flipSide);

                // Props branch
                PropInfo baseProp = def.m_finalProp;
                if (!ReferenceEquals(baseProp, null))
                {
                    Randomizer rng = new Randomizer((int)(laneID + (uint)p));
                    int prob = def.m_probability;
                    byte cm = (byte)((int)def.m_colorMode & 3);
                    for (int r = 1; r <= repeat; r += 2)
                    {
                        if (rng.Int32(100u) >= prob) continue;
                        float t = segOff + (float)r / (float)repeat;
                        PropInfo varProp = baseProp.GetVariation(ref rng);
                        if (ReferenceEquals(varProp, null)) continue;

                        float scale = varProp.m_minScale + rng.Int32(10000u) * (varProp.m_maxScale - varProp.m_minScale) * 0.0001f;
                        Color staticColor = Color.white;
                        if (cm == 0)
                            staticColor = varProp.GetColor(ref rng);

                        if (varProp.m_requireWaterMap)
                        {
                            bypassToVanilla = true;
                            return 0;
                        }
                        if (varProp.m_requireHeightMap) continue;

                        Vector3 pos = lane.m_bezier.Position(t);
                        pos.y += def.m_position.y;
                        Vector3 tan = lane.m_bezier.Tangent(t);
                        if (tan.x == 0f && tan.y == 0f && tan.z == 0f) continue;
                        if (flipSide) { tan.x = -tan.x; tan.y = -tan.y; tan.z = -tan.z; }
                        tan.y = 0f;
                        if (def.m_position.x != 0f)
                        {
                            tan = Vector3.Normalize(tan);
                            pos.x += tan.z * def.m_position.x;
                            pos.z -= tan.x * def.m_position.x;
                        }
                        float angle = Mathf.Atan2(tan.x, -tan.z);
                        if (def.m_cornerAngle != 0f || def.m_position.x != 0f)
                        {
                            float dAngle = WrapPi(endAngle - startAngle);
                            float interpAngle = startAngle + dAngle * t;
                            float cornerDelta = WrapPi(interpAngle - angle);
                            angle += cornerDelta * def.m_cornerAngle;
                            if (cornerDelta != 0f && def.m_position.x != 0f)
                            {
                                float tanVal = Mathf.Tan(cornerDelta);
                                pos.x += tan.x * tanVal * def.m_position.x;
                                pos.z += tan.z * tanVal * def.m_position.x;
                            }
                        }
                        angle += def.m_angle * DegToRad;

                        if (outCount >= MaxEntriesPerLane)
                        {
                            bypassToVanilla = true;
                            return 0;
                        }
                        int layerBit = 1 << (varProp.m_prefabDataLayer & 31);
                        combinedLayerMask |= layerBit;
                        byte flags = (byte)(cm << ColorModeShift);
                        if (t > 0.5f) flags |= FlagUseObjIdx2;

                        _scratch[outCount].FinalProp = varProp;
                        _scratch[outCount].FinalTree = null;
                        _scratch[outCount].Position = pos;
                        _scratch[outCount].Scale = scale;
                        _scratch[outCount].AngleOrBrightness = angle;
                        _scratch[outCount].MaxRenderDistance = varProp.m_maxRenderDistance;
                        _scratch[outCount].StaticColor = staticColor;
                        _scratch[outCount].LayerBit = layerBit;
                        _scratch[outCount].Flags = flags;
                        outCount++;
                    }
                }

                // Trees branch
                TreeInfo baseTree = def.m_finalTree;
                if (!ReferenceEquals(baseTree, null))
                {
                    if (def.m_upgradable)
                    {
                        TreeInfo segTree = seg.TreeInfo;
                        if (!ReferenceEquals(segTree, null)) baseTree = segTree;
                    }
                    Randomizer rng = new Randomizer((int)(laneID + (uint)p));
                    bool disableRuined = def.m_disableRuined && !segBit22;
                    int prob = def.m_probability;
                    for (int r = 1; r <= repeat; r += 2)
                    {
                        if (rng.Int32(100u) >= prob) continue;
                        float t = segOff + (float)r / (float)repeat;
                        TreeInfo varTree = baseTree.GetVariation(ref rng);
                        if (ReferenceEquals(varTree, null)) continue;

                        float scale = varTree.m_minRoadScale + rng.Int32(10000u) * (varTree.m_maxRoadScale - varTree.m_minRoadScale) * 0.0001f;
                        float brightness = varTree.m_minBrightness + rng.Int32(10000u) * (varTree.m_maxBrightness - varTree.m_minBrightness) * 0.0001f;
                        Vector3 pos = lane.m_bezier.Position(t);
                        pos.y += def.m_position.y;
                        if (def.m_position.x != 0f)
                        {
                            Vector3 tan = lane.m_bezier.Tangent(t);
                            if (flipSide) { tan.x = -tan.x; tan.y = -tan.y; tan.z = -tan.z; }
                            tan.y = 0f;
                            tan = Vector3.Normalize(tan);
                            pos.x += tan.z * def.m_position.x;
                            pos.z -= tan.x * def.m_position.x;
                        }

                        if (outCount >= MaxEntriesPerLane)
                        {
                            bypassToVanilla = true;
                            return 0;
                        }
                        int layerBit = 1 << (varTree.m_prefabDataLayer & 31);
                        combinedLayerMask |= layerBit;
                        byte flags = FlagIsTree;
                        if (disableRuined) flags |= FlagDisableRuined;

                        _scratch[outCount].FinalProp = null;
                        _scratch[outCount].FinalTree = varTree;
                        _scratch[outCount].Position = pos;
                        _scratch[outCount].Scale = scale;
                        _scratch[outCount].AngleOrBrightness = brightness;
                        _scratch[outCount].MaxRenderDistance = 0f;
                        _scratch[outCount].StaticColor = Color.white;
                        _scratch[outCount].LayerBit = layerBit;
                        _scratch[outCount].Flags = flags;
                        outCount++;
                    }
                }
            }
            return outCount;
        }

        private static void RenderCachedSlot(
            ref CachedLaneSlot slot,
            RenderManager.CameraInfo cameraInfo,
            ushort segmentID,
            Color startColor,
            Color endColor,
            int layerMask,
            Vector4 objectIndex1,
            Vector4 objectIndex2)
        {
            int count = slot.EntryCount;
            if (count == 0 || (layerMask & slot.CombinedLayerMask) == 0) return;

            InstanceID id = default(InstanceID);
            id.NetSegment = segmentID;
            int start = slot.PoolStart;
            for (int k = 0; k < count; k++)
            {
                int idx = start + k;
                if ((layerMask & _pool[idx].LayerBit) == 0) continue;
                byte flags = _pool[idx].Flags;
                if ((flags & FlagIsTree) != 0)
                {
                    TreeInstance.RenderInstance(
                        cameraInfo,
                        _pool[idx].FinalTree,
                        _pool[idx].Position,
                        _pool[idx].Scale,
                        _pool[idx].AngleOrBrightness,
                        RenderManager.DefaultColorLocation,
                        (flags & FlagDisableRuined) != 0);
                }
                else
                {
                    if (!cameraInfo.CheckRenderDistance(_pool[idx].Position, _pool[idx].MaxRenderDistance)) continue;
                    byte cm = (byte)((flags >> ColorModeShift) & 3);
                    Color col = SelectColor(cm, _pool[idx].StaticColor, startColor, endColor);
                    Vector4 objIdx = ((flags & FlagUseObjIdx2) != 0) ? objectIndex2 : objectIndex1;
                    PropInstance.RenderInstance(
                        cameraInfo,
                        _pool[idx].FinalProp,
                        id,
                        _pool[idx].Position,
                        _pool[idx].Scale,
                        _pool[idx].AngleOrBrightness,
                        col,
                        objIdx,
                        true);
                }
            }
        }

        private static bool Pre_RenderInstance(
            ref NetLane __instance,
            RenderManager.CameraInfo cameraInfo,
            ushort segmentID,
            uint laneID,
            NetInfo.Lane laneInfo,
            NetNode.FlagsLong startFlags,
            NetNode.FlagsLong endFlags,
            Color startColor,
            Color endColor,
            float startAngle,
            float endAngle,
            bool invert,
            int layerMask,
            Vector4 objectIndex1,
            Vector4 objectIndex2,
            ref RenderManager.Instance data,
            ref int propIndex)
        {
            if (!_runtimeEnabled || _tripped || Thread.CurrentThread.ManagedThreadId != _mainThreadId ||
                cameraInfo == null || propIndex != -1)
                return true;

            try
            {
                NetLaneProps lp = (laneInfo != null) ? laneInfo.m_laneProps : null;
                NetLaneProps.Prop[] propsArr = !ReferenceEquals(lp, null) ? lp.m_props : null;
                if (propsArr == null || propsArr.Length == 0)
                {
                    EmptySkips++;
                    return false;
                }

                if (ToolManager.exists && ToolManager.instance.m_properties != null &&
                    (ToolManager.instance.m_properties.m_mode & ItemClass.Availability.AssetEditor) != 0)
                {
                    Bypasses++;
                    return true;
                }

                if (!NetManager.exists || laneID >= (uint)_laneToSlot.Length)
                {
                    Bypasses++;
                    return true;
                }
                NetSegment[] segs = NetManager.instance.m_segments.m_buffer;
                if (segs == null || segmentID >= (uint)segs.Length)
                {
                    Bypasses++;
                    return true;
                }

                ushort segTreeIdx = segs[segmentID].m_treeInfoIndex;
                bool segBit22 = (((int)segs[segmentID].m_flags & SegmentFlagBit22) != 0);

                int slotIdx = _laneToSlot[laneID];
                if (slotIdx >= 0 && slotIdx < MaxCachedLanes)
                {
                    if (MatchesFingerprint(ref _slots[slotIdx], ref __instance, laneID, segmentID, laneInfo, lp, propsArr,
                        startFlags, endFlags, startAngle, endAngle, invert, segTreeIdx, segBit22))
                    {
                        if (_slots[slotIdx].BypassToVanilla)
                        {
                            Bypasses++;
                            return true;
                        }
                        CacheHits++;
                        RenderCachedSlot(ref _slots[slotIdx], cameraInfo, segmentID, startColor, endColor, layerMask, objectIndex1, objectIndex2);
                        return false;
                    }
                    FingerprintMismatches++;
                }

                CacheMisses++;
                int combinedMask;
                bool bypass;
                int watchedLaneMask;
                long watchedStartMask;
                long watchedEndMask;
                int count = BuildEntries(ref __instance, segmentID, laneID, laneInfo, propsArr,
                    startFlags, endFlags, startAngle, endAngle, invert, ref segs[segmentID],
                    out combinedMask, out bypass, out watchedLaneMask, out watchedStartMask, out watchedEndMask);

                bool existingSlot = (slotIdx >= 0 && slotIdx < MaxCachedLanes);
                int oldPoolStart = 0;
                int oldPoolCap = 0;
                int oldEntryCount = 0;
                if (existingSlot)
                {
                    oldPoolStart = _slots[slotIdx].PoolStart;
                    oldPoolCap = _slots[slotIdx].PoolCapacity;
                    oldEntryCount = _slots[slotIdx].EntryCount;
                }

                int poolStart;
                int poolCap;
                if (bypass)
                {
                    if (existingSlot)
                    {
                        for (int i = 0; i < oldEntryCount; i++)
                        {
                            _pool[oldPoolStart + i].FinalProp = null;
                            _pool[oldPoolStart + i].FinalTree = null;
                        }
                        poolStart = oldPoolStart;
                        poolCap = oldPoolCap;
                    }
                    else
                    {
                        if (_slotCursor >= MaxCachedLanes)
                            ClearActiveSlotsOnly();
                        slotIdx = _slotCursor++;
                        poolStart = _poolCursor;
                        poolCap = 0;
                    }
                }
                else if (existingSlot && count <= oldPoolCap)
                {
                    // Reuse the slot's existing pool slice in place (no _poolCursor growth).
                    poolStart = oldPoolStart;
                    poolCap = oldPoolCap;
                    for (int i = 0; i < count; i++)
                        _pool[poolStart + i] = _scratch[i];
                    for (int i = count; i < oldEntryCount; i++)
                    {
                        _pool[poolStart + i].FinalProp = null;
                        _pool[poolStart + i].FinalTree = null;
                    }
                }
                else
                {
                    if (existingSlot)
                    {
                        for (int i = 0; i < oldEntryCount; i++)
                        {
                            _pool[oldPoolStart + i].FinalProp = null;
                            _pool[oldPoolStart + i].FinalTree = null;
                        }
                    }
                    if ((!existingSlot && _slotCursor >= MaxCachedLanes) || _poolCursor + count > MaxPooledEntries)
                    {
                        ClearActiveSlotsOnly();
                        slotIdx = _slotCursor++;
                    }
                    else if (!existingSlot)
                    {
                        slotIdx = _slotCursor++;
                    }
                    poolStart = _poolCursor;
                    poolCap = count;
                    for (int i = 0; i < count; i++)
                        _pool[poolStart + i] = _scratch[i];
                    _poolCursor = poolStart + count;
                }

                _slots[slotIdx].LaneId = laneID;
                _slots[slotIdx].SegmentId = segmentID;
                _slots[slotIdx].Epoch = _epoch;
                _slots[slotIdx].LaneInfo = laneInfo;
                _slots[slotIdx].LaneProps = lp;
                _slots[slotIdx].PropsArray = propsArr;
                _slots[slotIdx].FinalDirection = laneInfo.m_finalDirection;
                _slots[slotIdx].WatchedLaneMask = watchedLaneMask;
                _slots[slotIdx].MaskedLaneFlags = (int)__instance.m_flags & watchedLaneMask;
                _slots[slotIdx].LaneLength = __instance.m_length;
                _slots[slotIdx].BezA = __instance.m_bezier.a;
                _slots[slotIdx].BezB = __instance.m_bezier.b;
                _slots[slotIdx].BezC = __instance.m_bezier.c;
                _slots[slotIdx].BezD = __instance.m_bezier.d;
                _slots[slotIdx].WatchedStartMask = watchedStartMask;
                _slots[slotIdx].MaskedStartFlags = (long)startFlags & watchedStartMask;
                _slots[slotIdx].WatchedEndMask = watchedEndMask;
                _slots[slotIdx].MaskedEndFlags = (long)endFlags & watchedEndMask;
                _slots[slotIdx].StartAngle = startAngle;
                _slots[slotIdx].EndAngle = endAngle;
                _slots[slotIdx].Invert = invert;
                _slots[slotIdx].SegTreeInfoIndex = segTreeIdx;
                _slots[slotIdx].SegBit22Set = segBit22;
                _slots[slotIdx].PoolStart = poolStart;
                _slots[slotIdx].PoolCapacity = poolCap;
                _slots[slotIdx].EntryCount = bypass ? 0 : count;
                _slots[slotIdx].CombinedLayerMask = combinedMask;
                _slots[slotIdx].BypassToVanilla = bypass;
                _laneToSlot[laneID] = slotIdx;

                if (bypass)
                {
                    Bypasses++;
                    return true;
                }

                RenderCachedSlot(ref _slots[slotIdx], cameraInfo, segmentID, startColor, endColor, layerMask, objectIndex1, objectIndex2);
                return false;
            }
            catch
            {
                RecordError();
                return true;
            }
        }
    }
}
