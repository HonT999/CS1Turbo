using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Text;
using ColossalFramework.Packaging;
using CS1Turbo.Optimizations;
using UnityEngine;

namespace CS1Turbo
{
    public class BenchRequest
    {
        public string ScenarioName = "Manual";
        public string SaveTitle = "AutoSave";
        public string Profile = "Balanced";
        public bool TurboEnabled = true;
        public bool AdaptiveEnabled = false;
        public bool DynamicResEnabled = false;
        public int TargetFps = 75;
        public int SimSpeed = 1;
        public int Iterations = 2;
        public float WarmupSec = 4.0f;
        public float MeasureSec = 10.0f;
        public bool AutoQuit = false;
        public int QualityLevel = -1; // -1 = keep current
        public int ShadowQuality = -1; // 0=Off,1=Hard,2=Soft
        public int ShadowDistance = -1;
        public int VSync = 0;
        public int UiGc = -1; // -1 = keep config, 0 = off, 1 = on
        public int FastFrustum = -1;
        public int TreeAtlas = -1;
        public int SelectiveShadowCaster = -1;
        public int BuildingPropsCache = -1;
        public int TreeInstancer = -1; // -1 = keep config, 0 = off, 1 = near-only, 2 = near+LOD
        public int TreeInstancerAllSources = -1; // -1 = keep config, 0 = off, 1 = on
        public int VehicleLodInstancer = -1; // -1 = keep config, 0 = off, 1 = on
        public int BuildingLodInstancer = -1; // -1 = keep config, 0 = off, 1 = on
        public int BuildingDuplicateLodCull = -1; // -1 = keep config, 0 = off, 1 = on
        public int RenderGroupRebuildPacer = -1; // -1 = keep config, 0 = off, 1 = on

        public void ApplyPhaseAOverrides(TurboConfig cfg)
        {
            if (cfg == null) return;
            if (UiGc == 0 || UiGc == 1) cfg.EnableUiGcReduction = UiGc == 1;
            if (FastFrustum == 0 || FastFrustum == 1) cfg.EnableFastFrustumCull = FastFrustum == 1;
            if (TreeAtlas == 0 || TreeAtlas == 1) cfg.EnableTreeAtlasThrottle = TreeAtlas == 1;
            if (SelectiveShadowCaster == 0 || SelectiveShadowCaster == 1) cfg.EnableSelectiveShadowCaster = SelectiveShadowCaster == 1;
            if (BuildingPropsCache == 0 || BuildingPropsCache == 1) cfg.EnableBuildingPropsCache = BuildingPropsCache == 1;
            if (TreeInstancer == 0)
            {
                cfg.EnableTreeInstancer = false;
            }
            else if (TreeInstancer == 1)
            {
                cfg.EnableTreeInstancer = true;
                cfg.EnableTreeInstancerLod = false;
            }
            else if (TreeInstancer == 2)
            {
                cfg.EnableTreeInstancer = true;
                cfg.EnableTreeInstancerLod = true;
            }
            if (TreeInstancerAllSources == 0 || TreeInstancerAllSources == 1) cfg.EnableTreeInstancerAllSources = TreeInstancerAllSources == 1;
            if (VehicleLodInstancer == 0 || VehicleLodInstancer == 1) cfg.EnableVehicleLodInstancer = VehicleLodInstancer == 1;
            if (BuildingLodInstancer == 0 || BuildingLodInstancer == 1) cfg.EnableBuildingLodInstancer = BuildingLodInstancer == 1;
            if (BuildingDuplicateLodCull == 0 || BuildingDuplicateLodCull == 1) cfg.EnableBuildingDuplicateLodCull = BuildingDuplicateLodCull == 1;
            if (RenderGroupRebuildPacer == 0 || RenderGroupRebuildPacer == 1) cfg.EnableRenderGroupRebuildPacer = RenderGroupRebuildPacer == 1;
        }

        public static void ApplyStartupOverrides(TurboConfig cfg)
        {
            BenchRequest req = TryLoad();
            if (cfg == null || req == null || (req.UiGc == -1 && req.FastFrustum == -1 && req.TreeAtlas == -1 && req.BuildingPropsCache == -1 && req.TreeInstancer == -1 && req.TreeInstancerAllSources == -1 && req.VehicleLodInstancer == -1 && req.BuildingLodInstancer == -1 && req.BuildingDuplicateLodCull == -1 && req.RenderGroupRebuildPacer == -1 && req.SelectiveShadowCaster == -1)) return;
            // Restart-required patches must see the scenario before installation.
            // Keep these overrides in memory; never save the benchmark config.
            cfg.Enabled = req.TurboEnabled;
            req.ApplyPhaseAOverrides(cfg);
        }

        public static string RequestPath
        {
            get { return Path.Combine(SafetyGuard.DataDir, "CS1Turbo_BenchRequest.json"); }
        }

        // Minimal dependency-free JSON line parser (C# 3.0 safe)
        public static BenchRequest TryLoad()
        {
            try
            {
                if (!File.Exists(RequestPath)) return null;
                string raw = File.ReadAllText(RequestPath);
                BenchRequest req = new BenchRequest();
                req.ScenarioName = GetStr(raw, "scenario", req.ScenarioName);
                req.SaveTitle = GetStr(raw, "save", req.SaveTitle);
                req.Profile = GetStr(raw, "profile", req.Profile);
                req.TurboEnabled = GetBool(raw, "turbo", req.TurboEnabled);
                req.AdaptiveEnabled = GetBool(raw, "adaptive", req.AdaptiveEnabled);
                req.DynamicResEnabled = GetBool(raw, "dynres", req.DynamicResEnabled);
                req.TargetFps = GetInt(raw, "targetFps", req.TargetFps);
                req.Iterations = GetInt(raw, "iterations", req.Iterations);
                req.SimSpeed = Math.Max(1, Math.Min(3, GetInt(raw, "simSpeed", req.SimSpeed)));
                req.WarmupSec = GetFloat(raw, "warmupSec", req.WarmupSec);
                req.MeasureSec = GetFloat(raw, "measureSec", req.MeasureSec);
                req.AutoQuit = GetBool(raw, "autoQuit", req.AutoQuit);
                req.QualityLevel = GetInt(raw, "qualityLevel", req.QualityLevel);
                req.ShadowQuality = GetInt(raw, "shadowQuality", req.ShadowQuality);
                req.ShadowDistance = GetInt(raw, "shadowDistance", req.ShadowDistance);
                req.VSync = GetInt(raw, "vsync", req.VSync);
                req.UiGc = GetOptionalToggle(raw, "uiGc");
                req.FastFrustum = GetOptionalToggle(raw, "fastFrustum");
                req.TreeAtlas = GetOptionalToggle(raw, "treeAtlas");
                req.BuildingPropsCache = GetOptionalToggle(raw, "buildingPropsCache");
                req.SelectiveShadowCaster = GetOptionalToggle(raw, "selectiveShadowCaster");
                req.TreeInstancer = GetOptionalTriState(raw, "treeInstancer");
                req.TreeInstancerAllSources = GetOptionalToggle(raw, "treeInstancerAllSources");
                req.VehicleLodInstancer = GetOptionalToggle(raw, "vehicleLodInstancer");
                req.BuildingLodInstancer = GetOptionalToggle(raw, "buildingLodInstancer");
                req.BuildingDuplicateLodCull = GetOptionalToggle(raw, "buildingDuplicateLodCull");
                req.RenderGroupRebuildPacer = GetOptionalToggle(raw, "renderGroupRebuildPacer");
                return req;
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("BenchRequest.TryLoad", ex);
                return null;
            }
        }

        private static int GetOptionalTriState(string json, string key)
        {
            string value = GetRawValue(json, key);
            if (value == null) return -1;
            bool enabled;
            if (bool.TryParse(value, out enabled)) return enabled ? 2 : 0;
            int flag;
            return int.TryParse(value, NumberStyles.Integer, CultureInfo.InvariantCulture, out flag) &&
                (flag == 0 || flag == 1 || flag == 2) ? flag : -1;
        }

        private static int GetOptionalToggle(string json, string key)
        {
            string value = GetRawValue(json, key);
            bool enabled;
            if (bool.TryParse(value, out enabled)) return enabled ? 1 : 0;
            int flag;
            return int.TryParse(value, NumberStyles.Integer, CultureInfo.InvariantCulture, out flag) &&
                (flag == 0 || flag == 1) ? flag : -1;
        }

        private static string GetRawValue(string json, string key)
        {
            string token = "\"" + key + "\"";
            int idx = json.IndexOf(token, StringComparison.OrdinalIgnoreCase);
            if (idx < 0) return null;
            int colon = json.IndexOf(':', idx + token.Length);
            if (colon < 0) return null;
            int start = colon + 1;
            while (start < json.Length && (json[start] == ' ' || json[start] == '\t')) start++;
            if (start >= json.Length) return null;
            if (json[start] == '"')
            {
                int end = json.IndexOf('"', start + 1);
                return end > start ? json.Substring(start + 1, end - start - 1) : null;
            }
            int e = start;
            while (e < json.Length && json[e] != ',' && json[e] != '}' && json[e] != '\r' && json[e] != '\n') e++;
            return json.Substring(start, e - start).Trim();
        }

        private static string GetStr(string json, string key, string def) { string v = GetRawValue(json, key); return v != null ? v : def; }
        private static bool GetBool(string json, string key, bool def) { string v = GetRawValue(json, key); bool b; return (v != null && bool.TryParse(v, out b)) ? b : def; }
        private static int GetInt(string json, string key, int def) { string v = GetRawValue(json, key); int i; return (v != null && int.TryParse(v, NumberStyles.Integer, CultureInfo.InvariantCulture, out i)) ? i : def; }
        private static float GetFloat(string json, string key, float def) { string v = GetRawValue(json, key); float f; return (v != null && float.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out f)) ? f : def; }
    }

    public class BenchmarkRunner
    {
        private enum BenchState { Idle, Warmup, Measuring, Done }

        private BenchState _state = BenchState.Idle;
        private BenchRequest _req;
        private int _iter = 0;
        private bool _activePhase = false; // false = Paused, true = requested simulation speed
        private float _phaseTimer = 0f;
        private int _warmupFrames = 0;
        private readonly List<string> _csvLines = new List<string>();
        private readonly List<string> _jsonEntries = new List<string>();
        private string _status = "Idle";
        private bool _autoLoadTriggered = false;
        private float _menuWaitTimer = 0f;

        // Deterministic camera pose anchored to city center (computed on first run from existing buildings)
        private Vector3 _fixedPos = Vector3.zero;
        private Vector2 _fixedAngle = new Vector2(0f, 38f);
        private float _fixedSize = 620f;
        private bool _poseCaptured = false;
        private bool _cameraSnapped = false;

        public bool IsRunning { get { return _state == BenchState.Warmup || _state == BenchState.Measuring; } }
        public string Status { get { return _status; } }

        public void TryAutoLoadFromMenu(float dt)
        {
            if (_autoLoadTriggered) return;
            if (!LoadingManager.exists || !LoadingManager.instance.m_essentialScenesLoaded || LoadingManager.instance.m_currentlyLoading)
                return;

            MainMenu mm = UnityEngine.Object.FindObjectOfType<MainMenu>();
            if (mm == null) return;

            _menuWaitTimer += dt;
            if (_menuWaitTimer < 2.0f) return;

            BenchRequest req = BenchRequest.TryLoad();
            if (req == null)
            {
                _autoLoadTriggered = true;
                return;
            }
            _autoLoadTriggered = true;
            SafetyGuard.Log("Auto-benchmark request detected: scenario=" + req.ScenarioName + ", save=" + req.SaveTitle);

            SafetyGuard.RunSafe("Benchmark.AutoLoad", delegate
            {
                MethodInfo mi = typeof(MainMenu).GetMethod("AutoContinue", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
                if (mi == null)
                    mi = typeof(MainMenu).GetMethod("Continue", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
                if (mi != null)
                {
                    mi.Invoke(mm, null);
                    SafetyGuard.Log("Triggered MainMenu." + mi.Name + "() for scenario=" + req.ScenarioName);
                }
                else
                {
                    SafetyGuard.Log("Auto-load could not find MainMenu.AutoContinue or Continue.");
                }
            });
        }

        public void CheckPendingInGameRequest(TurboConfig cfg, GpuOptimizer gpu, AdaptiveQualityEngine adaptive, DynamicResolution dynRes)
        {
            BenchRequest req = BenchRequest.TryLoad();
            if (req == null) return;
            // Set QualityLevel/VSync/ShadowQuality FIRST so CS1Turbo overrides aren't wiped by SetQualityLevel
            QualitySettings.vSyncCount = req.VSync;
            if (req.QualityLevel >= 0) QualitySettings.SetQualityLevel(req.QualityLevel, true);
            if (req.ShadowQuality >= 0)
            {
                if (req.ShadowQuality == 0) QualitySettings.shadows = ShadowQuality.Disable;
                else if (req.ShadowQuality == 1) QualitySettings.shadows = ShadowQuality.HardOnly;
                else QualitySettings.shadows = ShadowQuality.All;
            }
            if (req.ShadowDistance > 0) QualitySettings.shadowDistance = req.ShadowDistance;

            // Apply requested scenario settings
            TurboProfile prof;
            try { prof = (TurboProfile)Enum.Parse(typeof(TurboProfile), req.Profile, true); }
            catch { prof = TurboProfile.Balanced; }
            cfg.ApplyProfile(prof);
            cfg.Enabled = req.TurboEnabled;
            cfg.EnableAdaptiveQuality = req.AdaptiveEnabled;
            cfg.EnableDynamicResolution = req.DynamicResEnabled;
            cfg.TargetFps = req.TargetFps;
            req.ApplyPhaseAOverrides(cfg);
            CS1TurboRuntime.EnforceSafetyPolicy(cfg);
            UiGcOptimizer.UpdateConfig(cfg);
            FastFrustumCull.UpdateConfig(cfg);
            TreeAtlasThrottle.UpdateConfig(cfg);
            CS1Turbo.Optimizations.BuildingPropsCache.UpdateConfig(cfg);
            CS1Turbo.Optimizations.TreeInstancer.UpdateConfig(cfg);
            CS1Turbo.Optimizations.VehicleLodInstancer.UpdateConfig(cfg);
            CS1Turbo.Optimizations.BuildingLodInstancer.UpdateConfig(cfg);
            CS1Turbo.Optimizations.RenderGroupRebuildPacer.UpdateConfig(cfg);
            CS1Turbo.Optimizations.SelectiveShadowCaster.UpdateConfig(cfg);
            if (!req.TurboEnabled)
            {
                gpu.RestoreVanilla();
                if (CS1TurboRuntime.Visual != null) CS1TurboRuntime.Visual.RestoreVanilla();
                if (dynRes != null) dynRes.ApplyScale(1.0f);
            }
            else
            {
                adaptive.Reset(gpu, cfg, dynRes);
                if (CS1TurboRuntime.SafeModeActive) gpu.RestoreVanilla();
                else gpu.ApplyStaticSettings(cfg);
                if (CS1TurboRuntime.Visual != null) CS1TurboRuntime.Visual.Apply(cfg);
            }

            // Apply the same safety gates and activation diagnostics as interactive changes.
            CS1TurboRuntime.ApplyAll();
            StartBenchmark(req);
        }

        public void StartManual(TurboConfig cfg)
        {
            BenchRequest req = new BenchRequest();
            req.ScenarioName = cfg.Enabled ? ("CS1Turbo_" + cfg.Profile.ToString() + (cfg.EnableAdaptiveQuality ? "_Adaptive" : "")) : "Vanilla_Manual";
            req.TurboEnabled = cfg.Enabled;
            req.AdaptiveEnabled = cfg.EnableAdaptiveQuality;
            req.DynamicResEnabled = cfg.EnableDynamicResolution;
            req.TargetFps = cfg.TargetFps;
            req.Iterations = 2;
            req.WarmupSec = 3.0f;
            req.MeasureSec = 10.0f;
            req.AutoQuit = false;
            StartBenchmark(req);
        }

        private void StartBenchmark(BenchRequest req)
        {
            req.SimSpeed = Math.Max(1, Math.Min(3, req.SimSpeed));
            _req = req;
            _warmupFrames = 0;
            _iter = 0;
            _activePhase = false;
            _phaseTimer = 0f;
            _cameraSnapped = false;
            _csvLines.Clear();
            _jsonEntries.Clear();
            _csvLines.Add("scenario,iteration,phase,avg_fps,min_fps,low_1pct_fps,low_01pct_fps,frame_time_ms,sim_step_ms,render_submit_ms,sim_ticks_s,draw_total,draw_default,draw_lod,draw_batched,draw_overlay,heap_mb,workingset_mb,gc_kb_s,cpu_total_pct,cpu_max_core_pct,gpu_3d_pct,vram_ded_mb,vram_shared_mb,shadow_cascades,shadow_dist,res_scale,bottleneck");
            CaptureCityCenterPose();
            ApplyPhaseState();
            _state = BenchState.Warmup;
            _status = "Warmup iter 1 (Paused)";
            SafetyGuard.Log("Benchmark started: " + req.ScenarioName + " (" + req.Iterations + " iters x 2 phases)");
        }

        private void CaptureCityCenterPose()
        {
            if (_poseCaptured) return;
            _poseCaptured = true;
            SafetyGuard.RunSafe("Benchmark.CityPose", delegate
            {
                if (BuildingManager.exists)
                {
                    Vector3 sum = Vector3.zero;
                    int cnt = 0;
                    Building[] buf = BuildingManager.instance.m_buildings.m_buffer;
                    for (int i = 1; i < buf.Length; i++)
                    {
                        if ((buf[i].m_flags & Building.Flags.Created) != 0)
                        {
                            sum += buf[i].m_position;
                            cnt++;
                        }
                    }
                    if (cnt > 0)
                    {
                        _fixedPos = sum / cnt;
                        _fixedPos.y = Mathf.Max(0f, _fixedPos.y);
                    }
                }
                _fixedAngle = new Vector2(22f, 36f);
                _fixedSize = 620f;
                SafetyGuard.Log("Benchmark fixed camera pose: pos=" + _fixedPos + " angle=" + _fixedAngle + " size=" + _fixedSize);
            });
        }

        private void LockCamera()
        {
            CameraController cc = CameraControllerRef.Get();
            if (cc == null) return;
            cc.m_targetPosition = _fixedPos;
            cc.m_targetAngle = _fixedAngle;
            cc.m_targetSize = _fixedSize;
            if (!_cameraSnapped)
            {
                cc.m_currentPosition = _fixedPos;
                cc.m_currentAngle = _fixedAngle;
                cc.m_currentSize = _fixedSize;
                _cameraSnapped = true;
            }
        }

        private void ApplyPhaseState()
        {
            if (!SimulationManager.exists) return;
            if (!_activePhase)
            {
                // Setting SelectedSimulationSpeed clears SimulationPaused in the game.
                SimulationManager.instance.SelectedSimulationSpeed = _req.SimSpeed;
                SimulationManager.instance.SimulationPaused = true;
                SimulationManager.instance.ForcedSimulationPaused = true;
            }
            else
            {
                SimulationManager.instance.ForcedSimulationPaused = false;
                SimulationManager.instance.SimulationPaused = false;
                SimulationManager.instance.SelectedSimulationSpeed = _req.SimSpeed;
            }
        }

        public void Update(float dt, Profiler profiler, TurboConfig cfg)
        {
            if (!IsRunning) return;
            LockCamera();
            // The first loading frames can span seconds and are rejected by Profiler.
            // Never let those same frames consume warmup or an entire measurement.
            if (!(dt > 0f && dt <= 1.0f)) return;
            _phaseTimer += dt;

            string phaseName = _activePhase ? "Active" + _req.SimSpeed + "x" : "Paused";
            if (_state == BenchState.Warmup)
            {
                _warmupFrames++;
                _status = _req.ScenarioName + " | Warmup " + (_iter + 1) + "/" + _req.Iterations + " (" + phaseName + ") " + Mathf.CeilToInt(_req.WarmupSec - _phaseTimer) + "s";
                if (_phaseTimer >= _req.WarmupSec && _warmupFrames >= 2 && profiler.HasValidFrames)
                {
                    _phaseTimer = 0f;
                    profiler.ResetRingBuffer();
                    profiler.StartRecording();
                    _state = BenchState.Measuring;
                }
            }
            else if (_state == BenchState.Measuring)
            {
                _status = _req.ScenarioName + " | Run " + (_iter + 1) + "/" + _req.Iterations + " (" + phaseName + ") " + Mathf.CeilToInt(_req.MeasureSec - _phaseTimer) + "s";
                if (_phaseTimer >= _req.MeasureSec && profiler.RecordedFrameCount > 0 && profiler.HasValidFrames)
                {
                    float[] raw;
                    ProfilerSnapshot snap = profiler.StopRecording(out raw);
                    RecordSample(phaseName, _iter + 1, snap);

                    // Advance: Paused -> Active at requested speed -> next iter
                    if (!_activePhase)
                    {
                        _activePhase = true;
                    }
                    else
                    {
                        _activePhase = false;
                        _iter++;
                    }

                    if (_iter >= _req.Iterations)
                    {
                        FinishBenchmark(cfg);
                    }
                    else
                    {
                        ApplyPhaseState();
                        _phaseTimer = 0f;
                        _warmupFrames = 0;
                        _state = BenchState.Warmup;
                    }
                }
            }
        }

        private static string SanitizeScenarioName(string raw)
        {
            if (String.IsNullOrEmpty(raw)) return "Manual";
            StringBuilder sb = new StringBuilder(Math.Min(raw.Length, 64));
            for (int i = 0; i < raw.Length && sb.Length < 64; i++)
            {
                char c = raw[i];
                if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-')
                    sb.Append(c);
            }
            return sb.Length > 0 ? sb.ToString() : "Manual";
        }

        private static string SanitizeCsvCell(string val)
        {
            if (String.IsNullOrEmpty(val)) return "";
            char c = val[0];
            if (c == '=' || c == '+' || c == '-' || c == '@' || c == '\t' || c == '\r')
                return "'" + val;
            return val;
        }

        private void RecordSample(string phase, int iteration, ProfilerSnapshot s)
        {
            string safeScenario = SanitizeScenarioName(_req.ScenarioName);
            CultureInfo ci = CultureInfo.InvariantCulture;
            string line = string.Format(ci,
                "{0},{1},{2},{3:F2},{4:F2},{5:F2},{6:F2},{7:F3},{8:F3},{9:F3},{10:F2},{11},{12},{13},{14},{15},{16:F1},{17:F1},{18:F1},{19:F1},{20:F1},{21:F1},{22:F1},{23:F1},{24},{25:F1},{26:F3},\"{27}\"",
                SanitizeCsvCell(safeScenario), iteration, phase,
                s.AvgFps, s.MinFps, s.OnePercentLowFps, s.ZeroOnePercentLowFps, s.FrameTimeMs,
                s.SimStepMs, s.RenderSubmitMs, s.SimTicksPerSec,
                s.TotalDrawCalls, s.DefaultDrawCalls, s.LodDrawCalls, s.BatchedDrawCalls, s.OverlayDrawCalls,
                s.ManagedHeapMB, s.WorkingSetMB, s.GcAllocKBPerSec,
                s.CpuTotalPct, s.CpuMaxCorePct, s.Gpu3DPct, s.VramDedicatedMB, s.VramSharedMB,
                s.ShadowCascades, s.ShadowDistance, s.CurrentResScale,
                s.Bottleneck);
            _csvLines.Add(line);

            StringBuilder j = new StringBuilder();
            j.Append("{\"scenario\":\"").Append(Profiler.EscapeJson(_req.ScenarioName)).Append("\",");
            j.Append("\"iteration\":").Append(iteration).Append(",");
            j.Append("\"phase\":\"").Append(phase).Append("\",");
            j.Append("\"avg_fps\":").Append(s.AvgFps.ToString("F2", ci)).Append(",");
            j.Append("\"min_fps\":").Append(s.MinFps.ToString("F2", ci)).Append(",");
            j.Append("\"low_1pct_fps\":").Append(s.OnePercentLowFps.ToString("F2", ci)).Append(",");
            j.Append("\"low_01pct_fps\":").Append(s.ZeroOnePercentLowFps.ToString("F2", ci)).Append(",");
            j.Append("\"frame_time_ms\":").Append(s.FrameTimeMs.ToString("F3", ci)).Append(",");
            j.Append("\"sim_step_ms\":").Append(s.SimStepMs.ToString("F3", ci)).Append(",");
            j.Append("\"render_submit_ms\":").Append(s.RenderSubmitMs.ToString("F3", ci)).Append(",");
            j.Append("\"sim_ticks_s\":").Append(s.SimTicksPerSec.ToString("F2", ci)).Append(",");
            j.Append("\"draw_total\":").Append(s.TotalDrawCalls).Append(",");
            j.Append("\"draw_default\":").Append(s.DefaultDrawCalls).Append(",");
            j.Append("\"draw_lod\":").Append(s.LodDrawCalls).Append(",");
            j.Append("\"draw_batched\":").Append(s.BatchedDrawCalls).Append(",");
            j.Append("\"draw_overlay\":").Append(s.OverlayDrawCalls).Append(",");
            j.Append("\"heap_mb\":").Append(s.ManagedHeapMB.ToString("F1", ci)).Append(",");
            j.Append("\"workingset_mb\":").Append(s.WorkingSetMB.ToString("F1", ci)).Append(",");
            j.Append("\"gc_kb_s\":").Append(s.GcAllocKBPerSec.ToString("F1", ci)).Append(",");
            j.Append("\"cpu_total_pct\":").Append(s.CpuTotalPct.ToString("F1", ci)).Append(",");
            j.Append("\"cpu_max_core_pct\":").Append(s.CpuMaxCorePct.ToString("F1", ci)).Append(",");
            j.Append("\"gpu_3d_pct\":").Append(s.Gpu3DPct.ToString("F1", ci)).Append(",");
            j.Append("\"vram_ded_mb\":").Append(s.VramDedicatedMB.ToString("F1", ci)).Append(",");
            j.Append("\"vram_shared_mb\":").Append(s.VramSharedMB.ToString("F1", ci)).Append(",");
            j.Append("\"shadow_cascades\":").Append(s.ShadowCascades).Append(",");
            j.Append("\"shadow_dist\":").Append(s.ShadowDistance.ToString("F1", ci)).Append(",");
            j.Append("\"res_scale\":").Append(s.CurrentResScale.ToString("F3", ci)).Append(",");
            j.Append("\"bottleneck\":\"").Append(Profiler.EscapeJson(s.Bottleneck)).Append("\"}");
            _jsonEntries.Add(j.ToString());
            SafetyGuard.Log("Bench sample [" + _req.ScenarioName + " #" + iteration + " " + phase + "]: Avg=" + s.AvgFps.ToString("F1") + " FPS, 1%=" + s.OnePercentLowFps.ToString("F1") + ", DC=" + s.TotalDrawCalls + ", GPU=" + s.Gpu3DPct.ToString("F0") + "%, VRAM=" + s.VramDedicatedMB.ToString("F0") + "MB");
        }

        private void FinishBenchmark(TurboConfig cfg)
        {
            _state = BenchState.Done;
            string safeScenario = SanitizeScenarioName(_req.ScenarioName);
            string ts = DateTime.Now.ToString("yyyyMMdd_HHmmss");
            string csvPath = Path.Combine(SafetyGuard.ExportDir, "bench_" + safeScenario + "_" + ts + ".csv");
            string jsonPath = Path.Combine(SafetyGuard.ExportDir, "bench_" + safeScenario + "_" + ts + ".json");
            StringBuilder jb = new StringBuilder();
            jb.AppendLine("[");
            for (int i = 0; i < _jsonEntries.Count; i++)
            {
                jb.Append("  ").Append(_jsonEntries[i]).AppendLine(i + 1 < _jsonEntries.Count ? "," : "");
            }
            jb.AppendLine("]");
            bool saved = SafetyGuard.RunSafe("Benchmark.SaveResults", delegate
            {
                File.WriteAllLines(csvPath, _csvLines.ToArray());
                File.WriteAllText(jsonPath, jb.ToString());
            });
            _status = saved ? ("Saved: " + Path.GetFileName(csvPath)) : "Save failed (see log)";
            if (saved) SafetyGuard.Log("Benchmark finished! CSV=" + csvPath + " JSON=" + jsonPath);

            // Clean drop-file so next launch doesn't re-run accidentally
            try
            {
                if (File.Exists(BenchRequest.RequestPath))
                {
                    File.Delete(BenchRequest.RequestPath);
                }
            }
            catch { }

            if (_req.AutoQuit)
            {
                SafetyGuard.Log("AutoQuit enabled — exiting Cities.exe cleanly.");
                Application.Quit();
            }
        }
    }
}
