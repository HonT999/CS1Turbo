using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;
using UnityEngine;
using UnityEngine.Rendering;

/// <summary>
/// Isolated Unity 5.6.7f1 synthetic benchmark & pixel-parity harness comparing:
///   1) Classic DrawMesh (2048 calls)
///   2) Vanilla-style 16-copy combined mesh batching (128 calls)
///   3) GPU DrawMeshInstanced (3 calls: 1023 + 1023 + 2)
///   4) GPU DrawMeshInstancedIndirect (1 call via StructuredBuffer + SV_InstanceID)
/// Tests BOTH Legacy Deferred (RenderingPath.DeferredLighting, matching CS1) and Forward.
/// NOTE: Synthetic lab results validate RX 6500 XT support, draw-call reduction, and parity;
/// they do NOT automatically prove in-game Cities: Skylines FPS gains.
/// </summary>
public class InstancingLabRunner : MonoBehaviour
{
    public const int TotalInstances = 2048;
    public const int BatchCap16 = 16;
    public const int MaxDmiBatch = 1023;
    public const int WarmupFrames = 60;
    public const int MeasureFrames = 120;
    public const int ShotSize = 512;

    // Serialized references ensure Unity 5.6 standalone player keeps all shaders
    // and INSTANCING_ON variants alive (Shader.Find strips unreferenced shaders).
    public Shader shaderClassic;
    public Shader shaderBatch16;
    public Shader shaderInstanced;
    public Shader shaderIndirect;
    public Material keepInstancedMaterial;

    private struct CS1InstanceData
    {
        public Vector4 posScale;
        public Vector4 colorYaw;
    }

    private struct CS1TreeInstanceData
    {
        public Vector4 posScale;
        public Vector4 colorWind;
        public Vector4 indexRuined;
    }

    private struct CS1VehicleLodInstanceData
    {
        public Vector4 row0;
        public Vector4 row1;
        public Vector4 row2;
        public Vector4 lightState;
        public Vector4 colorBlink;
    }

    private struct VehicleRenderCheck
    {
        public string pathName;
        public string modeName;
        public bool supported;
        public double visibleDiffPct;
        public double shadowDiffPct;
        public double brightPxPct;
        public double avgVehLum;
        public double avgVehR;
        public double avgVehG;
        public double avgVehB;
        public string pngFile;
    }

    // Six float4 fields, byte offsets 0/16/32/48/64/80, exact DX11 stride 96.
    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential, Pack = 4)]
    private struct BuildingLodInstance
    {
        public Vector4 m0;
        public Vector4 m1;
        public Vector4 m2;
        public Vector4 state;
        public Vector4 objectIndex;
        public Vector4 color;
    }

    private struct BuildingRenderCheck
    {
        public string name;
        public bool passed;
        public double changedPct;
    }

    private struct VehicleBenchRow
    {
        public string modeName;
        public bool supported;
        public int submittedDraws;
        public double avgSubmitMs;
        public double avgTotalMs;
    }

    private struct TreeRenderCheck
    {
        public string pathName;
        public string modeName;
        public bool supported;
        public double visibleDiffPct;
        public double shadowDiffPct;
        public double avgTreeLum;
        public double avgTreeR;
        public double avgTreeG;
        public double avgTreeB;
        public string pngFile;
    }

    private struct LabCaseResult
    {
        public string pathName;
        public string modeName;
        public int submittedDraws;
        public double avgSubmitMs;
        public double avgTotalMs;
        public double meanAbsDiff;
        public int maxChannelDiff;
        public double pctWithinTol;
        public double litCoveragePct;
        public double shadowCoveragePct;
        public bool shaderSupported;
        public string pngFile;
    }

    private Mesh _singleMesh;
    private Mesh _batch16Mesh;
    private Mesh _groundMesh;
    private Texture2D _albedoTex;

    private Material _matClassic;
    private Material _matBatch16;
    private Material _matInstanced;
    private Material _matIndirect;
    private Material _matGround;

    private Matrix4x4[] _matrices;
    private Vector4[] _colors;
    private Vector3[] _positions;
    private float[] _yaws;
    private float[] _scales;
    private CS1InstanceData[] _indirectData;

    // Pre-sliced DMI batches (1023, 1023, 2)
    private Matrix4x4[][] _dmiMatrices;
    private Vector4[][] _dmiColors;
    private MaterialPropertyBlock[] _dmiBlocks;
    private MaterialPropertyBlock _tmpMpb;

    // Pre-allocated batch16 arrays
    private Vector4[] _b16Loc = new Vector4[BatchCap16];
    private Vector4[] _b16Scl = new Vector4[BatchCap16];
    private Vector4[] _b16Col = new Vector4[BatchCap16];

    private ComputeBuffer _indirectBuffer;
    private ComputeBuffer _argsBuffer;
    private Bounds _bigBounds;

    private Camera _cam;
    private Light _sun;
    private RenderTexture _rt;
    private Texture2D _readTex;
    private string _outDir;
    private bool _autoRun = false;
    private bool _bundleLoadedOk = false;
    private string _bundleReport = "not_found";
    private bool _treeBundleLoadedOk = false;
    private string _treeBundleReport = "not_found";
    private bool _vehicleBundleLoadedOk = false;
    private string _vehicleBundleReport = "not_found";

    // Live AssetBundle tree-shader verification (exact TreeInstancer LoadFromMemory + LoadAllAssets path)
    private Shader _tbNearIndirectShader;
    private Shader _tbNearDmiShader;
    private Shader _tbLodIndirectShader;
    private Material _tbNearIndirectMat;
    private Material _tbNearDmiMat;
    private Material _tbLodIndirectMat;
    private Texture2D _tbMainTexAlphaZero;
    private Texture2D _tbXycaTex;
    private Texture2D _tbLodDiffuseTex;
    private Texture2D _tbLodXycaTex;
    private Texture2D _tbLodShadowTex;
    private Mesh _tbLodMesh;
    private ComputeBuffer _tbIndirectBuffer;
    private ComputeBuffer _tbArgsBuffer;
    private ComputeBuffer _tbLodIndirectBuffer;
    private ComputeBuffer _tbLodArgsBuffer;
    private Matrix4x4[] _tbDmiMatrices;
    private Vector4[] _tbDmiColors;
    private Vector4[] _tbDmiObjIdx;
    private float[] _tbDmiDisableRuined;
    private MaterialPropertyBlock _tbDmiBlock;
    private const int TreeTestCount = 64;
    private readonly List<TreeRenderCheck> _treeChecks = new List<TreeRenderCheck>();

    // Live AssetBundle vehicle-LOD verification (exact VehicleLodInstancer LoadFromMemory + LoadAllAssets path)
    private Shader _vbIndirectShader;
    private Material _vbDefaultMat;
    private Material _vbTrainMat;
    private Texture2D _vbMainTex;
    private Texture2D _vbXysTex;
    private Texture2D _vbAciTex;
    private Mesh _vbMesh;
    private Mesh _vbBatch16Mesh;
    private ComputeBuffer _vbDefaultBuf;
    private ComputeBuffer _vbDefaultArgs;
    private ComputeBuffer _vbTrainBuf;
    private ComputeBuffer _vbTrainArgs;
    private ComputeBuffer _vbBenchBuf;
    private ComputeBuffer _vbBenchArgs;
    private Matrix4x4[] _vbBenchMatrices;
    private Vector4[] _vbBenchColors;
    private Vector3[] _vbBenchPositions;
    private float[] _vbBenchYaws;
    private float[] _vbBenchScales;
    private const int VehicleTestCount = 12;
    private const int VehicleBenchCount = 1024;
    private readonly List<VehicleRenderCheck> _vehicleChecks = new List<VehicleRenderCheck>();
    private readonly List<VehicleBenchRow> _vehicleBench = new List<VehicleBenchRow>();

    private const int BuildingTestCount = 8;
    private const int BuildingBenchCount = 1024;
    private const int BuildingBatchCap = 8;
    private bool _buildingBundleLoadedOk;
    private bool _buildingBundleOk;
    private string _buildingBundleReport = "not_found";
    private Shader _bbIndirectShader;
    private Material _bbMat;
    private Material _bbClassicMat;
    private Material _bbBatchMat;
    private Mesh _bbMesh;
    private Mesh _bbBatch8Mesh;
    private Texture2D _bbMainTex;
    private Texture2D _bbXysTex;
    private Texture2D _bbAciTex;
    private Texture2D _bbObjectColorTex;
    private ComputeBuffer _bbBuffer;
    private ComputeBuffer _bbArgs;
    private ComputeBuffer _bbBenchBuffer;
    private ComputeBuffer _bbBenchArgs;
    private BuildingLodInstance[] _bbData;
    private Matrix4x4[] _bbBenchMatrices;
    private Vector4[] _bbBenchColors;
    private readonly List<BuildingRenderCheck> _buildingChecks = new List<BuildingRenderCheck>();
    private readonly List<VehicleBenchRow> _buildingBench = new List<VehicleBenchRow>();

    private readonly List<LabCaseResult> _results = new List<LabCaseResult>();

    private bool _cleanedUp = false;

    private System.Collections.IEnumerator Start()
    {
        string[] args = Environment.GetCommandLineArgs();
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "-autorun") _autoRun = true;
        }

        _outDir = Path.Combine(Directory.GetCurrentDirectory(), "LabResults");
        Directory.CreateDirectory(_outDir);

        SetupScene();
        TryVerifyAssetBundle();
        BuildData();
        yield return null;
        yield return StartCoroutine(RunSuite());

        if (_autoRun)
        {
            yield return null;
            ReleaseAllResources();
            // Let DX11 GfxDeviceWorker execute DestroyImmediate/Release commands before shutdown
            GL.Flush();
            yield return null;
            yield return null;
            Application.Quit();
        }
    }

    private void SetupScene()
    {
        GameObject camObj = new GameObject("LabCamera");
        _cam = camObj.AddComponent<Camera>();
        _cam.transform.position = new Vector3(0f, 38f, -54f);
        _cam.transform.LookAt(new Vector3(0f, 1.5f, 8f));
        _cam.nearClipPlane = 0.5f;
        _cam.farClipPlane = 300f;
        _cam.fieldOfView = 45f;
        _cam.clearFlags = CameraClearFlags.SolidColor;
        _cam.backgroundColor = new Color(0.18f, 0.24f, 0.34f, 1f);
        _cam.allowHDR = false;

        GameObject sunObj = new GameObject("LabSun");
        _sun = sunObj.AddComponent<Light>();
        _sun.type = LightType.Directional;
        _sun.transform.rotation = Quaternion.Euler(46f, -35f, 0f);
        _sun.color = new Color(1.0f, 0.96f, 0.88f, 1f);
        _sun.intensity = 1.15f;
        _sun.shadows = LightShadows.Hard;
        _sun.shadowStrength = 0.78f;

        RenderSettings.ambientMode = AmbientMode.Flat;
        RenderSettings.ambientLight = new Color(0.32f, 0.36f, 0.42f, 1f);
        QualitySettings.shadows = ShadowQuality.All;
        QualitySettings.shadowCascades = 2;
        QualitySettings.shadowDistance = 180f;

        _rt = new RenderTexture(ShotSize, ShotSize, 24, RenderTextureFormat.ARGB32);
        _rt.Create();
        _readTex = new Texture2D(ShotSize, ShotSize, TextureFormat.RGBA32, false);
        _cam.targetTexture = _rt;

        _albedoTex = BuildCheckerTexture();
        _singleMesh = BuildProxyMesh();
        _batch16Mesh = BuildCombined16Mesh(_singleMesh);
        _groundMesh = BuildGroundMesh(180f);

        _matClassic = CreateMaterial(shaderClassic, "CS1TurboLab/ClassicLit", false);
        _matBatch16 = CreateMaterial(shaderBatch16, "CS1TurboLab/VanillaBatch16", false);
        _matInstanced = CreateMaterial(shaderInstanced, "CS1TurboLab/DrawMeshInstanced", true);
        _matIndirect = CreateMaterial(shaderIndirect, "CS1TurboLab/DrawMeshInstancedIndirect", false);
        _matGround = CreateMaterial(shaderClassic, "CS1TurboLab/ClassicLit", false);
        _matGround.SetColor("_Color", new Color(0.28f, 0.33f, 0.26f, 1f));
        _matGround.SetTexture("_MainTex", Texture2D.whiteTexture);

        _tmpMpb = new MaterialPropertyBlock();
        _bigBounds = new Bounds(new Vector3(0f, 4f, 8f), new Vector3(220f, 40f, 220f));
    }

    private Material CreateMaterial(Shader serializedShader, string shaderName, bool enableInstancing)
    {
        Shader sh = serializedShader != null ? serializedShader : Shader.Find(shaderName);
        if (sh == null)
        {
            UnityEngine.Debug.LogError("CS1TurboLab: Missing shader " + shaderName);
            sh = Shader.Find("Hidden/InternalErrorShader");
        }
        Material m = new Material(sh);
        m.SetTexture("_MainTex", _albedoTex);
        m.SetColor("_Color", Color.white);
        m.enableInstancing = enableInstancing;
        return m;
    }

    private void TryVerifyAssetBundle()
    {
        string[] candidates = new string[]
        {
            Path.Combine(Directory.GetCurrentDirectory(), "cs1turbo-lab-win.bundle"),
            Path.Combine(Path.Combine(Directory.GetCurrentDirectory(), ".."), Path.Combine("Bundles", "cs1turbo-lab-win.bundle")),
            Path.Combine(Path.Combine(Directory.GetCurrentDirectory(), "Builds"), Path.Combine("Bundles", "cs1turbo-lab-win.bundle"))
        };
        for (int i = 0; i < candidates.Length; i++)
        {
            string p = Path.GetFullPath(candidates[i]);
            if (File.Exists(p))
            {
                AssetBundle b = AssetBundle.LoadFromFile(p);
                if (b != null)
                {
                    int supported = 0;
                    int total = 0;
                    foreach (string name in b.GetAllAssetNames())
                    {
                        if (name.EndsWith(".shader", StringComparison.OrdinalIgnoreCase))
                        {
                            Shader s = b.LoadAsset<Shader>(name);
                            total++;
                            if (s != null && s.isSupported) supported++;
                        }
                    }
                    b.Unload(false);
                    _bundleLoadedOk = (total > 0 && supported == total);
                    _bundleReport = string.Format("loaded({0}/{1}_supported)", supported, total);
                }
                else
                {
                    _bundleReport = "load_failed";
                }
                break;
            }
        }
        string[] treeCandidates = new string[]
        {
            Path.Combine(Directory.GetCurrentDirectory(), "cs1turbo-trees-win.bundle"),
            Path.Combine(Path.Combine(Directory.GetCurrentDirectory(), ".."), Path.Combine("Bundles", "cs1turbo-trees-win.bundle"))
        };
        for (int i = 0; i < treeCandidates.Length; i++)
        {
            string p = Path.GetFullPath(treeCandidates[i]);
            if (File.Exists(p))
            {
                AssetBundle tb = AssetBundle.LoadFromMemory(File.ReadAllBytes(p));
                if (tb != null)
                {
                    string[] allAssetNames = tb.GetAllAssetNames();
                    UnityEngine.Debug.Log("CS1TurboLab tree bundle assets (" + allAssetNames.Length + "): " + string.Join(", ", allAssetNames));

                    // Verify LoadAllAssets<Shader>() matching by declaration sh.name (exact TreeInstancer path)
                    Shader[] allShaders = tb.LoadAllAssets<Shader>();
                    string[] expected = new string[]
                    {
                        "CS1Turbo/TreeNearInstancedIndirect",
                        "CS1Turbo/TreeNearInstancedDMI",
                        "CS1Turbo/TreeLodInstancedIndirect"
                    };
                    int supported = 0;
                    for (int e = 0; e < expected.Length; e++)
                    {
                        Shader found = null;
                        for (int s = 0; s < allShaders.Length; s++)
                        {
                            if (allShaders[s] != null && allShaders[s].name == expected[e])
                            {
                                found = allShaders[s];
                                break;
                            }
                        }
                        if (e == 0) _tbNearIndirectShader = found;
                        if (e == 1) _tbNearDmiShader = found;
                        if (e == 2) _tbLodIndirectShader = found;
                        bool ok = found != null && found.isSupported;
                        if (ok) supported++;
                        UnityEngine.Debug.Log("CS1TurboLab LoadAllAssets<Shader>: " + expected[e] + " found=" + (found != null) + " isSupported=" + (found != null && found.isSupported));
                    }
                    tb.Unload(false);
                    _treeBundleLoadedOk = (allShaders.Length > 0 && supported == expected.Length);
                    _treeBundleReport = string.Format("loadAll({0}/{1}_supported)", supported, expected.Length);
                }
                else
                {
                    _treeBundleReport = "load_failed";
                }
                break;
            }
        }
        UnityEngine.Debug.Log("CS1TurboLab tree bundle check: " + _treeBundleReport);

        string[] vehCandidates = new string[]
        {
            Path.Combine(Directory.GetCurrentDirectory(), "cs1turbo-vehicles-win.bundle"),
            Path.Combine(Path.Combine(Directory.GetCurrentDirectory(), ".."), Path.Combine("Bundles", "cs1turbo-vehicles-win.bundle")),
            Path.Combine(Path.Combine(Directory.GetCurrentDirectory(), "Builds"), Path.Combine("Bundles", "cs1turbo-vehicles-win.bundle"))
        };
        for (int i = 0; i < vehCandidates.Length; i++)
        {
            string p = Path.GetFullPath(vehCandidates[i]);
            if (File.Exists(p))
            {
                AssetBundle vb = AssetBundle.LoadFromMemory(File.ReadAllBytes(p));
                if (vb != null)
                {
                    string[] allAssetNames = vb.GetAllAssetNames();
                    UnityEngine.Debug.Log("CS1TurboLab vehicle bundle assets (" + allAssetNames.Length + "): " + string.Join(", ", allAssetNames));
                    Shader[] allShaders = vb.LoadAllAssets<Shader>();
                    Shader found = null;
                    for (int s = 0; s < allShaders.Length; s++)
                    {
                        if (allShaders[s] != null && allShaders[s].name == "CS1Turbo/VehicleLodInstancedIndirect")
                        {
                            found = allShaders[s];
                            break;
                        }
                    }
                    _vbIndirectShader = found;
                    bool ok = (found != null && found.isSupported);
                    _vehicleBundleLoadedOk = ok;
                    _vehicleBundleReport = ok ? "loadAll(1/1_supported)" : ("loadAll(0/1_found=" + (found != null) + ")");
                    UnityEngine.Debug.Log("CS1TurboLab LoadAllAssets<Shader>: CS1Turbo/VehicleLodInstancedIndirect found=" + (found != null) + " isSupported=" + ok);
                    vb.Unload(false);
                }
                else
                {
                    _vehicleBundleReport = "load_failed";
                }
                break;
            }
        }
        UnityEngine.Debug.Log("CS1TurboLab vehicle bundle check: " + _vehicleBundleReport);
        TryVerifyBuildingBundle();
    }

    private void TryVerifyBuildingBundle()
    {
        string[] candidates = new string[]
        {
            Path.Combine(Directory.GetCurrentDirectory(), "cs1turbo-buildings-win.bundle"),
            Path.Combine(Path.Combine(Directory.GetCurrentDirectory(), ".."), Path.Combine("Bundles", "cs1turbo-buildings-win.bundle")),
            Path.Combine(Path.Combine(Directory.GetCurrentDirectory(), "Builds"), Path.Combine("Bundles", "cs1turbo-buildings-win.bundle"))
        };
        for (int i = 0; i < candidates.Length; i++)
        {
            string path = Path.GetFullPath(candidates[i]);
            if (!File.Exists(path)) continue;
            AssetBundle bundle = null;
            try
            {
                bundle = AssetBundle.LoadFromMemory(File.ReadAllBytes(path));
                if (bundle == null) { _buildingBundleReport = "load_failed"; break; }
                Shader[] shaders = bundle.LoadAllAssets<Shader>();
                for (int s = 0; s < shaders.Length; s++)
                    if (shaders[s] != null && shaders[s].name == "CS1Turbo/BuildingLodInstancedIndirect")
                    { _bbIndirectShader = shaders[s]; break; }
                _buildingBundleLoadedOk = _bbIndirectShader != null;
                _buildingBundleReport = _buildingBundleLoadedOk ? "loadAll(1/1_found)" : "loadAll(0/1_found)";
            }
            catch (Exception ex)
            {
                _buildingBundleReport = "load_exception";
                UnityEngine.Debug.LogError("CS1TurboLab building bundle: " + ex);
            }
            finally { if (bundle != null) bundle.Unload(false); }
            break;
        }
        UnityEngine.Debug.Log("CS1TurboLab building bundle check: " + _buildingBundleReport);
    }

    private void BuildData()
    {
        System.Random rng = new System.Random(130);
        _matrices = new Matrix4x4[TotalInstances];
        _colors = new Vector4[TotalInstances];
        _positions = new Vector3[TotalInstances];
        _yaws = new float[TotalInstances];
        _scales = new float[TotalInstances];
        _indirectData = new CS1InstanceData[TotalInstances];

        int cols = 64;
        int rows = TotalInstances / cols;
        for (int i = 0; i < TotalInstances; i++)
        {
            int cx = i % cols;
            int cz = i / cols;
            float x = (cx - cols * 0.5f) * 2.15f + (float)(rng.NextDouble() - 0.5) * 0.5f;
            float z = (cz - rows * 0.35f) * 2.15f + (float)(rng.NextDouble() - 0.5) * 0.5f;
            float scale = 0.72f + (float)rng.NextDouble() * 0.85f;
            float yawRad = (float)(rng.NextDouble() * Math.PI * 2.0);
            Vector3 pos = new Vector3(x, 0f, z);
            Quaternion rot = Quaternion.Euler(0f, yawRad * Mathf.Rad2Deg, 0f);
            Color col = Color.HSVToRGB((float)rng.NextDouble(), 0.55f, 0.90f);
            Vector4 colV = new Vector4(col.r, col.g, col.b, 1f);

            _positions[i] = pos;
            _yaws[i] = yawRad;
            _scales[i] = scale;
            _colors[i] = colV;
            _matrices[i] = Matrix4x4.TRS(pos, rot, Vector3.one * scale);
            _indirectData[i].posScale = new Vector4(pos.x, pos.y, pos.z, scale);
            _indirectData[i].colorYaw = new Vector4(col.r, col.g, col.b, yawRad);
        }

        // Pre-slice DMI arrays so zero allocations happen inside Render()
        int batchCount = (TotalInstances + MaxDmiBatch - 1) / MaxDmiBatch;
        _dmiMatrices = new Matrix4x4[batchCount][];
        _dmiColors = new Vector4[batchCount][];
        _dmiBlocks = new MaterialPropertyBlock[batchCount];
        for (int b = 0; b < batchCount; b++)
        {
            int start = b * MaxDmiBatch;
            int cnt = Mathf.Min(MaxDmiBatch, TotalInstances - start);
            _dmiMatrices[b] = new Matrix4x4[cnt];
            _dmiColors[b] = new Vector4[cnt];
            Array.Copy(_matrices, start, _dmiMatrices[b], 0, cnt);
            Array.Copy(_colors, start, _dmiColors[b], 0, cnt);
            MaterialPropertyBlock mpb = new MaterialPropertyBlock();
            mpb.SetVectorArray("_Color", _dmiColors[b]);
            _dmiBlocks[b] = mpb;
        }

        // Indirect ComputeBuffer (32 bytes/instance = 64 KB for 2048 instances)
        if (SystemInfo.supportsInstancing && SystemInfo.graphicsShaderLevel >= 45)
        {
            _indirectBuffer = new ComputeBuffer(TotalInstances, 32);
            _indirectBuffer.SetData(_indirectData);
            _matIndirect.SetBuffer("_CS1Instances", _indirectBuffer);

            uint[] args = new uint[5];
            args[0] = (uint)_singleMesh.GetIndexCount(0);
            args[1] = (uint)TotalInstances;
            args[2] = (uint)_singleMesh.GetIndexStart(0);
            args[3] = 0u; // Mesh.GetBaseVertex() was added in Unity 2017.3; lab proxy mesh has baseVertex = 0
            args[4] = 0u;
            _argsBuffer = new ComputeBuffer(1, 5 * sizeof(uint), ComputeBufferType.IndirectArguments);
            _argsBuffer.SetData(args);
        }

        BuildTreeBundleVerificationData();
        BuildVehicleBundleVerificationData();
        try { BuildBuildingBundleVerificationData(); }
        catch (Exception ex)
        {
            _buildingBundleReport = "setup_exception";
            UnityEngine.Debug.LogError("CS1TurboLab building setup: " + ex);
        }
    }

    private void BuildBuildingBundleVerificationData()
    {
        if (_bbIndirectShader == null || !_bbIndirectShader.isSupported || !SystemInfo.supportsInstancing ||
            !SystemInfo.supportsComputeShaders || SystemInfo.graphicsShaderLevel < 45) return;
        if (System.Runtime.InteropServices.Marshal.SizeOf(typeof(BuildingLodInstance)) != 96)
            throw new Exception("BuildingLodInstance must have a 96-byte stride.");

        _bbMesh = BuildBuildingProxyMesh();
        _bbBatch8Mesh = BuildCombinedMesh(_bbMesh, BuildingBatchCap);
        _bbMainTex = new Texture2D(80, 64, TextureFormat.RGBA32, false);
        // ACI/XYS are data, including the neutral 192/255 illumination code.
        _bbXysTex = new Texture2D(80, 64, TextureFormat.RGBA32, false, true);
        _bbAciTex = new Texture2D(80, 64, TextureFormat.RGBA32, false, true);
        Color32[] main = new Color32[80 * 64];
        Color32[] xys = new Color32[80 * 64];
        Color32[] aci = new Color32[80 * 64];
        byte[] illumination = new byte[] { 0, 64, 192, 158, 224 }; // 0, .25, .753, .62, .88
        for (int y = 0; y < 64; y++)
            for (int x = 0; x < 80; x++)
            {
                int idx = y * 80 + x;
                bool window = (x % 16 > 3 && x % 16 < 13 && y % 16 > 3 && y % 16 < 13);
                main[idx] = window ? new Color32(130, 142, 154, 255) : new Color32(210, 205, 190, 255);
                xys[idx] = new Color32(128, 128, window ? (byte)80 : (byte)220, 255);
                aci[idx] = new Color32(0, window ? (byte)255 : (byte)0, window ? illumination[x / 16] : (byte)0, 255);
            }
        _bbMainTex.SetPixels32(main); _bbMainTex.Apply();
        _bbXysTex.SetPixels32(xys); _bbXysTex.Apply();
        _bbAciTex.SetPixels32(aci); _bbAciTex.Apply();
        _bbMainTex.wrapMode = TextureWrapMode.Clamp;
        _bbXysTex.wrapMode = TextureWrapMode.Clamp; _bbXysTex.filterMode = FilterMode.Point;
        _bbAciTex.wrapMode = TextureWrapMode.Clamp; _bbAciTex.filterMode = FilterMode.Point;
        _bbObjectColorTex = new Texture2D(4, 4, TextureFormat.RGBA32, false, false);
        _bbObjectColorTex.filterMode = FilterMode.Point;
        _bbObjectColorTex.wrapMode = TextureWrapMode.Clamp;
        Color[] objectColors = new Color[16];
        for (int i = 0; i < objectColors.Length; i++) objectColors[i] = Color.HSVToRGB(i / 16f, 0.65f, 0.9f);
        _bbObjectColorTex.SetPixels(objectColors); _bbObjectColorTex.Apply();
        // Bind via global texture matching CS1 RenderManager.Awake (must NOT be shadowed by shader Properties).
        Shader.SetGlobalTexture("_ObjectColorMap", _bbObjectColorTex);

        _bbMat = new Material(_bbIndirectShader);
        _bbMat.SetTexture("_MainTex", _bbMainTex);
        _bbMat.SetTexture("_XYSMap", _bbXysTex); _bbMat.SetFloat("_HasXysMap", 1f);
        _bbMat.SetTexture("_ACIMap", _bbAciTex); _bbMat.SetFloat("_HasAciMap", 1f);
        _bbMat.SetFloat("_HasObjectColorMap", 1f);
        _bbMat.SetFloat("_HasBuildingBase", 0f); _bbMat.SetFloat("_HasBuildingGlobals", 0f);
        _bbMat.SetVector("_FloorParams", new Vector4(0f, 2f, 2f, 0f));
        _bbClassicMat = new Material(_matClassic);
        _bbClassicMat.SetTexture("_MainTex", _bbMainTex);
        _bbBatchMat = new Material(_matBatch16);
        _bbBatchMat.SetTexture("_MainTex", _bbMainTex);

        _bbData = new BuildingLodInstance[BuildingTestCount];
        for (int i = 0; i < BuildingTestCount; i++)
        {
            // Elevation exposes the entire skirt above the ground for the stretch comparison.
            Matrix4x4 m = Matrix4x4.TRS(new Vector3((i % 4 - 1.5f) * 6f, 3f, 1f + (i / 4) * 9f), Quaternion.identity, Vector3.one);
            _bbData[i].m0 = m.GetRow(0); _bbData[i].m1 = m.GetRow(1); _bbData[i].m2 = m.GetRow(2);
            _bbData[i].state = new Vector4(i == 6 ? 0.8f : 0f, 0f, i == 7 ? 1f : 0f, 1f + (i % 3));
            _bbData[i].objectIndex = new Vector4(((i % 4) + 0.5f) / 4f, ((i / 4) + 0.5f) / 4f, 1f, i == 7 ? 0f : 1f);
            _bbData[i].color = Vector4.one;
        }
        _bbBuffer = new ComputeBuffer(BuildingTestCount, 96);
        _bbBuffer.SetData(_bbData);
        _bbMat.SetBuffer("_CS1BuildingLodInstances", _bbBuffer);
        _bbArgs = CreateBuildingArgs(BuildingTestCount);

        BuildingLodInstance[] bench = new BuildingLodInstance[BuildingBenchCount];
        _bbBenchMatrices = new Matrix4x4[BuildingBenchCount];
        _bbBenchColors = new Vector4[BuildingBenchCount];
        for (int i = 0; i < BuildingBenchCount; i++)
        {
            Vector3 position = new Vector3((i % 32 - 15.5f) * 5f, 0f, (i / 32 - 10f) * 5f);
            Matrix4x4 m = Matrix4x4.TRS(position, Quaternion.identity, Vector3.one * 0.65f);
            _bbBenchMatrices[i] = m;
            Color c = objectColors[i % 16];
            _bbBenchColors[i] = new Vector4(c.r, c.g, c.b, 1f);
            bench[i].m0 = m.GetRow(0); bench[i].m1 = m.GetRow(1); bench[i].m2 = m.GetRow(2);
            bench[i].state = new Vector4(0f, 0f, 0f, 1f);
            bench[i].objectIndex = new Vector4((i % 4 + 0.5f) / 4f, ((i / 4) % 4 + 0.5f) / 4f, 1f, 1f);
            bench[i].color = _bbBenchColors[i];
        }
        _bbBenchBuffer = new ComputeBuffer(BuildingBenchCount, 96);
        _bbBenchBuffer.SetData(bench);
        _bbBenchArgs = CreateBuildingArgs(BuildingBenchCount);
    }

    private ComputeBuffer CreateBuildingArgs(int count)
    {
        ComputeBuffer args = new ComputeBuffer(1, 5 * sizeof(uint), ComputeBufferType.IndirectArguments);
        args.SetData(new uint[] { (uint)_bbMesh.GetIndexCount(0), (uint)count, (uint)_bbMesh.GetIndexStart(0), 0u, 0u });
        return args;
    }

    private static Mesh BuildBuildingProxyMesh()
    {
        List<Vector3> verts = new List<Vector3>();
        List<Vector3> normals = new List<Vector3>();
        List<Vector4> tangents = new List<Vector4>();
        List<Vector2> uv = new List<Vector2>();
        List<int> triangles = new List<int>();
        Vector3[] corners = new Vector3[] { new Vector3(-2f, 0f, -2f), new Vector3(-2f, 0f, 2f), new Vector3(2f, 0f, 2f), new Vector3(2f, 0f, -2f) };
        Vector3[] faceNormals = new Vector3[] { Vector3.left, Vector3.forward, Vector3.right, Vector3.back };
        Rect atlas = new Rect(0.01f, 0.01f, 0.98f, 0.98f);
        for (int face = 0; face < 4; face++)
        {
            Vector3 a = corners[face], b = corners[(face + 1) % 4];
            AddVehicleQuad(verts, normals, tangents, uv, triangles, a, b, b + Vector3.up * 8f, a + Vector3.up * 8f, faceNormals[face], atlas);
            // InitMeshData convention, top y=0/uv.y=0 and bottom y=-1/uv.y=-.125.
            AddVehicleQuad(verts, normals, tangents, uv, triangles, a - Vector3.up, b - Vector3.up, b, a, faceNormals[face], new Rect(0f, -0.125f, 1f, 0.125f));
        }
        AddVehicleQuad(verts, normals, tangents, uv, triangles, corners[1] + Vector3.up * 8f, corners[2] + Vector3.up * 8f,
            corners[3] + Vector3.up * 8f, corners[0] + Vector3.up * 8f, Vector3.up, atlas);
        Mesh mesh = new Mesh(); mesh.name = "CS1TurboLab_BuildingLodProxy";
        mesh.vertices = verts.ToArray(); mesh.normals = normals.ToArray(); mesh.tangents = tangents.ToArray();
        mesh.uv = uv.ToArray(); mesh.triangles = triangles.ToArray(); mesh.RecalculateBounds();
        return mesh;
    }

    private void BuildVehicleBundleVerificationData()
    {
        if (_vbIndirectShader == null || !_vbIndirectShader.isSupported) return;
        if (!SystemInfo.supportsInstancing || !SystemInfo.supportsComputeShaders || SystemInfo.graphicsShaderLevel < 45) return;

        // Build clean-room vehicle box mesh (+Z front, -Z rear, -X left, +X right) with UV quadrants:
        //   Bottom-left  (u 0..0.5, v 0..0.5): body (ACI: R=255, G=0 full tint, B=128 neutral)
        //   Bottom-right (u 0.5..1, v 0..0.5): glass / roof (ACI: R=255, G=255 untinted, B=128 neutral, XYS.b=32 glossy)
        //   Top-left     (u 0..0.5, v 0.5..1): head/tail/brake lamps (ACI: R=255, G=255, B=255 illum=1.0)
        //   Top-right    (u 0.5..1, v 0.5..1): blinker / siren / train window (ACI: R=255, G=255, B=0 illum=0.0)
        _vbMesh = BuildVehicleProxyMesh();
        _vbBatch16Mesh = BuildCombined16Mesh(_vbMesh);

        _vbMainTex = new Texture2D(64, 64, TextureFormat.RGBA32, true);
        _vbXysTex = new Texture2D(64, 64, TextureFormat.RGBA32, true);
        _vbAciTex = new Texture2D(64, 64, TextureFormat.RGBA32, true);
        Color32[] mPx = new Color32[64 * 64];
        Color32[] xPx = new Color32[64 * 64];
        Color32[] aPx = new Color32[64 * 64];
        for (int y = 0; y < 64; y++)
        {
            for (int x = 0; x < 64; x++)
            {
                bool right = (x >= 32);
                bool top = (y >= 32);
                if (!top && !right)
                {
                    mPx[y * 64 + x] = new Color32(220, 220, 220, 255);
                    xPx[y * 64 + x] = new Color32(128, 128, 192, 255); // semi-matte body (inv spec)
                    aPx[y * 64 + x] = new Color32(255, 0, 128, 255);   // full color mask, neutral illum
                }
                else if (!top && right)
                {
                    mPx[y * 64 + x] = new Color32(55, 65, 78, 255);
                    xPx[y * 64 + x] = new Color32(128, 128, 28, 255);  // glossy glass/roof (inv spec)
                    aPx[y * 64 + x] = new Color32(255, 255, 128, 255); // untinted, neutral illum
                }
                else if (top && !right)
                {
                    mPx[y * 64 + x] = new Color32(235, 232, 220, 255);
                    xPx[y * 64 + x] = new Color32(128, 128, 64, 255);
                    aPx[y * 64 + x] = new Color32(255, 255, 255, 255); // head/tail/brake (illum=1.0)
                }
                else
                {
                    mPx[y * 64 + x] = new Color32(210, 195, 150, 255);
                    xPx[y * 64 + x] = new Color32(128, 128, 64, 255);
                    aPx[y * 64 + x] = new Color32(255, 255, 0, 255);   // blinker / siren / train window (illum=0.0)
                }
            }
        }
        _vbMainTex.SetPixels32(mPx); _vbMainTex.Apply();
        _vbXysTex.SetPixels32(xPx); _vbXysTex.Apply();
        _vbAciTex.SetPixels32(aPx); _vbAciTex.Apply();

        // 12 showcase vehicles: moving head+tail, braking, left blinker, right blinker, siren, parked, inverted (-1,1,-1)
        CS1VehicleLodInstanceData[] vDef = new CS1VehicleLodInstanceData[VehicleTestCount];
        CS1VehicleLodInstanceData[] vTrn = new CS1VehicleLodInstanceData[VehicleTestCount];
        Color[] palette = new Color[]
        {
            new Color(0.85f, 0.20f, 0.18f, 1f),
            new Color(0.16f, 0.48f, 0.86f, 1f),
            new Color(0.95f, 0.78f, 0.18f, 1f),
            new Color(0.22f, 0.72f, 0.36f, 1f),
            new Color(0.92f, 0.92f, 0.94f, 1f),
            new Color(0.55f, 0.25f, 0.75f, 1f)
        };
        for (int i = 0; i < VehicleTestCount; i++)
        {
            int col = i % 4;
            int row = i / 4;
            float px = (col - 1.5f) * 11.5f;
            float pz = (row - 0.5f) * 13.5f;
            float yaw = (row == 0) ? 20f : ((row == 1) ? 160f : 90f);
            bool inverted = (i == 9 || i == 10);
            Vector3 sc = inverted ? new Vector3(-1f, 1f, -1f) : Vector3.one;
            Matrix4x4 m = Matrix4x4.TRS(new Vector3(px, 0f, pz), Quaternion.Euler(0f, yaw, 0f), sc * 2.1f);
            Color cLin = palette[i % palette.Length].linear;

            Vector4 ls;
            float blink = 0f;
            switch (i)
            {
                case 0: ls = new Vector4(5f, 0.5f, 0f, 0f); break;  // driving (head + tail)
                case 1: ls = new Vector4(5f, 5.0f, 0f, 0f); break;  // braking
                case 2: ls = new Vector4(5f, 0.5f, 5f, 0f); break;  // left blinker
                case 3: ls = new Vector4(5f, 0.5f, 0f, 5f); break;  // right blinker
                case 4: ls = new Vector4(5f, 0.5f, 0f, 0f); blink = 10f; break; // emergency siren
                case 5: ls = new Vector4(0f, 0.0f, 0f, 0f); break;  // parked (dark)
                default: ls = inverted ? new Vector4(0.5f, 5f, 0f, 0f) : new Vector4(5f, 0.5f, 0f, 0f); break;
            }
            vDef[i].row0 = m.GetRow(0);
            vDef[i].row1 = m.GetRow(1);
            vDef[i].row2 = m.GetRow(2);
            vDef[i].lightState = ls;
            vDef[i].colorBlink = new Vector4(cLin.r, cLin.g, cLin.b, blink);

            Vector4 tls = inverted ? new Vector4(0f, 5f, 0f, 0f) : new Vector4(5f, 0f, 0f, 0f);
            vTrn[i].row0 = m.GetRow(0);
            vTrn[i].row1 = m.GetRow(1);
            vTrn[i].row2 = m.GetRow(2);
            vTrn[i].lightState = tls;
            vTrn[i].colorBlink = new Vector4(cLin.r, cLin.g, cLin.b, 0f);
        }

        _vbDefaultMat = new Material(_vbIndirectShader);
        _vbDefaultMat.SetTexture("_MainTex", _vbMainTex);
        _vbDefaultMat.SetTexture("_XYSMap", _vbXysTex);
        _vbDefaultMat.SetFloat("_HasXysMap", 1f);
        _vbDefaultMat.SetTexture("_ACIMap", _vbAciTex);
        _vbDefaultMat.SetFloat("_HasAciMap", 1f);
        _vbDefaultMat.SetFloat("_IsTrainShader", 0f);

        _vbTrainMat = new Material(_vbIndirectShader);
        _vbTrainMat.SetTexture("_MainTex", _vbMainTex);
        _vbTrainMat.SetTexture("_XYSMap", _vbXysTex);
        _vbTrainMat.SetFloat("_HasXysMap", 1f);
        _vbTrainMat.SetTexture("_ACIMap", _vbAciTex);
        _vbTrainMat.SetFloat("_HasAciMap", 1f);
        _vbTrainMat.SetFloat("_IsTrainShader", 1f);

        _vbDefaultBuf = new ComputeBuffer(VehicleTestCount, 80);
        _vbDefaultBuf.SetData(vDef);
        _vbDefaultMat.SetBuffer("_CS1VehicleLodInstances", _vbDefaultBuf);
        _vbDefaultArgs = new ComputeBuffer(1, 5 * sizeof(uint), ComputeBufferType.IndirectArguments);
        _vbDefaultArgs.SetData(new uint[] { (uint)_vbMesh.GetIndexCount(0), (uint)VehicleTestCount, (uint)_vbMesh.GetIndexStart(0), 0u, 0u });

        _vbTrainBuf = new ComputeBuffer(VehicleTestCount, 80);
        _vbTrainBuf.SetData(vTrn);
        _vbTrainMat.SetBuffer("_CS1VehicleLodInstances", _vbTrainBuf);
        _vbTrainArgs = new ComputeBuffer(1, 5 * sizeof(uint), ComputeBufferType.IndirectArguments);
        _vbTrainArgs.SetData(new uint[] { (uint)_vbMesh.GetIndexCount(0), (uint)VehicleTestCount, (uint)_vbMesh.GetIndexStart(0), 0u, 0u });

        // 1024-vehicle throughput bench data
        CS1VehicleLodInstanceData[] vBench = new CS1VehicleLodInstanceData[VehicleBenchCount];
        _vbBenchMatrices = new Matrix4x4[VehicleBenchCount];
        _vbBenchColors = new Vector4[VehicleBenchCount];
        _vbBenchPositions = new Vector3[VehicleBenchCount];
        _vbBenchYaws = new float[VehicleBenchCount];
        _vbBenchScales = new float[VehicleBenchCount];
        System.Random vrng = new System.Random(330);
        for (int i = 0; i < VehicleBenchCount; i++)
        {
            int cx = i % 32;
            int cz = i / 32;
            float px = (cx - 15.5f) * 3.8f;
            float pz = (cz - 10.0f) * 3.8f;
            float yaw = (float)(vrng.NextDouble() * Math.PI * 2.0);
            float sc = 0.9f + (float)vrng.NextDouble() * 0.3f;
            Matrix4x4 m = Matrix4x4.TRS(new Vector3(px, 0f, pz), Quaternion.Euler(0f, yaw * Mathf.Rad2Deg, 0f), Vector3.one * sc);
            Color c = Color.HSVToRGB((float)vrng.NextDouble(), 0.65f, 0.9f).linear;
            _vbBenchPositions[i] = new Vector3(px, 0f, pz);
            _vbBenchYaws[i] = yaw;
            _vbBenchScales[i] = sc;
            _vbBenchMatrices[i] = m;
            _vbBenchColors[i] = new Vector4(c.r, c.g, c.b, 0f);
            vBench[i].row0 = m.GetRow(0);
            vBench[i].row1 = m.GetRow(1);
            vBench[i].row2 = m.GetRow(2);
            vBench[i].lightState = new Vector4(5f, (i % 4 == 0) ? 5f : 0.5f, (i % 7 == 0) ? 5f : 0f, 0f);
            vBench[i].colorBlink = _vbBenchColors[i];
        }
        _vbBenchBuf = new ComputeBuffer(VehicleBenchCount, 80);
        _vbBenchBuf.SetData(vBench);
        _vbBenchArgs = new ComputeBuffer(1, 5 * sizeof(uint), ComputeBufferType.IndirectArguments);
        _vbBenchArgs.SetData(new uint[] { (uint)_vbMesh.GetIndexCount(0), (uint)VehicleBenchCount, (uint)_vbMesh.GetIndexStart(0), 0u, 0u });
    }

    private static void AddVehicleQuad(
        List<Vector3> verts, List<Vector3> norms, List<Vector4> tangs, List<Vector2> uvs, List<int> tris,
        Vector3 p0, Vector3 p1, Vector3 p2, Vector3 p3, Vector3 n, Rect uv)
    {
        int b = verts.Count;
        Vector3 t = (p1 - p0).normalized;
        Vector4 tan = new Vector4(t.x, t.y, t.z, 1f);
        verts.Add(p0); verts.Add(p1); verts.Add(p2); verts.Add(p3);
        norms.Add(n); norms.Add(n); norms.Add(n); norms.Add(n);
        tangs.Add(tan); tangs.Add(tan); tangs.Add(tan); tangs.Add(tan);
        uvs.Add(new Vector2(uv.xMin, uv.yMin));
        uvs.Add(new Vector2(uv.xMax, uv.yMin));
        uvs.Add(new Vector2(uv.xMax, uv.yMax));
        uvs.Add(new Vector2(uv.xMin, uv.yMax));
        Vector3 cross = Vector3.Cross(p1 - p0, p2 - p0);
        if (Vector3.Dot(cross, n) >= 0f)
        {
            tris.Add(b); tris.Add(b + 1); tris.Add(b + 2);
            tris.Add(b); tris.Add(b + 2); tris.Add(b + 3);
        }
        else
        {
            tris.Add(b); tris.Add(b + 2); tris.Add(b + 1);
            tris.Add(b); tris.Add(b + 3); tris.Add(b + 2);
        }
    }

    private static Mesh BuildVehicleProxyMesh()
    {
        // Compact 1.8 x 1.5 x 4.4 m box with per-face normals, tangents, and CS1-style UV islands
        List<Vector3> verts = new List<Vector3>();
        List<Vector3> norms = new List<Vector3>();
        List<Vector4> tangs = new List<Vector4>();
        List<Vector2> uvs = new List<Vector2>();
        List<int> tris = new List<int>();

        float hx = 0.9f, hy = 1.5f, hz = 2.2f;
        Rect rBody = new Rect(0.05f, 0.05f, 0.40f, 0.40f);
        Rect rGlass = new Rect(0.55f, 0.05f, 0.40f, 0.40f);
        Rect rHeadTail = new Rect(0.05f, 0.55f, 0.40f, 0.40f);
        Rect rBlinkWin = new Rect(0.55f, 0.55f, 0.40f, 0.40f);

        // Main body faces
        AddVehicleQuad(verts, norms, tangs, uvs, tris, new Vector3(-hx, 0f, hz), new Vector3(hx, 0f, hz), new Vector3(hx, hy, hz), new Vector3(-hx, hy, hz), Vector3.forward, rBody);
        AddVehicleQuad(verts, norms, tangs, uvs, tris, new Vector3(hx, 0f, -hz), new Vector3(-hx, 0f, -hz), new Vector3(-hx, hy, -hz), new Vector3(hx, hy, -hz), Vector3.back, rBody);
        AddVehicleQuad(verts, norms, tangs, uvs, tris, new Vector3(-hx, 0f, -hz), new Vector3(-hx, 0f, hz), new Vector3(-hx, hy, hz), new Vector3(-hx, hy, -hz), Vector3.left, rBody);
        AddVehicleQuad(verts, norms, tangs, uvs, tris, new Vector3(hx, 0f, hz), new Vector3(hx, 0f, -hz), new Vector3(hx, hy, -hz), new Vector3(hx, hy, hz), Vector3.right, rBody);
        AddVehicleQuad(verts, norms, tangs, uvs, tris, new Vector3(-hx, hy, hz), new Vector3(hx, hy, hz), new Vector3(hx, hy, -hz), new Vector3(-hx, hy, -hz), Vector3.up, rGlass);

        // Front headlights (+Z, head/tail UV)
        AddVehicleQuad(verts, norms, tangs, uvs, tris, new Vector3(-0.78f, 0.35f, hz + 0.02f), new Vector3(-0.36f, 0.35f, hz + 0.02f), new Vector3(-0.36f, 0.72f, hz + 0.02f), new Vector3(-0.78f, 0.72f, hz + 0.02f), Vector3.forward, rHeadTail);
        AddVehicleQuad(verts, norms, tangs, uvs, tris, new Vector3(0.36f, 0.35f, hz + 0.02f), new Vector3(0.78f, 0.35f, hz + 0.02f), new Vector3(0.78f, 0.72f, hz + 0.02f), new Vector3(0.36f, 0.72f, hz + 0.02f), Vector3.forward, rHeadTail);
        // Rear taillights / brakelights (-Z, head/tail UV)
        AddVehicleQuad(verts, norms, tangs, uvs, tris, new Vector3(0.36f, 0.35f, -hz - 0.02f), new Vector3(0.78f, 0.35f, -hz - 0.02f), new Vector3(0.78f, 0.72f, -hz - 0.02f), new Vector3(0.36f, 0.72f, -hz - 0.02f), Vector3.back, rHeadTail);
        AddVehicleQuad(verts, norms, tangs, uvs, tris, new Vector3(-0.78f, 0.35f, -hz - 0.02f), new Vector3(-0.36f, 0.35f, -hz - 0.02f), new Vector3(-0.36f, 0.72f, -hz - 0.02f), new Vector3(-0.78f, 0.72f, -hz - 0.02f), Vector3.back, rHeadTail);
        // Left & right side blinkers / train windows (illum=0 UV)
        AddVehicleQuad(verts, norms, tangs, uvs, tris, new Vector3(-hx - 0.02f, 0.85f, -1.5f), new Vector3(-hx - 0.02f, 0.85f, 1.5f), new Vector3(-hx - 0.02f, 1.35f, 1.5f), new Vector3(-hx - 0.02f, 1.35f, -1.5f), Vector3.left, rBlinkWin);
        AddVehicleQuad(verts, norms, tangs, uvs, tris, new Vector3(hx + 0.02f, 0.85f, 1.5f), new Vector3(hx + 0.02f, 0.85f, -1.5f), new Vector3(hx + 0.02f, 1.35f, -1.5f), new Vector3(hx + 0.02f, 1.35f, 1.5f), Vector3.right, rBlinkWin);
        // Roof blinker/siren bar
        AddVehicleQuad(verts, norms, tangs, uvs, tris, new Vector3(-0.65f, hy + 0.02f, 0.25f), new Vector3(0.65f, hy + 0.02f, 0.25f), new Vector3(0.65f, hy + 0.02f, -0.25f), new Vector3(-0.65f, hy + 0.02f, -0.25f), Vector3.up, rBlinkWin);

        Mesh m = new Mesh();
        m.name = "CS1TurboLab_VehicleProxy";
        m.SetVertices(verts);
        m.SetNormals(norms);
        m.SetTangents(tangs);
        m.SetUVs(0, uvs);
        m.SetTriangles(tris, 0);
        m.RecalculateBounds();
        return m;
    }

    private void BuildTreeBundleVerificationData()
    {
        if (_tbNearIndirectShader == null && _tbNearDmiShader == null) return;

        // CS1-style texture pair: _MainTex has alpha=0 everywhere, while _XYCAMap encodes
        // RG=neutral normal (128,128), B=0 (full color tint), A=inverted cutout alpha (0 opaque, 255 discard).
        _tbMainTexAlphaZero = new Texture2D(64, 64, TextureFormat.RGBA32, true);
        _tbXycaTex = new Texture2D(64, 64, TextureFormat.RGBA32, true);
        Color32[] mPx = new Color32[64 * 64];
        Color32[] xPx = new Color32[64 * 64];
        for (int y = 0; y < 64; y++)
        {
            for (int x = 0; x < 64; x++)
            {
                bool checker = ((x / 8) + (y / 8)) % 2 == 0;
                mPx[y * 64 + x] = checker ? new Color32(72, 138, 52, 0) : new Color32(48, 102, 38, 0);
                // Leave small cutout holes to verify inverted alpha clipping works too
                bool cutHole = (x >= 4 && x < 10 && y >= 4 && y < 10);
                xPx[y * 64 + x] = new Color32(128, 128, 0, cutHole ? (byte)255 : (byte)0);
            }
        }
        _tbMainTexAlphaZero.SetPixels32(mPx);
        _tbMainTexAlphaZero.Apply();
        _tbXycaTex.SetPixels32(xPx);
        _tbXycaTex.Apply();

        CS1TreeInstanceData[] tData = new CS1TreeInstanceData[TreeTestCount];
        _tbDmiMatrices = new Matrix4x4[TreeTestCount];
        _tbDmiColors = new Vector4[TreeTestCount];
        _tbDmiObjIdx = new Vector4[TreeTestCount];
        _tbDmiDisableRuined = new float[TreeTestCount];

        int cols = 8;
        for (int i = 0; i < TreeTestCount; i++)
        {
            int cx = i % cols;
            int cz = i / cols;
            float px = (cx - 3.5f) * 6.5f;
            float pz = (cz - 2.0f) * 6.5f;
            float sc = 1.6f + (i % 3) * 0.25f;
            tData[i].posScale = new Vector4(px, 0f, pz, sc);
            tData[i].colorWind = new Vector4(0.95f, 1.0f, 0.90f, 0.15f);
            tData[i].indexRuined = new Vector4(0f, 0f, 0f, 0f);
            _tbDmiMatrices[i] = Matrix4x4.TRS(new Vector3(px, 0f, pz), Quaternion.identity, Vector3.one * sc);
            _tbDmiColors[i] = tData[i].colorWind;
            _tbDmiObjIdx[i] = Vector4.zero;
            _tbDmiDisableRuined[i] = 0f;
        }
        _tbDmiBlock = new MaterialPropertyBlock();
        _tbDmiBlock.SetVectorArray("_Color", _tbDmiColors);
        _tbDmiBlock.SetVectorArray("_ObjectIndex", _tbDmiObjIdx);
        _tbDmiBlock.SetFloatArray("_DisableRuined", _tbDmiDisableRuined);

        if (_tbNearIndirectShader != null && _tbNearIndirectShader.isSupported &&
            SystemInfo.supportsInstancing && SystemInfo.graphicsShaderLevel >= 45)
        {
            _tbNearIndirectMat = new Material(_tbNearIndirectShader);
            _tbNearIndirectMat.SetTexture("_MainTex", _tbMainTexAlphaZero);
            _tbNearIndirectMat.SetTexture("_XYCAMap", _tbXycaTex);
            _tbNearIndirectMat.SetFloat("_HasXycaMap", 1f);
            _tbNearIndirectMat.SetFloat("_Cutoff", 0.5f);
            _tbNearIndirectMat.SetFloat("_Shininess", 0.20f);
            _tbIndirectBuffer = new ComputeBuffer(TreeTestCount, 48);
            _tbIndirectBuffer.SetData(tData);
            _tbNearIndirectMat.SetBuffer("_CS1TreeInstances", _tbIndirectBuffer);
            _tbArgsBuffer = new ComputeBuffer(1, 5 * sizeof(uint), ComputeBufferType.IndirectArguments);
            _tbArgsBuffer.SetData(new uint[] { (uint)_singleMesh.GetIndexCount(0), (uint)TreeTestCount, (uint)_singleMesh.GetIndexStart(0), 0u, 0u });
        }
        if (_tbNearDmiShader != null && _tbNearDmiShader.isSupported && SystemInfo.supportsInstancing)
        {
            _tbNearDmiMat = new Material(_tbNearDmiShader);
            _tbNearDmiMat.enableInstancing = true;
            _tbNearDmiMat.SetTexture("_MainTex", _tbMainTexAlphaZero);
            _tbNearDmiMat.SetTexture("_XYCAMap", _tbXycaTex);
            _tbNearDmiMat.SetFloat("_HasXycaMap", 1f);
            _tbNearDmiMat.SetFloat("_Cutoff", 0.5f);
            _tbNearDmiMat.SetFloat("_Shininess", 0.20f);
        }

        // CS1-exact m_lodMesh1 billboard impostor proxy (4 verts, 6 indices, m_center.y = 3.0f)
        if (_tbLodIndirectShader != null && _tbLodIndirectShader.isSupported &&
            SystemInfo.supportsInstancing && SystemInfo.graphicsShaderLevel >= 45)
        {
            const float centerY = 3.0f;
            const float halfW = 1.8f;
            const float halfH = 3.0f;
            _tbLodMesh = new Mesh();
            _tbLodMesh.name = "CS1TurboLab_LodQuad";
            _tbLodMesh.vertices = new Vector3[]
            {
                new Vector3(-halfW, centerY - halfH, 0f),
                new Vector3( halfW, centerY - halfH, 0f),
                new Vector3(-halfW, centerY + halfH, 0f),
                new Vector3( halfW, centerY + halfH, 0f)
            };
            _tbLodMesh.normals = new Vector3[] { Vector3.zero, Vector3.zero, Vector3.zero, Vector3.zero };
            _tbLodMesh.uv = new Vector2[]
            {
                new Vector2(0.125f, 0.125f),
                new Vector2(0.875f, 0.125f),
                new Vector2(0.125f, 0.875f),
                new Vector2(0.875f, 0.875f)
            };
            _tbLodMesh.uv2 = new Vector2[]
            {
                new Vector2(-halfW, -halfH),
                new Vector2( halfW, -halfH),
                new Vector2(-halfW,  halfH),
                new Vector2( halfW,  halfH)
            };
            _tbLodMesh.triangles = new int[] { 0, 2, 1, 1, 2, 3 };
            _tbLodMesh.RecalculateBounds();

            // Straight-alpha billboard atlas textures matching CS1's TreeManager render textures:
            // Diffuse: RGB tree crown (green) & trunk (brown), A = 255
            // XYCA: RG = neutral normal (128,128), B = 255 foliage / 0 trunk (straight colorMask), A = straight alpha
            // ShadowA: A = straight alpha silhouette
            _tbLodDiffuseTex = new Texture2D(64, 64, TextureFormat.RGBA32, true);
            _tbLodXycaTex = new Texture2D(64, 64, TextureFormat.RGBA32, true);
            _tbLodShadowTex = new Texture2D(64, 64, TextureFormat.RGBA32, true);
            Color32[] ldPx = new Color32[64 * 64];
            Color32[] lxPx = new Color32[64 * 64];
            Color32[] lsPx = new Color32[64 * 64];
            for (int y = 0; y < 64; y++)
            {
                for (int x = 0; x < 64; x++)
                {
                    float nx = (x + 0.5f) / 64f;
                    float ny = (y + 0.5f) / 64f;
                    float dx = (nx - 0.5f) / 0.30f;
                    float dy = (ny - 0.58f) / 0.28f;
                    bool inCrown = (dx * dx + dy * dy) <= 1.0f;
                    bool cutHole = inCrown && (((x - 28) * (x - 28) + (y - 38) * (y - 38)) <= 9);
                    bool inTrunk = (Mathf.Abs(nx - 0.5f) <= 0.055f) && (ny >= 0.125f && ny <= 0.42f);
                    bool opaque = (inCrown && !cutHole) || inTrunk;

                    if (inCrown && !cutHole)
                    {
                        bool light = ((x / 4) + (y / 4)) % 2 == 0;
                        ldPx[y * 64 + x] = light ? new Color32(76, 146, 54, 255) : new Color32(50, 108, 40, 255);
                        lxPx[y * 64 + x] = new Color32(128, 128, 255, 255);
                        lsPx[y * 64 + x] = new Color32(255, 255, 255, 255);
                    }
                    else if (inTrunk)
                    {
                        ldPx[y * 64 + x] = new Color32(98, 70, 48, 255);
                        lxPx[y * 64 + x] = new Color32(128, 128, 0, 255);
                        lsPx[y * 64 + x] = new Color32(255, 255, 255, 255);
                    }
                    else
                    {
                        ldPx[y * 64 + x] = new Color32(0, 0, 0, 0);
                        lxPx[y * 64 + x] = new Color32(128, 128, 0, opaque ? (byte)255 : (byte)0);
                        lsPx[y * 64 + x] = new Color32(0, 0, 0, 0);
                    }
                }
            }
            _tbLodDiffuseTex.SetPixels32(ldPx);
            _tbLodDiffuseTex.Apply();
            _tbLodXycaTex.SetPixels32(lxPx);
            _tbLodXycaTex.Apply();
            _tbLodShadowTex.SetPixels32(lsPx);
            _tbLodShadowTex.Apply();

            CS1TreeInstanceData[] lData = new CS1TreeInstanceData[TreeTestCount];
            for (int i = 0; i < TreeTestCount; i++)
            {
                int cx = i % cols;
                int cz = i / cols;
                float px = (cx - 3.5f) * 6.5f;
                float pz = (cz - 2.0f) * 6.5f;
                float sc = 1.15f + (i % 3) * 0.2f;
                // Match CS1 TreeInstance.RenderInstance LOD Y-offset: pos.y + m_center.y * (scale - 1)
                lData[i].posScale = new Vector4(px, centerY * (sc - 1f), pz, sc);
                lData[i].colorWind = new Vector4(0.95f, 1.0f, 0.90f, 0.15f);
                lData[i].indexRuined = new Vector4(0f, 0f, 0f, 0f);
            }

            _tbLodIndirectMat = new Material(_tbLodIndirectShader);
            _tbLodIndirectMat.SetTexture("_MainTex", _tbLodDiffuseTex);
            _tbLodIndirectMat.SetTexture("_XYCAMap", _tbLodXycaTex);
            _tbLodIndirectMat.SetFloat("_HasXycaMap", 1f);
            _tbLodIndirectMat.SetTexture("_ShadowAMap", _tbLodShadowTex);
            _tbLodIndirectMat.SetFloat("_HasShadowAMap", 1f);
            _tbLodIndirectMat.SetFloat("_Cutoff", 0.5f);
            _tbLodIndirectMat.SetFloat("_Shininess", 0.15f);
            _tbLodIndirectBuffer = new ComputeBuffer(TreeTestCount, 48);
            _tbLodIndirectBuffer.SetData(lData);
            _tbLodIndirectMat.SetBuffer("_CS1TreeInstances", _tbLodIndirectBuffer);
            _tbLodArgsBuffer = new ComputeBuffer(1, 5 * sizeof(uint), ComputeBufferType.IndirectArguments);
            _tbLodArgsBuffer.SetData(new uint[] { (uint)_tbLodMesh.GetIndexCount(0), (uint)TreeTestCount, (uint)_tbLodMesh.GetIndexStart(0), 0u, 0u });
        }
    }

    private System.Collections.IEnumerator RunSuite()
    {
        RenderingPath[] paths = new RenderingPath[] { RenderingPath.DeferredLighting, RenderingPath.Forward };
        for (int p = 0; p < paths.Length; p++)
        {
            RenderingPath rp = paths[p];
            string pathName = rp.ToString();
            _cam.renderingPath = rp;

            Color32[] refPixels = null;
            string[] modes = new string[] { "Classic_DrawMesh", "VanillaStyle_Batch16", "GPU_DrawMeshInstanced", "GPU_DrawMeshInstancedIndirect" };
            for (int m = 0; m < modes.Length; m++)
            {
                string mode = modes[m];
                bool supported = IsModeSupported(m);
                int draws = 0;
                double avgSubmitMs = 0.0;
                double avgTotalMs = 0.0;
                string pngFile = pathName + "_" + mode + ".png";

                if (supported)
                {
                    for (int f = 0; f < WarmupFrames; f++)
                    {
                        draws = SubmitScene(m);
                        _cam.Render();
                    }
                    Stopwatch sw = new Stopwatch();
                    Stopwatch swTotal = new Stopwatch();
                    for (int f = 0; f < MeasureFrames; f++)
                    {
                        swTotal.Start();
                        sw.Start();
                        draws = SubmitScene(m);
                        sw.Stop();
                        _cam.Render();
                        swTotal.Stop();
                    }
                    avgSubmitMs = (sw.ElapsedTicks * 1000.0 / Stopwatch.Frequency) / MeasureFrames;
                    avgTotalMs = (swTotal.ElapsedTicks * 1000.0 / Stopwatch.Frequency) / MeasureFrames;
                    RenderTexture.active = _rt;
                    _readTex.ReadPixels(new Rect(0, 0, ShotSize, ShotSize), 0, 0);
                    _readTex.Apply();
                    RenderTexture.active = null;
                    File.WriteAllBytes(Path.Combine(_outDir, pngFile), _readTex.EncodeToPNG());
                }

                Color32[] curPixels = supported ? _readTex.GetPixels32() : null;
                if (m == 0 && supported) refPixels = curPixels;

                LabCaseResult r = new LabCaseResult();
                r.pathName = pathName;
                r.modeName = mode;
                r.submittedDraws = draws;
                r.avgSubmitMs = avgSubmitMs;
                r.avgTotalMs = avgTotalMs;
                r.shaderSupported = supported;
                r.pngFile = pngFile;

                if (supported && refPixels != null)
                {
                    ComparePixels(refPixels, curPixels, out r.meanAbsDiff, out r.maxChannelDiff, out r.pctWithinTol, out r.litCoveragePct, out r.shadowCoveragePct);
                }
                _results.Add(r);
                yield return null;
            }
        }

        yield return StartCoroutine(RunTreeBundleRenderChecks());
        yield return StartCoroutine(RunVehicleBundleRenderChecks());
        yield return StartCoroutine(RunBuildingBundleRenderChecks());
        WriteJsonReport();
    }

    private void AddBuildingCheck(string name, bool passed, double changedPct)
    {
        BuildingRenderCheck check = new BuildingRenderCheck();
        check.name = name; check.passed = passed; check.changedPct = changedPct;
        _buildingChecks.Add(check);
    }

    private static double BuildingPixelChange(Color32[] a, Color32[] b, bool brighterOnly)
    {
        if (a == null || b == null || a.Length != b.Length) return 0.0;
        int changed = 0;
        for (int i = 0; i < a.Length; i++)
        {
            int dr = b[i].r - a[i].r, dg = b[i].g - a[i].g, db = b[i].b - a[i].b;
            if (brighterOnly ? (dr + dg + db > 24) : (Math.Max(Math.Abs(dr), Math.Max(Math.Abs(dg), Math.Abs(db))) > 8)) changed++;
        }
        return 100.0 * changed / a.Length;
    }

    private void RenderBuildingCheckFrame(int stage)
    {
        // Controls hold camera, lights, material and geometry constant except for the tested input.
        bool nightLighting = (stage == 4 || stage == 5);
        _sun.intensity = nightLighting ? 0.04f : 1.15f;
        RenderSettings.ambientLight = nightLighting ? new Color(0.03f, 0.04f, 0.06f, 1f) : new Color(0.32f, 0.36f, 0.42f, 1f);
        Shader.SetGlobalFloat("_CS1BldNightFactor", stage == 5 ? 1f : 0f);
        _bbMat.SetFloat("_HasObjectColorMap", stage == 3 ? 0f : 1f);
        BuildingLodInstance[] data = (BuildingLodInstance[])_bbData.Clone();
        if (stage == 2)
            for (int i = 0; i < data.Length; i++) data[i].state.w = 1f;
        _bbBuffer.SetData(data);
        _bbMat.SetBuffer("_CS1BuildingLodInstances", _bbBuffer);
        Graphics.DrawMesh(_groundMesh, Matrix4x4.identity, _matGround, 0, _cam, 0, null, ShadowCastingMode.Off, true);
        if (stage == 6)
        {
            // Prove 1 global shared StructuredBuffer + 1 shared ArgsBuffer (argsOffset=0 & 20) + _CS1BldBaseInstance=0 & 4 via MPB
            ComputeBuffer sharedArgs = new ComputeBuffer(2, 5 * sizeof(uint), ComputeBufferType.IndirectArguments);
            uint ic = (uint)_bbMesh.GetIndexCount(0);
            uint isx = (uint)_bbMesh.GetIndexStart(0);
            sharedArgs.SetData(new uint[] { ic, 4u, isx, 0u, 0u, ic, 4u, isx, 0u, 0u });
            Material globalMat = new Material(_bbIndirectShader);
            globalMat.SetTexture("_MainTex", _bbMainTex);
            globalMat.SetTexture("_XYSMap", _bbXysTex); globalMat.SetFloat("_HasXysMap", 1f);
            globalMat.SetTexture("_ACIMap", _bbAciTex); globalMat.SetFloat("_HasAciMap", 1f);
            globalMat.SetFloat("_HasObjectColorMap", 1f);
            globalMat.SetFloat("_HasBuildingBase", 0f); globalMat.SetFloat("_HasBuildingGlobals", 0f);
            globalMat.SetVector("_FloorParams", new Vector4(0f, 2f, 2f, 0f));
            Shader.SetGlobalBuffer("_CS1BuildingLodInstances", _bbBuffer);
            _tmpMpb.Clear();
            _tmpMpb.SetFloat("_CS1BldBaseInstance", 0f);
            Graphics.DrawMeshInstancedIndirect(_bbMesh, 0, globalMat, _bigBounds, sharedArgs, 0, _tmpMpb, ShadowCastingMode.On, true, 0, _cam);
            _tmpMpb.Clear();
            _tmpMpb.SetFloat("_CS1BldBaseInstance", 4f);
            Graphics.DrawMeshInstancedIndirect(_bbMesh, 0, globalMat, _bigBounds, sharedArgs, 20, _tmpMpb, ShadowCastingMode.On, true, 0, _cam);
            _cam.Render();
            RenderTexture.active = _rt;
            _readTex.ReadPixels(new Rect(0, 0, ShotSize, ShotSize), 0, 0); _readTex.Apply();
            RenderTexture.active = null;
            DestroyImmediate(globalMat);
            GL.Flush();
            Shader.SetGlobalBuffer("_CS1BuildingLodInstances", (ComputeBuffer)null);
            sharedArgs.Release();
            return;
        }
        if (stage != 0)
        {
            _tmpMpb.Clear();
            _tmpMpb.SetFloat("_CS1BldBaseInstance", 0f);
            Graphics.DrawMeshInstancedIndirect(_bbMesh, 0, _bbMat, _bigBounds, _bbArgs, 0, _tmpMpb, ShadowCastingMode.On, true, 0, _cam);
        }
        _cam.Render();
        RenderTexture.active = _rt;
        _readTex.ReadPixels(new Rect(0, 0, ShotSize, ShotSize), 0, 0); _readTex.Apply();
        RenderTexture.active = null;
    }

    private System.Collections.IEnumerator RunBuildingBundleRenderChecks()
    {
        AddBuildingCheck("shader_load", _buildingBundleLoadedOk, 0.0);
        bool supported = _bbIndirectShader != null && _bbIndirectShader.isSupported && SystemInfo.supportsInstancing &&
            SystemInfo.supportsComputeShaders && SystemInfo.graphicsShaderLevel >= 45;
        AddBuildingCheck("indirect_support", supported, 0.0);
        bool ready = supported && _bbMat != null && _bbMesh != null && _bbBuffer != null && _bbArgs != null &&
            _bbBenchBuffer != null && _bbBenchArgs != null && _bbBatch8Mesh != null;
        bool savedHdr = _cam.allowHDR;
        RenderingPath savedPath = _cam.renderingPath;
        float savedSun = _sun.intensity;
        Color savedAmbient = RenderSettings.ambientLight;
        Vector3 savedPosition = _cam.transform.position;
        Quaternion savedRotation = _cam.transform.rotation;
        float savedNight = Shader.GetGlobalFloat("_CS1BldNightFactor");
        _cam.transform.position = new Vector3(0f, 22f, -34f);
        _cam.transform.LookAt(new Vector3(0f, 1.2f, 6f));
        _cam.renderingPath = RenderingPath.DeferredLighting;
        _cam.allowHDR = true;
        Color32[][] pixels = new Color32[7][];
        if (ready)
        {
            for (int stage = 0; stage < pixels.Length; stage++)
            {
                for (int frame = 0; frame < 3; frame++)
                {
                    // Yield between submissions so DrawMesh queues cannot leak across controls.
                    try
                    {
                        RenderBuildingCheckFrame(stage);
                        if (frame == 2)
                        {
                            pixels[stage] = _readTex.GetPixels32();
                            if (stage == 1 || stage == 5)
                            {
                                string file = "BuildingBundle_DeferredLightingHDR_" + (stage == 1 ? "Day" : "Night") + ".png";
                                File.WriteAllBytes(Path.Combine(_outDir, file), _readTex.EncodeToPNG());
                            }
                        }
                    }
                    catch (Exception ex)
                    {
                        ready = false;
                        UnityEngine.Debug.LogError("CS1TurboLab building render: " + ex);
                    }
                    yield return null;
                    if (!ready) break;
                }
                if (!ready) break;
            }
        }
        double bufferDiff = BuildingPixelChange(pixels[0], pixels[1], false);
        double skirtDiff = BuildingPixelChange(pixels[1], pixels[2], false);
        double colorDiff = BuildingPixelChange(pixels[1], pixels[3], false);
        // Compare identical night lighting with only the night-factor uniform changed.
        double nightDiff = BuildingPixelChange(pixels[4], pixels[5], true);
        // Shared StructuredBuffer + ArgsBuffer (argsOffset=0 vs 20) + _CS1BldBaseInstance=0 vs 4 must match stage 1!
        double sharedOffsetDiff = BuildingPixelChange(pixels[1], pixels[6], false);
        AddBuildingCheck("structured_buffer_bind", ready && bufferDiff > 0.1, bufferDiff);
        AddBuildingCheck("skirt_stretch", ready && skirtDiff > 0.02, skirtDiff);
        AddBuildingCheck("night_emission", ready && nightDiff > 0.02, nightDiff);
        AddBuildingCheck("object_color_map_lookup", ready && colorDiff > 0.1, colorDiff);
        AddBuildingCheck("shared_buffer_offset", ready && sharedOffsetDiff < 0.05, sharedOffsetDiff);
        _buildingBundleOk = _buildingChecks.Count == 7;
        for (int i = 0; i < _buildingChecks.Count; i++) _buildingBundleOk &= _buildingChecks[i].passed;

        _cam.transform.position = savedPosition; _cam.transform.rotation = savedRotation;
        _cam.allowHDR = false;
        _sun.intensity = savedSun; RenderSettings.ambientLight = savedAmbient;
        Shader.SetGlobalFloat("_CS1BldNightFactor", 0f);
        if (_bbMat != null) _bbMat.SetFloat("_HasObjectColorMap", 0f);
        string[] names = new string[] { "Classic_DrawMesh", "VanillaStyle_Batch8", "BuildingLodIndirect" };
        for (int mode = 0; mode < names.Length; mode++)
        {
            VehicleBenchRow row = new VehicleBenchRow(); row.modeName = names[mode];
            row.supported = ready && _bbClassicMat != null && _bbClassicMat.shader.isSupported &&
                _bbBatchMat != null && _bbBatchMat.shader.isSupported;
            if (row.supported)
            {
                Stopwatch submit = new Stopwatch(), total = new Stopwatch();
                for (int f = 0; f < 90; f++)
                {
                    bool measure = f >= 30;
                    bool frameOk = true;
                    try
                    {
                        if (measure) { total.Start(); submit.Start(); }
                        row.submittedDraws = SubmitBuildingBench(mode);
                        if (measure) submit.Stop();
                        _cam.Render();
                        if (measure) total.Stop();
                    }
                    catch (Exception ex)
                    {
                        submit.Stop(); total.Stop(); frameOk = false; row.supported = false;
                        UnityEngine.Debug.LogError("CS1TurboLab building bench: " + ex);
                    }
                    yield return null;
                    if (!frameOk) break;
                }
                if (row.supported)
                {
                    row.avgSubmitMs = submit.ElapsedTicks * 1000.0 / Stopwatch.Frequency / 60.0;
                    row.avgTotalMs = total.ElapsedTicks * 1000.0 / Stopwatch.Frequency / 60.0;
                }
            }
            _buildingBench.Add(row);
        }

        // Realistic 100-prefab benchmark: 60 small (1..7) + 40 overflow (9..48) = 1,024 buildings.
        if (ready)
        {
            const int prefabCount = 100;
            const int smallCount = 60;
            int[] counts = new int[prefabCount];
            int[] offsets = new int[prefabCount];
            int running = 0;
            for (int p = 0; p < smallCount; p++)
            {
                counts[p] = 1 + (p % 6); // 1..6 (sum = 210)
                offsets[p] = running; running += counts[p];
            }
            int remaining = BuildingBenchCount - running; // 814 across 40 overflow prefabs (~20.3 each)
            int ovBase = remaining / (prefabCount - smallCount);
            int ovRem = remaining % (prefabCount - smallCount);
            for (int p = smallCount; p < prefabCount; p++)
            {
                int idx = p - smallCount;
                counts[p] = ovBase + (idx < ovRem ? 1 : 0);
                offsets[p] = running; running += counts[p];
            }
            uint ic = (uint)_bbMesh.GetIndexCount(0);
            uint isx = (uint)_bbMesh.GetIndexStart(0);
            BuildingLodInstance[] allData = new BuildingLodInstance[running];
            ComputeBuffer[] perBuf = new ComputeBuffer[prefabCount];
            ComputeBuffer[] perArgs = new ComputeBuffer[prefabCount];
            BuildingLodInstance[][] perStage = new BuildingLodInstance[prefabCount][];
            uint[][] perArgsData = new uint[prefabCount][];
            for (int p = 0; p < prefabCount; p++)
            {
                int c = counts[p];
                perStage[p] = new BuildingLodInstance[c];
                for (int k = 0; k < c; k++)
                {
                    int gi = offsets[p] + k;
                    Vector3 pos = new Vector3((gi % 32 - 15.5f) * 5f, 0f, (gi / 32 - 10f) * 5f);
                    Matrix4x4 m = Matrix4x4.TRS(pos, Quaternion.identity, Vector3.one * 0.65f);
                    BuildingLodInstance inst;
                    inst.m0 = m.GetRow(0); inst.m1 = m.GetRow(1); inst.m2 = m.GetRow(2);
                    inst.state = new Vector4(0f, 0f, 0f, 1f);
                    inst.objectIndex = new Vector4((gi % 4 + 0.5f) / 4f, ((gi / 4) % 4 + 0.5f) / 4f, 1f, 1f);
                    inst.color = _bbBenchColors[gi % _bbBenchColors.Length];
                    perStage[p][k] = inst;
                    allData[gi] = inst;
                }
                perBuf[p] = new ComputeBuffer(c, 96);
                perBuf[p].SetData(perStage[p]);
                perArgsData[p] = new uint[] { ic, (uint)c, isx, 0u, 0u };
                perArgs[p] = new ComputeBuffer(1, 5 * sizeof(uint), ComputeBufferType.IndirectArguments);
                perArgs[p].SetData(perArgsData[p]);
            }
            ComputeBuffer sharedInstBuf = new ComputeBuffer(running, 96);
            ComputeBuffer sharedArgsBuf = new ComputeBuffer(prefabCount, 5 * sizeof(uint), ComputeBufferType.IndirectArguments);
            uint[] sharedArgsData = new uint[prefabCount * 5];
            BuildingLodInstance[] ovData = new BuildingLodInstance[running - offsets[smallCount]];
            Array.Copy(allData, offsets[smallCount], ovData, 0, ovData.Length);
            ComputeBuffer sharedOvBuf = new ComputeBuffer(ovData.Length, 96);
            int ovPrefabs = prefabCount - smallCount;
            uint[] ovArgsData = new uint[ovPrefabs * 5];
            for (int p = smallCount; p < prefabCount; p++)
            {
                int b = p - smallCount;
                ovArgsData[b * 5 + 0] = ic; ovArgsData[b * 5 + 1] = (uint)counts[p];
                ovArgsData[b * 5 + 2] = isx; ovArgsData[b * 5 + 3] = 0u; ovArgsData[b * 5 + 4] = 0u;
            }
            Material[] perMats = new Material[prefabCount];
            Material[] sharedMats = new Material[prefabCount];
            for (int p = 0; p < prefabCount; p++)
            {
                perMats[p] = new Material(_bbIndirectShader);
                perMats[p].SetTexture("_MainTex", _bbMainTex);
                perMats[p].SetTexture("_XYSMap", _bbXysTex); perMats[p].SetFloat("_HasXysMap", 1f);
                perMats[p].SetTexture("_ACIMap", _bbAciTex); perMats[p].SetFloat("_HasAciMap", 1f);
                perMats[p].SetFloat("_HasObjectColorMap", 0f);
                perMats[p].SetFloat("_HasBuildingBase", 0f); perMats[p].SetFloat("_HasBuildingGlobals", 0f);
                perMats[p].SetVector("_FloorParams", new Vector4(0f, 2f, 2f, 0f));

                sharedMats[p] = new Material(_bbIndirectShader);
                sharedMats[p].SetTexture("_MainTex", _bbMainTex);
                sharedMats[p].SetTexture("_XYSMap", _bbXysTex); sharedMats[p].SetFloat("_HasXysMap", 1f);
                sharedMats[p].SetTexture("_ACIMap", _bbAciTex); sharedMats[p].SetFloat("_HasAciMap", 1f);
                sharedMats[p].SetFloat("_HasObjectColorMap", 0f);
                sharedMats[p].SetFloat("_HasBuildingBase", 0f); sharedMats[p].SetFloat("_HasBuildingGlobals", 0f);
                sharedMats[p].SetVector("_FloorParams", new Vector4(0f, 2f, 2f, 0f));
            }
            string[] m100Names = new string[] { "Batch8_100Prefabs", "Indirect_PerPrefab100", "Indirect_Shared_OverflowOnly" };
            for (int m100 = 0; m100 < m100Names.Length; m100++)
            {
                VehicleBenchRow row = new VehicleBenchRow(); row.modeName = m100Names[m100]; row.supported = true;
                Stopwatch sub = new Stopwatch(), tot = new Stopwatch();
                int draws = 0;
                for (int f = 0; f < 90; f++)
                {
                    bool measure = f >= 30;
                    if (measure) { tot.Start(); sub.Start(); }
                    Graphics.DrawMesh(_groundMesh, Matrix4x4.identity, _matGround, 0, _cam, 0, null, ShadowCastingMode.Off, true);
                    if (m100 == 0)
                    {
                        draws = 0;
                        for (int p = 0; p < prefabCount; p++)
                        {
                            for (int s = 0; s < counts[p]; s += BuildingBatchCap)
                            {
                                int ch = Math.Min(BuildingBatchCap, counts[p] - s);
                                for (int k = 0; k < BuildingBatchCap; k++)
                                {
                                    int src = offsets[p] + s + (k < ch ? k : 0);
                                    Vector4 pos = _bbBenchMatrices[src].GetColumn(3);
                                    _b16Loc[k] = new Vector4(pos.x, pos.y, pos.z, 0f);
                                    _b16Scl[k] = new Vector4(k < ch ? 0.65f : 0f, 0f, 0f, 0f);
                                    _b16Col[k] = _bbBenchColors[src % _bbBenchColors.Length];
                                }
                                _tmpMpb.Clear();
                                _tmpMpb.SetVectorArray("_BatchLocations", _b16Loc);
                                _tmpMpb.SetVectorArray("_BatchScales", _b16Scl);
                                _tmpMpb.SetVectorArray("_BatchColors", _b16Col);
                                Graphics.DrawMesh(_bbBatch8Mesh, Matrix4x4.identity, _bbBatchMat, 0, _cam, 0, _tmpMpb, ShadowCastingMode.On, true);
                                draws++;
                            }
                        }
                    }
                    else if (m100 == 1)
                    {
                        Shader.SetGlobalBuffer("_CS1BuildingLodInstances", (ComputeBuffer)null);
                        draws = 0;
                        for (int p = 0; p < prefabCount; p++)
                        {
                            perBuf[p].SetData(perStage[p]);
                            perArgs[p].SetData(perArgsData[p]);
                            perMats[p].SetBuffer("_CS1BuildingLodInstances", perBuf[p]);
                            perMats[p].SetFloat("_CS1BldBaseInstance", 0f);
                            Graphics.DrawMeshInstancedIndirect(_bbMesh, 0, perMats[p], _bigBounds, perArgs[p], 0, null, ShadowCastingMode.On, true, 0, _cam);
                            draws++;
                        }
                    }
                    else
                    {
                        draws = 0;
                        // 60 small prefabs stay in vanilla Batch8 (0 GPU upload overhead)
                        for (int p = 0; p < smallCount; p++)
                        {
                            int ch = counts[p];
                            for (int k = 0; k < BuildingBatchCap; k++)
                            {
                                int src = offsets[p] + (k < ch ? k : 0);
                                Vector4 pos = _bbBenchMatrices[src].GetColumn(3);
                                _b16Loc[k] = new Vector4(pos.x, pos.y, pos.z, 0f);
                                _b16Scl[k] = new Vector4(k < ch ? 0.65f : 0f, 0f, 0f, 0f);
                                _b16Col[k] = _bbBenchColors[src % _bbBenchColors.Length];
                            }
                            _tmpMpb.Clear();
                            _tmpMpb.SetVectorArray("_BatchLocations", _b16Loc);
                            _tmpMpb.SetVectorArray("_BatchScales", _b16Scl);
                            _tmpMpb.SetVectorArray("_BatchColors", _b16Col);
                            Graphics.DrawMesh(_bbBatch8Mesh, Matrix4x4.identity, _bbBatchMat, 0, _cam, 0, _tmpMpb, ShadowCastingMode.On, true);
                            draws++;
                        }
                        // 40 overflow prefabs share 1 StructuredBuffer + 1 ArgsBuffer (2 SetData + 1 global bind TOTAL!)
                        sharedOvBuf.SetData(ovData);
                        sharedArgsBuf.SetData(ovArgsData);
                        Shader.SetGlobalBuffer("_CS1BuildingLodInstances", sharedOvBuf);
                        int ovStart = offsets[smallCount];
                        for (int p = smallCount; p < prefabCount; p++)
                        {
                            int b = p - smallCount;
                            sharedMats[p].SetFloat("_CS1BldBaseInstance", (float)(offsets[p] - ovStart));
                            Graphics.DrawMeshInstancedIndirect(_bbMesh, 0, sharedMats[p], _bigBounds, sharedArgsBuf, b * 20, null, ShadowCastingMode.On, true, 0, _cam);
                            draws++;
                        }
                    }
                    if (measure) sub.Stop();
                    _cam.Render();
                    if (measure) tot.Stop();
                    yield return null;
                }
                row.submittedDraws = draws;
                row.avgSubmitMs = sub.ElapsedTicks * 1000.0 / Stopwatch.Frequency / 60.0;
                row.avgTotalMs = tot.ElapsedTicks * 1000.0 / Stopwatch.Frequency / 60.0;
                _buildingBench.Add(row);
            }
            Shader.SetGlobalBuffer("_CS1BuildingLodInstances", (ComputeBuffer)null);
            for (int p = 0; p < prefabCount; p++)
            {
                perMats[p].SetBuffer("_CS1BuildingLodInstances", (ComputeBuffer)null);
                DestroyImmediate(perMats[p]);
                DestroyImmediate(sharedMats[p]);
            }
            GL.Flush();
            for (int p = 0; p < prefabCount; p++) { perBuf[p].Release(); perArgs[p].Release(); }
            sharedInstBuf.Release();
            sharedArgsBuf.Release();
            sharedOvBuf.Release();
        }
        if (_bbMat != null)
        {
            _bbMat.SetFloat("_HasObjectColorMap", 1f);
            _bbMat.SetBuffer("_CS1BuildingLodInstances", _bbBuffer);
        }
        _cam.allowHDR = savedHdr; _cam.renderingPath = savedPath;
        Shader.SetGlobalFloat("_CS1BldNightFactor", savedNight);
    }

    private int SubmitBuildingBench(int mode)
    {
        // Counts exclude the common ground draw. Baselines share mesh/atlas/transforms/colors.
        // They use the lab's existing lighting shaders, so this measures submission throughput.
        Graphics.DrawMesh(_groundMesh, Matrix4x4.identity, _matGround, 0, _cam, 0, null, ShadowCastingMode.Off, true);
        if (mode == 0)
        {
            for (int i = 0; i < BuildingBenchCount; i++)
            {
                _tmpMpb.Clear(); _tmpMpb.SetVector("_Color", _bbBenchColors[i]);
                Graphics.DrawMesh(_bbMesh, _bbBenchMatrices[i], _bbClassicMat, 0, _cam, 0, _tmpMpb, ShadowCastingMode.On, true);
            }
            return BuildingBenchCount;
        }
        if (mode == 1)
        {
            for (int start = 0; start < BuildingBenchCount; start += BuildingBatchCap)
            {
                for (int k = 0; k < BuildingBatchCap; k++)
                {
                    Vector4 position = _bbBenchMatrices[start + k].GetColumn(3);
                    _b16Loc[k] = new Vector4(position.x, position.y, position.z, 0f);
                    _b16Scl[k] = new Vector4(0.65f, 0f, 0f, 0f); _b16Col[k] = _bbBenchColors[start + k];
                }
                _tmpMpb.Clear(); _tmpMpb.SetVectorArray("_BatchLocations", _b16Loc);
                _tmpMpb.SetVectorArray("_BatchScales", _b16Scl); _tmpMpb.SetVectorArray("_BatchColors", _b16Col);
                Graphics.DrawMesh(_bbBatch8Mesh, Matrix4x4.identity, _bbBatchMat, 0, _cam, 0, _tmpMpb, ShadowCastingMode.On, true);
            }
            return BuildingBenchCount / BuildingBatchCap;
        }
        _bbMat.SetBuffer("_CS1BuildingLodInstances", _bbBenchBuffer);
        Graphics.DrawMeshInstancedIndirect(_bbMesh, 0, _bbMat, _bigBounds, _bbBenchArgs, 0, null, ShadowCastingMode.On, true, 0, _cam);
        return 1;
    }

    private System.Collections.IEnumerator RunVehicleBundleRenderChecks()
    {
        bool savedHdr = _cam.allowHDR;
        float savedSunInt = _sun.intensity;
        Color savedAmb = RenderSettings.ambientLight;
        Vector3 savedPos = _cam.transform.position;
        Quaternion savedRot = _cam.transform.rotation;

        // Showcase vehicles facing camera (-Z) so headlights, brakelights, blinkers, siren, parked & train windows are all clearly visible
        _cam.transform.position = new Vector3(0f, 22f, -34f);
        _cam.transform.LookAt(new Vector3(0f, 1.2f, 6f));

        string[] cfgNames = new string[]
        {
            "DeferredLighting_Day",
            "DeferredLightingHDR_Day",
            "DeferredLightingHDR_Night",
            "DeferredShading_Day",
            "Forward_Day"
        };
        RenderingPath[] cfgPaths = new RenderingPath[]
        {
            RenderingPath.DeferredLighting,
            RenderingPath.DeferredLighting,
            RenderingPath.DeferredLighting,
            RenderingPath.DeferredShading,
            RenderingPath.Forward
        };
        bool[] cfgHdr = new bool[] { false, true, true, false, false };
        float[] cfgSun = new float[] { 1.15f, 1.15f, 0.04f, 1.15f, 1.15f };
        float[] cfgNight = new float[] { 0.0f, 0.0f, 1.0f, 0.0f, 0.0f };
        Color[] cfgAmb = new Color[]
        {
            savedAmb,
            new Color(0.32f, 0.36f, 0.42f, 1f),
            new Color(0.03f, 0.04f, 0.06f, 1f),
            savedAmb,
            savedAmb
        };

        for (int p = 0; p < cfgNames.Length; p++)
        {
            string pathName = cfgNames[p];
            _cam.renderingPath = cfgPaths[p];
            _cam.allowHDR = cfgHdr[p];
            _sun.intensity = cfgSun[p];
            RenderSettings.ambientLight = cfgAmb[p];
            Shader.SetGlobalFloat("_CS1VehNightFactor", cfgNight[p]);

            for (int f = 0; f < 3; f++)
            {
                Graphics.DrawMesh(_groundMesh, Matrix4x4.identity, _matGround, 0, _cam, 0, null, ShadowCastingMode.Off, true);
                _cam.Render();
            }
            RenderTexture.active = _rt;
            _readTex.ReadPixels(new Rect(0, 0, ShotSize, ShotSize), 0, 0);
            _readTex.Apply();
            RenderTexture.active = null;
            Color32[] groundPx = _readTex.GetPixels32();

            for (int mIdx = 0; mIdx < 2; mIdx++)
            {
                string modeName = (mIdx == 0) ? "VehicleDefault" : "VehicleTrain";
                Material mat = (mIdx == 0) ? _vbDefaultMat : _vbTrainMat;
                ComputeBuffer buf = (mIdx == 0) ? _vbDefaultBuf : _vbTrainBuf;
                ComputeBuffer argsBuf = (mIdx == 0) ? _vbDefaultArgs : _vbTrainArgs;
                bool sup = (mat != null && _vbMesh != null && buf != null && argsBuf != null);
                string pngFile = "VehicleBundle_" + pathName + "_" + modeName + ".png";
                VehicleRenderCheck chk = new VehicleRenderCheck();
                chk.pathName = pathName;
                chk.modeName = modeName;
                chk.supported = sup;
                chk.pngFile = pngFile;

                if (sup)
                {
                    for (int f = 0; f < 3; f++)
                    {
                        Graphics.DrawMesh(_groundMesh, Matrix4x4.identity, _matGround, 0, _cam, 0, null, ShadowCastingMode.Off, true);
                        mat.SetBuffer("_CS1VehicleLodInstances", buf);
                        Graphics.DrawMeshInstancedIndirect(_vbMesh, 0, mat, _bigBounds, argsBuf, 0, null, ShadowCastingMode.On, true, 0, _cam);
                        _cam.Render();
                    }
                    RenderTexture.active = _rt;
                    _readTex.ReadPixels(new Rect(0, 0, ShotSize, ShotSize), 0, 0);
                    _readTex.Apply();
                    RenderTexture.active = null;
                    File.WriteAllBytes(Path.Combine(_outDir, pngFile), _readTex.EncodeToPNG());

                    Color32[] curPx = _readTex.GetPixels32();
                    int changed = 0, darkened = 0, bright = 0, vPxCnt = 0;
                    double sumR = 0.0, sumG = 0.0, sumB = 0.0;
                    for (int i = 0; i < groundPx.Length; i++)
                    {
                        int dr = Math.Abs(curPx[i].r - groundPx[i].r);
                        int dg = Math.Abs(curPx[i].g - groundPx[i].g);
                        int db = Math.Abs(curPx[i].b - groundPx[i].b);
                        int maxD = Math.Max(dr, Math.Max(dg, db));
                        int lumG = (groundPx[i].r + groundPx[i].g + groundPx[i].b) / 3;
                        int lumC = (curPx[i].r + curPx[i].g + curPx[i].b) / 3;
                        bool isDarkShadow = (lumG - lumC) > 10 && curPx[i].r <= groundPx[i].r && curPx[i].b <= groundPx[i].b;
                        if (maxD > 8)
                        {
                            changed++;
                            if (!isDarkShadow)
                            {
                                sumR += curPx[i].r; sumG += curPx[i].g; sumB += curPx[i].b;
                                vPxCnt++;
                                if (lumC >= 180) bright++;
                            }
                        }
                        if (isDarkShadow) darkened++;
                    }
                    chk.visibleDiffPct = 100.0 * changed / groundPx.Length;
                    chk.shadowDiffPct = 100.0 * darkened / groundPx.Length;
                    chk.brightPxPct = 100.0 * bright / groundPx.Length;
                    if (vPxCnt > 0)
                    {
                        chk.avgVehR = sumR / vPxCnt;
                        chk.avgVehG = sumG / vPxCnt;
                        chk.avgVehB = sumB / vPxCnt;
                        chk.avgVehLum = (chk.avgVehR + chk.avgVehG + chk.avgVehB) / 3.0;
                    }
                    UnityEngine.Debug.Log(string.Format(CultureInfo.InvariantCulture,
                        "CS1TurboLab VehicleBundle {0} {1}: visible={2:F2}% shadow={3:F2}% bright={4:F2}% rgb=({5:F1},{6:F1},{7:F1}) lum={8:F1}",
                        pathName, modeName, chk.visibleDiffPct, chk.shadowDiffPct, chk.brightPxPct, chk.avgVehR, chk.avgVehG, chk.avgVehB, chk.avgVehLum));
                }
                _vehicleChecks.Add(chk);
                yield return null;
            }
        }

        // Synthetic 1024-vehicle throughput bench (DeferredLighting)
        _cam.transform.position = savedPos;
        _cam.transform.rotation = savedRot;
        _cam.renderingPath = RenderingPath.DeferredLighting;
        _cam.allowHDR = false;
        _sun.intensity = savedSunInt;
        RenderSettings.ambientLight = savedAmb;
        Shader.SetGlobalFloat("_CS1VehNightFactor", 0.0f);

        if (_vbDefaultMat != null && _vbMesh != null && _vbBatch16Mesh != null && _vbBenchBuf != null && _vbBenchArgs != null)
        {
            string[] bModes = new string[] { "Classic_DrawMesh", "VanillaStyle_Batch16", "VehicleLodIndirect" };
            for (int bm = 0; bm < bModes.Length; bm++)
            {
                int draws = 0;
                for (int f = 0; f < 30; f++) { draws = SubmitVehicleBench(bm); _cam.Render(); }
                Stopwatch swSub = new Stopwatch();
                Stopwatch swTot = new Stopwatch();
                for (int f = 0; f < 60; f++)
                {
                    swTot.Start(); swSub.Start();
                    draws = SubmitVehicleBench(bm);
                    swSub.Stop();
                    _cam.Render();
                    swTot.Stop();
                }
                VehicleBenchRow row = new VehicleBenchRow();
                row.modeName = bModes[bm];
                row.supported = true;
                row.submittedDraws = draws;
                row.avgSubmitMs = (swSub.ElapsedTicks * 1000.0 / Stopwatch.Frequency) / 60.0;
                row.avgTotalMs = (swTot.ElapsedTicks * 1000.0 / Stopwatch.Frequency) / 60.0;
                _vehicleBench.Add(row);
                yield return null;
            }
        }
    }

    private int SubmitVehicleBench(int mode)
    {
        int draws = 0;
        Graphics.DrawMesh(_groundMesh, Matrix4x4.identity, _matGround, 0, _cam, 0, null, ShadowCastingMode.Off, true);
        draws++;
        if (mode == 0)
        {
            for (int i = 0; i < VehicleBenchCount; i++)
            {
                _tmpMpb.Clear();
                _tmpMpb.SetVector("_Color", _vbBenchColors[i]);
                Graphics.DrawMesh(_vbMesh, _vbBenchMatrices[i], _matClassic, 0, _cam, 0, _tmpMpb, ShadowCastingMode.On, true);
                draws++;
            }
        }
        else if (mode == 1)
        {
            for (int baseIdx = 0; baseIdx < VehicleBenchCount; baseIdx += BatchCap16)
            {
                for (int k = 0; k < BatchCap16; k++)
                {
                    int idx = baseIdx + k;
                    _b16Loc[k] = new Vector4(_vbBenchPositions[idx].x, _vbBenchPositions[idx].y, _vbBenchPositions[idx].z, _vbBenchYaws[idx]);
                    _b16Scl[k] = new Vector4(_vbBenchScales[idx], 0f, 0f, 0f);
                    _b16Col[k] = _vbBenchColors[idx];
                }
                _tmpMpb.Clear();
                _tmpMpb.SetVectorArray("_BatchLocations", _b16Loc);
                _tmpMpb.SetVectorArray("_BatchScales", _b16Scl);
                _tmpMpb.SetVectorArray("_BatchColors", _b16Col);
                Graphics.DrawMesh(_vbBatch16Mesh, Matrix4x4.identity, _matBatch16, 0, _cam, 0, _tmpMpb, ShadowCastingMode.On, true);
                draws++;
            }
        }
        else
        {
            _vbDefaultMat.SetBuffer("_CS1VehicleLodInstances", _vbBenchBuf);
            Graphics.DrawMeshInstancedIndirect(_vbMesh, 0, _vbDefaultMat, _bigBounds, _vbBenchArgs, 0, null, ShadowCastingMode.On, true, 0, _cam);
            draws++;
        }
        return draws;
    }

    private System.Collections.IEnumerator RunTreeBundleRenderChecks()
    {
        bool savedHdr = _cam.allowHDR;
        float savedSunInt = _sun.intensity;
        Color savedAmb = RenderSettings.ambientLight;

        string[] cfgNames = new string[]
        {
            "DeferredLighting",
            "DeferredShading",
            "Forward",
            "DeferredLightingHDR_Day",
            "DeferredLightingHDR_Night"
        };
        RenderingPath[] cfgPaths = new RenderingPath[]
        {
            RenderingPath.DeferredLighting,
            RenderingPath.DeferredShading,
            RenderingPath.Forward,
            RenderingPath.DeferredLighting,
            RenderingPath.DeferredLighting
        };
        bool[] cfgHdr = new bool[] { false, false, false, true, true };
        float[] cfgSun = new float[] { 1.15f, 1.15f, 1.15f, 1.15f, 0.04f };
        Color[] cfgAmb = new Color[]
        {
            savedAmb, savedAmb, savedAmb,
            new Color(0.32f, 0.36f, 0.42f, 1f),
            new Color(0.03f, 0.04f, 0.06f, 1f)
        };

        for (int p = 0; p < cfgNames.Length; p++)
        {
            string pathName = cfgNames[p];
            _cam.renderingPath = cfgPaths[p];
            _cam.allowHDR = cfgHdr[p];
            _sun.intensity = cfgSun[p];
            RenderSettings.ambientLight = cfgAmb[p];

            // Ground-only reference (submit & render in SAME frame for camera=_cam; matching RunSuite)
            for (int f = 0; f < 3; f++)
            {
                Graphics.DrawMesh(_groundMesh, Matrix4x4.identity, _matGround, 0, _cam, 0, null, ShadowCastingMode.Off, true);
                _cam.Render();
            }
            RenderTexture.active = _rt;
            _readTex.ReadPixels(new Rect(0, 0, ShotSize, ShotSize), 0, 0);
            _readTex.Apply();
            RenderTexture.active = null;
            Color32[] groundPx = _readTex.GetPixels32();

            for (int mode = 0; mode < 3; mode++)
            {
                string modeName = (mode == 0) ? "TreeNearIndirect" : ((mode == 1) ? "TreeNearDMI" : "TreeLodIndirect");
                bool sup = (mode == 0)
                    ? (_tbNearIndirectMat != null && _tbIndirectBuffer != null && _tbArgsBuffer != null)
                    : ((mode == 1)
                        ? (_tbNearDmiMat != null && _tbDmiMatrices != null)
                        : (_tbLodIndirectMat != null && _tbLodMesh != null && _tbLodIndirectBuffer != null && _tbLodArgsBuffer != null));
                string pngFile = "TreeBundle_" + pathName + "_" + modeName + ".png";
                TreeRenderCheck chk = new TreeRenderCheck();
                chk.pathName = pathName;
                chk.modeName = modeName;
                chk.supported = sup;
                chk.pngFile = pngFile;

                if (sup)
                {
                    for (int f = 0; f < 3; f++)
                    {
                        Graphics.DrawMesh(_groundMesh, Matrix4x4.identity, _matGround, 0, _cam, 0, null, ShadowCastingMode.Off, true);
                        if (mode == 0)
                        {
                            _tbNearIndirectMat.SetBuffer("_CS1TreeInstances", _tbIndirectBuffer);
                            Graphics.DrawMeshInstancedIndirect(_singleMesh, 0, _tbNearIndirectMat, _bigBounds, _tbArgsBuffer, 0, null, ShadowCastingMode.On, true, 0, _cam);
                        }
                        else if (mode == 1)
                        {
                            Graphics.DrawMeshInstanced(_singleMesh, 0, _tbNearDmiMat, _tbDmiMatrices, TreeTestCount, _tbDmiBlock, ShadowCastingMode.On, true, 0, _cam);
                        }
                        else
                        {
                            _tbLodIndirectMat.SetBuffer("_CS1TreeInstances", _tbLodIndirectBuffer);
                            Graphics.DrawMeshInstancedIndirect(_tbLodMesh, 0, _tbLodIndirectMat, _bigBounds, _tbLodArgsBuffer, 0, null, ShadowCastingMode.On, true, 0, _cam);
                        }
                        _cam.Render();
                    }
                    RenderTexture.active = _rt;
                    _readTex.ReadPixels(new Rect(0, 0, ShotSize, ShotSize), 0, 0);
                    _readTex.Apply();
                    RenderTexture.active = null;
                    File.WriteAllBytes(Path.Combine(_outDir, pngFile), _readTex.EncodeToPNG());

                    Color32[] curPx = _readTex.GetPixels32();
                    int changed = 0;
                    int darkened = 0;
                    double sumR = 0.0, sumG = 0.0, sumB = 0.0;
                    int treePxCnt = 0;
                    for (int i = 0; i < groundPx.Length; i++)
                    {
                        int dr = Math.Abs(curPx[i].r - groundPx[i].r);
                        int dg = Math.Abs(curPx[i].g - groundPx[i].g);
                        int db = Math.Abs(curPx[i].b - groundPx[i].b);
                        int maxD = Math.Max(dr, Math.Max(dg, db));
                        int lumG = (groundPx[i].r + groundPx[i].g + groundPx[i].b) / 3;
                        int lumC = (curPx[i].r + curPx[i].g + curPx[i].b) / 3;
                        bool isDarkShadow = (lumG - lumC) > 10 && curPx[i].g <= curPx[i].r + 12;
                        if (maxD > 8)
                        {
                            changed++;
                            if (!isDarkShadow)
                            {
                                sumR += curPx[i].r;
                                sumG += curPx[i].g;
                                sumB += curPx[i].b;
                                treePxCnt++;
                            }
                        }
                        if (isDarkShadow) darkened++;
                    }
                    chk.visibleDiffPct = 100.0 * changed / groundPx.Length;
                    chk.shadowDiffPct = 100.0 * darkened / groundPx.Length;
                    if (treePxCnt > 0)
                    {
                        chk.avgTreeR = sumR / treePxCnt;
                        chk.avgTreeG = sumG / treePxCnt;
                        chk.avgTreeB = sumB / treePxCnt;
                        chk.avgTreeLum = (chk.avgTreeR + chk.avgTreeG + chk.avgTreeB) / 3.0;
                    }
                    UnityEngine.Debug.Log(string.Format(CultureInfo.InvariantCulture,
                        "CS1TurboLab TreeBundle {0} {1}: visible={2:F2}% shadow={3:F2}% treeRGB=({4:F1},{5:F1},{6:F1}) lum={7:F1}",
                        pathName, modeName, chk.visibleDiffPct, chk.shadowDiffPct, chk.avgTreeR, chk.avgTreeG, chk.avgTreeB, chk.avgTreeLum));
                }
                _treeChecks.Add(chk);
                yield return null;
            }
        }

        _cam.allowHDR = savedHdr;
        _sun.intensity = savedSunInt;
        RenderSettings.ambientLight = savedAmb;
    }

    private bool IsModeSupported(int mode)
    {
        if (mode == 0) return _matClassic.shader.isSupported;
        if (mode == 1) return _matBatch16.shader.isSupported;
        if (mode == 2) return SystemInfo.supportsInstancing && _matInstanced.shader.isSupported;
        if (mode == 3) return SystemInfo.supportsInstancing && _indirectBuffer != null && _argsBuffer != null && _matIndirect.shader.isSupported;
        return false;
    }

    private int SubmitScene(int mode)
    {
        int draws = 0;
        // Ground plane (control)
        Graphics.DrawMesh(_groundMesh, Matrix4x4.identity, _matGround, 0, _cam, 0, null, ShadowCastingMode.Off, true);
        draws++;

        if (mode == 0)
        {
            for (int i = 0; i < TotalInstances; i++)
            {
                _tmpMpb.Clear();
                _tmpMpb.SetVector("_Color", _colors[i]);
                Graphics.DrawMesh(_singleMesh, _matrices[i], _matClassic, 0, _cam, 0, _tmpMpb, ShadowCastingMode.On, true);
                draws++;
            }
        }
        else if (mode == 1)
        {
            for (int baseIdx = 0; baseIdx < TotalInstances; baseIdx += BatchCap16)
            {
                for (int k = 0; k < BatchCap16; k++)
                {
                    int idx = baseIdx + k;
                    _b16Loc[k] = new Vector4(_positions[idx].x, _positions[idx].y, _positions[idx].z, _yaws[idx]);
                    _b16Scl[k] = new Vector4(_scales[idx], 0f, 0f, 0f);
                    _b16Col[k] = _colors[idx];
                }
                _tmpMpb.Clear();
                _tmpMpb.SetVectorArray("_BatchLocations", _b16Loc);
                _tmpMpb.SetVectorArray("_BatchScales", _b16Scl);
                _tmpMpb.SetVectorArray("_BatchColors", _b16Col);
                Graphics.DrawMesh(_batch16Mesh, Matrix4x4.identity, _matBatch16, 0, _cam, 0, _tmpMpb, ShadowCastingMode.On, true);
                draws++;
            }
        }
        else if (mode == 2)
        {
            for (int b = 0; b < _dmiMatrices.Length; b++)
            {
                Graphics.DrawMeshInstanced(_singleMesh, 0, _matInstanced, _dmiMatrices[b], _dmiMatrices[b].Length, _dmiBlocks[b], ShadowCastingMode.On, true, 0, _cam);
                draws++;
            }
        }
        else if (mode == 3)
        {
            Graphics.DrawMeshInstancedIndirect(_singleMesh, 0, _matIndirect, _bigBounds, _argsBuffer, 0, null, ShadowCastingMode.On, true, 0, _cam);
            draws++;
        }
        return draws;
    }

    private static void ComparePixels(Color32[] refPx, Color32[] curPx, out double meanAbs, out int maxDiff, out double pctWithin, out double litPct, out double shadowPct)
    {
        double sum = 0.0;
        int maxD = 0;
        int within = 0;
        int lit = 0;
        int shadow = 0;
        int n = refPx.Length;
        for (int i = 0; i < n; i++)
        {
            int dr = Math.Abs(refPx[i].r - curPx[i].r);
            int dg = Math.Abs(refPx[i].g - curPx[i].g);
            int db = Math.Abs(refPx[i].b - curPx[i].b);
            int d = Math.Max(dr, Math.Max(dg, db));
            sum += (dr + dg + db) / 3.0;
            if (d > maxD) maxD = d;
            if (d <= 6) within++;

            int lum = (curPx[i].r + curPx[i].g + curPx[i].b) / 3;
            if (lum > 115) lit++;
            if (lum < 48) shadow++;
        }
        meanAbs = sum / n;
        maxDiff = maxD;
        pctWithin = 100.0 * within / n;
        litPct = 100.0 * lit / n;
        shadowPct = 100.0 * shadow / n;
    }

    private void WriteJsonReport()
    {
        CultureInfo ci = CultureInfo.InvariantCulture;
        StringBuilder sb = new StringBuilder(4096);
        sb.AppendLine("{");
        sb.AppendLine("  \"gpu_name\": \"" + SystemInfo.graphicsDeviceName.Replace("\"", "'") + "\",");
        sb.AppendLine("  \"gpu_api\": \"" + SystemInfo.graphicsDeviceType + "\",");
        sb.AppendLine("  \"gpu_shader_level\": " + SystemInfo.graphicsShaderLevel + ",");
        sb.AppendLine("  \"gpu_vram_mb\": " + SystemInfo.graphicsMemorySize + ",");
        sb.AppendLine("  \"unity_version\": \"" + Application.unityVersion + "\",");
        sb.AppendLine("  \"dmi_shader_array_cap\": 500,");
        sb.AppendLine("  \"supports_instancing\": " + SystemInfo.supportsInstancing.ToString().ToLower() + ",");
        sb.AppendLine("  \"supports_compute\": " + SystemInfo.supportsComputeShaders.ToString().ToLower() + ",");
        sb.AppendLine("  \"instances\": " + TotalInstances + ",");
        sb.AppendLine("  \"asset_bundle_check\": \"" + _bundleReport + "\",");
        sb.AppendLine("  \"asset_bundle_ok\": " + _bundleLoadedOk.ToString().ToLower() + ",");
        sb.AppendLine("  \"tree_bundle_check\": \"" + _treeBundleReport + "\",");
        sb.AppendLine("  \"tree_bundle_ok\": " + _treeBundleLoadedOk.ToString().ToLower() + ",");
        sb.AppendLine("  \"vehicle_bundle_check\": \"" + _vehicleBundleReport + "\",");
        sb.AppendLine("  \"vehicle_bundle_ok\": " + _vehicleBundleLoadedOk.ToString().ToLower() + ",");
        sb.AppendLine("  \"building_bundle_check\": \"" + _buildingBundleReport + "\",");
        sb.AppendLine("  \"building_bundle_ok\": " + _buildingBundleOk.ToString().ToLower() + ",");
        sb.AppendLine("  \"disclaimer\": \"Isolated synthetic scene only; does NOT prove in-game CS1 FPS gains.\",");
        sb.AppendLine("  \"results\": [");
        for (int i = 0; i < _results.Count; i++)
        {
            LabCaseResult r = _results[i];
            string comma = (i < _results.Count - 1) ? "," : "";
            sb.AppendLine(string.Format(ci,
                "    {{\"path\":\"{0}\",\"mode\":\"{1}\",\"supported\":{2},\"submitted_draws\":{3},\"avg_submit_ms\":{4:F4},\"avg_total_ms\":{5:F4},\"mean_abs_diff\":{6:F3},\"max_channel_diff\":{7},\"pct_within_tol6\":{8:F2},\"lit_pct\":{9:F2},\"shadow_pct\":{10:F2},\"png\":\"{11}\"}}{12}",
                r.pathName, r.modeName, r.shaderSupported.ToString().ToLower(), r.submittedDraws,
                r.avgSubmitMs, r.avgTotalMs, r.meanAbsDiff, r.maxChannelDiff, r.pctWithinTol, r.litCoveragePct, r.shadowCoveragePct,
                r.pngFile, comma));
        }
        sb.AppendLine("  ]");
        sb.AppendLine(",");
        sb.AppendLine("  \"tree_bundle_render_checks\": [");
        for (int i = 0; i < _treeChecks.Count; i++)
        {
            TreeRenderCheck c = _treeChecks[i];
            string comma = (i < _treeChecks.Count - 1) ? "," : "";
            sb.AppendLine(string.Format(ci,
                "    {{\"path\":\"{0}\",\"mode\":\"{1}\",\"supported\":{2},\"visible_diff_pct\":{3:F2},\"shadow_diff_pct\":{4:F2},\"avg_tree_lum\":{5:F1},\"avg_tree_r\":{6:F1},\"avg_tree_g\":{7:F1},\"avg_tree_b\":{8:F1},\"png\":\"{9}\"}}{10}",
                c.pathName, c.modeName, c.supported.ToString().ToLower(), c.visibleDiffPct, c.shadowDiffPct,
                c.avgTreeLum, c.avgTreeR, c.avgTreeG, c.avgTreeB, c.pngFile, comma));
        }
        sb.AppendLine("  ],");
        sb.AppendLine("  \"vehicle_checks\": [");
        for (int i = 0; i < _vehicleChecks.Count; i++)
        {
            VehicleRenderCheck c = _vehicleChecks[i];
            string comma = (i < _vehicleChecks.Count - 1) ? "," : "";
            sb.AppendLine(string.Format(ci,
                "    {{\"path\":\"{0}\",\"mode\":\"{1}\",\"supported\":{2},\"visible_diff_pct\":{3:F2},\"shadow_diff_pct\":{4:F2},\"bright_pct\":{5:F2},\"avg_veh_lum\":{6:F1},\"avg_veh_r\":{7:F1},\"avg_veh_g\":{8:F1},\"avg_veh_b\":{9:F1},\"png\":\"{10}\"}}{11}",
                c.pathName, c.modeName, c.supported.ToString().ToLower(), c.visibleDiffPct, c.shadowDiffPct, c.brightPxPct,
                c.avgVehLum, c.avgVehR, c.avgVehG, c.avgVehB, c.pngFile, comma));
        }
        sb.AppendLine("  ],");
        sb.AppendLine("  \"vehicle_bench\": [");
        for (int i = 0; i < _vehicleBench.Count; i++)
        {
            VehicleBenchRow r = _vehicleBench[i];
            string comma = (i < _vehicleBench.Count - 1) ? "," : "";
            sb.AppendLine(string.Format(ci,
                "    {{\"mode\":\"{0}\",\"supported\":{1},\"submitted_draws\":{2},\"avg_submit_ms\":{3:F4},\"avg_total_ms\":{4:F4}}}{5}",
                r.modeName, r.supported.ToString().ToLower(), r.submittedDraws, r.avgSubmitMs, r.avgTotalMs, comma));
        }
        sb.AppendLine("  ],");
        sb.AppendLine("  \"building_checks\": [");
        for (int i = 0; i < _buildingChecks.Count; i++)
        {
            BuildingRenderCheck c = _buildingChecks[i];
            string comma = (i < _buildingChecks.Count - 1) ? "," : "";
            sb.AppendLine(string.Format(ci,
                "    {{\"name\":\"{0}\",\"supported\":{1},\"changed_pct\":{2:F4}}}{3}",
                c.name, c.passed.ToString().ToLower(), c.changedPct, comma));
        }
        sb.AppendLine("  ],");
        sb.AppendLine("  \"building_bench\": [");
        for (int i = 0; i < _buildingBench.Count; i++)
        {
            VehicleBenchRow r = _buildingBench[i];
            string comma = (i < _buildingBench.Count - 1) ? "," : "";
            sb.AppendLine(string.Format(ci,
                "    {{\"mode\":\"{0}\",\"supported\":{1},\"submitted_draws\":{2},\"avg_submit_ms\":{3:F4},\"avg_total_ms\":{4:F4}}}{5}",
                r.modeName, r.supported.ToString().ToLower(), r.submittedDraws, r.avgSubmitMs, r.avgTotalMs, comma));
        }
        sb.AppendLine("  ]");
        sb.AppendLine("}");
        string outPath = Path.Combine(_outDir, "lab_results.json");
        File.WriteAllText(outPath, sb.ToString());
        UnityEngine.Debug.Log("CS1TurboLab results written to: " + outPath);
    }

    private void ReleaseAllResources()
    {
        if (_cleanedUp) return;
        _cleanedUp = true;

        // 1. Detach render targets & cameras before destroying RT/textures
        RenderTexture.active = null;
        if (_cam != null) _cam.targetTexture = null;

        // 2. Unbind ComputeBuffer from material & destroy materials immediately BEFORE releasing buffers
        if (_matIndirect != null)
        {
            _matIndirect.SetBuffer("_CS1Instances", (ComputeBuffer)null);
            DestroyImmediate(_matIndirect);
            _matIndirect = null;
        }
        if (_tbNearIndirectMat != null)
        {
            _tbNearIndirectMat.SetBuffer("_CS1TreeInstances", (ComputeBuffer)null);
            DestroyImmediate(_tbNearIndirectMat);
            _tbNearIndirectMat = null;
        }
        if (_tbLodIndirectMat != null)
        {
            _tbLodIndirectMat.SetBuffer("_CS1TreeInstances", (ComputeBuffer)null);
            DestroyImmediate(_tbLodIndirectMat);
            _tbLodIndirectMat = null;
        }
        if (_vbDefaultMat != null)
        {
            _vbDefaultMat.SetBuffer("_CS1VehicleLodInstances", (ComputeBuffer)null);
            DestroyImmediate(_vbDefaultMat);
            _vbDefaultMat = null;
        }
        if (_vbTrainMat != null)
        {
            _vbTrainMat.SetBuffer("_CS1VehicleLodInstances", (ComputeBuffer)null);
            DestroyImmediate(_vbTrainMat);
            _vbTrainMat = null;
        }
        if (_bbMat != null)
        {
            _bbMat.SetBuffer("_CS1BuildingLodInstances", (ComputeBuffer)null);
            DestroyImmediate(_bbMat);
            _bbMat = null;
        }
        if (_bbClassicMat != null) { DestroyImmediate(_bbClassicMat); _bbClassicMat = null; }
        if (_bbBatchMat != null) { DestroyImmediate(_bbBatchMat); _bbBatchMat = null; }
        Shader.SetGlobalBuffer("_CS1BuildingLodInstances", (ComputeBuffer)null);
        Shader.SetGlobalTexture("_ObjectColorMap", (Texture)null);
        if (_tbNearDmiMat != null) { DestroyImmediate(_tbNearDmiMat); _tbNearDmiMat = null; }
        if (_matClassic != null) { DestroyImmediate(_matClassic); _matClassic = null; }
        if (_matBatch16 != null) { DestroyImmediate(_matBatch16); _matBatch16 = null; }
        if (_matInstanced != null) { DestroyImmediate(_matInstanced); _matInstanced = null; }
        if (_matGround != null) { DestroyImmediate(_matGround); _matGround = null; }

        // 3. Flush unbinds, then release GPU ComputeBuffers
        GL.Flush();
        if (_indirectBuffer != null) { _indirectBuffer.Release(); _indirectBuffer = null; }
        if (_argsBuffer != null) { _argsBuffer.Release(); _argsBuffer = null; }
        if (_tbIndirectBuffer != null) { _tbIndirectBuffer.Release(); _tbIndirectBuffer = null; }
        if (_tbArgsBuffer != null) { _tbArgsBuffer.Release(); _tbArgsBuffer = null; }
        if (_tbLodIndirectBuffer != null) { _tbLodIndirectBuffer.Release(); _tbLodIndirectBuffer = null; }
        if (_tbLodArgsBuffer != null) { _tbLodArgsBuffer.Release(); _tbLodArgsBuffer = null; }
        if (_vbDefaultBuf != null) { _vbDefaultBuf.Release(); _vbDefaultBuf = null; }
        if (_vbDefaultArgs != null) { _vbDefaultArgs.Release(); _vbDefaultArgs = null; }
        if (_vbTrainBuf != null) { _vbTrainBuf.Release(); _vbTrainBuf = null; }
        if (_vbTrainArgs != null) { _vbTrainArgs.Release(); _vbTrainArgs = null; }
        if (_vbBenchBuf != null) { _vbBenchBuf.Release(); _vbBenchBuf = null; }
        if (_vbBenchArgs != null) { _vbBenchArgs.Release(); _vbBenchArgs = null; }
        if (_bbBuffer != null) { _bbBuffer.Release(); _bbBuffer = null; }
        if (_bbArgs != null) { _bbArgs.Release(); _bbArgs = null; }
        if (_bbBenchBuffer != null) { _bbBenchBuffer.Release(); _bbBenchBuffer = null; }
        if (_bbBenchArgs != null) { _bbBenchArgs.Release(); _bbBenchArgs = null; }

        // 4. Release RenderTexture, textures, and procedural meshes
        if (_rt != null) { _rt.Release(); DestroyImmediate(_rt); _rt = null; }
        if (_readTex != null) { DestroyImmediate(_readTex); _readTex = null; }
        if (_albedoTex != null) { DestroyImmediate(_albedoTex); _albedoTex = null; }
        if (_tbMainTexAlphaZero != null) { DestroyImmediate(_tbMainTexAlphaZero); _tbMainTexAlphaZero = null; }
        if (_tbXycaTex != null) { DestroyImmediate(_tbXycaTex); _tbXycaTex = null; }
        if (_tbLodDiffuseTex != null) { DestroyImmediate(_tbLodDiffuseTex); _tbLodDiffuseTex = null; }
        if (_tbLodXycaTex != null) { DestroyImmediate(_tbLodXycaTex); _tbLodXycaTex = null; }
        if (_tbLodShadowTex != null) { DestroyImmediate(_tbLodShadowTex); _tbLodShadowTex = null; }
        if (_tbLodMesh != null) { DestroyImmediate(_tbLodMesh); _tbLodMesh = null; }
        if (_vbMainTex != null) { DestroyImmediate(_vbMainTex); _vbMainTex = null; }
        if (_vbXysTex != null) { DestroyImmediate(_vbXysTex); _vbXysTex = null; }
        if (_vbAciTex != null) { DestroyImmediate(_vbAciTex); _vbAciTex = null; }
        if (_vbMesh != null) { DestroyImmediate(_vbMesh); _vbMesh = null; }
        if (_vbBatch16Mesh != null) { DestroyImmediate(_vbBatch16Mesh); _vbBatch16Mesh = null; }
        if (_bbMainTex != null) { DestroyImmediate(_bbMainTex); _bbMainTex = null; }
        if (_bbXysTex != null) { DestroyImmediate(_bbXysTex); _bbXysTex = null; }
        if (_bbAciTex != null) { DestroyImmediate(_bbAciTex); _bbAciTex = null; }
        if (_bbObjectColorTex != null) { DestroyImmediate(_bbObjectColorTex); _bbObjectColorTex = null; }
        if (_bbMesh != null) { DestroyImmediate(_bbMesh); _bbMesh = null; }
        if (_bbBatch8Mesh != null) { DestroyImmediate(_bbBatch8Mesh); _bbBatch8Mesh = null; }
        if (_singleMesh != null) { DestroyImmediate(_singleMesh); _singleMesh = null; }
        if (_batch16Mesh != null) { DestroyImmediate(_batch16Mesh); _batch16Mesh = null; }
        if (_groundMesh != null) { DestroyImmediate(_groundMesh); _groundMesh = null; }
    }

    private void OnDisable()
    {
        ReleaseAllResources();
    }

    private void OnApplicationQuit()
    {
        ReleaseAllResources();
    }

    private void OnDestroy()
    {
        ReleaseAllResources();
    }

    private static Texture2D BuildCheckerTexture()
    {
        Texture2D tex = new Texture2D(64, 64, TextureFormat.RGBA32, true);
        Color32[] px = new Color32[64 * 64];
        for (int y = 0; y < 64; y++)
        {
            for (int x = 0; x < 64; x++)
            {
                bool checker = ((x / 8) + (y / 8)) % 2 == 0;
                byte v = checker ? (byte)235 : (byte)175;
                px[y * 64 + x] = new Color32(v, v, v, 255);
            }
        }
        tex.SetPixels32(px);
        tex.Apply();
        return tex;
    }

    // Procedural faceted pillar/crown proxy mesh (108 triangles)
    private static Mesh BuildProxyMesh()
    {
        List<Vector3> verts = new List<Vector3>();
        List<Vector3> norms = new List<Vector3>();
        List<Vector2> uvs = new List<Vector2>();
        List<int> tris = new List<int>();

        int segs = 9;
        float[] radii = new float[] { 0.42f, 0.35f, 0.95f, 0.12f };
        float[] heights = new float[] { 0.0f, 1.4f, 2.2f, 4.1f };
        for (int r = 0; r < radii.Length - 1; r++)
        {
            for (int s = 0; s < segs; s++)
            {
                float a0 = (s / (float)segs) * Mathf.PI * 2f;
                float a1 = ((s + 1) / (float)segs) * Mathf.PI * 2f;
                Vector3 p00 = new Vector3(Mathf.Cos(a0) * radii[r], heights[r], Mathf.Sin(a0) * radii[r]);
                Vector3 p10 = new Vector3(Mathf.Cos(a1) * radii[r], heights[r], Mathf.Sin(a1) * radii[r]);
                Vector3 p01 = new Vector3(Mathf.Cos(a0) * radii[r + 1], heights[r + 1], Mathf.Sin(a0) * radii[r + 1]);
                Vector3 p11 = new Vector3(Mathf.Cos(a1) * radii[r + 1], heights[r + 1], Mathf.Sin(a1) * radii[r + 1]);
                Vector3 n = Vector3.Cross(p01 - p00, p10 - p00).normalized;
                int b = verts.Count;
                verts.Add(p00); verts.Add(p10); verts.Add(p01); verts.Add(p11);
                norms.Add(n); norms.Add(n); norms.Add(n); norms.Add(n);
                uvs.Add(new Vector2(0f, 0f)); uvs.Add(new Vector2(1f, 0f));
                uvs.Add(new Vector2(0f, 1f)); uvs.Add(new Vector2(1f, 1f));
                tris.Add(b); tris.Add(b + 2); tris.Add(b + 1);
                tris.Add(b + 1); tris.Add(b + 2); tris.Add(b + 3);
            }
        }
        Mesh m = new Mesh();
        m.name = "CS1TurboLab_Proxy";
        m.SetVertices(verts);
        m.SetNormals(norms);
        m.SetUVs(0, uvs);
        m.SetTriangles(tris, 0);
        m.RecalculateBounds();
        return m;
    }

    private static Mesh BuildCombined16Mesh(Mesh src)
    {
        Vector3[] sv = src.vertices;
        Vector3[] sn = src.normals;
        Vector2[] su = src.uv;
        int[] st = src.triangles;

        Vector3[] v = new Vector3[sv.Length * BatchCap16];
        Vector3[] n = new Vector3[sn.Length * BatchCap16];
        Vector2[] u = new Vector2[su.Length * BatchCap16];
        Color[] c = new Color[sv.Length * BatchCap16];
        int[] t = new int[st.Length * BatchCap16];

        for (int k = 0; k < BatchCap16; k++)
        {
            int vo = k * sv.Length;
            int to = k * st.Length;
            float alphaIdx = k / 15f;
            for (int i = 0; i < sv.Length; i++)
            {
                v[vo + i] = sv[i];
                n[vo + i] = sn[i];
                u[vo + i] = su[i];
                c[vo + i] = new Color(1f, 1f, 1f, alphaIdx);
            }
            for (int i = 0; i < st.Length; i++)
            {
                t[to + i] = st[i] + vo;
            }
        }
        Mesh m = new Mesh();
        m.name = "CS1TurboLab_ProxyBatch16";
        m.vertices = v;
        m.normals = n;
        m.uv = u;
        m.colors = c;
        m.triangles = t;
        m.bounds = new Bounds(new Vector3(0f, 4f, 8f), new Vector3(220f, 40f, 220f));
        return m;
    }

    private static Mesh BuildCombinedMesh(Mesh src, int copies)
    {
        Vector3[] sv = src.vertices;
        Vector3[] sn = src.normals;
        Vector2[] su = src.uv;
        int[] st = src.triangles;

        Vector3[] v = new Vector3[sv.Length * copies];
        Vector3[] n = new Vector3[sn.Length * copies];
        Vector2[] u = new Vector2[su.Length * copies];
        Color[] c = new Color[sv.Length * copies];
        int[] t = new int[st.Length * copies];
        float denom = copies > 1 ? (copies - 1f) : 1f;

        for (int k = 0; k < copies; k++)
        {
            int vo = k * sv.Length;
            int to = k * st.Length;
            float alphaIdx = k / denom;
            for (int i = 0; i < sv.Length; i++)
            {
                v[vo + i] = sv[i];
                n[vo + i] = sn[i];
                u[vo + i] = su[i];
                c[vo + i] = new Color(1f, 1f, 1f, alphaIdx);
            }
            for (int i = 0; i < st.Length; i++)
            {
                t[to + i] = st[i] + vo;
            }
        }
        Mesh m = new Mesh();
        m.name = "CS1TurboLab_ProxyBatch" + copies;
        m.vertices = v;
        m.normals = n;
        m.uv = u;
        m.colors = c;
        m.triangles = t;
        m.bounds = new Bounds(new Vector3(0f, 4f, 8f), new Vector3(220f, 40f, 220f));
        return m;
    }

    private static Mesh BuildGroundMesh(float size)
    {
        float h = size * 0.5f;
        Mesh m = new Mesh();
        m.vertices = new Vector3[]
        {
            new Vector3(-h, 0f, -h),
            new Vector3( h, 0f, -h),
            new Vector3(-h, 0f,  h),
            new Vector3( h, 0f,  h)
        };
        m.normals = new Vector3[] { Vector3.up, Vector3.up, Vector3.up, Vector3.up };
        m.uv = new Vector2[] { new Vector2(0, 0), new Vector2(1, 0), new Vector2(0, 1), new Vector2(1, 1) };
        m.triangles = new int[] { 0, 2, 1, 1, 2, 3 };
        m.RecalculateBounds();
        return m;
    }
}
