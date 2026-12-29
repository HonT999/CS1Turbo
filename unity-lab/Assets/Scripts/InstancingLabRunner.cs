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
        WriteJsonReport();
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
