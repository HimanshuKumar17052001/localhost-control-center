using System.Runtime.InteropServices;

namespace Lcc.App;

/// The parts of Windows that WPF has no words for.
static partial class Native
{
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

    public static bool IsButtonDown => (GetAsyncKeyState(1) & 0x8000) != 0;

    /// Esc is down, or was since this was last asked.
    public static bool IsEscape => (GetAsyncKeyState(27) & 0x8001) != 0;

    /// How much of a display the window in front takes: all of it (a film, a game), or all
    /// but the taskbar, with its title bar or tabs where the widget is.
    public static (bool FullScreen, bool Maximized) InFront(System.Drawing.Rectangle display)
    {
        var window = GetForegroundWindow();
        if (window == 0 || window == GetShellWindow() || !GetWindowRect(window, out var rect)) return default;
        GetWindowThreadProcessId(window, out int pid);
        var name = new char[64];
        var kind = new string(name, 0, GetClassNameW(window, name, name.Length));
        if (pid == Environment.ProcessId || kind is "WorkerW" or "Progman" or "Shell_TrayWnd" or "Windows.UI.Core.CoreWindow" or "XamlExplorerHostIslandWindow") return default;
        bool covers = rect.Left <= display.Left && rect.Top <= display.Top && rect.Right >= display.Right && rect.Bottom >= display.Bottom;
        bool here = rect.Left < display.Right && rect.Right > display.Left && rect.Top < display.Bottom && rect.Bottom > display.Top;
        return (covers && !IsZoomed(window), here && IsZoomed(window));
    }

    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetCursorPos(out Point point);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool SetWindowPos(nint window, nint after, int x, int y, int width, int height, uint flags);
    [LibraryImport("user32.dll")] private static partial nint GetWindowLongPtrW(nint window, int index);
    [LibraryImport("user32.dll")] private static partial nint SetWindowLongPtrW(nint window, int index, nint value);
    [LibraryImport("user32.dll")] private static partial uint GetDpiForWindow(nint window);
    [LibraryImport("user32.dll")] private static partial nint MonitorFromPoint(Point point, uint flags);
    [LibraryImport("shcore.dll")] private static partial int GetDpiForMonitor(nint monitor, int kind, out uint x, out uint y);
    [LibraryImport("user32.dll")] private static partial short GetAsyncKeyState(int key);
    [LibraryImport("user32.dll")] public static partial nint GetForegroundWindow();
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] public static partial bool SetForegroundWindow(nint window);
    [LibraryImport("user32.dll")] private static partial nint GetShellWindow();
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool GetWindowRect(nint window, out Rect rect);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool IsZoomed(nint window);
    [LibraryImport("user32.dll")] private static partial uint GetWindowThreadProcessId(nint window, out int pid);
    [LibraryImport("user32.dll", StringMarshalling = StringMarshalling.Utf16)] private static partial int GetClassNameW(nint window, [Out] char[] name, int count);
}
