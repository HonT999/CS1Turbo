using System;
using UnityEngine;

namespace CS1Turbo.UI
{
    /// <summary>
    /// Minimal-overhead HUD overlay updated at 4 Hz to avoid per-frame string allocations.
    /// </summary>
    public class TurboOverlay
    {
        private Rect _rect = new Rect(14, 14, 300, 198);
        private float _lastRefresh = -10f;
        private string _cachedText = "";
        private string _cachedHeader = "CS1 TURBO";
        private GUIStyle _boxStyle;
        private GUIStyle _labelStyle;
        private GUIStyle _headerStyle;

        public void Draw(TurboConfig cfg, Profiler profiler, AdaptiveQualityEngine adaptive, BenchmarkRunner bench)
        {
            if (!cfg.ShowOverlay) return;
            EnsureStyles();

            float now = Time.realtimeSinceStartup;
            if (now - _lastRefresh >= 0.25f)
            {
                _lastRefresh = now;
                ProfilerSnapshot s = profiler.Latest;
                _cachedHeader = "CS1 TURBO  [" + (cfg.Enabled ? cfg.Profile.ToString() : "VANILLA") + "]";
                if (cfg.ShowCompactOverlay)
                {
                    _rect.width = 230;
                    _rect.height = 54;
                    _cachedText = string.Format("FPS: {0:F0}  (1%: {1:F0} | {2:F1}ms)\n{3}",
                        s.CurrentFps, s.OnePercentLowFps, s.FrameTimeMs, s.Bottleneck);
                }
                else
                {
                    _rect.width = 315;
                    _rect.height = 205;
                    string deltaStr = "";
                    if (cfg.BaselineAvgFps > 1f)
                    {
                        float d = s.AvgFps - cfg.BaselineAvgFps;
                        deltaStr = string.Format("  ({0}{1:F1} vs base)", d >= 0 ? "+" : "", d);
                    }
                    string cpuStr = s.CpuTotalPct >= 0f ? string.Format("{0:F0}% (max {1:F0}%)", s.CpuTotalPct, s.CpuMaxCorePct) : "n/a";
                    string gpuStr = s.Gpu3DPct >= 0f ? string.Format("{0:F0}%", s.Gpu3DPct) : "n/a";
                    string vramStr = s.VramDedicatedMB >= 0f ? string.Format("{0:F0} MB (shd {1:F0})", s.VramDedicatedMB, s.VramSharedMB) : "n/a";
                    string benchLine = bench.IsRunning ? ("\nBENCH: " + bench.Status) : "";
                    string dynResText = CS1TurboRuntime.GpuOpt != null && CS1TurboRuntime.GpuOpt.IsDynResCompatActive(cfg)
                        ? "Ext" : Mathf.RoundToInt(s.CurrentResScale * 100f).ToString() + "%";

                    _cachedText = string.Format(
                        "FPS: {0:F1}  Avg: {1:F1}{2}\n" +
                        "1% Low: {3:F1}  0.1%: {4:F1}  FT: {5:F1}ms\n" +
                        "Sim: {6:F2}ms ({7:F0} t/s)  Cam: {8:F2}ms\n" +
                        "DrawCalls: {9} (Def {10} / Lod {11} / Bat {12})\n" +
                        "CPU: {13}  GPU: {14}\n" +
                        "RAM: {15:F0}MB  Heap: {16:F0}MB  Heap+: {17:F0}KB/s\n" +
                        "VRAM: {18}\n" +
                        "Shd: {19}c/{20:F0}m  DynRes: {21}  Adp: {22}\n" +
                        "Bottleneck: {23}{24}",
                        s.CurrentFps, s.AvgFps, deltaStr,
                        s.OnePercentLowFps, s.ZeroOnePercentLowFps, s.FrameTimeMs,
                        s.SimStepMs, s.SimTicksPerSec, s.RenderSubmitMs,
                        s.TotalDrawCalls, s.DefaultDrawCalls, s.LodDrawCalls, s.BatchedDrawCalls,
                        cpuStr, gpuStr,
                        s.WorkingSetMB, s.ManagedHeapMB, s.GcAllocKBPerSec,
                        vramStr,
                        s.ShadowCascades, s.ShadowDistance, dynResText, adaptive.CurrentStep,
                        s.Bottleneck, benchLine);
                }
            }

            GUI.Box(_rect, GUIContent.none, _boxStyle);
            GUI.Label(new Rect(_rect.x + 8, _rect.y + 5, _rect.width - 16, 18), _cachedHeader, _headerStyle);
            GUI.Label(new Rect(_rect.x + 8, _rect.y + 24, _rect.width - 16, _rect.height - 28), _cachedText, _labelStyle);
        }

        private void EnsureStyles()
        {
            if (_boxStyle != null) return;
            Texture2D bg = new Texture2D(1, 1);
            bg.SetPixel(0, 0, new Color(0.06f, 0.08f, 0.12f, 0.80f));
            bg.Apply();
            _boxStyle = new GUIStyle(GUI.skin.box);
            _boxStyle.normal.background = bg;

            _headerStyle = new GUIStyle(GUI.skin.label);
            _headerStyle.fontSize = 11;
            _headerStyle.fontStyle = FontStyle.Bold;
            _headerStyle.normal.textColor = new Color(0.35f, 0.85f, 1.0f);

            _labelStyle = new GUIStyle(GUI.skin.label);
            _labelStyle.fontSize = 11;
            _labelStyle.normal.textColor = new Color(0.92f, 0.94f, 0.97f);
            _labelStyle.wordWrap = false;
        }
    }
}
