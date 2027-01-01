using System;
using System.Collections.Generic;
using System.IO;
using UnityEngine;

namespace CS1Turbo
{
    public static class SafetyGuard
    {
        public const int MaxConsecutiveErrors = 3;

        private static readonly object _sync = new object();
        private static readonly Dictionary<string, int> _errorCounts = new Dictionary<string, int>();
        private static readonly Dictionary<string, bool> _tripped = new Dictionary<string, bool>();
        private static readonly Dictionary<string, string> _lastErrors = new Dictionary<string, string>();
        private static string _logPath;

        public static string DataDir
        {
            get
            {
                string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                string dir = Path.Combine(Path.Combine(Path.Combine(local, "Colossal Order"), "Cities_Skylines"), "CS1Turbo");
                if (!Directory.Exists(dir)) Directory.CreateDirectory(dir);
                return dir;
            }
        }

        public static bool PreviousSessionUnclean { get; private set; }
        public static string PreviousLastAction { get; private set; }
        private static bool _previousSessionChecked;

        public static void CheckPreviousUncleanShutdown()
        {
            lock (_sync)
            {
                // Do not mistake our current session for a previous one on re-enable.
                if (_previousSessionChecked) return;
                _previousSessionChecked = true;
                PreviousLastAction = "Unknown";
                try
                {
                    string sessionPath = Path.Combine(DataDir, "CS1Turbo_Session.state");
                    PreviousSessionUnclean = File.Exists(sessionPath);
                    if (!PreviousSessionUnclean) return;
                    string actionPath = Path.Combine(DataDir, "CS1Turbo_LastAction.log");
                    if (File.Exists(actionPath))
                    {
                        string action = File.ReadAllText(actionPath).Replace('\r', ' ').Replace('\n', ' ').Trim();
                        if (action.Length > 0) PreviousLastAction = action;
                    }
                    // Consume the stale sentinel so one past crash does not repeat on future restarts.
                    try { File.Delete(sessionPath); } catch { }
                }
                catch (Exception ex) { LogError("SafetyGuard.CheckPreviousSession", ex); }
                if (PreviousSessionUnclean)
                    Log("WARNING: Previous session ended uncleanly (last: " + PreviousLastAction + ").");
            }
        }

        public static void BeginSession(string label)
        {
            try
            {
                lock (_sync)
                {
                    File.WriteAllText(Path.Combine(DataDir, "CS1Turbo_Session.state"),
                        DateTime.UtcNow.ToString("o") + " " + (label ?? "Unknown").Replace('\r', ' ').Replace('\n', ' '));
                }
            }
            catch (Exception ex) { LogError("SafetyGuard.BeginSession", ex); }
        }

        public static void EndSessionCleanly()
        {
            try
            {
                lock (_sync)
                {
                    string path = Path.Combine(DataDir, "CS1Turbo_Session.state");
                    if (File.Exists(path)) File.Delete(path);
                }
            }
            catch (Exception ex) { LogError("SafetyGuard.EndSession", ex); }
        }

        public static void RecordLastOptimization(string action)
        {
            try
            {
                lock (_sync)
                {
                    File.WriteAllText(Path.Combine(DataDir, "CS1Turbo_LastAction.log"),
                        (action ?? "Unknown").Replace('\r', ' ').Replace('\n', ' '));
                }
            }
            catch { } // Best-effort overwrite only; never produce repeated log messages.
        }

        public static string ExportDir
        {
            get
            {
                string dir = Path.Combine(DataDir, "exports");
                if (!Directory.Exists(dir)) Directory.CreateDirectory(dir);
                return dir;
            }
        }

        private static string LogPath
        {
            get
            {
                if (_logPath == null) _logPath = Path.Combine(DataDir, "CS1Turbo.log");
                return _logPath;
            }
        }

        public static void Log(string msg)
        {
            string line = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + " [CS1Turbo] " + msg;
            try
            {
                Debug.Log("[CS1Turbo] " + msg);
                lock (_sync)
                {
                    File.AppendAllText(LogPath, line + Environment.NewLine);
                }
            }
            catch { }
        }

        public static void LogError(string module, Exception ex)
        {
            string detail = ex != null ? (ex.GetType().Name + ": " + ex.Message) : "Unknown error";
            Log("ERROR [" + module + "] " + detail);
        }

        public static bool IsTripped(string module)
        {
            lock (_sync)
            {
                bool val;
                return _tripped.TryGetValue(module, out val) && val;
            }
        }

        public static string GetLastError(string module)
        {
            lock (_sync)
            {
                string msg;
                return _lastErrors.TryGetValue(module, out msg) ? msg : "";
            }
        }

        public static string GetTrippedSummary()
        {
            lock (_sync)
            {
                List<string> items = new List<string>();
                foreach (KeyValuePair<string, bool> kv in _tripped)
                {
                    if (kv.Value) items.Add(kv.Key);
                }
                return items.Count == 0 ? "None" : string.Join(", ", items.ToArray());
            }
        }

        public static void RecordSuccess(string module)
        {
            lock (_sync)
            {
                if (_errorCounts.ContainsKey(module)) _errorCounts[module] = 0;
            }
        }

        /// <summary>Returns true if the module just tripped and must be disabled.</summary>
        public static bool RecordError(string module, Exception ex)
        {
            LogError(module, ex);
            lock (_sync)
            {
                int count = 0;
                _errorCounts.TryGetValue(module, out count);
                count++;
                _errorCounts[module] = count;
                _lastErrors[module] = ex != null ? ex.Message : "Unknown";
                if (count >= MaxConsecutiveErrors)
                {
                    bool already = false;
                    _tripped.TryGetValue(module, out already);
                    _tripped[module] = true;
                    if (!already)
                    {
                        Log("WATCHDOG TRIPPED: Auto-disabled module '" + module + "' after " + count + " consecutive errors.");
                        return true;
                    }
                }
                return false;
            }
        }

        public static void ResetAll()
        {
            lock (_sync)
            {
                _errorCounts.Clear();
                _tripped.Clear();
                _lastErrors.Clear();
            }
        }

        public static bool RunSafe(string module, Action action)
        {
            if (IsTripped(module)) return false;
            try
            {
                action();
                RecordSuccess(module);
                return true;
            }
            catch (Exception ex)
            {
                RecordError(module, ex);
                return false;
            }
        }
    }
}
