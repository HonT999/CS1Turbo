using System;
using System.Runtime.CompilerServices;
using UnityEngine;

namespace CS1Turbo.Rendering
{
    /// <summary>
    /// Shared ComputeBuffer pool and 8-frame delayed DX11 retirement queue for CS1 Turbo instancers.
    /// Zero heap allocations on hot paths (fixed value-type arrays, no dictionaries/LINQ/boxing).
    /// Hard VRAM ceiling of 4 MB idle buffers protects 4 GB GPUs (RX 6500 XT).
    /// Strictly C# 3.0 / .NET 3.5 compatible.
    /// </summary>
    public static class ComputeBufferPool
    {
        public const int RetireDelayFrames = 8;
        public const int MaxRetiredBuffers = 256;
        public const int MaxIdleBuffers = 64;
        public const int MaxIdlePerBucket = 4;
        public const int MaxIdleBytes = 4 * 1024 * 1024;

        private struct PoolEntry
        {
            public ComputeBuffer Buffer;
            public int Count;
            public int Stride;
            public ComputeBufferType Type;
            public int Bytes;
            public int FramesRemaining;
        }

        private static readonly PoolEntry[] _retired = new PoolEntry[MaxRetiredBuffers];
        private static readonly PoolEntry[] _idle = new PoolEntry[MaxIdleBuffers];
        private static int _retiredCount = 0;
        private static int _idleCount = 0;
        private static int _idleBytes = 0;
        private static bool _poolingEnabled = true;

        // Zero-alloc telemetry counters
        private static long _rentHits = 0L;
        private static long _rentMisses = 0L;
        private static long _retiredSubmitted = 0L;
        private static long _pooledTotal = 0L;
        private static long _immediateReleases = 0L;
        private static long _teardownCount = 0L;

        // Offline CLR4 unit test hooks (always null in production)
        internal static Func<int, int, ComputeBufferType, ComputeBuffer> TestAllocHook;
        internal static Action<ComputeBuffer> TestReleaseHook;
        internal static Action TestDetachRtHook;
        internal static Action TestGlFlushHook;

        public static bool PoolingEnabled
        {
            get { return _poolingEnabled; }
            set { _poolingEnabled = value; }
        }
        public static int RetiredCount { get { return _retiredCount; } }
        public static int IdleCount { get { return _idleCount; } }
        public static int IdleBytes { get { return _idleBytes; } }
        public static bool HasAnyBuffers { get { return _retiredCount > 0 || _idleCount > 0; } }
        public static long RentHits { get { return _rentHits; } }
        public static long RentMisses { get { return _rentMisses; } }
        public static long PooledTotal { get { return _pooledTotal; } }
        public static long ImmediateReleases { get { return _immediateReleases; } }
        public static long TeardownCount { get { return _teardownCount; } }

        public static void GetStatsSnapshot(
            out bool poolingEnabled,
            out int retiredCount,
            out int idleCount,
            out int idleBytes,
            out long rentHits,
            out long rentMisses,
            out long retiredSubmitted,
            out long pooledTotal,
            out long immediateReleases,
            out long teardownCount)
        {
            poolingEnabled = _poolingEnabled;
            retiredCount = _retiredCount;
            idleCount = _idleCount;
            idleBytes = _idleBytes;
            rentHits = _rentHits;
            rentMisses = _rentMisses;
            retiredSubmitted = _retiredSubmitted;
            pooledTotal = _pooledTotal;
            immediateReleases = _immediateReleases;
            teardownCount = _teardownCount;
        }

        private static int SafeBytes(int count, int stride)
        {
            if (count <= 0 || stride <= 0) return 0;
            long b = (long)count * (long)stride;
            if (b > int.MaxValue) return int.MaxValue;
            return (int)b;
        }

        private static int CountIdleBucket(int count, int stride, ComputeBufferType type)
        {
            int hits = 0;
            int n = _idleCount;
            for (int i = 0; i < n; i++)
            {
                if (_idle[i].Count == count && _idle[i].Stride == stride && _idle[i].Type == type)
                    hits++;
            }
            return hits;
        }

        public static ComputeBuffer Rent(int count, int stride, ComputeBufferType type)
        {
            if (count <= 0 || stride <= 0) return null;

            if (_poolingEnabled && _idleCount > 0)
            {
                for (int i = 0; i < _idleCount; i++)
                {
                    if (_idle[i].Count == count && _idle[i].Stride == stride &&
                        _idle[i].Type == type && _idle[i].Buffer != null)
                    {
                        ComputeBuffer reused = _idle[i].Buffer;
                        int bytes = _idle[i].Bytes;
                        int last = _idleCount - 1;
                        _idle[i] = _idle[last];
                        _idle[last] = new PoolEntry();
                        _idleCount = last;
                        _idleBytes -= bytes;
                        if (_idleBytes < 0) _idleBytes = 0;
                        _rentHits++;
                        return reused;
                    }
                }
            }

            _rentMisses++;
            return CreateBufferNative(count, stride, type);
        }

        public static void Retire(ref ComputeBuffer buf, int count, int stride, ComputeBufferType type)
        {
            if (buf == null) return;
            ComputeBuffer b = buf;
            buf = null;

            int bytes = SafeBytes(count, stride);
            if (_retiredCount < MaxRetiredBuffers)
            {
                int idx = _retiredCount;
                _retired[idx].Buffer = b;
                _retired[idx].Count = count;
                _retired[idx].Stride = stride;
                _retired[idx].Type = type;
                _retired[idx].Bytes = bytes;
                _retired[idx].FramesRemaining = RetireDelayFrames;
                _retiredCount = idx + 1;
                _retiredSubmitted++;
                return;
            }

            FlushAndReleaseNative(b);
            _immediateReleases++;
        }

        public static void ReleaseImmediate(ref ComputeBuffer buf)
        {
            if (buf == null) return;
            ComputeBuffer b = buf;
            buf = null;
            ReleaseBufferNative(b);
            _immediateReleases++;
        }

        /// <summary>
        /// Advances 8-frame delayed retirement queue by one rendered frame.
        /// Called once per frame by RenderLoop.EndFrameFinalizer (or instancer fallback when RenderLoop is unpatched).
        /// Strict zero-alloc IL: 0 newobj / newarr / box.
        /// </summary>
        public static void TickFrame()
        {
            if (_retiredCount == 0) return;

            int i = 0;
            while (i < _retiredCount)
            {
                int rem = _retired[i].FramesRemaining - 1;
                if (rem > 0)
                {
                    _retired[i].FramesRemaining = rem;
                    i++;
                    continue;
                }

                PoolEntry entry = _retired[i];
                int last = _retiredCount - 1;
                _retired[i] = _retired[last];
                _retired[last].Buffer = null;
                _retired[last].Count = 0;
                _retired[last].Stride = 0;
                _retired[last].Type = ComputeBufferType.Default;
                _retired[last].Bytes = 0;
                _retired[last].FramesRemaining = 0;
                _retiredCount = last;

                if (_poolingEnabled &&
                    entry.Buffer != null &&
                    entry.Bytes > 0 &&
                    _idleCount < MaxIdleBuffers &&
                    ((long)_idleBytes + (long)entry.Bytes) <= MaxIdleBytes &&
                    CountIdleBucket(entry.Count, entry.Stride, entry.Type) < MaxIdlePerBucket)
                {
                    entry.FramesRemaining = 0;
                    _idle[_idleCount] = entry;
                    _idleCount++;
                    _idleBytes += entry.Bytes;
                    _pooledTotal++;
                }
                else
                {
                    ReleaseBufferNative(entry.Buffer);
                    _immediateReleases++;
                }
            }
        }

        public static void ReleaseAll()
        {
            ReleaseAll(false);
        }

        public static void ReleaseAll(bool alreadyFlushed)
        {
            if (_retiredCount == 0 && _idleCount == 0) return;
            ReleaseAllNative(alreadyFlushed);
            Array.Clear(_retired, 0, MaxRetiredBuffers);
            Array.Clear(_idle, 0, MaxIdleBuffers);
            _retiredCount = 0;
            _idleCount = 0;
            _idleBytes = 0;
            _teardownCount++;
        }

        internal static void ResetTestState()
        {
            TestAllocHook = null;
            TestReleaseHook = null;
            TestDetachRtHook = null;
            TestGlFlushHook = null;
            Array.Clear(_retired, 0, MaxRetiredBuffers);
            Array.Clear(_idle, 0, MaxIdleBuffers);
            _retiredCount = 0;
            _idleCount = 0;
            _idleBytes = 0;
            _poolingEnabled = true;
            _rentHits = 0L;
            _rentMisses = 0L;
            _retiredSubmitted = 0L;
            _pooledTotal = 0L;
            _immediateReleases = 0L;
            _teardownCount = 0L;
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static ComputeBuffer CreateUnityBuffer(int count, int stride, ComputeBufferType type)
        {
            return new ComputeBuffer(count, stride, type);
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static void ReleaseUnityBuffer(ComputeBuffer buf)
        {
            try { buf.Release(); } catch { }
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static void DetachRtUnity()
        {
            try { RenderTexture.active = null; } catch { }
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static void GlFlushUnity()
        {
            try { GL.Flush(); } catch { }
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static ComputeBuffer CreateBufferNative(int count, int stride, ComputeBufferType type)
        {
            if (TestAllocHook != null)
                return TestAllocHook(count, stride, type);
            return CreateUnityBuffer(count, stride, type);
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static void ReleaseBufferNative(ComputeBuffer buf)
        {
            if (buf == null) return;
            if (TestReleaseHook != null)
            {
                TestReleaseHook(buf);
                return;
            }
            ReleaseUnityBuffer(buf);
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static void FlushAndReleaseNative(ComputeBuffer buf)
        {
            if (buf == null) return;
            if (TestGlFlushHook != null)
                TestGlFlushHook();
            else
                GlFlushUnity();
            ReleaseBufferNative(buf);
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private static void ReleaseAllNative(bool alreadyFlushed)
        {
            if (!alreadyFlushed)
            {
                if (TestDetachRtHook != null)
                    TestDetachRtHook();
                else
                    DetachRtUnity();

                if (TestGlFlushHook != null)
                    TestGlFlushHook();
                else
                    GlFlushUnity();
            }

            for (int i = 0; i < _retiredCount; i++)
            {
                ComputeBuffer b = _retired[i].Buffer;
                _retired[i].Buffer = null;
                if (b != null) ReleaseBufferNative(b);
            }

            for (int i = 0; i < _idleCount; i++)
            {
                ComputeBuffer b = _idle[i].Buffer;
                _idle[i].Buffer = null;
                if (b != null) ReleaseBufferNative(b);
            }
        }
    }
}
