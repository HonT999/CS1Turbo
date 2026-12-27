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

            // Hysteresis: avoid reallocating VRAM RenderTexture for tiny changes
            if (_rt != null && Mathf.Abs(scale - _activeScale) < 0.03f &&
                _rtW == Mathf.Max(320, Mathf.RoundToInt(Screen.width * scale)) &&
                _rtH == Mathf.Max(200, Mathf.RoundToInt(Screen.height * scale)))
                return;

            SafetyGuard.RunSafe("DynamicResolution.ApplyScale", delegate
            {
                if (_cam == null) _cam = GetComponent<Camera>();
                if (_cam == null) return;

                int w = Mathf.Max(320, Mathf.RoundToInt(Screen.width * scale));
                int h = Mathf.Max(200, Mathf.RoundToInt(Screen.height * scale));
                if (_rt != null)
                {
                    _cam.targetTexture = null;
                    _rt.Release();
                    Destroy(_rt);
                    _rt = null;
                }

                // Allocate once per step change (DX11 default 24-bit depth buffer)
                _rt = new RenderTexture(w, h, 24, RenderTextureFormat.Default);
                _rt.filterMode = FilterMode.Bilinear;
                _rt.useMipMap = false;
                _rt.Create();
                _rtW = w;
                _rtH = h;
                _activeScale = scale;
                _cam.targetTexture = _rt;
                SafetyGuard.Log("DynamicResolution set to " + w + "x" + h + " (" + Mathf.RoundToInt(scale * 100f) + "%)");
            });
        }

        public void ReleaseTarget()
        {
            if (_cam != null && _cam.targetTexture == _rt)
                _cam.targetTexture = null;
            if (_rt != null)
            {
                _rt.Release();
                Destroy(_rt);
                _rt = null;
            }
            _rtW = 0;
            _rtH = 0;
            _activeScale = 1.0f;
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
