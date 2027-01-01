using System;
using CitiesHarmony.API;
using CS1Turbo.Optimizations;
using CS1Turbo.Rendering;
using CS1Turbo.UI;
using HarmonyLib;
using ICities;
using UnityEngine;

namespace CS1Turbo
{
    public class CS1TurboMod : IUserMod
    {
        public string Name
        {
            get { return "CS1 Turbo Performance Engine"; }
        }

        public string Description
        {
            get { return "Zero-overhead profiler, GPU/CPU/PCIe 3.0 x4 optimizations, Adaptive Quality & benchmark harness."; }
        }

        public void OnEnabled()
        {
            SafetyGuard.ResetAll();
            SafetyGuard.Log("Mod enabled. Loading config from " + TurboConfig.ConfigPath);
            CS1TurboRuntime.Config = TurboConfig.Load();
            CS1TurboRuntime.RuntimeEnabled = true;
            HarmonyHelper.DoOnHarmonyReady(CS1TurboRuntime.InstallHarmony);
        }

        public void OnDisabled()
        {
            try { CS1TurboRuntime.RemoveHarmony(); }
            finally { SafetyGuard.EndSessionCleanly(); }
            SafetyGuard.Log("Mod disabled.");
        }

        public void OnSettingsUI(UIHelperBase helper)
        {
            TurboConfig cfg = CS1TurboRuntime.Config ?? TurboConfig.Load();
            CS1TurboRuntime.Config = cfg;

            UIHelperBase grp = helper.AddGroup("CS1 Turbo (In-game panel: F10 | Overlay: F9)");
            grp.AddCheckbox("Enable CS1 Turbo Engine", cfg.Enabled, delegate(bool val)
            {
                cfg.Enabled = val;
                if (!val && CS1TurboRuntime.Adaptive != null)
                    CS1TurboRuntime.Adaptive.Reset(CS1TurboRuntime.GpuOpt, cfg, CS1TurboRuntime.DynRes);
                cfg.Save();
                CS1TurboRuntime.ApplyAll();
            });
            grp.AddCheckbox("Safe Mode (disables experimental patches, restart)", cfg.SafeMode, delegate(bool val)
            {
                cfg.SafeMode = val;
                cfg.Save();
                CS1TurboRuntime.ApplyAll();
            });
            grp.AddButton("Full Rollback to Vanilla", delegate
            {
                CS1TurboRuntime.FullRollbackToVanilla();
            });
            grp.AddCheckbox("Fast Frustum Intersect [Experimental, MIT MOREFPS] (restart)", cfg.EnableFastFrustumCull, delegate(bool val)
            {
                cfg.EnableFastFrustumCull = val;
                cfg.Save();
                CS1TurboRuntime.ApplyAll();
            });
            grp.AddCheckbox("Building Props Cache [Experimental] (restart)", cfg.EnableBuildingPropsCache, delegate(bool val)
            {
                cfg.EnableBuildingPropsCache = val;
                cfg.Save();
                CS1TurboRuntime.ApplyAll();
            });
            grp.AddCheckbox("Selective Shadow Caster [Experimental] (restart)", cfg.EnableSelectiveShadowCaster, delegate(bool val)
            {
                cfg.EnableSelectiveShadowCaster = val;
                cfg.Save();
                CS1TurboRuntime.ApplyAll();
            });
            grp.AddCheckbox("GPU Tree Instancer [Experimental] (restart)", cfg.EnableTreeInstancer, delegate(bool val)
            {
                cfg.EnableTreeInstancer = val;
                cfg.Save();
                CS1TurboRuntime.ApplyAll();
            });
            grp.AddCheckbox("GPU Tree Instancer: Building & Road Trees [Experimental] (restart)", cfg.EnableTreeInstancerAllSources, delegate(bool val)
            {
                cfg.EnableTreeInstancerAllSources = val;
                cfg.Save();
                CS1TurboRuntime.ApplyAll();
            });
            grp.AddCheckbox("GPU Vehicle LOD Instancer [Experimental] (restart)", cfg.EnableVehicleLodInstancer, delegate(bool val)
            {
                cfg.EnableVehicleLodInstancer = val;
                cfg.Save();
                CS1TurboRuntime.ApplyAll();
            });
            grp.AddCheckbox("GPU Building LOD Instancer [Experimental] (restart)", cfg.EnableBuildingLodInstancer, delegate(bool val)
            {
                cfg.EnableBuildingLodInstancer = val;
                cfg.Save();
                CS1TurboRuntime.ApplyAll();
            });
            grp.AddCheckbox("Skip Duplicate Distant Building LODs [Experimental, MIT MOREFPS] (restart)", cfg.EnableBuildingDuplicateLodCull, delegate(bool val)
            {
                cfg.EnableBuildingDuplicateLodCull = val;
                cfg.Save();
                CS1TurboRuntime.ApplyAll();
            });
            grp.AddCheckbox("RenderGroup Chunk Rebuild Pacing [Experimental] (restart)", cfg.EnableRenderGroupRebuildPacer, delegate(bool val)
            {
                cfg.EnableRenderGroupRebuildPacer = val;
                cfg.Save();
                CS1TurboRuntime.ApplyAll();
            });
            grp.AddCheckbox("Show Performance Overlay", cfg.ShowOverlay, delegate(bool val)
            {
                cfg.ShowOverlay = val;
                cfg.Save();
            });
            grp.AddCheckbox("Enable Adaptive Quality Engine", cfg.EnableAdaptiveQuality, delegate(bool val)
            {
                cfg.EnableAdaptiveQuality = val;
                cfg.Save();
                CS1TurboRuntime.ApplyAll();
            });
            string[] profiles = new string[] { "Vanilla", "MaximumQuality", "Balanced", "MaximumPerformance", "Custom" };
            grp.AddDropdown("Profile", profiles, (int)cfg.Profile, delegate(int idx)
            {
                if ((TurboProfile)idx == TurboProfile.Vanilla)
                    CS1TurboRuntime.FullRollbackToVanilla();
                else
                {
                    cfg.ApplyProfile((TurboProfile)idx);
                    cfg.Save();
                    CS1TurboRuntime.ApplyAll();
                }
            });
            grp.AddSlider("Target FPS", 30f, 144f, 5f, cfg.TargetFps, delegate(float val)
            {
                cfg.TargetFps = Mathf.RoundToInt(val);
                cfg.Save();
            });
            grp.AddButton("Export Profiler Snapshot (JSON)", delegate
            {
                if (CS1TurboRuntime.Profiler != null) CS1TurboRuntime.Profiler.ExportSnapshotJson("OptionsUI");
            });
            grp.AddButton("Reset Watchdog Errors", delegate
            {
                SafetyGuard.ResetAll();
                SafetyGuard.Log("Watchdog reset from Options UI.");
            });
        }
    }

    public class CS1TurboLoading : LoadingExtensionBase
    {
        public override void OnLevelLoaded(LoadMode mode)
        {
            base.OnLevelLoaded(mode);
            if (!CS1TurboRuntime.RuntimeEnabled) return;
            if (mode != LoadMode.LoadGame && mode != LoadMode.NewGame && mode != LoadMode.NewGameFromScenario)
                return;

            SafetyGuard.Log("OnLevelLoaded: " + mode);
            CameraControllerRef.Clear();
            CS1TurboRuntime.OnGameLevelLoaded();
        }

        public override void OnLevelUnloading()
        {
            base.OnLevelUnloading();
            if (CS1TurboRuntime.RuntimeEnabled) CS1TurboRuntime.OnGameLevelUnloading();
        }
    }

    public static class CS1TurboRuntime
    {
        public const string HarmonyId = "com.cs1turbo.performance";

        public static TurboConfig Config;
        public static Harmony HarmonyInstance;
        public static Profiler Profiler;
        public static CpuOptimizer CpuOpt;
        public static GpuOptimizer GpuOpt;
        public static VisualEnhancer Visual;
        public static AdaptiveQualityEngine Adaptive;
        public static BenchmarkRunner Benchmark;
        public static DynamicResolution DynRes;
        internal static bool RuntimeEnabled;
        private static GameObject _hostObj;
        private static bool _harmonyPatched = false;
        private static bool _safeModeActive;
        private static int _activeRiskyOptimizations;

        public static bool SafeModeLatched { get { return _safeModeActive; } }

        public static bool SafeModeActive
        {
            get { return _safeModeActive || (Config != null && Config.SafeMode); }
        }

        public static void EnforceSafetyPolicy(TurboConfig cfg)
        {
            if (cfg == null) return;
            if (cfg.SafeMode)
            {
                _safeModeActive = true;
                DisableExperimentalOptimizations(cfg);
            }
            if (_safeModeActive) cfg.EnableAdaptiveQuality = false;
        }

        private static bool DisableExperimentalOptimizations(TurboConfig cfg)
        {
            bool changed = cfg.EnableUiGcReduction || cfg.EnableFastFrustumCull ||
                cfg.EnableTreeAtlasThrottle || cfg.EnableBuildingPropsCache ||
                cfg.EnableNetLaneCache || cfg.EnableNetNameOverlayCull ||
                cfg.EnableTreeInstancer || cfg.EnableTreeInstancerAllSources ||
                cfg.EnableVehicleLodInstancer || cfg.EnableBuildingLodInstancer ||
                cfg.EnableBuildingDuplicateLodCull ||
                cfg.EnableRenderGroupRebuildPacer ||
                cfg.EnableSelectiveShadowCaster || cfg.EnableDynamicResolution;
            cfg.EnableUiGcReduction = false;
            cfg.EnableFastFrustumCull = false;
            cfg.EnableTreeAtlasThrottle = false;
            cfg.EnableSelectiveShadowCaster = false;
            cfg.EnableBuildingPropsCache = false;
            cfg.EnableNetLaneCache = false;
            cfg.EnableNetNameOverlayCull = false;
            cfg.EnableTreeInstancer = false;
            cfg.EnableTreeInstancerAllSources = false;
            cfg.EnableVehicleLodInstancer = false;
            cfg.EnableBuildingLodInstancer = false;
            cfg.EnableBuildingDuplicateLodCull = false;
            cfg.EnableRenderGroupRebuildPacer = false;
            cfg.EnableDynamicResolution = false;
            return changed;
        }

        private static void RecordActivation(int bit, bool active, string action)
        {
            if (active && (_activeRiskyOptimizations & bit) == 0)
                SafetyGuard.RecordLastOptimization(action);
            if (active) _activeRiskyOptimizations |= bit;
            else _activeRiskyOptimizations &= ~bit;
        }

        public static void InstallHarmony()
        {
            if (!RuntimeEnabled || _harmonyPatched) return;
            SafetyGuard.RunSafe("Harmony.Init", delegate
            {
                Config = Config ?? TurboConfig.Load();
                SafetyGuard.CheckPreviousUncleanShutdown();
                if (SafetyGuard.PreviousSessionUnclean)
                {
                    SafetyGuard.Log("WARNING: Previous session ended uncleanly (last: " + SafetyGuard.PreviousLastAction +
                        "). Experimental patches auto-disabled. Review system stability before testing again.");
                    if (DisableExperimentalOptimizations(Config)) Config.Save();
                }
                BenchRequest.ApplyStartupOverrides(Config);
                EnforceSafetyPolicy(Config);
                HarmonyInstance = new Harmony(HarmonyId);
                Profiler = Profiler ?? new Profiler();
                CpuOpt = CpuOpt ?? new CpuOptimizer();
                Profiler.PatchSimTiming(HarmonyInstance);
                CpuOpt.InstallPatches(HarmonyInstance, Config);
                StartupCleanups.InstallPatches(HarmonyInstance, Config);
                if (Config.Enabled && !SafeModeActive && !SafetyGuard.PreviousSessionUnclean)
                {
                    RenderLoop.InstallPatches(HarmonyInstance, Config);
                    if (Config.EnableUiGcReduction && !UiGcOptimizer.IsPatched)
                    {
                        RecordActivation(1, true, "Activating experimental UI GC Reduction patches");
                        UiGcOptimizer.InstallPatches(HarmonyInstance, Config);
                    }
                    if (Config.EnableFastFrustumCull && !FastFrustumCull.IsPatched)
                    {
                        RecordActivation(2, true, "Activating experimental Fast Frustum Intersect patches");
                        FastFrustumCull.InstallPatches(HarmonyInstance, Config);
                    }
                    if (Config.EnableTreeAtlasThrottle)
                    {
                        RecordActivation(4, true, "Activating experimental Tree Atlas Throttle patches");
                        TreeAtlasThrottle.InstallPatches(HarmonyInstance, Config);
                    }
                    RecordActivation(64, Config.Enabled && Config.EnableBuildingPropsCache, "Activating experimental Building Props Cache patches");
                    BuildingPropsCache.InstallPatches(HarmonyInstance, Config);
                    RecordActivation(512, Config.Enabled && Config.EnableNetLaneCache, "Activating experimental Net Lane Cache patches");
                    NetLaneCache.InstallPatches(HarmonyInstance, Config);
                    RecordActivation(1024, Config.Enabled && Config.EnableNetNameOverlayCull, "Activating experimental Net Street-Name Overlay Cull patches");
                    NetNameOverlayCull.InstallPatches(HarmonyInstance, Config);
                    RecordActivation(256, Config.Enabled && Config.EnableSelectiveShadowCaster, "Activating experimental Selective Shadow Caster patches");
                    SelectiveShadowCaster.InstallPatches(HarmonyInstance, Config);
                    RecordActivation(128, Config.Enabled && Config.EnableTreeInstancer, "Activating experimental GPU Tree Instancer patches");
                    TreeInstancer.InstallPatches(HarmonyInstance, Config);
                    RecordActivation(2048, Config.Enabled && Config.EnableVehicleLodInstancer, "Activating experimental GPU Vehicle LOD Instancer patches");
                    VehicleLodInstancer.InstallPatches(HarmonyInstance, Config);
                    RecordActivation(4096, Config.Enabled && Config.EnableBuildingLodInstancer, "Activating experimental GPU Building LOD Instancer patches");
                    BuildingLodInstancer.InstallPatches(HarmonyInstance, Config);
                    RecordActivation(8192, Config.Enabled && Config.EnableBuildingDuplicateLodCull, "Activating experimental Duplicate Building LOD Cull patches");
                    BuildingDuplicateLodCull.InstallPatches(HarmonyInstance, Config);
                    RecordActivation(16384, Config.Enabled && Config.EnableRenderGroupRebuildPacer, "Activating experimental RenderGroup Rebuild Pacer patches");
                    RenderGroupRebuildPacer.InstallPatches(HarmonyInstance, Config);
                }
                else if (SafeModeActive) SafetyGuard.Log("Safe Mode: experimental Harmony patches skipped; Adaptive Quality and Dynamic Resolution disabled; GPU settings stay vanilla.");
#if RENDER_DIAG
                if (!SafeModeActive)
                    CS1Turbo.Diagnostics.RenderDiagProfiler.InstallPatches(HarmonyInstance);
#endif
                _harmonyPatched = true;
                EnsureMenuWatcher();
                SafetyGuard.Log("Harmony patches installed successfully.");
            });
        }

        public static void RemoveHarmony()
        {
            RuntimeEnabled = false;
            SafetyGuard.RunSafe("Restore.Host", delegate
            {
                if (_hostObj == null) return;
                // Destroy is deferred, stop callbacks immediately.
                _hostObj.SetActive(false);
                UnityEngine.Object.Destroy(_hostObj);
                _hostObj = null;
            });
            RestoreSession();
            Benchmark = null;
            // Partial installation can leave patches even when _harmonyPatched is false.
            if (HarmonyInstance != null &&
                !SafetyGuard.RunSafe("Harmony.Unpatch", delegate { HarmonyInstance.UnpatchAll(HarmonyId); })) return;
            HarmonyInstance = null;
            TreeAtlasThrottle.ResetPatchState();
            UiGcOptimizer.ResetPatchState();
            FastFrustumCull.ResetPatchState();
            BuildingPropsCache.ResetPatchState();
            NetLaneCache.ResetPatchState();
            NetNameOverlayCull.ResetPatchState();
            SelectiveShadowCaster.ResetPatchState();
            TreeInstancer.ResetPatchState();
            VehicleLodInstancer.ResetPatchState();
            BuildingLodInstancer.ResetPatchState();
            BuildingDuplicateLodCull.ResetPatchState();
            RenderGroupRebuildPacer.ResetPatchState();
            RenderLoop.ResetPatchState();
#if RENDER_DIAG
            CS1Turbo.Diagnostics.RenderDiagProfiler.DetachAndReset();
#endif
            _harmonyPatched = false;
        }

        private static void EnsureMenuWatcher()
        {
            if (_hostObj != null) return;
            _hostObj = new GameObject("CS1Turbo_Host");
            UnityEngine.Object.DontDestroyOnLoad(_hostObj);
            _hostObj.AddComponent<CS1TurboBehaviour>();
        }

        public static void EnsureController(bool inGame)
        {
            if (Config == null) Config = TurboConfig.Load();
            if (Profiler == null) Profiler = new Profiler();
            if (CpuOpt == null) CpuOpt = new CpuOptimizer();
            if (GpuOpt == null) GpuOpt = new GpuOptimizer();
            if (Visual == null) Visual = new VisualEnhancer();
            if (Adaptive == null) Adaptive = new AdaptiveQualityEngine();
            if (Benchmark == null) Benchmark = new BenchmarkRunner();
            EnsureMenuWatcher();
            if (inGame && Config != null && Config.Enabled && !SafeModeActive && GpuOpt != null &&
                !GpuOpt.IsDynResCompatActive(Config) && DynRes == null)
            {
                Camera cityCamera = CameraControllerRef.GetCityCamera();
                if (cityCamera != null)
                {
                    DynRes = cityCamera.gameObject.GetComponent<DynamicResolution>();
                    if (DynRes == null) DynRes = cityCamera.gameObject.AddComponent<DynamicResolution>();
                }
            }
        }

        public static void OnGameLevelLoaded()
        {
            SafetyGuard.BeginSession("LevelLoaded");
            EnforceSafetyPolicy(Config);
            EnsureController(false);
            GpuOpt.ResetSessionCaptures();
            GpuOpt.DetectCompatMods();
            Visual.ResetSessionCapture();
            Profiler.ResetRingBuffer();
            if (Config.Enabled && Config.Profile != TurboProfile.Vanilla)
            {
                EnsureController(true);
                GpuOpt.CaptureVanilla();
                if (!SafeModeActive && !GpuOpt.IsLodVisibilityCompatActive(Config))
                    GpuOpt.CapturePrefabs();
                Profiler.AttachCameraCallbacks();
#if RENDER_DIAG
                CS1Turbo.Diagnostics.RenderDiagProfiler.AttachCameraCallbacks();
#endif
                CpuOpt.OnSceneTransitionGc(Config);
            }
            BuildingPropsCache.EnsureTableCapacity();
            BuildingPropsCache.ResetSessionCache();
            NetLaneCache.EnsureTableCapacity();
            NetLaneCache.ResetSessionCache();
            SelectiveShadowCaster.ResetSessionCache();
            BuildingDuplicateLodCull.ResetSessionCache();
            RenderGroupRebuildPacer.ResetSessionCache();
            TreeAtlasThrottle.ResetSessionCache();
            SafetyGuard.RunSafe("Load.RenderLoop", delegate { RenderLoop.ReleaseAllGpuResources(); });
            SafetyGuard.RunSafe("Load.VehicleLodInstancer", delegate { VehicleLodInstancer.ReleaseAllBuffers(); });
            SafetyGuard.RunSafe("Load.BuildingLodInstancer", delegate { BuildingLodInstancer.ReleaseAllBuffers(); });
            if (Config.Enabled && Config.EnableSelectiveShadowCaster && !SafeModeActive &&
                !GpuOpt.IsShadowLightingCompatActive(Config))
                SelectiveShadowCaster.RefreshPrefabCache();
            ApplyAll();
            Benchmark.CheckPendingInGameRequest(Config, GpuOpt, Adaptive, DynRes);
        }

        public static void OnGameLevelUnloading()
        {
#if SPIKE_DIAG
            if (Profiler != null) Profiler.FlushSpikeDiagnostics("LevelUnloading");
#endif
            RestoreSession();
            SafetyGuard.EndSessionCleanly();
        }

        private static void RestoreSession()
        {
            UiGcOptimizer.ResetSessionCache();
            FastFrustumCull.ResetSessionCache();
            BuildingPropsCache.ResetSessionCache();
            NetLaneCache.ResetSessionCache();
            SelectiveShadowCaster.ResetSessionCache();
            BuildingDuplicateLodCull.ResetSessionCache();
            RenderGroupRebuildPacer.ResetSessionCache();
            TreeAtlasThrottle.ResetSessionCache();
            SafetyGuard.RunSafe("Restore.RenderLoop", delegate { RenderLoop.ReleaseAllGpuResources(); });
            SafetyGuard.RunSafe("Restore.TreeInstancer", delegate { TreeInstancer.ReleaseAllBuffers(); });
            SafetyGuard.RunSafe("Restore.VehicleLodInstancer", delegate { VehicleLodInstancer.ReleaseAllBuffers(); });
            SafetyGuard.RunSafe("Restore.BuildingLodInstancer", delegate { BuildingLodInstancer.ReleaseAllBuffers(); });
            SafetyGuard.RunSafe("Restore.Camera", delegate { if (Profiler != null) Profiler.DetachCameraCallbacks(); });
#if RENDER_DIAG
            CS1Turbo.Diagnostics.RenderDiagProfiler.DetachCameraCallbacks();
#endif
            SafetyGuard.RunSafe("Restore.Target", delegate { if (DynRes != null) DynRes.ReleaseTarget(); });
            DynRes = null;
            SafetyGuard.RunSafe("Restore.Visual", delegate { if (Visual != null) Visual.RestoreVanilla(Config); });
            SafetyGuard.RunSafe("Restore.GPU", delegate { if (GpuOpt != null) GpuOpt.RestoreVanilla(Config); });
            SafetyGuard.RunSafe("Restore.CPU", delegate { if (CpuOpt != null) CpuOpt.RestoreProcessPriority(); });
            CameraControllerRef.Clear();
        }

        public static void FullRollbackToVanilla()
        {
            Config = Config ?? TurboConfig.Load();
            Config.ApplyProfile(TurboProfile.Vanilla);
            Config.ApplyVisualPreset(VisualPreset.Vanilla);
            DisableExperimentalOptimizations(Config);
            // Try every restoration even if another subsystem fails or has tripped.
            SafetyGuard.RunSafe("Rollback.Adaptive", delegate
            {
                if (Adaptive != null) Adaptive.Reset(GpuOpt, Config, DynRes);
                if (GpuOpt != null) GpuOpt.ResetAdaptiveOverrides();
            });
            SafetyGuard.RunSafe("Rollback.Camera", delegate
            {
                if (Profiler != null && (Benchmark == null || !Benchmark.IsRunning))
                    Profiler.DetachCameraCallbacks();
            });
            SafetyGuard.RunSafe("Rollback.DynamicResolution", delegate { if (DynRes != null) DynRes.ReleaseTarget(); });
            SafetyGuard.RunSafe("Rollback.Visual", delegate { if (Visual != null) Visual.RestoreVanilla(Config); });
            SafetyGuard.RunSafe("Rollback.GPU", delegate { if (GpuOpt != null) GpuOpt.RestoreVanilla(Config); });
            SafetyGuard.RunSafe("Rollback.CPU", delegate { if (CpuOpt != null) CpuOpt.RestoreProcessPriority(); });
            if (CpuOpt != null) CpuOpt.UpdateConfig(Config);
            StartupCleanups.UpdateConfig(Config);
            UiGcOptimizer.UpdateConfig(Config);
            FastFrustumCull.UpdateConfig(Config);
            TreeAtlasThrottle.UpdateConfig(Config);
            BuildingPropsCache.UpdateConfig(Config);
            NetLaneCache.UpdateConfig(Config);
            NetNameOverlayCull.UpdateConfig(Config);
            SelectiveShadowCaster.UpdateConfig(Config);
            BuildingPropsCache.ResetSessionCache();
            NetLaneCache.ResetSessionCache();
            SelectiveShadowCaster.ResetSessionCache();
            SafetyGuard.RunSafe("Rollback.RenderLoop", delegate { RenderLoop.ReleaseAllGpuResources(); });
            TreeInstancer.UpdateConfig(Config);
            TreeInstancer.ReleaseAllBuffers();
            VehicleLodInstancer.UpdateConfig(Config);
            VehicleLodInstancer.ReleaseAllBuffers();
            BuildingLodInstancer.UpdateConfig(Config);
            BuildingLodInstancer.ReleaseAllBuffers();
            BuildingDuplicateLodCull.UpdateConfig(Config);
            BuildingDuplicateLodCull.ResetSessionCache();
            RenderGroupRebuildPacer.UpdateConfig(Config);
            RenderGroupRebuildPacer.ResetSessionCache();
            TreeAtlasThrottle.ResetSessionCache();
            RenderLoop.UpdateConfig(Config);
            _activeRiskyOptimizations = 0;
            Config.Save();
            SafetyGuard.Log("Full Rollback to Vanilla: engine and experimental optimizations disabled; vanilla state restored.");
        }

        public static void ApplyAll()
        {
            if (Config == null) return;
            EnforceSafetyPolicy(Config);
            bool inGame = SimulationManager.exists && LoadingManager.exists && LoadingManager.instance.m_loadingComplete;
            if (inGame && Config.Enabled && Config.Profile != TurboProfile.Vanilla && !SafeModeActive &&
                GpuOpt != null && !GpuOpt.IsDynResCompatActive(Config) && DynRes == null)
                EnsureController(true);
            if (Profiler != null)
            {
                if (Config.Enabled && Config.Profile != TurboProfile.Vanilla)
                {
                    if (inGame)
                    {
                        Profiler.AttachCameraCallbacks();
#if RENDER_DIAG
                        CS1Turbo.Diagnostics.RenderDiagProfiler.AttachCameraCallbacks();
#endif
                    }
                }
                else if (Benchmark == null || !Benchmark.IsRunning)
                    Profiler.DetachCameraCallbacks();
            }
            RecordActivation(1, Config.Enabled && Config.EnableUiGcReduction, "Activating experimental UI GC Reduction");
            RecordActivation(2, Config.Enabled && Config.EnableFastFrustumCull, "Activating experimental Fast Frustum Intersect");
            RecordActivation(4, Config.Enabled && Config.EnableTreeAtlasThrottle, "Activating experimental Tree Atlas Throttle");
            RecordActivation(64, Config.Enabled && Config.EnableBuildingPropsCache, "Activating experimental Building Props Cache");
            RecordActivation(512, Config.Enabled && Config.EnableNetLaneCache, "Activating experimental Net Lane Cache");
            RecordActivation(1024, Config.Enabled && Config.EnableNetNameOverlayCull, "Activating experimental Net Street-Name Overlay Cull");
            RecordActivation(128, Config.Enabled && Config.EnableTreeInstancer, "Activating experimental GPU Tree Instancer");
            RecordActivation(2048, Config.Enabled && Config.EnableVehicleLodInstancer, "Activating experimental GPU Vehicle LOD Instancer");
            RecordActivation(4096, Config.Enabled && Config.EnableBuildingLodInstancer, "Activating experimental GPU Building LOD Instancer");
            RecordActivation(8192, Config.Enabled && Config.EnableBuildingDuplicateLodCull, "Activating experimental Duplicate Building LOD Cull");
            RecordActivation(16384, Config.Enabled && Config.EnableRenderGroupRebuildPacer, "Activating experimental RenderGroup Rebuild Pacer");
            RecordActivation(256, Config.Enabled && Config.EnableSelectiveShadowCaster, "Activating experimental Selective Shadow Caster");
            RecordActivation(8, Config.Enabled && Config.EnableHighProcessPriority, "Activating High Process Priority");
            RecordActivation(16, Config.Enabled && Config.EnableAdaptiveQuality, "Activating Adaptive Quality");
            RecordActivation(32, Config.Enabled && Config.EnableDynamicResolution, "Activating Dynamic Resolution");
            if ((!Config.Enabled || !Config.EnableAdaptiveQuality) && Adaptive != null)
                Adaptive.Reset(GpuOpt, Config, DynRes);
            if (CpuOpt != null)
            {
                CpuOpt.UpdateConfig(Config);
                CpuOpt.ApplyProcessPriority(Config);
            }
            StartupCleanups.UpdateConfig(Config);
            UiGcOptimizer.UpdateConfig(Config);
            FastFrustumCull.UpdateConfig(Config);
            TreeAtlasThrottle.UpdateConfig(Config);
            BuildingPropsCache.UpdateConfig(Config);
            NetLaneCache.UpdateConfig(Config);
            NetNameOverlayCull.UpdateConfig(Config);
            SelectiveShadowCaster.UpdateConfig(Config);
            TreeInstancer.UpdateConfig(Config);
            VehicleLodInstancer.UpdateConfig(Config);
            BuildingLodInstancer.UpdateConfig(Config);
            BuildingDuplicateLodCull.UpdateConfig(Config);
            RenderGroupRebuildPacer.UpdateConfig(Config);
            RenderLoop.UpdateConfig(Config);
            if (GpuOpt != null)
            {
                if (SafeModeActive) GpuOpt.RestoreVanilla(Config);
                else GpuOpt.ApplyStaticSettings(Config);
            }
            if (Visual != null) Visual.Apply(Config);
            if (DynRes != null)
            {
                if (GpuOpt != null && GpuOpt.IsDynResCompatActive(Config))
                    DynRes.ReleaseTarget();
                else
                    DynRes.ApplyScale((Config.Enabled && Config.EnableDynamicResolution) ? Config.ResolutionScale : 1.0f);
            }
        }
    }

    public class CS1TurboBehaviour : MonoBehaviour
    {
        private readonly TurboOverlay _overlay = new TurboOverlay();
        private readonly TurboPanel _panel = new TurboPanel();
        private CS1TurboGuiBehaviour _gui;

        private void Awake()
        {
            CS1TurboRuntime.EnsureController(false);
            _gui = gameObject.GetComponent<CS1TurboGuiBehaviour>();
            if (_gui == null) _gui = gameObject.AddComponent<CS1TurboGuiBehaviour>();
            _gui.Init(_overlay, _panel);
            _gui.enabled = false;
        }

        private void Update()
        {
            float dt = Time.unscaledDeltaTime;
            bool inGame = SimulationManager.exists && LoadingManager.exists && LoadingManager.instance.m_loadingComplete;

            if (!inGame)
            {
                if (_gui != null && _gui.enabled) _gui.enabled = false;
                if (CS1TurboRuntime.Benchmark != null)
                    CS1TurboRuntime.Benchmark.TryAutoLoadFromMenu(dt);
                return;
            }
#if RENDER_DIAG
            CS1Turbo.Diagnostics.RenderDiagProfiler.OnFrameStart(true);
            CS1Turbo.Diagnostics.RenderDiagProfiler.PollControls(dt);
#endif

            // Hotkeys: F9 (overlay), F10 or Ctrl+Shift+Y (panel) — avoids PowerToys Text Extractor (Ctrl+Shift+T)
            bool ctrlShift = (Input.GetKey(KeyCode.LeftControl) || Input.GetKey(KeyCode.RightControl)) &&
                             (Input.GetKey(KeyCode.LeftShift) || Input.GetKey(KeyCode.RightShift));
            if (Input.GetKeyDown(KeyCode.F9))
            {
                CS1TurboRuntime.Config.ShowOverlay = !CS1TurboRuntime.Config.ShowOverlay;
                CS1TurboRuntime.Config.Save();
            }
            bool allowF10 = !(CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsDynResCompatActive(CS1TurboRuntime.Config));
            if ((allowF10 && Input.GetKeyDown(KeyCode.F10)) || (ctrlShift && Input.GetKeyDown(KeyCode.Y)))
            {
                _panel.Visible = !_panel.Visible;
            }

            bool showGui = CS1TurboRuntime.Config != null && (CS1TurboRuntime.Config.ShowOverlay || _panel.Visible);
            if (_gui != null && _gui.enabled != showGui) _gui.enabled = showGui;
            bool benchRunning = CS1TurboRuntime.Benchmark != null && CS1TurboRuntime.Benchmark.IsRunning;
            bool needExtended = showGui || benchRunning;

            float resScale = CS1TurboRuntime.DynRes != null ? CS1TurboRuntime.DynRes.ActiveScale : 1.0f;
            CS1TurboRuntime.Profiler.OnFrameUpdate(CS1TurboRuntime.Config, resScale, needExtended);
            if (!CS1TurboRuntime.SafeModeActive) CS1TurboRuntime.GpuOpt.UpdatePerFrame(CS1TurboRuntime.Config);
            if (CS1TurboRuntime.Visual != null) CS1TurboRuntime.Visual.UpdatePeriodic(dt, CS1TurboRuntime.Config);
            CS1TurboRuntime.Adaptive.Update(dt, CS1TurboRuntime.Profiler.SmoothedFps, CS1TurboRuntime.Config, CS1TurboRuntime.GpuOpt, CS1TurboRuntime.DynRes);
            CS1TurboRuntime.Benchmark.Update(dt, CS1TurboRuntime.Profiler, CS1TurboRuntime.Config);
        }

        private void OnApplicationQuit()
        {
            SafetyGuard.RunSafe("Quit.RenderLoop", delegate { RenderLoop.ReleaseAllGpuResources(); });
            SafetyGuard.RunSafe("Quit.TreeInstancer", delegate { TreeInstancer.ReleaseAllBuffers(); });
            SafetyGuard.RunSafe("Quit.VehicleLodInstancer", delegate { VehicleLodInstancer.ReleaseAllBuffers(); });
            SafetyGuard.RunSafe("Quit.BuildingLodInstancer", delegate { BuildingLodInstancer.ReleaseAllBuffers(); });
            SafetyGuard.EndSessionCleanly();
        }
    }

    public class CS1TurboGuiBehaviour : MonoBehaviour
    {
        private TurboOverlay _overlay;
        private TurboPanel _panel;
        private readonly System.Action _onPanelChanged = OnPanelChanged;

        public void Init(TurboOverlay overlay, TurboPanel panel)
        {
            _overlay = overlay;
            _panel = panel;
        }

        private static void OnPanelChanged()
        {
            if (CS1TurboRuntime.Config != null) CS1TurboRuntime.Config.Save();
            CS1TurboRuntime.ApplyAll();
        }

        private void OnGUI()
        {
            if (_overlay == null || _panel == null || CS1TurboRuntime.Config == null || CS1TurboRuntime.Profiler == null) return;
            bool inGame = SimulationManager.exists && LoadingManager.exists && LoadingManager.instance.m_loadingComplete;
            if (!inGame) return;

            _overlay.Draw(CS1TurboRuntime.Config, CS1TurboRuntime.Profiler, CS1TurboRuntime.Adaptive, CS1TurboRuntime.Benchmark);
            _panel.Draw(CS1TurboRuntime.Config, CS1TurboRuntime.Profiler, CS1TurboRuntime.GpuOpt, CS1TurboRuntime.Adaptive, CS1TurboRuntime.DynRes, CS1TurboRuntime.Benchmark, _onPanelChanged);
        }
    }
}
