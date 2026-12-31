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
    /// Isolated, opt-in GPU instancing renderer for CS1 standalone trees (TreeManager.EndRenderingImpl).
    /// Clean-room Unity 5.6.7f1 DX11 implementation targeting CS1Turbo/TreeNearInstancedIndirect (SM 4.5),
    /// CS1Turbo/TreeLodInstancedIndirect (SM 4.5), and CS1Turbo/TreeNearInstancedDMI (SM 3.5 fallback).
    /// Strictly C# 3.0 / .NET 3.5, bounded pre-allocated pools, zero heap allocations on hot paths.
    /// Building and net trees (outside TreeManager.EndRenderingImpl) always bypass to vanilla.
    /// </summary>
    public static class TreeInstancer
    {
        public const int MaxTrackedPrefabs = 64;
        public const int MaxNearInstances = 8192;
        public const int MaxLodInstances = 32768;
        public const int MaxNearPerPrefab = 2048;
        public const int MaxLodPerPrefab = 4096;
        private const int InitialNearPerPrefab = 64;
        private const int InitialLodPerPrefab = 128;
        private const int MaxRetiredBuffers = 256;
        private const int RetireDelayFrames = 8;
        private const int MaxDmiBatch = 500; // Unity 5.6 UNITY_MAX_INSTANCE_COUNT = 500
        private const int InstanceDataStride = 48; // 3 * Vector4 (posScale, colorWind, indexRuined)
        private const string SafetyModule = "TreeInstancer";

        private const string EmbeddedBundleName = "CS1Turbo.Resources.cs1turbo-trees-win.bundle";
        private const string SidecarBundleFile = "cs1turbo-trees-win.bundle";
        private const string ShaderNameNearIndirect = "CS1Turbo/TreeNearInstancedIndirect";
        private const string ShaderNameNearDmi = "CS1Turbo/TreeNearInstancedDMI";
        private const string ShaderNameLodIndirect = "CS1Turbo/TreeLodInstancedIndirect";
        private const string AssetPathNearIndirect = "assets/shaders/cs1turbo_treenearindirect.shader";
        private const string AssetPathNearDmi = "assets/shaders/cs1turbo_treeneardmi.shader";
        private const string AssetPathLodIndirect = "assets/shaders/cs1turbo_treelodindirect.shader";

        public enum BackendKind
        {
            None = 0,
            Indirect = 1,
            DrawMeshInstanced = 2
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct TreeInstanceData
        {
            public Vector4 PosScale;    // xyz world pos (LOD adds m_center.y * (scale - 1)), w scale
            public Vector4 ColorWind;   // rgb tint (LOD .linear), a wind speed
            public Vector4 IndexRuined; // xyz objectIndex.xyz, w disableRuined (0/1)
        }

        private struct PrefabSlot
        {
            public TreeInfo Info;
            public Mesh NearMesh;
            public Material NearMat;
            public Mesh LodMesh;
            public Material LodMat;
            public ComputeBuffer NearBuffer;
            public ComputeBuffer NearArgsBuffer;
            public ComputeBuffer LodBuffer;
            public ComputeBuffer LodArgsBuffer;
            public uint[] NearArgs;
            public uint[] LodArgs;
            public TreeInstanceData[] NearStaging;
            public TreeInstanceData[] LodStaging;
            public float[] NearRawBrightness;
            public float[] LodRawBrightness;
            public int NearCount;
            public int NearCapacity;
            public int LodCount;
            public int LodCapacity;
            public Bounds NearBounds;
            public Bounds LodBounds;
            public float NearMinX;
            public float NearMinY;
            public float NearMinZ;
            public float NearMaxX;
            public float NearMaxY;
            public float NearMaxZ;
            public float LodMinX;
            public float LodMinY;
            public float LodMinZ;
            public float LodMaxX;
            public float LodMaxY;
            public float LodMaxZ;
            public int NearLayer;
            public int LodLayer;
            public float LodCenterOffsetY;
            public Color DefaultColor;
            public bool NearEligible;
            public bool LodEligible;
            public bool HasLodMesh;
            public bool HasGpuResources;
            public bool TestOnly;
        }

        private static readonly PrefabSlot[] _prefabs = new PrefabSlot[MaxTrackedPrefabs];
        private static int _prefabCount = 0;
        private static readonly ComputeBuffer[] _retiredBuffers = new ComputeBuffer[MaxRetiredBuffers];
        private static readonly int[] _retiredFrames = new int[MaxRetiredBuffers];
        private static int _retiredCount = 0;

        // Pre-allocated scratch buffers for DrawMeshInstanced fallback (0 hot allocs)
        private static readonly Matrix4x4[] _dmiMatrices = new Matrix4x4[MaxDmiBatch];
        private static readonly Vector4[] _dmiColors = new Vector4[MaxDmiBatch];
        private static readonly Vector4[] _dmiObjIdx = new Vector4[MaxDmiBatch];
        private static readonly float[] _dmiDisableRuined = new float[MaxDmiBatch];
        private static MaterialPropertyBlock _dmiBlock;

        // Loaded bundle shaders
        private static Shader _shaderNearIndirect;
        private static Shader _shaderNearDmi;
        private static Shader _shaderLodIndirect;
        private static bool _bundleAttempted = false;
        private static bool _bundleOk = false;
        private static int _bundleBytes = 0;
        private static int _bundleAssetsCount = 0;
        private static string _loadSource = "none";
        private static string _loadError = "";

        // Cached shader property IDs
        private static int _idInstances;
        private static int _idMainTex;
        private static int _idXysMap;
        private static int _idXycaMap;
        private static int _idHasXycaMap;
        private static int _idShadowAMap;
        private static int _idHasShadowAMap;
        private static int _idShadowMatrix;
        private static int _idTileRect;
        private static int _idCutoff;
        private static int _idShininess;
        private static int _idColor;
        private static int _idObjectIndex;
        private static int _idDisableRuined;
        private static bool _idsInitialized = false;

        // Runtime state
        private static BackendKind _backend = BackendKind.None;
        private static bool _isLinearColorSpace = true;
        private static bool _runtimeEnabled = false;
        private static bool _allSourcesEnabled = false;
        private static bool _lodEnabled = true;
        private static bool _isPatched = false;
        private static bool _tripped = false;
        private static bool _inTreeEndRendering = false;
        private static bool _inAllSourcesWindow = false;
        private static bool _replaying = false;
        private static bool _useTestOverride = false;
        private static int _testInfoMode = 0;
        private static bool _testAssetEditor = false;
        private static int _mainThreadId = -1;
        private static int _nearTotalThisFrame = 0;
        private static int _lodTotalThisFrame = 0;
        private static RenderManager.CameraInfo _activeCameraInfo;

        // Bounded cold-path prefab rejection cache & registration telemetry
        private static readonly TreeInfo[] _rejectedPrefabs = new TreeInfo[MaxTrackedPrefabs];
        private static int _rejectedPrefabCount = 0;
        private static int _nearEligiblePrefabCount = 0;
        private static int _lodEligiblePrefabCount = 0;
        private static int _coldLogCount = 0;
#if RENDER_DIAG
        private static bool _lodAtlasLogged = false;
#endif

        // Stats (read by diagnostics / tests)
        private static int _nearBatchesLastFrame = 0;
        private static int _lodBatchesLastFrame = 0;
        private static int _nearInstancesLastFrame = 0;
        private static int _lodInstancesLastFrame = 0;
        private static long _vanillaFallbacksLastFrame = 0;
        private static long _vanillaFallbacksCurFrame = 0;
        private static long _nearInstancesTotal = 0;
        private static long _lodInstancesTotal = 0;
        private static long _vanillaFallbacksTotal = 0;
        private static long _flushErrors = 0;

        // Per-reason fallback counters (0 hot-path alloc; sum(in-window reasons) == _vanillaFallbacksLastFrame)
        private static long _fbOutsideWindowAccum = 0;
        private static long _fbOutsideWindowFrame = 0;
        private static long _fbOutsideWindowLast = 0;
        private static long _fbNullArgCur = 0;
        private static long _fbNullArgLast = 0;
        private static long _fbCameraMismatchCur = 0;
        private static long _fbCameraMismatchLast = 0;
        private static long _fbInfoModeCur = 0;
        private static long _fbInfoModeLast = 0;
        private static long _fbPrefabRejectedCur = 0;
        private static long _fbPrefabRejectedLast = 0;
        private static long _fbLodDisabledCur = 0;
        private static long _fbLodDisabledLast = 0;
        private static long _fbNotEligibleCur = 0;
        private static long _fbNotEligibleLast = 0;
        private static long _fbCapacityCur = 0;
        private static long _fbCapacityLast = 0;
        private static long _fbExceptionCur = 0;
        private static long _fbExceptionLast = 0;
        private static long _fbFlushReplayCur = 0;
        private static long _fbFlushReplayLast = 0;
        private static int _nearStagedBeforeTreeMgrCur = 0;
        private static int _nearStagedBeforeTreeMgrLast = 0;
        private static int _nearStagedInTreeMgrCur = 0;
        private static int _nearStagedInTreeMgrLast = 0;
        private static int _lodStagedBeforeTreeMgrCur = 0;
        private static int _lodStagedBeforeTreeMgrLast = 0;
        private static int _lodStagedInTreeMgrCur = 0;
        private static int _lodStagedInTreeMgrLast = 0;

        public static bool IsPatched { get { return _isPatched; } }
        public static bool IsRuntimeEnabled { get { return _runtimeEnabled; } }
        public static bool IsAllSourcesEnabled { get { return _allSourcesEnabled; } }
        public static bool IsLodEnabled { get { return _lodEnabled; } }
        public static bool IsTripped { get { return _tripped; } }
        public static bool BundleOk { get { return _bundleOk; } }
        public static int BundleBytes { get { return _bundleBytes; } }
        public static int BundleAssetsCount { get { return _bundleAssetsCount; } }
        public static string LoadSource { get { return _loadSource; } }
        public static string LoadError { get { return _loadError; } }
        public static long FlushErrors { get { return _flushErrors; } }
        public static BackendKind ActiveBackend { get { return _backend; } }
        public static string ActiveBackendName { get { return _backend.ToString(); } }
        public static int NearCapacity { get { return MaxNearInstances; } }
        public static int LodCapacity { get { return MaxLodInstances; } }
        public static int PrefabCapacity { get { return MaxTrackedPrefabs; } }
        public static int NearBatchesLastFrame { get { return _nearBatchesLastFrame; } }
        public static int LodBatchesLastFrame { get { return _lodBatchesLastFrame; } }
        public static int NearInstancesLastFrame { get { return _nearInstancesLastFrame; } }
        public static int LodInstancesLastFrame { get { return _lodInstancesLastFrame; } }
        public static int NearStagedBeforeTreeMgrLastFrame { get { return _nearStagedBeforeTreeMgrLast; } }
        public static int NearStagedInTreeMgrLastFrame { get { return _nearStagedInTreeMgrLast; } }
        public static long CameraMismatchFallbacksLastFrame { get { return _fbCameraMismatchLast; } }
        public static long VanillaFallbacksLastFrame { get { return _vanillaFallbacksLastFrame; } }
        public static long NearInstancesTotal { get { return _nearInstancesTotal; } }
        public static long LodInstancesTotal { get { return _lodInstancesTotal; } }
        public static long VanillaFallbacksTotal { get { return _vanillaFallbacksTotal; } }

        private static void EnsureShaderIds()
        {
            if (_idsInitialized) return;
            _idInstances = Shader.PropertyToID("_CS1TreeInstances");
            _idMainTex = Shader.PropertyToID("_MainTex");
            _idXysMap = Shader.PropertyToID("_XYSMap");
            _idXycaMap = Shader.PropertyToID("_XYCAMap");
            _idHasXycaMap = Shader.PropertyToID("_HasXycaMap");
            _idShadowAMap = Shader.PropertyToID("_ShadowAMap");
            _idHasShadowAMap = Shader.PropertyToID("_HasShadowAMap");
            _idShadowMatrix = Shader.PropertyToID("_ShadowMatrix");
            _idTileRect = Shader.PropertyToID("_TileRect");
            _idCutoff = Shader.PropertyToID("_Cutoff");
            _idShininess = Shader.PropertyToID("_Shininess");
            _idColor = Shader.PropertyToID("_Color");
            _idObjectIndex = Shader.PropertyToID("_ObjectIndex");
            _idDisableRuined = Shader.PropertyToID("_DisableRuined");
            _idsInitialized = true;
        }

        public static void UpdateConfig(TurboConfig cfg)
        {
            bool enable = cfg != null && cfg.Enabled && cfg.EnableTreeInstancer &&
                _isPatched && _backend != BackendKind.None && !_tripped && !CS1TurboRuntime.SafeModeActive;
            _lodEnabled = cfg != null && cfg.EnableTreeInstancerLod;
            _allSourcesEnabled = enable && cfg != null && cfg.EnableTreeInstancerAllSources;
            if (!_allSourcesEnabled)
            {
                _inAllSourcesWindow = false;
            }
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
            if (_isPatched || harmony == null || cfg == null || !cfg.Enabled || !cfg.EnableTreeInstancer) return;

            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _tripped = false;
            _inTreeEndRendering = false;
            _inAllSourcesWindow = false;
            _replaying = false;
            _useTestOverride = false;
            _testAssetEditor = false;
            _activeCameraInfo = null;
            bool patchesInstalled = false;
            bool runOk = SafetyGuard.RunSafe("TreeInstancer.Install", delegate
            {
                EnsureShaderIds();
                if (_dmiBlock == null) _dmiBlock = new MaterialPropertyBlock();
                LoadBundleAndSelectBackend();
                if (_backend == BackendKind.None)
                {
                    SafetyGuard.Log("TreeInstancer: No supported instanced shader backend (source=" + _loadSource +
                        ", bytes=" + _bundleBytes + ", assets=" + _bundleAssetsCount +
                        ", error=" + _loadError + "); staying vanilla.");
                    return;
                }

                const BindingFlags instFlags = BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
                const BindingFlags statFlags = BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;

                MethodInfo beginRender = typeof(TreeManager).GetMethod("BeginRenderingImpl", instFlags, null,
                    new Type[] { typeof(RenderManager.CameraInfo) }, null);
                if (beginRender == null || beginRender.ReturnType != typeof(void))
                    throw new MissingMethodException("TreeManager", "BeginRenderingImpl");

                MethodInfo endRender = typeof(TreeManager).GetMethod("EndRenderingImpl", instFlags, null,
                    new Type[] { typeof(RenderManager.CameraInfo) }, null);
                if (endRender == null || endRender.ReturnType != typeof(void))
                    throw new MissingMethodException("TreeManager", "EndRenderingImpl");

                MethodInfo renderInst = typeof(TreeInstance).GetMethod("RenderInstance", statFlags, null,
                    new Type[]
                    {
                        typeof(RenderManager.CameraInfo),
                        typeof(TreeInfo),
                        typeof(Vector3),
                        typeof(float),
                        typeof(float),
                        typeof(Vector4),
                        typeof(bool)
                    }, null);
                if (renderInst == null || renderInst.ReturnType != typeof(void))
                    throw new MissingMethodException("TreeInstance", "RenderInstance(7-arg)");

                HarmonyMethod beginPost = new HarmonyMethod(typeof(TreeInstancer).GetMethod("BeginRenderingPostfix", BindingFlags.Static | BindingFlags.Public));
                beginPost.priority = Priority.Last;
                harmony.Patch(beginRender, null, beginPost, null, null);

                HarmonyMethod endPre = new HarmonyMethod(typeof(TreeInstancer).GetMethod("EndRenderingPrefix", BindingFlags.Static | BindingFlags.Public));
                endPre.priority = Priority.First;
                HarmonyMethod endFin = new HarmonyMethod(typeof(TreeInstancer).GetMethod("EndRenderingFinalizer", BindingFlags.Static | BindingFlags.Public));
                endFin.priority = Priority.Last;
                harmony.Patch(endRender, endPre, null, null, endFin);

                HarmonyMethod instPre = new HarmonyMethod(typeof(TreeInstancer).GetMethod("RenderInstancePrefix", BindingFlags.Static | BindingFlags.Public));
                instPre.priority = Priority.Low;
                harmony.Patch(renderInst, instPre, null, null, null);

                patchesInstalled = true;
                SafetyGuard.Log("TreeInstancer installed (backend=" + _backend + ", lod=" + cfg.EnableTreeInstancerLod +
                    ", allSources=" + cfg.EnableTreeInstancerAllSources +
                    ", indirect=" + (_shaderNearIndirect != null && _shaderNearIndirect.isSupported) +
                    ", dmi=" + (_shaderNearDmi != null && _shaderNearDmi.isSupported) +
                    ", lodIndirect=" + (_shaderLodIndirect != null && _shaderLodIndirect.isSupported) + ").");
            });

            // Only mark patched when Harmony patches actually installed AND a backend is active.
            _isPatched = runOk && patchesInstalled && _backend != BackendKind.None;
            if (_isPatched) UpdateConfig(cfg);
            else _runtimeEnabled = false;
        }

        internal static void ResetPatchState()
        {
            _isPatched = false;
            _runtimeEnabled = false;
            _allSourcesEnabled = false;
            _tripped = false;
            _inTreeEndRendering = false;
            _inAllSourcesWindow = false;
            _replaying = false;
            _useTestOverride = false;
            _testAssetEditor = false;
            _activeCameraInfo = null;
            ReleaseAllBuffers();
            _shaderNearIndirect = null;
            _shaderNearDmi = null;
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
                    Assembly asm = typeof(TreeInstancer).Assembly;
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
                        // Unity 5.6 LoadAsset<Shader>("Name") looks up asset paths, NOT shader declaration names.
                        Shader[] allShaders = bundle.LoadAllAssets<Shader>();
                        _shaderNearIndirect = FindShader(allShaders, assetNames, bundle, ShaderNameNearIndirect, AssetPathNearIndirect);
                        _shaderNearDmi = FindShader(allShaders, assetNames, bundle, ShaderNameNearDmi, AssetPathNearDmi);
                        _shaderLodIndirect = FindShader(allShaders, assetNames, bundle, ShaderNameLodIndirect, AssetPathLodIndirect);
                        _bundleOk = (_shaderNearIndirect != null || _shaderNearDmi != null);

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
                        SafetyGuard.Log("TreeInstancer bundle loaded: source=" + _loadSource + ", bytes=" + _bundleBytes +
                            ", assets=" + _bundleAssetsCount + " [" + assetList + "], shaders=[" + foundShaders + "]");
                        if (!_bundleOk)
                            _loadError = "No matching shaders found in bundle (assets=" + _bundleAssetsCount + ")";
                    }
                }
                catch (Exception ex)
                {
                    _loadError = ex.GetType().Name + ": " + ex.Message;
                    SafetyGuard.LogError("TreeInstancer.LoadBundle", ex);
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
            try { _isLinearColorSpace = (QualitySettings.activeColorSpace == ColorSpace.Linear); } catch { _isLinearColorSpace = true; }

            if (!_bundleOk || !suppInst)
            {
                _backend = BackendKind.None;
                if (_loadError.Length == 0 && !suppInst)
                    _loadError = "SystemInfo.supportsInstancing == false";
            }
            else if (suppComp && sl >= 45 && _shaderNearIndirect != null && _shaderNearIndirect.isSupported)
            {
                _backend = BackendKind.Indirect;
            }
            else if (_shaderNearDmi != null && _shaderNearDmi.isSupported)
            {
                _backend = BackendKind.DrawMeshInstanced;
            }
            else
            {
                _backend = BackendKind.None;
                if (_loadError.Length == 0)
                    _loadError = "Shaders loaded but unsupported on GPU/API";
            }

            SafetyGuard.Log("TreeInstancer backend selection: backend=" + _backend +
                ", bundleOk=" + _bundleOk +
                ", supportsInstancing=" + suppInst +
                ", supportsComputeShaders=" + suppComp +
                ", shaderLevel=" + sl +
                ", nearIndirect=" + (_shaderNearIndirect != null ? _shaderNearIndirect.isSupported.ToString() : "null") +
                ", nearDmi=" + (_shaderNearDmi != null ? _shaderNearDmi.isSupported.ToString() : "null") +
                ", lodIndirect=" + (_shaderLodIndirect != null ? _shaderLodIndirect.isSupported.ToString() : "null") +
                (_loadError.Length > 0 ? (", error=" + _loadError) : ""));
        }

        // =====================================================================
        // Proven DX11 Safe Teardown (idempotent; docs/STEP22_TREE_SHADERS_REPORT.md)
        // 1. Detach active RT  2. Unbind _CS1TreeInstances & destroy cloned mats
        // 3. GL.Flush()  4. Release ComputeBuffers  5. Null prefab/mesh refs
        // =====================================================================
        public static void ReleaseAllBuffers()
        {
            _inTreeEndRendering = false;
            _inAllSourcesWindow = false;
            _replaying = false;
            _activeCameraInfo = null;
            bool hadGpu = (_retiredCount > 0);
            for (int i = 0; i < MaxTrackedPrefabs; i++)
            {
                if (_prefabs[i].HasGpuResources || _prefabs[i].NearMat != null || _prefabs[i].LodMat != null ||
                    _prefabs[i].NearBuffer != null || _prefabs[i].LodBuffer != null)
                {
                    hadGpu = true;
                    break;
                }
            }

            if (hadGpu)
            {
                ReleaseGpuResources();
            }

            Array.Clear(_prefabs, 0, MaxTrackedPrefabs);
            _prefabCount = 0;
            Array.Clear(_retiredBuffers, 0, MaxRetiredBuffers);
            Array.Clear(_retiredFrames, 0, MaxRetiredBuffers);
            _retiredCount = 0;
            Array.Clear(_rejectedPrefabs, 0, MaxTrackedPrefabs);
            _rejectedPrefabCount = 0;
            _nearEligiblePrefabCount = 0;
            _lodEligiblePrefabCount = 0;
            _coldLogCount = 0;
#if RENDER_DIAG
            _lodAtlasLogged = false;
#endif
            _nearTotalThisFrame = 0;
            _lodTotalThisFrame = 0;
            _nearBatchesLastFrame = 0;
            _lodBatchesLastFrame = 0;
            _nearInstancesLastFrame = 0;
            _lodInstancesLastFrame = 0;
            _vanillaFallbacksCurFrame = 0;
            _vanillaFallbacksLastFrame = 0;
            _fbOutsideWindowAccum = 0;
            _fbOutsideWindowFrame = 0;
            _fbOutsideWindowLast = 0;
            _fbNullArgCur = 0;
            _fbNullArgLast = 0;
            _fbCameraMismatchCur = 0;
            _fbCameraMismatchLast = 0;
            _fbInfoModeCur = 0;
            _fbInfoModeLast = 0;
            _fbPrefabRejectedCur = 0;
            _fbPrefabRejectedLast = 0;
            _fbLodDisabledCur = 0;
            _fbLodDisabledLast = 0;
            _fbNotEligibleCur = 0;
            _fbNotEligibleLast = 0;
            _fbCapacityCur = 0;
            _fbCapacityLast = 0;
            _fbExceptionCur = 0;
            _fbExceptionLast = 0;
            _fbFlushReplayCur = 0;
            _fbFlushReplayLast = 0;
            _nearStagedBeforeTreeMgrCur = 0;
            _nearStagedBeforeTreeMgrLast = 0;
            _nearStagedInTreeMgrCur = 0;
            _nearStagedInTreeMgrLast = 0;
            _lodStagedBeforeTreeMgrCur = 0;
            _lodStagedBeforeTreeMgrLast = 0;
            _lodStagedInTreeMgrCur = 0;
            _lodStagedInTreeMgrLast = 0;
        }

        // Kept non-inlined so offline CLR4 unit tests with hadGpu==false never JIT Unity ECalls.
        [MethodImpl(MethodImplOptions.NoInlining)]
        private static void ReleaseGpuResources()
        {
            try { RenderTexture.active = null; } catch { }

            for (int i = 0; i < MaxTrackedPrefabs; i++)
            {
                Material nm = _prefabs[i].NearMat;
                if (nm != null)
                {
                    try { nm.SetBuffer(_idInstances, (ComputeBuffer)null); } catch { }
                    try { UnityEngine.Object.Destroy(nm); } catch { }
                    _prefabs[i].NearMat = null;
                }
                Material lm = _prefabs[i].LodMat;
                if (lm != null)
                {
                    try { lm.SetBuffer(_idInstances, (ComputeBuffer)null); } catch { }
                    try { UnityEngine.Object.Destroy(lm); } catch { }
                    _prefabs[i].LodMat = null;
                }
            }

            try { GL.Flush(); } catch { }

            for (int i = 0; i < MaxTrackedPrefabs; i++)
            {
                ReleaseBufferSafe(ref _prefabs[i].NearBuffer);
                ReleaseBufferSafe(ref _prefabs[i].NearArgsBuffer);
                ReleaseBufferSafe(ref _prefabs[i].LodBuffer);
                ReleaseBufferSafe(ref _prefabs[i].LodArgsBuffer);
            }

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
            _nearTotalThisFrame = 0;
            _lodTotalThisFrame = 0;
            _vanillaFallbacksCurFrame = 0;
            _fbOutsideWindowFrame = _fbOutsideWindowAccum;
            _fbOutsideWindowAccum = 0;
            _fbNullArgCur = 0;
            _fbCameraMismatchCur = 0;
            _fbInfoModeCur = 0;
            _fbPrefabRejectedCur = 0;
            _fbLodDisabledCur = 0;
            _fbNotEligibleCur = 0;
            _fbCapacityCur = 0;
            _fbExceptionCur = 0;
            _fbFlushReplayCur = 0;
            _nearStagedBeforeTreeMgrCur = 0;
            _nearStagedInTreeMgrCur = 0;
            _lodStagedBeforeTreeMgrCur = 0;
            _lodStagedInTreeMgrCur = 0;
            int cnt = _prefabCount;
            for (int i = 0; i < cnt; i++)
            {
                _prefabs[i].NearCount = 0;
                _prefabs[i].LodCount = 0;
                _prefabs[i].NearMinX = 1e6f;
                _prefabs[i].NearMinY = 1e6f;
                _prefabs[i].NearMinZ = 1e6f;
                _prefabs[i].NearMaxX = -1e6f;
                _prefabs[i].NearMaxY = -1e6f;
                _prefabs[i].NearMaxZ = -1e6f;
                _prefabs[i].LodMinX = 1e6f;
                _prefabs[i].LodMinY = 1e6f;
                _prefabs[i].LodMinZ = 1e6f;
                _prefabs[i].LodMaxX = -1e6f;
                _prefabs[i].LodMaxY = -1e6f;
                _prefabs[i].LodMaxZ = -1e6f;
            }
        }

        // Postfix so TreeManager.BeginRenderingImpl (including m_renderCamera.Render()/OnPostRender())
        // has already finished before opening the widened all-sources capture window.
        public static void BeginRenderingPostfix(RenderManager.CameraInfo __0)
        {
            if (!_runtimeEnabled || !_allSourcesEnabled || _tripped || __0 == null) return;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId) return;
            if (IsAssetEditorActive()) return;

            BeginFrameStaging(__0);
            _inAllSourcesWindow = true;
            _inTreeEndRendering = false;
        }

        public static void EndRenderingPrefix(RenderManager.CameraInfo __0)
        {
            if (!_runtimeEnabled || _tripped) return;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId) return;

            _inTreeEndRendering = true;
            if (_allSourcesEnabled && _inAllSourcesWindow && ReferenceEquals(__0, _activeCameraInfo))
            {
                // Preserve BuildingAI & NetLane trees already staged inside BeginRendering -> EndRendering.
                return;
            }
            BeginFrameStaging(__0);
            _inAllSourcesWindow = false;
        }

        // Void Harmony finalizer preserves any exception thrown by EndRenderingImpl untouched.
        public static void EndRenderingFinalizer()
        {
            if (!_inTreeEndRendering && !_inAllSourcesWindow) return;
            _inTreeEndRendering = false;
            _inAllSourcesWindow = false;
            RenderManager.CameraInfo cam = _activeCameraInfo;
            _activeCameraInfo = null;
            if (!_runtimeEnabled || _tripped) return;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId) return;

            int nearBatches = 0;
            int lodBatches = 0;
            int nearInsts = 0;
            int lodInsts = 0;

            try
            {
                // Flush Near first, then LOD independently.
                FlushNear(ref nearBatches, ref nearInsts);
                if (_lodEnabled && _backend == BackendKind.Indirect)
                {
                    FlushLod(ref lodBatches, ref lodInsts);
                }
            }
            catch (Exception ex)
            {
                _flushErrors++;
                ReplayUnflushedToVanilla(cam);
                RecordFlushError(ex);
            }

            if (TreeManager.exists && (nearBatches > 0 || lodBatches > 0))
            {
                if (nearBatches > 0)
                {
                    TreeManager.instance.m_drawCallData.m_defaultCalls += nearBatches;
                    if (nearInsts > nearBatches)
                        TreeManager.instance.m_drawCallData.m_batchedCalls += (nearInsts - nearBatches);
                }
                if (lodBatches > 0)
                {
                    TreeManager.instance.m_drawCallData.m_lodCalls += lodBatches;
                    if (lodInsts > lodBatches)
                        TreeManager.instance.m_drawCallData.m_batchedCalls += (lodInsts - lodBatches);
                }
            }

            if (_retiredCount > 0)
            {
                DrainRetiredBuffers();
            }

            _nearBatchesLastFrame = nearBatches;
            _lodBatchesLastFrame = lodBatches;
            _nearInstancesLastFrame = nearInsts;
            _lodInstancesLastFrame = lodInsts;
            _vanillaFallbacksLastFrame = _vanillaFallbacksCurFrame;
            _fbOutsideWindowLast = _fbOutsideWindowFrame;
            _fbNullArgLast = _fbNullArgCur;
            _fbCameraMismatchLast = _fbCameraMismatchCur;
            _fbInfoModeLast = _fbInfoModeCur;
            _fbPrefabRejectedLast = _fbPrefabRejectedCur;
            _fbLodDisabledLast = _fbLodDisabledCur;
            _fbNotEligibleLast = _fbNotEligibleCur;
            _fbCapacityLast = _fbCapacityCur;
            _fbExceptionLast = _fbExceptionCur;
            _fbFlushReplayLast = _fbFlushReplayCur;
            _nearStagedBeforeTreeMgrLast = _nearStagedBeforeTreeMgrCur;
            _nearStagedInTreeMgrLast = _nearStagedInTreeMgrCur;
            _lodStagedBeforeTreeMgrLast = _lodStagedBeforeTreeMgrCur;
            _lodStagedInTreeMgrLast = _lodStagedInTreeMgrCur;
            _nearInstancesTotal += nearInsts;
            _lodInstancesTotal += lodInsts;
            _vanillaFallbacksTotal += _vanillaFallbacksCurFrame;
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
                    TreeInfo info = _prefabs[i].Info;
                    if (info == null || _prefabs[i].TestOnly)
                    {
                        _prefabs[i].NearCount = 0;
                        _prefabs[i].LodCount = 0;
                        continue;
                    }
                    int nc = _prefabs[i].NearCount;
                    TreeInstanceData[] ns = _prefabs[i].NearStaging;
                    float[] nb = _prefabs[i].NearRawBrightness;
                    if (nc > 0 && ns != null && nb != null)
                    {
                        for (int k = 0; k < nc; k++)
                        {
                            Vector3 pos;
                            pos.x = ns[k].PosScale.x;
                            pos.y = ns[k].PosScale.y;
                            pos.z = ns[k].PosScale.z;
                            Vector4 objIdx;
                            objIdx.x = ns[k].IndexRuined.x;
                            objIdx.y = ns[k].IndexRuined.y;
                            objIdx.z = ns[k].IndexRuined.z;
                            objIdx.w = 0f;
                            try
                            {
                                TreeInstance.RenderInstance(cam, info, pos, ns[k].PosScale.w, nb[k], objIdx, ns[k].IndexRuined.w > 0.5f);
                            }
                            catch { }
                            _vanillaFallbacksCurFrame++;
                            _fbFlushReplayCur++;
                        }
                    }
                    _prefabs[i].NearCount = 0;

                    int lc = _prefabs[i].LodCount;
                    TreeInstanceData[] ls = _prefabs[i].LodStaging;
                    float[] lb = _prefabs[i].LodRawBrightness;
                    float offY = _prefabs[i].LodCenterOffsetY;
                    if (lc > 0 && ls != null && lb != null)
                    {
                        for (int k = 0; k < lc; k++)
                        {
                            float s = ls[k].PosScale.w;
                            Vector3 pos;
                            pos.x = ls[k].PosScale.x;
                            pos.y = ls[k].PosScale.y - offY * (s - 1f);
                            pos.z = ls[k].PosScale.z;
                            Vector4 objIdx;
                            objIdx.x = ls[k].IndexRuined.x;
                            objIdx.y = ls[k].IndexRuined.y;
                            objIdx.z = ls[k].IndexRuined.z;
                            objIdx.w = 0f;
                            try
                            {
                                TreeInstance.RenderInstance(cam, info, pos, s, lb[k], objIdx, ls[k].IndexRuined.w > 0.5f);
                            }
                            catch { }
                            _vanillaFallbacksCurFrame++;
                            _fbFlushReplayCur++;
                        }
                    }
                    _prefabs[i].LodCount = 0;
                }
            }
            finally
            {
                _replaying = false;
            }
        }

        public static bool RenderInstancePrefix(
            RenderManager.CameraInfo cameraInfo,
            TreeInfo info,
            Vector3 position,
            float scale,
            float brightness,
            Vector4 objectIndex,
            bool disableRuined)
        {
            if (_replaying || !_runtimeEnabled || _tripped || _backend == BackendKind.None)
                return true;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId)
                return true;
            if (!_inTreeEndRendering && !(_allSourcesEnabled && _inAllSourcesWindow))
            {
                _fbOutsideWindowAccum++;
                return true;
            }
            if (cameraInfo == null || info == null)
            {
                _vanillaFallbacksCurFrame++;
                _fbNullArgCur++;
                return true;
            }
            if (!ReferenceEquals(cameraInfo, _activeCameraInfo))
            {
                _vanillaFallbacksCurFrame++;
                _fbCameraMismatchCur++;
                return true;
            }
            if (!info.m_prefabInitialized)
                return true;

            try
            {
                if (!IsInfoModeNone())
                {
                    _vanillaFallbacksCurFrame++;
                    _fbInfoModeCur++;
                    return true;
                }

                int slotIdx = FindOrRegisterPrefab(info);
                if (slotIdx < 0)
                {
                    _vanillaFallbacksCurFrame++;
                    _fbPrefabRejectedCur++;
                    return true;
                }

                bool isNear = !_prefabs[slotIdx].HasLodMesh || cameraInfo.CheckRenderDistance(position, info.m_lodRenderDistance);
                if (!isNear && (!_lodEnabled || _backend != BackendKind.Indirect))
                {
                    _vanillaFallbacksCurFrame++;
                    _fbLodDisabledCur++;
                    return true;
                }
                float wind = 0f;
                if (WeatherManager.exists)
                    wind = WeatherManager.instance.GetWindSpeed(position);

                if (TryStageInstance(slotIdx, !isNear, position, scale, brightness, objectIndex, disableRuined, wind))
                {
                    if (isNear)
                    {
                        if (_inTreeEndRendering) _nearStagedInTreeMgrCur++;
                        else _nearStagedBeforeTreeMgrCur++;
                    }
                    else
                    {
                        if (_inTreeEndRendering) _lodStagedInTreeMgrCur++;
                        else _lodStagedBeforeTreeMgrCur++;
                    }
                    return false; // Suppress vanilla draw ONLY after staging succeeded.
                }

                _vanillaFallbacksCurFrame++;
                return true;
            }
            catch (Exception ex)
            {
                RecordHotError(ex);
                _vanillaFallbacksCurFrame++;
                _fbExceptionCur++;
                return true;
            }
        }

        internal static float GammaToLinear(float c)
        {
            if (c <= 0f) return 0f;
            return c * (c * (c * 0.305306011f + 0.682171111f) + 0.012522878f);
        }

        private static bool IsInfoModeNone()
        {
            if (_useTestOverride) return _testInfoMode == 0;
            return !InfoManager.exists || InfoManager.instance.CurrentMode == InfoManager.InfoMode.None;
        }

        private static bool IsAssetEditorActive()
        {
            if (_useTestOverride) return _testAssetEditor;
            return ToolManager.exists &&
                ToolManager.instance.m_properties != null &&
                (ToolManager.instance.m_properties.m_mode & ItemClass.Availability.AssetEditor) != 0;
        }

        private static bool TryStageInstance(
            int slotIdx,
            bool isLod,
            Vector3 position,
            float scale,
            float brightness,
            Vector4 objectIndex,
            bool disableRuined,
            float wind)
        {
            if ((uint)slotIdx >= (uint)_prefabCount)
            {
                _fbPrefabRejectedCur++;
                return false;
            }

            if (!isLod)
            {
                if (!_prefabs[slotIdx].NearEligible)
                {
                    _fbNotEligibleCur++;
                    return false;
                }
                int c = _prefabs[slotIdx].NearCount;
                if (c >= _prefabs[slotIdx].NearCapacity)
                {
                    if (_prefabs[slotIdx].TestOnly || _prefabs[slotIdx].NearCapacity >= MaxNearPerPrefab ||
                        _nearTotalThisFrame >= MaxNearInstances || !TryGrowNearCold(slotIdx))
                    {
                        _fbCapacityCur++;
                        return false;
                    }
                }
                else if (_nearTotalThisFrame >= MaxNearInstances)
                {
                    _fbCapacityCur++;
                    return false;
                }
                TreeInstanceData[] arr = _prefabs[slotIdx].NearStaging;
                if (arr == null)
                {
                    _fbCapacityCur++;
                    return false;
                }

                arr[c].PosScale.x = position.x;
                arr[c].PosScale.y = position.y;
                arr[c].PosScale.z = position.z;
                arr[c].PosScale.w = scale;
                Color dc = _prefabs[slotIdx].DefaultColor;
                if (_isLinearColorSpace)
                {
                    arr[c].ColorWind.x = GammaToLinear(dc.r * brightness);
                    arr[c].ColorWind.y = GammaToLinear(dc.g * brightness);
                    arr[c].ColorWind.z = GammaToLinear(dc.b * brightness);
                }
                else
                {
                    arr[c].ColorWind.x = dc.r * brightness;
                    arr[c].ColorWind.y = dc.g * brightness;
                    arr[c].ColorWind.z = dc.b * brightness;
                }
                arr[c].ColorWind.w = wind;
                arr[c].IndexRuined.x = objectIndex.x;
                arr[c].IndexRuined.y = objectIndex.y;
                arr[c].IndexRuined.z = objectIndex.z;
                arr[c].IndexRuined.w = disableRuined ? 1f : 0f;
                if (_prefabs[slotIdx].NearRawBrightness != null)
                    _prefabs[slotIdx].NearRawBrightness[c] = brightness;

                _prefabs[slotIdx].NearCount = c + 1;
                if (position.x < _prefabs[slotIdx].NearMinX) _prefabs[slotIdx].NearMinX = position.x;
                if (position.y < _prefabs[slotIdx].NearMinY) _prefabs[slotIdx].NearMinY = position.y;
                if (position.z < _prefabs[slotIdx].NearMinZ) _prefabs[slotIdx].NearMinZ = position.z;
                if (position.x > _prefabs[slotIdx].NearMaxX) _prefabs[slotIdx].NearMaxX = position.x;
                if (position.y > _prefabs[slotIdx].NearMaxY) _prefabs[slotIdx].NearMaxY = position.y;
                if (position.z > _prefabs[slotIdx].NearMaxZ) _prefabs[slotIdx].NearMaxZ = position.z;
                _nearTotalThisFrame++;
                return true;
            }
            else
            {
                if (!_lodEnabled || _backend != BackendKind.Indirect)
                {
                    _fbLodDisabledCur++;
                    return false;
                }
                if (!_prefabs[slotIdx].LodEligible)
                {
                    _fbNotEligibleCur++;
                    return false;
                }
                int c = _prefabs[slotIdx].LodCount;
                if (c >= _prefabs[slotIdx].LodCapacity)
                {
                    if (_prefabs[slotIdx].TestOnly || _prefabs[slotIdx].LodCapacity >= MaxLodPerPrefab ||
                        _lodTotalThisFrame >= MaxLodInstances || !TryGrowLodCold(slotIdx))
                    {
                        _fbCapacityCur++;
                        return false;
                    }
                }
                else if (_lodTotalThisFrame >= MaxLodInstances)
                {
                    _fbCapacityCur++;
                    return false;
                }
                TreeInstanceData[] arr = _prefabs[slotIdx].LodStaging;
                if (arr == null)
                {
                    _fbCapacityCur++;
                    return false;
                }

                float y = position.y + _prefabs[slotIdx].LodCenterOffsetY * (scale - 1f);
                arr[c].PosScale.x = position.x;
                arr[c].PosScale.y = y;
                arr[c].PosScale.z = position.z;
                arr[c].PosScale.w = scale;
                // Match vanilla LOD: (m_defaultColor * brightness).linear without struct newobj or Unity ECall.
                Color dc = _prefabs[slotIdx].DefaultColor;
                arr[c].ColorWind.x = GammaToLinear(dc.r * brightness);
                arr[c].ColorWind.y = GammaToLinear(dc.g * brightness);
                arr[c].ColorWind.z = GammaToLinear(dc.b * brightness);
                arr[c].ColorWind.w = wind;
                arr[c].IndexRuined.x = objectIndex.x;
                arr[c].IndexRuined.y = objectIndex.y;
                arr[c].IndexRuined.z = objectIndex.z;
                arr[c].IndexRuined.w = disableRuined ? 1f : 0f;
                if (_prefabs[slotIdx].LodRawBrightness != null)
                    _prefabs[slotIdx].LodRawBrightness[c] = brightness;

                _prefabs[slotIdx].LodCount = c + 1;
                if (position.x < _prefabs[slotIdx].LodMinX) _prefabs[slotIdx].LodMinX = position.x;
                if (y < _prefabs[slotIdx].LodMinY) _prefabs[slotIdx].LodMinY = y;
                if (position.z < _prefabs[slotIdx].LodMinZ) _prefabs[slotIdx].LodMinZ = position.z;
                if (position.x > _prefabs[slotIdx].LodMaxX) _prefabs[slotIdx].LodMaxX = position.x;
                if (y > _prefabs[slotIdx].LodMaxY) _prefabs[slotIdx].LodMaxY = y;
                if (position.z > _prefabs[slotIdx].LodMaxZ) _prefabs[slotIdx].LodMaxZ = position.z;
                _lodTotalThisFrame++;
                return true;
            }
        }

        private static void FlushNear(ref int batches, ref int insts)
        {
            int cnt = _prefabCount;
            if (_backend == BackendKind.Indirect)
            {
                for (int i = 0; i < cnt; i++)
                {
                    int n = _prefabs[i].NearCount;
                    if (n <= 0 || _prefabs[i].TestOnly) continue;
                    ComputeBuffer buf = _prefabs[i].NearBuffer;
                    ComputeBuffer argsBuf = _prefabs[i].NearArgsBuffer;
                    Material mat = _prefabs[i].NearMat;
                    Mesh mesh = _prefabs[i].NearMesh;
                    if (buf == null || argsBuf == null || mat == null || mesh == null) continue;

                    buf.SetData(_prefabs[i].NearStaging);
                    _prefabs[i].NearArgs[1] = (uint)n;
                    argsBuf.SetData(_prefabs[i].NearArgs);
                    mat.SetBuffer(_idInstances, buf);
                    Vector3 bMin;
                    bMin.x = _prefabs[i].NearMinX - 50f;
                    bMin.y = _prefabs[i].NearMinY - 50f;
                    bMin.z = _prefabs[i].NearMinZ - 50f;
                    Vector3 bMax;
                    bMax.x = _prefabs[i].NearMaxX + 50f;
                    bMax.y = _prefabs[i].NearMaxY + 50f;
                    bMax.z = _prefabs[i].NearMaxZ + 50f;
                    if (bMax.x < bMin.x || bMax.y < bMin.y || bMax.z < bMin.z)
                    {
                        bMin.x = -10000f; bMin.y = -2000f; bMin.z = -10000f;
                        bMax.x = 10000f; bMax.y = 2000f; bMax.z = 10000f;
                    }
                    _prefabs[i].NearBounds.SetMinMax(bMin, bMax);
                    Graphics.DrawMeshInstancedIndirect(mesh, 0, mat, _prefabs[i].NearBounds, argsBuf, 0, null,
                        UnityEngine.Rendering.ShadowCastingMode.On, true, _prefabs[i].NearLayer);
                    batches++;
                    insts += n;
                    _prefabs[i].NearCount = 0;
                }
            }
            else if (_backend == BackendKind.DrawMeshInstanced)
            {
                for (int i = 0; i < cnt; i++)
                {
                    int n = _prefabs[i].NearCount;
                    if (n <= 0 || _prefabs[i].TestOnly) continue;
                    Material mat = _prefabs[i].NearMat;
                    Mesh mesh = _prefabs[i].NearMesh;
                    TreeInstanceData[] staging = _prefabs[i].NearStaging;
                    if (mat == null || mesh == null || staging == null) continue;

                    int offset = 0;
                    while (offset < n)
                    {
                        int chunk = n - offset;
                        if (chunk > MaxDmiBatch) chunk = MaxDmiBatch;
                        for (int k = 0; k < chunk; k++)
                        {
                            TreeInstanceData d = staging[offset + k];
                            float s = d.PosScale.w;
                            _dmiMatrices[k].m00 = s; _dmiMatrices[k].m01 = 0f; _dmiMatrices[k].m02 = 0f; _dmiMatrices[k].m03 = d.PosScale.x;
                            _dmiMatrices[k].m10 = 0f; _dmiMatrices[k].m11 = s; _dmiMatrices[k].m12 = 0f; _dmiMatrices[k].m13 = d.PosScale.y;
                            _dmiMatrices[k].m20 = 0f; _dmiMatrices[k].m21 = 0f; _dmiMatrices[k].m22 = s; _dmiMatrices[k].m23 = d.PosScale.z;
                            _dmiMatrices[k].m30 = 0f; _dmiMatrices[k].m31 = 0f; _dmiMatrices[k].m32 = 0f; _dmiMatrices[k].m33 = 1f;
                            _dmiColors[k] = d.ColorWind;
                            _dmiObjIdx[k].x = d.IndexRuined.x;
                            _dmiObjIdx[k].y = d.IndexRuined.y;
                            _dmiObjIdx[k].z = d.IndexRuined.z;
                            _dmiObjIdx[k].w = 0f;
                            _dmiDisableRuined[k] = d.IndexRuined.w;
                        }
                        _dmiBlock.Clear();
                        _dmiBlock.SetVectorArray(_idColor, _dmiColors);
                        _dmiBlock.SetVectorArray(_idObjectIndex, _dmiObjIdx);
                        _dmiBlock.SetFloatArray(_idDisableRuined, _dmiDisableRuined);
                        Graphics.DrawMeshInstanced(mesh, 0, mat, _dmiMatrices, chunk, _dmiBlock,
                            UnityEngine.Rendering.ShadowCastingMode.On, true, _prefabs[i].NearLayer);
                        batches++;
                        insts += chunk;
                        offset += chunk;
                    }
                    _prefabs[i].NearCount = 0;
                }
            }
        }

        private static void FlushLod(ref int batches, ref int insts)
        {
            int cnt = _prefabCount;
            for (int i = 0; i < cnt; i++)
            {
                int n = _prefabs[i].LodCount;
                if (n <= 0 || _prefabs[i].TestOnly) continue;
                ComputeBuffer buf = _prefabs[i].LodBuffer;
                ComputeBuffer argsBuf = _prefabs[i].LodArgsBuffer;
                Material mat = _prefabs[i].LodMat;
                Mesh mesh = _prefabs[i].LodMesh;
                TreeInfo info = _prefabs[i].Info;
                if (buf == null || argsBuf == null || mat == null || mesh == null || info == null) continue;

                SyncLodMaterialProperties(mat, info.m_lodMaterial);
                buf.SetData(_prefabs[i].LodStaging);
                _prefabs[i].LodArgs[1] = (uint)n;
                argsBuf.SetData(_prefabs[i].LodArgs);
                mat.SetBuffer(_idInstances, buf);
                Vector3 bMin;
                bMin.x = _prefabs[i].LodMinX - 100f;
                bMin.y = _prefabs[i].LodMinY - 100f;
                bMin.z = _prefabs[i].LodMinZ - 100f;
                Vector3 bMax;
                bMax.x = _prefabs[i].LodMaxX + 100f;
                bMax.y = _prefabs[i].LodMaxY + 100f;
                bMax.z = _prefabs[i].LodMaxZ + 100f;
                if (bMax.x < bMin.x || bMax.y < bMin.y || bMax.z < bMin.z)
                {
                    bMin.x = -10000f; bMin.y = -2000f; bMin.z = -10000f;
                    bMax.x = 10000f; bMax.y = 2000f; bMax.z = 10000f;
                }
                _prefabs[i].LodBounds.SetMinMax(bMin, bMax);
                Graphics.DrawMeshInstancedIndirect(mesh, 0, mat, _prefabs[i].LodBounds, argsBuf, 0, null,
                    UnityEngine.Rendering.ShadowCastingMode.On, true, _prefabs[i].LodLayer);
                batches++;
                insts += n;
                _prefabs[i].LodCount = 0;
            }
        }

        private static void SyncLodMaterialProperties(Material dst, Material src)
        {
            Texture mainTex = (src != null && src.HasProperty(_idMainTex)) ? src.GetTexture(_idMainTex) : null;
            Texture xyca = (src != null && src.HasProperty(_idXycaMap)) ? src.GetTexture(_idXycaMap) : null;
            Texture shMap = (src != null && src.HasProperty(_idShadowAMap)) ? src.GetTexture(_idShadowAMap) : null;
            if (TreeManager.exists)
            {
                if (mainTex == null) mainTex = TreeManager.instance.m_renderDiffuseTexture;
                if (xyca == null) xyca = TreeManager.instance.m_renderXycaTexture;
                if (shMap == null) shMap = TreeManager.instance.m_renderShadowTexture;
            }
            if (mainTex != null) dst.SetTexture(_idMainTex, mainTex);
            if (xyca != null)
            {
                dst.SetTexture(_idXycaMap, xyca);
                dst.SetFloat(_idHasXycaMap, 1f);
            }
            else
            {
                dst.SetFloat(_idHasXycaMap, 0f);
            }
            if (shMap != null)
            {
                dst.SetTexture(_idShadowAMap, shMap);
                dst.SetFloat(_idHasShadowAMap, 1f);
            }
            else
            {
                dst.SetFloat(_idHasShadowAMap, 0f);
            }
        }

        private static bool TryGrowNearCold(int slotIdx)
        {
            int oldCap = _prefabs[slotIdx].NearCapacity;
            if (oldCap >= MaxNearPerPrefab) return false;
            int newCap = oldCap * 2;
            if (newCap < InitialNearPerPrefab) newCap = InitialNearPerPrefab;
            if (newCap > MaxNearPerPrefab) newCap = MaxNearPerPrefab;
            int n = _prefabs[slotIdx].NearCount;
            TreeInstanceData[] newStaging = new TreeInstanceData[newCap];
            float[] newBright = new float[newCap];
            if (_prefabs[slotIdx].NearStaging != null && n > 0)
                Array.Copy(_prefabs[slotIdx].NearStaging, newStaging, n);
            if (_prefabs[slotIdx].NearRawBrightness != null && n > 0)
                Array.Copy(_prefabs[slotIdx].NearRawBrightness, newBright, n);
            _prefabs[slotIdx].NearStaging = newStaging;
            _prefabs[slotIdx].NearRawBrightness = newBright;
            if (_backend == BackendKind.Indirect)
            {
                ComputeBuffer oldBuf = _prefabs[slotIdx].NearBuffer;
                ComputeBuffer newBuf = new ComputeBuffer(newCap, InstanceDataStride);
                _prefabs[slotIdx].NearBuffer = newBuf;
                if (_prefabs[slotIdx].NearMat != null)
                    _prefabs[slotIdx].NearMat.SetBuffer(_idInstances, newBuf);
                RetireBufferCold(oldBuf);
            }
            _prefabs[slotIdx].NearCapacity = newCap;
            return true;
        }

        private static bool TryGrowLodCold(int slotIdx)
        {
            int oldCap = _prefabs[slotIdx].LodCapacity;
            if (oldCap >= MaxLodPerPrefab) return false;
            int newCap = oldCap * 2;
            if (newCap < InitialLodPerPrefab) newCap = InitialLodPerPrefab;
            if (newCap > MaxLodPerPrefab) newCap = MaxLodPerPrefab;
            int n = _prefabs[slotIdx].LodCount;
            TreeInstanceData[] newStaging = new TreeInstanceData[newCap];
            float[] newBright = new float[newCap];
            if (_prefabs[slotIdx].LodStaging != null && n > 0)
                Array.Copy(_prefabs[slotIdx].LodStaging, newStaging, n);
            if (_prefabs[slotIdx].LodRawBrightness != null && n > 0)
                Array.Copy(_prefabs[slotIdx].LodRawBrightness, newBright, n);
            _prefabs[slotIdx].LodStaging = newStaging;
            _prefabs[slotIdx].LodRawBrightness = newBright;
            if (_backend == BackendKind.Indirect)
            {
                ComputeBuffer oldBuf = _prefabs[slotIdx].LodBuffer;
                ComputeBuffer newBuf = new ComputeBuffer(newCap, InstanceDataStride);
                _prefabs[slotIdx].LodBuffer = newBuf;
                if (_prefabs[slotIdx].LodMat != null)
                    _prefabs[slotIdx].LodMat.SetBuffer(_idInstances, newBuf);
                RetireBufferCold(oldBuf);
            }
            _prefabs[slotIdx].LodCapacity = newCap;
            return true;
        }

#if RENDER_DIAG
        private static void LogLodAtlasDiagnosticsOnce(TreeInfo info)
        {
            if (_lodAtlasLogged || info == null) return;
            _lodAtlasLogged = true;
            try
            {
                string lodShader = (info.m_lodMaterial != null && info.m_lodMaterial.shader != null) ? (info.m_lodMaterial.shader.name ?? "<null>") : "<null>";
                int verts = (info.m_lodMesh1 != null) ? info.m_lodMesh1.vertexCount : -1;
                uint idxs = (info.m_lodMesh1 != null) ? info.m_lodMesh1.GetIndexCount(0) : 0u;
                string diffStats = SampleAtlasStats(TreeManager.exists ? TreeManager.instance.m_renderDiffuseTexture : null);
                string xycaStats = SampleAtlasStats(TreeManager.exists ? TreeManager.instance.m_renderXycaTexture : null);
                string shadStats = SampleAtlasStats(TreeManager.exists ? TreeManager.instance.m_renderShadowTexture : null);
                SafetyGuard.Log("TreeInstancer LOD ATLAS DIAG: prefab=" + (info.name ?? "<null>") +
                    ", lodMatShader=" + lodShader +
                    ", lodMeshVerts=" + verts +
                    ", lodMeshIdxs=" + idxs +
                    ", diffuse=[" + diffStats + "]" +
                    ", xyca=[" + xycaStats + "]" +
                    ", shadow=[" + shadStats + "]");
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("TreeInstancer.LogLodAtlasDiagnosticsOnce", ex);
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
                int nonZeroA = 0;
                double sr = 0, sg = 0, sb = 0, sa = 0;
                for (int i = 0; i < n; i++)
                {
                    sr += px[i].r; sg += px[i].g; sb += px[i].b; sa += px[i].a;
                    if (px[i].a > 127) nonZeroA++;
                }
                double inv = (n > 0) ? (1.0 / (n * 255.0)) : 0.0;
                return tex.width + "x" + tex.height +
                    " meanRGBA=(" + (sr * inv).ToString("F2") + "," + (sg * inv).ToString("F2") + "," + (sb * inv).ToString("F2") + "," + (sa * inv).ToString("F2") + ")" +
                    " alphaGt0.5=" + ((n > 0) ? (100.0 * nonZeroA / n).ToString("F1") : "0") + "%";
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

        // Cold lookup / registration (only allocates once per unique TreeInfo prefab, max 64 slots).
        private static int FindOrRegisterPrefab(TreeInfo info)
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

        private static void RecordRejectedPrefab(TreeInfo info, string reason)
        {
            if (info != null && _rejectedPrefabCount < MaxTrackedPrefabs)
            {
                _rejectedPrefabs[_rejectedPrefabCount] = info;
                _rejectedPrefabCount++;
            }
            if (_coldLogCount < 8)
            {
                _coldLogCount++;
                string pName = (info != null && !string.IsNullOrEmpty(info.name)) ? info.name : "<null>";
                SafetyGuard.Log("TreeInstancer prefab REJECTED: name=" + pName + ", reason=" + reason);
            }
        }

        private static int RegisterPrefabCold(int slotIdx, TreeInfo info)
        {
            if (info == null || info.m_mesh == null || info.m_material == null)
            {
                RecordRejectedPrefab(info, "null_mesh_or_mat");
                return -1;
            }
            string shaderName = (info.m_material.shader != null) ? (info.m_material.shader.name ?? "") : "<null>";
            if (shaderName != "Custom/Trees/Default")
            {
                RecordRejectedPrefab(info, "shader=" + shaderName);
                return -1;
            }

            bool isReadable = false;
            uint nearIdxCount = 0u;
            uint nearIdxStart = 0u;
            try
            {
                isReadable = info.m_mesh.isReadable;
                nearIdxCount = info.m_mesh.GetIndexCount(0);
                nearIdxStart = info.m_mesh.GetIndexStart(0);
            }
            catch (Exception ex)
            {
                RecordRejectedPrefab(info, "near_mesh_query:" + ex.GetType().Name);
                return -1;
            }

            bool hasLodMesh = info.m_lodMesh1 != null;
            uint lodIdxCount = 0u;
            uint lodIdxStart = 0u;
            if (hasLodMesh)
            {
                try
                {
                    lodIdxCount = info.m_lodMesh1.GetIndexCount(0);
                    lodIdxStart = info.m_lodMesh1.GetIndexStart(0);
                }
                catch { lodIdxCount = 0u; lodIdxStart = 0u; }
            }

            if (nearIdxCount == 0u && (!hasLodMesh || lodIdxCount == 0u))
            {
                RecordRejectedPrefab(info, "index_count_0");
                return -1;
            }

            PrefabSlot slot = new PrefabSlot();
            slot.Info = info;
            slot.HasLodMesh = hasLodMesh;
            slot.NearMesh = info.m_mesh;
            slot.NearLayer = info.m_prefabDataLayer;
            slot.LodMesh = info.m_lodMesh1;
            slot.LodLayer = info.m_prefabDataLayer;
            slot.LodCenterOffsetY = (info.m_generatedInfo != null) ? info.m_generatedInfo.m_center.y : 0f;
            slot.DefaultColor = info.m_defaultColor;
            Bounds worldBounds = new Bounds(Vector3.zero, new Vector3(20000f, 4000f, 20000f));
            slot.NearBounds = worldBounds;
            slot.LodBounds = worldBounds;

            Shader nearShader = (_backend == BackendKind.Indirect) ? _shaderNearIndirect : _shaderNearDmi;
            if (nearShader != null && nearShader.isSupported && nearIdxCount > 0u)
            {
                Material nearMat = new Material(nearShader);
                nearMat.hideFlags = HideFlags.HideAndDontSave;
                CopyNearProperties(nearMat, info.m_material);
                if (_backend == BackendKind.DrawMeshInstanced)
                    nearMat.enableInstancing = true;

                slot.NearMat = nearMat;
                slot.NearCapacity = InitialNearPerPrefab;
                slot.NearStaging = new TreeInstanceData[InitialNearPerPrefab];
                slot.NearRawBrightness = new float[InitialNearPerPrefab];
                if (_backend == BackendKind.Indirect)
                {
                    slot.NearBuffer = new ComputeBuffer(InitialNearPerPrefab, InstanceDataStride);
                    slot.NearArgsBuffer = new ComputeBuffer(1, 5 * sizeof(uint), ComputeBufferType.IndirectArguments);
                    slot.NearArgs = new uint[]
                    {
                        nearIdxCount,
                        0u,
                        nearIdxStart,
                        0u, // Unity 5.6 has no Mesh.GetBaseVertex()
                        0u
                    };
                    slot.NearArgsBuffer.SetData(slot.NearArgs);
                    slot.HasGpuResources = true;
                }
                slot.NearEligible = true;
            }

            if (_lodEnabled && _backend == BackendKind.Indirect &&
                _shaderLodIndirect != null && _shaderLodIndirect.isSupported &&
                hasLodMesh && info.m_lodMaterial != null &&
                lodIdxCount > 0u)
            {
                Material lodMat = new Material(_shaderLodIndirect);
                lodMat.hideFlags = HideFlags.HideAndDontSave;
                lodMat.SetFloat(_idCutoff, 0.5f);
                lodMat.SetFloat(_idShininess, 0.15f);
                SyncLodMaterialProperties(lodMat, info.m_lodMaterial);

                slot.LodMat = lodMat;
                slot.LodCapacity = InitialLodPerPrefab;
                slot.LodStaging = new TreeInstanceData[InitialLodPerPrefab];
                slot.LodRawBrightness = new float[InitialLodPerPrefab];
                slot.LodBuffer = new ComputeBuffer(InitialLodPerPrefab, InstanceDataStride);
                slot.LodArgsBuffer = new ComputeBuffer(1, 5 * sizeof(uint), ComputeBufferType.IndirectArguments);
                slot.LodArgs = new uint[]
                {
                    lodIdxCount,
                    0u,
                    lodIdxStart,
                    0u, // Unity 5.6 has no Mesh.GetBaseVertex()
                    0u
                };
                slot.LodArgsBuffer.SetData(slot.LodArgs);
                slot.HasGpuResources = true;
                slot.LodEligible = true;
            }

            if (!slot.NearEligible && !slot.LodEligible)
            {
                RecordRejectedPrefab(info, "no_eligible_backend(nearIdx=" + nearIdxCount + ",lodIdx=" + lodIdxCount + ")");
                return -1;
            }

            if (slot.NearEligible) _nearEligiblePrefabCount++;
            if (slot.LodEligible)
            {
                _lodEligiblePrefabCount++;
#if RENDER_DIAG
                LogLodAtlasDiagnosticsOnce(info);
#endif
            }
            if (_coldLogCount < 8)
            {
                _coldLogCount++;
                string mainTexDesc = DescribeMaterialTex(info.m_material, _idMainTex);
                string xycaTexDesc = DescribeMaterialTex(info.m_material, _idXycaMap);
                bool hasCutoff = info.m_material.HasProperty(_idCutoff);
                Color dc = info.m_defaultColor;
                int tmLayer = TreeManager.exists ? TreeManager.instance.m_treeLayer : -1;
                string camPath = "null";
                int camMask = 0;
                bool camHdr = false;
                string colorSpaceStr = "unknown";
                try
                {
                    Camera mc = Camera.main;
                    if (mc != null)
                    {
                        camPath = mc.actualRenderingPath.ToString();
                        camMask = mc.cullingMask;
                        camHdr = mc.allowHDR;
                    }
                }
                catch { }
                try
                {
                    _isLinearColorSpace = (QualitySettings.activeColorSpace == ColorSpace.Linear);
                    colorSpaceStr = QualitySettings.activeColorSpace.ToString();
                }
                catch { }
                SafetyGuard.Log("TreeInstancer prefab REGISTERED: name=" + (info.name ?? "<null>") +
                    ", shader=" + shaderName +
                    ", isReadable=" + isReadable +
                    ", idxCount=" + nearIdxCount +
                    ", idxStart=" + nearIdxStart +
                    ", lodMesh=" + hasLodMesh +
                    ", lodIdxCount=" + lodIdxCount +
                    ", nearEligible=" + slot.NearEligible +
                    ", lodEligible=" + slot.LodEligible +
                    ", mainTex=" + mainTexDesc +
                    ", xycaTex=" + xycaTexDesc +
                    ", hasCutoff=" + hasCutoff +
                    ", defCol=(" + dc.r.ToString("F2") + "," + dc.g.ToString("F2") + "," + dc.b.ToString("F2") + ")" +
                    ", prefabLayer=" + info.m_prefabDataLayer +
                    ", treeMgrLayer=" + tmLayer +
                    ", camPath=" + camPath +
                    ", camMask=" + camMask +
                    ", hdr=" + camHdr +
                    ", colorSpace=" + colorSpaceStr);
            }

            _prefabs[slotIdx] = slot;
            _prefabCount = slotIdx + 1;
            return slotIdx;
        }

        private static string DescribeMaterialTex(Material mat, int propId)
        {
            try
            {
                if (mat == null || !mat.HasProperty(propId)) return "<no_prop>";
                Texture t = mat.GetTexture(propId);
                if (t == null) return "<null>";
                Texture2D t2 = t as Texture2D;
                if (t2 != null)
                    return t2.name + "(" + t2.width + "x" + t2.height + "," + t2.format + ")";
                return t.name + "(" + t.width + "x" + t.height + ")";
            }
            catch { return "<err>"; }
        }

        private static void CopyNearProperties(Material dst, Material src)
        {
            if (src.HasProperty(_idMainTex)) dst.SetTexture(_idMainTex, src.GetTexture(_idMainTex));
            Texture xyca = src.HasProperty(_idXycaMap) ? src.GetTexture(_idXycaMap) : null;
            if (xyca != null)
            {
                dst.SetTexture(_idXycaMap, xyca);
                dst.SetFloat(_idHasXycaMap, 1f);
            }
            else
            {
                dst.SetFloat(_idHasXycaMap, 0f);
            }
            if (src.HasProperty(_idCutoff)) dst.SetFloat(_idCutoff, src.GetFloat(_idCutoff));
            else dst.SetFloat(_idCutoff, 0.5f);
            dst.SetFloat(_idShininess, 0.20f);
        }

        private static void RecordHotError(Exception ex)
        {
            if (SafetyGuard.RecordError(SafetyModule, ex))
            {
                _tripped = true;
                _runtimeEnabled = false;
                ReleaseAllBuffers();
            }
        }

        private static void RecordFlushError(Exception ex)
        {
            if (_backend == BackendKind.Indirect && _shaderNearDmi != null && _shaderNearDmi.isSupported)
            {
                SafetyGuard.LogError("TreeInstancer.FlushIndirectFallbackToDMI", ex);
                ReleaseAllBuffers();
                _backend = BackendKind.DrawMeshInstanced;
                return;
            }
            RecordHotError(ex);
        }

        internal static void GetStatsSnapshot(
            out bool enabled,
            out string backend,
            out int nearBatches,
            out int lodBatches,
            out int nearInsts,
            out int lodInsts,
            out long fallbacks,
            out bool tripped)
        {
            enabled = _runtimeEnabled;
            backend = _backend.ToString();
            nearBatches = _nearBatchesLastFrame;
            lodBatches = _lodBatchesLastFrame;
            nearInsts = _nearInstancesLastFrame;
            lodInsts = _lodInstancesLastFrame;
            fallbacks = _vanillaFallbacksLastFrame;
            tripped = _tripped;
        }

        internal static void GetExtendedStatsSnapshot(
            out bool enabled,
            out bool patched,
            out bool lodEnabled,
            out string backend,
            out bool bundleOk,
            out int bundleAssetsCount,
            out string loadError,
            out int nearBatches,
            out int lodBatches,
            out int nearInsts,
            out int lodInsts,
            out long fallbacks,
            out long flushErrors,
            out bool tripped)
        {
            enabled = _runtimeEnabled;
            patched = _isPatched;
            lodEnabled = _lodEnabled;
            backend = _backend.ToString();
            bundleOk = _bundleOk;
            bundleAssetsCount = _bundleAssetsCount;
            loadError = _loadError ?? "";
            nearBatches = _nearBatchesLastFrame;
            lodBatches = _lodBatchesLastFrame;
            nearInsts = _nearInstancesLastFrame;
            lodInsts = _lodInstancesLastFrame;
            fallbacks = _vanillaFallbacksLastFrame;
            flushErrors = _flushErrors;
            tripped = _tripped;
        }

        internal static void GetFallbackTelemetrySnapshot(
            out long outsideWindow,
            out long nullArg,
            out long infoMode,
            out long prefabRejected,
            out long lodDisabled,
            out long notEligible,
            out long capacity,
            out long exceptionCount,
            out long flushReplay,
            out int registeredPrefabs,
            out int nearEligiblePrefabs,
            out int lodEligiblePrefabs,
            out int rejectedPrefabs)
        {
            outsideWindow = _fbOutsideWindowLast;
            nullArg = _fbNullArgLast;
            infoMode = _fbInfoModeLast;
            prefabRejected = _fbPrefabRejectedLast;
            lodDisabled = _fbLodDisabledLast;
            notEligible = _fbNotEligibleLast;
            capacity = _fbCapacityLast;
            exceptionCount = _fbExceptionLast;
            flushReplay = _fbFlushReplayLast;
            registeredPrefabs = _prefabCount;
            nearEligiblePrefabs = _nearEligiblePrefabCount;
            lodEligiblePrefabs = _lodEligiblePrefabCount;
            rejectedPrefabs = _rejectedPrefabCount;
        }

        internal static void GetSourceTelemetrySnapshot(
            out bool allSourcesEnabled,
            out int nearBeforeTreeMgr,
            out int nearInTreeMgr,
            out int lodBeforeTreeMgr,
            out int lodInTreeMgr,
            out long fbCameraMismatch)
        {
            allSourcesEnabled = _allSourcesEnabled;
            nearBeforeTreeMgr = _nearStagedBeforeTreeMgrLast;
            nearInTreeMgr = _nearStagedInTreeMgrLast;
            lodBeforeTreeMgr = _lodStagedBeforeTreeMgrLast;
            lodInTreeMgr = _lodStagedInTreeMgrLast;
            fbCameraMismatch = _fbCameraMismatchLast;
        }

        internal static void SetPatchedStateForTest(bool patched, int backendKind)
        {
            _isPatched = patched;
            _backend = (BackendKind)backendKind;
        }

        // =====================================================================
        // Offline Unit-Test Helpers (used by tests/V13Step22Checks.ps1)
        // =====================================================================
        internal static void ResetTestState()
        {
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _tripped = false;
            _isPatched = false;
            _runtimeEnabled = false;
            _allSourcesEnabled = false;
            _lodEnabled = true;
            _inTreeEndRendering = false;
            _inAllSourcesWindow = false;
            _replaying = false;
            _useTestOverride = false;
            _testInfoMode = 0;
            _testAssetEditor = false;
            _activeCameraInfo = null;
            _backend = BackendKind.None;
            _bundleOk = false;
            _bundleBytes = 0;
            _bundleAssetsCount = 0;
            _loadSource = "none";
            _loadError = "";
            _flushErrors = 0;
            _nearInstancesTotal = 0;
            _lodInstancesTotal = 0;
            _vanillaFallbacksTotal = 0;
            ReleaseAllBuffers();
            SafetyGuard.ResetAll();
        }

        internal static void ConfigureForTest(bool enabled, bool lodEnabled, int backendKind, bool inEndRendering, int infoMode)
        {
            _mainThreadId = Thread.CurrentThread.ManagedThreadId;
            _runtimeEnabled = enabled;
            _allSourcesEnabled = false;
            _lodEnabled = lodEnabled;
            _backend = (BackendKind)backendKind;
            _inTreeEndRendering = inEndRendering;
            _inAllSourcesWindow = false;
            _replaying = false;
            _useTestOverride = true;
            _testInfoMode = infoMode;
            _testAssetEditor = false;
            _activeCameraInfo = null;
            _nearTotalThisFrame = 0;
            _lodTotalThisFrame = 0;
            _vanillaFallbacksCurFrame = 0;
            _fbOutsideWindowAccum = 0;
            _fbOutsideWindowFrame = 0;
            _fbNullArgCur = 0;
            _fbCameraMismatchCur = 0;
            _fbInfoModeCur = 0;
            _fbPrefabRejectedCur = 0;
            _fbLodDisabledCur = 0;
            _fbNotEligibleCur = 0;
            _fbCapacityCur = 0;
            _fbExceptionCur = 0;
            _fbFlushReplayCur = 0;
            _nearStagedBeforeTreeMgrCur = 0;
            _nearStagedInTreeMgrCur = 0;
            _lodStagedBeforeTreeMgrCur = 0;
            _lodStagedInTreeMgrCur = 0;
        }

        internal static void ConfigureAllSourcesForTest(bool allSources, bool assetEditor)
        {
            _allSourcesEnabled = allSources;
            _testAssetEditor = assetEditor;
            _useTestOverride = true;
            if (!allSources) _inAllSourcesWindow = false;
        }

        internal static bool SimulateStageWithCameraForTest(
            RenderManager.CameraInfo cam,
            int slotIdx,
            bool isLod,
            Vector3 pos,
            float scale,
            float brightness,
            Vector4 objectIndex,
            bool disableRuined)
        {
            if (_replaying || !_runtimeEnabled || _tripped || _backend == BackendKind.None)
                return false;
            if (Thread.CurrentThread.ManagedThreadId != _mainThreadId)
                return false;
            if (!_inTreeEndRendering && !(_allSourcesEnabled && _inAllSourcesWindow))
            {
                _fbOutsideWindowAccum++;
                return false;
            }
            if (cam == null)
            {
                _vanillaFallbacksCurFrame++;
                _fbNullArgCur++;
                return false;
            }
            if (!ReferenceEquals(cam, _activeCameraInfo))
            {
                _vanillaFallbacksCurFrame++;
                _fbCameraMismatchCur++;
                return false;
            }
            if (!IsInfoModeNone())
            {
                _vanillaFallbacksCurFrame++;
                _fbInfoModeCur++;
                return false;
            }
            if (TryStageInstance(slotIdx, isLod, pos, scale, brightness, objectIndex, disableRuined, 0f))
            {
                if (!isLod)
                {
                    if (_inTreeEndRendering) _nearStagedInTreeMgrCur++;
                    else _nearStagedBeforeTreeMgrCur++;
                }
                else
                {
                    if (_inTreeEndRendering) _lodStagedInTreeMgrCur++;
                    else _lodStagedBeforeTreeMgrCur++;
                }
                return true;
            }
            _vanillaFallbacksCurFrame++;
            return false;
        }

        internal static void RegisterTestPrefab(int slotIdx, bool nearEligible, bool lodEligible, int nearCap, int lodCap)
        {
            if ((uint)slotIdx >= (uint)MaxTrackedPrefabs) return;
            _prefabs[slotIdx] = new PrefabSlot();
            _prefabs[slotIdx].TestOnly = true;
            _prefabs[slotIdx].DefaultColor = Color.white;
            _prefabs[slotIdx].NearEligible = nearEligible;
            _prefabs[slotIdx].LodEligible = lodEligible;
            _prefabs[slotIdx].NearCapacity = nearCap;
            _prefabs[slotIdx].LodCapacity = lodCap;
            if (nearEligible && nearCap > 0) _prefabs[slotIdx].NearStaging = new TreeInstanceData[nearCap];
            if (lodEligible && lodCap > 0) _prefabs[slotIdx].LodStaging = new TreeInstanceData[lodCap];
            if (nearEligible) _nearEligiblePrefabCount++;
            if (lodEligible) _lodEligiblePrefabCount++;
            if (slotIdx + 1 > _prefabCount) _prefabCount = slotIdx + 1;
        }

        internal static bool SimulateStageForTest(int slotIdx, bool isLod, Vector3 pos, float scale, float brightness, Vector4 objectIndex, bool disableRuined)
        {
            if (!_runtimeEnabled || _tripped || _backend == BackendKind.None)
            {
                _vanillaFallbacksCurFrame++;
                return false;
            }
            if (!_inTreeEndRendering)
            {
                _fbOutsideWindowAccum++;
                _vanillaFallbacksCurFrame++;
                return false;
            }
            if (!IsInfoModeNone())
            {
                _fbInfoModeCur++;
                _vanillaFallbacksCurFrame++;
                return false;
            }
            bool ok = TryStageInstance(slotIdx, isLod, pos, scale, brightness, objectIndex, disableRuined, 0f);
            if (!ok) _vanillaFallbacksCurFrame++;
            return ok;
        }

        internal static void SimulateFlushForTest(out int nearBatches, out int lodBatches, out int nearInsts, out int lodInsts)
        {
            nearBatches = 0;
            lodBatches = 0;
            nearInsts = 0;
            lodInsts = 0;
            for (int i = 0; i < _prefabCount; i++)
            {
                if (_prefabs[i].NearCount > 0)
                {
                    int n = _prefabs[i].NearCount;
                    nearBatches += (_backend == BackendKind.DrawMeshInstanced) ? ((n + MaxDmiBatch - 1) / MaxDmiBatch) : 1;
                    nearInsts += n;
                    _prefabs[i].NearCount = 0;
                }
                if (_lodEnabled && _backend == BackendKind.Indirect && _prefabs[i].LodCount > 0)
                {
                    lodBatches++;
                    lodInsts += _prefabs[i].LodCount;
                    _prefabs[i].LodCount = 0;
                }
            }
            if (_retiredCount > 0)
            {
                DrainRetiredBuffers();
            }

            _nearBatchesLastFrame = nearBatches;
            _lodBatchesLastFrame = lodBatches;
            _nearInstancesLastFrame = nearInsts;
            _lodInstancesLastFrame = lodInsts;
            _vanillaFallbacksLastFrame = _vanillaFallbacksCurFrame;
            _fbOutsideWindowLast = _fbOutsideWindowFrame + _fbOutsideWindowAccum;
            _fbNullArgLast = _fbNullArgCur;
            _fbCameraMismatchLast = _fbCameraMismatchCur;
            _fbInfoModeLast = _fbInfoModeCur;
            _fbPrefabRejectedLast = _fbPrefabRejectedCur;
            _fbLodDisabledLast = _fbLodDisabledCur;
            _fbNotEligibleLast = _fbNotEligibleCur;
            _fbCapacityLast = _fbCapacityCur;
            _fbExceptionLast = _fbExceptionCur;
            _fbFlushReplayLast = _fbFlushReplayCur;
            _nearStagedBeforeTreeMgrLast = _nearStagedBeforeTreeMgrCur;
            _nearStagedInTreeMgrLast = _nearStagedInTreeMgrCur;
            _lodStagedBeforeTreeMgrLast = _lodStagedBeforeTreeMgrCur;
            _lodStagedInTreeMgrLast = _lodStagedInTreeMgrCur;
            _nearInstancesTotal += nearInsts;
            _lodInstancesTotal += lodInsts;
            _vanillaFallbacksTotal += _vanillaFallbacksCurFrame;
            _nearTotalThisFrame = 0;
            _lodTotalThisFrame = 0;
            _vanillaFallbacksCurFrame = 0;
            _fbOutsideWindowAccum = 0;
            _fbOutsideWindowFrame = 0;
            _fbNullArgCur = 0;
            _fbCameraMismatchCur = 0;
            _fbInfoModeCur = 0;
            _fbPrefabRejectedCur = 0;
            _fbLodDisabledCur = 0;
            _fbNotEligibleCur = 0;
            _fbCapacityCur = 0;
            _fbExceptionCur = 0;
            _fbFlushReplayCur = 0;
            _nearStagedBeforeTreeMgrCur = 0;
            _nearStagedInTreeMgrCur = 0;
            _lodStagedBeforeTreeMgrCur = 0;
            _lodStagedInTreeMgrCur = 0;
            _inTreeEndRendering = false;
            _inAllSourcesWindow = false;
            _activeCameraInfo = null;
        }

        internal static bool SimulateErrorForTest(Exception ex)
        {
            RecordHotError(ex);
            return _tripped;
        }
    }
}
