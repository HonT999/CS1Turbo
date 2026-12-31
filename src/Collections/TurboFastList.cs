/*
 * MIT License
 * Copyright (c) 2019 pcfantasy (TransferManagerCE)
 * Original gist (c) 2015 Yuri Tikhomirov @ VRARLab
 *
 * Adapted from Sleepy334/TransferManagerCE (commit cbcbdb0, Source/TransferManagerCE 3.0/Common/FastList.cs):
 * https://github.com/Sleepy334/TransferManagerCE
 * Source gist: https://gist.github.com/yuri-tikhomirov/6bb2cc1a04391451ba60
 * CS1 Turbo adaptations:
 *   - Renamed to TurboFastList<T> under CS1Turbo.Collections to avoid colliding with ColossalFramework.FastList<T>.
 *   - C# 3.0 / .NET 3.5 compatibility (`enumerator == null` instead of `is null`).
 *   - Added IsEnumeratorRetained read-only property for offline unit verification.
 *
 * WARNINGS:
 *   - NOT thread-safe! Use only on a single thread (e.g. Unity main thread).
 *   - Nested foreach loops on the same TurboFastList<T> safely fall back to base List<T>.GetEnumerator(),
 *     which boxes under Mono 2.x; avoid nested iteration on hot paths.
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */
using System;
using System.Collections;
using System.Collections.Generic;

namespace CS1Turbo.Collections
{
    /// <summary>
    /// List&lt;T&gt; specialization that caches a reference-type enumerator so foreach does not box
    /// List&lt;T&gt;.Enumerator as IDisposable on Mono 2.x / Unity 5.6.
    /// Single-thread only; nested enumeration safely falls back to base.GetEnumerator().
    /// </summary>
    public class TurboFastList<T> : List<T>
    {
        private CustomEnumerator _enumerator = null;
        private bool _isEnumeratorRetained = false;

        public bool IsEnumeratorRetained { get { return _isEnumeratorRetained; } }

        public TurboFastList()
            : base()
        {
        }

        public TurboFastList(int capacity)
            : base(capacity)
        {
        }

        public TurboFastList(IEnumerable<T> collection)
            : base(collection)
        {
        }

        private IEnumerator<T> RetainEnumerator()
        {
            if (_enumerator == null)
            {
                _enumerator = new CustomEnumerator(this);
                _isEnumeratorRetained = true;
                return _enumerator;
            }
            if (_isEnumeratorRetained)
            {
                // Re-entrant nested foreach fallback; keeps correctness without corrupting outer loop.
                return base.GetEnumerator();
            }
            _isEnumeratorRetained = true;
            _enumerator.ResetInternal();
            return _enumerator;
        }

        internal void ReleaseEnumerator(CustomEnumerator enumerator)
        {
            if (ReferenceEquals(enumerator, _enumerator))
                _isEnumeratorRetained = false;
        }

        private Enumerator GetBaseEnumerator()
        {
            return base.GetEnumerator();
        }

        new public IEnumerator<T> GetEnumerator()
        {
            return RetainEnumerator();
        }

        public sealed class CustomEnumerator : IEnumerator<T>, IEnumerator
        {
            private readonly TurboFastList<T> _list;
            private Enumerator _enumerator;

            public CustomEnumerator(TurboFastList<T> list)
            {
                _list = list;
                _enumerator = list.GetBaseEnumerator();
            }

            public void ResetInternal()
            {
                _enumerator = _list.GetBaseEnumerator();
            }

            bool IEnumerator.MoveNext()
            {
                return _enumerator.MoveNext();
            }

            void IEnumerator.Reset()
            {
                _enumerator = _list.GetBaseEnumerator();
            }

            object IEnumerator.Current
            {
                get { return _enumerator.Current; }
            }

            T IEnumerator<T>.Current
            {
                get { return _enumerator.Current; }
            }

            void IDisposable.Dispose()
            {
                _enumerator.Dispose();
                _list.ReleaseEnumerator(this);
            }
        }
    }
}
