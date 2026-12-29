#if RENDER_DIAG
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using ColossalFramework;
using ColossalFramework.UI;
using CS1Turbo.Optimizations;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo.Diagnostics
{
    /// <summary>
    /// Compile-gated (RENDER_DIAG) deep rendering profiler for CS1 Turbo v1.3 Step 2.0.
    /// Excluded entirely from standard release builds.
    /// Measures inclusive/exclusive main-thread wall timings per pipeline zone,
    /// Win32 thread/process CPU execution vs wall-clock wait, non-main cameras,
    /// frame gaps, actual RenderLod submissions vs unique prefabs, and prefab readability.
    /// Strictly C# 3.0 / .NET 3.5 compatible with zero heap allocations on hot paths.
    /// </summary>
    public static class RenderDiagProfiler
    {
        public enum ZoneId
        {
            RenderManager_LateUpdate = 0,
            RenderGroup_RenderCam = 1,
            RenderGroup_RenderMask = 2,
            MegaRenderGroup_Render = 3,
            BuildingManager_EndRendering = 4,
            BuildingAI_RenderProps = 5,
            TreeManager_BeginRendering = 6,
            TreeManager_EndRendering = 7,
            TreeManager_OnPostRender = 8,
            PropManager_EndRendering = 9,
            NetManager_EndRendering = 10,
            VehicleManager_EndRendering = 11,
            CitizenManager_EndRendering = 12,
            TerrainManager_EndRendering = 13,
            LightSystem_EndRendering = 14,
            UIView_LateUpdate = 15,
            UIView_Render = 16,
            CameraMain_Render = 17,
            Count = 18
        }

        private static readonly string[] ZoneNames = new string[]
        {
            "RenderManager.LateUpdate",
            "RenderGroup.Render(Cam)",
            "RenderGroup.Render(Mask)",
            "MegaRenderGroup.Render",
            "BuildingManager.EndRendering",
            "BuildingAI.RenderProps",
            "TreeManager.BeginRendering",
            "TreeManager.EndRendering",
            "TreeManager.OnPostRender",
            "PropManager.EndRendering",
            "NetManager.EndRendering",
            "VehicleManager.EndRendering",
            "CitizenManager.EndRendering",
            "TerrainManager.EndRendering",
            "LightSystem.EndRendering",
            "UIView.LateUpdate",
            "UIView.Render",
            "Camera.main(PreCull..Post)"
        };

        private const int ZoneCount = 18;
        private const int MaxDepth = 32;
        private const int MaxSamples = 4096;
        private const int MaxOtherCameras = 16;
        private const int SeenGenCapacity = 8192;

        // Pre-allocated inclusive/exclusive timing stack (main thread only)
        private static readonly int[] _stackZone = new int[MaxDepth];
        private static readonly long[] _stackStartTicks = new long[MaxDepth];
        private static readonly long[] _stackChildTicks = new long[MaxDepth];
        private static int _stackDepth = 0;

        // Per-frame zone accumulators (reset with Array.Clear, 0 alloc)
        private static readonly long[] _curFrameInclTicks = new long[ZoneCount];
        private static readonly long[] _curFrameExclTicks = new long[ZoneCount];
        private static readonly int[] _curFrameCalls = new int[ZoneCount];

        // Capture totals
        private static readonly long[] _sumInclTicks = new long[ZoneCount];
        private static readonly long[] _sumExclTicks = new long[ZoneCount];
        private static readonly long[] _sumCalls = new long[ZoneCount];
        private static readonly long[] _maxFrameInclTicks = new long[ZoneCount];
        private static readonly long[] _maxFrameExclTicks = new long[ZoneCount];
        private static readonly float[] _zoneExclSamples = new float[ZoneCount * MaxSamples];
        private static readonly float[] _frameWallSamples = new float[MaxSamples];
        private static readonly float[] _sortScratch = new float[MaxSamples];

        // Frame gap decomposition (wall-clock ticks)
        private static long _lastUpdateTicks = 0;
        private static long _lastLateEndTicks = 0;
        private static long _lastCamPostRenderTicks = 0;
        private static long _sumUpdateToLateTicks = 0;
        private static long _sumLateToPreCullTicks = 0;
        private static long _sumPostToUpdateTicks = 0;
        private static int _cntUpdateToLate = 0;
        private static int _cntLateToPreCull = 0;
        private static int _cntPostToUpdate = 0;
        private static long _curFrameStartTicks = 0;
        private static bool _hasCurFrameStart = false;

        // Other cameras tracking (fixed 16 slots, 0 steady-state alloc)
        private struct OtherCamSlot
        {
            public int InstanceId;
            public string Name;
            public long StartTicks;
            public long SumTicks;
            public long MaxTicks;
            public int Calls;
        }
        private static readonly OtherCamSlot[] _otherCams = new OtherCamSlot[MaxOtherCameras];
        private static int _otherCamCount = 0;

        // Actual RenderLod calls vs unique prefabs (generation-stamped arrays, 0 alloc)
        private const int LodCatCount = 5; // 0=Prop,1=Tree,2=Building,3=Vehicle,4=Citizen
        private static readonly string[] LodCatNames = new string[] { "Props", "Trees", "Buildings", "Vehicles", "Citizens" };
        private static readonly int[][] _seenGen = new int[][]
        {
            new int[SeenGenCapacity],
            new int[SeenGenCapacity],
            new int[SeenGenCapacity],
            new int[SeenGenCapacity],
            new int[SeenGenCapacity]
        };
        private static readonly long[] _lodCallTotals = new long[LodCatCount];
        private static readonly long[] _lodInstTotals = new long[LodCatCount];
        private static readonly long[] _lodUniquePrefabTotals = new long[LodCatCount];
        private static readonly long[] _lodOverflowTotals = new long[LodCatCount];
        private static int _frameGen = 1;

        // State
        private static bool _patched = false;
        private static bool _camHooked = false;
        private static bool _capturing = false;
        private static int _mainThreadId = -1;
        private static int _capturedFrames = 0;
        private static string _captureLabel = "";
        private static long _captureStartWallTicks = 0;
        private static long _captureEndWallTicks = 0;
        private static long _stackMismatchCount = 0;
        private static long _stackOverflowCount = 0;
        private static float _triggerPollAccum = 0f;

        // Win32 thread/process timing snapshots
        private static long _startThreadKernel100ns = 0;
        private static long _startThreadUser100ns = 0;
        private static long _startProcKernel100ns = 0;
        private static long _startProcUser100ns = 0;
        private static ulong _startThreadCycles = 0;
        private static bool _startTimesOk = false;

        private static long _endThreadKernel100ns = 0;
        private static long _endThreadUser100ns = 0;
        private static long _endProcKernel100ns = 0;
        private static long _endProcUser100ns = 0;
        private static ulong _endThreadCycles = 0;
        private static bool _endTimesOk = false;

        // Cached RenderManager.m_renderables reflection
        private static readonly FieldInfo _renderablesField = typeof(RenderManager).GetField("m_renderables", BindingFlags.Static | BindingFlags.NonPublic | BindingFlags.Public);

        // Paths
        private static string CameraPosePath { get { return Path.Combine(SafetyGuard.DataDir, "CS1Turbo_DiagCamera.json"); } }
        private static string TriggerPath { get { return Path.Combine(SafetyGuard.DataDir, "CS1Turbo_RenderDiagTrigger.txt"); } }
        private static string DonePath { get { return Path.Combine(SafetyGuard.DataDir, "CS1Turbo_RenderDiagDone.txt"); } }

        // Win32 P/Invoke
        [DllImport("kernel32.dll")]
        private static extern IntPtr GetCurrentThread();

        [DllImport("kernel32.dll")]
        private static extern IntPtr GetCurrentProcess();

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetThreadTimes(IntPtr hThread, out long creation, out long exit, out long kernel, out long user);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetProcessTimes(IntPtr hProcess, out long creation, out long exit, out long kernel, out long user);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool QueryThreadCycleTime(IntPtr hThread, out ulong cycleTime);

        internal static bool TryReadThreadAndProcessTimes(
            out long threadKernel100ns,
            out long threadUser100ns,
            out long procKernel100ns,
            out long procUser100ns,
            out ulong threadCycles)
        {
            threadKernel100ns = 0;
            threadUser100ns = 0;
            procKernel100ns = 0;
            procUser100ns = 0;
            threadCycles = 0;
            bool ok = false;
            try
            {
                long c, e;
                IntPtr ht = GetCurrentThread();
                IntPtr hp = GetCurrentProcess();
                bool tOk = GetThreadTimes(ht, out c, out e, out threadKernel100ns, out threadUser100ns);
                bool pOk = GetProcessTimes(hp, out c, out e, out procKernel100ns, out procUser100ns);
                ok = tOk && pOk;
                try { QueryThreadCycleTime(ht, out threadCycles); } catch { }
            }
            catch { }
            return ok;
        }

        // =====================================================================
        // Harmony Installation
        // =====================================================================
        public static void InstallPatches(Harmony harmony)
        {
            if (harmony == null || _patched) return;
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _patched = true;

            PatchZone(harmony, typeof(RenderManager), "LateUpdate", new Type[0],
                "Pre_RmLateUpdate", "Fin_RmLateUpdate");
            PatchZone(harmony, typeof(RenderGroup), "Render", new Type[] { typeof(RenderManager.CameraInfo) },
                "Pre_RgCam", "Fin_RgCam");
            PatchZone(harmony, typeof(RenderGroup), "Render", new Type[] { typeof(int) },
                "Pre_RgMask", "Fin_RgMask");
            PatchZone(harmony, typeof(MegaRenderGroup), "Render", new Type[0],
                "Pre_MegaRg", "Fin_MegaRg");
            PatchZone(harmony, typeof(BuildingManager), "EndRenderingImpl", new Type[] { typeof(RenderManager.CameraInfo) },
                "Pre_BuildingMgr", "Fin_BuildingMgr");
            PatchZone(harmony, typeof(BuildingAI), "RenderProps", new Type[]
            {
                typeof(RenderManager.CameraInfo),
                typeof(ushort),
                typeof(Building).MakeByRefType(),
                typeof(int),
                typeof(RenderManager.Instance).MakeByRefType(),
                typeof(bool),
                typeof(bool),
                typeof(bool)
            }, "Pre_BuildingProps", "Fin_BuildingProps");
            PatchZone(harmony, typeof(TreeManager), "BeginRenderingImpl", new Type[] { typeof(RenderManager.CameraInfo) },
                "Pre_TreeBegin", "Fin_TreeBegin");
            PatchZone(harmony, typeof(TreeManager), "EndRenderingImpl", new Type[] { typeof(RenderManager.CameraInfo) },
                "Pre_TreeEnd", "Fin_TreeEnd");
            PatchZone(harmony, typeof(TreeManager), "OnPostRender", new Type[0],
                "Pre_TreePost", "Fin_TreePost");
            PatchZone(harmony, typeof(PropManager), "EndRenderingImpl", new Type[] { typeof(RenderManager.CameraInfo) },
                "Pre_PropEnd", "Fin_PropEnd");
            PatchZone(harmony, typeof(NetManager), "EndRenderingImpl", new Type[] { typeof(RenderManager.CameraInfo) },
                "Pre_NetEnd", "Fin_NetEnd");
            PatchZone(harmony, typeof(VehicleManager), "EndRenderingImpl", new Type[] { typeof(RenderManager.CameraInfo) },
                "Pre_VehicleEnd", "Fin_VehicleEnd");
            PatchZone(harmony, typeof(CitizenManager), "EndRenderingImpl", new Type[] { typeof(RenderManager.CameraInfo) },
                "Pre_CitizenEnd", "Fin_CitizenEnd");
            PatchZone(harmony, typeof(TerrainManager), "EndRenderingImpl", new Type[] { typeof(RenderManager.CameraInfo) },
                "Pre_TerrainEnd", "Fin_TerrainEnd");
            PatchZone(harmony, typeof(LightSystem), "EndRendering", new Type[] { typeof(RenderManager.CameraInfo) },
                "Pre_LightEnd", "Fin_LightEnd");
            PatchZone(harmony, typeof(UIView), "LateUpdate", new Type[0],
                "Pre_UiLate", "Fin_UiLate");
            PatchZone(harmony, typeof(UIView), "Render", new Type[0],
                "Pre_UiRender", "Fin_UiRender");

            // RenderLod submission & unique prefab counters (Prefix only)
            PatchPrefixOnly(harmony, typeof(PropInstance), "RenderLod",
                new Type[] { typeof(RenderManager.CameraInfo), typeof(PropInfo) }, "Pre_PropLod");
            PatchPrefixOnly(harmony, typeof(TreeInstance), "RenderLod",
                new Type[] { typeof(RenderManager.CameraInfo), typeof(TreeInfo) }, "Pre_TreeLod");
            PatchPrefixOnly(harmony, typeof(Building), "RenderLod",
                new Type[] { typeof(RenderManager.CameraInfo), typeof(BuildingInfoBase) }, "Pre_BuildingLod");
            PatchPrefixOnly(harmony, typeof(Vehicle), "RenderLod",
                new Type[] { typeof(RenderManager.CameraInfo), typeof(VehicleInfoBase) }, "Pre_VehicleLod");
            PatchPrefixOnly(harmony, typeof(CitizenInstance), "RenderLod",
                new Type[] { typeof(RenderManager.CameraInfo), typeof(CitizenInfo) }, "Pre_CitizenLod");

            SafetyGuard.Log("RENDER_DIAG: Deep rendering profiler patches installed (17 zones + 5 RenderLod counters).");
        }

        private static void PatchZone(Harmony harmony, Type targetType, string methodName, Type[] paramTypes, string prefixName, string finalizerName)
        {
            const BindingFlags flags = BindingFlags.Instance | BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
            try
            {
                MethodInfo target = targetType.GetMethod(methodName, flags, null, paramTypes, null);
                if (target == null)
                {
                    SafetyGuard.Log("RENDER_DIAG: Target not found: " + targetType.Name + "." + methodName);
                    return;
                }
                MethodInfo pre = typeof(RenderDiagProfiler).GetMethod(prefixName, BindingFlags.Static | BindingFlags.NonPublic);
                MethodInfo fin = typeof(RenderDiagProfiler).GetMethod(finalizerName, BindingFlags.Static | BindingFlags.NonPublic);
                harmony.Patch(target, new HarmonyMethod(pre), null, null, new HarmonyMethod(fin));
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("RENDER_DIAG.PatchZone(" + targetType.Name + "." + methodName + ")", ex);
            }
        }

        private static void PatchPrefixOnly(Harmony harmony, Type targetType, string methodName, Type[] paramTypes, string prefixName)
        {
            const BindingFlags flags = BindingFlags.Instance | BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
            try
            {
                MethodInfo target = targetType.GetMethod(methodName, flags, null, paramTypes, null);
                if (target == null)
                {
                    SafetyGuard.Log("RENDER_DIAG: Lod target not found: " + targetType.Name + "." + methodName);
                    return;
                }
                MethodInfo pre = typeof(RenderDiagProfiler).GetMethod(prefixName, BindingFlags.Static | BindingFlags.NonPublic);
                harmony.Patch(target, new HarmonyMethod(pre), null, null, null);
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("RENDER_DIAG.PatchPrefixOnly(" + targetType.Name + "." + methodName + ")", ex);
            }
        }

        public static void AttachCameraCallbacks()
        {
            if (_camHooked) return;
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            Camera.onPreCull += OnCameraPreCull;
            Camera.onPostRender += OnCameraPostRender;
            _camHooked = true;
        }

        public static void DetachCameraCallbacks()
        {
            if (!_camHooked) return;
            Camera.onPreCull -= OnCameraPreCull;
            Camera.onPostRender -= OnCameraPostRender;
            _camHooked = false;
        }

        public static void DetachAndReset()
        {
            DetachCameraCallbacks();
            _capturing = false;
            _patched = false;
            _stackDepth = 0;
        }

        // =====================================================================
        // Hot Timing Stack (0 heap allocations)
        // =====================================================================
        internal static void EnterZone(int zoneId)
        {
            if (!_capturing) return;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId) return;
            int d = _stackDepth;
            if (d >= MaxDepth)
            {
                _stackOverflowCount++;
                return;
            }
            _stackZone[d] = zoneId;
            _stackChildTicks[d] = 0L;
            _stackStartTicks[d] = Stopwatch.GetTimestamp();
            _stackDepth = d + 1;
        }

        internal static void ExitZone(int zoneId)
        {
            if (!_capturing) return;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId) return;
            int d = _stackDepth;
            if (d <= 0)
            {
                _stackMismatchCount++;
                return;
            }
            long now = Stopwatch.GetTimestamp();
            int topIdx = d - 1;
            if (_stackZone[topIdx] != zoneId)
            {
                _stackMismatchCount++;
                // Unwind to matching frame defensively without losing parent accounting
                while (topIdx >= 0 && _stackZone[topIdx] != zoneId) topIdx--;
                if (topIdx < 0) return;
            }
            long elapsed = now - _stackStartTicks[topIdx];
            if (elapsed < 0L) elapsed = 0L;
            long child = _stackChildTicks[topIdx];
            long excl = elapsed > child ? (elapsed - child) : 0L;
            _stackDepth = topIdx;
            if (topIdx > 0)
            {
                _stackChildTicks[topIdx - 1] += elapsed;
            }
            _curFrameInclTicks[zoneId] += elapsed;
            _curFrameExclTicks[zoneId] += excl;
            _curFrameCalls[zoneId]++;
        }

        private static void RecordLodCall(int cat, int prefabIdx, int lodCount)
        {
            if (!_capturing) return;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId) return;
            _lodCallTotals[cat]++;
            if (lodCount > 0) _lodInstTotals[cat] += lodCount;
            if (prefabIdx >= 0 && prefabIdx < SeenGenCapacity)
            {
                int[] seen = _seenGen[cat];
                if (seen[prefabIdx] != _frameGen)
                {
                    seen[prefabIdx] = _frameGen;
                    _lodUniquePrefabTotals[cat]++;
                }
            }
            else
            {
                _lodOverflowTotals[cat]++;
            }
        }

        // Harmony zone wrappers (0 allocs, Finalizer preserves exceptions untouched)
        private static void Pre_RmLateUpdate()
        {
            if (!_capturing) return;
            long now = Stopwatch.GetTimestamp();
            if (_lastUpdateTicks != 0L && now >= _lastUpdateTicks)
            {
                _sumUpdateToLateTicks += (now - _lastUpdateTicks);
                _cntUpdateToLate++;
            }
            EnterZone((int)ZoneId.RenderManager_LateUpdate);
        }
        private static Exception Fin_RmLateUpdate(Exception __exception)
        {
            if (_capturing)
            {
                ExitZone((int)ZoneId.RenderManager_LateUpdate);
                _lastLateEndTicks = Stopwatch.GetTimestamp();
            }
            return __exception;
        }

        private static void Pre_RgCam() { EnterZone((int)ZoneId.RenderGroup_RenderCam); }
        private static Exception Fin_RgCam(Exception __exception) { ExitZone((int)ZoneId.RenderGroup_RenderCam); return __exception; }

        private static void Pre_RgMask() { EnterZone((int)ZoneId.RenderGroup_RenderMask); }
        private static Exception Fin_RgMask(Exception __exception) { ExitZone((int)ZoneId.RenderGroup_RenderMask); return __exception; }

        private static void Pre_MegaRg() { EnterZone((int)ZoneId.MegaRenderGroup_Render); }
        private static Exception Fin_MegaRg(Exception __exception) { ExitZone((int)ZoneId.MegaRenderGroup_Render); return __exception; }

        private static void Pre_BuildingMgr() { EnterZone((int)ZoneId.BuildingManager_EndRendering); }
        private static Exception Fin_BuildingMgr(Exception __exception) { ExitZone((int)ZoneId.BuildingManager_EndRendering); return __exception; }

        private static void Pre_BuildingProps() { EnterZone((int)ZoneId.BuildingAI_RenderProps); }
        private static Exception Fin_BuildingProps(Exception __exception) { ExitZone((int)ZoneId.BuildingAI_RenderProps); return __exception; }

        private static void Pre_TreeBegin() { EnterZone((int)ZoneId.TreeManager_BeginRendering); }
        private static Exception Fin_TreeBegin(Exception __exception) { ExitZone((int)ZoneId.TreeManager_BeginRendering); return __exception; }

        private static void Pre_TreeEnd() { EnterZone((int)ZoneId.TreeManager_EndRendering); }
        private static Exception Fin_TreeEnd(Exception __exception) { ExitZone((int)ZoneId.TreeManager_EndRendering); return __exception; }

        private static void Pre_TreePost() { EnterZone((int)ZoneId.TreeManager_OnPostRender); }
        private static Exception Fin_TreePost(Exception __exception) { ExitZone((int)ZoneId.TreeManager_OnPostRender); return __exception; }

        private static void Pre_PropEnd() { EnterZone((int)ZoneId.PropManager_EndRendering); }
        private static Exception Fin_PropEnd(Exception __exception) { ExitZone((int)ZoneId.PropManager_EndRendering); return __exception; }

        private static void Pre_NetEnd() { EnterZone((int)ZoneId.NetManager_EndRendering); }
        private static Exception Fin_NetEnd(Exception __exception) { ExitZone((int)ZoneId.NetManager_EndRendering); return __exception; }

        private static void Pre_VehicleEnd() { EnterZone((int)ZoneId.VehicleManager_EndRendering); }
        private static Exception Fin_VehicleEnd(Exception __exception) { ExitZone((int)ZoneId.VehicleManager_EndRendering); return __exception; }

        private static void Pre_CitizenEnd() { EnterZone((int)ZoneId.CitizenManager_EndRendering); }
        private static Exception Fin_CitizenEnd(Exception __exception) { ExitZone((int)ZoneId.CitizenManager_EndRendering); return __exception; }

        private static void Pre_TerrainEnd() { EnterZone((int)ZoneId.TerrainManager_EndRendering); }
        private static Exception Fin_TerrainEnd(Exception __exception) { ExitZone((int)ZoneId.TerrainManager_EndRendering); return __exception; }

        private static void Pre_LightEnd() { EnterZone((int)ZoneId.LightSystem_EndRendering); }
        private static Exception Fin_LightEnd(Exception __exception) { ExitZone((int)ZoneId.LightSystem_EndRendering); return __exception; }

        private static void Pre_UiLate() { EnterZone((int)ZoneId.UIView_LateUpdate); }
        private static Exception Fin_UiLate(Exception __exception) { ExitZone((int)ZoneId.UIView_LateUpdate); return __exception; }

        private static void Pre_UiRender() { EnterZone((int)ZoneId.UIView_Render); }
        private static Exception Fin_UiRender(Exception __exception) { ExitZone((int)ZoneId.UIView_Render); return __exception; }

        private static void Pre_PropLod(PropInfo info)
        {
            if (!_capturing || info == null) return;
            RecordLodCall(0, info.m_prefabDataIndex, info.m_lodCount);
        }
        private static void Pre_TreeLod(TreeInfo info)
        {
            if (!_capturing || info == null) return;
            RecordLodCall(1, info.m_prefabDataIndex, info.m_lodCount);
        }
        private static void Pre_BuildingLod(BuildingInfoBase info)
        {
            if (!_capturing || info == null) return;
            RecordLodCall(2, info.m_prefabDataIndex, info.m_lodCount);
        }
        private static void Pre_VehicleLod(VehicleInfoBase info)
        {
            if (!_capturing || info == null) return;
            RecordLodCall(3, info.m_prefabDataIndex, info.m_lodCount);
        }
        private static void Pre_CitizenLod(CitizenInfo info)
        {
            if (!_capturing || info == null) return;
            RecordLodCall(4, info.m_prefabDataIndex, info.m_lodCount);
        }

        // Camera callbacks (0 steady-state allocs)
        internal static void OnCameraPreCull(Camera cam)
        {
            if (!_capturing || cam == null) return;
            if (cam == Camera.main)
            {
                long now = Stopwatch.GetTimestamp();
                if (_lastLateEndTicks != 0L && now >= _lastLateEndTicks)
                {
                    _sumLateToPreCullTicks += (now - _lastLateEndTicks);
                    _cntLateToPreCull++;
                }
                EnterZone((int)ZoneId.CameraMain_Render);
            }
            else
            {
                int id = cam.GetInstanceID();
                int slot = FindOrAddOtherCam(id, cam);
                if (slot >= 0) _otherCams[slot].StartTicks = Stopwatch.GetTimestamp();
            }
        }

        internal static void OnCameraPostRender(Camera cam)
        {
            if (!_capturing || cam == null) return;
            if (cam == Camera.main)
            {
                ExitZone((int)ZoneId.CameraMain_Render);
                _lastCamPostRenderTicks = Stopwatch.GetTimestamp();
            }
            else
            {
                int id = cam.GetInstanceID();
                for (int i = 0; i < _otherCamCount; i++)
                {
                    if (_otherCams[i].InstanceId == id && _otherCams[i].StartTicks != 0L)
                    {
                        long dt = Stopwatch.GetTimestamp() - _otherCams[i].StartTicks;
                        if (dt < 0L) dt = 0L;
                        _otherCams[i].SumTicks += dt;
                        if (dt > _otherCams[i].MaxTicks) _otherCams[i].MaxTicks = dt;
                        _otherCams[i].Calls++;
                        _otherCams[i].StartTicks = 0L;
                        break;
                    }
                }
            }
        }

        private static int FindOrAddOtherCam(int id, Camera cam)
        {
            for (int i = 0; i < _otherCamCount; i++)
            {
                if (_otherCams[i].InstanceId == id) return i;
            }
            if (_otherCamCount >= MaxOtherCameras) return -1;
            int idx = _otherCamCount;
            _otherCamCount = idx + 1;
            _otherCams[idx].InstanceId = id;
            _otherCams[idx].Name = cam.name;
            _otherCams[idx].StartTicks = 0L;
            _otherCams[idx].SumTicks = 0L;
            _otherCams[idx].MaxTicks = 0L;
            _otherCams[idx].Calls = 0;
            return idx;
        }

        // Frame boundary commit (0 allocs)
        public static void OnFrameStart(bool inGame)
        {
            if (!_capturing || !inGame) return;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId) return;

            long now = Stopwatch.GetTimestamp();
            if (_hasCurFrameStart)
            {
                if (_lastCamPostRenderTicks != 0L && now >= _lastCamPostRenderTicks)
                {
                    _sumPostToUpdateTicks += (now - _lastCamPostRenderTicks);
                    _cntPostToUpdate++;
                }

                // Commit finished frame
                int sampleIdx = _capturedFrames;
                if (sampleIdx < MaxSamples)
                {
                    float wallMs = (float)((now - _curFrameStartTicks) * 1000.0 / Stopwatch.Frequency);
                    _frameWallSamples[sampleIdx] = wallMs;
                }
                double tickToMs = 1000.0 / Stopwatch.Frequency;
                for (int z = 0; z < ZoneCount; z++)
                {
                    long incl = _curFrameInclTicks[z];
                    long excl = _curFrameExclTicks[z];
                    _sumInclTicks[z] += incl;
                    _sumExclTicks[z] += excl;
                    _sumCalls[z] += _curFrameCalls[z];
                    if (incl > _maxFrameInclTicks[z]) _maxFrameInclTicks[z] = incl;
                    if (excl > _maxFrameExclTicks[z]) _maxFrameExclTicks[z] = excl;
                    if (sampleIdx < MaxSamples)
                    {
                        _zoneExclSamples[z * MaxSamples + sampleIdx] = (float)(excl * tickToMs);
                    }
                }
                _capturedFrames++;
                Array.Clear(_curFrameInclTicks, 0, ZoneCount);
                Array.Clear(_curFrameExclTicks, 0, ZoneCount);
                Array.Clear(_curFrameCalls, 0, ZoneCount);
                _frameGen++;
                if (_frameGen <= 0)
                {
                    for (int c = 0; c < LodCatCount; c++) Array.Clear(_seenGen[c], 0, SeenGenCapacity);
                    _frameGen = 1;
                }
            }

            _curFrameStartTicks = now;
            _lastUpdateTicks = now;
            _hasCurFrameStart = true;
        }

        // =====================================================================
        // Capture Control & File Trigger (2 Hz polling, 0 hot-path alloc)
        // =====================================================================
        public static void PollControls(float dt)
        {
            // Manual camera lock hotkeys (RENDER_DIAG only)
            bool ctrlShift = (Input.GetKey(KeyCode.LeftControl) || Input.GetKey(KeyCode.RightControl)) &&
                             (Input.GetKey(KeyCode.LeftShift) || Input.GetKey(KeyCode.RightShift));
            if (ctrlShift && Input.GetKeyDown(KeyCode.F6))
            {
                SaveCameraPose();
            }
            else if (Input.GetKeyDown(KeyCode.F6))
            {
                SnapCameraPose();
            }

            _triggerPollAccum += dt;
            if (_triggerPollAccum < 0.5f) return;
            _triggerPollAccum = 0f;

            try
            {
                if (!File.Exists(TriggerPath)) return;
                string cmd = File.ReadAllText(TriggerPath).Trim();
                File.Delete(TriggerPath);
                if (cmd.Length == 0) return;

                SafetyGuard.Log("RENDER_DIAG trigger: " + cmd);
                if (cmd == "SAVE_CAMERA")
                {
                    SaveCameraPose();
                }
                else if (cmd == "SNAP_CAMERA")
                {
                    SnapCameraPose();
                }
                else if (cmd.StartsWith("SET_PAUSED "))
                {
                    string arg = cmd.Substring(11).Trim();
                    bool pause = (arg == "1" || arg.Equals("true", StringComparison.OrdinalIgnoreCase));
                    if (SimulationManager.exists)
                    {
                        SimulationManager.instance.ForcedSimulationPaused = pause;
                        SimulationManager.instance.SimulationPaused = pause;
                    }
                    WriteDone("SET_PAUSED " + (pause ? "1" : "0"));
                }
                else if (cmd.StartsWith("START "))
                {
                    string label = SanitizeLabel(cmd.Substring(6).Trim());
                    StartCapture(label);
                }
                else if (cmd.StartsWith("STOP "))
                {
                    string label = SanitizeLabel(cmd.Substring(5).Trim());
                    string exported = StopAndExport(label);
                    WriteDone("EXPORTED " + exported);
                }
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("RENDER_DIAG.PollControls", ex);
            }
        }

        private static string SanitizeLabel(string s)
        {
            if (string.IsNullOrEmpty(s)) return "diag";
            StringBuilder sb = new StringBuilder(s.Length);
            for (int i = 0; i < s.Length; i++)
            {
                char ch = s[i];
                if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_' || ch == '-')
                    sb.Append(ch);
                else
                    sb.Append('_');
            }
            return sb.ToString();
        }

        private static void WriteDone(string line)
        {
            try { File.WriteAllText(DonePath, line); } catch { }
        }

        internal static void ResetCaptureStateForTest()
        {
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _stackDepth = 0;
            _stackMismatchCount = 0;
            _stackOverflowCount = 0;
            _capturedFrames = 0;
            _hasCurFrameStart = false;
            _lastUpdateTicks = 0L;
            _lastLateEndTicks = 0L;
            _lastCamPostRenderTicks = 0L;
            _sumUpdateToLateTicks = 0L;
            _sumLateToPreCullTicks = 0L;
            _sumPostToUpdateTicks = 0L;
            _cntUpdateToLate = 0;
            _cntLateToPreCull = 0;
            _cntPostToUpdate = 0;
            _otherCamCount = 0;
            Array.Clear(_curFrameInclTicks, 0, ZoneCount);
            Array.Clear(_curFrameExclTicks, 0, ZoneCount);
            Array.Clear(_curFrameCalls, 0, ZoneCount);
            Array.Clear(_sumInclTicks, 0, ZoneCount);
            Array.Clear(_sumExclTicks, 0, ZoneCount);
            Array.Clear(_sumCalls, 0, ZoneCount);
            Array.Clear(_maxFrameInclTicks, 0, ZoneCount);
            Array.Clear(_maxFrameExclTicks, 0, ZoneCount);
            Array.Clear(_lodCallTotals, 0, LodCatCount);
            Array.Clear(_lodInstTotals, 0, LodCatCount);
            Array.Clear(_lodUniquePrefabTotals, 0, LodCatCount);
            Array.Clear(_lodOverflowTotals, 0, LodCatCount);
            for (int c = 0; c < LodCatCount; c++) Array.Clear(_seenGen[c], 0, SeenGenCapacity);
            _frameGen = 1;
            _capturing = true;
        }

        internal static void GetZoneSumsForTest(int zoneId, out long inclTicks, out long exclTicks, out long calls, out int stackDepth, out long mismatches)
        {
            inclTicks = _curFrameInclTicks[zoneId] + _sumInclTicks[zoneId];
            exclTicks = _curFrameExclTicks[zoneId] + _sumExclTicks[zoneId];
            calls = _curFrameCalls[zoneId] + _sumCalls[zoneId];
            stackDepth = _stackDepth;
            mismatches = _stackMismatchCount;
        }

        public static void StartCapture(string label)
        {
            ResetCaptureStateForTest();
            _captureLabel = label;
            _captureStartWallTicks = Stopwatch.GetTimestamp();
            _startTimesOk = TryReadThreadAndProcessTimes(
                out _startThreadKernel100ns, out _startThreadUser100ns,
                out _startProcKernel100ns, out _startProcUser100ns,
                out _startThreadCycles);
            SafetyGuard.Log("RENDER_DIAG capture START: " + label);
        }

        public static string StopAndExport(string label)
        {
            _captureEndWallTicks = Stopwatch.GetTimestamp();
            _endTimesOk = TryReadThreadAndProcessTimes(
                out _endThreadKernel100ns, out _endThreadUser100ns,
                out _endProcKernel100ns, out _endProcUser100ns,
                out _endThreadCycles);
            _capturing = false;
            if (!string.IsNullOrEmpty(label)) _captureLabel = label;

            string exportDir = Path.Combine(SafetyGuard.DataDir, "exports");
            Directory.CreateDirectory(exportDir);
            string jsonPath = Path.Combine(exportDir, "renderdiag_" + _captureLabel + ".json");
            string csvPath = Path.Combine(exportDir, "renderdiag_" + _captureLabel + "_zones.csv");

            int frames = _capturedFrames;
            int sampleCount = Math.Min(frames, MaxSamples);
            double tickToMs = 1000.0 / Stopwatch.Frequency;
            double totalWallMs = (_captureEndWallTicks - _captureStartWallTicks) * tickToMs;
            double avgFrameWallMs = frames > 0 ? totalWallMs / frames : 0.0;

            double thrKernelMs = (_startTimesOk && _endTimesOk) ? ((_endThreadKernel100ns - _startThreadKernel100ns) / 10000.0) : -1.0;
            double thrUserMs = (_startTimesOk && _endTimesOk) ? ((_endThreadUser100ns - _startThreadUser100ns) / 10000.0) : -1.0;
            double thrTotalMs = (thrKernelMs >= 0.0 && thrUserMs >= 0.0) ? (thrKernelMs + thrUserMs) : -1.0;
            double procTotalMs = (_startTimesOk && _endTimesOk) ? (((_endProcKernel100ns - _startProcKernel100ns) + (_endProcUser100ns - _startProcUser100ns)) / 10000.0) : -1.0;
            double thrCpuPerFrame = (thrTotalMs >= 0.0 && frames > 0) ? (thrTotalMs / frames) : -1.0;
            double thrWaitPerFrame = (thrCpuPerFrame >= 0.0) ? (avgFrameWallMs - thrCpuPerFrame) : -1.0;
            double thrUtilPct = (thrTotalMs >= 0.0 && totalWallMs > 0.0) ? (100.0 * thrTotalMs / totalWallMs) : -1.0;
            double procCpuPerFrame = (procTotalMs >= 0.0 && frames > 0) ? (procTotalMs / frames) : -1.0;
            double cyclesPerFrame = (_startTimesOk && _endTimesOk && frames > 0 && _endThreadCycles >= _startThreadCycles)
                ? ((double)(_endThreadCycles - _startThreadCycles) / frames) : -1.0;

            float wallP50 = ComputePercentile(_frameWallSamples, sampleCount, 0.50f);
            float wallP99 = ComputePercentile(_frameWallSamples, sampleCount, 0.99f);

            // Build CSV + JSON
            StringBuilder csv = new StringBuilder(2048);
            csv.AppendLine("Zone,CallsPerFrame,InclAvgMs,ExclAvgMs,ExclP99Ms,InclMaxMs,ExclMaxMs");

            StringBuilder json = new StringBuilder(8192);
            CultureInfo ci = CultureInfo.InvariantCulture;
            json.AppendLine("{");
            json.AppendLine("  \"label\": \"" + _captureLabel + "\",");
            json.AppendLine("  \"frames\": " + frames + ",");
            json.AppendLine("  \"total_wall_ms\": " + totalWallMs.ToString("F2", ci) + ",");
            json.AppendLine("  \"avg_frame_wall_ms\": " + avgFrameWallMs.ToString("F3", ci) + ",");
            json.AppendLine("  \"p50_frame_wall_ms\": " + wallP50.ToString("F3", ci) + ",");
            json.AppendLine("  \"p99_frame_wall_ms\": " + wallP99.ToString("F3", ci) + ",");
            json.AppendLine("  \"main_thread_cpu_user_ms_frame\": " + (frames > 0 && thrUserMs >= 0 ? (thrUserMs / frames) : -1.0).ToString("F3", ci) + ",");
            json.AppendLine("  \"main_thread_cpu_kernel_ms_frame\": " + (frames > 0 && thrKernelMs >= 0 ? (thrKernelMs / frames) : -1.0).ToString("F3", ci) + ",");
            json.AppendLine("  \"main_thread_cpu_total_ms_frame\": " + thrCpuPerFrame.ToString("F3", ci) + ",");
            json.AppendLine("  \"main_thread_blocked_or_wait_ms_frame\": " + thrWaitPerFrame.ToString("F3", ci) + ",");
            json.AppendLine("  \"main_thread_cpu_util_pct\": " + thrUtilPct.ToString("F2", ci) + ",");
            json.AppendLine("  \"main_thread_cycles_frame\": " + cyclesPerFrame.ToString("F0", ci) + ",");
            json.AppendLine("  \"process_all_threads_cpu_ms_frame\": " + procCpuPerFrame.ToString("F3", ci) + ",");
            json.AppendLine("  \"stack_mismatches\": " + _stackMismatchCount + ",");
            json.AppendLine("  \"stack_overflows\": " + _stackOverflowCount + ",");

            // Frame gaps
            double gUpdLate = _cntUpdateToLate > 0 ? (_sumUpdateToLateTicks * tickToMs / _cntUpdateToLate) : 0.0;
            double gLatePre = _cntLateToPreCull > 0 ? (_sumLateToPreCullTicks * tickToMs / _cntLateToPreCull) : 0.0;
            double gPostUpd = _cntPostToUpdate > 0 ? (_sumPostToUpdateTicks * tickToMs / _cntPostToUpdate) : 0.0;
            json.AppendLine("  \"gaps_wall_ms\": {");
            json.AppendLine("    \"update_to_lateupdate\": " + gUpdLate.ToString("F3", ci) + ",");
            json.AppendLine("    \"lateupdate_end_to_precull\": " + gLatePre.ToString("F3", ci) + ",");
            json.AppendLine("    \"postrender_to_next_update\": " + gPostUpd.ToString("F3", ci));
            json.AppendLine("  },");

            // Zones
            json.AppendLine("  \"zones\": [");
            for (int z = 0; z < ZoneCount; z++)
            {
                double cpf = frames > 0 ? (double)_sumCalls[z] / frames : 0.0;
                double inclAvg = frames > 0 ? (_sumInclTicks[z] * tickToMs / frames) : 0.0;
                double exclAvg = frames > 0 ? (_sumExclTicks[z] * tickToMs / frames) : 0.0;
                double inclMax = _maxFrameInclTicks[z] * tickToMs;
                double exclMax = _maxFrameExclTicks[z] * tickToMs;
                for (int i = 0; i < sampleCount; i++) _sortScratch[i] = _zoneExclSamples[z * MaxSamples + i];
                float exclP99 = ComputePercentileInPlace(_sortScratch, sampleCount, 0.99f);

                csv.AppendLine(
                    ZoneNames[z] + "," +
                    cpf.ToString("F2", ci) + "," +
                    inclAvg.ToString("F4", ci) + "," +
                    exclAvg.ToString("F4", ci) + "," +
                    exclP99.ToString("F4", ci) + "," +
                    inclMax.ToString("F4", ci) + "," +
                    exclMax.ToString("F4", ci));

                string comma = (z < ZoneCount - 1) ? "," : "";
                json.AppendLine(
                    "    {\"zone\":\"" + ZoneNames[z] +
                    "\",\"calls_frame\":" + cpf.ToString("F2", ci) +
                    ",\"incl_avg_ms\":" + inclAvg.ToString("F4", ci) +
                    ",\"excl_avg_ms\":" + exclAvg.ToString("F4", ci) +
                    ",\"excl_p99_ms\":" + exclP99.ToString("F4", ci) +
                    ",\"incl_max_ms\":" + inclMax.ToString("F4", ci) +
                    ",\"excl_max_ms\":" + exclMax.ToString("F4", ci) + "}" + comma);
            }
            json.AppendLine("  ],");

            // Other cameras
            json.AppendLine("  \"other_cameras\": [");
            for (int i = 0; i < _otherCamCount; i++)
            {
                double avgMs = frames > 0 ? (_otherCams[i].SumTicks * tickToMs / frames) : 0.0;
                double maxMs = _otherCams[i].MaxTicks * tickToMs;
                double cpf = frames > 0 ? (double)_otherCams[i].Calls / frames : 0.0;
                string safeName = (_otherCams[i].Name ?? "unnamed").Replace("\"", "'");
                string comma = (i < _otherCamCount - 1) ? "," : "";
                json.AppendLine("    {\"name\":\"" + safeName + "\",\"calls_frame\":" + cpf.ToString("F2", ci) +
                    ",\"avg_ms_frame\":" + avgMs.ToString("F4", ci) + ",\"max_ms\":" + maxMs.ToString("F4", ci) + "}" + comma);
            }
            json.AppendLine("  ],");

            // RenderLod actual draws vs unique prefabs (instancing headroom)
            json.AppendLine("  \"render_lod_instancing_headroom\": [");
            for (int c = 0; c < LodCatCount; c++)
            {
                double draws = frames > 0 ? (double)_lodCallTotals[c] / frames : 0.0;
                double insts = frames > 0 ? (double)_lodInstTotals[c] / frames : 0.0;
                double uniq = frames > 0 ? (double)_lodUniquePrefabTotals[c] / frames : 0.0;
                double saved = draws > uniq ? (draws - uniq) : 0.0;
                string comma = (c < LodCatCount - 1) ? "," : "";
                json.AppendLine("    {\"category\":\"" + LodCatNames[c] +
                    "\",\"actual_lod_draws_frame\":" + draws.ToString("F2", ci) +
                    ",\"lod_instances_frame\":" + insts.ToString("F2", ci) +
                    ",\"unique_prefabs_frame\":" + uniq.ToString("F2", ci) +
                    ",\"theoretical_instancing_saved_draws\":" + saved.ToString("F2", ci) +
                    ",\"index_overflow_calls\":" + _lodOverflowTotals[c] + "}" + comma);
            }
            json.AppendLine("  ],");

            // DrawCallData snapshot (separating real submissions from batched saved instances)
            WriteDrawCallDataJson(json, ci);

            // UIView stats
            WriteUiViewJson(json, ci);

            // One-shot prefab readability & shader census
            WritePrefabCensusJson(json, ci);

            json.AppendLine("}");

            File.WriteAllText(csvPath, csv.ToString());
            File.WriteAllText(jsonPath, json.ToString());
            SafetyGuard.Log("RENDER_DIAG exported: " + jsonPath + " (" + frames + " frames)");
            return jsonPath;
        }

        private static void WriteDrawCallDataJson(StringBuilder json, CultureInfo ci)
        {
            int totDef = 0, totLod = 0, totOvl = 0, totBat = 0;
            json.AppendLine("  \"draw_call_data_snapshot\": {");
            json.AppendLine("    \"managers\": [");
            try
            {
                if (_renderablesField != null)
                {
                    FastList<IRenderableManager> list = _renderablesField.GetValue(null) as FastList<IRenderableManager>;
                    if (list != null)
                    {
                        for (int i = 0; i < list.m_size; i++)
                        {
                            IRenderableManager mgr = list.m_buffer[i];
                            if (mgr == null) continue;
                            DrawCallData d = mgr.GetDrawCallData();
                            totDef += d.m_defaultCalls;
                            totLod += d.m_lodCalls;
                            totOvl += d.m_overlayCalls;
                            totBat += d.m_batchedCalls;
                            int realSub = d.m_defaultCalls + d.m_lodCalls + d.m_overlayCalls;
                            string comma = (i < list.m_size - 1) ? "," : "";
                            json.AppendLine("      {\"name\":\"" + mgr.GetName() +
                                "\",\"default\":" + d.m_defaultCalls +
                                ",\"lod\":" + d.m_lodCalls +
                                ",\"overlay\":" + d.m_overlayCalls +
                                ",\"real_submissions\":" + realSub +
                                ",\"batched_saved_instances\":" + d.m_batchedCalls + "}" + comma);
                        }
                    }
                }
            }
            catch { }
            json.AppendLine("    ],");
            json.AppendLine("    \"total_default\": " + totDef + ",");
            json.AppendLine("    \"total_lod\": " + totLod + ",");
            json.AppendLine("    \"total_overlay\": " + totOvl + ",");
            json.AppendLine("    \"total_real_submissions\": " + (totDef + totLod + totOvl) + ",");
            json.AppendLine("    \"total_batched_saved_instances\": " + totBat + ",");
            json.AppendLine("    \"note\": \"m_batchedCalls represents saved instances, NOT DX11 DrawIndexed calls.\"");
            json.AppendLine("  },");
        }

        private static void WriteUiViewJson(StringBuilder json, CultureInfo ci)
        {
            int uiCalls = -1;
            int uiComps = -1;
            try
            {
                UIView view = UIView.GetAView();
                if (view != null)
                {
                    uiCalls = view.totalDrawCalls;
                    uiComps = view.renderedComponentsCount;
                }
            }
            catch { }
            json.AppendLine("  \"uiview\": {\"total_draw_calls\":" + uiCalls + ",\"rendered_components\":" + uiComps + "},");
        }

        private static void WritePrefabCensusJson(StringBuilder json, CultureInfo ci)
        {
            int propTotal = 0, propMesh = 0, propReadable = 0, propDefaultShader = 0, propDecalShader = 0;
            int treeTotal = 0, treeMesh = 0, treeReadable = 0, treeDefaultShader = 0;
            try
            {
                int pc = PrefabCollection<PropInfo>.LoadedCount();
                propTotal = pc;
                for (uint i = 0; i < pc; i++)
                {
                    PropInfo p = PrefabCollection<PropInfo>.GetLoaded(i);
                    if (p == null) continue;
                    if (p.m_mesh != null)
                    {
                        propMesh++;
                        if (p.m_mesh.isReadable) propReadable++;
                    }
                    if (p.m_material != null && p.m_material.shader != null)
                    {
                        string sn = p.m_material.shader.name ?? "";
                        if (sn == "Custom/Props/Prop/Default") propDefaultShader++;
                        else if (sn.StartsWith("Custom/Props/Decal/")) propDecalShader++;
                    }
                }
            }
            catch { }
            try
            {
                int tc = PrefabCollection<TreeInfo>.LoadedCount();
                treeTotal = tc;
                for (uint i = 0; i < tc; i++)
                {
                    TreeInfo t = PrefabCollection<TreeInfo>.GetLoaded(i);
                    if (t == null) continue;
                    if (t.m_mesh != null)
                    {
                        treeMesh++;
                        if (t.m_mesh.isReadable) treeReadable++;
                    }
                    if (t.m_material != null && t.m_material.shader != null && t.m_material.shader.name == "Custom/Trees/Default")
                        treeDefaultShader++;
                }
            }
            catch { }
            json.AppendLine("  \"prefab_census\": {");
            json.AppendLine("    \"props\": {\"loaded\":" + propTotal + ",\"with_mesh\":" + propMesh + ",\"readable_mesh\":" + propReadable + ",\"prop_default_shader\":" + propDefaultShader + ",\"decal_shader\":" + propDecalShader + "},");
            json.AppendLine("    \"trees\": {\"loaded\":" + treeTotal + ",\"with_mesh\":" + treeMesh + ",\"readable_mesh\":" + treeReadable + ",\"tree_default_shader\":" + treeDefaultShader + "}");
            json.AppendLine("  }");
        }

        private static float ComputePercentile(float[] source, int count, float q)
        {
            if (count <= 0) return 0f;
            for (int i = 0; i < count; i++) _sortScratch[i] = source[i];
            return ComputePercentileInPlace(_sortScratch, count, q);
        }

        private static float ComputePercentileInPlace(float[] buf, int count, float q)
        {
            if (count <= 0) return 0f;
            Array.Sort(buf, 0, count);
            int idx = (int)Math.Ceiling(count * q) - 1;
            if (idx < 0) idx = 0;
            if (idx >= count) idx = count - 1;
            return buf[idx];
        }

        // =====================================================================
        // Deterministic Camera Pose Save / Snap
        // =====================================================================
        public static void SaveCameraPose()
        {
            try
            {
                CameraController cc = CameraControllerRef.Get();
                if (cc == null)
                {
                    WriteDone("ERROR CameraController not found");
                    return;
                }
                CultureInfo ci = CultureInfo.InvariantCulture;
                string raw = "{\n" +
                    "  \"posX\": " + cc.m_currentPosition.x.ToString("R", ci) + ",\n" +
                    "  \"posY\": " + cc.m_currentPosition.y.ToString("R", ci) + ",\n" +
                    "  \"posZ\": " + cc.m_currentPosition.z.ToString("R", ci) + ",\n" +
                    "  \"angleX\": " + cc.m_currentAngle.x.ToString("R", ci) + ",\n" +
                    "  \"angleY\": " + cc.m_currentAngle.y.ToString("R", ci) + ",\n" +
                    "  \"size\": " + cc.m_currentSize.ToString("R", ci) + ",\n" +
                    "  \"height\": " + cc.m_currentHeight.ToString("R", ci) + "\n" +
                    "}\n";
                File.WriteAllText(CameraPosePath, raw);
                SafetyGuard.Log("RENDER_DIAG saved camera pose to " + CameraPosePath);
                WriteDone("CAMERA_SAVED " + CameraPosePath);
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("RENDER_DIAG.SaveCameraPose", ex);
            }
        }

        public static void SnapCameraPose()
        {
            try
            {
                if (!File.Exists(CameraPosePath))
                {
                    WriteDone("ERROR Camera pose file missing");
                    return;
                }
                CameraController cc = CameraControllerRef.Get();
                if (cc == null)
                {
                    WriteDone("ERROR CameraController not found");
                    return;
                }
                string raw = File.ReadAllText(CameraPosePath);
                float px = ReadJsonFloat(raw, "posX", cc.m_currentPosition.x);
                float py = ReadJsonFloat(raw, "posY", cc.m_currentPosition.y);
                float pz = ReadJsonFloat(raw, "posZ", cc.m_currentPosition.z);
                float ax = ReadJsonFloat(raw, "angleX", cc.m_currentAngle.x);
                float ay = ReadJsonFloat(raw, "angleY", cc.m_currentAngle.y);
                float sz = ReadJsonFloat(raw, "size", cc.m_currentSize);
                float ht = ReadJsonFloat(raw, "height", cc.m_currentHeight);
                Vector3 pos = new Vector3(px, py, pz);
                Vector2 ang = new Vector2(ax, ay);
                cc.ClearTarget();
                cc.m_targetPosition = pos;
                cc.m_currentPosition = pos;
                cc.m_targetAngle = ang;
                cc.m_currentAngle = ang;
                cc.m_targetSize = sz;
                cc.m_currentSize = sz;
                cc.m_targetHeight = ht;
                cc.m_currentHeight = ht;
                SafetyGuard.Log("RENDER_DIAG snapped camera pose.");
                WriteDone("CAMERA_SNAPPED");
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("RENDER_DIAG.SnapCameraPose", ex);
            }
        }

        private static float ReadJsonFloat(string json, string key, float defVal)
        {
            string token = "\"" + key + "\"";
            int idx = json.IndexOf(token, StringComparison.OrdinalIgnoreCase);
            if (idx < 0) return defVal;
            int colon = json.IndexOf(':', idx + token.Length);
            if (colon < 0) return defVal;
            int start = colon + 1;
            while (start < json.Length && (json[start] == ' ' || json[start] == '\t')) start++;
            int end = start;
            while (end < json.Length && json[end] != ',' && json[end] != '}' && json[end] != '\r' && json[end] != '\n') end++;
            float v;
            return float.TryParse(json.Substring(start, end - start).Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out v) ? v : defVal;
        }
    }
}
#endif
