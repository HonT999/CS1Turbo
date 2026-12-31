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
using CS1Turbo.Rendering;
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
            NetSegment_RenderInstance = 18,
            NetNode_RenderInstance = 19,
            NetLane_RenderInstance = 20,
            NetSegment_RenderLod = 21,
            NetNode_RenderLod = 22,
            NetManager_EndOverlay = 23,
            NetManager_RenderName = 24,
            Count = 25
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
            "Camera.main(PreCull..Post)",
            "NetSegment.RenderInstance",
            "NetNode.RenderInstance",
            "NetLane.RenderInstance",
            "NetSegment.RenderLod",
            "NetNode.RenderLod",
            "NetManager.EndOverlay",
            "NetManager.RenderName"
        };

        private const int ZoneCount = 25;
        private const int MaxDepth = 32;
        private const int MaxSamples = 4096;
        private const int MaxOtherCameras = 16;
        private const int SeenGenCapacity = 8192;
        private const int MaxSpikes = 8;

        // Pre-allocated inclusive/exclusive timing stack (main thread only)
        private static readonly int[] _stackZone = new int[MaxDepth];
        private static readonly long[] _stackStartTicks = new long[MaxDepth];
        private static readonly long[] _stackChildTicks = new long[MaxDepth];
        private static readonly bool[] _stackTrackAlloc = new bool[MaxDepth];
        private static readonly long[] _stackStartHeap = new long[MaxDepth];
        private static readonly long[] _stackChildAlloc = new long[MaxDepth];
        private static int _stackDepth = 0;

        // Per-zone allocation tracking (coarse zones only to keep GetTotalMemory overhead minimal)
        private static readonly bool[] ZoneTrackAlloc = BuildZoneTrackAllocMask();
        private static readonly long[] _curFrameInclAlloc = new long[ZoneCount];
        private static readonly long[] _curFrameExclAlloc = new long[ZoneCount];
        private static readonly long[] _sumInclAlloc = new long[ZoneCount];
        private static readonly long[] _sumExclAlloc = new long[ZoneCount];
        private static long _lastFrameHeapBytes = 0;
        private static long _totalPositiveAllocBytes = 0;
        private static long _totalRenderAllocBytes = 0;
        private static int _gcPauseFrames = 0;
        private static float _maxGcFrameMs = 0f;
        private static readonly float[] _gcPauseMs = new float[32];
        private static int _gcPauseCount = 0;

        private static bool[] BuildZoneTrackAllocMask()
        {
            bool[] mask = new bool[ZoneCount];
            mask[(int)ZoneId.RenderManager_LateUpdate] = true;
            mask[(int)ZoneId.RenderGroup_RenderCam] = true;
            mask[(int)ZoneId.RenderGroup_RenderMask] = true;
            mask[(int)ZoneId.MegaRenderGroup_Render] = true;
            mask[(int)ZoneId.BuildingManager_EndRendering] = true;
            mask[(int)ZoneId.TreeManager_BeginRendering] = true;
            mask[(int)ZoneId.TreeManager_EndRendering] = true;
            mask[(int)ZoneId.TreeManager_OnPostRender] = true;
            mask[(int)ZoneId.PropManager_EndRendering] = true;
            mask[(int)ZoneId.NetManager_EndRendering] = true;
            mask[(int)ZoneId.VehicleManager_EndRendering] = true;
            mask[(int)ZoneId.CitizenManager_EndRendering] = true;
            mask[(int)ZoneId.TerrainManager_EndRendering] = true;
            mask[(int)ZoneId.LightSystem_EndRendering] = true;
            mask[(int)ZoneId.UIView_LateUpdate] = true;
            mask[(int)ZoneId.UIView_Render] = true;
            mask[(int)ZoneId.CameraMain_Render] = true;
            mask[(int)ZoneId.NetManager_EndOverlay] = true;
            return mask;
        }

        private static long _startUiGcShaderHits;
        private static long _startUiGcEmptyRel;
        private static long _startUiGcTriReuses;
        private static long _startUiGcTriFallbacks;
        private static long _startRbpCompleted;
        private static long _startRbpDeferred;
        private static long _startRbpMegaCompleted;
        private static long _startRbpMegaDeferred;
        private static long _startRbpNewImmediate;
        private static long _startRbpTreeCollisions;
        private static long _startTatCalls;
        private static long _startTatShadow;
        private static long _startTatCam;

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

        // Top-N frame spike attribution & GC tracking (fixed pre-allocated primitive arrays, 0 hot-path alloc)
        private static readonly int[] _spikeFrameIdx = new int[MaxSpikes];
        private static readonly float[] _spikeWallMs = new float[MaxSpikes];
        private static readonly int[] _spikeGc0Delta = new int[MaxSpikes];
        private static readonly int[] _spikeGc2Delta = new int[MaxSpikes];
        private static readonly int[] _spikeTopZoneId = new int[MaxSpikes];
        private static readonly float[] _spikeTopZoneMs = new float[MaxSpikes];
        private static readonly float[] _spikeSumZonesMs = new float[MaxSpikes];
        private static int _spikeCount = 0;
        private static int _startGc0 = 0;
        private static int _startGc1 = 0;
        private static int _startGc2 = 0;
        private static int _lastFrameGc0 = 0;
        private static int _lastFrameGc2 = 0;
        private static long _startHeapBytes = 0;
        private static long _startBpcHits = 0;
        private static long _startBpcMisses = 0;
        private static long _startBpcEvictions = 0;
        private static long _startBpcMismatches = 0;
        private static long _startSscSkippedPropLod;
        private static long _startSscKeptPropLod;
        private static long _startSscSkippedCitizenLod;
        private static long _startSscKeptCitizenLod;
        private static long _startSscSkippedPropNearFlat;
        private static long _startSscKeptPropNear;
        private static long _startNlcHits;
        private static long _startNlcMisses;
        private static long _startNlcEmptySkips;
        private static long _startNlcBypasses;
        private static long _startNlcMismatches;
        private static long _startNlcEvictions;
        private static long _startNlcInvalidations;
        private static long _startNnoKept;
        private static long _startNnoCulledDist;
        private static long _startNnoCulledVp;

        // Zero-alloc NetManager sub-zone breakdown counters (primitive longs, reset per capture)
        private static long _netLaneCalls = 0;
        private static long _netLaneEmptyCalls = 0;
        private static long _netLaneWithPropsCalls = 0;
        private static long _netLanePropDefsScanned = 0;
        private static long _netNameCalls = 0;
        private static long _netNameNullData = 0;
        private static long _netNameDirtyRefreshes = 0;
        private static long _netNameNullMesh = 0;
        private static long _netNameOutsideViewport = 0;
        private static long _netNameDistLt100 = 0;
        private static long _netNameDist100_250 = 0;
        private static long _netNameDist250_450 = 0;
        private static long _netNameDist450_800 = 0;
        private static long _netNameDistGt800 = 0;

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

        // Per-OS-thread CPU snapshot (captured ONLY at StartCapture/StopAndExport; 0 allocs on hot paths)
        private struct OsThreadSample
        {
            public int ThreadId;
            public long Creation100ns;
            public long Kernel100ns;
            public long User100ns;
            public ulong Cycles;
            public bool TimesOk;
            public bool CyclesOk;
            public bool UsedWin32;
            public string State;
            public string WaitReason;
            public string StartModule;
            public string ThreadDesc;
        }

        private struct OsThreadDiff
        {
            public int ThreadId;
            public bool IsMain;
            public bool ExistedBoth;
            public bool DeltaKnown;
            public bool TidReused;
            public bool UsedWin32;
            public double KernelMs;
            public double UserMs;
            public double TotalMs;
            public ulong CyclesDelta;
            public bool CyclesOk;
            public string StateStart;
            public string StateEnd;
            public string WaitReasonEnd;
            public string StartModule;
            public string ThreadDesc;
        }

        private static readonly Dictionary<int, OsThreadSample> _startOsThreads = new Dictionary<int, OsThreadSample>();
        private static readonly Dictionary<int, OsThreadSample> _endOsThreads = new Dictionary<int, OsThreadSample>();
        private static uint _mainOsThreadId = 0;
        private static int _startOsThreadCount = 0;
        private static int _endOsThreadCount = 0;
        private static string _osThreadMethod = "none";

        // Non-persistent daytime override state (never written to save)
        private static bool _dayTimeSaved = false;
        private static uint _savedDayTimeOffsetFrames = 0;
        private static bool _savedEnableDayNight = false;

        private const uint THREAD_QUERY_INFORMATION = 0x0040;
        private const uint THREAD_QUERY_LIMITED_INFORMATION = 0x0800;
        private const uint TH32CS_SNAPTHREAD = 0x00000004;
        private const uint GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS = 0x0004;
        private const uint GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT = 0x0002;
        private const int ThreadQuerySetWin32StartAddress = 9;
        private static readonly IntPtr INVALID_HANDLE_VALUE = new IntPtr(-1);

        [StructLayout(LayoutKind.Sequential)]
        private struct THREADENTRY32
        {
            public uint dwSize;
            public uint cntUsage;
            public uint th32ThreadID;
            public uint th32OwnerProcessID;
            public int tpBasePri;
            public int tpDeltaPri;
            public uint dwFlags;
        }

        internal static string LastOsThreadMethod { get { return _osThreadMethod; } }

        // Cached RenderManager.m_renderables & NetManager private field reflection
        private static readonly FieldInfo _renderablesField = typeof(RenderManager).GetField("m_renderables", BindingFlags.Static | BindingFlags.NonPublic | BindingFlags.Public);
        private static readonly FieldInfo _roadNameAlphaField = typeof(NetManager).GetField("m_roadNameAlpha", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);
        private static readonly FieldInfo _roadNamesVisibleField = typeof(NetManager).GetField("m_roadNamesVisibleSetting", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);

        // Paths
        private static string CameraPosePath { get { return Path.Combine(SafetyGuard.DataDir, "CS1Turbo_DiagCamera.json"); } }
        private static string TriggerPath { get { return Path.Combine(SafetyGuard.DataDir, "CS1Turbo_RenderDiagTrigger.txt"); } }
        private static string DonePath { get { return Path.Combine(SafetyGuard.DataDir, "CS1Turbo_RenderDiagDone.txt"); } }

        // Win32 P/Invoke
        [DllImport("kernel32.dll")]
        private static extern IntPtr GetCurrentThread();

        [DllImport("kernel32.dll")]
        private static extern uint GetCurrentThreadId();

        [DllImport("kernel32.dll")]
        private static extern IntPtr GetCurrentProcess();

        [DllImport("kernel32.dll")]
        private static extern uint GetCurrentProcessId();

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr CreateToolhelp32Snapshot(uint dwFlags, uint th32ProcessID);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool Thread32First(IntPtr hSnapshot, ref THREADENTRY32 lpte);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool Thread32Next(IntPtr hSnapshot, ref THREADENTRY32 lpte);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr OpenThread(uint dwDesiredAccess, [MarshalAs(UnmanagedType.Bool)] bool bInheritHandle, uint dwThreadId);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool CloseHandle(IntPtr hObject);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetThreadTimes(IntPtr hThread, out long creation, out long exit, out long kernel, out long user);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetProcessTimes(IntPtr hProcess, out long creation, out long exit, out long kernel, out long user);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool QueryThreadCycleTime(IntPtr hThread, out ulong cycleTime);

        [DllImport("ntdll.dll")]
        private static extern int NtQueryInformationThread(IntPtr hThread, int threadInformationClass, out IntPtr threadInformation, int threadInformationLength, out int returnLength);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetModuleHandleExW(uint dwFlags, IntPtr lpModuleName, out IntPtr phModule);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern uint GetModuleFileNameW(IntPtr hModule, StringBuilder lpFilename, uint nSize);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetThreadDescription(IntPtr hThread, out IntPtr ppszThreadDescription);

        [DllImport("kernel32.dll")]
        private static extern IntPtr LocalFree(IntPtr hMem);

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

        private static void CaptureOsThreadSnapshot(Dictionary<int, OsThreadSample> dest, out int totalCount, out string methodUsed)
        {
            dest.Clear();
            totalCount = 0;
            int win32Hits = 0;
            int managedStateHits = 0;
            bool snapOk = false;

            // Primary path: pure Win32 Toolhelp32 + OpenThread + GetThreadTimes.
            // Unity 5.6's Mono 2.0 runtime throws NotImplementedException on Process.Threads.
            IntPtr hSnap = IntPtr.Zero;
            try
            {
                uint currentPid = GetCurrentProcessId();
                hSnap = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
                if (hSnap != IntPtr.Zero && hSnap != INVALID_HANDLE_VALUE)
                {
                    snapOk = true;
                    THREADENTRY32 te = new THREADENTRY32();
                    te.dwSize = (uint)Marshal.SizeOf(typeof(THREADENTRY32));
                    if (Thread32First(hSnap, ref te))
                    {
                        do
                        {
                            if (te.th32OwnerProcessID == currentPid)
                            {
                                totalCount++;
                                OsThreadSample sample = new OsThreadSample();
                                sample.ThreadId = unchecked((int)te.th32ThreadID);
                                sample.State = "Unknown";
                                sample.WaitReason = "";
                                sample.StartModule = "unknown";
                                sample.ThreadDesc = "";

                                IntPtr hThread = IntPtr.Zero;
                                try
                                {
                                    hThread = OpenThread(THREAD_QUERY_INFORMATION, false, te.th32ThreadID);
                                    if (hThread == IntPtr.Zero)
                                        hThread = OpenThread(THREAD_QUERY_LIMITED_INFORMATION, false, te.th32ThreadID);
                                    if (hThread != IntPtr.Zero)
                                    {
                                        long c, e, k, u;
                                        if (GetThreadTimes(hThread, out c, out e, out k, out u))
                                        {
                                            sample.Creation100ns = c;
                                            sample.Kernel100ns = k;
                                            sample.User100ns = u;
                                            sample.TimesOk = true;
                                            sample.UsedWin32 = true;
                                            win32Hits++;
                                            ulong cyc;
                                            try
                                            {
                                                if (QueryThreadCycleTime(hThread, out cyc))
                                                {
                                                    sample.Cycles = cyc;
                                                    sample.CyclesOk = true;
                                                }
                                            }
                                            catch { }
                                        }
                                        // Cold-path Win32 thread role attribution (start address module + Windows thread name)
                                        try
                                        {
                                            IntPtr startAddr = IntPtr.Zero;
                                            int retLen;
                                            int ntStatus = NtQueryInformationThread(hThread, ThreadQuerySetWin32StartAddress, out startAddr, IntPtr.Size, out retLen);
                                            if (ntStatus == 0 && startAddr != IntPtr.Zero)
                                            {
                                                IntPtr hMod;
                                                if (GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, startAddr, out hMod))
                                                {
                                                    StringBuilder modBuf = new StringBuilder(260);
                                                    uint modLen = GetModuleFileNameW(hMod, modBuf, 260);
                                                    if (modLen > 0)
                                                    {
                                                        string modFile = Path.GetFileName(modBuf.ToString());
                                                        long rva = startAddr.ToInt64() - hMod.ToInt64();
                                                        sample.StartModule = modFile + "+0x" + rva.ToString("X", CultureInfo.InvariantCulture);
                                                    }
                                                }
                                            }
                                        }
                                        catch { }
                                        try
                                        {
                                            IntPtr pDesc;
                                            int hr = GetThreadDescription(hThread, out pDesc);
                                            if (hr >= 0 && pDesc != IntPtr.Zero)
                                            {
                                                try
                                                {
                                                    string desc = Marshal.PtrToStringUni(pDesc);
                                                    if (!string.IsNullOrEmpty(desc)) sample.ThreadDesc = desc;
                                                }
                                                finally
                                                {
                                                    LocalFree(pDesc);
                                                }
                                            }
                                        }
                                        catch { }
                                    }
                                }
                                catch { }
                                finally
                                {
                                    if (hThread != IntPtr.Zero)
                                    {
                                        try { CloseHandle(hThread); } catch { }
                                    }
                                }

                                dest[sample.ThreadId] = sample;
                            }
                            te.dwSize = (uint)Marshal.SizeOf(typeof(THREADENTRY32));
                        }
                        while (Thread32Next(hSnap, ref te));
                    }
                }
            }
            catch { }
            finally
            {
                if (hSnap != IntPtr.Zero && hSnap != INVALID_HANDLE_VALUE)
                {
                    try { CloseHandle(hSnap); } catch { }
                }
            }

            // Optional enrichment only: Process.Threads throws NotImplementedException on Mono 2.0.
            // Never let managed state enrichment break Win32 Toolhelp32 tracking.
            if (totalCount > 0)
            {
                Process proc = null;
                try
                {
                    proc = Process.GetCurrentProcess();
                    ProcessThreadCollection threads = proc.Threads;
                    int count = threads.Count;
                    for (int i = 0; i < count; i++)
                    {
                        ProcessThread pt = null;
                        try { pt = threads[i]; }
                        catch { continue; }
                        if (pt == null) continue;

                        int tid;
                        try { tid = pt.Id; }
                        catch { continue; }

                        OsThreadSample sample;
                        if (!dest.TryGetValue(tid, out sample)) continue;

                        try
                        {
                            System.Diagnostics.ThreadState st = pt.ThreadState;
                            sample.State = st.ToString();
                            if (st == System.Diagnostics.ThreadState.Wait)
                            {
                                try { sample.WaitReason = pt.WaitReason.ToString(); }
                                catch { sample.WaitReason = ""; }
                            }
                            dest[tid] = sample;
                            managedStateHits++;
                        }
                        catch { }
                    }
                }
                catch { }
                finally
                {
                    if (proc != null)
                    {
                        try { proc.Dispose(); } catch { }
                    }
                }
            }

            if (win32Hits > 0 && managedStateHits > 0) methodUsed = "Toolhelp32+GetThreadTimes+ManagedState";
            else if (win32Hits > 0) methodUsed = "Toolhelp32+GetThreadTimes";
            else if (snapOk && totalCount > 0) methodUsed = "Toolhelp32";
            else methodUsed = "unavailable";
        }

        private static List<OsThreadDiff> ComputeOsThreadDiffs()
        {
            List<OsThreadDiff> diffs = new List<OsThreadDiff>(_endOsThreads.Count);
            int mainTid = unchecked((int)_mainOsThreadId);
            foreach (KeyValuePair<int, OsThreadSample> kv in _endOsThreads)
            {
                OsThreadSample endS = kv.Value;
                OsThreadSample startS;
                bool existedBoth = _startOsThreads.TryGetValue(kv.Key, out startS);
                OsThreadDiff d = new OsThreadDiff();
                d.ThreadId = kv.Key;
                d.IsMain = (kv.Key == mainTid);
                d.ExistedBoth = existedBoth;
                d.UsedWin32 = endS.UsedWin32;
                d.StateStart = existedBoth ? startS.State : "Spawned";
                d.StateEnd = endS.State;
                d.WaitReasonEnd = endS.WaitReason;
                d.StartModule = !string.IsNullOrEmpty(endS.StartModule) ? endS.StartModule : "unknown";
                d.ThreadDesc = endS.ThreadDesc ?? "";
                if (endS.TimesOk)
                {
                    if (existedBoth && startS.TimesOk)
                    {
                        if (endS.UsedWin32 && startS.UsedWin32 && endS.Creation100ns != startS.Creation100ns)
                        {
                            d.TidReused = true;
                        }
                        else
                        {
                            long dk = endS.Kernel100ns - startS.Kernel100ns;
                            long du = endS.User100ns - startS.User100ns;
                            if (dk >= 0L && du >= 0L)
                            {
                                d.KernelMs = dk / 10000.0;
                                d.UserMs = du / 10000.0;
                                d.TotalMs = (dk + du) / 10000.0;
                                d.DeltaKnown = true;
                            }
                            if (endS.CyclesOk && startS.CyclesOk && endS.Cycles >= startS.Cycles)
                            {
                                d.CyclesDelta = endS.Cycles - startS.Cycles;
                                d.CyclesOk = true;
                            }
                        }
                    }
                    else if (!existedBoth)
                    {
                        // Thread spawned during capture: its entire lifetime CPU occurred within the window.
                        d.KernelMs = endS.Kernel100ns / 10000.0;
                        d.UserMs = endS.User100ns / 10000.0;
                        d.TotalMs = (endS.Kernel100ns + endS.User100ns) / 10000.0;
                        d.DeltaKnown = true;
                        if (endS.CyclesOk)
                        {
                            d.CyclesDelta = endS.Cycles;
                            d.CyclesOk = true;
                        }
                    }
                }
                diffs.Add(d);
            }
            diffs.Sort(delegate(OsThreadDiff a, OsThreadDiff b)
            {
                if (a.DeltaKnown != b.DeltaKnown) return a.DeltaKnown ? -1 : 1;
                if (b.TotalMs > a.TotalMs) return 1;
                if (b.TotalMs < a.TotalMs) return -1;
                return a.ThreadId.CompareTo(b.ThreadId);
            });
            return diffs;
        }

        internal static bool CaptureOsThreadDiffForTest(out int threadCount, out double topTotalMs, out int mainThreadId)
        {
            threadCount = 0;
            topTotalMs = -1.0;
            mainThreadId = unchecked((int)GetCurrentThreadId());
            _mainOsThreadId = unchecked((uint)mainThreadId);
            string m1, m2;
            CaptureOsThreadSnapshot(_startOsThreads, out _startOsThreadCount, out m1);
            double x = 0.0;
            long targetTicks = Stopwatch.GetTimestamp() + (long)(Stopwatch.Frequency * 0.03);
            while (Stopwatch.GetTimestamp() < targetTicks)
            {
                for (int i = 0; i < 10000; i++) x += Math.Sqrt(i);
            }
            CaptureOsThreadSnapshot(_endOsThreads, out _endOsThreadCount, out m2);
            _osThreadMethod = m2;
            List<OsThreadDiff> diffs = ComputeOsThreadDiffs();
            threadCount = diffs.Count;
            if (threadCount > 0 && diffs[0].DeltaKnown) topTotalMs = diffs[0].TotalMs;
            return threadCount > 0 && x > 0.0 && m2 != "unavailable";
        }

        internal static bool CaptureOsThreadAttributionForTest(out string mainStartModule, out int resolvedCount, out int totalCount)
        {
            mainStartModule = "unknown";
            resolvedCount = 0;
            totalCount = 0;
            uint myTid = GetCurrentThreadId();
            string m;
            CaptureOsThreadSnapshot(_endOsThreads, out totalCount, out m);
            foreach (KeyValuePair<int, OsThreadSample> kv in _endOsThreads)
            {
                string sm = kv.Value.StartModule;
                if (!string.IsNullOrEmpty(sm) && sm != "unknown") resolvedCount++;
                if (unchecked((uint)kv.Key) == myTid && !string.IsNullOrEmpty(sm)) mainStartModule = sm;
            }
            return resolvedCount > 0 && mainStartModule != "unknown";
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
            }, "Pre_BuildingProps", "Fin_BuildingProps", Priority.First);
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
            PatchZone(harmony, typeof(NetSegment), "RenderInstance", new Type[]
            {
                typeof(RenderManager.CameraInfo),
                typeof(ushort),
                typeof(int),
                typeof(NetInfo),
                typeof(RenderManager.Instance).MakeByRefType()
            }, "Pre_NetSeg", "Fin_NetSeg");
            PatchZone(harmony, typeof(NetNode), "RenderInstance", new Type[]
            {
                typeof(RenderManager.CameraInfo),
                typeof(ushort),
                typeof(NetInfo),
                typeof(int),
                typeof(NetNode.FlagsLong),
                typeof(uint).MakeByRefType(),
                typeof(RenderManager.Instance).MakeByRefType()
            }, "Pre_NetNode", "Fin_NetNode");
            PatchZone(harmony, typeof(NetLane), "RenderInstance", new Type[]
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
            }, "Pre_NetLane", "Fin_NetLane", Priority.First);
            PatchZone(harmony, typeof(NetSegment), "RenderLod", new Type[]
            {
                typeof(RenderManager.CameraInfo),
                typeof(NetInfo.LodValue)
            }, "Pre_NetSegLod", "Fin_NetSegLod");
            PatchZone(harmony, typeof(NetNode), "RenderLod", new Type[]
            {
                typeof(RenderManager.CameraInfo),
                typeof(NetInfo.LodValue)
            }, "Pre_NetNodeLod", "Fin_NetNodeLod");
            PatchZone(harmony, typeof(NetManager), "EndOverlayImpl", new Type[] { typeof(RenderManager.CameraInfo) },
                "Pre_NetOverlay", "Fin_NetOverlay");
            PatchZone(harmony, typeof(NetManager), "RenderName", new Type[]
            {
                typeof(RenderManager.CameraInfo),
                typeof(RenderManager.Instance).MakeByRefType()
            }, "Pre_NetRenderName", "Fin_NetRenderName", Priority.First);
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

            SafetyGuard.Log("RENDER_DIAG: Deep rendering profiler patches installed (24 zones + 5 RenderLod counters).");
        }

        private static void PatchZone(Harmony harmony, Type targetType, string methodName, Type[] paramTypes, string prefixName, string finalizerName)
        {
            PatchZone(harmony, targetType, methodName, paramTypes, prefixName, finalizerName, Priority.Normal);
        }

        private static void PatchZone(Harmony harmony, Type targetType, string methodName, Type[] paramTypes, string prefixName, string finalizerName, int prefixPriority)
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
                HarmonyMethod preHm = new HarmonyMethod(pre);
                preHm.priority = prefixPriority;
                harmony.Patch(target, preHm, null, null, new HarmonyMethod(fin));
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
            RestoreDayTime();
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
            if (ZoneTrackAlloc[zoneId])
            {
                _stackTrackAlloc[d] = true;
                _stackStartHeap[d] = GC.GetTotalMemory(false);
                _stackChildAlloc[d] = 0L;
            }
            else
            {
                _stackTrackAlloc[d] = false;
            }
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
            if (_stackTrackAlloc[topIdx])
            {
                long curHeap = GC.GetTotalMemory(false);
                long alloc = curHeap - _stackStartHeap[topIdx];
                if (alloc < 0L) alloc = 0L;
                long childAlloc = _stackChildAlloc[topIdx];
                long exclAlloc = alloc > childAlloc ? (alloc - childAlloc) : 0L;
                _curFrameInclAlloc[zoneId] += alloc;
                _curFrameExclAlloc[zoneId] += exclAlloc;
                for (int p = topIdx - 1; p >= 0; p--)
                {
                    if (_stackTrackAlloc[p])
                    {
                        _stackChildAlloc[p] += alloc;
                        break;
                    }
                }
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

        private static void Pre_NetSeg() { EnterZone((int)ZoneId.NetSegment_RenderInstance); }
        private static Exception Fin_NetSeg(Exception __exception) { ExitZone((int)ZoneId.NetSegment_RenderInstance); return __exception; }

        private static void Pre_NetNode() { EnterZone((int)ZoneId.NetNode_RenderInstance); }
        private static Exception Fin_NetNode(Exception __exception) { ExitZone((int)ZoneId.NetNode_RenderInstance); return __exception; }

        private static void Pre_NetSegLod() { EnterZone((int)ZoneId.NetSegment_RenderLod); }
        private static Exception Fin_NetSegLod(Exception __exception) { ExitZone((int)ZoneId.NetSegment_RenderLod); return __exception; }

        private static void Pre_NetNodeLod() { EnterZone((int)ZoneId.NetNode_RenderLod); }
        private static Exception Fin_NetNodeLod(Exception __exception) { ExitZone((int)ZoneId.NetNode_RenderLod); return __exception; }

        private static void Pre_NetOverlay() { EnterZone((int)ZoneId.NetManager_EndOverlay); }
        private static Exception Fin_NetOverlay(Exception __exception) { ExitZone((int)ZoneId.NetManager_EndOverlay); return __exception; }

        private static void Pre_NetLane(NetInfo.Lane laneInfo)
        {
            EnterZone((int)ZoneId.NetLane_RenderInstance);
            if (_capturing && Thread.CurrentThread.ManagedThreadId == _mainThreadId)
            {
                _netLaneCalls++;
                NetLaneProps lp = (laneInfo != null) ? laneInfo.m_laneProps : null;
                NetLaneProps.Prop[] arr = !ReferenceEquals(lp, null) ? lp.m_props : null;
                if (arr == null || arr.Length == 0)
                {
                    _netLaneEmptyCalls++;
                }
                else
                {
                    _netLaneWithPropsCalls++;
                    _netLanePropDefsScanned += arr.Length;
                }
            }
        }
        private static Exception Fin_NetLane(Exception __exception) { ExitZone((int)ZoneId.NetLane_RenderInstance); return __exception; }

        private static void Pre_NetRenderName(RenderManager.CameraInfo cameraInfo, ref RenderManager.Instance instanceData)
        {
            EnterZone((int)ZoneId.NetManager_RenderName);
            if (_capturing && Thread.CurrentThread.ManagedThreadId == _mainThreadId)
            {
                _netNameCalls++;
                InstanceManager.NameData nd = instanceData.m_nameData;
                if (nd == null)
                {
                    _netNameNullData++;
                }
                else
                {
                    if (nd.m_dirty) _netNameDirtyRefreshes++;
                    if (nd.m_mesh == null)
                    {
                        _netNameNullMesh++;
                    }
                    else if (cameraInfo != null)
                    {
                        float dx = instanceData.m_position.x - cameraInfo.m_position.x;
                        float dy = instanceData.m_position.y - cameraInfo.m_position.y;
                        float dz = instanceData.m_position.z - cameraInfo.m_position.z;
                        float sqr = dx * dx + dy * dy + dz * dz;
                        if (sqr < 10000f) _netNameDistLt100++;
                        else if (sqr < 62500f) _netNameDist100_250++;
                        else if (sqr < 202500f) _netNameDist250_450++;
                        else if (sqr < 640000f) _netNameDist450_800++;
                        else _netNameDistGt800++;

                        Camera cam = cameraInfo.m_camera;
                        if (cam != null)
                        {
                            Vector3 vp = cam.WorldToViewportPoint(instanceData.m_position);
                            if (vp.z <= 0f || vp.x < -0.15f || vp.x > 1.15f || vp.y < -0.15f || vp.y > 1.15f)
                                _netNameOutsideViewport++;
                        }
                    }
                }
            }
        }
        private static Exception Fin_NetRenderName(Exception __exception) { ExitZone((int)ZoneId.NetManager_RenderName); return __exception; }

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
                int curGc0 = GC.CollectionCount(0);
                int curGc2 = GC.CollectionCount(2);
                int dGc0 = curGc0 - _lastFrameGc0;
                int dGc2 = curGc2 - _lastFrameGc2;
                if (dGc0 < 0) dGc0 = 0;
                if (dGc2 < 0) dGc2 = 0;
                _lastFrameGc0 = curGc0;
                _lastFrameGc2 = curGc2;

                long curHeap = GC.GetTotalMemory(false);
                if (curHeap > _lastFrameHeapBytes && _lastFrameHeapBytes > 0L)
                    _totalPositiveAllocBytes += (curHeap - _lastFrameHeapBytes);
                _lastFrameHeapBytes = curHeap;

                int sampleIdx = _capturedFrames;
                double tickToMs = 1000.0 / Stopwatch.Frequency;
                float wallMs = (float)((now - _curFrameStartTicks) * tickToMs);
                if (dGc0 > 0 || dGc2 > 0)
                {
                    _gcPauseFrames++;
                    if (wallMs > _maxGcFrameMs) _maxGcFrameMs = wallMs;
                    if (_gcPauseCount < _gcPauseMs.Length)
                    {
                        _gcPauseMs[_gcPauseCount] = wallMs;
                        _gcPauseCount++;
                    }
                }
                if (sampleIdx < MaxSamples)
                {
                    _frameWallSamples[sampleIdx] = wallMs;
                }
                long frameSumExclTicks = 0;
                int bestZone = -1;
                long bestZoneTicks = 0;
                for (int z = 0; z < ZoneCount; z++)
                {
                    long incl = _curFrameInclTicks[z];
                    long excl = _curFrameExclTicks[z];
                    _sumInclTicks[z] += incl;
                    _sumExclTicks[z] += excl;
                    _sumCalls[z] += _curFrameCalls[z];
                    if (ZoneTrackAlloc[z])
                    {
                        long inclA = _curFrameInclAlloc[z];
                        long exclA = _curFrameExclAlloc[z];
                        _sumInclAlloc[z] += inclA;
                        _sumExclAlloc[z] += exclA;
                        _totalRenderAllocBytes += exclA;
                    }
                    if (incl > _maxFrameInclTicks[z]) _maxFrameInclTicks[z] = incl;
                    if (excl > _maxFrameExclTicks[z]) _maxFrameExclTicks[z] = excl;
                    frameSumExclTicks += excl;
                    if (excl > bestZoneTicks)
                    {
                        bestZoneTicks = excl;
                        bestZone = z;
                    }
                    if (sampleIdx < MaxSamples)
                    {
                        _zoneExclSamples[z * MaxSamples + sampleIdx] = (float)(excl * tickToMs);
                    }
                }
                RecordFrameSpikeIfTop(sampleIdx, wallMs, dGc0, dGc2, bestZone, (float)(bestZoneTicks * tickToMs), (float)(frameSumExclTicks * tickToMs));
                _capturedFrames++;
                Array.Clear(_curFrameInclTicks, 0, ZoneCount);
                Array.Clear(_curFrameExclTicks, 0, ZoneCount);
                Array.Clear(_curFrameCalls, 0, ZoneCount);
                Array.Clear(_curFrameInclAlloc, 0, ZoneCount);
                Array.Clear(_curFrameExclAlloc, 0, ZoneCount);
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
                else if (cmd.StartsWith("SAVE_CAMERA "))
                {
                    string rawPath = cmd.Substring(12).Trim().Trim('"');
                    SaveCameraPose(rawPath);
                }
                else if (cmd == "SNAP_CAMERA")
                {
                    SnapCameraPose();
                }
                else if (cmd.StartsWith("SNAP_CAMERA "))
                {
                    string rawPath = cmd.Substring(12).Trim().Trim('"');
                    SnapCameraPose(rawPath);
                }
                else if (cmd == "GET_SIM_STATE" || cmd == "READ_SIM")
                {
                    if (!SimulationManager.exists) WriteDone("ERROR SimulationManager unavailable");
                    else
                    {
                        SimulationManager sm = SimulationManager.instance;
                        WriteDone("SIM_STATE PAUSED=" + ((sm.SimulationPaused || sm.ForcedSimulationPaused) ? "1" : "0") +
                            " SPEED=" + sm.SelectedSimulationSpeed.ToString(CultureInfo.InvariantCulture) +
                            " FRAME=" + sm.m_currentFrameIndex.ToString(CultureInfo.InvariantCulture));
                    }
                }
                else if (cmd.StartsWith("SET_SPEED "))
                {
                    int speed;
                    if (!SimulationManager.exists) WriteDone("ERROR SimulationManager unavailable");
                    else if (!int.TryParse(cmd.Substring(10).Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out speed) ||
                        speed < 1 || speed > 3) WriteDone("ERROR SET_SPEED expected 1, 2 or 3");
                    else
                    {
                        SimulationManager.instance.SelectedSimulationSpeed = speed;
                        WriteDone("SET_SPEED " + speed.ToString(CultureInfo.InvariantCulture));
                    }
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
                else if (cmd.StartsWith("SET_DAYTIME "))
                {
                    string arg = cmd.Substring(12).Trim();
                    float hour;
                    if (float.TryParse(arg, NumberStyles.Float, CultureInfo.InvariantCulture, out hour))
                    {
                        SetDayTime(hour);
                    }
                    else
                    {
                        WriteDone("ERROR Invalid SET_DAYTIME hour: " + arg);
                    }
                }
                else if (cmd == "RESTORE_DAYTIME")
                {
                    RestoreDayTime();
                    WriteDone("DAYTIME_RESTORED");
                }
                else if (cmd.StartsWith("CAPTURE_PNG "))
                {
                    string rawPath = cmd.Substring(12).Trim().Trim('"');
                    CaptureScreenshotPng(rawPath);
                }
                else if (cmd.StartsWith("SET_OPT "))
                {
                    ApplySetOptCommand(cmd.Substring(8).Trim());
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
                WriteDone("ERROR " + ex.Message);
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
            Array.Clear(_spikeFrameIdx, 0, MaxSpikes);
            Array.Clear(_spikeWallMs, 0, MaxSpikes);
            Array.Clear(_spikeGc0Delta, 0, MaxSpikes);
            Array.Clear(_spikeGc2Delta, 0, MaxSpikes);
            Array.Clear(_spikeTopZoneId, 0, MaxSpikes);
            Array.Clear(_spikeTopZoneMs, 0, MaxSpikes);
            Array.Clear(_spikeSumZonesMs, 0, MaxSpikes);
            _spikeCount = 0;
            _startGc0 = GC.CollectionCount(0);
            _startGc1 = GC.CollectionCount(1);
            _startGc2 = GC.CollectionCount(2);
            _lastFrameGc0 = _startGc0;
            _lastFrameGc2 = _startGc2;
            _startHeapBytes = GC.GetTotalMemory(false);
            _lastFrameHeapBytes = _startHeapBytes;
            _totalPositiveAllocBytes = 0;
            _totalRenderAllocBytes = 0;
            _gcPauseFrames = 0;
            _maxGcFrameMs = 0f;
            _gcPauseCount = 0;
            Array.Clear(_stackTrackAlloc, 0, MaxDepth);
            Array.Clear(_stackStartHeap, 0, MaxDepth);
            Array.Clear(_stackChildAlloc, 0, MaxDepth);
            Array.Clear(_curFrameInclAlloc, 0, ZoneCount);
            Array.Clear(_curFrameExclAlloc, 0, ZoneCount);
            Array.Clear(_sumInclAlloc, 0, ZoneCount);
            Array.Clear(_sumExclAlloc, 0, ZoneCount);
            Array.Clear(_gcPauseMs, 0, _gcPauseMs.Length);
            bool ugEn, ugPat, ugRep, ugZero;
            UiGcOptimizer.GetStatsSnapshot(out ugEn, out ugPat, out ugRep, out ugZero,
                out _startUiGcShaderHits, out _startUiGcEmptyRel, out _startUiGcTriReuses, out _startUiGcTriFallbacks);
            bool rbpEn, rbpPat, rbpTrip;
            float rbpBudget;
            double rbpMaxMs, rbpTotalMs;
            int rbpErrs;
            string rbpStatus;
            RenderGroupRebuildPacer.ResetMaxRebuildWindow();
            RenderGroupRebuildPacer.GetStatsSnapshot(
                out rbpEn, out rbpPat, out rbpTrip, out rbpBudget,
                out _startRbpCompleted, out _startRbpDeferred,
                out _startRbpMegaCompleted, out _startRbpMegaDeferred,
                out _startRbpNewImmediate, out _startRbpTreeCollisions,
                out rbpMaxMs, out rbpTotalMs, out rbpErrs, out rbpStatus);
            bool tatEn, tatPat, tatZero;
            TreeAtlasThrottle.GetStatsSnapshot(
                out tatEn, out tatPat, out tatZero,
                out _startTatCalls, out _startTatShadow, out _startTatCam);
            _startBpcHits = BuildingPropsCache.CacheHits;
            _startBpcMisses = BuildingPropsCache.CacheMisses;
            _startBpcEvictions = BuildingPropsCache.Evictions;
            _startBpcMismatches = BuildingPropsCache.FingerprintMismatches;
            _startSscSkippedPropLod = SelectiveShadowCaster.SkippedPropLod;
            _startSscKeptPropLod = SelectiveShadowCaster.KeptPropLod;
            _startSscSkippedCitizenLod = SelectiveShadowCaster.SkippedCitizenLod;
            _startSscKeptCitizenLod = SelectiveShadowCaster.KeptCitizenLod;
            _startSscSkippedPropNearFlat = SelectiveShadowCaster.SkippedPropNearFlat;
            _startSscKeptPropNear = SelectiveShadowCaster.KeptPropNear;
            _startNlcHits = NetLaneCache.CacheHits;
            _startNlcMisses = NetLaneCache.CacheMisses;
            _startNlcEmptySkips = NetLaneCache.EmptySkips;
            _startNlcBypasses = NetLaneCache.Bypasses;
            _startNlcMismatches = NetLaneCache.FingerprintMismatches;
            _startNlcEvictions = NetLaneCache.Evictions;
            _startNlcInvalidations = NetLaneCache.Invalidations;
            _startNnoKept = NetNameOverlayCull.KeptCount;
            _startNnoCulledDist = NetNameOverlayCull.CulledDistanceCount;
            _startNnoCulledVp = NetNameOverlayCull.CulledViewportCount;
            _netLaneCalls = 0;
            _netLaneEmptyCalls = 0;
            _netLaneWithPropsCalls = 0;
            _netLanePropDefsScanned = 0;
            _netNameCalls = 0;
            _netNameNullData = 0;
            _netNameDirtyRefreshes = 0;
            _netNameNullMesh = 0;
            _netNameOutsideViewport = 0;
            _netNameDistLt100 = 0;
            _netNameDist100_250 = 0;
            _netNameDist250_450 = 0;
            _netNameDist450_800 = 0;
            _netNameDistGt800 = 0;
            _capturing = true;
        }

        // Zero-alloc fixed top-8 frame spike tracker (descending by wallMs)
        private static void RecordFrameSpikeIfTop(int frameIdx, float wallMs, int dGc0, int dGc2, int topZoneId, float topZoneMs, float sumZonesMs)
        {
            if (wallMs <= 0f) return;
            int count = _spikeCount;
            if (count == MaxSpikes && wallMs <= _spikeWallMs[MaxSpikes - 1]) return;

            int insertAt = count < MaxSpikes ? count : (MaxSpikes - 1);
            while (insertAt > 0 && wallMs > _spikeWallMs[insertAt - 1])
            {
                _spikeFrameIdx[insertAt] = _spikeFrameIdx[insertAt - 1];
                _spikeWallMs[insertAt] = _spikeWallMs[insertAt - 1];
                _spikeGc0Delta[insertAt] = _spikeGc0Delta[insertAt - 1];
                _spikeGc2Delta[insertAt] = _spikeGc2Delta[insertAt - 1];
                _spikeTopZoneId[insertAt] = _spikeTopZoneId[insertAt - 1];
                _spikeTopZoneMs[insertAt] = _spikeTopZoneMs[insertAt - 1];
                _spikeSumZonesMs[insertAt] = _spikeSumZonesMs[insertAt - 1];
                insertAt--;
            }
            _spikeFrameIdx[insertAt] = frameIdx;
            _spikeWallMs[insertAt] = wallMs;
            _spikeGc0Delta[insertAt] = dGc0;
            _spikeGc2Delta[insertAt] = dGc2;
            _spikeTopZoneId[insertAt] = topZoneId;
            _spikeTopZoneMs[insertAt] = topZoneMs;
            _spikeSumZonesMs[insertAt] = sumZonesMs;
            if (count < MaxSpikes) _spikeCount = count + 1;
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
            try { _mainOsThreadId = GetCurrentThreadId(); } catch { _mainOsThreadId = 0; }
            _startTimesOk = TryReadThreadAndProcessTimes(
                out _startThreadKernel100ns, out _startThreadUser100ns,
                out _startProcKernel100ns, out _startProcUser100ns,
                out _startThreadCycles);
            string startMethod;
            CaptureOsThreadSnapshot(_startOsThreads, out _startOsThreadCount, out startMethod);
            SafetyGuard.Log("RENDER_DIAG capture START: " + label + " (os_threads=" + _startOsThreadCount + ", method=" + startMethod + ")");
        }

        public static string StopAndExport(string label)
        {
            _captureEndWallTicks = Stopwatch.GetTimestamp();
            _endTimesOk = TryReadThreadAndProcessTimes(
                out _endThreadKernel100ns, out _endThreadUser100ns,
                out _endProcKernel100ns, out _endProcUser100ns,
                out _endThreadCycles);
            string endMethod;
            CaptureOsThreadSnapshot(_endOsThreads, out _endOsThreadCount, out endMethod);
            _osThreadMethod = endMethod;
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
            WriteOsThreadsJson(json, ci, frames, totalWallMs, procCpuPerFrame);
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

            // NetManager sub-zone call & street-name distance/viewport breakdown
            WriteNetManagerDetailJson(json, ci, frames);

            // GC collections, top-8 frame spikes, and BuildingPropsCache counters
            WriteGcAndSpikesJson(json, ci);
            WriteBuildingPropsCacheJson(json, ci);

            // Opt-in GPU Tree Instancer snapshot (0 hot-path allocs)
            WriteTreeInstancerJson(json, ci);
            json.AppendLine(",");
            WriteVehicleLodInstancerJson(json, ci);
            json.AppendLine(",");
            WriteBuildingLodInstancerJson(json, ci);
            json.AppendLine(",");
            WriteBuildingDuplicateLodCullJson(json, ci);
            json.AppendLine(",");
            WriteAllocDiagnosticsJson(json, ci, frames, totalWallMs);
            json.AppendLine(",");
            WriteUiGcOptimizerJson(json, ci);
            json.AppendLine(",");
            WriteRebuildPacerJson(json, ci);
            json.AppendLine(",");
            WriteTreeAtlasThrottleJson(json, ci);
            json.AppendLine(",");
            WriteRenderLoopAndPoolJson(json, ci);
            json.AppendLine(",");
            json.AppendLine("  \"max_queued_frames\": " + QualitySettings.maxQueuedFrames + ",");
            WriteNetOptJson(json, ci);
            WriteSelectiveShadowCasterJson(json, ci);

            json.AppendLine("}");

            File.WriteAllText(csvPath, csv.ToString());
            File.WriteAllText(jsonPath, json.ToString());
            SafetyGuard.Log("RENDER_DIAG exported: " + jsonPath + " (" + frames + " frames)");
            return jsonPath;
        }

        private static void WriteOsThreadsJson(StringBuilder json, CultureInfo ci, int frames, double totalWallMs, double procCpuPerFrame)
        {
            List<OsThreadDiff> diffs = ComputeOsThreadDiffs();
            double sumAllMs = 0.0;
            double sumNonMainMs = 0.0;
            double topNonMainMs = 0.0;
            int topNonMainTid = -1;
            int tidReusedCount = 0;
            for (int i = 0; i < diffs.Count; i++)
            {
                if (diffs[i].TidReused) tidReusedCount++;
                if (!diffs[i].DeltaKnown) continue;
                sumAllMs += diffs[i].TotalMs;
                if (!diffs[i].IsMain)
                {
                    sumNonMainMs += diffs[i].TotalMs;
                    if (diffs[i].TotalMs > topNonMainMs)
                    {
                        topNonMainMs = diffs[i].TotalMs;
                        topNonMainTid = diffs[i].ThreadId;
                    }
                }
            }
            double nonMainPerFrame = frames > 0 ? (sumNonMainMs / frames) : -1.0;
            double topNonMainPerFrame = frames > 0 ? (topNonMainMs / frames) : -1.0;
            double sumAllPerFrame = frames > 0 ? (sumAllMs / frames) : -1.0;
            double unaccountedShortLived = (procCpuPerFrame >= 0.0 && sumAllPerFrame >= 0.0) ? (procCpuPerFrame - sumAllPerFrame) : -1.0;

            json.AppendLine("  \"os_threads_summary\": {");
            json.AppendLine("    \"method\": \"" + _osThreadMethod + "\",");
            json.AppendLine("    \"main_os_thread_id\": " + _mainOsThreadId + ",");
            json.AppendLine("    \"thread_count_start\": " + _startOsThreadCount + ",");
            json.AppendLine("    \"thread_count_end\": " + _endOsThreadCount + ",");
            json.AppendLine("    \"tracked_threads_end\": " + diffs.Count + ",");
            json.AppendLine("    \"tid_reused_count\": " + tidReusedCount + ",");
            json.AppendLine("    \"sum_tracked_cpu_ms_frame\": " + sumAllPerFrame.ToString("F3", ci) + ",");
            json.AppendLine("    \"unaccounted_short_lived_cpu_ms_frame\": " + unaccountedShortLived.ToString("F3", ci) + ",");
            json.AppendLine("    \"non_main_cpu_ms_frame\": " + nonMainPerFrame.ToString("F3", ci) + ",");
            json.AppendLine("    \"top_non_main_thread_id\": " + topNonMainTid + ",");
            json.AppendLine("    \"top_non_main_cpu_ms_frame\": " + topNonMainPerFrame.ToString("F3", ci) + ",");
            json.AppendLine("    \"note\": \"Per-OS-thread delta between capture start and end (0 hot-path alloc). Non-main CPU is NOT attributed solely to Unity RenderThread.\"");
            json.AppendLine("  },");

            int emit = Math.Min(diffs.Count, 16);
            json.AppendLine("  \"os_threads_top\": [");
            for (int i = 0; i < emit; i++)
            {
                OsThreadDiff d = diffs[i];
                double msFrame = (frames > 0 && d.DeltaKnown) ? (d.TotalMs / frames) : -1.0;
                double pctWall = (totalWallMs > 0.0 && d.DeltaKnown) ? (100.0 * d.TotalMs / totalWallMs) : -1.0;
                double cycFrame = (frames > 0 && d.CyclesOk) ? ((double)d.CyclesDelta / frames) : -1.0;
                string safeStateStart = (d.StateStart ?? "Unknown").Replace("\"", "'");
                string safeStateEnd = (d.StateEnd ?? "Unknown").Replace("\"", "'");
                string safeWait = (d.WaitReasonEnd ?? "").Replace("\"", "'");
                string safeMod = SanitizeJsonStr(d.StartModule ?? "unknown");
                string safeDesc = SanitizeJsonStr(d.ThreadDesc ?? "");
                string comma = (i < emit - 1) ? "," : "";
                json.AppendLine(
                    "    {\"tid\":" + d.ThreadId +
                    ",\"is_main\":" + (d.IsMain ? "true" : "false") +
                    ",\"existed_both\":" + (d.ExistedBoth ? "true" : "false") +
                    ",\"tid_reused\":" + (d.TidReused ? "true" : "false") +
                    ",\"delta_known\":" + (d.DeltaKnown ? "true" : "false") +
                    ",\"user_ms\":" + (d.DeltaKnown ? d.UserMs : -1.0).ToString("F3", ci) +
                    ",\"kernel_ms\":" + (d.DeltaKnown ? d.KernelMs : -1.0).ToString("F3", ci) +
                    ",\"total_ms\":" + (d.DeltaKnown ? d.TotalMs : -1.0).ToString("F3", ci) +
                    ",\"cpu_ms_frame\":" + msFrame.ToString("F3", ci) +
                    ",\"cycles_frame\":" + cycFrame.ToString("F0", ci) +
                    ",\"pct_of_wall\":" + pctWall.ToString("F2", ci) +
                    ",\"state_start\":\"" + safeStateStart +
                    "\",\"state_end\":\"" + safeStateEnd +
                    "\",\"wait_reason_end\":\"" + safeWait +
                    "\",\"start_module\":\"" + safeMod +
                    "\",\"thread_desc\":\"" + safeDesc + "\"}" + comma);
            }
            json.AppendLine("  ],");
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
            int bLoaded = 0, bLodMesh = 0, bLodComb = 0, bDiffShader = 0, bHeight = 0, bWater = 0;
            Dictionary<string, int> bShaders = new Dictionary<string, int>();
            try
            {
                int bc = PrefabCollection<BuildingInfo>.LoadedCount();
                bLoaded = bc;
                for (uint i = 0; i < bc; i++)
                {
                    BuildingInfo b = PrefabCollection<BuildingInfo>.GetLoaded(i);
                    if (b == null) continue;
                    if (b.m_lodMesh != null) bLodMesh++;
                    if (b.m_lodHasDifferentShader) bDiffShader++;
                    if (b.m_requireHeightMap) bHeight++;
                    if (b.m_requireWaterMap) bWater++;
                    if (b.m_lodMaterialCombined != null)
                    {
                        bLodComb++;
                        string sn = (b.m_lodMaterialCombined.shader != null && b.m_lodMaterialCombined.shader.name != null)
                            ? b.m_lodMaterialCombined.shader.name : "null";
                        int cnt;
                        bShaders[sn] = bShaders.TryGetValue(sn, out cnt) ? (cnt + 1) : 1;
                    }
                }
            }
            catch { }
            int vLoaded = 0, vLodMesh = 0, vLodComb = 0, vFourColor = 0, vUnderground = 0;
            Dictionary<string, int> vShaders = new Dictionary<string, int>();
            try
            {
                int vc = PrefabCollection<VehicleInfo>.LoadedCount();
                vLoaded = vc;
                for (uint i = 0; i < vc; i++)
                {
                    VehicleInfo v = PrefabCollection<VehicleInfo>.GetLoaded(i);
                    if (v == null) continue;
                    if (v.m_lodMesh != null) vLodMesh++;
                    if (v.m_hasFourColorChannelsLod) vFourColor++;
                    if (v.m_undergroundLodMaterial != null) vUnderground++;
                    if (v.m_lodMaterialCombined != null)
                    {
                        vLodComb++;
                        string sn = (v.m_lodMaterialCombined.shader != null && v.m_lodMaterialCombined.shader.name != null)
                            ? v.m_lodMaterialCombined.shader.name : "null";
                        int cnt;
                        vShaders[sn] = vShaders.TryGetValue(sn, out cnt) ? (cnt + 1) : 1;
                    }
                }
            }
            catch { }
            json.AppendLine("  \"prefab_census\": {");
            json.AppendLine("    \"props\": {\"loaded\":" + propTotal + ",\"with_mesh\":" + propMesh + ",\"readable_mesh\":" + propReadable + ",\"prop_default_shader\":" + propDefaultShader + ",\"decal_shader\":" + propDecalShader + "},");
            json.AppendLine("    \"trees\": {\"loaded\":" + treeTotal + ",\"with_mesh\":" + treeMesh + ",\"readable_mesh\":" + treeReadable + ",\"tree_default_shader\":" + treeDefaultShader + "},");
            json.AppendLine("    \"buildings_lod\": {\"loaded\":" + bLoaded + ",\"with_lod_mesh\":" + bLodMesh + ",\"with_lod_combined\":" + bLodComb + ",\"lod_different_shader\":" + bDiffShader + ",\"require_height_map\":" + bHeight + ",\"require_water_map\":" + bWater + ",\"lod_shaders\":" + FormatTopShadersJson(bShaders, 10) + "},");
            json.AppendLine("    \"vehicles_lod\": {\"loaded\":" + vLoaded + ",\"with_lod_mesh\":" + vLodMesh + ",\"with_lod_combined\":" + vLodComb + ",\"four_color_lod\":" + vFourColor + ",\"with_underground_lod\":" + vUnderground + ",\"lod_shaders\":" + FormatTopShadersJson(vShaders, 10) + "}");
            json.AppendLine("  },");
        }

        private static string SanitizeJsonStr(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            return s.Replace("\\", "\\\\").Replace("\"", "'").Replace("\r", " ").Replace("\n", " ");
        }

        private static string FormatTopShadersJson(Dictionary<string, int> counts, int maxItems)
        {
            List<KeyValuePair<string, int>> items = new List<KeyValuePair<string, int>>(counts.Count);
            foreach (KeyValuePair<string, int> kv in counts) items.Add(kv);
            items.Sort(delegate(KeyValuePair<string, int> a, KeyValuePair<string, int> b)
            {
                int cmp = b.Value.CompareTo(a.Value);
                return cmp != 0 ? cmp : string.Compare(a.Key, b.Key, StringComparison.Ordinal);
            });
            StringBuilder sb = new StringBuilder();
            sb.Append('[');
            int limit = Math.Min(items.Count, maxItems);
            for (int i = 0; i < limit; i++)
            {
                if (i > 0) sb.Append(',');
                sb.Append("{\"name\":\"");
                sb.Append(SanitizeJsonStr(items[i].Key));
                sb.Append("\",\"count\":");
                sb.Append(items[i].Value);
                sb.Append('}');
            }
            sb.Append(']');
            return sb.ToString();
        }

        private static void WriteNetManagerDetailJson(StringBuilder json, CultureInfo ci, int frames)
        {
            double invF = frames > 0 ? (1.0 / frames) : 0.0;
            float alphaEnd = -1f;
            bool namesSetting = false;
            try
            {
                if (NetManager.exists)
                {
                    if (_roadNameAlphaField != null)
                        alphaEnd = (float)_roadNameAlphaField.GetValue(NetManager.instance);
                    if (_roadNamesVisibleField != null)
                        namesSetting = (bool)_roadNamesVisibleField.GetValue(NetManager.instance);
                }
            }
            catch { }
            json.AppendLine("  \"net_manager_detail\": {");
            json.AppendLine("    \"lane_calls_frame\": " + (_netLaneCalls * invF).ToString("F2", ci) + ",");
            json.AppendLine("    \"lane_empty_calls_frame\": " + (_netLaneEmptyCalls * invF).ToString("F2", ci) + ",");
            json.AppendLine("    \"lane_with_props_calls_frame\": " + (_netLaneWithPropsCalls * invF).ToString("F2", ci) + ",");
            json.AppendLine("    \"lane_prop_defs_scanned_frame\": " + (_netLanePropDefsScanned * invF).ToString("F2", ci) + ",");
            json.AppendLine("    \"render_name_calls_frame\": " + (_netNameCalls * invF).ToString("F2", ci) + ",");
            json.AppendLine("    \"render_name_null_data\": " + _netNameNullData + ",");
            json.AppendLine("    \"render_name_dirty_refreshes\": " + _netNameDirtyRefreshes + ",");
            json.AppendLine("    \"render_name_null_mesh\": " + _netNameNullMesh + ",");
            json.AppendLine("    \"render_name_outside_viewport_frame\": " + (_netNameOutsideViewport * invF).ToString("F2", ci) + ",");
            json.AppendLine("    \"render_name_dist_lt100_frame\": " + (_netNameDistLt100 * invF).ToString("F2", ci) + ",");
            json.AppendLine("    \"render_name_dist_100_250_frame\": " + (_netNameDist100_250 * invF).ToString("F2", ci) + ",");
            json.AppendLine("    \"render_name_dist_250_450_frame\": " + (_netNameDist250_450 * invF).ToString("F2", ci) + ",");
            json.AppendLine("    \"render_name_dist_450_800_frame\": " + (_netNameDist450_800 * invF).ToString("F2", ci) + ",");
            json.AppendLine("    \"render_name_dist_gt800_frame\": " + (_netNameDistGt800 * invF).ToString("F2", ci) + ",");
            json.AppendLine("    \"road_name_alpha_end\": " + alphaEnd.ToString("F4", ci) + ",");
            json.AppendLine("    \"road_names_visible_setting\": " + (namesSetting ? "true" : "false"));
            json.AppendLine("  },");
        }

        private static void WriteGcAndSpikesJson(StringBuilder json, CultureInfo ci)
        {
            int endGc0 = GC.CollectionCount(0);
            int endGc1 = GC.CollectionCount(1);
            int endGc2 = GC.CollectionCount(2);
            long endHeapBytes = GC.GetTotalMemory(false);
            double heapStartMb = _startHeapBytes / (1024.0 * 1024.0);
            double heapEndMb = endHeapBytes / (1024.0 * 1024.0);
            json.AppendLine("  \"gc_collections\": {\"gen0_delta\":" + (endGc0 - _startGc0) +
                ",\"gen1_delta\":" + (endGc1 - _startGc1) +
                ",\"gen2_delta\":" + (endGc2 - _startGc2) +
                ",\"heap_start_mb\":" + heapStartMb.ToString("F2", ci) +
                ",\"heap_end_mb\":" + heapEndMb.ToString("F2", ci) + "},");
            json.AppendLine("  \"top_frame_spikes\": [");
            for (int i = 0; i < _spikeCount; i++)
            {
                int zid = _spikeTopZoneId[i];
                string zName = (zid >= 0 && zid < ZoneCount) ? ZoneNames[zid] : "none";
                float unaccounted = _spikeWallMs[i] - _spikeSumZonesMs[i];
                string comma = (i < _spikeCount - 1) ? "," : "";
                json.AppendLine("    {\"frame\":" + _spikeFrameIdx[i] +
                    ",\"wall_ms\":" + _spikeWallMs[i].ToString("F3", ci) +
                    ",\"gc0_delta\":" + _spikeGc0Delta[i] +
                    ",\"gc2_delta\":" + _spikeGc2Delta[i] +
                    ",\"top_zone\":\"" + zName + "\"" +
                    ",\"top_zone_ms\":" + _spikeTopZoneMs[i].ToString("F3", ci) +
                    ",\"sum_zones_ms\":" + _spikeSumZonesMs[i].ToString("F3", ci) +
                    ",\"unaccounted_ms\":" + unaccounted.ToString("F3", ci) + "}" + comma);
            }
            json.AppendLine("  ],");
        }

        private static void WriteBuildingPropsCacheJson(StringBuilder json, CultureInfo ci)
        {
            long dHits = BuildingPropsCache.CacheHits - _startBpcHits;
            long dMiss = BuildingPropsCache.CacheMisses - _startBpcMisses;
            long dEvict = BuildingPropsCache.Evictions - _startBpcEvictions;
            long dMis = BuildingPropsCache.FingerprintMismatches - _startBpcMismatches;
            json.AppendLine("  \"building_props_cache\": {");
            json.AppendLine("    \"enabled\": " + (BuildingPropsCache.IsRuntimeEnabled ? "true" : "false") + ",");
            json.AppendLine("    \"patched\": " + (BuildingPropsCache.IsPatched ? "true" : "false") + ",");
            json.AppendLine("    \"tripped\": " + (BuildingPropsCache.IsTripped ? "true" : "false") + ",");
            json.AppendLine("    \"hits_delta\": " + dHits + ",");
            json.AppendLine("    \"misses_delta\": " + dMiss + ",");
            json.AppendLine("    \"evictions_delta\": " + dEvict + ",");
            json.AppendLine("    \"fingerprint_mismatches_delta\": " + dMis + ",");
            json.AppendLine("    \"cached_buildings\": " + BuildingPropsCache.CachedBuildingCount + ",");
            json.AppendLine("    \"cached_entries\": " + BuildingPropsCache.CachedEntryCount);
            json.AppendLine("  },");
        }

        private static void WriteNetOptJson(StringBuilder json, CultureInfo ci)
        {
            long dCulledDist = NetNameOverlayCull.CulledDistanceCount - _startNnoCulledDist;
            long dCulledVp = NetNameOverlayCull.CulledViewportCount - _startNnoCulledVp;
            json.AppendLine("  \"net_lane_cache\": {");
            json.AppendLine("    \"enabled\": " + (NetLaneCache.IsRuntimeEnabled ? "true" : "false") + ",");
            json.AppendLine("    \"patched\": " + (NetLaneCache.IsPatched ? "true" : "false") + ",");
            json.AppendLine("    \"tripped\": " + (NetLaneCache.IsTripped ? "true" : "false") + ",");
            json.AppendLine("    \"hits_delta\": " + (NetLaneCache.CacheHits - _startNlcHits).ToString(ci) + ",");
            json.AppendLine("    \"misses_delta\": " + (NetLaneCache.CacheMisses - _startNlcMisses).ToString(ci) + ",");
            json.AppendLine("    \"empty_skips_delta\": " + (NetLaneCache.EmptySkips - _startNlcEmptySkips).ToString(ci) + ",");
            json.AppendLine("    \"bypasses_delta\": " + (NetLaneCache.Bypasses - _startNlcBypasses).ToString(ci) + ",");
            json.AppendLine("    \"fingerprint_mismatches_delta\": " + (NetLaneCache.FingerprintMismatches - _startNlcMismatches).ToString(ci) + ",");
            json.AppendLine("    \"evictions_delta\": " + (NetLaneCache.Evictions - _startNlcEvictions).ToString(ci) + ",");
            json.AppendLine("    \"invalidations_delta\": " + (NetLaneCache.Invalidations - _startNlcInvalidations).ToString(ci) + ",");
            json.AppendLine("    \"cached_lanes\": " + NetLaneCache.CachedLaneCount.ToString(ci) + ",");
            json.AppendLine("    \"cached_entries\": " + NetLaneCache.CachedEntryCount.ToString(ci));
            json.AppendLine("  },");
            json.AppendLine("  \"net_name_cull\": {");
            json.AppendLine("    \"enabled\": " + (NetNameOverlayCull.IsRuntimeEnabled ? "true" : "false") + ",");
            json.AppendLine("    \"patched\": " + (NetNameOverlayCull.IsPatched ? "true" : "false") + ",");
            json.AppendLine("    \"tripped\": " + (NetNameOverlayCull.IsTripped ? "true" : "false") + ",");
            json.AppendLine("    \"kept_delta\": " + (NetNameOverlayCull.KeptCount - _startNnoKept).ToString(ci) + ",");
            json.AppendLine("    \"culled_distance_delta\": " + dCulledDist.ToString(ci) + ",");
            json.AppendLine("    \"culled_viewport_delta\": " + dCulledVp.ToString(ci) + ",");
            json.AppendLine("    \"culled_total_delta\": " + (dCulledDist + dCulledVp).ToString(ci));
            json.AppendLine("  },");
        }

        private static void WriteSelectiveShadowCasterJson(StringBuilder json, CultureInfo ci)
        {
            long propLod = SelectiveShadowCaster.SkippedPropLod - _startSscSkippedPropLod;
            long citizenLod = SelectiveShadowCaster.SkippedCitizenLod - _startSscSkippedCitizenLod;
            long propNearFlat = SelectiveShadowCaster.SkippedPropNearFlat - _startSscSkippedPropNearFlat;
            json.AppendLine("  \"selective_shadow_caster\": {");
            json.AppendLine("    \"enabled\": " + (SelectiveShadowCaster.IsRuntimeEnabled ? "true" : "false") + ",");
            json.AppendLine("    \"patched\": " + (SelectiveShadowCaster.IsPatched ? "true" : "false") + ",");
            json.AppendLine("    \"tripped\": " + (SelectiveShadowCaster.IsTripped ? "true" : "false") + ",");
            json.AppendLine("    \"total_skipped\": " + (propLod + citizenLod + propNearFlat).ToString(ci) + ",");
            json.AppendLine("    \"skipped_prop_lod\": " + propLod.ToString(ci) + ",");
            json.AppendLine("    \"skipped_citizen_lod\": " + citizenLod.ToString(ci) + ",");
            json.AppendLine("    \"skipped_prop_near_flat\": " + propNearFlat.ToString(ci) + ",");
            json.AppendLine("    \"kept_prop_lod\": " + (SelectiveShadowCaster.KeptPropLod - _startSscKeptPropLod).ToString(ci) + ",");
            json.AppendLine("    \"kept_citizen_lod\": " + (SelectiveShadowCaster.KeptCitizenLod - _startSscKeptCitizenLod).ToString(ci) + ",");
            json.AppendLine("    \"kept_prop_near\": " + (SelectiveShadowCaster.KeptPropNear - _startSscKeptPropNear).ToString(ci));
            json.AppendLine("  }");
        }

        private static void ApplySetOptCommand(string args)
        {
            try
            {
                TurboConfig cfg = CS1TurboRuntime.Config;
                if (cfg == null)
                {
                    WriteDone("ERROR SET_OPT config null");
                    return;
                }
                int bpc = cfg.EnableBuildingPropsCache ? 1 : 0;
                int ti = cfg.EnableTreeInstancer ? (cfg.EnableTreeInstancerLod ? 2 : 1) : 0;
                int allSrc = cfg.EnableTreeInstancerAllSources ? 1 : 0;
                int ssc = cfg.EnableSelectiveShadowCaster ? 1 : 0;
                int nlc = cfg.EnableNetLaneCache ? 1 : 0;
                int nno = cfg.EnableNetNameOverlayCull ? 1 : 0;
                int vli = cfg.EnableVehicleLodInstancer ? 1 : 0;
                int bli = cfg.EnableBuildingLodInstancer ? 1 : 0;
                int bdlc = cfg.EnableBuildingDuplicateLodCull ? 1 : 0;
                int uigc = cfg.EnableUiGcReduction ? 1 : 0;
                int rbp = cfg.EnableRenderGroupRebuildPacer ? 1 : 0;
                float rbpMs = cfg.RebuildBudgetMs;
                int tat = cfg.EnableTreeAtlasThrottle ? 1 : 0;
                int mqf = QualitySettings.maxQueuedFrames;
                bool mqfRequested = false;
                string[] parts = args.Split(new char[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
                for (int i = 0; i < parts.Length; i++)
                {
                    int eq = parts[i].IndexOf('=');
                    if (eq <= 0 || eq >= parts[i].Length - 1) continue;
                    string k = parts[i].Substring(0, eq).ToUpperInvariant();
                    string rawVal = parts[i].Substring(eq + 1);
                    if (k == "RBP_MS")
                    {
                        float fVal;
                        if (float.TryParse(rawVal, NumberStyles.Float, CultureInfo.InvariantCulture, out fVal) &&
                            !float.IsNaN(fVal) && !float.IsInfinity(fVal))
                        {
                            if (fVal < RenderGroupRebuildPacer.MinBudgetMs) fVal = RenderGroupRebuildPacer.MinBudgetMs;
                            else if (fVal > RenderGroupRebuildPacer.MaxBudgetMs) fVal = RenderGroupRebuildPacer.MaxBudgetMs;
                            rbpMs = fVal;
                        }
                        continue;
                    }
                    int v;
                    if (!int.TryParse(rawVal, NumberStyles.Integer, CultureInfo.InvariantCulture, out v)) continue;
                    if (k == "BPC") bpc = (v != 0) ? 1 : 0;
                    else if (k == "TI") ti = (v < 0) ? 0 : (v > 2 ? 2 : v);
                    else if (k == "ALLSRC") allSrc = (v != 0) ? 1 : 0;
                    else if (k == "SSC") ssc = (v != 0) ? 1 : 0;
                    else if (k == "NLC") nlc = (v != 0) ? 1 : 0;
                    else if (k == "NNO") nno = (v != 0) ? 1 : 0;
                    else if (k == "VLI") vli = (v != 0) ? 1 : 0;
                    else if (k == "BLI") bli = (v != 0) ? 1 : 0;
                    else if (k == "BDLC") bdlc = (v != 0) ? 1 : 0;
                    else if (k == "UIGC") uigc = (v != 0) ? 1 : 0;
                    else if (k == "RBP") rbp = (v != 0) ? 1 : 0;
                    else if (k == "TAT") tat = (v != 0) ? 1 : 0;
                    else if (k == "MQF")
                    {
                        mqf = (v < 0) ? 0 : (v > 4 ? 4 : v);
                        mqfRequested = true;
                    }
                }

                // In-memory only (never persists to CS1Turbo_Config.xml)
                cfg.EnableBuildingPropsCache = (bpc != 0);
                cfg.EnableTreeInstancer = (ti > 0);
                cfg.EnableTreeInstancerLod = (ti >= 2);
                cfg.EnableTreeInstancerAllSources = (ti > 0 && allSrc != 0);
                cfg.EnableSelectiveShadowCaster = (ssc != 0);
                cfg.EnableNetLaneCache = (nlc != 0);
                cfg.EnableNetNameOverlayCull = (nno != 0);
                cfg.EnableVehicleLodInstancer = (vli != 0);
                cfg.EnableBuildingLodInstancer = (bli != 0);
                cfg.EnableBuildingDuplicateLodCull = (bdlc != 0);
                cfg.EnableUiGcReduction = (uigc != 0);
                cfg.EnableRenderGroupRebuildPacer = (rbp != 0);
                cfg.RebuildBudgetMs = rbpMs;
                cfg.EnableTreeAtlasThrottle = (tat != 0);
                if (mqfRequested)
                {
                    cfg.MaxQueuedFrames = mqf;
                    QualitySettings.maxQueuedFrames = mqf;
                }

                if (CS1TurboRuntime.HarmonyInstance != null && !CS1TurboRuntime.SafeModeActive)
                {
                    if (RenderLoop.ShouldInstall(cfg) && !RenderLoop.IsPatched)
                        RenderLoop.InstallPatches(CS1TurboRuntime.HarmonyInstance, cfg);
                    if (cfg.EnableBuildingPropsCache && !BuildingPropsCache.IsPatched)
                        BuildingPropsCache.InstallPatches(CS1TurboRuntime.HarmonyInstance, cfg);
                    if (cfg.EnableTreeInstancer && !TreeInstancer.IsPatched)
                        TreeInstancer.InstallPatches(CS1TurboRuntime.HarmonyInstance, cfg);
                    if (cfg.EnableSelectiveShadowCaster && !SelectiveShadowCaster.IsPatched)
                        SelectiveShadowCaster.InstallPatches(CS1TurboRuntime.HarmonyInstance, cfg);
                    if (cfg.EnableNetLaneCache && !NetLaneCache.IsPatched)
                        NetLaneCache.InstallPatches(CS1TurboRuntime.HarmonyInstance, cfg);
                    if (cfg.EnableNetNameOverlayCull && !NetNameOverlayCull.IsPatched)
                        NetNameOverlayCull.InstallPatches(CS1TurboRuntime.HarmonyInstance, cfg);
                    if (cfg.EnableVehicleLodInstancer && !VehicleLodInstancer.IsPatched)
                        VehicleLodInstancer.InstallPatches(CS1TurboRuntime.HarmonyInstance, cfg);
                    if (cfg.EnableBuildingLodInstancer && !BuildingLodInstancer.IsPatched)
                        BuildingLodInstancer.InstallPatches(CS1TurboRuntime.HarmonyInstance, cfg);
                    if (cfg.EnableBuildingDuplicateLodCull && !BuildingDuplicateLodCull.IsPatched)
                        BuildingDuplicateLodCull.InstallPatches(CS1TurboRuntime.HarmonyInstance, cfg);
                    if (cfg.EnableUiGcReduction && !UiGcOptimizer.IsPatched)
                        UiGcOptimizer.InstallPatches(CS1TurboRuntime.HarmonyInstance, cfg);
                    if (cfg.EnableRenderGroupRebuildPacer && !RenderGroupRebuildPacer.IsPatched)
                        RenderGroupRebuildPacer.InstallPatches(CS1TurboRuntime.HarmonyInstance, cfg);
                    if (cfg.EnableTreeAtlasThrottle && !TreeAtlasThrottle.IsPatched)
                        TreeAtlasThrottle.InstallPatches(CS1TurboRuntime.HarmonyInstance, cfg);
                }
                BuildingPropsCache.UpdateConfig(cfg);
                TreeInstancer.UpdateConfig(cfg);
                SelectiveShadowCaster.UpdateConfig(cfg);
                NetLaneCache.UpdateConfig(cfg);
                NetNameOverlayCull.UpdateConfig(cfg);
                VehicleLodInstancer.UpdateConfig(cfg);
                BuildingLodInstancer.UpdateConfig(cfg);
                BuildingDuplicateLodCull.UpdateConfig(cfg);
                UiGcOptimizer.UpdateConfig(cfg);
                RenderGroupRebuildPacer.UpdateConfig(cfg);
                TreeAtlasThrottle.UpdateConfig(cfg);
                RenderLoop.UpdateConfig(cfg);

                string status = "OPT_SET BPC=" + bpc +
                    " TI=" + ti +
                    " ALLSRC=" + allSrc +
                    " SSC=" + ssc +
                    " NLC=" + nlc +
                    " NNO=" + nno +
                    " VLI=" + vli +
                    " BLI=" + bli +
                    " BDLC=" + bdlc +
                    " UIGC=" + uigc +
                    " RBP=" + rbp +
                    " RBP_MS=" + rbpMs.ToString("F1", CultureInfo.InvariantCulture) +
                    " TAT=" + tat +
                    " MQF=" + QualitySettings.maxQueuedFrames +
                    " BPC_PATCHED=" + (BuildingPropsCache.IsPatched ? "1" : "0") +
                    " TI_PATCHED=" + (TreeInstancer.IsPatched ? "1" : "0") +
                    " SSC_PATCHED=" + (SelectiveShadowCaster.IsPatched ? "1" : "0") +
                    " NLC_PATCHED=" + (NetLaneCache.IsPatched ? "1" : "0") +
                    " NNO_PATCHED=" + (NetNameOverlayCull.IsPatched ? "1" : "0") +
                    " VLI_PATCHED=" + (VehicleLodInstancer.IsPatched ? "1" : "0") +
                    " BLI_PATCHED=" + (BuildingLodInstancer.IsPatched ? "1" : "0") +
                    " BDLC_PATCHED=" + (BuildingDuplicateLodCull.IsPatched ? "1" : "0") +
                    " UIGC_PATCHED=" + (UiGcOptimizer.IsPatched ? "1" : "0") +
                    " RBP_PATCHED=" + (RenderGroupRebuildPacer.IsPatched ? "1" : "0") +
                    " TAT_PATCHED=" + (TreeAtlasThrottle.IsPatched ? "1" : "0") +
                    " TI_BACKEND=" + TreeInstancer.ActiveBackendName +
                    " VLI_BACKEND=" + VehicleLodInstancer.ActiveBackendName +
                    " BLI_BACKEND=" + BuildingLodInstancer.ActiveBackendName;
                SafetyGuard.Log("RENDER_DIAG " + status);
                WriteDone(status);
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("RENDER_DIAG.ApplySetOptCommand", ex);
                WriteDone("ERROR SET_OPT " + ex.Message);
            }
        }

        private static void WriteVehicleLodInstancerJson(StringBuilder json, CultureInfo ci)
        {
            bool enabled, patched, bundleOk, tripped;
            string backend, loadError;
            int bundleAssetsCount, lodBatches, lodInsts;
            long interceptedCalls, overflowsElim, fallbacks, flushErrors;
            VehicleLodInstancer.GetExtendedStatsSnapshot(
                out enabled, out patched, out backend,
                out bundleOk, out bundleAssetsCount, out loadError,
                out lodBatches, out lodInsts, out interceptedCalls, out overflowsElim,
                out fallbacks, out flushErrors, out tripped);

            int vehRealSubmissions = -1;
            try
            {
                if (VehicleManager.exists)
                {
                    DrawCallData vd = VehicleManager.instance.m_drawCallData;
                    vehRealSubmissions = vd.m_defaultCalls + vd.m_lodCalls + vd.m_overlayCalls;
                }
            }
            catch { }

            long fbOutside, fbNullArg, fbCamMis, fbInfoMode, fbFourColor, fbPrefabRej, fbCap, fbExc, fbReplay;
            int regPrefabs, rejPrefabs;
            VehicleLodInstancer.GetFallbackTelemetrySnapshot(
                out fbOutside, out fbNullArg, out fbCamMis, out fbInfoMode, out fbFourColor,
                out fbPrefabRej, out fbCap, out fbExc, out fbReplay,
                out regPrefabs, out rejPrefabs);

            string safeErr = (loadError ?? "").Replace("\\", "\\\\").Replace("\"", "'").Replace("\r", " ").Replace("\n", " ");
            json.AppendLine("  \"vehicle_lod_instancer\": {");
            json.AppendLine("    \"enabled\": " + (enabled ? "true" : "false") + ",");
            json.AppendLine("    \"patched\": " + (patched ? "true" : "false") + ",");
            json.AppendLine("    \"backend\": \"" + (backend ?? "None").Replace("\"", "'") + "\",");
            json.AppendLine("    \"bundle_ok\": " + (bundleOk ? "true" : "false") + ",");
            json.AppendLine("    \"bundle_assets_count\": " + bundleAssetsCount + ",");
            json.AppendLine("    \"load_error\": \"" + safeErr + "\",");
            json.AppendLine("    \"lod_batches\": " + lodBatches + ",");
            json.AppendLine("    \"lod_instances\": " + lodInsts + ",");
            json.AppendLine("    \"intercepted_calls\": " + interceptedCalls + ",");
            json.AppendLine("    \"overflows_eliminated\": " + overflowsElim + ",");
            json.AppendLine("    \"vanilla_fallbacks\": " + fallbacks + ",");
            json.AppendLine("    \"flush_errors\": " + flushErrors + ",");
            json.AppendLine("    \"vehicle_real_submissions\": " + vehRealSubmissions + ",");
            json.AppendLine("    \"registered_prefabs\": " + regPrefabs + ",");
            json.AppendLine("    \"rejected_prefabs\": " + rejPrefabs + ",");
            json.AppendLine("    \"fallbacks_by_reason\": {");
            json.AppendLine("      \"outside_window\": " + fbOutside + ",");
            json.AppendLine("      \"null_arg\": " + fbNullArg + ",");
            json.AppendLine("      \"camera_mismatch\": " + fbCamMis + ",");
            json.AppendLine("      \"info_mode\": " + fbInfoMode + ",");
            json.AppendLine("      \"four_color_lod\": " + fbFourColor + ",");
            json.AppendLine("      \"prefab_rejected\": " + fbPrefabRej + ",");
            json.AppendLine("      \"capacity\": " + fbCap + ",");
            json.AppendLine("      \"exception\": " + fbExc + ",");
            json.AppendLine("      \"flush_replay\": " + fbReplay);
            json.AppendLine("    },");
            json.AppendLine("    \"tripped\": " + (tripped ? "true" : "false"));
            json.AppendLine("  }");
        }

        private static void WriteBuildingLodInstancerJson(StringBuilder json, CultureInfo ci)
        {
            bool enabled, patched, bundleOk, tripped;
            string backend, loadError;
            int bundleAssetsCount, lodBatches, lodInsts;
            long interceptedCalls, overflowsElim, fallbacks, flushErrors;
            BuildingLodInstancer.GetExtendedStatsSnapshot(
                out enabled, out patched, out backend,
                out bundleOk, out bundleAssetsCount, out loadError,
                out lodBatches, out lodInsts, out interceptedCalls, out overflowsElim,
                out fallbacks, out flushErrors, out tripped);

            int bldRealSubmissions = -1;
            try
            {
                if (BuildingManager.exists)
                {
                    DrawCallData bd = BuildingManager.instance.m_drawCallData;
                    bldRealSubmissions = bd.m_defaultCalls + bd.m_lodCalls + bd.m_overlayCalls;
                }
            }
            catch { }

            long fbOutside, fbNullArg, fbCamMis, fbInfoMode, fbConstructing, fbPrefabRej, fbCap, fbExc, fbReplay, fbBelow;
            int regPrefabs, rejPrefabs;
            BuildingLodInstancer.GetFallbackTelemetrySnapshot(
                out fbOutside, out fbNullArg, out fbCamMis, out fbInfoMode, out fbConstructing,
                out fbPrefabRej, out fbCap, out fbExc, out fbReplay, out fbBelow,
                out regPrefabs, out rejPrefabs);

            string safeErr = (loadError ?? "").Replace("\\", "\\\\").Replace("\"", "'").Replace("\r", " ").Replace("\n", " ");
            float avgInstsPerBatch = (lodBatches > 0) ? ((float)lodInsts / (float)lodBatches) : 0f;
            json.AppendLine("  \"building_lod_instancer\": {");
            json.AppendLine("    \"enabled\": " + (enabled ? "true" : "false") + ",");
            json.AppendLine("    \"patched\": " + (patched ? "true" : "false") + ",");
            json.AppendLine("    \"backend\": \"" + (backend ?? "None").Replace("\"", "'") + "\",");
            json.AppendLine("    \"bundle_ok\": " + (bundleOk ? "true" : "false") + ",");
            json.AppendLine("    \"bundle_assets_count\": " + bundleAssetsCount + ",");
            json.AppendLine("    \"load_error\": \"" + safeErr + "\",");
            json.AppendLine("    \"lod_batches\": " + lodBatches + ",");
            json.AppendLine("    \"lod_instances\": " + lodInsts + ",");
            json.AppendLine("    \"avg_instances_per_batch\": " + avgInstsPerBatch.ToString("F2", ci) + ",");
            json.AppendLine("    \"shared_buffer_capacity\": " + BuildingLodInstancer.SharedBufferCapacity + ",");
            json.AppendLine("    \"intercepted_calls\": " + interceptedCalls + ",");
            json.AppendLine("    \"overflows_eliminated\": " + overflowsElim + ",");
            json.AppendLine("    \"vanilla_fallbacks\": " + fallbacks + ",");
            json.AppendLine("    \"flush_errors\": " + flushErrors + ",");
            json.AppendLine("    \"building_real_submissions\": " + bldRealSubmissions + ",");
            json.AppendLine("    \"registered_prefabs\": " + regPrefabs + ",");
            json.AppendLine("    \"rejected_prefabs\": " + rejPrefabs + ",");
            json.AppendLine("    \"fallbacks_by_reason\": {");
            json.AppendLine("      \"outside_window\": " + fbOutside + ",");
            json.AppendLine("      \"null_arg\": " + fbNullArg + ",");
            json.AppendLine("      \"camera_mismatch\": " + fbCamMis + ",");
            json.AppendLine("      \"info_mode\": " + fbInfoMode + ",");
            json.AppendLine("      \"constructing\": " + fbConstructing + ",");
            json.AppendLine("      \"prefab_rejected\": " + fbPrefabRej + ",");
            json.AppendLine("      \"capacity\": " + fbCap + ",");
            json.AppendLine("      \"exception\": " + fbExc + ",");
            json.AppendLine("      \"flush_replay\": " + fbReplay + ",");
            json.AppendLine("      \"below_threshold\": " + fbBelow);
            json.AppendLine("    },");
            json.AppendLine("    \"tripped\": " + (tripped ? "true" : "false"));
            json.AppendLine("  }");
        }

        private static void WriteBuildingDuplicateLodCullJson(StringBuilder json, CultureInfo ci)
        {
            bool enabled, patched, tripped;
            int skippedLast, mainSkippedLast, subSkippedLast, evaluatedLast, megaCheckedLast, errors;
            long skippedTotal;
            string status;
            BuildingDuplicateLodCull.GetStatsSnapshot(
                out enabled, out patched, out tripped,
                out skippedLast, out mainSkippedLast, out subSkippedLast,
                out evaluatedLast, out megaCheckedLast, out skippedTotal, out errors, out status);

            string safeStatus = (status ?? "").Replace("\\", "\\\\").Replace("\"", "'").Replace("\r", " ").Replace("\n", " ");
            json.AppendLine("  \"building_duplicate_lod_cull\": {");
            json.AppendLine("    \"enabled\": " + (enabled ? "true" : "false") + ",");
            json.AppendLine("    \"patched\": " + (patched ? "true" : "false") + ",");
            json.AppendLine("    \"tripped\": " + (tripped ? "true" : "false") + ",");
            json.AppendLine("    \"skipped_last_frame\": " + skippedLast + ",");
            json.AppendLine("    \"main_skipped_last_frame\": " + mainSkippedLast + ",");
            json.AppendLine("    \"sub_skipped_last_frame\": " + subSkippedLast + ",");
            json.AppendLine("    \"evaluated_last_frame\": " + evaluatedLast + ",");
            json.AppendLine("    \"mega_checked_last_frame\": " + megaCheckedLast + ",");
            json.AppendLine("    \"skipped_total\": " + skippedTotal + ",");
            json.AppendLine("    \"errors\": " + errors + ",");
            json.AppendLine("    \"status\": \"" + safeStatus + "\"");
            json.AppendLine("  }");
        }

        private static void WriteAllocDiagnosticsJson(StringBuilder json, CultureInfo ci, int frames, double totalWallMs)
        {
            double wallSec = totalWallMs > 0.0 ? (totalWallMs / 1000.0) : 0.0;
            double totalAllocMb = _totalPositiveAllocBytes / (1024.0 * 1024.0);
            double allocKbS = wallSec > 0.0 ? ((_totalPositiveAllocBytes / 1024.0) / wallSec) : 0.0;
            long nonRenderBytes = _totalPositiveAllocBytes - _totalRenderAllocBytes;
            if (nonRenderBytes < 0L) nonRenderBytes = 0L;
            double nonRenderKbS = wallSec > 0.0 ? ((nonRenderBytes / 1024.0) / wallSec) : 0.0;
            bool watchIt = CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.CompatDetection != null &&
                CS1TurboRuntime.GpuOpt.CompatDetection.WatchItDetected;

            json.AppendLine("  \"alloc_diagnostics\": {");
            json.AppendLine("    \"total_positive_alloc_mb\": " + totalAllocMb.ToString("F2", ci) + ",");
            json.AppendLine("    \"alloc_kb_s\": " + allocKbS.ToString("F1", ci) + ",");
            json.AppendLine("    \"non_render_alloc_kb_s\": " + nonRenderKbS.ToString("F1", ci) + ",");
            json.AppendLine("    \"gc_frames_count\": " + _gcPauseFrames + ",");
            json.AppendLine("    \"max_gc_frame_ms\": " + _maxGcFrameMs.ToString("F2", ci) + ",");
            json.Append("    \"gc_pause_ms_list\": [");
            for (int i = 0; i < _gcPauseCount; i++)
            {
                if (i > 0) json.Append(",");
                json.Append(_gcPauseMs[i].ToString("F1", ci));
            }
            json.AppendLine("],");
            json.AppendLine("    \"watch_it_detected\": " + (watchIt ? "true" : "false") + ",");

            // Top 10 tracked zones sorted descending by exclusive allocation bytes
            int[] order = new int[ZoneCount];
            int count = 0;
            for (int z = 0; z < ZoneCount; z++)
            {
                if (!ZoneTrackAlloc[z]) continue;
                order[count++] = z;
            }
            for (int i = 0; i < count - 1; i++)
            {
                int best = i;
                for (int j = i + 1; j < count; j++)
                {
                    if (_sumExclAlloc[order[j]] > _sumExclAlloc[order[best]]) best = j;
                }
                if (best != i)
                {
                    int tmp = order[i];
                    order[i] = order[best];
                    order[best] = tmp;
                }
            }
            int limit = count < 10 ? count : 10;
            json.AppendLine("    \"top_alloc_zones\": [");
            for (int i = 0; i < limit; i++)
            {
                int zid = order[i];
                double exclKbS = wallSec > 0.0 ? ((_sumExclAlloc[zid] / 1024.0) / wallSec) : 0.0;
                double inclKbS = wallSec > 0.0 ? ((_sumInclAlloc[zid] / 1024.0) / wallSec) : 0.0;
                double exclBFrame = frames > 0 ? ((double)_sumExclAlloc[zid] / frames) : 0.0;
                string comma = (i < limit - 1) ? "," : "";
                json.AppendLine("      {\"zone\":\"" + ZoneNames[zid] + "\"" +
                    ",\"excl_kb_s\":" + exclKbS.ToString("F1", ci) +
                    ",\"incl_kb_s\":" + inclKbS.ToString("F1", ci) +
                    ",\"excl_bytes_frame\":" + exclBFrame.ToString("F1", ci) + "}" + comma);
            }
            json.AppendLine("    ]");
            json.AppendLine("  }");
        }

        private static void WriteUiGcOptimizerJson(StringBuilder json, CultureInfo ci)
        {
            bool enabled, patched, renderRep, zeroAllocSetter;
            long shHits, empRel, triReuse, triFb;
            UiGcOptimizer.GetStatsSnapshot(out enabled, out patched, out renderRep, out zeroAllocSetter,
                out shHits, out empRel, out triReuse, out triFb);
            json.AppendLine("  \"ui_gc_optimizer\": {");
            json.AppendLine("    \"enabled\": " + (enabled ? "true" : "false") + ",");
            json.AppendLine("    \"patched\": " + (patched ? "true" : "false") + ",");
            json.AppendLine("    \"render_replaced\": " + (renderRep ? "true" : "false") + ",");
            json.AppendLine("    \"zero_alloc_list_setter\": " + (zeroAllocSetter ? "true" : "false") + ",");
            json.AppendLine("    \"shader_equal_hits_delta\": " + (shHits - _startUiGcShaderHits) + ",");
            json.AppendLine("    \"empty_buffers_released_delta\": " + (empRel - _startUiGcEmptyRel) + ",");
            json.AppendLine("    \"tri_buffer_reuses_delta\": " + (triReuse - _startUiGcTriReuses) + ",");
            json.AppendLine("    \"tri_buffer_fallbacks_delta\": " + (triFb - _startUiGcTriFallbacks));
            json.AppendLine("  }");
        }

        private static void WriteRebuildPacerJson(StringBuilder json, CultureInfo ci)
        {
            bool enabled, patched, tripped;
            float budgetMs;
            long completed, deferred, megaCompleted, megaDeferred, newImmediate, treeCollisions;
            double maxRebuildMs, totalRebuildMs;
            int errors;
            string status;
            RenderGroupRebuildPacer.GetStatsSnapshot(
                out enabled, out patched, out tripped, out budgetMs,
                out completed, out deferred, out megaCompleted, out megaDeferred,
                out newImmediate, out treeCollisions,
                out maxRebuildMs, out totalRebuildMs, out errors, out status);
            string safeStatus = (status ?? "").Replace("\\", "\\\\").Replace("\"", "'").Replace("\r", " ").Replace("\n", " ");
            json.AppendLine("  \"rebuild_pacer\": {");
            json.AppendLine("    \"enabled\": " + (enabled ? "true" : "false") + ",");
            json.AppendLine("    \"patched\": " + (patched ? "true" : "false") + ",");
            json.AppendLine("    \"tripped\": " + (tripped ? "true" : "false") + ",");
            json.AppendLine("    \"budget_ms\": " + budgetMs.ToString("F1", ci) + ",");
            json.AppendLine("    \"completed_delta\": " + (completed - _startRbpCompleted) + ",");
            json.AppendLine("    \"deferred_delta\": " + (deferred - _startRbpDeferred) + ",");
            json.AppendLine("    \"mega_completed_delta\": " + (megaCompleted - _startRbpMegaCompleted) + ",");
            json.AppendLine("    \"mega_deferred_delta\": " + (megaDeferred - _startRbpMegaDeferred) + ",");
            json.AppendLine("    \"new_mesh_immediate_delta\": " + (newImmediate - _startRbpNewImmediate) + ",");
            json.AppendLine("    \"tree_collision_frames_delta\": " + (treeCollisions - _startRbpTreeCollisions) + ",");
            json.AppendLine("    \"max_rebuild_ms\": " + maxRebuildMs.ToString("F3", ci) + ",");
            json.AppendLine("    \"errors\": " + errors + ",");
            json.AppendLine("    \"status\": \"" + safeStatus + "\"");
            json.AppendLine("  }");
        }

        private static void WriteTreeAtlasThrottleJson(StringBuilder json, CultureInfo ci)
        {
            bool enabled, patched, zeroAllocGetters;
            long calls, shadowThrottled, cameraThrottled;
            TreeAtlasThrottle.GetStatsSnapshot(
                out enabled, out patched, out zeroAllocGetters,
                out calls, out shadowThrottled, out cameraThrottled);
            json.AppendLine("  \"tree_atlas_throttle\": {");
            json.AppendLine("    \"enabled\": " + (enabled ? "true" : "false") + ",");
            json.AppendLine("    \"patched\": " + (patched ? "true" : "false") + ",");
            json.AppendLine("    \"zero_alloc_getters\": " + (zeroAllocGetters ? "true" : "false") + ",");
            json.AppendLine("    \"calls_delta\": " + (calls - _startTatCalls) + ",");
            json.AppendLine("    \"shadow_throttled_delta\": " + (shadowThrottled - _startTatShadow) + ",");
            json.AppendLine("    \"camera_throttled_delta\": " + (cameraThrottled - _startTatCam));
            json.AppendLine("  }");
        }

        private static void WriteRenderLoopAndPoolJson(StringBuilder json, CultureInfo ci)
        {
            bool rlPatched, rlEnabled, rlTripped;
            long rlFrames, rlTeardowns;
            int rlErrors, rlFrameHooks, rlGpuHooks;
            string rlStatus;
            RenderLoop.GetStatsSnapshot(
                out rlPatched, out rlEnabled, out rlTripped,
                out rlFrames, out rlTeardowns, out rlErrors,
                out rlFrameHooks, out rlGpuHooks, out rlStatus);
            string safeStatus = (rlStatus ?? "").Replace("\\", "\\\\").Replace("\"", "'").Replace("\r", " ").Replace("\n", " ");

            bool poolingEn;
            int retiredCnt, idleCnt, idleBytes;
            long rentHits, rentMisses, retiredSub, pooledTot, immRel, poolTeardowns;
            ComputeBufferPool.GetStatsSnapshot(
                out poolingEn, out retiredCnt, out idleCnt, out idleBytes,
                out rentHits, out rentMisses, out retiredSub, out pooledTot, out immRel, out poolTeardowns);

            json.AppendLine("  \"render_loop\": {");
            json.AppendLine("    \"patched\": " + (rlPatched ? "true" : "false") + ",");
            json.AppendLine("    \"enabled\": " + (rlEnabled ? "true" : "false") + ",");
            json.AppendLine("    \"tripped\": " + (rlTripped ? "true" : "false") + ",");
            json.AppendLine("    \"frames_completed\": " + rlFrames + ",");
            json.AppendLine("    \"teardown_count\": " + rlTeardowns + ",");
            json.AppendLine("    \"errors\": " + rlErrors + ",");
            json.AppendLine("    \"frame_hooks\": " + rlFrameHooks + ",");
            json.AppendLine("    \"gpu_hooks\": " + rlGpuHooks + ",");
            json.AppendLine("    \"status\": \"" + safeStatus + "\"");
            json.AppendLine("  },");
            json.AppendLine("  \"compute_buffer_pool\": {");
            json.AppendLine("    \"pooling_enabled\": " + (poolingEn ? "true" : "false") + ",");
            json.AppendLine("    \"retired_count\": " + retiredCnt + ",");
            json.AppendLine("    \"idle_count\": " + idleCnt + ",");
            json.AppendLine("    \"idle_bytes\": " + idleBytes + ",");
            json.AppendLine("    \"max_idle_bytes\": " + ComputeBufferPool.MaxIdleBytes + ",");
            json.AppendLine("    \"rent_hits\": " + rentHits + ",");
            json.AppendLine("    \"rent_misses\": " + rentMisses + ",");
            json.AppendLine("    \"retired_submitted\": " + retiredSub + ",");
            json.AppendLine("    \"pooled_total\": " + pooledTot + ",");
            json.AppendLine("    \"immediate_releases\": " + immRel + ",");
            json.AppendLine("    \"teardown_count\": " + poolTeardowns);
            json.AppendLine("  }");
        }

        private static void WriteTreeInstancerJson(StringBuilder json, CultureInfo ci)
        {
            bool enabled, patched, lodEnabled, bundleOk, tripped;
            string backend, loadError;
            int bundleAssetsCount, nearBatches, lodBatches, nearInsts, lodInsts;
            long fallbacks, flushErrors;
            TreeInstancer.GetExtendedStatsSnapshot(
                out enabled, out patched, out lodEnabled, out backend,
                out bundleOk, out bundleAssetsCount, out loadError,
                out nearBatches, out lodBatches, out nearInsts, out lodInsts,
                out fallbacks, out flushErrors, out tripped);

            int treeRealSubmissions = -1;
            try
            {
                if (TreeManager.exists)
                {
                    DrawCallData td = TreeManager.instance.m_drawCallData;
                    treeRealSubmissions = td.m_defaultCalls + td.m_lodCalls + td.m_overlayCalls;
                }
            }
            catch { }

            long fbOutside, fbNullArg, fbInfoMode, fbPrefabRej, fbLodDis, fbNotElig, fbCap, fbExc, fbReplay;
            int regPrefabs, nearEligPrefabs, lodEligPrefabs, rejPrefabs;
            TreeInstancer.GetFallbackTelemetrySnapshot(
                out fbOutside, out fbNullArg, out fbInfoMode, out fbPrefabRej,
                out fbLodDis, out fbNotElig, out fbCap, out fbExc, out fbReplay,
                out regPrefabs, out nearEligPrefabs, out lodEligPrefabs, out rejPrefabs);

            bool allSourcesEnabled;
            int nearPreTm, nearInTm, lodPreTm, lodInTm;
            long fbCamMismatch;
            TreeInstancer.GetSourceTelemetrySnapshot(
                out allSourcesEnabled, out nearPreTm, out nearInTm,
                out lodPreTm, out lodInTm, out fbCamMismatch);

            string safeErr = (loadError ?? "").Replace("\\", "\\\\").Replace("\"", "'").Replace("\r", " ").Replace("\n", " ");
            json.AppendLine("  \"tree_instancer\": {");
            json.AppendLine("    \"enabled\": " + (enabled ? "true" : "false") + ",");
            json.AppendLine("    \"patched\": " + (patched ? "true" : "false") + ",");
            json.AppendLine("    \"lod_enabled\": " + (lodEnabled ? "true" : "false") + ",");
            json.AppendLine("    \"all_sources_enabled\": " + (allSourcesEnabled ? "true" : "false") + ",");
            json.AppendLine("    \"backend\": \"" + (backend ?? "None").Replace("\"", "'") + "\",");
            json.AppendLine("    \"bundle_ok\": " + (bundleOk ? "true" : "false") + ",");
            json.AppendLine("    \"bundle_assets_count\": " + bundleAssetsCount + ",");
            json.AppendLine("    \"load_error\": \"" + safeErr + "\",");
            json.AppendLine("    \"near_batches\": " + nearBatches + ",");
            json.AppendLine("    \"lod_batches\": " + lodBatches + ",");
            json.AppendLine("    \"near_instanced_draws\": " + nearBatches + ",");
            json.AppendLine("    \"lod_instanced_draws\": " + lodBatches + ",");
            json.AppendLine("    \"near_instances\": " + nearInsts + ",");
            json.AppendLine("    \"lod_instances\": " + lodInsts + ",");
            json.AppendLine("    \"near_staged_before_tree_mgr\": " + nearPreTm + ",");
            json.AppendLine("    \"near_staged_in_tree_mgr\": " + nearInTm + ",");
            json.AppendLine("    \"lod_staged_before_tree_mgr\": " + lodPreTm + ",");
            json.AppendLine("    \"lod_staged_in_tree_mgr\": " + lodInTm + ",");
            json.AppendLine("    \"vanilla_fallbacks\": " + fallbacks + ",");
            json.AppendLine("    \"flush_errors\": " + flushErrors + ",");
            json.AppendLine("    \"tree_real_submissions\": " + treeRealSubmissions + ",");
            json.AppendLine("    \"registered_prefabs\": " + regPrefabs + ",");
            json.AppendLine("    \"near_eligible_prefabs\": " + nearEligPrefabs + ",");
            json.AppendLine("    \"lod_eligible_prefabs\": " + lodEligPrefabs + ",");
            json.AppendLine("    \"rejected_prefabs\": " + rejPrefabs + ",");
            json.AppendLine("    \"fallbacks_by_reason\": {");
            json.AppendLine("      \"outside_window\": " + fbOutside + ",");
            json.AppendLine("      \"null_arg\": " + fbNullArg + ",");
            json.AppendLine("      \"camera_mismatch\": " + fbCamMismatch + ",");
            json.AppendLine("      \"info_mode\": " + fbInfoMode + ",");
            json.AppendLine("      \"prefab_rejected\": " + fbPrefabRej + ",");
            json.AppendLine("      \"lod_disabled\": " + fbLodDis + ",");
            json.AppendLine("      \"not_eligible\": " + fbNotElig + ",");
            json.AppendLine("      \"capacity\": " + fbCap + ",");
            json.AppendLine("      \"exception\": " + fbExc + ",");
            json.AppendLine("      \"flush_replay\": " + fbReplay);
            json.AppendLine("    },");
            json.AppendLine("    \"tripped\": " + (tripped ? "true" : "false"));
            json.AppendLine("  }");
        }

        private static void SetDayTime(float hour)
        {
            if (!SimulationManager.exists)
            {
                WriteDone("ERROR SimulationManager unavailable");
                return;
            }
            try
            {
                SimulationManager sm = SimulationManager.instance;
                if (!_dayTimeSaved)
                {
                    _savedDayTimeOffsetFrames = sm.m_dayTimeOffsetFrames;
                    _savedEnableDayNight = sm.m_enableDayNight;
                    _dayTimeSaved = true;
                }
                float norm = hour % 24f;
                if (norm < 0f) norm += 24f;
                uint dayFrames = SimulationManager.DAYTIME_FRAMES;
                uint targetFrame = (uint)(norm * SimulationManager.DAYTIME_HOUR_TO_FRAME) % dayFrames;
                uint curMod = sm.m_currentFrameIndex % dayFrames;
                sm.m_dayTimeOffsetFrames = (targetFrame + dayFrames - curMod) % dayFrames;
                sm.m_dayTimeFrame = targetFrame;
                sm.m_currentDayTimeHour = norm;
                sm.m_enableDayNight = true;
                string msg = "DAYTIME_SET " + norm.ToString("F2", CultureInfo.InvariantCulture);
                SafetyGuard.Log("RENDER_DIAG " + msg);
                WriteDone(msg);
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("RENDER_DIAG.SetDayTime", ex);
                WriteDone("ERROR SET_DAYTIME " + ex.Message);
            }
        }

        private static void RestoreDayTime()
        {
            if (!_dayTimeSaved) return;
            try
            {
                if (SimulationManager.exists)
                {
                    SimulationManager sm = SimulationManager.instance;
                    sm.m_dayTimeOffsetFrames = _savedDayTimeOffsetFrames;
                    sm.m_enableDayNight = _savedEnableDayNight;
                    uint dayFrames = SimulationManager.DAYTIME_FRAMES;
                    sm.m_dayTimeFrame = (sm.m_currentFrameIndex + sm.m_dayTimeOffsetFrames) % dayFrames;
                    sm.m_currentDayTimeHour = sm.m_dayTimeFrame * SimulationManager.DAYTIME_FRAME_TO_HOUR;
                }
                SafetyGuard.Log("RENDER_DIAG DAYTIME_RESTORED");
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("RENDER_DIAG.RestoreDayTime", ex);
            }
            finally
            {
                _dayTimeSaved = false;
            }
        }

        private static void CaptureScreenshotPng(string rawPath)
        {
            if (string.IsNullOrEmpty(rawPath))
            {
                WriteDone("ERROR CAPTURE_PNG empty path");
                return;
            }
            try
            {
                string dir = Path.GetDirectoryName(rawPath);
                if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir))
                    Directory.CreateDirectory(dir);
                Application.CaptureScreenshot(rawPath);
                SafetyGuard.Log("RENDER_DIAG CAPTURE_PNG queued: " + rawPath);
                WriteDone("SCREENSHOT_QUEUED " + rawPath);
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("RENDER_DIAG.CaptureScreenshotPng", ex);
                WriteDone("ERROR CAPTURE_PNG " + ex.Message);
            }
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
            SaveCameraPose(CameraPosePath);
        }

        public static void SaveCameraPose(string path)
        {
            if (string.IsNullOrEmpty(path))
            {
                WriteDone("ERROR Camera pose path empty");
                return;
            }
            try
            {
                CameraController cc = CameraControllerRef.Get();
                if (cc == null)
                {
                    WriteDone("ERROR CameraController not found");
                    return;
                }
                string dir = Path.GetDirectoryName(path);
                if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir))
                    Directory.CreateDirectory(dir);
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
                File.WriteAllText(path, raw);
                SafetyGuard.Log("RENDER_DIAG saved camera pose to " + path);
                WriteDone("CAMERA_SAVED " + path);
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("RENDER_DIAG.SaveCameraPose", ex);
            }
        }

        public static void SnapCameraPose()
        {
            SnapCameraPose(CameraPosePath);
        }

        public static void SnapCameraPose(string path)
        {
            if (string.IsNullOrEmpty(path))
            {
                WriteDone("ERROR Camera pose path empty");
                return;
            }
            try
            {
                if (!File.Exists(path))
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
                string raw = File.ReadAllText(path);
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
