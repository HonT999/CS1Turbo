using System;
using System.IO;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Threading;
using ColossalFramework;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    /// <summary>
    /// Isolated, opt-in GPU instancing renderer for CS1 distant building LODs (Building.RenderLod).
    /// Step 3.4e refactor: selective overflow-only instancing (bypasses single &lt;8-building batches to vanilla),
    /// single shared StructuredBuffer + single shared ArgsBuffer (2 SetData uploads + 1 global bind/frame total),
    /// lean PREPASSBASE shader pass, and branch-skipped cold damage/night fetches.
    /// Clean-room Unity 5.6.7f1 DX11 implementation targeting CS1Turbo/BuildingLodInstancedIndirect (SM 4.5).
    /// Strictly C# 3.0 / .NET 3.5, bounded pre-allocated pools, zero heap allocations on hot paths.
    /// </summary>
    public static class BuildingLodInstancer
    {
        public const int MaxTrackedPrefabs = 512;
        public const int MaxInstancesPerFrame = 16384;
        public const int MaxPerPrefab = 2048;
        public const int VanillaBatchCap = 8;
        private const int InitialPerPrefab = 16;
        private const int InitialSharedCapacity = 1024;
        private const int MaxRetiredBuffers = 512;
        private const int RetireDelayFrames = 8;
        private const int InstanceDataStride = 96; // 6 * Vector4 (row0, row1, row2, state, objectIndex, color)
        private const int ArgsStrideBytes = 5 * sizeof(uint); // 20 bytes per indirect draw entry
        private const string SafetyModule = "BuildingLodInstancer";

        private const string EmbeddedBundleName = "CS1Turbo.Resources.cs1turbo-buildings-win.bundle";
        private const string SidecarBundleFile = "cs1turbo-buildings-win.bundle";
        private const string ShaderNameBuildingLodIndirect = "CS1Turbo/BuildingLodInstancedIndirect";
        private const string AssetPathBuildingLodIndirect = "assets/shaders/cs1turbo_buildinglodindirect.shader";

        public enum BackendKind
        {
            None = 0,
            Indirect = 1
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct BuildingLodInstanceData
        {
            public Vector4 Row0;
            public Vector4 Row1;
            public Vector4 Row2;
            public Vector4 State;
            public Vector4 ObjectIndex;
            public Vector4 Color;
        }

        private struct PrefabSlot
        {
            public BuildingInfoBase Info;
            public Mesh LodMesh;
            public Material LodMat;
            public uint IndexCount;
            public uint IndexStart;
            public BuildingLodInstanceData[] Staging;
            public int Count;
            public int Capacity;
            public int BaseInstance;
            public float LastBaseInstance;
            public int ArgsIndex;
            public Bounds LodBounds;
            public float MinX;
            public float MinY;
            public float MinZ;
            public float MaxX;
            public float MaxY;
            public float MaxZ;
            public int Layer;
            public bool HasGpuResources;
            public bool TestOnly;
        }

        private static readonly PrefabSlot[] _prefabs = new PrefabSlot[MaxTrackedPrefabs];
        private static int _prefabCount = 0;
        private static readonly BuildingInfoBase[] _rejectedPrefabs = new BuildingInfoBase[MaxTrackedPrefabs];
        private static int _rejectedPrefabCount = 0;

        // Shared GPU pools (1 StructuredBuffer + 1 ArgsBuffer for ALL active overflow prefabs)
        private static BuildingLodInstanceData[] _sharedStaging;
        private static ComputeBuffer _sharedInstanceBuffer;
        private static int _sharedCapacity = 0;
        private static uint[] _sharedArgs;
        private static ComputeBuffer _sharedArgsBuffer;

        private static readonly ComputeBuffer[] _retiredBuffers = new ComputeBuffer[MaxRetiredBuffers];
        private static readonly int[] _retiredFrames = new int[MaxRetiredBuffers];
        private static int _retiredCount = 0;

        // Loaded bundle shader
        private static Shader _shaderLodIndirect;
        private static bool _bundleAttempted = false;
        private static bool _bundleOk = false;
        private static int _bundleBytes = 0;
        private static int _bundleAssetsCount = 0;
        private static string _loadSource = "none";
        private static string _loadError = "";

        // Cached shader property IDs
        private static int _idInstances;
        private static int _idBaseInstance;
        private static int _idMainTex;
        private static int _idXysMap;
        private static int _idHasXysMap;
        private static int _idAciMap;
        private static int _idHasAciMap;
        private static int _idFloorParams;
        private static int _idHasObjectColorMap;
        private static int _idHasBuildingBase;
        private static int _idHasBuildingGlobals;
        private static int _idNightFactor;
        private static bool _idsInitialized = false;

        // Runtime state
        private static BackendKind _backend = BackendKind.None;
        private static bool _runtimeEnabled = false;
        private static bool _isPatched = false;
        private static bool _tripped = false;
        private static bool _inBuildingEndRendering = false;
        private static bool _replaying = false;
        private static bool _useTestOverride = false;
        private static int _testInfoMode = 0;
        private static int _mainThreadId = -1;
        private static int _totalThisFrame = 0;
        private static RenderManager.CameraInfo _activeCameraInfo;
        private static int _coldLogCount = 0;
#if RENDER_DIAG
        private static bool _atlasLogged = false;
#endif

        // Telemetry (current frame accumulators + last completed frame snapshots)
        private static int _lodBatchesLastFrame = 0;
        private static int _lodInstancesLastFrame = 0;
        private static long _interceptedCallsCur = 0;
        private static long _interceptedCallsLast = 0;
        private static long _overflowsEliminatedCur = 0;
        private static long _overflowsEliminatedLast = 0;
        private static long _vanillaFallbacksCur = 0;
        private static long _vanillaFallbacksLast = 0;
        private static long _flushErrors = 0;
        private static long _lodInstancesTotal = 0;
        private static long _vanillaFallbacksTotal = 0;

        private static long _fbOutsideWindowAccum = 0;
        private static long _fbOutsideWindowFrame = 0;
        private static long _fbOutsideWindowLast = 0;
        private static long _fbNullArgCur = 0;
        private static long _fbNullArgLast = 0;
        private static long _fbCameraMismatchCur = 0;
        private static long _fbCameraMismatchLast = 0;
        private static long _fbInfoModeCur = 0;
        private static long _fbInfoModeLast = 0;
        private static long _fbConstructingCur = 0;
        private static long _fbConstructingLast = 0;
        private static long _fbBelowThresholdCur = 0;
        private static long _fbBelowThresholdLast = 0;
        private static long _fbPrefabRejectedCur = 0;
        private static long _fbPrefabRejectedLast = 0;
        private static long _fbCapacityCur = 0;
        private static long _fbCapacityLast = 0;
        private static long _fbExceptionCur = 0;
        private static long _fbExceptionLast = 0;
        private static long _fbFlushReplayCur = 0;
        private static long _fbFlushReplayLast = 0;

        public static bool IsPatched { get { return _isPatched; } }
        public static bool IsTripped { get { return _tripped; } }
        public static string ActiveBackendName { get { return _backend.ToString(); } }

        private static void EnsureShaderIds()
        {
            if (_idsInitialized) return;
            _idInstances = Shader.PropertyToID("_CS1BuildingLodInstances");
            _idBaseInstance = Shader.PropertyToID("_CS1BldBaseInstance");
            _idMainTex = Shader.PropertyToID("_MainTex");
            _idXysMap = Shader.PropertyToID("_XYSMap");
            _idHasXysMap = Shader.PropertyToID("_HasXysMap");
            _idAciMap = Shader.PropertyToID("_ACIMap");
            _idHasAciMap = Shader.PropertyToID("_HasAciMap");
            _idFloorParams = Shader.PropertyToID("_FloorParams");
            _idHasObjectColorMap = Shader.PropertyToID("_HasObjectColorMap");
            _idHasBuildingBase = Shader.PropertyToID("_HasBuildingBase");
            _idHasBuildingGlobals = Shader.PropertyToID("_HasBuildingGlobals");
            _idNightFactor = Shader.PropertyToID("_CS1BldNightFactor");
            _idsInitialized = true;
        }

        public static void UpdateConfig(TurboConfig cfg)
        {
            bool enable = cfg != null && cfg.Enabled && cfg.EnableBuildingLodInstancer &&
                _isPatched && !_tripped && _backend != BackendKind.None && !CS1TurboRuntime.SafeModeActive;
            if (!enable && _runtimeEnabled)
            {
                _runtimeEnabled = false;
                ReleaseAllBuffers();
                return;
            }
            _runtimeEnabled = enable;
        }

        public static void InstallPatches(Harmony harmony, TurboConfig cfg)
        {
            if (_isPatched || harmony == null || cfg == null || !cfg.Enabled || !cfg.EnableBuildingLodInstancer) return;

            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _tripped = false;
            _inBuildingEndRendering = false;
            _replaying = false;
            _useTestOverride = false;
            _activeCameraInfo = null;
            bool patchesInstalled = false;

            bool runOk = SafetyGuard.RunSafe("BuildingLodInstancer.Install", delegate
            {
                EnsureShaderIds();
                LoadBundleAndSelectBackend();
                if (_backend == BackendKind.None)
                {
                    SafetyGuard.Log("BuildingLodInstancer: No supported instanced shader backend (source=" + _loadSource +
                        ", bytes=" + _bundleBytes + ", assets=" + _bundleAssetsCount +
                        ", error=" + _loadError + "); staying vanilla.");
                    return;
                }

                const BindingFlags instFlags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
                const BindingFlags statFlags = BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;

                MethodInfo endRender = typeof(BuildingManager).GetMethod("EndRenderingImpl", instFlags, null,
                    new Type[] { typeof(RenderManager.CameraInfo) }, null);
                if (endRender == null || endRender.ReturnType != typeof(void))
                    throw new MissingMethodException("BuildingManager", "EndRenderingImpl");

                MethodInfo renderLod = typeof(Building).GetMethod("RenderLod", statFlags, null,
                    new Type[] { typeof(RenderManager.CameraInfo), typeof(BuildingInfoBase) }, null);
                if (renderLod == null || renderLod.ReturnType != typeof(void))
                    throw new MissingMethodException("Building", "RenderLod");

                HarmonyMethod endPre = new HarmonyMethod(typeof(BuildingLodInstancer).GetMethod("EndRenderingPrefix", BindingFlags.Static | BindingFlags.Public));
                endPre.priority = Priority.Low;
                HarmonyMethod endFin = new HarmonyMethod(typeof(BuildingLodInstancer).GetMethod("EndRenderingFinalizer", BindingFlags.Static | BindingFlags.Public));
                endFin.priority = Priority.High;
                harmony.Patch(endRender, endPre, null, null, endFin);

                HarmonyMethod lodPre = new HarmonyMethod(typeof(BuildingLodInstancer).GetMethod("RenderLodPrefix", BindingFlags.Static | BindingFlags.Public));
                lodPre.priority = Priority.High;
                harmony.Patch(renderLod, lodPre, null, null, null);

                patchesInstalled = true;
                SafetyGuard.Log("BuildingLodInstancer installed (mode=SharedOverflowOnly, backend=" + _backend +
                    ", lodIndirect=" + (_shaderLodIndirect != null && _shaderLodIndirect.isSupported) + ").");
            });

            _isPatched = runOk && patchesInstalled && _backend != BackendKind.None;
            if (_isPatched) UpdateConfig(cfg);
            else _runtimeEnabled = false;
        }

        internal static void ResetPatchState()
        {
            _isPatched = false;
            _runtimeEnabled = false;
            _tripped = false;
            _inBuildingEndRendering = false;
            _replaying = false;
            _useTestOverride = false;
            _activeCameraInfo = null;
            ReleaseAllBuffers();
            _shaderLodIndirect = null;
            _bundleAttempted = false;
            _bundleOk = false;
            _bundleBytes = 0;
            _bundleAssetsCount = 0;
            _loadSource = "none";
            _loadError = "";
            _flushErrors = 0;
            _backend = BackendKind.None;
        }

        private static Shader FindShader(Shader[] allShaders, string[] assetPaths, AssetBundle bundle, string shaderName, string fallbackAssetPath)
        {
            if (allShaders != null)
            {
                for (int i = 0; i < allShaders.Length; i++)
                {
                    Shader s = allShaders[i];
                    if (s != null && string.Equals(s.name, shaderName, StringComparison.Ordinal))
                        return s;
                }
            }
            if (bundle != null && assetPaths != null)
            {
                for (int i = 0; i < assetPaths.Length; i++)
                {
                    if (string.Equals(assetPaths[i], fallbackAssetPath, StringComparison.OrdinalIgnoreCase))
                    {
                        Shader s = bundle.LoadAsset<Shader>(assetPaths[i]);
                        if (s != null) return s;
                    }
                }
            }
            return null;
        }

        private static void LoadBundleAndSelectBackend()
        {
            if (!_bundleAttempted)
            {
                _bundleAttempted = true;
                _loadSource = "missing";
                _loadError = "";
                _bundleBytes = 0;
                _bundleAssetsCount = 0;
                AssetBundle bundle = null;
                try
                {
                    Assembly asm = typeof(BuildingLodInstancer).Assembly;
                    using (Stream s = asm.GetManifestResourceStream(EmbeddedBundleName))
                    {
                        if (s != null && s.Length > 0)
                        {
                            byte[] bytes = new byte[s.Length];
                            int offset = 0;
                            while (offset < bytes.Length)
                            {
                                int read = s.Read(bytes, offset, bytes.Length - offset);
                                if (read <= 0) break;
                                offset += read;
                            }
                            _bundleBytes = offset;
                            _loadSource = "embedded";
                            bundle = AssetBundle.LoadFromMemory(bytes);
                        }
                    }
                    if (bundle == null)
                    {
                        string dllDir = Path.GetDirectoryName(asm.Location);
                        if (!string.IsNullOrEmpty(dllDir))
                        {
                            string sidecar = Path.Combine(dllDir, SidecarBundleFile);
                            if (File.Exists(sidecar))
                            {
                                FileInfo fi = new FileInfo(sidecar);
                                _bundleBytes = (int)fi.Length;
                                _loadSource = "sidecar";
                                bundle = AssetBundle.LoadFromFile(sidecar);
                            }
                        }
                    }
                    if (bundle == null)
                    {
                        _loadError = "AssetBundle.Load returned null (source=" + _loadSource + ", bytes=" + _bundleBytes + ")";
                    }
                    else
                    {
                        string[] assetNames = bundle.GetAllAssetNames();
                        _bundleAssetsCount = assetNames != null ? assetNames.Length : 0;
                        Shader[] allShaders = bundle.LoadAllAssets<Shader>();
                        _shaderLodIndirect = FindShader(allShaders, assetNames, bundle, ShaderNameBuildingLodIndirect, AssetPathBuildingLodIndirect);
                        _bundleOk = (_shaderLodIndirect != null);

                        string assetList = (assetNames != null && assetNames.Length > 0) ? string.Join(", ", assetNames) : "<none>";
                        string foundShaders = "";
                        if (allShaders != null)
                        {
                            for (int i = 0; i < allShaders.Length; i++)
                            {
                                if (allShaders[i] == null) continue;
                                if (foundShaders.Length > 0) foundShaders += ", ";
                                foundShaders += allShaders[i].name + "(supported=" + allShaders[i].isSupported + ")";
                            }
                        }
                        if (foundShaders.Length == 0) foundShaders = "<none>";
                        SafetyGuard.Log("BuildingLodInstancer bundle loaded: source=" + _loadSource + ", bytes=" + _bundleBytes +
                            ", assets=" + _bundleAssetsCount + " [" + assetList + "], shaders=[" + foundShaders + "]");
                        if (!_bundleOk)
                            _loadError = "No matching shaders found in bundle (assets=" + _bundleAssetsCount + ")";
                    }
                }
                catch (Exception ex)
                {
                    _loadError = ex.GetType().Name + ": " + ex.Message;
                    SafetyGuard.LogError("BuildingLodInstancer.LoadBundle", ex);
                }
                finally
                {
                    if (bundle != null)
                    {
                        try { bundle.Unload(false); } catch { }
                    }
                }
            }

            bool suppInst = SystemInfo.supportsInstancing;
            bool suppComp = SystemInfo.supportsComputeShaders;
            int sl = SystemInfo.graphicsShaderLevel;

            if (!_bundleOk || !suppInst)
            {
                _backend = BackendKind.None;
                if (_loadError.Length == 0 && !suppInst)
                    _loadError = "SystemInfo.supportsInstancing == false";
            }
            else if (suppComp && sl >= 45 && _shaderLodIndirect != null && _shaderLodIndirect.isSupported)
            {
                _backend = BackendKind.Indirect;
            }
            else
            {
                _backend = BackendKind.None;
                if (_loadError.Length == 0)
                    _loadError = "Shader loaded but unsupported on GPU/API (comp=" + suppComp + ", sl=" + sl + ")";
            }

            SafetyGuard.Log("BuildingLodInstancer backend selection: backend=" + _backend +
                ", bundleOk=" + _bundleOk +
                ", supportsInstancing=" + suppInst +
                ", supportsComputeShaders=" + suppComp +
                ", shaderLevel=" + sl +
                ", lodIndirect=" + (_shaderLodIndirect != null ? _shaderLodIndirect.isSupported.ToString() : "null") +
                (_loadError.Length > 0 ? (", error=" + _loadError) : ""));
        }

        // =====================================================================
        // Proven DX11 Safe Teardown (idempotent)
        // 1. Detach active RT  2. Unbind global _CS1BuildingLodInstances & destroy mats
        // 3. GL.Flush()  4. Release shared & retired ComputeBuffers  5. Clear slots & counters
        // =====================================================================
        public static void ReleaseAllBuffers()
        {
            _inBuildingEndRendering = false;
            _replaying = false;
            _activeCameraInfo = null;
            bool hadGpu = (_retiredCount > 0 || _sharedInstanceBuffer != null || _sharedArgsBuffer != null);
            if (!hadGpu)
            {
                for (int i = 0; i < MaxTrackedPrefabs; i++)
                {
                    if (_prefabs[i].HasGpuResources || _prefabs[i].LodMat != null)
                    {
                        hadGpu = true;
                        break;
                    }
                }
            }

            if (hadGpu)
            {
                ReleaseGpuResources();
            }

            Array.Clear(_prefabs, 0, MaxTrackedPrefabs);
            _prefabCount = 0;
            Array.Clear(_rejectedPrefabs, 0, MaxTrackedPrefabs);
            _rejectedPrefabCount = 0;
            _sharedStaging = null;
            _sharedArgs = null;
            _sharedCapacity = 0;
            Array.Clear(_retiredBuffers, 0, MaxRetiredBuffers);
            Array.Clear(_retiredFrames, 0, MaxRetiredBuffers);
            _retiredCount = 0;
            _coldLogCount = 0;
#if RENDER_DIAG
            _atlasLogged = false;
#endif
            _totalThisFrame = 0;
            _lodBatchesLastFrame = 0;
            _lodInstancesLastFrame = 0;
            _interceptedCallsCur = 0;
            _interceptedCallsLast = 0;
            _overflowsEliminatedCur = 0;
            _overflowsEliminatedLast = 0;
            _vanillaFallbacksCur = 0;
            _vanillaFallbacksLast = 0;
            _fbOutsideWindowAccum = 0;
            _fbOutsideWindowFrame = 0;
            _fbOutsideWindowLast = 0;
            _fbNullArgCur = 0;
            _fbNullArgLast = 0;
            _fbCameraMismatchCur = 0;
            _fbCameraMismatchLast = 0;
            _fbInfoModeCur = 0;
            _fbInfoModeLast = 0;
            _fbConstructingCur = 0;
            _fbConstructingLast = 0;
            _fbBelowThresholdCur = 0;
            _fbBelowThresholdLast = 0;
            _fbPrefabRejectedCur = 0;
            _fbPrefabRejectedLast = 0;
            _fbCapacityCur = 0;
            _fbCapacityLast = 0;
            _fbExceptionCur = 0;
            _fbExceptionLast = 0;
            _fbFlushReplayCur = 0;
            _fbFlushReplayLast = 0;
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static void ReleaseGpuResources()
        {
            try { RenderTexture.active = null; } catch { }
            try
            {
                if (_idsInitialized)
                    Shader.SetGlobalBuffer(_idInstances, (ComputeBuffer)null);
            }
            catch { }

            for (int i = 0; i < MaxTrackedPrefabs; i++)
            {
                Material lm = _prefabs[i].LodMat;
                if (lm != null)
                {
                    try { UnityEngine.Object.Destroy(lm); } catch { }
                    _prefabs[i].LodMat = null;
                }
            }

            try { GL.Flush(); } catch { }

            ReleaseBufferSafe(ref _sharedInstanceBuffer);
            ReleaseBufferSafe(ref _sharedArgsBuffer);

            for (int i = 0; i < _retiredCount; i++)
            {
                ReleaseBufferSafe(ref _retiredBuffers[i]);
                _retiredFrames[i] = 0;
            }
            _retiredCount = 0;
        }

        private static void RetireBufferCold(ComputeBuffer buf)
        {
            if (buf == null) return;
            if (_retiredCount < MaxRetiredBuffers)
            {
                _retiredBuffers[_retiredCount] = buf;
                _retiredFrames[_retiredCount] = RetireDelayFrames;
                _retiredCount++;
                return;
            }
            try { GL.Flush(); } catch { }
            ReleaseBufferSafe(ref buf);
        }

        private static void DrainRetiredBuffers()
        {
            int i = 0;
            while (i < _retiredCount)
            {
                int rem = _retiredFrames[i] - 1;
                if (rem <= 0)
                {
                    ReleaseBufferSafe(ref _retiredBuffers[i]);
                    int last = _retiredCount - 1;
                    _retiredBuffers[i] = _retiredBuffers[last];
                    _retiredFrames[i] = _retiredFrames[last];
                    _retiredBuffers[last] = null;
                    _retiredFrames[last] = 0;
                    _retiredCount = last;
                }
                else
                {
                    _retiredFrames[i] = rem;
                    i++;
                }
            }
        }

        private static void ReleaseBufferSafe(ref ComputeBuffer buf)
        {
            if (buf == null) return;
            try { buf.Release(); } catch { }
            buf = null;
        }

        // =====================================================================
        // Hot Rendering Hooks (ZERO newobj / newarr / box)
        // =====================================================================
        private static void BeginFrameStaging(RenderManager.CameraInfo cam)
        {
            _activeCameraInfo = cam;
            _totalThisFrame = 0;
            _interceptedCallsCur = 0;
            _overflowsEliminatedCur = 0;
            _vanillaFallbacksCur = 0;
            _fbOutsideWindowFrame = _fbOutsideWindowAccum;
            _fbOutsideWindowAccum = 0;
            _fbNullArgCur = 0;
            _fbCameraMismatchCur = 0;
            _fbInfoModeCur = 0;
            _fbConstructingCur = 0;
            _fbBelowThresholdCur = 0;
            _fbPrefabRejectedCur = 0;
            _fbCapacityCur = 0;
            _fbExceptionCur = 0;
            _fbFlushReplayCur = 0;
            int cnt = _prefabCount;
            for (int i = 0; i < cnt; i++)
            {
                _prefabs[i].Count = 0;
                _prefabs[i].MinX = 1e6f;
                _prefabs[i].MinY = 1e6f;
                _prefabs[i].MinZ = 1e6f;
                _prefabs[i].MaxX = -1e6f;
                _prefabs[i].MaxY = -1e6f;
                _prefabs[i].MaxZ = -1e6f;
            }
        }

        public static void EndRenderingPrefix(RenderManager.CameraInfo __0)
        {
            if (!_runtimeEnabled || _tripped) return;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId) return;
            BeginFrameStaging(__0);
            _inBuildingEndRendering = true;
        }

        public static void EndRenderingFinalizer()
        {
            if (!_inBuildingEndRendering) return;
            _inBuildingEndRendering = false;
            RenderManager.CameraInfo cam = _activeCameraInfo;
            _activeCameraInfo = null;
            if (!_runtimeEnabled || _tripped) return;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId) return;

            int lodBatches = 0;
            int lodInsts = 0;
            try
            {
                UpdateNightFactorGlobal();
                FlushLod(ref lodBatches, ref lodInsts);
                if (lodBatches > 0)
                    SafetyGuard.RecordSuccess(SafetyModule);
            }
            catch (Exception ex)
            {
                _flushErrors++;
                ReplayUnflushedToVanilla(cam);
                RecordHotError(ex);
            }

            if (BuildingManager.exists && lodBatches > 0)
            {
                BuildingManager.instance.m_drawCallData.m_lodCalls += lodBatches;
                if (lodInsts > lodBatches)
                    BuildingManager.instance.m_drawCallData.m_batchedCalls += (lodInsts - lodBatches);
            }

            if (_retiredCount > 0)
            {
                DrainRetiredBuffers();
            }

            _lodBatchesLastFrame = lodBatches;
            _lodInstancesLastFrame = lodInsts;
            _interceptedCallsLast = _interceptedCallsCur;
            _overflowsEliminatedLast = _overflowsEliminatedCur;
            _vanillaFallbacksLast = _vanillaFallbacksCur;
            _fbOutsideWindowLast = _fbOutsideWindowFrame;
            _fbNullArgLast = _fbNullArgCur;
            _fbCameraMismatchLast = _fbCameraMismatchCur;
            _fbInfoModeLast = _fbInfoModeCur;
            _fbConstructingLast = _fbConstructingCur;
            _fbBelowThresholdLast = _fbBelowThresholdCur;
            _fbPrefabRejectedLast = _fbPrefabRejectedCur;
            _fbCapacityLast = _fbCapacityCur;
            _fbExceptionLast = _fbExceptionCur;
            _fbFlushReplayLast = _fbFlushReplayCur;
            _lodInstancesTotal += lodInsts;
            _vanillaFallbacksTotal += _vanillaFallbacksCur;
        }

        private static void UpdateNightFactorGlobal()
        {
            float nightFactor = 0f;
            if (DayNightProperties.instance != null)
            {
                float tod = DayNightProperties.instance.m_TimeOfDay;
                float dl = (tod < 12f) ? (tod - 6f) : (18f - tod);
                nightFactor = (0.5f - dl) * 0.5f;
                if (nightFactor < 0f) nightFactor = 0f;
                else if (nightFactor > 1f) nightFactor = 1f;
            }
            else if (SimulationManager.exists && SimulationManager.instance.m_isNightTime)
            {
                nightFactor = 1f;
            }
            Shader.SetGlobalFloat(_idNightFactor, nightFactor);
        }

        private static void ReplayUnflushedToVanilla(RenderManager.CameraInfo cam)
        {
            if (cam == null) return;
            _replaying = true;
            try
            {
                int cnt = _prefabCount;
                for (int i = 0; i < cnt; i++)
                {
                    BuildingInfoBase info = _prefabs[i].Info;
                    int lc = _prefabs[i].Count;
                    BuildingLodInstanceData[] st = _prefabs[i].Staging;
                    if (info == null || _prefabs[i].TestOnly || lc <= 0 || st == null ||
                        info.m_lodLocations == null || info.m_lodStates == null ||
                        info.m_lodObjectIndices == null || info.m_lodColors == null)
                    {
                        _prefabs[i].Count = 0;
                        continue;
                    }
                    int cap = info.m_lodLocations.Length;
                    if (cap > VanillaBatchCap) cap = VanillaBatchCap;
                    if (info.m_lodStates.Length < cap) cap = info.m_lodStates.Length;
                    if (info.m_lodObjectIndices.Length < cap) cap = info.m_lodObjectIndices.Length;
                    if (info.m_lodColors.Length < cap) cap = info.m_lodColors.Length;
                    if (cap <= 0)
                    {
                        _prefabs[i].Count = 0;
                        continue;
                    }
                    int offset = 0;
                    while (offset < lc)
                    {
                        int chunk = lc - offset;
                        if (chunk > cap) chunk = cap;
                        for (int k = 0; k < chunk; k++)
                        {
                            BuildingLodInstanceData d = st[offset + k];
                            Matrix4x4 m;
                            m.m00 = d.Row0.x; m.m01 = d.Row0.y; m.m02 = d.Row0.z; m.m03 = d.Row0.w;
                            m.m10 = d.Row1.x; m.m11 = d.Row1.y; m.m12 = d.Row1.z; m.m13 = d.Row1.w;
                            m.m20 = d.Row2.x; m.m21 = d.Row2.y; m.m22 = d.Row2.z; m.m23 = d.Row2.w;
                            m.m30 = 0f; m.m31 = 0f; m.m32 = 0f; m.m33 = 1f;
                            info.m_lodLocations[k] = m;
                            info.m_lodStates[k] = d.State;
                            info.m_lodObjectIndices[k] = d.ObjectIndex;
                            info.m_lodColors[k] = d.Color;
                        }
                        info.m_lodMin.x = _prefabs[i].MinX;
                        info.m_lodMin.y = _prefabs[i].MinY;
                        info.m_lodMin.z = _prefabs[i].MinZ;
                        info.m_lodMax.x = _prefabs[i].MaxX;
                        info.m_lodMax.y = _prefabs[i].MaxY;
                        info.m_lodMax.z = _prefabs[i].MaxZ;
                        info.m_lodCount = chunk;
                        try
                        {
                            Building.RenderLod(cam, info);
                        }
                        catch
                        {
                            info.m_lodMin.x = 100000f; info.m_lodMin.y = 100000f; info.m_lodMin.z = 100000f;
                            info.m_lodMax.x = -100000f; info.m_lodMax.y = -100000f; info.m_lodMax.z = -100000f;
                            info.m_lodCount = 0;
                        }
                        _vanillaFallbacksCur += chunk;
                        _fbFlushReplayCur += chunk;
                        offset += chunk;
                    }
                    _prefabs[i].Count = 0;
                }
            }
            finally
            {
                _replaying = false;
            }
        }

        private static int FindSlotFast(BuildingInfoBase info)
        {
            int cnt = _prefabCount;
            for (int i = 0; i < cnt; i++)
            {
                if (ReferenceEquals(_prefabs[i].Info, info))
                    return i;
            }
            return -1;
        }

        public static bool RenderLodPrefix(RenderManager.CameraInfo cameraInfo, BuildingInfoBase info)
        {
            if (_replaying || !_runtimeEnabled || _tripped || _backend == BackendKind.None)
                return true;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId)
                return true;
            if (!_inBuildingEndRendering)
            {
                _fbOutsideWindowAccum++;
                return true;
            }
            if (cameraInfo == null || ReferenceEquals(info, null))
            {
                _vanillaFallbacksCur++;
                _fbNullArgCur++;
                return true;
            }
            if (!ReferenceEquals(cameraInfo, _activeCameraInfo))
            {
                _vanillaFallbacksCur++;
                _fbCameraMismatchCur++;
                return true;
            }
            if (info.m_lodCount <= 0)
                return true;

            try
            {
                if (!IsInfoModeNone())
                {
                    _vanillaFallbacksCur++;
                    _fbInfoModeCur++;
                    return true;
                }

                // Selective overflow-only gate: leave standalone 1..7-building batches in vanilla's single combined draw!
                // If an earlier overflow batch already staged instances this frame (Count > 0), keep staging the tail batch.
                int slotIdx = FindSlotFast(info);
                if ((slotIdx < 0 || _prefabs[slotIdx].Count == 0) && info.m_lodCount < VanillaBatchCap)
                {
                    _vanillaFallbacksCur++;
                    _fbBelowThresholdCur++;
                    return true;
                }

                if (slotIdx < 0)
                    slotIdx = FindOrRegisterPrefab(info);
                if (slotIdx < 0)
                {
                    _vanillaFallbacksCur++;
                    _fbPrefabRejectedCur++;
                    return true;
                }

                if (TryStageBatch(slotIdx, info))
                {
                    return false; // Suppress vanilla RenderLod ONLY after all buildings in batch were staged.
                }

                _vanillaFallbacksCur++;
                return true;
            }
            catch (Exception ex)
            {
                RecordHotError(ex);
                _vanillaFallbacksCur++;
                _fbExceptionCur++;
                return true;
            }
        }

        private static bool IsInfoModeNone()
        {
            if (_useTestOverride) return _testInfoMode == 0;
            return !InfoManager.exists || InfoManager.instance.CurrentMode == InfoManager.InfoMode.None;
        }

        private static bool TryStageBatch(int slotIdx, BuildingInfoBase info)
        {
            if ((uint)slotIdx >= (uint)_prefabCount)
            {
                _fbPrefabRejectedCur++;
                return false;
            }
            int n = info.m_lodCount;
            Matrix4x4[] tr = info.m_lodLocations;
            Vector4[] stArr = info.m_lodStates;
            Vector4[] oi = info.m_lodObjectIndices;
            Vector4[] col = info.m_lodColors;
            if (n <= 0 || tr == null || stArr == null || oi == null || col == null ||
                n > tr.Length || n > stArr.Length || n > oi.Length || n > col.Length)
            {
                _fbNullArgCur++;
                return false;
            }

            // Constructing/collapsing buildings (state.y < 999) fall back the whole batch to vanilla.
            for (int k = 0; k < n; k++)
            {
                if (stArr[k].y < 999f)
                {
                    _fbConstructingCur++;
                    return false;
                }
            }

            if (_totalThisFrame + n > MaxInstancesPerFrame)
            {
                _fbCapacityCur++;
                return false;
            }

            int c = _prefabs[slotIdx].Count;
            int needed = c + n;
            if (needed > _prefabs[slotIdx].Capacity)
            {
                if (_prefabs[slotIdx].TestOnly || needed > MaxPerPrefab || !TryGrowSlotCold(slotIdx, needed))
                {
                    _fbCapacityCur++;
                    return false;
                }
            }

            BuildingLodInstanceData[] st = _prefabs[slotIdx].Staging;
            if (st == null)
            {
                _fbCapacityCur++;
                return false;
            }

            for (int k = 0; k < n; k++)
            {
                int dst = c + k;
                Matrix4x4 m = tr[k];
                st[dst].Row0.x = m.m00; st[dst].Row0.y = m.m01; st[dst].Row0.z = m.m02; st[dst].Row0.w = m.m03;
                st[dst].Row1.x = m.m10; st[dst].Row1.y = m.m11; st[dst].Row1.z = m.m12; st[dst].Row1.w = m.m13;
                st[dst].Row2.x = m.m20; st[dst].Row2.y = m.m21; st[dst].Row2.z = m.m22; st[dst].Row2.w = m.m23;
                st[dst].State = stArr[k];
                st[dst].ObjectIndex = oi[k];
                st[dst].Color = col[k];
            }

            if (info.m_lodMin.x < _prefabs[slotIdx].MinX) _prefabs[slotIdx].MinX = info.m_lodMin.x;
            if (info.m_lodMin.y < _prefabs[slotIdx].MinY) _prefabs[slotIdx].MinY = info.m_lodMin.y;
            if (info.m_lodMin.z < _prefabs[slotIdx].MinZ) _prefabs[slotIdx].MinZ = info.m_lodMin.z;
            if (info.m_lodMax.x > _prefabs[slotIdx].MaxX) _prefabs[slotIdx].MaxX = info.m_lodMax.x;
            if (info.m_lodMax.y > _prefabs[slotIdx].MaxY) _prefabs[slotIdx].MaxY = info.m_lodMax.y;
            if (info.m_lodMax.z > _prefabs[slotIdx].MaxZ) _prefabs[slotIdx].MaxZ = info.m_lodMax.z;

            // Reset vanilla accumulators in place (ZERO new Vector3 allocation)
            info.m_lodMin.x = 100000f; info.m_lodMin.y = 100000f; info.m_lodMin.z = 100000f;
            info.m_lodMax.x = -100000f; info.m_lodMax.y = -100000f; info.m_lodMax.z = -100000f;
            info.m_lodCount = 0;

            _prefabs[slotIdx].Count = needed;
            _totalThisFrame += n;
            _interceptedCallsCur++;
            if (n >= VanillaBatchCap || n >= tr.Length) _overflowsEliminatedCur++;
            return true;
        }

        private static bool EnsureSharedBuffersCold(int needed)
        {
            if (_sharedArgsBuffer == null)
            {
                _sharedArgs = new uint[MaxTrackedPrefabs * 5];
                _sharedArgsBuffer = new ComputeBuffer(MaxTrackedPrefabs, ArgsStrideBytes, ComputeBufferType.IndirectArguments);
            }
            if (_sharedInstanceBuffer != null && _sharedCapacity >= needed)
                return true;

            int newCap = (_sharedCapacity > 0) ? (_sharedCapacity * 2) : InitialSharedCapacity;
            while (newCap < needed && newCap < MaxInstancesPerFrame)
                newCap *= 2;
            if (newCap > MaxInstancesPerFrame) newCap = MaxInstancesPerFrame;
            if (newCap < needed) return false;

            BuildingLodInstanceData[] newStaging = new BuildingLodInstanceData[newCap];
            ComputeBuffer newBuf = new ComputeBuffer(newCap, InstanceDataStride);
            ComputeBuffer oldBuf = _sharedInstanceBuffer;
            _sharedStaging = newStaging;
            _sharedInstanceBuffer = newBuf;
            _sharedCapacity = newCap;
            if (oldBuf != null)
                RetireBufferCold(oldBuf);
            return true;
        }

        private static void ThrowSharedCapacityCold(int totalActive)
        {
            throw new InvalidOperationException("BuildingLodInstancer shared buffer capacity exceeded: " + totalActive);
        }

        private static void FlushLod(ref int lodBatches, ref int lodInsts)
        {
            int cnt = _prefabCount;
            int totalActive = 0;
            int activeSlots = 0;
            for (int i = 0; i < cnt; i++)
            {
                int n = _prefabs[i].Count;
                if (n <= 0 || _prefabs[i].TestOnly) continue;
                if (_prefabs[i].LodMat == null || _prefabs[i].LodMesh == null) continue;
                totalActive += n;
                activeSlots++;
            }
            if (activeSlots == 0 || totalActive <= 0) return;

            if (_sharedInstanceBuffer == null || _sharedArgsBuffer == null || _sharedCapacity < totalActive)
            {
                if (!EnsureSharedBuffersCold(totalActive))
                    ThrowSharedCapacityCold(totalActive);
            }

            // Pack all active overflow prefabs contiguously into 1 shared staging array + 1 shared args array.
            int writeOffset = 0;
            int argIdx = 0;
            for (int i = 0; i < cnt; i++)
            {
                int n = _prefabs[i].Count;
                if (n <= 0 || _prefabs[i].TestOnly) continue;
                if (_prefabs[i].LodMat == null || _prefabs[i].LodMesh == null) continue;

                Array.Copy(_prefabs[i].Staging, 0, _sharedStaging, writeOffset, n);
                _prefabs[i].BaseInstance = writeOffset;
                _prefabs[i].ArgsIndex = argIdx;
                int aOff = argIdx * 5;
                _sharedArgs[aOff + 0] = _prefabs[i].IndexCount;
                _sharedArgs[aOff + 1] = (uint)n;
                _sharedArgs[aOff + 2] = _prefabs[i].IndexStart;
                _sharedArgs[aOff + 3] = 0u;
                _sharedArgs[aOff + 4] = 0u;
                writeOffset += n;
                argIdx++;
            }

            // EXACTLY 2 GPU uploads + 1 global bind for the entire frame regardless of prefab count!
            _sharedInstanceBuffer.SetData(_sharedStaging);
            _sharedArgsBuffer.SetData(_sharedArgs);
            Shader.SetGlobalBuffer(_idInstances, _sharedInstanceBuffer);

            for (int i = 0; i < cnt; i++)
            {
                int n = _prefabs[i].Count;
                if (n <= 0 || _prefabs[i].TestOnly) continue;
                Material mat = _prefabs[i].LodMat;
                Mesh mesh = _prefabs[i].LodMesh;
                if (mat == null || mesh == null) continue;

                float baseF = (float)_prefabs[i].BaseInstance;
                if (_prefabs[i].LastBaseInstance != baseF)
                {
                    mat.SetFloat(_idBaseInstance, baseF);
                    _prefabs[i].LastBaseInstance = baseF;
                }

                Vector3 bMin;
                bMin.x = _prefabs[i].MinX - 100f;
                bMin.y = _prefabs[i].MinY - 100f;
                bMin.z = _prefabs[i].MinZ - 100f;
                Vector3 bMax;
                bMax.x = _prefabs[i].MaxX + 100f;
                bMax.y = _prefabs[i].MaxY + 100f;
                bMax.z = _prefabs[i].MaxZ + 100f;
                if (bMax.x < bMin.x || bMax.y < bMin.y || bMax.z < bMin.z)
                {
                    bMin.x = -10000f; bMin.y = -2000f; bMin.z = -10000f;
                    bMax.x = 10000f; bMax.y = 2000f; bMax.z = 10000f;
                }
                _prefabs[i].LodBounds.SetMinMax(bMin, bMax);

                Graphics.DrawMeshInstancedIndirect(mesh, 0, mat, _prefabs[i].LodBounds,
                    _sharedArgsBuffer, _prefabs[i].ArgsIndex * ArgsStrideBytes, null,
                    UnityEngine.Rendering.ShadowCastingMode.On, true, _prefabs[i].Layer);
                lodBatches++;
                lodInsts += n;
                _prefabs[i].Count = 0;
            }
        }

        private static bool TryGrowSlotCold(int slotIdx, int needed)
        {
            int oldCap = _prefabs[slotIdx].Capacity;
            if (oldCap >= MaxPerPrefab) return false;
            int newCap = oldCap * 2;
            if (newCap < InitialPerPrefab) newCap = InitialPerPrefab;
            if (newCap < needed) newCap = needed;
            if (newCap > MaxPerPrefab) newCap = MaxPerPrefab;
            if (newCap < needed) return false;

            int n = _prefabs[slotIdx].Count;
            BuildingLodInstanceData[] newStaging = new BuildingLodInstanceData[newCap];
            if (_prefabs[slotIdx].Staging != null && n > 0)
                Array.Copy(_prefabs[slotIdx].Staging, newStaging, n);
            _prefabs[slotIdx].Staging = newStaging;
            _prefabs[slotIdx].Capacity = newCap;
            return true;
        }

        private static int FindOrRegisterPrefab(BuildingInfoBase info)
        {
            int cnt = _prefabCount;
            for (int i = 0; i < cnt; i++)
            {
                if (ReferenceEquals(_prefabs[i].Info, info))
                    return i;
            }
            int rej = _rejectedPrefabCount;
            for (int i = 0; i < rej; i++)
            {
                if (ReferenceEquals(_rejectedPrefabs[i], info))
                    return -1;
            }
            if (cnt >= MaxTrackedPrefabs)
            {
                RecordRejectedPrefab(info, "slot_cap");
                return -1;
            }
            return RegisterPrefabCold(cnt, info);
        }

        private static void RecordRejectedPrefab(BuildingInfoBase info, string reason)
        {
            if (info != null && _rejectedPrefabCount < MaxTrackedPrefabs)
            {
                _rejectedPrefabs[_rejectedPrefabCount] = info;
                _rejectedPrefabCount++;
            }
            if (_coldLogCount < 10)
            {
                _coldLogCount++;
                string pName = (info != null && !string.IsNullOrEmpty(info.name)) ? info.name : "<null>";
                SafetyGuard.Log("BuildingLodInstancer prefab REJECTED: name=" + pName + ", reason=" + reason);
            }
        }

        private static int RegisterPrefabCold(int slotIdx, BuildingInfoBase info)
        {
            if (info == null || info.m_lodMeshCombined1 == null || info.m_lodMaterialCombined == null)
            {
                RecordRejectedPrefab(info, "null_lod_mesh_or_mat");
                return -1;
            }
            if (info.m_requireHeightMap)
            {
                RecordRejectedPrefab(info, "require_height_map");
                return -1;
            }
            if (info.m_requireWaterMap)
            {
                RecordRejectedPrefab(info, "require_water_map");
                return -1;
            }
            if (info.m_hasVertexAnimation)
            {
                RecordRejectedPrefab(info, "vertex_animation");
                return -1;
            }
            if (info.m_lodHasDifferentShader)
            {
                RecordRejectedPrefab(info, "different_lod_shader");
                return -1;
            }
            Material srcMat = info.m_lodMaterialCombined;
            string shaderName = (srcMat.shader != null) ? (srcMat.shader.name ?? "") : "<null>";
            if (shaderName != "Custom/Buildings/Building/Default")
            {
                RecordRejectedPrefab(info, "shader=" + shaderName);
                return -1;
            }
            if (_shaderLodIndirect == null || !_shaderLodIndirect.isSupported)
            {
                RecordRejectedPrefab(info, "shader_unsupported");
                return -1;
            }

            uint idxCount = 0u;
            uint idxStart = 0u;
            try
            {
                idxCount = info.m_lodMeshCombined1.GetIndexCount(0);
                idxStart = info.m_lodMeshCombined1.GetIndexStart(0);
            }
            catch (Exception ex)
            {
                RecordRejectedPrefab(info, "lod_mesh_query:" + ex.GetType().Name);
                return -1;
            }
            if (idxCount == 0u)
            {
                RecordRejectedPrefab(info, "index_count_0");
                return -1;
            }

            // IMPORTANT (Unity 5.6.7f1 DX11): NEVER call dstMat.SetBuffer("_CS1BuildingLodInstances", null)
            // because it shadows Shader.SetGlobalBuffer on this material!
            Material dstMat = new Material(_shaderLodIndirect);
            dstMat.hideFlags = HideFlags.HideAndDontSave;
            Texture mainTex = srcMat.HasProperty(_idMainTex) ? srcMat.GetTexture(_idMainTex) : null;
            Texture xysTex = srcMat.HasProperty(_idXysMap) ? srcMat.GetTexture(_idXysMap) : null;
            Texture aciTex = srcMat.HasProperty(_idAciMap) ? srcMat.GetTexture(_idAciMap) : null;
            Vector4 floorParams = srcMat.HasProperty(_idFloorParams)
                ? srcMat.GetVector(_idFloorParams)
                : new Vector4(0f, 3f, 3f, 0f);

            bool hasObjectColorMap = RenderManager.exists && RenderManager.instance.m_objectColorMap != null;
            bool hasBuildingBase = false;
            bool hasBuildingGlobals = false;
            if (BuildingManager.exists && BuildingManager.instance.m_properties != null)
            {
                BuildingProperties bp = BuildingManager.instance.m_properties;
                hasBuildingBase = bp.m_baseDiffuse != null;
                hasBuildingGlobals = (bp.m_burnedDiffuse != null && bp.m_abandonedDiffuse != null && bp.m_lightColorPalette != null);
            }

            if (mainTex != null) dstMat.SetTexture(_idMainTex, mainTex);
            if (xysTex != null)
            {
                dstMat.SetTexture(_idXysMap, xysTex);
                dstMat.SetFloat(_idHasXysMap, 1f);
            }
            else
            {
                dstMat.SetFloat(_idHasXysMap, 0f);
            }
            if (aciTex != null)
            {
                dstMat.SetTexture(_idAciMap, aciTex);
                dstMat.SetFloat(_idHasAciMap, 1f);
            }
            else
            {
                dstMat.SetFloat(_idHasAciMap, 0f);
            }
            dstMat.SetVector(_idFloorParams, floorParams);
            dstMat.SetFloat(_idHasObjectColorMap, hasObjectColorMap ? 1f : 0f);
            dstMat.SetFloat(_idHasBuildingBase, hasBuildingBase ? 1f : 0f);
            dstMat.SetFloat(_idHasBuildingGlobals, hasBuildingGlobals ? 1f : 0f);

            PrefabSlot slot = new PrefabSlot();
            slot.Info = info;
            slot.LodMesh = info.m_lodMeshCombined1;
            slot.LodMat = dstMat;
            slot.IndexCount = idxCount;
            slot.IndexStart = idxStart;
            slot.Layer = info.m_prefabDataLayer;
            slot.Capacity = InitialPerPrefab;
            slot.Staging = new BuildingLodInstanceData[InitialPerPrefab];
            slot.LastBaseInstance = -1f;
            slot.LodBounds = new Bounds(Vector3.zero, new Vector3(20000f, 4000f, 20000f));
            slot.HasGpuResources = true;

#if RENDER_DIAG
            LogBuildingLodAtlasDiagnosticsOnce(info, shaderName, idxCount, mainTex, xysTex, aciTex,
                floorParams, hasObjectColorMap, hasBuildingBase, hasBuildingGlobals);
#endif

            if (_coldLogCount < 10)
            {
                _coldLogCount++;
                SafetyGuard.Log("BuildingLodInstancer prefab REGISTERED (overflow): name=" + (info.name ?? "<null>") +
                    ", shader=" + shaderName +
                    ", idxCount=" + idxCount +
                    ", layer=" + slot.Layer);
            }

            _prefabs[slotIdx] = slot;
            _prefabCount = slotIdx + 1;
            return slotIdx;
        }

#if RENDER_DIAG
        private static void LogBuildingLodAtlasDiagnosticsOnce(
            BuildingInfoBase info, string shaderName, uint idxCount, Texture rgb, Texture xys, Texture aci,
            Vector4 floorParams, bool hasObjColor, bool hasBase, bool hasGlobals)
        {
            if (_atlasLogged || info == null) return;
            _atlasLogged = true;
            try
            {
                int verts = (info.m_lodMeshCombined1 != null) ? info.m_lodMeshCombined1.vertexCount : -1;
                SafetyGuard.Log("BuildingLodInstancer ATLAS DIAG: prefab=" + (info.name ?? "<null>") +
                    ", shader=" + shaderName +
                    ", verts=" + verts +
                    ", idxs=" + idxCount +
                    ", rgb=[" + SampleAtlasStats(rgb) + "]" +
                    ", xys=[" + SampleAtlasStats(xys) + "]" +
                    ", aci=[" + SampleAtlasStats(aci) + "]" +
                    ", floorParams=(" + floorParams.x.ToString("F2") + "," + floorParams.y.ToString("F2") + "," + floorParams.z.ToString("F2") + ")" +
                    ", hasObjColor=" + (hasObjColor ? "1" : "0") +
                    ", hasBase=" + (hasBase ? "1" : "0") +
                    ", hasGlobals=" + (hasGlobals ? "1" : "0"));
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("BuildingLodInstancer.LogBuildingLodAtlasDiagnosticsOnce", ex);
            }
        }

        private static string SampleAtlasStats(Texture tex)
        {
            if (tex == null) return "null";
            RenderTexture prev = RenderTexture.active;
            RenderTexture tmp = null;
            Texture2D read = null;
            try
            {
                tmp = RenderTexture.GetTemporary(32, 32, 0, RenderTextureFormat.ARGB32, RenderTextureReadWrite.Linear);
                Graphics.Blit(tex, tmp);
                RenderTexture.active = tmp;
                read = new Texture2D(32, 32, TextureFormat.RGBA32, false, true);
                read.ReadPixels(new Rect(0, 0, 32, 32), 0, 0);
                read.Apply();
                Color32[] px = read.GetPixels32();
                int n = px.Length;
                double sr = 0, sg = 0, sb = 0, sa = 0;
                for (int i = 0; i < n; i++)
                {
                    sr += px[i].r; sg += px[i].g; sb += px[i].b; sa += px[i].a;
                }
                double inv = (n > 0) ? (1.0 / (n * 255.0)) : 0.0;
                return tex.width + "x" + tex.height +
                    " meanRGBA=(" + (sr * inv).ToString("F2") + "," + (sg * inv).ToString("F2") + "," + (sb * inv).ToString("F2") + "," + (sa * inv).ToString("F2") + ")";
            }
            catch (Exception ex)
            {
                return "err:" + ex.GetType().Name;
            }
            finally
            {
                RenderTexture.active = prev;
                if (tmp != null) { try { RenderTexture.ReleaseTemporary(tmp); } catch { } }
                if (read != null) { try { UnityEngine.Object.Destroy(read); } catch { } }
            }
        }
#endif

        private static void RecordHotError(Exception ex)
        {
            if (SafetyGuard.RecordError(SafetyModule, ex))
            {
                _tripped = true;
                _runtimeEnabled = false;
                ReleaseAllBuffers();
            }
        }

        internal static void GetExtendedStatsSnapshot(
            out bool enabled,
            out bool patched,
            out string backend,
            out bool bundleOk,
            out int bundleAssetsCount,
            out string loadError,
            out int lodBatches,
            out int lodInstances,
            out long interceptedCalls,
            out long overflowsEliminated,
            out long fallbacks,
            out long flushErrors,
            out bool tripped)
        {
            enabled = _runtimeEnabled;
            patched = _isPatched;
            backend = _backend.ToString();
            bundleOk = _bundleOk;
            bundleAssetsCount = _bundleAssetsCount;
            loadError = _loadError ?? "";
            lodBatches = _lodBatchesLastFrame;
            lodInstances = _lodInstancesLastFrame;
            interceptedCalls = _interceptedCallsLast;
            overflowsEliminated = _overflowsEliminatedLast;
            fallbacks = _vanillaFallbacksLast;
            flushErrors = _flushErrors;
            tripped = _tripped;
        }

        internal static void GetFallbackTelemetrySnapshot(
            out long outsideWindow,
            out long nullArg,
            out long cameraMismatch,
            out long infoMode,
            out long constructing,
            out long prefabRejected,
            out long capacity,
            out long exceptionCount,
            out long flushReplay,
            out long belowThreshold,
            out int registeredPrefabs,
            out int rejectedPrefabs)
        {
            outsideWindow = _fbOutsideWindowLast;
            nullArg = _fbNullArgLast;
            cameraMismatch = _fbCameraMismatchLast;
            infoMode = _fbInfoModeLast;
            constructing = _fbConstructingLast;
            prefabRejected = _fbPrefabRejectedLast;
            capacity = _fbCapacityLast;
            exceptionCount = _fbExceptionLast;
            flushReplay = _fbFlushReplayLast;
            belowThreshold = _fbBelowThresholdLast;
            registeredPrefabs = _prefabCount;
            rejectedPrefabs = _rejectedPrefabCount;
        }

        internal static int SharedBufferCapacity { get { return _sharedCapacity; } }

        // =====================================================================
        // Offline Unit-Test Helpers (used by tests/V13Step34Checks.ps1)
        // =====================================================================
        internal static void ResetTestState()
        {
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _tripped = false;
            _isPatched = false;
            _runtimeEnabled = false;
            _inBuildingEndRendering = false;
            _replaying = false;
            _useTestOverride = false;
            _testInfoMode = 0;
            _activeCameraInfo = null;
            _backend = BackendKind.None;
            _bundleOk = false;
            _bundleBytes = 0;
            _bundleAssetsCount = 0;
            _loadSource = "none";
            _loadError = "";
            _flushErrors = 0;
            _lodInstancesTotal = 0;
            _vanillaFallbacksTotal = 0;
            ReleaseAllBuffers();
            SafetyGuard.ResetAll();
        }

        internal static void SetPatchedStateForTest(bool patched, int backendKind)
        {
            _isPatched = patched;
            _backend = (BackendKind)backendKind;
        }

        internal static void ConfigureForTest(bool enabled, int backendKind, bool inEndRendering, int infoMode, RenderManager.CameraInfo cam)
        {
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _runtimeEnabled = enabled;
            _backend = (BackendKind)backendKind;
            _inBuildingEndRendering = inEndRendering;
            _replaying = false;
            _useTestOverride = true;
            _testInfoMode = infoMode;
            _activeCameraInfo = cam;
            _totalThisFrame = 0;
            _interceptedCallsCur = 0;
            _overflowsEliminatedCur = 0;
            _vanillaFallbacksCur = 0;
            _fbOutsideWindowAccum = 0;
            _fbOutsideWindowFrame = 0;
            _fbNullArgCur = 0;
            _fbCameraMismatchCur = 0;
            _fbInfoModeCur = 0;
            _fbConstructingCur = 0;
            _fbBelowThresholdCur = 0;
            _fbPrefabRejectedCur = 0;
            _fbCapacityCur = 0;
            _fbExceptionCur = 0;
            _fbFlushReplayCur = 0;
            for (int i = 0; i < _prefabCount; i++) _prefabs[i].Count = 0;
        }

        internal static void RegisterTestPrefab(int slotIdx, BuildingInfoBase info, int cap)
        {
            if ((uint)slotIdx >= (uint)MaxTrackedPrefabs) return;
            _prefabs[slotIdx] = new PrefabSlot();
            _prefabs[slotIdx].Info = info;
            _prefabs[slotIdx].TestOnly = true;
            _prefabs[slotIdx].Capacity = cap;
            if (cap > 0) _prefabs[slotIdx].Staging = new BuildingLodInstanceData[cap];
            _prefabs[slotIdx].LastBaseInstance = -1f;
            _prefabs[slotIdx].MinX = 1e6f; _prefabs[slotIdx].MinY = 1e6f; _prefabs[slotIdx].MinZ = 1e6f;
            _prefabs[slotIdx].MaxX = -1e6f; _prefabs[slotIdx].MaxY = -1e6f; _prefabs[slotIdx].MaxZ = -1e6f;
            if (slotIdx + 1 > _prefabCount) _prefabCount = slotIdx + 1;
        }

        internal static void SimulateFlushForTest(out int lodBatches, out int lodInsts)
        {
            lodBatches = 0;
            lodInsts = 0;
            for (int i = 0; i < _prefabCount; i++)
            {
                if (_prefabs[i].Count > 0)
                {
                    lodBatches++;
                    lodInsts += _prefabs[i].Count;
                    _prefabs[i].Count = 0;
                }
            }
            if (_retiredCount > 0) DrainRetiredBuffers();
            _lodBatchesLastFrame = lodBatches;
            _lodInstancesLastFrame = lodInsts;
            _interceptedCallsLast = _interceptedCallsCur;
            _overflowsEliminatedLast = _overflowsEliminatedCur;
            _vanillaFallbacksLast = _vanillaFallbacksCur;
            _fbOutsideWindowLast = _fbOutsideWindowFrame + _fbOutsideWindowAccum;
            _fbNullArgLast = _fbNullArgCur;
            _fbCameraMismatchLast = _fbCameraMismatchCur;
            _fbInfoModeLast = _fbInfoModeCur;
            _fbConstructingLast = _fbConstructingCur;
            _fbBelowThresholdLast = _fbBelowThresholdCur;
            _fbPrefabRejectedLast = _fbPrefabRejectedCur;
            _fbCapacityLast = _fbCapacityCur;
            _fbExceptionLast = _fbExceptionCur;
            _fbFlushReplayLast = _fbFlushReplayCur;
            _lodInstancesTotal += lodInsts;
            _vanillaFallbacksTotal += _vanillaFallbacksCur;
            _totalThisFrame = 0;
            _interceptedCallsCur = 0;
            _overflowsEliminatedCur = 0;
            _vanillaFallbacksCur = 0;
            _fbOutsideWindowAccum = 0;
            _fbOutsideWindowFrame = 0;
            _fbNullArgCur = 0;
            _fbCameraMismatchCur = 0;
            _fbInfoModeCur = 0;
            _fbConstructingCur = 0;
            _fbBelowThresholdCur = 0;
            _fbPrefabRejectedCur = 0;
            _fbCapacityCur = 0;
            _fbExceptionCur = 0;
            _fbFlushReplayCur = 0;
            _inBuildingEndRendering = false;
            _activeCameraInfo = null;
        }

        internal static bool SimulateErrorForTest(Exception ex)
        {
            RecordHotError(ex);
            return _tripped;
        }
    }
}
