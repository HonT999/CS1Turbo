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
    private const string TreeBundleName = "cs1turbo-trees-win.bundle";
    private const string VehicleBundleName = "cs1turbo-vehicles-win.bundle";
    private const string BuildingBundleName = "cs1turbo-buildings-win.bundle";
    private const string DummyMatPath = "Assets/Generated/CS1Turbo_InstancedKeepVariant.mat";
    private const string DummyTreeMatPath = "Assets/Generated/CS1Turbo_TreeDmiKeepVariant.mat";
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

        AssetBundleManifest manifest = BuildPipeline.BuildAssetBundles(
            BundleDir,
            builds,
            BuildAssetBundleOptions.ForceRebuildAssetBundle,
            BuildTarget.StandaloneWindows64);

        string bundleOut = Path.Combine(BundleDir, BundleName);
        if (manifest == null || !File.Exists(bundleOut))
            throw new System.Exception("BuildAssetBundles failed or missing output: " + bundleOut);

        Debug.Log("CS1TurboLabBuilder: Built bundle " + bundleOut);
    }

    [MenuItem("CS1Turbo Lab/Build Lab Player")]
    public static void BuildLabPlayer()
    {
        Directory.CreateDirectory("Assets/Scenes");
        Directory.CreateDirectory(PlayerDir);

        var scene = EditorSceneManager.NewScene(NewSceneSetup.EmptyScene, NewSceneMode.Single);
        GameObject runner = new GameObject("InstancingLabRunner");
        InstancingLabRunner comp = runner.AddComponent<InstancingLabRunner>();
        comp.shaderClassic = AssetDatabase.LoadAssetAtPath<Shader>("Assets/Shaders/CS1Turbo_ClassicLit.shader");
        comp.shaderBatch16 = AssetDatabase.LoadAssetAtPath<Shader>("Assets/Shaders/CS1Turbo_VanillaBatch16.shader");
        comp.shaderInstanced = AssetDatabase.LoadAssetAtPath<Shader>("Assets/Shaders/CS1Turbo_DrawMeshInstanced.shader");
        comp.shaderIndirect = AssetDatabase.LoadAssetAtPath<Shader>("Assets/Shaders/CS1Turbo_DrawMeshInstancedIndirect.shader");
        comp.keepInstancedMaterial = AssetDatabase.LoadAssetAtPath<Material>(DummyMatPath);
        if (comp.shaderClassic == null || comp.shaderBatch16 == null || comp.shaderInstanced == null ||
            comp.shaderIndirect == null || comp.keepInstancedMaterial == null)
        {
            throw new System.Exception("CS1TurboLabBuilder: Missing one or more serialized shader/material assets for lab player.");
        }
        EditorSceneManager.SaveScene(scene, ScenePath);

        PlayerSettings.displayResolutionDialog = ResolutionDialogSetting.Disabled;
        PlayerSettings.defaultIsFullScreen = false;
        PlayerSettings.defaultScreenWidth = 800;
        PlayerSettings.defaultScreenHeight = 600;
        PlayerSettings.runInBackground = true;

        BuildPlayerOptions opts = new BuildPlayerOptions();
        opts.scenes = new string[] { ScenePath };
        opts.locationPathName = Path.Combine(PlayerDir, "InstancingLab.exe");
        opts.target = BuildTarget.StandaloneWindows64;
        opts.options = BuildOptions.None;

        string err = BuildPipeline.BuildPlayer(opts);
        if (!string.IsNullOrEmpty(err))
            throw new System.Exception("BuildPlayer failed: " + err);

        // Copy bundles next to player executable for runtime AssetBundle verification
        string srcBundle = Path.Combine(BundleDir, BundleName);
        if (File.Exists(srcBundle))
        {
            File.Copy(srcBundle, Path.Combine(PlayerDir, BundleName), true);
        }
        string srcTreeBundle = Path.Combine(BundleDir, TreeBundleName);
        if (File.Exists(srcTreeBundle))
        {
            File.Copy(srcTreeBundle, Path.Combine(PlayerDir, TreeBundleName), true);
        }
        string srcVehicleBundle = Path.Combine(BundleDir, VehicleBundleName);
        if (File.Exists(srcVehicleBundle))
        {
            File.Copy(srcVehicleBundle, Path.Combine(PlayerDir, VehicleBundleName), true);
        }
        string srcBuildingBundle = Path.Combine(BundleDir, BuildingBundleName);
        if (File.Exists(srcBuildingBundle))
        {
            File.Copy(srcBuildingBundle, Path.Combine(PlayerDir, BuildingBundleName), true);
        }
        Debug.Log("CS1TurboLabBuilder: Built player " + opts.locationPathName);
    }

    [MenuItem("CS1Turbo Lab/Build Vehicle Bundle")]
    public static void BuildVehicleBundle()
    {
        Directory.CreateDirectory(BundleDir);

        Shader vehShader = Shader.Find("CS1Turbo/VehicleLodInstancedIndirect");
        if (vehShader == null) throw new System.Exception("Shader CS1Turbo/VehicleLodInstancedIndirect not found!");

        string[] assets = new string[]
        {
            "Assets/Shaders/CS1Turbo_VehicleLodIndirect.shader"
        };

        AssetBundleBuild[] builds = new AssetBundleBuild[1];
        builds[0].assetBundleName = VehicleBundleName;
        builds[0].assetNames = assets;

        AssetBundleManifest manifest = BuildPipeline.BuildAssetBundles(
            BundleDir,
            builds,
            BuildAssetBundleOptions.ForceRebuildAssetBundle,
            BuildTarget.StandaloneWindows64);

        string bundleOut = Path.Combine(BundleDir, VehicleBundleName);
        if (manifest == null || !File.Exists(bundleOut))
            throw new System.Exception("BuildVehicleBundle failed or missing output: " + bundleOut);

        Debug.Log("CS1TurboLabBuilder: Built vehicle bundle " + bundleOut);
    }

    [MenuItem("CS1Turbo Lab/Build Building Bundle")]
    public static void BuildBuildingBundle()
    {
        Directory.CreateDirectory(BundleDir);

        Shader buildingShader = Shader.Find("CS1Turbo/BuildingLodInstancedIndirect");
        if (buildingShader == null) throw new System.Exception("Shader CS1Turbo/BuildingLodInstancedIndirect not found!");

        AssetBundleBuild[] builds = new AssetBundleBuild[1];
        builds[0].assetBundleName = BuildingBundleName;
        builds[0].assetNames = new string[] { "Assets/Shaders/CS1Turbo_BuildingLodIndirect.shader" };

        AssetBundleManifest manifest = BuildPipeline.BuildAssetBundles(
            BundleDir,
            builds,
            BuildAssetBundleOptions.ForceRebuildAssetBundle,
            BuildTarget.StandaloneWindows64);

        string bundleOut = Path.Combine(BundleDir, BuildingBundleName);
        if (manifest == null || !File.Exists(bundleOut))
            throw new System.Exception("BuildBuildingBundle failed or missing output: " + bundleOut);

        Debug.Log("CS1TurboLabBuilder: Built building bundle " + bundleOut);
    }

    [MenuItem("CS1Turbo Lab/Build Tree Bundle")]
    public static void BuildTreeBundle()
    {
        Directory.CreateDirectory("Assets/Generated");
        Directory.CreateDirectory(BundleDir);

        Shader treeDmiShader = Shader.Find("CS1Turbo/TreeNearInstancedDMI");
        if (treeDmiShader == null) throw new System.Exception("Shader CS1Turbo/TreeNearInstancedDMI not found!");
        Material mat = new Material(treeDmiShader);
        mat.enableInstancing = true;
        AssetDatabase.CreateAsset(mat, DummyTreeMatPath);
        AssetDatabase.SaveAssets();

        string[] assets = new string[]
        {
            "Assets/Shaders/CS1Turbo_TreeNearIndirect.shader",
            "Assets/Shaders/CS1Turbo_TreeNearDMI.shader",
            "Assets/Shaders/CS1Turbo_TreeLodIndirect.shader",
            DummyTreeMatPath
        };

        AssetBundleBuild[] builds = new AssetBundleBuild[1];
        builds[0].assetBundleName = TreeBundleName;
        builds[0].assetNames = assets;

        AssetBundleManifest manifest = BuildPipeline.BuildAssetBundles(
            BundleDir,
            builds,
            BuildAssetBundleOptions.ForceRebuildAssetBundle,
            BuildTarget.StandaloneWindows64);

        string bundleOut = Path.Combine(BundleDir, TreeBundleName);
        if (manifest == null || !File.Exists(bundleOut))
            throw new System.Exception("BuildTreeBundle failed or missing output: " + bundleOut);

        Debug.Log("CS1TurboLabBuilder: Built tree bundle " + bundleOut);
    }

    [MenuItem("CS1Turbo Lab/Run All")]
    public static void RunAll()
    {
        BuildAssetBundle();
        BuildTreeBundle();
        BuildVehicleBundle();
        BuildBuildingBundle();
        BuildLabPlayer();
    }
}
