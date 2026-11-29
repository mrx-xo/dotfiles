// Loaded by movie-blackout.ps1. Selection is separate from desktop access so
// the same rules can be checked without opening or changing any windows.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace MovieBlackout {
    public sealed class DisplayInfo {
        public readonly string Name;
        public readonly Rectangle Bounds;
        public DisplayInfo(string name, Rectangle bounds) { Name = name; Bounds = bounds; }
    }
    public sealed class PlayerInfo {
        public readonly IntPtr Handle;
        public readonly string Screen;
        public readonly Rectangle Bounds;
        public PlayerInfo(IntPtr handle, string screen, Rectangle bounds) {
            Handle = handle; Screen = screen; Bounds = bounds;
        }
    }
    public static class Policy {
        public static DisplayInfo Target(DisplayInfo[] screens, PlayerInfo[] players) {
            if (screens.Length != 2 || screens[0].Name == screens[1].Name)
                throw new InvalidOperationException("Exactly two separate displays are required.");
            if (players.Length != 1)
                throw new InvalidOperationException("Open one visible Jellyfin Media Player window first.");
            PlayerInfo p = players[0];
            int movie = Array.FindIndex(screens, s => s.Name == p.Screen);
            if (movie < 0) throw new InvalidOperationException("Jellyfin's display is unavailable.");
            DisplayInfo target = screens[1 - movie];
            if (target.Bounds.IntersectsWith(p.Bounds))
                throw new InvalidOperationException("Move Jellyfin fully onto one display first.");
            return target;
        }
        // The screen at the far left or far right of the desktop; no player involved.
        public static DisplayInfo Named(DisplayInfo[] screens, string side) {
            if (screens.Length == 0) throw new InvalidOperationException("No display to cover.");
            DisplayInfo pick = screens[0];
            foreach (DisplayInfo s in screens)
                if (side == "left" ? s.Bounds.X < pick.Bounds.X : s.Bounds.X > pick.Bounds.X) pick = s;
            return pick;
        }
        public static bool KeepNamed(DisplayInfo[] initial, DisplayInfo[] current) {
            if (initial.Length != current.Length) return false;
            foreach (DisplayInfo before in initial)
                if (!Array.Exists(current, s => s.Name == before.Name && s.Bounds == before.Bounds)) return false;
            return true;
        }
        public static bool Keep(DisplayInfo[] initial, DisplayInfo[] current,
                                PlayerInfo[] players, IntPtr handle, string movieScreen) {
            if (initial.Length != current.Length) return false;
            foreach (DisplayInfo before in initial)
                if (!Array.Exists(current, s => s.Name == before.Name && s.Bounds == before.Bounds)) return false;
            if (players.Length != 1 || players[0].Handle != handle || players[0].Screen != movieScreen) return false;
            try { Target(current, players); return true; }
            catch (InvalidOperationException) { return false; }
        }
    }
    public static class Desktop {
        [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
        [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out RECT r, int size);
        public static DisplayInfo[] Displays() {
            return Array.ConvertAll(Screen.AllScreens, s => new DisplayInfo(s.DeviceName, s.Bounds));
        }
        public static PlayerInfo[] Players() {
            var found = new List<PlayerInfo>();
            foreach (Process p in Process.GetProcessesByName("JellyfinMediaPlayer")) {
                using (p) {
                    IntPtr h;
                    try { h = p.MainWindowHandle; } catch (InvalidOperationException) { continue; }
                    if (h == IntPtr.Zero || !IsWindowVisible(h) || IsIconic(h)) continue;
                    RECT r;
                    // DWM's visible frame excludes invisible resizing margins on adjacent screens.
                    if (DwmGetWindowAttribute(h, 9, out r, Marshal.SizeOf(typeof(RECT))) != 0 && !GetWindowRect(h, out r)) continue;
                    var bounds = Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom);
                    if (bounds.Width <= 0 || bounds.Height <= 0) continue;
                    found.Add(new PlayerInfo(h, Screen.FromHandle(h).DeviceName, bounds));
                }
            }
            return found.ToArray();
        }
    }
    sealed class Overlay : Form {
        readonly System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
        readonly EventWaitHandle stop;
        readonly string directory;
        readonly DisplayInfo[] initial;
        readonly PlayerInfo player;
        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams {
            get { var cp = base.CreateParams; cp.ExStyle |= 0x08000000 | 0x80; return cp; }
        }
        protected override void WndProc(ref Message m) {
            if (m.Msg == 0x21) { m.Result = new IntPtr(3); return; } // click without activating
            base.WndProc(ref m);
        }
        public Overlay(DisplayInfo target, DisplayInfo[] screens, PlayerInfo movie, EventWaitHandle signal, string dir) {
            stop = signal; directory = dir; initial = screens; player = movie;
            Text = "Movie blackout - click to restore";
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.Manual;
            Bounds = target.Bounds;
            BackColor = Color.Black;
            ShowInTaskbar = false;
            TopMost = true;
            MouseDown += delegate { Close(); };
            timer.Interval = 500;
            timer.Tick += delegate {
                try {
                    if (stop.WaitOne(0) || File.Exists(Path.Combine(directory, "stop")) ||
                        !(player == null ? Policy.KeepNamed(initial, Desktop.Displays())
                            : Policy.Keep(initial, Desktop.Displays(), Desktop.Players(), player.Handle, player.Screen))) Close();
                } catch { Close(); } // losing desktop access must never leave a cover behind
            };
            Shown += delegate {
                // A tiling manager moving the overlay must not cover the wrong screen.
                if (Bounds != target.Bounds || stop.WaitOne(0)) { Close(); return; }
                File.WriteAllText(Path.Combine(directory, "status.txt"), "active; target=" + target.Name + "; pid=" + Process.GetCurrentProcess().Id);
                timer.Start();
            };
        }
        protected override void Dispose(bool disposing) {
            if (disposing) timer.Dispose();
            base.Dispose(disposing);
        }
    }
    // The short command lock protects signal creation/deletion; the owner lock
    // lives for the overlay. Off never waits for the overlay to finish.
    public sealed class Coordinator {
        readonly string prefix, directory;
        public Coordinator(string name, string dir) { prefix = name; directory = dir; }
        internal static void Enter(Mutex mutex) {
            try { if (!mutex.WaitOne(5000)) throw new TimeoutException("Movie blackout command is busy."); }
            catch (AbandonedMutexException) { }
        }
        public Session Begin(string action) {
            if (action != "toggle" && action != "off" && action != "left" && action != "right") throw new ArgumentException("Unknown action.");
            if (action == "left" || action == "right") return BeginNamed();
            using (var commands = new Mutex(false, prefix + "Commands")) {
                Enter(commands);
                try {
                    if (action == "off") {
                        File.WriteAllText(Path.Combine(directory, "stop"), "off");
                        Controller.RequestStop(prefix + "Stop", 0);
                        return null;
                    }
                    // Bridge the initial temporary overlay without replacing it
                    // during playback. Its heartbeat has this distinctive field.
                    string status = Path.Combine(directory, "status.txt");
                    if (File.Exists(status) && DateTime.UtcNow - File.GetLastWriteTimeUtc(status) < TimeSpan.FromSeconds(2) &&
                        File.ReadAllText(status).Contains("movieStillForeground=")) {
                        File.WriteAllText(Path.Combine(directory, "stop"), "off");
                        return null;
                    }
                    var owner = new Mutex(false, prefix + "Owner");
                    bool acquired;
                    try { acquired = owner.WaitOne(0); } catch (AbandonedMutexException) { acquired = true; }
                    if (!acquired) {
                        owner.Dispose();
                        if (!Controller.RequestStop(prefix + "Stop", 0)) throw new InvalidOperationException("Overlay owner has no stop signal.");
                        return null;
                    }
                    try {
                        File.Delete(Path.Combine(directory, "stop"));
                        // Prior owner disposes its event before releasing ownership,
                        // under this same command lock. Never Reset a live signal.
                        var signal = new EventWaitHandle(false, EventResetMode.ManualReset, prefix + "Stop");
                        return new Session(prefix, owner, signal);
                    } catch { owner.ReleaseMutex(); owner.Dispose(); throw; }
                } finally { commands.ReleaseMutex(); }
            }
        }
        // A named cover replaces any live overlay. The command lock is dropped
        // between tries because the old owner needs it to release ownership.
        Session BeginNamed() {
            var owner = new Mutex(false, prefix + "Owner");
            var clock = Stopwatch.StartNew();
            try {
                do {
                    using (var commands = new Mutex(false, prefix + "Commands")) {
                        Enter(commands);
                        try {
                            bool acquired;
                            try { acquired = owner.WaitOne(0); } catch (AbandonedMutexException) { acquired = true; }
                            if (acquired) {
                                try {
                                    File.Delete(Path.Combine(directory, "stop"));
                                    var signal = new EventWaitHandle(false, EventResetMode.ManualReset, prefix + "Stop");
                                    return new Session(prefix, owner, signal);
                                } catch { owner.ReleaseMutex(); throw; }
                            }
                            Controller.RequestStop(prefix + "Stop", 0);
                        } finally { commands.ReleaseMutex(); }
                    }
                    Thread.Sleep(25);
                } while (clock.ElapsedMilliseconds < 2000);
                throw new TimeoutException("The previous overlay did not release in time.");
            } catch { owner.Dispose(); throw; }
        }
    }
    public sealed class Session : IDisposable {
        readonly string prefix;
        readonly Mutex owner;
        public readonly EventWaitHandle Stop;
        internal Session(string name, Mutex mutex, EventWaitHandle signal) { prefix = name; owner = mutex; Stop = signal; }
        public void Dispose() {
            using (var commands = new Mutex(false, prefix + "Commands")) {
                Coordinator.Enter(commands);
                try { Stop.Dispose(); owner.ReleaseMutex(); owner.Dispose(); }
                finally { commands.ReleaseMutex(); }
            }
        }
    }
    public static class Controller {
        public static bool RequestStop(string name, int waitMilliseconds) {
            var clock = Stopwatch.StartNew();
            do {
                try { using (var signal = EventWaitHandle.OpenExisting(name)) { signal.Set(); return true; } }
                catch (WaitHandleCannotBeOpenedException) { }
                if (clock.ElapsedMilliseconds >= waitMilliseconds) return false;
                Thread.Sleep(25);
            } while (true);
        }
        public static void Execute(string action, string directory) {
            if (action != "toggle" && action != "off" && action != "check" && action != "left" && action != "right") throw new ArgumentException("Unknown action.");
            Directory.CreateDirectory(directory);
            if (action == "check") {
                Desktop.SetProcessDPIAware();
                var target = Policy.Target(Desktop.Displays(), Desktop.Players());
                File.WriteAllText(Path.Combine(directory, "check.txt"), "ready; target=" + target.Name + "; bounds=" + target.Bounds);
                return;
            }
            var coordinator = new Coordinator("Local\\DotfilesMovieBlackout", directory);
            using (var session = coordinator.Begin(action)) {
                if (session == null) return;
                try {
                    Desktop.SetProcessDPIAware();
                    var screens = Desktop.Displays();
                    bool named = action == "left" || action == "right";
                    PlayerInfo[] players = named ? null : Desktop.Players();
                    var target = named ? Policy.Named(screens, action) : Policy.Target(screens, players);
                    if (session.Stop.WaitOne(0)) return;
                    using (var overlay = new Overlay(target, screens, named ? null : players[0], session.Stop, directory)) Application.Run(overlay);
                } finally { File.WriteAllText(Path.Combine(directory, "status.txt"), "closed"); }
            }
        }
    }
}
