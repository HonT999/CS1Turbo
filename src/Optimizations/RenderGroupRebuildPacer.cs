using System;
using System.Diagnostics;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Threading;
using HarmonyLib;

namespace CS1Turbo.Optimizations
{
    /// <summary>
    /// Clean-room opt-in B-03 optimization:
    /// Time-slices existing-mesh RenderGroup.UpdateMesh and MegaRenderGroup.UpdateMesh rebuilds
    /// inside RenderManager.LateUpdate with tree-atlas rebake collision avoidance.
    /// Guarantees:
    ///   - Brand-new / empty layers (m_mesh == null) always build immediately (zero black holes).
    ///   - Child RenderGroup.UpdateMesh calls inside an approved MegaRenderGroup.UpdateMesh never defer.
    ///   - Calls outside RenderManager.LateUpdate or off the main thread always pass through.
    ///   - At least 1 rebuild per non-collision frame (guaranteed forward progress).
    ///   - Tree atlas rebake frames (>= 3.0 ms) defer existing-mesh rebuilds up to 2 consecutive frames,
    ///     then force 1 rebuild on the 3rd frame to prevent starvation during continuous camera spin.
    /// Strictly C# 3.0 / .NET 3.5 with zero heap allocations on hot paths.
    /// </summary>
    public static class RenderGroupRebuildPacer
    {
        private const string SafetyModule = "RenderGroupRebuildPacer";

        public const float DefaultBudgetMs = 4.0f;
        public const float MinBudgetMs = 1.0f;
        public const float MaxBudgetMs = 16.0f;
        public const float TreeCollisionThresholdMs = 3.0f;
        public const int MaxConsecutiveCollisionSkips = 2;
        private const int MaxConsecutiveErrors = 3;

        // Harmony priorities nested cleanly with TreeAtlasThrottle (800/0),
        // RenderDiagProfiler (400/400), and TreeInstancer.BeginRenderingPostfix (Last).
        // Frames the RenderManager render loop via UpdateColorMap (Prefix) and LightSystem.EndRendering
        // (Finalizer) instead of MonoBehaviour.LateUpdate so FPS Booster / PatchLoader renames cannot break it.
        public const int FrameBeginPrefixPriority = Priority.First;         // 800
        public const int FrameEndFinalizerPriority = Priority.Last;         // 0
        public const int TreeBeginPrefixPriority = Priority.VeryHigh;       // 700
        public const int TreeBeginFinalizerPriority = Priority.VeryLow;     // 100
        public const int UpdateMeshPrefixPriority = Priority.High;          // 600
        public const int UpdateMeshFinalizerPriority = Priority.Low;        // 300
        public const int MegaUpdateMeshPrefixPriority = Priority.High;      // 600
        public const int MegaUpdateMeshFinalizerPriority = Priority.Low;    // 300

        private static bool _isPatched = false;
        private static bool _runtimeEnabled = false;
        private static bool _tripped = false;
        private static int _mainThreadId = -1;
        private static string _installStatus = "not_installed";
        private static int _errorCount = 0;

        private static float _budgetMs = DefaultBudgetMs;
        private static long _budgetTicks = (long)(DefaultBudgetMs * (Stopwatch.Frequency / 1000.0));
        private static long _treeCollisionTicks = (long)(TreeCollisionThresholdMs * (Stopwatch.Frequency / 1000.0));

        // Per-frame state (main thread only)
        private static bool _inLateUpdate = false;
        private static bool _inMegaUpdateMesh = false;
        private static long _frameRebuildTicks = 0L;
        private static int _rebuildsThisFrame = 0;
        private static long _treeBeginStartTicks = 0L;
        private static bool _treeAtlasHeavyThisFrame = false;
        private static bool _skippedDueToCollisionThisFrame = false;
        private static int _consecutiveCollisionSkipFrames = 0;

        // Zero-alloc telemetry counters
        private static long _rebuildsCompleted = 0L;
        private static long _rebuildsDeferred = 0L;
        private static long _megaRebuildsCompleted = 0L;
        private static long _megaRebuildsDeferred = 0L;
        private static long _newMeshImmediate = 0L;
        private static long _treeCollisionFrames = 0L;
        private static long _maxRebuildTicks = 0L;
        private static long _totalRebuildTicks = 0L;

        public static bool IsPatched { get { return _isPatched; } }
        public static bool IsRuntimeEnabled { get { return _runtimeEnabled; } }
        public static bool IsTripped { get { return _tripped; } }
        public static float BudgetMs { get { return _budgetMs; } }
        public static string InstallStatus { get { return _installStatus; } }
        public static long RebuildsCompleted { get { return _rebuildsCompleted; } }
        public static long RebuildsDeferred { get { return _rebuildsDeferred; } }
        public static long MegaRebuildsCompleted { get { return _megaRebuildsCompleted; } }
        public static long MegaRebuildsDeferred { get { return _megaRebuildsDeferred; } }
        public static long NewMeshImmediate { get { return _newMeshImmediate; } }
        public static long TreeCollisionFrames { get { return _treeCollisionFrames; } }
        public static double MaxRebuildMs { get { return _maxRebuildTicks * (1000.0 / Stopwatch.Frequency); } }

        internal static bool IsInMegaUpdateMeshForTest { get { return _inMegaUpdateMesh; } }
        internal static int ConsecutiveCollisionSkipFramesForTest { get { return _consecutiveCollisionSkipFrames; } }

        private static float ClampBudget(float raw)
        {
            if (float.IsNaN(raw) || float.IsInfinity(raw)) return DefaultBudgetMs;
            if (raw < MinBudgetMs) return MinBudgetMs;
            if (raw > MaxBudgetMs) return MaxBudgetMs;
            return raw;
        }

        private static void RecomputeTickThresholds(float budgetMs)
        {
            _budgetMs = ClampBudget(budgetMs);
            double ticksPerMs = Stopwatch.Frequency / 1000.0;
            _budgetTicks = (long)(_budgetMs * ticksPerMs);
            _treeCollisionTicks = (long)(TreeCollisionThresholdMs * ticksPerMs);
        }

        public static void UpdateConfig(TurboConfig cfg)
        {
            float rawBudget = (cfg != null) ? cfg.RebuildBudgetMs : DefaultBudgetMs;
            RecomputeTickThresholds(rawBudget);
            _runtimeEnabled = cfg != null &&
                cfg.Enabled &&
                cfg.EnableRenderGroupRebuildPacer &&
                _isPatched &&
                !_tripped &&
                !CS1TurboRuntime.SafeModeActive;
        }

        public static void ResetSessionCache()
        {
            _inLateUpdate = false;
            _inMegaUpdateMesh = false;
            _frameRebuildTicks = 0L;
            _rebuildsThisFrame = 0;
            _treeBeginStartTicks = 0L;
            _treeAtlasHeavyThisFrame = false;
            _skippedDueToCollisionThisFrame = false;
            _consecutiveCollisionSkipFrames = 0;
            _rebuildsCompleted = 0L;
            _rebuildsDeferred = 0L;
            _megaRebuildsCompleted = 0L;
            _megaRebuildsDeferred = 0L;
            _newMeshImmediate = 0L;
            _treeCollisionFrames = 0L;
            _maxRebuildTicks = 0L;
            _totalRebuildTicks = 0L;
            _errorCount = 0;
        }

        public static void ResetMaxRebuildWindow()
        {
            _maxRebuildTicks = 0L;
        }

        internal static void ResetPatchState()
        {
            _isPatched = false;
            _runtimeEnabled = false;
            _tripped = false;
            _installStatus = "not_installed";
            ResetSessionCache();
        }

        internal static void ConfigureForTest(bool patched, bool runtimeEnabled, float budgetMs)
        {
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _isPatched = patched;
            _tripped = false;
            RecomputeTickThresholds(budgetMs);
            _runtimeEnabled = runtimeEnabled && patched;
            _installStatus = patched ? "test_configured" : "not_installed";
        }

        internal static void ResetTestState()
        {
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _isPatched = false;
            _runtimeEnabled = false;
            _tripped = false;
            _installStatus = "not_installed";
            RecomputeTickThresholds(DefaultBudgetMs);
            ResetSessionCache();
        }

        internal static void SimulateElapsedRebuildMsForTest(float ms)
        {
            if (ms < 0f) ms = 0f;
            long ticks = (long)(ms * (Stopwatch.Frequency / 1000.0));
            _frameRebuildTicks += ticks;
            _totalRebuildTicks += ticks;
            if (ticks > _maxRebuildTicks) _maxRebuildTicks = ticks;
            _rebuildsThisFrame++;
        }

        internal static void SimulateTreeBeginMsForTest(float ms)
        {
            long ticks = (long)(ms * (Stopwatch.Frequency / 1000.0));
            if (ticks >= _treeCollisionTicks)
            {
                _treeAtlasHeavyThisFrame = true;
                _treeCollisionFrames++;
            }
        }

        internal static void SimulateErrorForTest()
        {
            RecordError(new InvalidOperationException("Simulated test error"));
        }

        public static void GetStatsSnapshot(
            out bool enabled,
            out bool patched,
            out bool tripped,
            out float budgetMs,
            out long rebuildsCompleted,
            out long rebuildsDeferred,
            out long megaRebuildsCompleted,
            out long megaRebuildsDeferred,
            out long newMeshImmediate,
            out long treeCollisionFrames,
            out double maxRebuildMs,
            out double totalRebuildMs,
            out int errors,
            out string status)
        {
            double tickToMs = 1000.0 / Stopwatch.Frequency;
            enabled = _runtimeEnabled;
            patched = _isPatched;
            tripped = _tripped;
            budgetMs = _budgetMs;
            rebuildsCompleted = _rebuildsCompleted;
            rebuildsDeferred = _rebuildsDeferred;
            megaRebuildsCompleted = _megaRebuildsCompleted;
            megaRebuildsDeferred = _megaRebuildsDeferred;
            newMeshImmediate = _newMeshImmediate;
            treeCollisionFrames = _treeCollisionFrames;
            maxRebuildMs = _maxRebuildTicks * tickToMs;
            totalRebuildMs = _totalRebuildTicks * tickToMs;
            errors = _errorCount;
            status = _installStatus;
        }

        public static void InstallPatches(Harmony harmony, TurboConfig cfg)
        {
            if (_isPatched || harmony == null || cfg == null || !cfg.Enabled ||
                !cfg.EnableRenderGroupRebuildPacer || CS1TurboRuntime.SafeModeActive)
                return;

            const BindingFlags instFlags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
            const BindingFlags statFlags = BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic;

            MethodInfo[] installedTargets = new MethodInfo[8];
            MethodInfo[] installedPatches = new MethodInfo[8];
            int installedCount = 0;

            try
            {
                MethodInfo mFrameBegin = typeof(RenderManager).GetMethod("UpdateColorMap", instFlags, null, Type.EmptyTypes, null);
                if (mFrameBegin == null || mFrameBegin.ReturnType != typeof(void))
                    throw new MissingMethodException("RenderManager", "UpdateColorMap");

                MethodInfo mFrameEnd = typeof(LightSystem).GetMethod("EndRendering", instFlags, null,
                    new Type[] { typeof(RenderManager.CameraInfo) }, null);
                if (mFrameEnd == null || mFrameEnd.ReturnType != typeof(void))
                    throw new MissingMethodException("LightSystem", "EndRendering");

                MethodInfo mTreeBegin = typeof(TreeManager).GetMethod("BeginRenderingImpl", instFlags, null,
                    new Type[] { typeof(RenderManager.CameraInfo) }, null);
                if (mTreeBegin == null || mTreeBegin.ReturnType != typeof(void))
                    throw new MissingMethodException("TreeManager", "BeginRenderingImpl");

                MethodInfo mUpdateMesh = typeof(RenderGroup).GetMethod("UpdateMesh", instFlags, null,
                    new Type[] { typeof(RenderGroup.MeshLayer) }, null);
                if (mUpdateMesh == null || mUpdateMesh.ReturnType != typeof(void))
                    throw new MissingMethodException("RenderGroup", "UpdateMesh");

                MethodInfo mMegaUpdateMesh = typeof(MegaRenderGroup).GetMethod("UpdateMesh", instFlags, null,
                    new Type[] { typeof(MegaRenderGroup.MeshLayer) }, null);
                if (mMegaUpdateMesh == null || mMegaUpdateMesh.ReturnType != typeof(void))
                    throw new MissingMethodException("MegaRenderGroup", "UpdateMesh");

                Type self = typeof(RenderGroupRebuildPacer);
                MethodInfo pFrameBegin = self.GetMethod("FrameBeginPrefix", statFlags);
                MethodInfo pFrameEnd = self.GetMethod("FrameEndFinalizer", statFlags);
                MethodInfo pTreePre = self.GetMethod("TreeBeginPrefix", statFlags);
                MethodInfo pTreeFin = self.GetMethod("TreeBeginFinalizer", statFlags);
                MethodInfo pMeshPre = self.GetMethod("UpdateMeshPrefix", statFlags);
                MethodInfo pMeshFin = self.GetMethod("UpdateMeshFinalizer", statFlags);
                MethodInfo pMegaPre = self.GetMethod("MegaUpdateMeshPrefix", statFlags);
                MethodInfo pMegaFin = self.GetMethod("MegaUpdateMeshFinalizer", statFlags);

                HarmonyMethod hmFrameBegin = new HarmonyMethod(pFrameBegin);
                hmFrameBegin.priority = FrameBeginPrefixPriority;
                harmony.Patch(mFrameBegin, hmFrameBegin, null, null, null);
                installedTargets[installedCount] = mFrameBegin; installedPatches[installedCount++] = pFrameBegin;

                HarmonyMethod hmFrameEnd = new HarmonyMethod(pFrameEnd);
                hmFrameEnd.priority = FrameEndFinalizerPriority;
                harmony.Patch(mFrameEnd, null, null, null, hmFrameEnd);
                installedTargets[installedCount] = mFrameEnd; installedPatches[installedCount++] = pFrameEnd;

                HarmonyMethod hmTreePre = new HarmonyMethod(pTreePre);
                hmTreePre.priority = TreeBeginPrefixPriority;
                HarmonyMethod hmTreeFin = new HarmonyMethod(pTreeFin);
                hmTreeFin.priority = TreeBeginFinalizerPriority;
                harmony.Patch(mTreeBegin, hmTreePre, null, null, hmTreeFin);
                installedTargets[installedCount] = mTreeBegin; installedPatches[installedCount++] = pTreePre;
                installedTargets[installedCount] = mTreeBegin; installedPatches[installedCount++] = pTreeFin;

                HarmonyMethod hmMeshPre = new HarmonyMethod(pMeshPre);
                hmMeshPre.priority = UpdateMeshPrefixPriority;
                HarmonyMethod hmMeshFin = new HarmonyMethod(pMeshFin);
                hmMeshFin.priority = UpdateMeshFinalizerPriority;
                harmony.Patch(mUpdateMesh, hmMeshPre, null, null, hmMeshFin);
                installedTargets[installedCount] = mUpdateMesh; installedPatches[installedCount++] = pMeshPre;
                installedTargets[installedCount] = mUpdateMesh; installedPatches[installedCount++] = pMeshFin;

                HarmonyMethod hmMegaPre = new HarmonyMethod(pMegaPre);
                hmMegaPre.priority = MegaUpdateMeshPrefixPriority;
                HarmonyMethod hmMegaFin = new HarmonyMethod(pMegaFin);
                hmMegaFin.priority = MegaUpdateMeshFinalizerPriority;
                harmony.Patch(mMegaUpdateMesh, hmMegaPre, null, null, hmMegaFin);
                installedTargets[installedCount] = mMegaUpdateMesh; installedPatches[installedCount++] = pMegaPre;
                installedTargets[installedCount] = mMegaUpdateMesh; installedPatches[installedCount++] = pMegaFin;

                _mainThreadId = Thread.CurrentThread.ManagedThreadId;
                _isPatched = true;
                _tripped = false;
                _installStatus = "installed";
                UpdateConfig(cfg);
                SafetyGuard.Log("RenderGroupRebuildPacer installed (budgetMs=" + _budgetMs.ToString("F1") +
                    ", treeCollisionMs=" + TreeCollisionThresholdMs.ToString("F1") +
                    ", maxCollisionSkips=" + MaxConsecutiveCollisionSkips + ").");
            }
            catch (Exception ex)
            {
                for (int i = installedCount - 1; i >= 0; i--)
                {
                    try { harmony.Unpatch(installedTargets[i], installedPatches[i]); }
                    catch { }
                }
                _isPatched = false;
                _runtimeEnabled = false;
                _installStatus = "install_failed";
                SafetyGuard.LogError(SafetyModule + ".Install", ex);
            }
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static void RecordError(Exception ex)
        {
            _errorCount++;
            SafetyGuard.LogError(SafetyModule, ex);
            if (_errorCount >= MaxConsecutiveErrors)
            {
                _tripped = true;
                _runtimeEnabled = false;
                _installStatus = "tripped";
                SafetyGuard.Log("RenderGroupRebuildPacer tripped after " + _errorCount + " errors; falling back to vanilla.");
            }
        }

        private static bool ShouldAllowExistingMeshRebuild()
        {
            if (_treeAtlasHeavyThisFrame)
            {
                if (_consecutiveCollisionSkipFrames < MaxConsecutiveCollisionSkips)
                {
                    _skippedDueToCollisionThisFrame = true;
                    return false;
                }
                return _rebuildsThisFrame == 0;
            }
            if (_rebuildsThisFrame == 0) return true;
            return _frameRebuildTicks < _budgetTicks;
        }

        public static void FrameBeginPrefix()
        {
            if (!_runtimeEnabled || _tripped || Thread.CurrentThread.ManagedThreadId != _mainThreadId)
                return;
            // Self-heal if a previous frame aborted before LightSystem.EndRendering.
            if (_inLateUpdate)
            {
                if (_rebuildsThisFrame > 0 || !_skippedDueToCollisionThisFrame)
                    _consecutiveCollisionSkipFrames = 0;
                else
                    _consecutiveCollisionSkipFrames++;
            }
            _inLateUpdate = true;
            _inMegaUpdateMesh = false;
            _frameRebuildTicks = 0L;
            _rebuildsThisFrame = 0;
            _treeBeginStartTicks = 0L;
            _treeAtlasHeavyThisFrame = false;
            _skippedDueToCollisionThisFrame = false;
        }

        // Void Harmony finalizer preserves the original exception and runs even if skipped by another prefix.
        public static void FrameEndFinalizer()
        {
            if (_inLateUpdate)
            {
                if (_rebuildsThisFrame > 0 || !_skippedDueToCollisionThisFrame)
                    _consecutiveCollisionSkipFrames = 0;
                else
                    _consecutiveCollisionSkipFrames++;
            }
            _inLateUpdate = false;
            _inMegaUpdateMesh = false;
            _treeBeginStartTicks = 0L;
            _skippedDueToCollisionThisFrame = false;
        }

        public static void TreeBeginPrefix()
        {
            if (!_inLateUpdate || !_runtimeEnabled || _tripped || Thread.CurrentThread.ManagedThreadId != _mainThreadId)
                return;
            long ts = Stopwatch.GetTimestamp();
            _treeBeginStartTicks = (ts == 0L) ? 1L : ts;
        }

        public static void TreeBeginFinalizer()
        {
            long start = _treeBeginStartTicks;
            if (start == 0L) return;
            _treeBeginStartTicks = 0L;
            long dt = Stopwatch.GetTimestamp() - start;
            if (dt >= _treeCollisionTicks)
            {
                _treeAtlasHeavyThisFrame = true;
                _treeCollisionFrames++;
            }
        }

        public static bool UpdateMeshPrefix(RenderGroup.MeshLayer layer, out long __state)
        {
            __state = 0L;
            if (!_inLateUpdate || !_runtimeEnabled || _tripped || _inMegaUpdateMesh ||
                layer == null || Thread.CurrentThread.ManagedThreadId != _mainThreadId)
                return true;

            try
            {
                // ReferenceEquals avoids Unity native icall while checking managed mesh wrapper state.
                bool hasExistingMesh = !ReferenceEquals(layer.m_mesh, null) && !ReferenceEquals(layer.m_mesh.m_mesh, null);
                if (hasExistingMesh && !ShouldAllowExistingMeshRebuild())
                {
                    _rebuildsDeferred++;
                    return false;
                }
                if (!hasExistingMesh) _newMeshImmediate++;
                long ts = Stopwatch.GetTimestamp();
                __state = (ts == 0L) ? 1L : ts;
                return true;
            }
            catch (Exception ex)
            {
                RecordError(ex);
                return true;
            }
        }

        public static void UpdateMeshFinalizer(long __state)
        {
            if (__state == 0L) return;
            long dt = Stopwatch.GetTimestamp() - __state;
            if (dt < 0L) dt = 0L;
            _frameRebuildTicks += dt;
            _totalRebuildTicks += dt;
            if (dt > _maxRebuildTicks) _maxRebuildTicks = dt;
            _rebuildsCompleted++;
            _rebuildsThisFrame++;
        }

        public static bool MegaUpdateMeshPrefix(MegaRenderGroup.MeshLayer layer, out long __state)
        {
            __state = 0L;
            if (!_inLateUpdate || !_runtimeEnabled || _tripped ||
                layer == null || Thread.CurrentThread.ManagedThreadId != _mainThreadId)
                return true;

            try
            {
                bool hasExistingMesh = !ReferenceEquals(layer.m_mesh, null);
                if (hasExistingMesh && !ShouldAllowExistingMeshRebuild())
                {
                    _megaRebuildsDeferred++;
                    return false;
                }
                if (!hasExistingMesh) _newMeshImmediate++;
                _inMegaUpdateMesh = true;
                long ts = Stopwatch.GetTimestamp();
                __state = (ts == 0L) ? 1L : ts;
                return true;
            }
            catch (Exception ex)
            {
                RecordError(ex);
                return true;
            }
        }

        public static void MegaUpdateMeshFinalizer(long __state)
        {
            if (__state == 0L) return;
            _inMegaUpdateMesh = false;
            long dt = Stopwatch.GetTimestamp() - __state;
            if (dt < 0L) dt = 0L;
            _frameRebuildTicks += dt;
            _totalRebuildTicks += dt;
            if (dt > _maxRebuildTicks) _maxRebuildTicks = dt;
            _megaRebuildsCompleted++;
            _rebuildsThisFrame++;
        }
    }
}
