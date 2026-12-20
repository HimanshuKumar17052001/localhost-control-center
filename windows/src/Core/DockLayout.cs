namespace Lcc;

public readonly record struct Box(double X, double Y, double Width, double Height)
{
    public double Right => X + Width;
    public double Bottom => Y + Height;
    public double MidX => X + Width / 2;
    public double MidY => Y + Height / 2;
    public bool Contains(double x, double y) => x >= X && x <= Right && y >= Y && y <= Bottom;
    public bool Contains(Box other) => other.X >= X - 0.01 && other.Y >= Y - 0.01 && other.Right <= Right + 0.01 && other.Bottom <= Bottom + 0.01;
}

public enum Edge { Home, Top, Bottom, Left, Right }

/// Where the widget lives: at home in the middle of the top edge, or along another edge.
/// `Along` is 0...1 from the left or the top; `Screen` is the display's device name.
public sealed record Place(Edge Edge, double Along = 0.5, string Screen = "")
{
    public static readonly Place Home = new(Edge.Home);
}

/// A display in its own units (96 per inch), with the part the taskbar leaves free.
public sealed record Display(string Name, Box Area, bool IsPrimary);

/// The resting pill, and the panel it grows into, at one place. The app has one window of a
/// fixed size that never resizes; this says where it stands and where the shapes are in it.
/// The same rules as the Mac app's DockLayout.swift.
public sealed class DockLayout
{
    public const double WindowWidth = 408, WindowHeight = 660, PanelWidth = 352, Gap = 6, MaxPanelHeight = 568;
    const double SideRoom = 28, TopRoom = 24, BottomRoom = 36;

    public Edge Edge { get; }
    /// On the display.
    public Box Window { get; }
    /// In the window.
    public Box Pill { get; }
    /// The panel stands on the pill's bottom edge instead of hanging from its top.
    public bool GrowsUp { get; }
    public double PanelHeightLimit { get; }
    readonly double rest;

    public DockLayout(Place place, Box area, (double Width, double Height)? pillSize = null)
    {
        Edge = place.Edge;
        bool side = Edge is Edge.Left or Edge.Right;
        var (width, height) = pillSize ?? (side ? (40.0, 88.0) : (148.0, 30.0));
        // At home it touches the screen's edge, like a notch.
        double gap = Edge == Edge.Home ? 0 : Gap, along = Edge == Edge.Home ? 0.5 : Math.Clamp(place.Along, 0, 1);
        double Spot(double start, double room, double length) => start + Gap + along * Math.Max(room - 2 * Gap - length, 0);
        var (x, y) = Edge switch
        {
            Edge.Left => (area.X + Gap, Spot(area.Y, area.Height, height)),
            Edge.Right => (area.Right - Gap - width, Spot(area.Y, area.Height, height)),
            Edge.Bottom => (Spot(area.X, area.Width, width), area.Bottom - Gap - height),
            _ => (Spot(area.X, area.Width, width), area.Y + gap),
        };
        var pill = new Box(x, y, width, height);
        PanelHeightLimit = Math.Max(Math.Min(MaxPanelHeight, area.Height - Gap - gap), 0);
        GrowsUp = Edge == Edge.Bottom || (side && pill.MidY > area.MidY);
        double left = Edge switch
        {
            Edge.Left => area.X + Gap,
            Edge.Right => area.Right - Gap - PanelWidth,
            _ => Math.Max(Math.Min(pill.MidX - PanelWidth / 2, area.Right - Gap - PanelWidth), area.X + Gap),
        };
        double stays = GrowsUp ? Math.Max(pill.Bottom, area.Y + Gap + PanelHeightLimit) : Math.Max(Math.Min(pill.Y, area.Bottom - Gap - PanelHeightLimit), area.Y + gap);
        double top = GrowsUp ? stays + BottomRoom - WindowHeight : stays - TopRoom;
        Window = new Box(left - SideRoom, top, WindowWidth, WindowHeight);
        Pill = pill with { X = pill.X - Window.X, Y = pill.Y - Window.Y };
        rest = stays - top;
    }

    /// The open panel around content of this height. It always covers the pill, so it opens
    /// under the pointer however little is in it.
    public Box Panel(double contentHeight)
    {
        double height = Math.Min(Math.Max(contentHeight, GrowsUp ? rest - Pill.Y : Pill.Bottom - rest), PanelHeightLimit);
        return new Box(SideRoom, GrowsUp ? rest - height : rest, PanelWidth, height);
    }

    /// A toast: where the pill is, on its side of the panel's width. It covers the pill, from
    /// the pill's edge.
    public Box Toast(double width, double height)
    {
        width = Math.Min(width, PanelWidth);
        double x = Edge switch
        {
            Edge.Left => SideRoom,
            Edge.Right => SideRoom + PanelWidth - width,
            _ => Math.Min(Math.Max(Pill.MidX - width / 2, SideRoom), SideRoom + PanelWidth - width),
        };
        return new Box(x, GrowsUp ? Pill.Bottom - height : Pill.Y, width, height);
    }

    /// Where the widget goes when it is let go at a point: home when that is near, else the
    /// nearest edge of the display.
    public static Place Landing(double x, double y, Display display)
    {
        var area = display.Area;
        if (display.IsPrimary && Math.Abs(x - area.MidX) < 160 && y - area.Y < 110) return Place.Home;
        var edge = new[] { (Edge.Left, x - area.X), (Edge.Right, area.Right - x), (Edge.Top, y - area.Y), (Edge.Bottom, area.Bottom - y) }.MinBy(item => item.Item2).Item1;
        var pill = new DockLayout(new Place(edge), area).Pill;
        var (start, room) = edge is Edge.Left or Edge.Right ? (y - area.Y - pill.Height / 2, area.Height - pill.Height) : (x - area.X - pill.Width / 2, area.Width - pill.Width);
        return new Place(edge, room > 2 * Gap ? Math.Clamp((start - Gap) / (room - 2 * Gap), 0, 1) : 0.5, display.Name);
    }
}
