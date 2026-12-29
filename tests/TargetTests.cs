using System;
using UnityEngine;
using CS1Turbo.Optimizations;

// Minimal doubles for testing the production component without a graphics device.
namespace UnityEngine
{
    class Camera { public RenderTexture targetTexture; }
    public class MonoBehaviour
    {
        internal readonly Camera camera = new Camera();
        protected T GetComponent<T>() { return (T)(object)camera; }
        internal static void Destroy(RenderTexture target) { target.destroyed++; }
    }
    enum RenderTextureFormat { Default }
    enum FilterMode { Bilinear }
    class RenderTexture
    {
        public static RenderTexture last;
        public static bool fail;
        public int released, destroyed;
        public bool useMipMap, created;
        public FilterMode filterMode;
        public RenderTexture(int w,int h,int d,RenderTextureFormat f) { last = this; }
        public bool Create() { return created = !fail; }
        public bool IsCreated() { return created; }
        public void Release() { released++; created = false; }
    }
    static class Screen { public const int width = 1920, height = 1080; }
    static class Mathf
    {
        public static float Clamp(float x,float min,float max) { return Math.Min(max, Math.Max(min,x)); }
        public static float Abs(float x) { return Math.Abs(x); }
        public static int Max(int a,int b) { return Math.Max(a,b); }
        public static int RoundToInt(float x) { return (int)Math.Round(x); }
    }
    static class Graphics
    {
        public static void SetRenderTarget(RenderTexture t) {}
        public static void Blit(RenderTexture a,RenderTexture b) {}
    }
}
static class SafetyGuard
{
    public static void Log(string message) {}
    public static void RunSafe(string name, Action action)
    {
        try { action(); }
        catch (InvalidOperationException) { if (!RenderTexture.fail) throw; }
    }
}
class TargetTests
{
    static void Check(bool ok,string name) { if (!ok) throw new Exception(name); }
    static bool Freed(RenderTexture t) { return t.released == 1 && t.destroyed == 1; }
    static void Main()
    {
        DynamicResolution d = new DynamicResolution();
        Camera c = d.camera;
        d.ApplyScale(.85f);
        RenderTexture first = c.targetTexture;
        Check(first.created && d.ActiveScale == .85f, "initial");
        d.ApplyScale(.85f);
        Check(c.targetTexture == first, "stable");
        RenderTexture.fail = true;
        d.ApplyScale(.7f);
        Check(Freed(RenderTexture.last) && c.targetTexture == first && first.created && d.ActiveScale == .85f, "failed resize");
        RenderTexture.fail = false;
        first.created = false;
        d.ApplyScale(.85f);
        RenderTexture second = c.targetTexture;
        Check(Freed(first) && second.created, "lost target");
        RenderTexture foreign = new RenderTexture(1,1,0,RenderTextureFormat.Default);
        c.targetTexture = foreign;
        d.ApplyScale(.75f);
        Check(Freed(second) && c.targetTexture == foreign, "takeover");
        d.ApplyScale(.85f);
        d.ReleaseTarget();
        Check(c.targetTexture == foreign && foreign.released == 0 && foreign.destroyed == 0, "foreign target");
        c.targetTexture = null;
        d.ApplyScale(.75f);
        RenderTexture third = c.targetTexture;
        d.ApplyScale(1f);
        d.ReleaseTarget();
        Check(Freed(third) && c.targetTexture == null && d.ActiveScale == 1f, "idempotent release");
        Console.WriteLine("Render targets: 7 cases passed");
    }
}
