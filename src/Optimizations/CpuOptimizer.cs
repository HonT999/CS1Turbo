using System;
using System.Diagnostics;
using System.Reflection;
using HarmonyLib;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    /// <summary>
    /// Complementary CPU optimizations that do NOT duplicate FPS Booster (which already optimizes UIComponent.Update/LateUpdate).
    /// Strictly keeps Unity API and game state mutations on the main thread.
    /// </summary>
    public class CpuOptimizer
    {
        private static TurboConfig _cfg;
        private static float _lastNameUpdateTime = -10f;
        private static Vector3 _lastCamPos = Vector3.zero;
        private static Quaternion _lastCamRot = Quaternion.identity;
        private static float _lastChirpUpdate = -10f;
        private static int _skippedNameCalls = 0;
        private static int _skippedChirpCalls = 0;

        public static int SkippedNameCalls { get { return _skippedNameCalls; } }
        public static int SkippedChirpCalls { get { return _skippedChirpCalls; } }

        public void InstallPatches(Harmony harmony, TurboConfig cfg)
        {
            _cfg = cfg;
            if (harmony == null) return;

            SafetyGuard.RunSafe("CpuOptimizer.NetNames", delegate
            {
                MethodInfo m = typeof(NetManager).GetMethod("UpdateNameVisibilities",
                    BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
                if (m != null)
                {
                    MethodInfo pre = typeof(CpuOptimizer).GetMethod("NameVisPrefix", BindingFlags.Static | BindingFlags.NonPublic);
                    harmony.Patch(m, new HarmonyMethod(pre), null, null, null);
                    SafetyGuard.Log("CpuOptimizer patched NetManager.UpdateNameVisibilities");
                }
            });

            SafetyGuard.RunSafe("CpuOptimizer.Chirp", delegate
            {
                Type chirp = typeof(ChirpPanel);
                MethodInfo m = chirp.GetMethod("Update",
                    BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic, null, Type.EmptyTypes, null);
                if (m != null)
                {
                    MethodInfo pre = typeof(CpuOptimizer).GetMethod("ChirpPrefix", BindingFlags.Static | BindingFlags.NonPublic);
                    harmony.Patch(m, new HarmonyMethod(pre), null, null, null);
                    SafetyGuard.Log("CpuOptimizer patched ChirpPanel.Update");
                }
            });
        }

        public void UpdateConfig(TurboConfig cfg)
        {
            _cfg = cfg;
        }

        public void ApplyProcessPriority(TurboConfig cfg)
        {
            SafetyGuard.RunSafe("CpuOptimizer.Priority", delegate
            {
                ProcessPriorityClass want = (cfg != null && cfg.Enabled && cfg.EnableHighProcessPriority)
                    ? ProcessPriorityClass.High
                    : ProcessPriorityClass.Normal;
                Process p = Process.GetCurrentProcess();
                if (p.PriorityClass != want)
                {
                    p.PriorityClass = want;
                    SafetyGuard.Log("Set Cities.exe PriorityClass -> " + want);
                }
            });
        }

        public void RestoreProcessPriority()
        {
            SafetyGuard.RunSafe("CpuOptimizer.Priority", delegate
            {
                Process p = Process.GetCurrentProcess();
                if (p.PriorityClass != ProcessPriorityClass.Normal)
                    p.PriorityClass = ProcessPriorityClass.Normal;
            });
        }

        public void OnSceneTransitionGc(TurboConfig cfg)
        {
            if (!cfg.Enabled || !cfg.EnableSceneTransitionGc) return;
            SafetyGuard.RunSafe("CpuOptimizer.SceneGc", delegate
            {
                Resources.UnloadUnusedAssets();
                GC.Collect();
                SafetyGuard.Log("Scene transition cleanup completed (UnloadUnusedAssets + GC.Collect).");
            });
        }

        private static bool NameVisPrefix()
        {
            if (_cfg == null || !_cfg.Enabled || !_cfg.EnableCpuNameThrottle || SafetyGuard.IsTripped("CpuOptimizer.NetNames"))
                return true;

            try
            {
                float now = Time.realtimeSinceStartup;
                Camera cam = Camera.main;
                bool camMoved = false;
                if (cam != null)
                {
                    Transform t = cam.transform;
                    if ((t.position - _lastCamPos).sqrMagnitude > 4.0f || Quaternion.Angle(t.rotation, _lastCamRot) > 0.5f)
                    {
                        camMoved = true;
                        _lastCamPos = t.position;
                        _lastCamRot = t.rotation;
                    }
                }
                if (!camMoved && (now - _lastNameUpdateTime) < _cfg.NameUpdateIntervalSec)
                {
                    _skippedNameCalls++;
                    return false;
                }
                _lastNameUpdateTime = now;
                SafetyGuard.RecordSuccess("CpuOptimizer.NetNames");
                return true;
            }
            catch (Exception ex)
            {
                SafetyGuard.RecordError("CpuOptimizer.NetNames", ex);
                return true;
            }
        }

        private static bool ChirpPrefix()
        {
            if (_cfg == null || !_cfg.Enabled || !_cfg.EnableChirpThrottle || SafetyGuard.IsTripped("CpuOptimizer.Chirp"))
                return true;

            try
            {
                float now = Time.realtimeSinceStartup;
                // Chirp animations only need ~20 Hz polling when idle
                if (now - _lastChirpUpdate < 0.05f)
                {
                    _skippedChirpCalls++;
                    return false;
                }
                _lastChirpUpdate = now;
                SafetyGuard.RecordSuccess("CpuOptimizer.Chirp");
                return true;
            }
            catch (Exception ex)
            {
                SafetyGuard.RecordError("CpuOptimizer.Chirp", ex);
                return true;
            }
        }
    }
}
