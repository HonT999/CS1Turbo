using System;
using UnityEngine;

namespace CS1Turbo.Optimizations
{
    /// <summary>
    /// Optional Unity 5.6 compatible internal render-resolution scaler.
    /// Renders ONLY the 3D world camera to a reusable scaled RenderTexture and blits it cleanly to the screen,
    /// leaving CS1's UIView camera crisp at native 100% resolution.
    /// </summary>
    public class DynamicResolution : MonoBehaviour
    {
        private Camera _cam;
        private RenderTexture _rt;
        private int _rtW = 0;
        private int _rtH = 0;
        private float _activeScale = 1.0f;

        public float ActiveScale { get { return _activeScale; } }

        public void ApplyScale(float scale)
        {
            scale = Mathf.Clamp(scale, 0.65f, 1.0f);
            if (scale >= 0.985f)
            {
                ReleaseTarget();
                _activeScale = 1.0f;
                return;
            }

            if (_rt != null && Mathf.Abs(scale - _activeScale) < 0.03f &&
                _rtW == Mathf.Max(320, Mathf.RoundToInt(Screen.width * scale)) &&
                _rtH == Mathf.Max(200, Mathf.RoundToInt(Screen.height * scale)) &&
                _cam != null && _cam.targetTexture == _rt && _rt.IsCreated())
                return;

            SafetyGuard.RunSafe("DynamicResolution.ApplyScale", delegate
            {
                if (_cam == null) _cam = GetComponent<Camera>();
                if (_cam == null) return;
                if (_cam.targetTexture != null && _cam.targetTexture != _rt)
                {
                    ReleaseTarget();
                    return;
                }

                int w = Mathf.Max(320, Mathf.RoundToInt(Screen.width * scale));
                int h = Mathf.Max(200, Mathf.RoundToInt(Screen.height * scale));

                // Keep the previous target usable if creation or attachment fails.
                RenderTexture next = new RenderTexture(w, h, 24, RenderTextureFormat.Default);
                try
                {
                    next.filterMode = FilterMode.Bilinear;
                    next.useMipMap = false;
                    if (!next.Create()) throw new InvalidOperationException("RenderTexture.Create failed");
                    _cam.targetTexture = next;
                }
                catch
                {
                    DisposeTarget(next);
                    throw;
                }
                RenderTexture old = _rt;
                _rt = next;
                _rtW = w;
                _rtH = h;
                _activeScale = scale;
                DisposeTarget(old);
                SafetyGuard.Log("DynamicResolution set to " + w + "x" + h + " (" + Mathf.RoundToInt(scale * 100f) + "%)");
            });
        }

        public void ReleaseTarget()
        {
            RenderTexture old = _rt;
            if (_cam != null && old != null && _cam.targetTexture == old)
                _cam.targetTexture = null;
            _rt = null;
            _rtW = 0;
            _rtH = 0;
            _activeScale = 1.0f;
            DisposeTarget(old);
        }

        private static void DisposeTarget(RenderTexture target)
        {
            if (target == null) return;
            try { target.Release(); }
            finally { Destroy(target); }
        }

        private void OnPostRender()
        {
            if (_rt != null && _cam != null && _cam.targetTexture == _rt)
            {
                // Present scaled 3D buffer to backbuffer immediately after 3D pass so UI draws crisp at native res
                Graphics.SetRenderTarget(null);
                Graphics.Blit(_rt, (RenderTexture)null);
            }
        }

        private void OnDestroy()
        {
            ReleaseTarget();
        }
    }
}
