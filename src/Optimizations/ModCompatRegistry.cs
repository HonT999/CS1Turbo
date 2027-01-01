using System;
using System.Text;
using ColossalFramework.Plugins;
using ICities;

namespace CS1Turbo.Optimizations
{
    // Detection and ownership policy are independent of optimizer mutation state.
    public class CompatDetectionResult
    {
        public bool RenderItDetected;
        public bool RenderItPlusDetected;
        public bool VisibilityControlDetected;
        public bool PropControlDetected;
        public bool UlodDetected;
        public bool DynamicResModDetected;
        public bool ThemeMixerDetected;
        public bool LightAndShadeDetected;
        public bool OtherLightingModDetected;
        public bool AcmeDetected;
        public bool FpsBoosterDetected;
        public bool MoreFpsDetected;
        public bool McsbDetected;
        // Informational GC churn hint only — not part of AnyDetected() or external ownership.
        public bool WatchItDetected;

        public void Reset()
        {
            RenderItDetected = RenderItPlusDetected = VisibilityControlDetected = PropControlDetected = false;
            UlodDetected = DynamicResModDetected = ThemeMixerDetected = LightAndShadeDetected = false;
            OtherLightingModDetected = AcmeDetected = FpsBoosterDetected = MoreFpsDetected = McsbDetected = false;
            WatchItDetected = false;
        }

        public bool AnyDetected()
        {
            return RenderItDetected || RenderItPlusDetected || VisibilityControlDetected || PropControlDetected ||
                UlodDetected || DynamicResModDetected || ThemeMixerDetected || LightAndShadeDetected ||
                OtherLightingModDetected || AcmeDetected || FpsBoosterDetected || MoreFpsDetected || McsbDetected;
        }
    }

    public static class ModCompatRegistry
    {
        private static bool ContainsToken(string identity, string token)
        {
            return identity.IndexOf(token, StringComparison.OrdinalIgnoreCase) >= 0;
        }

        private static bool ContainsWord(string identity, string word)
        {
            if (String.IsNullOrEmpty(identity) || String.IsNullOrEmpty(word)) return false;
            int start = 0;
            while (start <= identity.Length - word.Length)
            {
                int idx = identity.IndexOf(word, start, StringComparison.OrdinalIgnoreCase);
                if (idx < 0) return false;
                bool leftOk = (idx == 0) || !Char.IsLetterOrDigit(identity[idx - 1]);
                int endIdx = idx + word.Length;
                bool rightOk = (endIdx >= identity.Length) || !Char.IsLetterOrDigit(identity[endIdx]);
                if (leftOk && rightOk) return true;
                start = idx + 1;
            }
            return false;
        }

        public static void DetectIdentity(string identity, CompatDetectionResult result)
        {
            if (result == null || String.IsNullOrEmpty(identity)) return;
            bool self = ContainsToken(identity, "CS1Turbo");
            bool plus = ContainsToken(identity, "RenderItPlus") || ContainsToken(identity, "Render It! Plus") ||
                ContainsToken(identity, "Render It Plus");
            if (plus) result.RenderItPlusDetected = true;
            if (!plus && !self && (ContainsToken(identity, "RenderIt") || ContainsToken(identity, "Render It!") ||
                ContainsToken(identity, "Render It"))) result.RenderItDetected = true;
            if (ContainsToken(identity, "VisibilityControl") || ContainsToken(identity, "Visibility Control") ||
                ContainsToken(identity, "com.github.algernon-A.csl.visibilitycontrol")) result.VisibilityControlDetected = true;
            if (ContainsToken(identity, "PropControl") || ContainsToken(identity, "Prop Control") ||
                ContainsToken(identity, "com.github.algernon-A.csl.propcontrol") ||
                ContainsToken(identity, "AdaptivePropVisibilityDistance")) result.PropControlDetected = true;
            if (ContainsToken(identity, "TrueLodToggler") || ContainsToken(identity, "ULOD") ||
                ContainsToken(identity, "UltimateLevelOfDetail") || ContainsToken(identity, "Ultimate Level Of Detail") ||
                ContainsToken(identity, "com.ex409phoenix.ulod") || ContainsToken(identity, "boformer.TrueLodToggler"))
                result.UlodDetected = true;
            if (!self && (ContainsToken(identity, "DynamicResolution") || ContainsToken(identity, "Dynamic Resolution") ||
                ContainsToken(identity, "812713438") || ContainsToken(identity, "406629464"))) result.DynamicResModDetected = true;
            if (ContainsToken(identity, "ThemeMixer") || ContainsToken(identity, "Theme Mixer")) result.ThemeMixerDetected = true;
            if (ContainsToken(identity, "LightAndShade") || ContainsToken(identity, "Light and Shade") ||
                ContainsToken(identity, "RealLight.Mod") || ContainsToken(identity, "reallight.light")) result.LightAndShadeDetected = true;
            if (ContainsToken(identity, "Lumina") || ContainsToken(identity, "Relight") || ContainsToken(identity, "LightingRebalance") ||
                ContainsToken(identity, "DaylightClassic") || ContainsToken(identity, "SofterShadows") ||
                ContainsToken(identity, "CloudAndFogToggler") || ContainsToken(identity, "FogController") ||
                ContainsToken(identity, "FogOptions")) result.OtherLightingModDetected = true;
            if (ContainsWord(identity, "ACME") || ContainsToken(identity, "ACME.Mod") ||
                ContainsToken(identity, "ACME, A Camera Mod") ||
                ContainsToken(identity, "com.github.algernon-A.csl.cam") ||
                ContainsToken(identity, "2778750497")) result.AcmeDetected = true;
            if (ContainsToken(identity, "FPS_Booster") || ContainsToken(identity, "FPSBooster") ||
                ContainsToken(identity, "FPS Booster") || ContainsToken(identity, "2105755179")) result.FpsBoosterDetected = true;
            if (!self && (ContainsToken(identity, "MoreFPS") || ContainsToken(identity, "CullingIntelligente"))) result.MoreFpsDetected = true;
            if (!self && (ContainsToken(identity, "MultiCoreSimulationBoost") || ContainsToken(identity, "Watki") ||
                ContainsToken(identity, "3850568136"))) result.McsbDetected = true;
            if (!self && (ContainsToken(identity, "WatchIt") || ContainsToken(identity, "Watch It!") ||
                ContainsToken(identity, "WatchItRevisited"))) result.WatchItDetected = true;
        }

        // A folder is not a mod identity. Remove its self-name marker before feeding
        // the combined identity to the public detector's conservative self guard.
        private static string CleanPluginPath(string path)
        {
            if (String.IsNullOrEmpty(path)) return "";
            int index;
            while ((index = path.IndexOf("CS1Turbo", StringComparison.OrdinalIgnoreCase)) >= 0)
                path = path.Remove(index, 8);
            return path;
        }

        public static CompatDetectionResult ScanInstalledPlugins()
        {
            CompatDetectionResult result = new CompatDetectionResult();
            try
            {
                foreach (PluginManager.PluginInfo plugin in PluginManager.instance.GetPluginsInfo())
                {
                    StringBuilder identity = new StringBuilder();
                    try
                    {
                        if (!plugin.isEnabled) continue;
                        identity.Append(plugin.name).Append(' ').Append(CleanPluginPath(plugin.modPath)).Append(' ');
                        identity.Append(plugin.publishedFileID).Append(' ');
                        IUserMod mod = plugin.userModInstance as IUserMod;
                        if (mod != null)
                        {
                            Type type = mod.GetType();
                            string assemblyName = type.Assembly.GetName().Name;
                            string typeName = type.FullName;
                            if (String.Equals(assemblyName, "CS1Turbo", StringComparison.OrdinalIgnoreCase) ||
                                (typeName != null && typeName.StartsWith("CS1Turbo.", StringComparison.OrdinalIgnoreCase))) continue;
                            identity.Append(typeName).Append(' ').Append(assemblyName).Append(' ');
                            identity.Append(mod.Name);
                        }
                    }
                    catch (Exception ex)
                    {
                        // Retain already readable metadata, then continue with the next plugin.
                        SafetyGuard.LogError("ModCompatRegistry.ScanPlugin", ex);
                    }
                    DetectIdentity(identity.ToString(), result);
                }
            }
            catch (Exception ex) { SafetyGuard.LogError("ModCompatRegistry.ScanInstalledPlugins", ex); }
            return result;
        }

        public static bool IsLightingOwnedExternally(TurboConfig cfg, CompatDetectionResult det)
        {
            return cfg != null && (cfg.CompatThemeMixer || cfg.CompatRenderIt || cfg.CompatLightAndShade ||
                (cfg.AutoDetectCompatMods && det != null && (det.RenderItDetected || det.RenderItPlusDetected ||
                det.ThemeMixerDetected || det.LightAndShadeDetected || det.OtherLightingModDetected)));
        }

        public static bool IsShadowLightingOwnedExternally(TurboConfig cfg, CompatDetectionResult det)
        {
            return cfg != null && (cfg.CompatRenderIt || cfg.CompatLightAndShade ||
                (cfg.AutoDetectCompatMods && det != null && (det.RenderItDetected || det.RenderItPlusDetected ||
                det.LightAndShadeDetected || det.OtherLightingModDetected)));
        }

        public static bool IsLodVisibilityOwnedExternally(TurboConfig cfg, CompatDetectionResult det)
        {
            return cfg != null && (cfg.CompatUlod || cfg.CompatVisibilityControl ||
                (cfg.AutoDetectCompatMods && det != null && (det.UlodDetected || det.VisibilityControlDetected)));
        }

        public static bool IsPropVisibilityOwnedExternally(TurboConfig cfg, CompatDetectionResult det)
        {
            return IsLodVisibilityOwnedExternally(cfg, det) || (cfg != null && (cfg.CompatPropControl ||
                (cfg.AutoDetectCompatMods && det != null && det.PropControlDetected)));
        }

        public static bool IsDynResOwnedExternally(TurboConfig cfg, CompatDetectionResult det)
        {
            return cfg != null && (cfg.CompatDynamicResolution || cfg.CompatRenderIt ||
                (cfg.AutoDetectCompatMods && det != null && (det.DynamicResModDetected || det.RenderItPlusDetected)));
        }

        public static bool IsFarClipOwnedExternally(TurboConfig cfg, CompatDetectionResult det)
        {
            return cfg != null && (cfg.CompatAcme || (cfg.AutoDetectCompatMods && det != null && det.AcmeDetected));
        }

        public static bool IsShadowDistanceOwnedExternally(TurboConfig cfg, CompatDetectionResult det)
        {
            return IsShadowLightingOwnedExternally(cfg, det) ||
                IsLodVisibilityOwnedExternally(cfg, det) ||
                IsFarClipOwnedExternally(cfg, det);
        }

        public static bool IsMoreFpsOwnedExternally(TurboConfig cfg, CompatDetectionResult det)
        {
            return cfg != null && (cfg.CompatMoreFps || (cfg.AutoDetectCompatMods && det != null && det.MoreFpsDetected));
        }

        public static bool IsMcsbOwnedExternally(TurboConfig cfg, CompatDetectionResult det)
        {
            return cfg != null && (cfg.CompatMcsb || (cfg.AutoDetectCompatMods && det != null && det.McsbDetected));
        }

        private static void AppendDomain(StringBuilder summary, string domain)
        {
            if (summary.Length != 0) summary.Append(", ");
            summary.Append(domain);
        }

        public static string FormatSummary(TurboConfig cfg, CompatDetectionResult det)
        {
            StringBuilder summary = new StringBuilder();
            if (IsLightingOwnedExternally(cfg, det)) AppendDomain(summary, "lighting");
            if (IsShadowLightingOwnedExternally(cfg, det)) AppendDomain(summary, "shadows/PostFX");
            if (IsLodVisibilityOwnedExternally(cfg, det)) AppendDomain(summary, "LOD/visibility");
            if (IsPropVisibilityOwnedExternally(cfg, det)) AppendDomain(summary, "props");
            if (IsFarClipOwnedExternally(cfg, det)) AppendDomain(summary, "camera draw/shadow distance");
            if (IsDynResOwnedExternally(cfg, det)) AppendDomain(summary, "dynamic resolution");
            if (IsMoreFpsOwnedExternally(cfg, det)) AppendDomain(summary, "MoreFPS culling");
            if (IsMcsbOwnedExternally(cfg, det)) AppendDomain(summary, "MCSB simulation");
            string ownership = summary.Length == 0 ? "External ownership: none" : "External ownership: " + summary.ToString();
            if (cfg != null && cfg.OverrideExternalShadows) ownership += "; Turbo Smart Shadows override";
            if (det != null && det.FpsBoosterDetected) ownership += "; FPS Booster compatible";
            return ownership;
        }
    }
}
