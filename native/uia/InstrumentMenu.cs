using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

// Only the documented Windows window/menu primitives used by the SONAR picker.
public static class InstrumentMenu {
    const uint SoftSynthCommand = 0x83FC;
    const uint ByPosition = 0x0400;

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string name);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int length);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetClassName(IntPtr hwnd, StringBuilder text, int length);
    [DllImport("user32.dll")]
    static extern IntPtr SendMessageTimeout(IntPtr hwnd, uint message, IntPtr w, IntPtr l,
        uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll")]
    static extern bool PostMessage(IntPtr hwnd, uint message, IntPtr w, IntPtr l);
    [DllImport("user32.dll")]
    public static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")]
    public static extern bool IsWindowEnabled(IntPtr hwnd);
    [DllImport("user32.dll")]
    static extern IntPtr GetMenu(IntPtr frame);
    [DllImport("user32.dll")]
    static extern IntPtr GetSubMenu(IntPtr menu, int index);
    [DllImport("user32.dll")]
    static extern int GetMenuItemCount(IntPtr menu);
    [DllImport("user32.dll")]
    static extern uint GetMenuItemID(IntPtr menu, int index);
    [DllImport("user32.dll")]
    static extern uint GetMenuState(IntPtr menu, uint index, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetMenuString(IntPtr menu, uint index, StringBuilder label, int size, uint flags);

    public static string Caption(IntPtr hwnd) {
        var text = new StringBuilder(1024);
        GetWindowText(hwnd, text, text.Capacity);
        return text.ToString();
    }

    public static IntPtr ActiveDocument(IntPtr frame) {
        var mdi = FindWindowEx(frame, IntPtr.Zero, "MDIClient", null);
        IntPtr active;
        if (mdi == IntPtr.Zero || SendMessageTimeout(mdi, 0x0229, IntPtr.Zero,
            IntPtr.Zero, 2, 500, out active) == IntPtr.Zero) return IntPtr.Zero;
        return active;
    }

    public static IntPtr[] Popups(int pid) {
        var windows = new List<IntPtr>();
        for (var hwnd = Mouse.GetTopWindow(IntPtr.Zero); hwnd != IntPtr.Zero;
            hwnd = Mouse.GetWindow(hwnd, Mouse.GW_HWNDNEXT)) {
            if (Mouse.PidOf(hwnd) != pid || !Mouse.IsWindowVisible(hwnd)) continue;
            var cls = new StringBuilder(64);
            GetClassName(hwnd, cls, cls.Capacity);
            if (cls.ToString().StartsWith("JUCE", StringComparison.Ordinal)) windows.Add(hwnd);
        }
        return windows.ToArray();
    }

    public static IntPtr[] Dialogs(IntPtr frame) {
        var windows = new List<IntPtr>();
        for (var hwnd = Mouse.GetTopWindow(IntPtr.Zero); hwnd != IntPtr.Zero;
            hwnd = Mouse.GetWindow(hwnd, Mouse.GW_HWNDNEXT)) {
            if (Mouse.GetWindow(hwnd, 4) != frame || !Mouse.IsWindowVisible(hwnd)) continue;
            var cls = new StringBuilder(64);
            GetClassName(hwnd, cls, cls.Capacity);
            if (cls.ToString() == "#32770") windows.Add(hwnd);
        }
        return windows.ToArray();
    }

    static bool HasSoftSynthCommand(IntPtr menu) {
        int count = GetMenuItemCount(menu);
        for (int i = 0; i < count; i++) {
            var sub = GetSubMenu(menu, i);
            if (sub != IntPtr.Zero && HasSoftSynthCommand(sub)) return true;
            if (GetMenuItemID(menu, i) != SoftSynthCommand ||
                (GetMenuState(menu, (uint)i, ByPosition) & 3) != 0) continue;
            var text = new StringBuilder(128);
            GetMenuString(menu, (uint)i, text, text.Capacity, ByPosition);
            var label = text.ToString().Split('\t')[0].Replace("&", "").Trim();
            int accelerator = label.LastIndexOf('(');
            if (accelerator >= 0) label = label.Substring(0, accelerator);
            label = label.TrimEnd(' ', '.', '…');
            if (label == "软音源" || label == "Soft Synth" || label == "Soft Synths") return true;
        }
        return false;
    }

    public static bool Open(IntPtr frame) {
        return HasSoftSynthCommand(GetMenu(frame)) &&
            PostMessage(frame, 0x0111, new IntPtr(SoftSynthCommand), IntPtr.Zero);
    }

    public static void Dismiss(IntPtr popup) {
        // Address Escape to the picker itself, never to the foreground app.
        PostMessage(popup, 0x0100, new IntPtr(27), new IntPtr(1));
    }
}
