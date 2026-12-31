/*
 * Centralized RenderLoop & atomic 5-step DX11 GPU teardown coordinator (B-05, v1.4-pacing).
 *
 * Architectural pattern inspired by MIT-licensed LightAndShadeCS1
 * (RealLight/Performance/RenderLoop.cs & PerfController.cs, commit c5e575f,
 * Copyright (c) 2026 ant8163, https://github.com/atianthony12/LightAndShadeCS1).
 * No shaders (RealLight/Resources) or GameLight.cs code are included.
 *
 * Hardened for FPS Booster / PatchLoader: hooks RenderManager.UpdateColorMap (Prefix)
 * and LightSystem.EndRendering (void Finalizer) instead of MonoBehaviour.LateUpdate.
 * Strictly C# 3.0 / .NET 3.5 with zero heap allocations on hot paths.
 */
using System;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Threading;
using CS1Turbo.Optimizations;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo.Rendering
{
    public static class RenderLoop
    {
        private const string SafetyModule = "RenderLoop";
        public const int BeginFramePrefixPriority = Priority.First;   // 800
        public const int EndFrameFinalizerPriority = Priority.Last;   // 0
        public const int MaxHooks = 16;
        private const int MaxConsecutiveErrors = 3;

        private static bool _isPatched = false;
        private static bool _runtimeEnabled = false;
        private static bool _tripped = false;
        private static bool _inRenderFrame = false;
        private static int _mainThreadId = -1;
        private static int _errorCount = 0;
        private static long _framesCompleted = 0L;
        private static long _teardownCount = 0L;
        private static string _installStatus = "not_installed";

        // Extensible frame hook registry (ready for v1.5 FSR / PropInstancer)
        private static readonly string[] _frameHookKeys = new string[MaxHooks];
        private static readonly Action[] _frameBeginHooks = new Action[MaxHooks];
        private static readonly Action[] _frameEndHooks = new Action[MaxHooks];
        private static int _frameHookCount = 0;

        // Extensible 5-step GPU teardown registry (ready for v1.5 FSR / PropInstancer)
        private static readonly string[] _gpuHookKeys = new string[MaxHooks];
        private static readonly Func<bool>[] _gpuHasHooks = new Func<bool>[MaxHooks];
        private static readonly Action[] _gpuUnbindHooks = new Action[MaxHooks];
        private static readonly Action[] _gpuReleaseHooks = new Action[MaxHooks];
        private static readonly Action[] _gpuClearHooks = new Action[MaxHooks];
        private static int _gpuHookCount = 0;

        // Offline CLR4 unit test hooks (always null in production)
        internal static Action TestDetachRtHook;
        internal static Action TestGlFlushHook;

        public static bool IsPatched { get { return _isPatched; } }
        public static bool IsRuntimeEnabled { get { return _runtimeEnabled; } }
        public static bool IsTripped { get { return _tripped; } }
        public static bool InRenderFrame { get { return _inRenderFrame; } }
        public static long FramesCompleted { get { return _framesCompleted; } }
        public static long TeardownCount { get { return _teardownCount; } }
        public static int ErrorCount { get { return _errorCount; } }
        public static string InstallStatus { get { return _installStatus; } }
        public static int FrameHookCount { get { return _frameHookCount; } }
        public static int GpuHookCount { get { return _gpuHookCount; } }

        public static bool ShouldInstall(TurboConfig cfg)
        {
            return cfg != null &&
                cfg.Enabled &&
                !CS1TurboRuntime.SafeModeActive &&
                (cfg.EnableTreeInstancer ||
                 cfg.EnableVehicleLodInstancer ||
                 cfg.EnableBuildingLodInstancer ||
                 cfg.EnableRenderGroupRebuildPacer ||
                 _frameHookCount > 0);
        }

        public static bool RegisterFrameHook(string key, Action onBegin, Action onEnd)
        {
            if (string.IsNullOrEmpty(key)) return false;
            for (int i = 0; i < _frameHookCount; i++)
            {
                if (string.Equals(_frameHookKeys[i], key, StringComparison.Ordinal))
                {
                    _frameBeginHooks[i] = onBegin;
                    _frameEndHooks[i] = onEnd;
                    return true;
                }
            }
            if (_frameHookCount >= MaxHooks) return false;
            int idx = _frameHookCount;
            _frameHookKeys[idx] = key;
            _frameBeginHooks[idx] = onBegin;
            _frameEndHooks[idx] = onEnd;
            _frameHookCount = idx + 1;
            return true;
        }

        public static void UnregisterFrameHook(string key)
        {
            if (string.IsNullOrEmpty(key)) return;
            for (int i = 0; i < _frameHookCount; i++)
            {
                if (string.Equals(_frameHookKeys[i], key, StringComparison.Ordinal))
                {
                    for (int j = i; j < _frameHookCount - 1; j++)
                    {
                        _frameHookKeys[j] = _frameHookKeys[j + 1];
                        _frameBeginHooks[j] = _frameBeginHooks[j + 1];
                        _frameEndHooks[j] = _frameEndHooks[j + 1];
                    }
                    int last = _frameHookCount - 1;
                    _frameHookKeys[last] = null;
                    _frameBeginHooks[last] = null;
                    _frameEndHooks[last] = null;
                    _frameHookCount = last;
                    return;
                }
            }
        }

        public static bool RegisterGpuTeardown(string key, Func<bool> hasGpu, Action unbindMaterials, Action releaseBuffers, Action clearManaged)
        {
            if (string.IsNullOrEmpty(key)) return false;
            for (int i = 0; i < _gpuHookCount; i++)
            {
                if (string.Equals(_gpuHookKeys[i], key, StringComparison.Ordinal))
                {
                    _gpuHasHooks[i] = hasGpu;
                    _gpuUnbindHooks[i] = unbindMaterials;
                    _gpuReleaseHooks[i] = releaseBuffers;
                    _gpuClearHooks[i] = clearManaged;
                    return true;
                }
            }
            if (_gpuHookCount >= MaxHooks) return false;
            int idx = _gpuHookCount;
            _gpuHookKeys[idx] = key;
            _gpuHasHooks[idx] = hasGpu;
            _gpuUnbindHooks[idx] = unbindMaterials;
            _gpuReleaseHooks[idx] = releaseBuffers;
            _gpuClearHooks[idx] = clearManaged;
            _gpuHookCount = idx + 1;
            return true;
        }

        public static void UnregisterGpuTeardown(string key)
        {
            if (string.IsNullOrEmpty(key)) return;
            for (int i = 0; i < _gpuHookCount; i++)
            {
                if (string.Equals(_gpuHookKeys[i], key, StringComparison.Ordinal))
                {
                    for (int j = i; j < _gpuHookCount - 1; j++)
                    {
                        _gpuHookKeys[j] = _gpuHookKeys[j + 1];
                        _gpuHasHooks[j] = _gpuHasHooks[j + 1];
                        _gpuUnbindHooks[j] = _gpuUnbindHooks[j + 1];
                        _gpuReleaseHooks[j] = _gpuReleaseHooks[j + 1];
                        _gpuClearHooks[j] = _gpuClearHooks[j + 1];
                    }
                    int last = _gpuHookCount - 1;
                    _gpuHookKeys[last] = null;
                    _gpuHasHooks[last] = null;
                    _gpuUnbindHooks[last] = null;
                    _gpuReleaseHooks[last] = null;
                    _gpuClearHooks[last] = null;
                    _gpuHookCount = last;
                    return;
                }
            }
        }

        public static void InstallPatches(Harmony harmony, TurboConfig cfg)
        {
            if (_isPatched || harmony == null || !ShouldInstall(cfg)) return;

            const BindingFlags instFlags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
            const BindingFlags statFlags = BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic;

            MethodInfo[] installedTargets = new MethodInfo[2];
            MethodInfo[] installedPatches = new MethodInfo[2];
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

                Type self = typeof(RenderLoop);
                MethodInfo pBegin = self.GetMethod("BeginFramePrefix", statFlags);
                MethodInfo pEnd = self.GetMethod("EndFrameFinalizer", statFlags);

                HarmonyMethod hmBegin = new HarmonyMethod(pBegin);
                hmBegin.priority = BeginFramePrefixPriority;
                harmony.Patch(mFrameBegin, hmBegin, null, null, null);
                installedTargets[installedCount] = mFrameBegin; installedPatches[installedCount++] = pBegin;

                HarmonyMethod hmEnd = new HarmonyMethod(pEnd);
                hmEnd.priority = EndFrameFinalizerPriority;
                harmony.Patch(mFrameEnd, null, null, null, hmEnd);
                installedTargets[installedCount] = mFrameEnd; installedPatches[installedCount++] = pEnd;

                _mainThreadId = Thread.CurrentThread.ManagedThreadId;
                _isPatched = true;
                _tripped = false;
                _installStatus = "installed";
                UpdateConfig(cfg);
                SafetyGuard.Log("RenderLoop installed (UpdateColorMap + LightSystem.EndRendering, FPS Booster safe).");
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

        public static void UpdateConfig(TurboConfig cfg)
        {
            _runtimeEnabled = _isPatched && !_tripped && ShouldInstall(cfg);
        }

        public static void ResetSessionCache()
        {
            _inRenderFrame = false;
            _framesCompleted = 0L;
            _errorCount = 0;
        }

        internal static void ResetPatchState()
        {
            _isPatched = false;
            _runtimeEnabled = false;
            _tripped = false;
            _inRenderFrame = false;
            _errorCount = 0;
            _framesCompleted = 0L;
            _teardownCount = 0L;
            _installStatus = "not_installed";
        }

        internal static void ConfigureForTest(bool patched, bool runtimeEnabled)
        {
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _isPatched = patched;
            _tripped = false;
            _runtimeEnabled = patched && runtimeEnabled;
            _installStatus = patched ? "test_configured" : "not_installed";
        }

        internal static void ResetTestState()
        {
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _isPatched = false;
            _runtimeEnabled = false;
            _tripped = false;
            _inRenderFrame = false;
            _errorCount = 0;
            _framesCompleted = 0L;
            _teardownCount = 0L;
            _installStatus = "not_installed";
            TestDetachRtHook = null;
            TestGlFlushHook = null;
            Array.Clear(_frameHookKeys, 0, MaxHooks);
            Array.Clear(_frameBeginHooks, 0, MaxHooks);
            Array.Clear(_frameEndHooks, 0, MaxHooks);
            _frameHookCount = 0;
            Array.Clear(_gpuHookKeys, 0, MaxHooks);
            Array.Clear(_gpuHasHooks, 0, MaxHooks);
            Array.Clear(_gpuUnbindHooks, 0, MaxHooks);
            Array.Clear(_gpuReleaseHooks, 0, MaxHooks);
            Array.Clear(_gpuClearHooks, 0, MaxHooks);
            _gpuHookCount = 0;
        }

        internal static void SimulateErrorForTest()
        {
            RecordError(new InvalidOperationException("Simulated RenderLoop test error"));
        }

        public static void GetStatsSnapshot(
            out bool patched,
            out bool enabled,
            out bool tripped,
            out long framesCompleted,
            out long teardownCount,
            out int errorCount,
            out int frameHookCount,
            out int gpuHookCount,
            out string status)
        {
            patched = _isPatched;
            enabled = _runtimeEnabled;
            tripped = _tripped;
            framesCompleted = _framesCompleted;
            teardownCount = _teardownCount;
            errorCount = _errorCount;
            frameHookCount = _frameHookCount;
            gpuHookCount = _gpuHookCount;
            status = _installStatus;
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
                SafetyGuard.Log("RenderLoop tripped after " + _errorCount + " errors; disabling loop hooks.");
            }
        }

        // Strict zero-alloc IL: 0 newobj / newarr / box
        public static void BeginFramePrefix()
        {
            if (!_runtimeEnabled || _tripped || Thread.CurrentThread.ManagedThreadId != _mainThreadId)
                return;

            _inRenderFrame = true;
            RenderGroupRebuildPacer.FrameBeginPrefix();

            int count = _frameHookCount;
            for (int i = 0; i < count; i++)
            {
                Action cb = _frameBeginHooks[i];
                if (cb == null) continue;
                try { cb(); }
                catch (Exception ex) { RecordError(ex); }
            }
        }

        // Void Harmony finalizer preserves exceptions; ticks ComputeBufferPool strictly ONCE per frame.
        // Strict zero-alloc IL: 0 newobj / newarr / box
        public static void EndFrameFinalizer()
        {
            if (!_inRenderFrame) return;
            _inRenderFrame = false;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId) return;

            for (int i = _frameHookCount - 1; i >= 0; i--)
            {
                Action cb = _frameEndHooks[i];
                if (cb == null) continue;
                try { cb(); }
                catch (Exception ex) { RecordError(ex); }
            }

            RenderGroupRebuildPacer.FrameEndFinalizer();

            if (ComputeBufferPool.RetiredCount > 0)
                ComputeBufferPool.TickFrame();

            _framesCompleted++;
        }

        private static bool AnyRegisteredGpuActive()
        {
            int count = _gpuHookCount;
            for (int i = 0; i < count; i++)
            {
                Func<bool> fn = _gpuHasHooks[i];
                if (fn == null) continue;
                try { if (fn()) return true; }
                catch { }
            }
            return false;
        }

        /// <summary>
        /// Idempotent atomic 5-step DX11 GPU teardown across all instancers, ComputeBufferPool,
        /// and any registered v1.5 GPU consumers (FSR / PropInstancer):
        ///   1. RenderTexture.active = null
        ///   2. Unbind shader buffers & destroy cloned materials
        ///   3. Single GL.Flush()
        ///   4. Release all native ComputeBuffers (instancers + registered + pool)
        ///   5. Clear managed staging/slot/counter state
        /// </summary>
        public static void ReleaseAllGpuResources()
        {
            bool hadGpu =
                TreeInstancer.HasGpuResourcesInternal() ||
                VehicleLodInstancer.HasGpuResourcesInternal() ||
                BuildingLodInstancer.HasGpuResourcesInternal() ||
                ComputeBufferPool.HasAnyBuffers ||
                AnyRegisteredGpuActive();

            if (hadGpu)
                ExecuteGpuTeardownSteps1To4();

            // Step 5: Always clear managed state (zero Unity ECalls)
            TreeInstancer.ClearManagedStateInternal();
            VehicleLodInstancer.ClearManagedStateInternal();
            BuildingLodInstancer.ClearManagedStateInternal();
            int count = _gpuHookCount;
            for (int i = 0; i < count; i++)
            {
                Action cb = _gpuClearHooks[i];
                if (cb == null) continue;
                try { cb(); }
                catch (Exception ex) { SafetyGuard.LogError(SafetyModule + ".Clear", ex); }
            }
            _inRenderFrame = false;
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static void DetachRtUnity()
        {
            try { RenderTexture.active = null; } catch { }
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static void GlFlushUnity()
        {
            try { GL.Flush(); } catch { }
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static void ExecuteGpuTeardownSteps1To4()
        {
            // Step 1: Detach active RenderTexture
            if (TestDetachRtHook != null)
                TestDetachRtHook();
            else
                DetachRtUnity();

            // Step 2: Unbind ComputeBuffers from shaders/materials & destroy cloned materials
            TreeInstancer.UnbindAndDestroyMaterialsInternal();
            VehicleLodInstancer.UnbindAndDestroyMaterialsInternal();
            BuildingLodInstancer.UnbindAndDestroyMaterialsInternal();
            int count = _gpuHookCount;
            for (int i = 0; i < count; i++)
            {
                Action cb = _gpuUnbindHooks[i];
                if (cb == null) continue;
                try { cb(); }
                catch (Exception ex) { SafetyGuard.LogError(SafetyModule + ".Unbind", ex); }
            }

            // Step 3: Single DX11 command-buffer flush
            if (TestGlFlushHook != null)
                TestGlFlushHook();
            else
                GlFlushUnity();

            // Step 4: Release all native ComputeBuffers across instancers, registered consumers, and pool
            TreeInstancer.ReleaseNativeBuffersInternal();
            VehicleLodInstancer.ReleaseNativeBuffersInternal();
            BuildingLodInstancer.ReleaseNativeBuffersInternal();
            for (int i = 0; i < count; i++)
            {
                Action cb = _gpuReleaseHooks[i];
                if (cb == null) continue;
                try { cb(); }
                catch (Exception ex) { SafetyGuard.LogError(SafetyModule + ".Release", ex); }
            }
            ComputeBufferPool.ReleaseAll(true);

            _teardownCount++;
        }
    }
}
