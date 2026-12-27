using System.Runtime.InteropServices;

namespace Lcc.App;

/// The parts of Windows that WPF has no words for.
static partial class Native
{
    [ComImport, Guid("DCB00008-570F-4A9B-8D69-199FDBA5723B"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface INetworkCostManager { void GetCost(out uint cost, nint address); }

    /// The connection is paid by its use, or limited: Windows calls it metered.
    public static bool IsMetered()
    {
        try
        {
            var manager = (INetworkCostManager)Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("DCB00C01-570F-4A9B-8D69-199FDBA5723B"))!)!;
            manager.GetCost(out var cost, 0);
            return cost != 0 && (cost & 1) == 0;
        }
        catch { return false; }
    }

    public struct Point { public int X, Y; }
    public struct Rect { public int Left, Top, Right, Bottom; }

    const int ExtendedStyle = -20;
    const nint ToolWindow = 0x80, NoActivate = 0x08000000;

    /// Not in Alt-Tab. Unless it may be active, a click on it leaves the keyboard with the
    /// program being typed in.
    public static void SetActivatable(nint window, bool may)
    {
        var style = GetWindowLongPtrW(window, ExtendedStyle) | ToolWindow;
        SetWindowLongPtrW(window, ExtendedStyle, may ? style & ~NoActivate : style | NoActivate);
    }

    public static Point Cursor() { GetCursorPos(out var point); return point; }

    public static void Move(nint window, int x, int y) => SetWindowPos(window, -1, x, y, 0, 0, 0x0001 | 0x0010 | 0x0200);

    public static double Scale(nint window) => GetDpiForWindow(window) / 96.0;

    public static double ScaleAt(Point point) => GetDpiForMonitor(MonitorFromPoint(point, 2), 0, out uint dpi, out _) == 0 ? dpi / 96.0 : 1;

    /// Whether the left button is down, and whether either was pressed since last asked: a
    /// quick click comes and goes between two looks.
    public static (bool Down, bool Clicked) Buttons()
    {
        int left = GetAsyncKeyState(1), right = GetAsyncKeyState(2);
        return ((left & 0x8000) != 0, ((left | right) & 0x8001) != 0);
    }

    /// While the widget is dragged the keyboard is with another program: Windows hands Esc
    /// over for that long (WM_HOTKEY).
    public static void AskForEscape(nint window, bool on) { if (on) RegisterHotKey(window, 1, 0x4000, 27); else UnregisterHotKey(window, 1); }

    public const int PanelKey = 2;

    /// Ctrl+Alt+Shift+L, which opens the panel from any program. False when another program
    /// has it.
    public static bool PanelShortcut(nint window, bool on)
    {
        UnregisterHotKey(window, PanelKey);
        // Control, Alt and Shift, and not again while it is held.
        return !on || RegisterHotKey(window, PanelKey, 0x0001 | 0x0002 | 0x0004 | 0x4000, 0x4C);
    }

    static string Kind(nint window)
    {
        var name = new char[64];
        return new string(name, 0, GetClassNameW(window, name, name.Length));
    }

    /// A window of some program, not one of this app, the desktop or the taskbar.
    public static bool IsProgram(nint window)
    {
        GetWindowThreadProcessId(window, out int pid);
        return pid != Environment.ProcessId && window != GetShellWindow() && Kind(window) is not ("WorkerW" or "Progman" or "Shell_TrayWnd" or "Shell_SecondaryTrayWnd" or "NotifyIconOverflowWindow"
            or "TopLevelWindowForOverflowXamlIsland" or "XamlExplorerHostIslandWindow" or "Windows.UI.Core.CoreWindow" or "Xaml_WindowedPopupClass" or "");
    }

    /// Windows come and go while they are looked at, so going from one to the next may never
    /// end by itself.
    const int Most = 2000;

    /// There to be seen. Apps that are suspended and windows on other desktops are cloaked.
    static bool IsShown(nint window) => IsWindowVisible(window) && !IsIconic(window) && !(DwmGetWindowAttribute(window, 14, out int cloaked, 4) == 0 && cloaked != 0);

    /// Who gets the keyboard back: the program that had it, or the next one below when that
    /// one was closed or minimized meanwhile, or the desktop.
    public static void GiveKeyboard(nint before)
    {
        if (before != 0 && IsShown(before) && SetForegroundWindow(before)) return;
        int left = Most;
        for (nint window = GetWindow(GetForegroundWindow(), 0); window != 0 && left-- > 0; window = GetWindow(window, 2))
            // Not tool windows and ones that never take the keyboard.
            if (IsShown(window) && IsProgram(window) && (GetWindowLongPtrW(window, ExtendedStyle) & 0x08000080) == 0 && SetForegroundWindow(window)) return;
        SetForegroundWindow(GetShellWindow());
    }

    /// Brings forward the window of the nearest of these processes that has one: the
    /// terminal or editor an agent runs in. Minimized, it is restored; on another desktop it
    /// is left alone. False when none has a window.
    public static bool ShowWindowOf(IReadOnlyList<int> pids)
    {
        // Its console first: the window it prints into, also when that is Windows Terminal's.
        if (pids.Count > 0 && CommandRun.ConsoleWindowOf(pids[0]) is not 0 and var console)
        {
            var owner = GetAncestor(console, 3);
            foreach (var window in (nint[])[console, owner])
                if (window != 0 && IsWindowVisible(window) && !(DwmGetWindowAttribute(window, 14, out int hidden, 4) == 0 && hidden != 0)) return Bring(window);
        }
        (nint Window, int Rank) best = (0, int.MaxValue);
        int left = Most;
        for (nint window = GetWindow(GetForegroundWindow(), 0); window != 0 && left-- > 0; window = GetWindow(window, 2))
        {
            if (!IsWindowVisible(window) || (DwmGetWindowAttribute(window, 14, out int cloaked, 4) == 0 && cloaked != 0) || !IsProgram(window)) continue;
            // Tool windows and those that never take the keyboard are not the program's own.
            if ((GetWindowLongPtrW(window, ExtendedStyle) & 0x08000080) != 0 || GetWindow(window, 4) != 0) continue;
            GetWindowThreadProcessId(window, out int pid);
            int rank = pids.IndexOf(pid);
            if (rank >= 0 && rank < best.Rank) best = (window, rank);
        }
        return best.Window != 0 && Bring(best.Window);
    }

    static bool Bring(nint window)
    {
        if (IsIconic(window)) ShowWindow(window, 9);
        return SetForegroundWindow(window);
    }

    static int IndexOf(this IReadOnlyList<int> list, int value)
    {
        for (int i = 0; i < list.Count; i++) if (list[i] == value) return i;
        return -1;
    }

    /// How much of its display the topmost program at a point takes: all of it (a film, a
    /// game), or all but the taskbar, with its title bar or its tabs at the top.
    public static (bool FullScreen, bool Maximized) Below(nint widget, Point at, System.Drawing.Rectangle display)
    {
        // From the top down, window by window.
        int left = Most;
        for (nint window = GetWindow(widget, 0); window != 0 && left-- > 0; window = GetWindow(window, 2))
        {
            if (window == widget || !IsShown(window) || !GetWindowRect(window, out var rect)) continue;
            if (at.X < rect.Left || at.X >= rect.Right || at.Y < rect.Top || at.Y >= rect.Bottom) continue;
            // Windows that take no clicks, and tool windows: what a drawing tool or a game
            // lays over the whole display.
            if ((GetWindowLongPtrW(window, ExtendedStyle) & 0x080000A0) != 0) continue;
            if (Kind(window) is "WorkerW" or "Progman") return default;
            if (!IsProgram(window)) continue;
            bool covers = rect.Left <= display.Left && rect.Top <= display.Top && rect.Right >= display.Right && rect.Bottom >= display.Bottom;
            // Browsers stay maximized in full screen and only lose their frame.
            bool framed = (GetWindowLongPtrW(window, -16) & 0x00040000) != 0;
            bool full = covers && (!IsZoomed(window) || !framed);
            return (full, !full && IsZoomed(window));
        }
        return default;
    }

    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetCursorPos(out Point point);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool SetWindowPos(nint window, nint after, int x, int y, int width, int height, uint flags);
    [LibraryImport("user32.dll")] private static partial nint GetWindowLongPtrW(nint window, int index);
    [LibraryImport("user32.dll")] private static partial nint SetWindowLongPtrW(nint window, int index, nint value);
    [LibraryImport("user32.dll")] private static partial uint GetDpiForWindow(nint window);
    [LibraryImport("user32.dll")] private static partial nint MonitorFromPoint(Point point, uint flags);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool RegisterHotKey(nint window, int id, uint modifiers, uint key);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool UnregisterHotKey(nint window, int id);
    [LibraryImport("shcore.dll")] private static partial int GetDpiForMonitor(nint monitor, int kind, out uint x, out uint y);
    [LibraryImport("user32.dll")] private static partial short GetAsyncKeyState(int key);
    [LibraryImport("user32.dll")] public static partial nint GetForegroundWindow();
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool SetForegroundWindow(nint window);
    [LibraryImport("user32.dll")] public static partial nint GetShellWindow();
    [LibraryImport("user32.dll")] private static partial nint GetWindow(nint window, uint which);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool IsWindowVisible(nint window);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool ShowWindow(nint window, int how);
    [LibraryImport("user32.dll")] private static partial nint GetAncestor(nint window, uint which);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool IsIconic(nint window);
    [LibraryImport("dwmapi.dll")] private static partial int DwmGetWindowAttribute(nint window, int attribute, out int value, int size);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetWindowRect(nint window, out Rect rect);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool IsZoomed(nint window);
    [LibraryImport("user32.dll")] private static partial uint GetWindowThreadProcessId(nint window, out int pid);
    [LibraryImport("user32.dll", StringMarshalling = StringMarshalling.Utf16)] private static partial int GetClassNameW(nint window, [Out] char[] name, int count);
}
