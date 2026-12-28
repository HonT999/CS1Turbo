using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo
{
    public struct CategoryDrawCalls
    {
        public string Name;
        public int DefaultCalls;
        public int LodCalls;
        public int BatchedCalls;
        public int OverlayCalls;

        public int Total
        {
            get { return DefaultCalls + LodCalls + BatchedCalls + OverlayCalls; }
        }
    }

    public struct ProfilerSnapshot
    {
        public float CurrentFps;
        public float AvgFps;
        public float MinFps;
        public float OnePercentLowFps;
        public float ZeroOnePercentLowFps;
        public float FrameTimeMs;
        public float SimStepMs;
        public float RenderSubmitMs;
        public float SimTicksPerSec;
        public float SimSpeedRatio;
        public int TotalDrawCalls;
        public int DefaultDrawCalls;
        public int LodDrawCalls;
        public int BatchedDrawCalls;
        public int OverlayDrawCalls;
        public float ManagedHeapMB;
        public float WorkingSetMB;
        public float GcAllocKBPerSec;
        public int GcGen0Delta;
        public int GcGen1Delta;
        public int GcGen2Delta;
        public float CpuTotalPct;
        public float CpuMaxCorePct;
        public float Gpu3DPct;
        public float VramDedicatedMB;
        public float VramSharedMB;
        public float CurrentResScale;
        public int ShadowCascades;
        public float ShadowDistance;
        public string Bottleneck;
        public bool IsPaused;
    }

    public class Profiler
    {
        private const int RingSize = 2048;
        private readonly float[] _frameTimesMs = new float[RingSize];
        private readonly float[] _sortScratch = new float[RingSize];
        private int _ringIdx = 0;
        private int _ringCount = 0;

        // Per-frame timing
        private float _smoothedFrameMs = 16.67f;
        private static readonly Stopwatch _simWatch = new Stopwatch();
        private static float _simAccumMs = 0f;
        private static int _simAccumCount = 0;
        private static readonly object _simLock = new object();

        private readonly Stopwatch _renderWatch = new Stopwatch();
        private float _renderAccumMs = 0f;
        private int _renderAccumCount = 0;
        private bool _camHooked = false;

        // Simulation tick tracking
        // Completed SimulationStep calls are ticks, including paused housekeeping.
        // City frames are a separate counter: one tick can advance multiple frames.
        private static long _simTotalTicks = 0;
        private static long _simTotalFrames = 0;
        private long _lastSimTicks = 0;
        private long _lastSimFrames = 0;
        private bool _hasSample = false;
        private float _lastSampleTime = 0f;

        // GC & memory
        private long _lastHeapBytes = 0;
        private int _lastGen0 = 0;
        private int _lastGen1 = 0;
        private int _lastGen2 = 0;
        private Process _selfProc;

        // External telemetry sidecar (written by scripts\telemetry_collector.ps1)
        private string _sidecarPath;
        private float _lastSidecarPoll = -10f;
        private float _extCpuTotal = -1f;
        private float _extCpuMaxCore = -1f;
        private float _extGpu3D = -1f;
        private float _extVramDed = -1f;
        private float _extVramShared = -1f;

        // Draw calls
        private readonly List<CategoryDrawCalls> _categories = new List<CategoryDrawCalls>(16);
        private float _lastDrawCallPoll = -10f;
        private static readonly FieldInfo _renderablesField = typeof(RenderManager).GetField("m_renderables", BindingFlags.Static | BindingFlags.NonPublic | BindingFlags.Public);
        private FastList<IRenderableManager> _cachedRenderables;

#if SPIKE_DIAG
        private const int SpikeRingSize = 64;
        private const float SpikeThresholdMs = 50.0f;
        private struct SpikeSample
        {
            public float RealtimeSec;
            public float FrameMs;
            public float HeapBeforeMB;
            public float HeapAfterMB;
            public int Gen0Delta;
            public int Gen1Delta;
            public int Gen2Delta;
        }
        private readonly SpikeSample[] _spikeRing = new SpikeSample[SpikeRingSize];
        private int _spikeIdx = 0;
        private int _spikeCount = 0;
        private int _prevFrameGen0 = 0;
        private int _prevFrameGen1 = 0;
        private int _prevFrameGen2 = 0;
        private long _prevFrameHeapBytes = 0;
        private bool _hasPrevFrameGc = false;
#endif

        // Recording buffer for benchmark CSV/JSON export
        private bool _recording = false;
        private readonly List<float> _recFrameTimes = new List<float>(4096);
        private readonly List<float> _recSimMs = new List<float>(1024);
        private readonly List<float> _recRenderMs = new List<float>(1024);
        private float _recStartTime = 0f;
        private long _recStartSimTicks = 0;
        private long _recStartSimFrames = 0;

        public ProfilerSnapshot Latest;

        public bool HasValidFrames { get { return _ringCount >= 2 && _hasSample; } }
        public int RecordedFrameCount { get { return _recFrameTimes.Count; } }

        [StructLayout(LayoutKind.Sequential)]
        private struct ProcessMemoryCounters
        {
            public uint Size, PageFaultCount;
            public UIntPtr PeakWorkingSetSize, WorkingSetSize;
            public UIntPtr QuotaPeakPagedPoolUsage, QuotaPagedPoolUsage;
            public UIntPtr QuotaPeakNonPagedPoolUsage, QuotaNonPagedPoolUsage;
            public UIntPtr PagefileUsage, PeakPagefileUsage;
        }

        [DllImport("kernel32.dll")]
        private static extern IntPtr GetCurrentProcess();

        [DllImport("psapi.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetProcessMemoryInfo(IntPtr process,
            ref ProcessMemoryCounters counters, uint size);

        private static readonly uint _pmcSize = (uint)Marshal.SizeOf(typeof(ProcessMemoryCounters));

        private float ReadWorkingSetMB()
        {
            // Direct Win32 query avoids Process.Refresh() (~5.8 ms / ~21.6 KB alloc per call vs ~0.0002 ms / 0 B).
            try
            {
                ProcessMemoryCounters counters = new ProcessMemoryCounters();
                counters.Size = _pmcSize;
                if (GetProcessMemoryInfo(GetCurrentProcess(), ref counters, _pmcSize))
                {
                    ulong bytes = counters.WorkingSetSize.ToUInt64();
                    if (bytes > 0) return bytes / (1024f * 1024f);
                }
            }
            catch { }
            try
            {
                if (_selfProc == null) _selfProc = Process.GetCurrentProcess();
                _selfProc.Refresh();
                long bytes = _selfProc.WorkingSet64;
                if (bytes > 0) return bytes / (1024f * 1024f);
            }
            catch { }
            return -1f; // Unavailable, never a misleading zero-byte process.
        }

        private static void ReadSimCounters(out long ticks, out long frames)
        {
            lock (_simLock)
            {
                ticks = _simTotalTicks;
                frames = _simTotalFrames;
            }
        }

        public IList<CategoryDrawCalls> Categories
        {
            get { return _categories; }
        }

        public float SmoothedFps
        {
            get { return _smoothedFrameMs > 0.01f ? (1000f / _smoothedFrameMs) : 0f; }
        }

        public Profiler()
        {
            _sidecarPath = Path.Combine(SafetyGuard.DataDir, "hw_telemetry.txt");
            try
            {
                _lastHeapBytes = GC.GetTotalMemory(false);
                _lastGen0 = GC.CollectionCount(0);
                _lastGen1 = GC.CollectionCount(1);
                _lastGen2 = GC.CollectionCount(2);
            }
            catch { }
            Latest.WorkingSetMB = -1f;
            Latest.Bottleneck = "Warming up";
            Latest.CpuTotalPct = -1f;
            Latest.CpuMaxCorePct = -1f;
            Latest.Gpu3DPct = -1f;
            Latest.VramDedicatedMB = -1f;
            Latest.VramSharedMB = -1f;
        }

        public void PatchSimTiming(Harmony harmony)
        {
            if (harmony == null) return;
            SafetyGuard.RunSafe("Profiler.SimPatch", delegate
            {
                MethodInfo m = typeof(SimulationManager).GetMethod("SimulationStep",
                    BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
                if (m == null) return;
                MethodInfo pre = typeof(Profiler).GetMethod("SimPrefix", BindingFlags.Static | BindingFlags.NonPublic);
                MethodInfo post = typeof(Profiler).GetMethod("SimPostfix", BindingFlags.Static | BindingFlags.NonPublic);
                harmony.Patch(m, new HarmonyMethod(pre), new HarmonyMethod(post), null, null);
                SafetyGuard.Log("Profiler patched SimulationManager.SimulationStep");
            });
        }

        private static void SimPrefix(SimulationManager __instance, out uint __state)
        {
            __state = __instance.m_currentFrameIndex;
            _simWatch.Reset();
            _simWatch.Start();
        }

        private static void SimPostfix(SimulationManager __instance, uint __state)
        {
            _simWatch.Stop();
            float ms = (float)(_simWatch.ElapsedTicks * 1000.0 / Stopwatch.Frequency);
            lock (_simLock)
            {
                _simAccumMs += ms;
                _simAccumCount++;
                _simTotalTicks++;
                _simTotalFrames += unchecked(__instance.m_currentFrameIndex - __state);
            }
        }

        public void AttachCameraCallbacks()
        {
            if (_camHooked) return;
            Camera.onPreCull += OnCameraPreCull;
            Camera.onPostRender += OnCameraPostRender;
            _camHooked = true;
        }

        public void DetachCameraCallbacks()
        {
            if (!_camHooked) return;
            Camera.onPreCull -= OnCameraPreCull;
            Camera.onPostRender -= OnCameraPostRender;
            _camHooked = false;
        }

        private void OnCameraPreCull(Camera cam)
        {
            if (cam == Camera.main)
            {
                _renderWatch.Reset();
                _renderWatch.Start();
            }
        }

        private void OnCameraPostRender(Camera cam)
        {
            if (cam == Camera.main && _renderWatch.IsRunning)
            {
                _renderWatch.Stop();
                _renderAccumMs += (float)(_renderWatch.ElapsedTicks * 1000.0 / Stopwatch.Frequency);
                _renderAccumCount++;
            }
        }

        public void ResetRingBuffer()
        {
            _ringIdx = 0;
            _ringCount = 0;
            _hasSample = false;
            _lastDrawCallPoll = -10f;
            _cachedRenderables = null;
#if SPIKE_DIAG
            _spikeIdx = 0;
            _spikeCount = 0;
            _hasPrevFrameGc = false;
#endif
            lock (_simLock)
            {
                _lastSimTicks = _simTotalTicks;
                _lastSimFrames = _simTotalFrames;
                _simAccumMs = 0f;
                _simAccumCount = 0;
            }
            _renderAccumMs = 0f;
            _renderAccumCount = 0;
            // Match GC deltas to the new sample interval, excluding warmup allocations.
            try
            {
                _lastHeapBytes = GC.GetTotalMemory(false);
                _lastGen0 = GC.CollectionCount(0);
                _lastGen1 = GC.CollectionCount(1);
                _lastGen2 = GC.CollectionCount(2);
            }
            catch { }
            _lastSampleTime = Time.realtimeSinceStartup;
        }

        public void StartRecording()
        {
            _recFrameTimes.Clear();
            _recSimMs.Clear();
            _recRenderMs.Clear();
            _recStartTime = Time.realtimeSinceStartup;
            ReadSimCounters(out _recStartSimTicks, out _recStartSimFrames);
            _recording = true;
        }

        public ProfilerSnapshot StopRecording(out float[] rawFrameTimesMs)
        {
            _recording = false;
            float elapsed = Mathf.Max(0.001f, Time.realtimeSinceStartup - _recStartTime);
            rawFrameTimesMs = _recFrameTimes.ToArray();
            ProfilerSnapshot snap = Latest;
            ComputePercentiles(rawFrameTimesMs, rawFrameTimesMs.Length, out snap.AvgFps, out snap.MinFps, out snap.OnePercentLowFps, out snap.ZeroOnePercentLowFps, out snap.FrameTimeMs);
            if (_recSimMs.Count > 0)
            {
                float s = 0f;
                for (int i = 0; i < _recSimMs.Count; i++) s += _recSimMs[i];
                snap.SimStepMs = s / _recSimMs.Count;
            }
            if (_recRenderMs.Count > 0)
            {
                float r = 0f;
                for (int i = 0; i < _recRenderMs.Count; i++) r += _recRenderMs[i];
                snap.RenderSubmitMs = r / _recRenderMs.Count;
            }
            long ticks, frames;
            ReadSimCounters(out ticks, out frames);
            snap.SimTicksPerSec = (ticks - _recStartSimTicks) / elapsed;
            snap.SimSpeedRatio = (frames - _recStartSimFrames) / elapsed / 60f;
            if (SimulationManager.exists)
                snap.IsPaused = SimulationManager.instance.SimulationPaused || SimulationManager.instance.ForcedSimulationPaused;
#if SPIKE_DIAG
            FlushSpikeDiagnostics("StopRecording");
#endif
            return snap;
        }

        public void OnFrameUpdate(TurboConfig cfg, float currentResScale)
        {
            OnFrameUpdate(cfg, currentResScale, true);
        }

        public void OnFrameUpdate(TurboConfig cfg, float currentResScale, bool needExtendedStats)
        {
            float dt = Time.unscaledDeltaTime;
            if (!(dt > 0f && dt <= 1.0f)) return;

            float ms = dt * 1000f;
#if SPIKE_DIAG
            RecordSpikeIfNeeded(ms, Time.realtimeSinceStartup);
#endif
            _frameTimesMs[_ringIdx] = ms;
            _ringIdx = (_ringIdx + 1) % RingSize;
            if (_ringCount < RingSize) _ringCount++;

            _smoothedFrameMs = _smoothedFrameMs * 0.90f + ms * 0.10f;

            if (_recording)
            {
                _recFrameTimes.Add(ms);
            }

            float now = Time.realtimeSinceStartup;
            if (now - _lastDrawCallPoll >= 0.5f)
            {
                float elapsed = Mathf.Max(0.001f, now - _lastSampleTime);
                _lastSampleTime = now;
                _lastDrawCallPoll = now;

#if GC_PERCENTILES
                ComputeInto(_frameTimesMs, _ringCount, _sortScratch, out Latest.AvgFps, out Latest.MinFps, out Latest.OnePercentLowFps, out Latest.ZeroOnePercentLowFps, out Latest.FrameTimeMs);
#else
                ComputePercentiles(_frameTimesMs, _ringCount, out Latest.AvgFps, out Latest.MinFps, out Latest.OnePercentLowFps, out Latest.ZeroOnePercentLowFps, out Latest.FrameTimeMs);
#endif
                Latest.CurrentFps = 1000f / Mathf.Max(0.01f, _smoothedFrameMs);

                // Simulation step time
                float simMs = 0f;
                int simCnt = 0;
                lock (_simLock)
                {
                    simMs = _simAccumMs;
                    simCnt = _simAccumCount;
                    _simAccumMs = 0f;
                    _simAccumCount = 0;
                }
                if (simCnt > 0)
                {
                    Latest.SimStepMs = simMs / simCnt;
                    if (_recording) _recSimMs.Add(Latest.SimStepMs);
                }
                else
                {
                    Latest.SimStepMs = 0f;
                }

                // Render submit time
                if (_renderAccumCount > 0)
                {
                    Latest.RenderSubmitMs = _renderAccumMs / _renderAccumCount;
                    if (_recording) _recRenderMs.Add(Latest.RenderSubmitMs);
                    _renderAccumMs = 0f;
                    _renderAccumCount = 0;
                }

                // Use the synchronized SimulationStep totals, not a city-frame index
                // that remains unchanged during paused housekeeping ticks.
                long ticks, frames;
                ReadSimCounters(out ticks, out frames);
                Latest.SimTicksPerSec = (ticks - _lastSimTicks) / elapsed;
                Latest.SimSpeedRatio = (frames - _lastSimFrames) / elapsed / 60f;
                _lastSimTicks = ticks;
                _lastSimFrames = frames;
                if (SimulationManager.exists)
                    Latest.IsPaused = SimulationManager.instance.SimulationPaused || SimulationManager.instance.ForcedSimulationPaused;

                // GC & memory
                try
                {
                    long heap = GC.GetTotalMemory(false);
                    long dHeap = heap - _lastHeapBytes;
                    _lastHeapBytes = heap;
                    Latest.ManagedHeapMB = heap / (1024f * 1024f);
                    Latest.GcAllocKBPerSec = dHeap > 0 ? (dHeap / 1024f / elapsed) : 0f;
                    int g0 = GC.CollectionCount(0);
                    int g1 = GC.CollectionCount(1);
                    int g2 = GC.CollectionCount(2);
                    Latest.GcGen0Delta = g0 - _lastGen0;
                    Latest.GcGen1Delta = g1 - _lastGen1;
                    Latest.GcGen2Delta = g2 - _lastGen2;
                    _lastGen0 = g0;
                    _lastGen1 = g1;
                    _lastGen2 = g2;

                }
                catch { }

                bool collectExtended = needExtendedStats || _recording;
                if (collectExtended)
                {
                    Latest.WorkingSetMB = ReadWorkingSetMB();

                    // Draw calls per manager
                    if (cfg.EnableDrawCallProfiler)
                    {
                        PollDrawCalls();
                    }

                    // Sidecar HW telemetry
                    if (now - _lastSidecarPoll >= cfg.TelemetryPollIntervalSec)
                    {
                        _lastSidecarPoll = now;
                        PollExternalTelemetry(cfg.TelemetryPollIntervalSec);
                    }
                }

                Latest.CurrentResScale = currentResScale;
                Latest.ShadowCascades = QualitySettings.shadowCascades;
                Latest.ShadowDistance = QualitySettings.shadowDistance;

                Latest.CpuTotalPct = _extCpuTotal;
                Latest.CpuMaxCorePct = _extCpuMaxCore;
                Latest.Gpu3DPct = _extGpu3D;
                Latest.VramDedicatedMB = _extVramDed;
                Latest.VramSharedMB = _extVramShared;

                Latest.Bottleneck = ClassifyBottleneck(Latest);
                _hasSample = true;
            }
        }

#if SPIKE_DIAG
        private void RecordSpikeIfNeeded(float ms, float realtimeSec)
        {
            try
            {
                int g0 = GC.CollectionCount(0);
                int g1 = GC.CollectionCount(1);
                int g2 = GC.CollectionCount(2);
                long heap = GC.GetTotalMemory(false);
                if (_hasPrevFrameGc && ms >= SpikeThresholdMs)
                {
                    SpikeSample s;
                    s.RealtimeSec = realtimeSec;
                    s.FrameMs = ms;
                    s.HeapBeforeMB = _prevFrameHeapBytes / (1024f * 1024f);
                    s.HeapAfterMB = heap / (1024f * 1024f);
                    s.Gen0Delta = g0 - _prevFrameGen0;
                    s.Gen1Delta = g1 - _prevFrameGen1;
                    s.Gen2Delta = g2 - _prevFrameGen2;
                    _spikeRing[_spikeIdx] = s;
                    _spikeIdx = (_spikeIdx + 1) % SpikeRingSize;
                    if (_spikeCount < SpikeRingSize) _spikeCount++;
                }
                _prevFrameGen0 = g0;
                _prevFrameGen1 = g1;
                _prevFrameGen2 = g2;
                _prevFrameHeapBytes = heap;
                _hasPrevFrameGc = true;
            }
            catch { }
        }

        public string FlushSpikeDiagnostics(string reason)
        {
            return FlushSpikeDiagnosticsTo(Path.Combine(SafetyGuard.DataDir, "CS1Turbo_Spikes.csv"), reason);
        }

        internal string FlushSpikeDiagnosticsTo(string path, string reason)
        {
            if (_spikeCount == 0) return null;
            try
            {
                StringBuilder sb = new StringBuilder();
                CultureInfo ci = CultureInfo.InvariantCulture;
                sb.AppendLine("# CS1Turbo Spike Diagnostics (reason=" + reason + ") - Note: GC deltas during a long frame show temporal correlation only, not proof of causality.");
                sb.AppendLine("realtime_s,frame_ms,gen0_delta,gen1_delta,gen2_delta,heap_before_mb,heap_after_mb");
                int start = _spikeCount < SpikeRingSize ? 0 : _spikeIdx;
                for (int i = 0; i < _spikeCount; i++)
                {
                    SpikeSample s = _spikeRing[(start + i) % SpikeRingSize];
                    sb.AppendLine(
                        s.RealtimeSec.ToString("F3", ci) + "," +
                        s.FrameMs.ToString("F2", ci) + "," +
                        s.Gen0Delta + "," +
                        s.Gen1Delta + "," +
                        s.Gen2Delta + "," +
                        s.HeapBeforeMB.ToString("F2", ci) + "," +
                        s.HeapAfterMB.ToString("F2", ci));
                }
                File.WriteAllText(path, sb.ToString());
                _spikeCount = 0;
                _spikeIdx = 0;
                return path;
            }
            catch { return null; }
        }
#endif

        private void PollDrawCalls()
        {
            if (SafetyGuard.IsTripped("Profiler.DrawCalls")) return;
            try
            {
                _categories.Clear();
                int totDef = 0, totLod = 0, totBat = 0, totOvr = 0;
                if (_cachedRenderables == null && _renderablesField != null)
                    _cachedRenderables = _renderablesField.GetValue(null) as FastList<IRenderableManager>;
                FastList<IRenderableManager> renderables = _cachedRenderables;
                if (renderables == null || renderables.m_buffer == null) return;
                for (int i = 0; i < renderables.m_size; i++)
                {
                    IRenderableManager rm = renderables.m_buffer[i];
                    if (rm == null) continue;
                    DrawCallData d = rm.GetDrawCallData();
                    CategoryDrawCalls c;
                    c.Name = rm.GetName();
                    c.DefaultCalls = d.m_defaultCalls;
                    c.LodCalls = d.m_lodCalls;
                    c.BatchedCalls = d.m_batchedCalls;
                    c.OverlayCalls = d.m_overlayCalls;
                    _categories.Add(c);
                    totDef += d.m_defaultCalls;
                    totLod += d.m_lodCalls;
                    totBat += d.m_batchedCalls;
                    totOvr += d.m_overlayCalls;
                }
                Latest.DefaultDrawCalls = totDef;
                Latest.LodDrawCalls = totLod;
                Latest.BatchedDrawCalls = totBat;
                Latest.OverlayDrawCalls = totOvr;
                Latest.TotalDrawCalls = totDef + totLod + totBat + totOvr;
                SafetyGuard.RecordSuccess("Profiler.DrawCalls");
            }
            catch (Exception ex)
            {
                SafetyGuard.RecordError("Profiler.DrawCalls", ex);
            }
        }

        private void PollExternalTelemetry(float interval)
        {
            try
            {
                // Legacy five-column format has no timestamp. Use mtime instead of File.Exists.
                double age = (DateTime.UtcNow - File.GetLastWriteTimeUtc(_sidecarPath)).TotalSeconds;
                if (age >= -1 && age <= Math.Max(5.0, 3.0 * interval))
                {
                    string[] parts = File.ReadAllText(_sidecarPath).Trim().Split(',');
                    if (parts.Length == 5 &&
                        ReadCounter(parts[0], 100f, out _extCpuTotal) &&
                        ReadCounter(parts[1], 100f, out _extCpuMaxCore) &&
                        ReadCounter(parts[2], 100f, out _extGpu3D) &&
                        ReadCounter(parts[3], float.MaxValue, out _extVramDed) &&
                        ReadCounter(parts[4], float.MaxValue, out _extVramShared)) return;
                }
            }
            catch { }
            _extCpuTotal = _extCpuMaxCore = _extGpu3D = _extVramDed = _extVramShared = -1f;
        }

        private static bool ReadCounter(string text, float max, out float value)
        {
            return float.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out value)
                && value >= 0f && value <= max;
        }

        public static void ComputePercentiles(float[] source, int count, out float avgFps, out float minFps, out float onePctLow, out float zeroOnePctLow, out float avgFrameMs)
#if GC_PERCENTILES
        {
            // One-off exports may exceed RingSize and must not share live scratch storage.
            ComputeInto(source, count, count > 0 ? new float[count] : null,
                out avgFps, out minFps, out onePctLow, out zeroOnePctLow, out avgFrameMs);
        }

        private static void ComputeInto(float[] source, int count, float[] arr,
            out float avgFps, out float minFps, out float onePctLow, out float zeroOnePctLow, out float avgFrameMs)
#endif
        {
            if (count <= 0)
            {
                avgFps = 0f; minFps = 0f; onePctLow = 0f; zeroOnePctLow = 0f; avgFrameMs = 0f;
                return;
            }
#if !GC_PERCENTILES
            float[] arr = new float[count];
#endif
            double sum = 0.0;
            for (int i = 0; i < count; i++)
            {
                arr[i] = source[i];
                sum += source[i];
            }
#if GC_PERCENTILES
            Array.Sort(arr, 0, count);
#else
            Array.Sort(arr);
#endif
            avgFrameMs = (float)(sum / count);
            avgFps = avgFrameMs > 0.01f ? (1000f / avgFrameMs) : 0f;
            float worst = arr[count - 1];
            minFps = worst > 0.01f ? (1000f / worst) : 0f;

            // Average of worst 1% frames (standard 1% low metric)
            int n1 = Math.Max(1, (int)Math.Ceiling(count * 0.01));
            double sum1 = 0.0;
            for (int i = count - n1; i < count; i++) sum1 += arr[i];
            onePctLow = (float)(1000.0 / Math.Max(0.01, sum1 / n1));

            int n01 = Math.Max(1, (int)Math.Ceiling(count * 0.001));
            double sum01 = 0.0;
            for (int i = count - n01; i < count; i++) sum01 += arr[i];
            zeroOnePctLow = (float)(1000.0 / Math.Max(0.01, sum01 / n01));
        }

        public static string ClassifyBottleneck(ProfilerSnapshot s)
        {
            if (s.VramSharedMB >= 512f && s.VramDedicatedMB >= 3500f)
                return "VRAM / PCIe 3.0 x4 Spill";
            if (s.GcGen2Delta > 0)
                return "GC Spike (Gen2)";
            if (s.Gpu3DPct >= 90f && s.CpuMaxCorePct >= 0f && s.CpuMaxCorePct < 88f)
                return "GPU Fill / Shader";
            if (s.CpuMaxCorePct >= 88f && s.Gpu3DPct >= 0f && s.Gpu3DPct < 85f)
                return s.SimStepMs > 8f ? "CPU Simulation" : "CPU Main Thread";
            if (s.SimStepMs > s.FrameTimeMs * 0.55f && s.SimStepMs > 6f)
                return "CPU Simulation";
            if (s.TotalDrawCalls > 5000 && s.RenderSubmitMs > s.FrameTimeMs * 0.45f)
                return "Draw Call / Render Submit";
            if (s.Gpu3DPct >= 92f && s.CpuMaxCorePct >= 88f)
                return "CPU + GPU Bound";
            return "Balanced";
        }

        public string ExportSnapshotJson(string tag)
        {
            string ts = DateTime.Now.ToString("yyyyMMdd_HHmmss");
            string file = Path.Combine(SafetyGuard.ExportDir, "cs1turbo_snapshot_" + tag + "_" + ts + ".json");
            StringBuilder sb = new StringBuilder();
            CultureInfo ci = CultureInfo.InvariantCulture;
            sb.AppendLine("{");
            sb.AppendLine("  \"timestamp\": \"" + DateTime.Now.ToString("o") + "\",");
            sb.AppendLine("  \"tag\": \"" + EscapeJson(tag) + "\",");
            sb.AppendLine("  \"avg_fps\": " + Latest.AvgFps.ToString("F2", ci) + ",");
            sb.AppendLine("  \"min_fps\": " + Latest.MinFps.ToString("F2", ci) + ",");
            sb.AppendLine("  \"low_1pct_fps\": " + Latest.OnePercentLowFps.ToString("F2", ci) + ",");
            sb.AppendLine("  \"low_01pct_fps\": " + Latest.ZeroOnePercentLowFps.ToString("F2", ci) + ",");
            sb.AppendLine("  \"frame_time_ms\": " + Latest.FrameTimeMs.ToString("F3", ci) + ",");
            sb.AppendLine("  \"sim_step_ms\": " + Latest.SimStepMs.ToString("F3", ci) + ",");
            sb.AppendLine("  \"render_submit_ms\": " + Latest.RenderSubmitMs.ToString("F3", ci) + ",");
            sb.AppendLine("  \"sim_ticks_per_sec\": " + Latest.SimTicksPerSec.ToString("F2", ci) + ",");
            sb.AppendLine("  \"total_draw_calls\": " + Latest.TotalDrawCalls + ",");
            sb.AppendLine("  \"default_draw_calls\": " + Latest.DefaultDrawCalls + ",");
            sb.AppendLine("  \"lod_draw_calls\": " + Latest.LodDrawCalls + ",");
            sb.AppendLine("  \"batched_draw_calls\": " + Latest.BatchedDrawCalls + ",");
            sb.AppendLine("  \"overlay_draw_calls\": " + Latest.OverlayDrawCalls + ",");
            sb.AppendLine("  \"managed_heap_mb\": " + Latest.ManagedHeapMB.ToString("F1", ci) + ",");
            sb.AppendLine("  \"working_set_mb\": " + Latest.WorkingSetMB.ToString("F1", ci) + ",");
            sb.AppendLine("  \"gc_alloc_kb_s\": " + Latest.GcAllocKBPerSec.ToString("F1", ci) + ",");
            sb.AppendLine("  \"cpu_total_pct\": " + Latest.CpuTotalPct.ToString("F1", ci) + ",");
            sb.AppendLine("  \"cpu_max_core_pct\": " + Latest.CpuMaxCorePct.ToString("F1", ci) + ",");
            sb.AppendLine("  \"gpu_3d_pct\": " + Latest.Gpu3DPct.ToString("F1", ci) + ",");
            sb.AppendLine("  \"vram_dedicated_mb\": " + Latest.VramDedicatedMB.ToString("F1", ci) + ",");
            sb.AppendLine("  \"vram_shared_mb\": " + Latest.VramSharedMB.ToString("F1", ci) + ",");
            sb.AppendLine("  \"shadow_cascades\": " + Latest.ShadowCascades + ",");
            sb.AppendLine("  \"shadow_distance\": " + Latest.ShadowDistance.ToString("F1", ci) + ",");
            sb.AppendLine("  \"res_scale\": " + Latest.CurrentResScale.ToString("F3", ci) + ",");
            sb.AppendLine("  \"bottleneck\": \"" + EscapeJson(Latest.Bottleneck) + "\",");
            sb.AppendLine("  \"categories\": [");
            for (int i = 0; i < _categories.Count; i++)
            {
                CategoryDrawCalls c = _categories[i];
                string comma = (i + 1 < _categories.Count) ? "," : "";
                sb.AppendLine("    {\"name\":\"" + EscapeJson(c.Name) + "\",\"default\":" + c.DefaultCalls + ",\"lod\":" + c.LodCalls + ",\"batched\":" + c.BatchedCalls + ",\"overlay\":" + c.OverlayCalls + ",\"total\":" + c.Total + "}" + comma);
            }
            sb.AppendLine("  ]");
            sb.AppendLine("}");
            File.WriteAllText(file, sb.ToString());
            SafetyGuard.Log("Exported profiler snapshot to " + file);
            return file;
        }

        public static string EscapeJson(string s)
        {
            if (s == null) return "";
            return s.Replace("\\", "\\\\").Replace("\"", "\\\"");
        }
    }
}
