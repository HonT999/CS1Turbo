#if ALLOC_DIAG
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Text;
using ColossalFramework.UI;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo
{
    /// <summary>
    /// ALLOC_DIAG v2 (#if ALLOC_DIAG only; 0 overhead in normal builds).
    /// - Exclusive-stack attribution prevents double-counting nested Main-thread calls.
    /// - Targets BehaviourUpdater/UiUpdater, vanilla render pipeline, and safe UI-only mod hooks.
    /// - Includes a controlled in-session A/B toggle test (WatchIt and other UI widgets)
    ///   with ZERO extra restarts and ZERO save/dependency changes.
    /// - Flushes CS1Turbo_AllocProfile.csv once on LevelUnloading (zero disk I/O during capture).
    /// </summary>
    public static class AllocProfiler
    {
        private enum Phase { Idle, Warmup, PausedBase, PausedNoWatchIt, PausedNoOtherUi, Active, Done }

        private const int MaxBuckets = 32;
        private const int MaxDepth = 16;
        private const float WarmupSec = 5.0f;
        private const float PausedBaseSec = 15.0f;
        private const float AbPhaseSec = 10.0f;
        private const float ActiveSec = 20.0f;

        private static readonly string[] _names = new string[MaxBuckets];
        private static readonly string[] _categories = new string[MaxBuckets];
        private static readonly long[] _exclPaused = new long[MaxBuckets];
        private static readonly long[] _inclPaused = new long[MaxBuckets];
        private static readonly int[] _callsPaused = new int[MaxBuckets];
        private static readonly int[] _hitsPaused = new int[MaxBuckets];
        private static readonly long[] _exclActive = new long[MaxBuckets];
        private static readonly int[] _callsActive = new int[MaxBuckets];
        private static readonly int[] _hitsActive = new int[MaxBuckets];
        private static readonly object _simLock = new object();

        // Fixed-size exclusive call stack (Main thread only)
        private static readonly int[] _stackBucket = new int[MaxDepth];
        private static readonly long[] _stackStart = new long[MaxDepth];
        private static readonly long[] _stackChild = new long[MaxDepth];
        private static int _stackDepth = 0;

        private static volatile int _phase = (int)Phase.Idle;
        private static float _phaseTimer = 0f;
        private static float _pausedBaseElapsed = 0f;
        private static float _noWatchItElapsed = 0f;
        private static float _noOtherUiElapsed = 0f;
        private static float _activeElapsed = 0f;
        private static long _totalPausedBaseBytes = 0;
        private static long _totalNoWatchItBytes = 0;
        private static long _totalNoOtherUiBytes = 0;
        private static long _totalActiveBytes = 0;
        private static long _lastHeapBytes = 0;
        private static bool _hasLastHeap = false;
        private static bool _forcedPauseApplied = false;
        private static bool _prevForcedPause = false;
        private static bool _installed = false;
        private static bool _flushed = false;
        private static int _bucketCount = 0;

        // Temporary A/B disabled UI MonoBehaviours (always restored!)
        private static readonly List<MonoBehaviour> _disabledWatchIt = new List<MonoBehaviour>(16);
        private static readonly List<MonoBehaviour> _disabledOtherUi = new List<MonoBehaviour>(32);
        private static int _toggledWatchItCount = 0;
        private static int _toggledOtherUiCount = 0;

        private static readonly string[] _otherUiTypeNames = new string[]
        {
            "FindIt.GUI.UISearchBox",
            "UnifiedUI.GUI.FloatingButton",
            "UnifiedUI.GUI.MainPanel",
            "MoveIt.UIMoveItButton",
            "TrafficManager.U.UFloatingTooltip",
            "TrafficManager.UI.MainMenu.StatsLabel"
        };

        // Bucket indices
        private static int _idxBuUpdate = -1;
        private static int _idxBuLate = -1;
        private static int _idxUiUpdComp = -1;
        private static int _idxUiLateComp = -1;
        private static int _idxUiRender = -1;
        private static int _idxBuildingEnd = -1;
        private static int _idxNetEnd = -1;
        private static int _idxVehicleEnd = -1;
        private static int _idxTreeEnd = -1;
        private static int _idxTerrainEnd = -1;
        private static int _idxPropEnd = -1;
        private static int _idxCitizenEnd = -1;
        private static int _idxWatchMgr = -1;
        private static int _idxWatchGauge = -1;
        private static int _idxWatchWarn = -1;
        private static int _idxWatchLimit = -1;
        private static int _idxWatchProb = -1;
        private static int _idxUuiFloat = -1;
        private static int _idxUuiMain = -1;
        private static int _idxFindItSearch = -1;
        private static int _idxMoveItUpd = -1;
        private static int _idxMoveItGui = -1;
        private static int _idxTmpeTip = -1;
        private static int _idxTmpeStats = -1;
        private static int _idxTurboUpdate = -1;
        private static int _idxSimStep = -1;
        private static int _idxBeforeTick = -1;
        private static int _idxAfterTick = -1;

        public static bool IsMeasuring
        {
            get
            {
                int p = _phase;
                return p == (int)Phase.PausedBase || p == (int)Phase.Active;
            }
        }

        private static int Register(string name, string category)
        {
            int idx = _bucketCount++;
            _names[idx] = name;
            _categories[idx] = category;
            return idx;
        }

        private static Type FindType(string fullName)
        {
            Assembly[] asms = AppDomain.CurrentDomain.GetAssemblies();
            for (int i = 0; i < asms.Length; i++)
            {
                try
                {
                    Type t = asms[i].GetType(fullName, false);
                    if (t != null) return t;
                }
                catch { }
            }
            return null;
        }

        private static void TryPatch(Harmony harmony, Type targetType, string methodName, int bucketIdx, string prefixName, string postfixName)
        {
            try
            {
                if (targetType == null || bucketIdx < 0) return;
                BindingFlags flags = BindingFlags.Instance | BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.DeclaredOnly;
                MethodInfo[] methods = targetType.GetMethods(flags);
                MethodInfo target = null;
                for (int i = 0; i < methods.Length; i++)
                {
                    if (methods[i].Name == methodName && !methods[i].IsAbstract)
                    {
                        target = methods[i];
                        break;
                    }
                }
                if (target == null)
                {
                    SafetyGuard.Log("AllocProfiler skip (method missing): " + targetType.FullName + "." + methodName);
                    return;
                }
                MethodInfo pre = typeof(AllocProfiler).GetMethod(prefixName, BindingFlags.Static | BindingFlags.NonPublic);
                MethodInfo post = typeof(AllocProfiler).GetMethod(postfixName, BindingFlags.Static | BindingFlags.NonPublic);
                harmony.Patch(target, new HarmonyMethod(pre), new HarmonyMethod(post), null, null);
                SafetyGuard.Log("AllocProfiler hooked " + targetType.FullName + "." + methodName);
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("AllocProfiler.Patch." + methodName, ex);
            }
        }

        public static void InstallPatches(Harmony harmony)
        {
            if (_installed || harmony == null) return;
            _installed = true;

            _idxBuUpdate = Register("BehaviourUpdater.Updater.Update", "FPSBooster");
            _idxBuLate = Register("BehaviourUpdater.Updater.LateUpdate", "FPSBooster");
            _idxUiUpdComp = Register("BehaviourUpdater.UiUpdater.UpdateComponents", "FPSBooster-UI");
            _idxUiLateComp = Register("BehaviourUpdater.UiUpdater.LateUpdateComponents", "FPSBooster-UI");

            _idxUiRender = Register("UIView.Render", "Vanilla-UI");
            _idxBuildingEnd = Register("BuildingManager.EndRenderingImpl", "Vanilla-Render");
            _idxNetEnd = Register("NetManager.EndRenderingImpl", "Vanilla-Render");
            _idxVehicleEnd = Register("VehicleManager.EndRenderingImpl", "Vanilla-Render");
            _idxTreeEnd = Register("TreeManager.EndRenderingImpl", "Vanilla-Render");
            _idxTerrainEnd = Register("TerrainManager.EndRenderingImpl", "Vanilla-Render");
            _idxPropEnd = Register("PropManager.EndRenderingImpl", "Vanilla-Render");
            _idxCitizenEnd = Register("CitizenManager.EndRenderingImpl", "Vanilla-Render");

            _idxWatchMgr = Register("WatchIt.ModManager.Update", "Mod-WatchIt");
            _idxWatchGauge = Register("WatchIt.GaugePanel.UpdateUI", "Mod-WatchIt");
            _idxWatchWarn = Register("WatchIt.WarningPanel.UpdateUI", "Mod-WatchIt");
            _idxWatchLimit = Register("WatchIt.LimitPanel.UpdateUI", "Mod-WatchIt");
            _idxWatchProb = Register("WatchIt.ProblemPanel.UpdateUI", "Mod-WatchIt");
            _idxUuiFloat = Register("UnifiedUI.FloatingButton.Update", "Mod-UUI");
            _idxUuiMain = Register("UnifiedUI.MainPanel.Update", "Mod-UUI");
            _idxFindItSearch = Register("FindIt.UISearchBox.OnGUI", "Mod-FindIt");
            _idxMoveItUpd = Register("MoveIt.UIMoveItButton.Update", "Mod-MoveIt");
            _idxMoveItGui = Register("MoveIt.UIMoveItButton.OnGUI", "Mod-MoveIt");
            _idxTmpeTip = Register("TMPE.UFloatingTooltip.Update", "Mod-TMPE");
            _idxTmpeStats = Register("TMPE.StatsLabel.Update", "Mod-TMPE");

            _idxTurboUpdate = Register("CS1TurboBehaviour.Update", "CS1Turbo");
            _idxSimStep = Register("SimulationManager.SimulationStep", "SimThread");
            _idxBeforeTick = Register("ThreadingWrapper.OnBeforeSimulationTick", "SimThread-Mods");
            _idxAfterTick = Register("ThreadingWrapper.OnAfterSimulationTick", "SimThread-Mods");

            TryPatch(harmony, FindType("BehaviourUpdater.Updater"), "Update", _idxBuUpdate, "PreBuUpdate", "PostMain");
            TryPatch(harmony, FindType("BehaviourUpdater.Updater"), "LateUpdate", _idxBuLate, "PreBuLate", "PostMain");
            TryPatch(harmony, FindType("BehaviourUpdater.UiUpdater"), "UpdateComponents", _idxUiUpdComp, "PreUiUpdComp", "PostMain");
            TryPatch(harmony, FindType("BehaviourUpdater.UiUpdater"), "LateUpdateComponents", _idxUiLateComp, "PreUiLateComp", "PostMain");

            TryPatch(harmony, typeof(UIView), "Render", _idxUiRender, "PreUiRender", "PostMain");
            TryPatch(harmony, typeof(BuildingManager), "EndRenderingImpl", _idxBuildingEnd, "PreBuildingEnd", "PostMain");
            TryPatch(harmony, typeof(NetManager), "EndRenderingImpl", _idxNetEnd, "PreNetEnd", "PostMain");
            TryPatch(harmony, typeof(VehicleManager), "EndRenderingImpl", _idxVehicleEnd, "PreVehicleEnd", "PostMain");
            TryPatch(harmony, typeof(TreeManager), "EndRenderingImpl", _idxTreeEnd, "PreTreeEnd", "PostMain");
            TryPatch(harmony, typeof(TerrainManager), "EndRenderingImpl", _idxTerrainEnd, "PreTerrainEnd", "PostMain");
            TryPatch(harmony, typeof(PropManager), "EndRenderingImpl", _idxPropEnd, "PrePropEnd", "PostMain");
            TryPatch(harmony, typeof(CitizenManager), "EndRenderingImpl", _idxCitizenEnd, "PreCitizenEnd", "PostMain");

            TryPatch(harmony, FindType("WatchIt.ModManager"), "Update", _idxWatchMgr, "PreWatchMgr", "PostMain");
            TryPatch(harmony, FindType("WatchIt.Panels.GaugePanel"), "UpdateUI", _idxWatchGauge, "PreWatchGauge", "PostMain");
            TryPatch(harmony, FindType("WatchIt.Panels.WarningPanel"), "UpdateUI", _idxWatchWarn, "PreWatchWarn", "PostMain");
            TryPatch(harmony, FindType("WatchIt.Panels.LimitPanel"), "UpdateUI", _idxWatchLimit, "PreWatchLimit", "PostMain");
            TryPatch(harmony, FindType("WatchIt.Panels.ProblemPanel"), "UpdateUI", _idxWatchProb, "PreWatchProb", "PostMain");
            TryPatch(harmony, FindType("UnifiedUI.GUI.FloatingButton"), "Update", _idxUuiFloat, "PreUuiFloat", "PostMain");
            TryPatch(harmony, FindType("UnifiedUI.GUI.MainPanel"), "Update", _idxUuiMain, "PreUuiMain", "PostMain");
            TryPatch(harmony, FindType("FindIt.GUI.UISearchBox"), "OnGUI", _idxFindItSearch, "PreFindItSearch", "PostMain");
            TryPatch(harmony, FindType("MoveIt.UIMoveItButton"), "Update", _idxMoveItUpd, "PreMoveItUpd", "PostMain");
            TryPatch(harmony, FindType("MoveIt.UIMoveItButton"), "OnGUI", _idxMoveItGui, "PreMoveItGui", "PostMain");
            TryPatch(harmony, FindType("TrafficManager.U.UFloatingTooltip"), "Update", _idxTmpeTip, "PreTmpeTip", "PostMain");
            TryPatch(harmony, FindType("TrafficManager.UI.MainMenu.StatsLabel"), "Update", _idxTmpeStats, "PreTmpeStats", "PostMain");

            TryPatch(harmony, typeof(SimulationManager), "SimulationStep", _idxSimStep, "PreSim", "PostSimStep");
            TryPatch(harmony, typeof(ThreadingWrapper), "OnBeforeSimulationTick", _idxBeforeTick, "PreSim", "PostBeforeTick");
            TryPatch(harmony, typeof(ThreadingWrapper), "OnAfterSimulationTick", _idxAfterTick, "PreSim", "PostAfterTick");
        }

        public static void StartSession()
        {
            for (int i = 0; i < MaxBuckets; i++)
            {
                _exclPaused[i] = 0; _inclPaused[i] = 0; _callsPaused[i] = 0; _hitsPaused[i] = 0;
                _exclActive[i] = 0; _callsActive[i] = 0; _hitsActive[i] = 0;
            }
            _stackDepth = 0;
            _phaseTimer = 0f;
            _pausedBaseElapsed = 0f;
            _noWatchItElapsed = 0f;
            _noOtherUiElapsed = 0f;
            _activeElapsed = 0f;
            _totalPausedBaseBytes = 0;
            _totalNoWatchItBytes = 0;
            _totalNoOtherUiBytes = 0;
            _totalActiveBytes = 0;
            _toggledWatchItCount = 0;
            _toggledOtherUiCount = 0;
            _hasLastHeap = false;
            _flushed = false;
            _forcedPauseApplied = false;
            _disabledWatchIt.Clear();
            _disabledOtherUi.Clear();
            _phase = (int)Phase.Warmup;
            SafetyGuard.Log("AllocProfiler v2 started: 5s warmup -> 15s PausedBase -> 10s NoWatchIt -> 10s NoOtherUI -> 20s Active 1x.");
        }

        private static int EnterMain(int idx)
        {
            if (!IsMeasuring || idx < 0 || _stackDepth >= MaxDepth) return -1;
            int tok = _stackDepth++;
            _stackBucket[tok] = idx;
            _stackStart[tok] = GC.GetTotalMemory(false);
            _stackChild[tok] = 0;
            return tok;
        }

        private static void ExitMain(int tok)
        {
            if (tok < 0 || tok >= _stackDepth) return;
            while (_stackDepth > tok + 1) _stackDepth--;
            _stackDepth = tok;
            int idx = _stackBucket[tok];
            long now = GC.GetTotalMemory(false);
            long incl = now > _stackStart[tok] ? (now - _stackStart[tok]) : 0;
            long child = _stackChild[tok];
            long excl = incl > child ? (incl - child) : 0;
            if (tok > 0) _stackChild[tok - 1] += incl;

            int p = _phase;
            if (p == (int)Phase.PausedBase)
            {
                _exclPaused[idx] += excl;
                _inclPaused[idx] += incl;
                _callsPaused[idx]++;
                if (excl > 0) _hitsPaused[idx]++;
            }
            else if (p == (int)Phase.Active)
            {
                _exclActive[idx] += excl;
                _callsActive[idx]++;
                if (excl > 0) _hitsActive[idx]++;
            }
        }

        public static long BeginTurboUpdate() { return EnterMain(_idxTurboUpdate); }
        public static void EndTurboUpdate(long tok) { ExitMain((int)tok); }

        private static void PreBuUpdate(out int __state) { __state = EnterMain(_idxBuUpdate); }
        private static void PreBuLate(out int __state) { __state = EnterMain(_idxBuLate); }
        private static void PreUiUpdComp(out int __state) { __state = EnterMain(_idxUiUpdComp); }
        private static void PreUiLateComp(out int __state) { __state = EnterMain(_idxUiLateComp); }
        private static void PreUiRender(out int __state) { __state = EnterMain(_idxUiRender); }
        private static void PreBuildingEnd(out int __state) { __state = EnterMain(_idxBuildingEnd); }
        private static void PreNetEnd(out int __state) { __state = EnterMain(_idxNetEnd); }
        private static void PreVehicleEnd(out int __state) { __state = EnterMain(_idxVehicleEnd); }
        private static void PreTreeEnd(out int __state) { __state = EnterMain(_idxTreeEnd); }
        private static void PreTerrainEnd(out int __state) { __state = EnterMain(_idxTerrainEnd); }
        private static void PrePropEnd(out int __state) { __state = EnterMain(_idxPropEnd); }
        private static void PreCitizenEnd(out int __state) { __state = EnterMain(_idxCitizenEnd); }
        private static void PreWatchMgr(out int __state) { __state = EnterMain(_idxWatchMgr); }
        private static void PreWatchGauge(out int __state) { __state = EnterMain(_idxWatchGauge); }
        private static void PreWatchWarn(out int __state) { __state = EnterMain(_idxWatchWarn); }
        private static void PreWatchLimit(out int __state) { __state = EnterMain(_idxWatchLimit); }
        private static void PreWatchProb(out int __state) { __state = EnterMain(_idxWatchProb); }
        private static void PreUuiFloat(out int __state) { __state = EnterMain(_idxUuiFloat); }
        private static void PreUuiMain(out int __state) { __state = EnterMain(_idxUuiMain); }
        private static void PreFindItSearch(out int __state) { __state = EnterMain(_idxFindItSearch); }
        private static void PreMoveItUpd(out int __state) { __state = EnterMain(_idxMoveItUpd); }
        private static void PreMoveItGui(out int __state) { __state = EnterMain(_idxMoveItGui); }
        private static void PreTmpeTip(out int __state) { __state = EnterMain(_idxTmpeTip); }
        private static void PreTmpeStats(out int __state) { __state = EnterMain(_idxTmpeStats); }
        private static void PostMain(int __state) { ExitMain(__state); }

        private static void PreSim(out long __state)
        {
            if (!IsMeasuring) { __state = -1; return; }
            __state = GC.GetTotalMemory(false);
        }
        private static void AddSim(int idx, long start)
        {
            if (start < 0) return;
            long d = GC.GetTotalMemory(false) - start;
            if (d <= 0) return;
            int p = _phase;
            lock (_simLock)
            {
                if (p == (int)Phase.PausedBase) { _exclPaused[idx] += d; _inclPaused[idx] += d; _callsPaused[idx]++; _hitsPaused[idx]++; }
                else if (p == (int)Phase.Active) { _exclActive[idx] += d; _callsActive[idx]++; _hitsActive[idx]++; }
            }
        }
        private static void PostSimStep(long __state) { AddSim(_idxSimStep, __state); }
        private static void PostBeforeTick(long __state) { AddSim(_idxBeforeTick, __state); }
        private static void PostAfterTick(long __state) { AddSim(_idxAfterTick, __state); }

        private static void DisableWatchIt()
        {
            _disabledWatchIt.Clear();
            try
            {
                MonoBehaviour[] all = UnityEngine.Object.FindObjectsOfType<MonoBehaviour>();
                for (int i = 0; i < all.Length; i++)
                {
                    MonoBehaviour mb = all[i];
                    if (mb == null || !mb.enabled) continue;
                    string fn = mb.GetType().FullName;
                    if (fn != null && fn.StartsWith("WatchIt.", StringComparison.Ordinal))
                    {
                        mb.enabled = false;
                        _disabledWatchIt.Add(mb);
                    }
                }
                _toggledWatchItCount = _disabledWatchIt.Count;
            }
            catch { }
        }

        private static void RestoreWatchIt()
        {
            for (int i = 0; i < _disabledWatchIt.Count; i++)
            {
                try { if (_disabledWatchIt[i] != null) _disabledWatchIt[i].enabled = true; } catch { }
            }
            _disabledWatchIt.Clear();
        }

        private static void DisableOtherUi()
        {
            _disabledOtherUi.Clear();
            try
            {
                MonoBehaviour[] all = UnityEngine.Object.FindObjectsOfType<MonoBehaviour>();
                for (int i = 0; i < all.Length; i++)
                {
                    MonoBehaviour mb = all[i];
                    if (mb == null || !mb.enabled) continue;
                    string fn = mb.GetType().FullName;
                    for (int j = 0; j < _otherUiTypeNames.Length; j++)
                    {
                        if (fn == _otherUiTypeNames[j])
                        {
                            mb.enabled = false;
                            _disabledOtherUi.Add(mb);
                            break;
                        }
                    }
                }
                _toggledOtherUiCount = _disabledOtherUi.Count;
            }
            catch { }
        }

        private static void RestoreOtherUi()
        {
            for (int i = 0; i < _disabledOtherUi.Count; i++)
            {
                try { if (_disabledOtherUi[i] != null) _disabledOtherUi[i].enabled = true; } catch { }
            }
            _disabledOtherUi.Clear();
        }

        private static void RestorePauseState()
        {
            if (!_forcedPauseApplied) return;
            _forcedPauseApplied = false;
            try
            {
                if (SimulationManager.exists)
                    SimulationManager.instance.ForcedSimulationPaused = _prevForcedPause;
            }
            catch { }
        }

        public static void OnFrameUpdate()
        {
            int p = _phase;
            if (p == (int)Phase.Idle || p == (int)Phase.Done) return;

            float dt = Time.unscaledDeltaTime;
            if (!(dt > 0f && dt <= 1.0f)) return;

            if (p == (int)Phase.Warmup)
            {
                _phaseTimer += dt;
                if (_phaseTimer >= WarmupSec)
                {
                    _phaseTimer = 0f;
                    if (SimulationManager.exists)
                    {
                        _prevForcedPause = SimulationManager.instance.ForcedSimulationPaused;
                        SimulationManager.instance.ForcedSimulationPaused = true;
                        _forcedPauseApplied = true;
                    }
                    _stackDepth = 0;
                    _lastHeapBytes = GC.GetTotalMemory(false);
                    _hasLastHeap = true;
                    _phase = (int)Phase.PausedBase;
                    SafetyGuard.Log("AllocProfiler v2: PausedBase (15s).");
                }
                return;
            }

            long heap = GC.GetTotalMemory(false);
            long delta = (_hasLastHeap && heap > _lastHeapBytes) ? (heap - _lastHeapBytes) : 0;
            _lastHeapBytes = heap;
            _hasLastHeap = true;

            if (p == (int)Phase.PausedBase)
            {
                _totalPausedBaseBytes += delta;
                _pausedBaseElapsed += dt;
                if (_pausedBaseElapsed >= PausedBaseSec)
                {
                    _stackDepth = 0;
                    DisableWatchIt();
                    _lastHeapBytes = GC.GetTotalMemory(false);
                    _phase = (int)Phase.PausedNoWatchIt;
                    SafetyGuard.Log("AllocProfiler v2: PausedNoWatchIt (10s, disabled=" + _toggledWatchItCount + ").");
                }
            }
            else if (p == (int)Phase.PausedNoWatchIt)
            {
                _totalNoWatchItBytes += delta;
                _noWatchItElapsed += dt;
                if (_noWatchItElapsed >= AbPhaseSec)
                {
                    RestoreWatchIt();
                    DisableOtherUi();
                    _lastHeapBytes = GC.GetTotalMemory(false);
                    _phase = (int)Phase.PausedNoOtherUi;
                    SafetyGuard.Log("AllocProfiler v2: PausedNoOtherUi (10s, disabled=" + _toggledOtherUiCount + ").");
                }
            }
            else if (p == (int)Phase.PausedNoOtherUi)
            {
                _totalNoOtherUiBytes += delta;
                _noOtherUiElapsed += dt;
                if (_noOtherUiElapsed >= AbPhaseSec)
                {
                    RestoreOtherUi();
                    RestorePauseState();
                    _stackDepth = 0;
                    _lastHeapBytes = GC.GetTotalMemory(false);
                    _phase = (int)Phase.Active;
                    SafetyGuard.Log("AllocProfiler v2: Active 1x (20s, all restored).");
                }
            }
            else if (p == (int)Phase.Active)
            {
                _totalActiveBytes += delta;
                _activeElapsed += dt;
                if (_activeElapsed >= ActiveSec)
                {
                    _phase = (int)Phase.Done;
                    SafetyGuard.Log("AllocProfile capture complete. Quit without saving to flush CSV.");
                }
            }
        }

        public static string Flush(string reason)
        {
            RestoreWatchIt();
            RestoreOtherUi();
            RestorePauseState();
            if (_flushed) return null;
            _flushed = true;
            _phase = (int)Phase.Done;
            if (_pausedBaseElapsed < 1f && _activeElapsed < 1f) return null;

            string path = Path.Combine(SafetyGuard.DataDir, "CS1Turbo_AllocProfile.csv");
            try
            {
                CultureInfo ci = CultureInfo.InvariantCulture;
                double pbSec = Math.Max(0.001, _pausedBaseElapsed);
                double nwSec = Math.Max(0.001, _noWatchItElapsed);
                double noSec = Math.Max(0.001, _noOtherUiElapsed);
                double acSec = Math.Max(0.001, _activeElapsed);

                double pbKb = (_totalPausedBaseBytes / 1024.0) / pbSec;
                double nwKb = (_totalNoWatchItBytes / 1024.0) / nwSec;
                double noKb = (_totalNoOtherUiBytes / 1024.0) / noSec;
                double acKb = (_totalActiveBytes / 1024.0) / acSec;

                List<int> order = new List<int>(_bucketCount);
                for (int i = 0; i < _bucketCount; i++) order.Add(i);
                order.Sort(delegate(int x, int y) { return _exclPaused[y].CompareTo(_exclPaused[x]); });

                StringBuilder sb = new StringBuilder();
                sb.AppendLine("# CS1Turbo AllocProfile v2 (reason=" + reason + ")");
                sb.AppendLine("# Method: Exclusive-stack GC.GetTotalMemory(false) deltas (no double-counting on Main thread) + controlled in-session A/B toggles.");
                sb.AppendLine("# Note: Mono Boehm heap grows in pages/blocks, so per-method exclusive numbers indicate block-hit frequency; A/B toggle deltas measure actual causal impact.");
                sb.AppendLine("# AB_Summary: PausedBase=" + pbKb.ToString("F1", ci) + " KB/s (" + pbSec.ToString("F1", ci) + "s)");
                sb.AppendLine("# AB_Summary: PausedNoWatchIt=" + nwKb.ToString("F1", ci) + " KB/s (delta=" + (nwKb - pbKb).ToString("+0.0;-0.0;0.0", ci) + " KB/s, toggled=" + _toggledWatchItCount + ")");
                sb.AppendLine("# AB_Summary: PausedNoOtherUi=" + noKb.ToString("F1", ci) + " KB/s (delta=" + (noKb - pbKb).ToString("+0.0;-0.0;0.0", ci) + " KB/s, toggled=" + _toggledOtherUiCount + ")");
                sb.AppendLine("# AB_Summary: Active1x=" + acKb.ToString("F1", ci) + " KB/s (" + acSec.ToString("F1", ci) + "s, delta_vs_paused=" + (acKb - pbKb).ToString("+0.0;-0.0;0.0", ci) + " KB/s)");
                sb.AppendLine("bucket,category,excl_paused_kb_s,incl_paused_kb_s,excl_active_kb_s,paused_calls,paused_hits,active_calls,active_hits");

                for (int k = 0; k < order.Count; k++)
                {
                    int i = order[k];
                    double ep = (_exclPaused[i] / 1024.0) / pbSec;
                    double ip = (_inclPaused[i] / 1024.0) / pbSec;
                    double ea = (_exclActive[i] / 1024.0) / acSec;
                    sb.AppendLine(_names[i] + "," + _categories[i] + "," +
                        ep.ToString("F1", ci) + "," +
                        ip.ToString("F1", ci) + "," +
                        ea.ToString("F1", ci) + "," +
                        _callsPaused[i] + "," +
                        _hitsPaused[i] + "," +
                        _callsActive[i] + "," +
                        _hitsActive[i]);
                }

                File.WriteAllText(path, sb.ToString());
                SafetyGuard.Log("AllocProfiler v2 flushed to " + path);
                return path;
            }
            catch (Exception ex)
            {
                SafetyGuard.LogError("AllocProfiler.Flush", ex);
                return null;
            }
        }
    }
}
#endif
