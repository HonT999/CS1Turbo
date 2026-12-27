using System;
using System.Reflection;
using ColossalFramework.Plugins;
using HarmonyLib;

namespace CS1Turbo.Optimizations
{
    /// <summary>
    /// Silences repetitive TM:PE incompatible-mods & CSM update popups using late-bound Harmony patches
    /// (zero hard dependency on TMPE or CSM), and marks CS1Turbo as client-side in CSM multiplayer.
    /// </summary>
    public static class StartupCleanups
    {
        private static TurboConfig _cfg;

        public static void InstallPatches(Harmony harmony, TurboConfig cfg)
        {
            _cfg = cfg;
            if (harmony == null) return;

            // 1. Silence TM:PE "detected incompatible mods" startup popup
            SafetyGuard.RunSafe("StartupCleanups.TMPE", delegate
            {
                Type t = AccessTools.TypeByName("TrafficManager.Util.ModsCompatibilityChecker");
                if (t == null) return;
                MethodInfo m = t.GetMethod("PerformModCheck", BindingFlags.Instance | BindingFlags.Static | BindingFlags.Public | BindingFlags.NonPublic);
                if (m == null) return;
                MethodInfo pre = typeof(StartupCleanups).GetMethod("TmpeCheckPrefix", BindingFlags.Static | BindingFlags.NonPublic);
                harmony.Patch(m, new HarmonyMethod(pre), null, null, null);
                SafetyGuard.Log("StartupCleanups patched TM:PE ModsCompatibilityChecker.PerformModCheck");
            });

            // 2. Silence CSM "Update available!" popup (keeping v2603.307 pinned for TMPE/MoveIt sync parity)
            SafetyGuard.RunSafe("StartupCleanups.CSMUpdate", delegate
            {
                Type t = AccessTools.TypeByName("CSM.Panels.MessagePanel");
                if (t == null) return;
                MethodInfo m = t.GetMethod("DisplayUpdateAvailable", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic,
                    null, new Type[] { typeof(Version), typeof(Version) }, null);
                if (m == null) return;
                MethodInfo pre = typeof(StartupCleanups).GetMethod("CsmUpdatePrefix", BindingFlags.Static | BindingFlags.NonPublic);
                harmony.Patch(m, new HarmonyMethod(pre), null, null, null);
                SafetyGuard.Log("StartupCleanups patched CSM MessagePanel.DisplayUpdateAvailable");
            });

            // 3. Mark CS1Turbo as client-side in CSM so friend does NOT need CS1Turbo installed to play together
            SafetyGuard.RunSafe("StartupCleanups.CSMClientSide", delegate
            {
                Type t = AccessTools.TypeByName("CSM.Mods.ModCompat");
                if (t == null) return;
                MethodInfo m = t.GetMethod("NeedsToBePresent", BindingFlags.Static | BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
                if (m == null) return;
                MethodInfo pre = typeof(StartupCleanups).GetMethod("CsmNeedsPresentPrefix", BindingFlags.Static | BindingFlags.NonPublic);
                harmony.Patch(m, new HarmonyMethod(pre), null, null, null);
                SafetyGuard.Log("StartupCleanups patched CSM ModCompat.NeedsToBePresent (CS1Turbo = client-side)");
            });
        }

        public static void UpdateConfig(TurboConfig cfg)
        {
            _cfg = cfg;
        }

        private static bool TmpeCheckPrefix(ref bool __result)
        {
            if (_cfg != null && !_cfg.SuppressStartupPopups) return true;
            __result = false;
            return false;
        }

        private static bool CsmUpdatePrefix(object __instance)
        {
            if (_cfg != null && !_cfg.SuppressStartupPopups) return true;
            try
            {
                if (__instance != null)
                {
                    MethodInfo hide = __instance.GetType().GetMethod("Hide", BindingFlags.Instance | BindingFlags.Public | BindingFlags.NonPublic);
                    if (hide != null) hide.Invoke(__instance, null);
                }
            }
            catch { }
            return false;
        }

        private static bool CsmNeedsPresentPrefix(PluginManager.PluginInfo __0, ref bool __result)
        {
            if (__0 != null)
            {
                string n = __0.name ?? "";
                string p = __0.modPath ?? "";
                if (n.IndexOf("CS1Turbo", StringComparison.OrdinalIgnoreCase) >= 0 ||
                    p.IndexOf("CS1Turbo", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    __result = false;
                    return false;
                }
            }
            return true;
        }
    }
}
