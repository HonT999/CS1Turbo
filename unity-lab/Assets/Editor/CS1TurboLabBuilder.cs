using System.IO;
using UnityEditor;
using UnityEditor.SceneManagement;
using UnityEngine;

/// <summary>
/// Batch builder for CS1 Turbo v1.3 isolated Unity 5.6.7f1 shader/instancing lab.
/// Builds both a DX11 AssetBundle (including a dummy instanced Material so Unity 5.6
/// does NOT strip INSTANCING_ON variants) and a standalone DX11 test player.
/// </summary>
public static class CS1TurboLabBuilder
{
    private const string BundleDir = "Builds/Bundles";
    private const string PlayerDir = "Builds/Player";
    private const string BundleName = "cs1turbo-lab-win.bundle";
    private const string DummyMatPath = "Assets/Generated/CS1Turbo_InstancedKeepVariant.mat";
    private const string ScenePath = "Assets/Scenes/InstancingLab.unity";

    [MenuItem("CS1Turbo Lab/Build AssetBundle")]
    public static void BuildAssetBundle()
    {
        Directory.CreateDirectory("Assets/Generated");
        Directory.CreateDirectory(BundleDir);

        // Keep INSTANCING_ON variants alive by embedding an instanced material in the bundle.
        Shader instShader = Shader.Find("CS1TurboLab/DrawMeshInstanced");
        if (instShader == null) throw new System.Exception("Shader CS1TurboLab/DrawMeshInstanced not found!");
        Material mat = new Material(instShader);
        mat.enableInstancing = true;
        AssetDatabase.CreateAsset(mat, DummyMatPath);
        AssetDatabase.SaveAssets();

        string[] assets = new string[]
        {
            "Assets/Shaders/CS1Turbo_ClassicLit.shader",
            "Assets/Shaders/CS1Turbo_VanillaBatch16.shader",
            "Assets/Shaders/CS1Turbo_DrawMeshInstanced.shader",
            "Assets/Shaders/CS1Turbo_DrawMeshInstancedIndirect.shader",
            DummyMatPath
        };

        AssetBundleBuild[] builds = new AssetBundleBuild[1];
        builds[0].assetBundleName = BundleName;
        builds[0].assetNames = assets;

        BuildPipeline.BuildAssetBundles(
            BundleDir,
            builds,
            BuildAssetBundleOptions.ForceRebuildAssetBundle,
            BuildTarget.StandaloneWindows64);

        Debug.Log("CS1TurboLabBuilder: Built bundle " + Path.Combine(BundleDir, BundleName));
    }

    [MenuItem("CS1Turbo Lab/Build Lab Player")]
    public static void BuildLabPlayer()
    {
        Directory.CreateDirectory("Assets/Scenes");
        Directory.CreateDirectory(PlayerDir);

        var scene = EditorSceneManager.NewScene(NewSceneSetup.EmptyScene, NewSceneMode.Single);
        GameObject runner = new GameObject("InstancingLabRunner");
        runner.AddComponent<InstancingLabRunner>();
        EditorSceneManager.SaveScene(scene, ScenePath);

        BuildPlayerOptions opts = new BuildPlayerOptions();
        opts.scenes = new string[] { ScenePath };
        opts.locationPathName = Path.Combine(PlayerDir, "InstancingLab.exe");
        opts.target = BuildTarget.StandaloneWindows64;
        opts.options = BuildOptions.None;

        string err = BuildPipeline.BuildPlayer(opts);
        if (!string.IsNullOrEmpty(err))
            throw new System.Exception("BuildPlayer failed: " + err);

        // Copy bundle next to player executable for runtime AssetBundle verification
        string srcBundle = Path.Combine(BundleDir, BundleName);
        if (File.Exists(srcBundle))
        {
            File.Copy(srcBundle, Path.Combine(PlayerDir, BundleName), true);
        }
        Debug.Log("CS1TurboLabBuilder: Built player " + opts.locationPathName);
    }

    [MenuItem("CS1Turbo Lab/Run All")]
    public static void RunAll()
    {
        BuildAssetBundle();
        BuildLabPlayer();
    }
}
