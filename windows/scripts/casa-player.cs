// Native window state only. No global keystrokes, process termination, or display changes.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

public static class CasaPlayerWindow {
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct MonitorInfo { public int Size; public Rect Monitor, Work; public uint Flags; }
    delegate bool EnumProc(IntPtr window, IntPtr data);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc callback, IntPtr data);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr window, int index);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr window, uint flags);
    [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr window, int command);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr window, uint message, IntPtr wparam, IntPtr lparam);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll", SetLastError=true)] static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr desktop);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool GetUserObjectInformation(IntPtr handle, int index, StringBuilder data, int length, out int needed);

    public static void RequireDesktop() {
        SetProcessDPIAware();
        IntPtr desktop = OpenInputDesktop(0, false, 0x0100); // DESKTOP_SWITCHDESKTOP: denied on lock screen
        if (desktop == IntPtr.Zero)
            throw new Exception("Unlock the Windows desktop first.");
        try {
            int needed; var name = new StringBuilder(256);
            if (Process.GetCurrentProcess().SessionId == 0 || !GetUserObjectInformation(desktop, 2, name, 512, out needed)
                || name.ToString() != "Default") throw new Exception("Unlock the Windows desktop first.");
        } finally { CloseDesktop(desktop); }
    }
    public static IntPtr Find() {
        var ids = new HashSet<uint>();
        foreach (Process p in Process.GetProcessesByName("JellyfinMediaPlayer")) {
            using (p) if (p.SessionId == Process.GetCurrentProcess().SessionId) ids.Add((uint)p.Id);
        }
        var windows = new List<IntPtr>();
        EnumWindows(delegate(IntPtr w, IntPtr unused) {
            uint pid; GetWindowThreadProcessId(w, out pid);
            if (ids.Contains(pid) && IsWindowVisible(w)) windows.Add(w);
            return true;
        }, IntPtr.Zero);
        if (windows.Count > 1) throw new Exception("More than one player window is open.");
        return windows.Count == 1 ? windows[0] : IntPtr.Zero;
    }
    public static bool Covers(Rect window, Rect monitor, int style) {
        return (style & 0x00C00000) == 0 && Math.Abs(window.Left-monitor.Left) <= 2
            && Math.Abs(window.Top-monitor.Top) <= 2 && Math.Abs(window.Right-monitor.Right) <= 2
            && Math.Abs(window.Bottom-monitor.Bottom) <= 2;
    }
    public static bool Fullscreen(IntPtr w) {
        Rect rect;
        var info = new MonitorInfo(); info.Size = Marshal.SizeOf(info);
        return w != IntPtr.Zero && !IsIconic(w) && GetWindowRect(w, out rect)
            && GetMonitorInfo(MonitorFromWindow(w, 2), ref info) && Covers(rect, info.Monitor, GetWindowLong(w, -16));
    }
    public static bool Foreground(IntPtr w) { return w != IntPtr.Zero && GetForegroundWindow() == w; }
    public static void Focus(IntPtr w) {
        if (IsIconic(w)) ShowWindow(w, 9);
        uint pid; uint thread = GetWindowThreadProcessId(GetForegroundWindow(), out pid);
        uint ours = GetCurrentThreadId();
        bool attached = thread != ours && thread != 0 && AttachThreadInput(ours, thread, true);
        try { SetForegroundWindow(w); }
        finally { if (attached) AttachThreadInput(ours, thread, false); }
    }
    public static void Toggle(IntPtr w) {
        if (!PostMessage(w, 0x0100, new IntPtr(0x7A), new IntPtr(1)) ||
            !PostMessage(w, 0x0101, new IntPtr(0x7A), new IntPtr(unchecked((int)0xC0000001))))
            throw new Exception("Could not send fullscreen to the player.");
    }
}
