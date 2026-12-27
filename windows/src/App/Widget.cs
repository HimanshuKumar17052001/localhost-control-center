using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using Screen = System.Windows.Forms.Screen;

namespace Lcc.App;

/// The widget: one transparent window of a fixed size, with one shape in it that is the
/// pill at rest and the panel when open. Clicks on the transparent part go to whatever is
/// below. It starts in the middle of the top edge and can be dragged to any other.
sealed partial class Widget : Window
{
    const double OpenAfter = 0.3, CloseAfter = 0.4, DragFrom = 5;

    readonly Model model;
    readonly Border body = new() { BorderBrush = Ui.Line, Background = Ui.Solid(0x14, 0x14, 0x16), ClipToBounds = true, SnapsToDevicePixels = true };
    readonly Grid inside = new();
    readonly StackPanel pill = new() { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    readonly DispatcherTimer watch = new() { Interval = TimeSpan.FromMilliseconds(100) };
    /// A toast in place of the pill, and those that wait for it.
    readonly Border toastView = new() { Opacity = 0, IsHitTestVisible = false };
    readonly List<Toast> waiting = [];
    Toast? showing;
    Size toastSize;
    TimeSpan toastLeft;
    DateTime toastTick;
    DockLayout layout = new(Place.Home, new Box(0, 0, 1920, 1040));
    Box shape;
    nint handle, before;
    bool isOpen, pressed, carried, slim, hidden, hasKeyboard;
    int ticks;
    Native.Point grabbed;
    DateTime? entered, left;
    DateTime used = DateTime.UtcNow;

    public Panel Panel { get; }
    public Action ShowMenu { get; set; } = () => { };
    /// True while a menu of the app is open; the panel waits for it. Told of every click.
    public Func<bool, bool> HasMenu { get; set; } = _ => false;

    public Widget(Model model)
    {
        this.model = model;
        Ui.AddTheme(Resources);
        Title = "Localhost Control Center";
        AutomationProperties.SetName(this, Title);
        (Width, Height) = (DockLayout.WindowWidth, DockLayout.WindowHeight);
        WindowStyle = WindowStyle.None;
        ResizeMode = ResizeMode.NoResize;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        (Topmost, ShowInTaskbar, ShowActivated) = (true, false, false);
        FontFamily = Ui.Sans;
        TextOptions.SetTextFormattingMode(this, TextFormattingMode.Display);

        Panel = new Panel(model, TakeKeyboard) { Opacity = 0, IsHitTestVisible = false };
        Panel.ShowMenu = () => ShowMenu();
        // The pointer alone opens the panel without the keyboard; a click in the run box
        // asks for it.
        Panel.RunView.PreviewMouseLeftButtonDown += (_, _) => { if (!hasKeyboard) TakeKeyboard(true); };
        inside.Children.Add(pill);
        inside.Children.Add(toastView);
        inside.Children.Add(Panel);
        AutomationProperties.SetLiveSetting(toastView, AutomationLiveSetting.Assertive);
        body.Child = inside;
        var canvas = new Canvas();
        canvas.Children.Add(body);
        Content = canvas;

        body.PreviewMouseLeftButtonDown += Press;
        PreviewMouseMove += Drag;
        PreviewMouseLeftButtonUp += Release;
        // The button's release never came (the screen locked, a dialog opened).
        LostMouseCapture += (_, _) => { if (carried) LetGo(false); pressed = false; };
        PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape && carried) { LetGo(false); e.Handled = true; } else if (e.Key == Key.Escape && isOpen && !e.Handled && !Panel.IsTyping) SetOpen(false); };
        SourceInitialized += (_, _) =>
        {
            handle = new WindowInteropHelper(this).Handle;
            Native.SetActivatable(handle, false);
            // WM_MOUSEACTIVATE: a click acts, but takes the keyboard only for the run box.
            HwndSource.FromHwnd(handle).AddHook((nint _, int message, nint id, nint _, ref bool handled) =>
            {
                if (message == 0x0312 && id == 1 && carried) { LetGo(false); ReleaseMouseCapture(); handled = true; }
                if (message == 0x0312 && id == Native.PanelKey) { OpenByKeyboard(); handled = true; }
                if (message != 0x21 || hasKeyboard) return 0;
                handled = true;
                return 3;
            });
            Settle(false);
            UsePanelKey(model.Settings.Value.PanelKey);
            WorktreeRemoval.DialogOwner = handle;
        };
        DpiChanged += (_, _) => Dispatcher.BeginInvoke(() => { if (!carried) Settle(false); });
        Microsoft.Win32.SystemEvents.DisplaySettingsChanged += (_, _) => Dispatcher.BeginInvoke(() => Settle(false));
        watch.Tick += (_, _) => Watch();
        watch.Start();
        model.Changed += DrawPill;
        model.RunBox.Finished += run =>
        {
            // Its output is there to be read.
            used = DateTime.UtcNow;
            // With the panel open, the command's row says it.
            model.SayFinished(run, Toasts.For(run.Id, run.Command, run.State, run.Code, run.Took));
        };
        // With the panel open, the panel says it.
        model.Toasted += toast => { if (!isOpen && !hidden && !carried) Post(toast); };
        Panel.Resized += () => Dispatcher.BeginInvoke(Fit, DispatcherPriority.Loaded);
        DrawPill();
    }

    // Where it is

    static List<(Display Display, Screen Screen, double Scale)> Displays() => Screen.AllScreens.Select(screen =>
    {
        double scale = Native.ScaleAt(new Native.Point { X = screen.Bounds.X + screen.Bounds.Width / 2, Y = screen.Bounds.Y + screen.Bounds.Height / 2 });
        var area = screen.WorkingArea;
        return (new Display(screen.DeviceName, new Box(area.X / scale, area.Y / scale, area.Width / scale, area.Height / scale), screen.Primary), screen, scale);
    }).ToList();

    (Display Display, Screen Screen, double Scale) Mine()
    {
        var all = Displays();
        // A place on a display that is gone waits at home until it is back.
        var place = model.Settings.Value.Place;
        int found = place.Edge == Edge.Home ? -1 : all.FindIndex(item => item.Display.Name == place.Screen);
        return found >= 0 ? all[found] : all.First(item => item.Display.IsPrimary);
    }

    /// The window stands where its place is, and the shape is the one for its state.
    void Settle(bool animated)
    {
        if (handle == 0) return;
        var (display, _, scale) = Mine();
        var place = model.Settings.Value.Place is { Edge: not Edge.Home } chosen && chosen.Screen == display.Name ? chosen : Place.Home;
        layout = new DockLayout(place, display.Area, slim && place.Edge == Edge.Home ? (132, 7) : null);
        Panel.VerticalAlignment = layout.GrowsUp ? VerticalAlignment.Bottom : VerticalAlignment.Top;
        Native.Move(handle, (int)Math.Round(layout.Window.X * scale), (int)Math.Round(layout.Window.Y * scale));
        DrawPill();
        Shape(animated);
    }

    void Shape(bool animated)
    {
        bool toast = !isOpen && showing is not null;
        var target = isOpen ? layout.Panel(Panel.ContentHeight) : toast ? layout.Toast(toastSize.Width, toastSize.Height) : layout.Pill;
        Panel.Height = isOpen ? target.Height : Panel.Height;
        bool home = layout.Edge == Edge.Home;
        double round = isOpen ? 16 : toast ? 12 : Math.Min(target.Width, target.Height) / 2;
        body.CornerRadius = home ? new CornerRadius(0, 0, Math.Min(round, 14), Math.Min(round, 14)) : new CornerRadius(round);
        body.BorderThickness = home ? new Thickness(1, 0, 1, 1) : new Thickness(1);
        if (target == shape && animated) return;
        shape = target;
        var time = TimeSpan.FromMilliseconds(animated && SystemParameters.ClientAreaAnimation ? 220 : 0);
        foreach (var (property, value) in new[] { (Canvas.LeftProperty, target.X), (Canvas.TopProperty, target.Y), (WidthProperty, target.Width), (HeightProperty, target.Height) })
            Glide(body, property, value, time);
        Glide(pill, OpacityProperty, isOpen || toast ? 0 : 1, time / 2);
        Glide(toastView, OpacityProperty, toast ? 1 : 0, time / 2);
        Glide(Panel, OpacityProperty, isOpen ? 1 : 0, time);
        Panel.IsHitTestVisible = isOpen;
        pill.IsHitTestVisible = !isOpen && !toast;
        toastView.IsHitTestVisible = toast;
    }

    // Toasts

    void Post(Toast toast)
    {
        waiting.Add(toast);
        if (waiting.Count > 6) waiting.RemoveAt(0);
        if (showing is null) Next();
    }

    /// The next toast, or the pill again.
    void Next()
    {
        showing = null;
        if (waiting.Count > 0 && !isOpen && !hidden && !carried) { showing = waiting[0]; waiting.RemoveAt(0); }
        if (showing is { } toast)
        {
            toastView.Child = Face(toast);
            toastView.Measure(new Size(DockLayout.PanelWidth, double.PositiveInfinity));
            toastSize = new Size(Math.Clamp(Math.Ceiling(toastView.DesiredSize.Width), 220, DockLayout.PanelWidth), Math.Ceiling(toastView.DesiredSize.Height));
            (toastLeft, toastTick) = (toast.Duration, DateTime.UtcNow);
            // A screen reader says it as it comes.
            AutomationProperties.SetName(toastView, toast.Spoken);
            try { (UIElementAutomationPeer.FromElement(toastView) ?? UIElementAutomationPeer.CreatePeerForElement(toastView))?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged); }
            catch (InvalidOperationException) { }
        }
        // Gone once it has faded, also for a screen reader.
        else Task.Delay(300).ContinueWith(_ => Dispatcher.BeginInvoke(() => { if (showing is null) toastView.Child = null; }), TaskScheduler.Default);
        Shape(true);
    }

    /// What a toast shows; a click on it opens the panel at the command.
    UIElement Face(Toast toast)
    {
        var grid = new Grid { Margin = new Thickness(12, 8, 12, 9) };
        foreach (var width in (GridLength[])[GridLength.Auto, new GridLength(1, GridUnitType.Star), GridLength.Auto]) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
        var (glyph, color) = toast.Kind switch { ToastKind.Failed => ("\uEA39", Ui.Red), ToastKind.Warning => ("\uE7BA", Ui.Amber), ToastKind.Info => ("\uE946", Ui.Blue), _ => ("\uE73E", Ui.Green) };
        var icon = Ui.Icon(glyph, color, 14);
        (icon.VerticalAlignment, icon.Margin) = (VerticalAlignment.Top, new Thickness(0, 2, 10, 0));
        var lines = new StackPanel();
        lines.Children.Add(Ui.Text(toast.Title, 13, strong: true));
        lines.Children.Add(Ui.Text(toast.Detail, 11, Ui.Quiet));
        grid.Children.Add(icon.At(0));
        grid.Children.Add(lines.At(1));
        if (toast.Side is { } side)
        {
            var words = Ui.Text(side, 12, toast.Kind switch { ToastKind.Failed => Ui.Red, ToastKind.Warning => Ui.Amber, _ => Ui.Quiet }, strong: true);
            (words.VerticalAlignment, words.Margin) = (VerticalAlignment.Top, new Thickness(12, 0, 0, 0));
            grid.Children.Add(words.At(2));
        }
        var button = Ui.Button(grid, toast.Spoken, () => SetOpen(true));
        (button.HorizontalContentAlignment, button.Padding, button.ToolTip) = (HorizontalAlignment.Stretch, new Thickness(0), null);
        return button;
    }

    static void Glide(FrameworkElement element, DependencyProperty property, double value, TimeSpan time)
    {
        if (time == TimeSpan.Zero) { element.BeginAnimation(property, null); element.SetValue(property, value); return; }
        var from = (double)element.GetValue(property);
        element.BeginAnimation(property, new DoubleAnimation(double.IsNaN(from) ? value : from, value, time) { EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut } });
    }

    /// What the panel shows has grown or shrunk.
    void Fit() { if (isOpen && !carried) Shape(true); }

    // What it shows at rest

    string drawn = "";

    void DrawPill()
    {
        bool upright = layout.Edge is Edge.Left or Edge.Right && !carried;
        bool production = model.Cluster is { } named && model.IsProduction(named.Name);
        // Built again only when it shows something else: a screen reader may be reading it.
        var now = $"{slim && layout.Edge == Edge.Home && !carried}|{upright}|{production}|{model.Cluster?.ShortName}|{model.Containers?.Count(item => item.IsRunning)}/{model.Containers?.Count}|{model.ContainersNeedAttention}|{model.Ports?.Count(item => item.Owner != Lcc.Owner.System)}|{model.RunBox.Running}|{(model.DiskShows ? model.Disk?.PercentLabel : null)}";
        if (now == drawn) return;
        drawn = now;
        pill.Children.Clear();
        if (slim && layout.Edge == Edge.Home && !carried) return;
        pill.Orientation = upright ? Orientation.Vertical : Orientation.Horizontal;
        var parts = new List<UIElement>();
        if (production && model.Cluster is { } cluster)
        {
            var dot = new Border { Width = 7, Height = 7, CornerRadius = new CornerRadius(3.5), Background = Ui.Red, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center, ToolTip = $"kubectl: {cluster.ShortName}, production" };
            AutomationProperties.SetName(dot, $"kubectl context {cluster.ShortName}, production");
            parts.Add(dot);
        }
        if (model.Containers is { } containers)
            parts.Add(Counter("\uE7B8", $"{containers.Count(item => item.IsRunning)}/{containers.Count}", model.ContainersNeedAttention ? Ui.Red : Ui.Ink));
        parts.Add(Counter("\uEC05", model.Ports is { } ports ? ports.Count(item => item.Owner != Lcc.Owner.System).ToString() : "–", Ui.Ink));
        if (model.DiskShows && model.Disk is { } low) parts.Add(Counter("\uEDA2", low.PercentLabel, Ui.Amber));
        if (model.RunBox.Running > 0) parts.Add(Counter("\uE756", model.RunBox.Running.ToString(), Ui.Green));
        for (int i = 0; i < parts.Count; i++)
        {
            if (i > 0) ((FrameworkElement)parts[i]).Margin = upright ? new Thickness(0, 7, 0, 0) : new Thickness(14, 0, 0, 0);
            pill.Children.Add(parts[i]);
        }

        UIElement Counter(string glyph, string number, Brush color)
        {
            var stack = new StackPanel { Orientation = upright ? Orientation.Vertical : Orientation.Horizontal };
            stack.Children.Add(Ui.Icon(glyph, color, 12));
            var text = Ui.Text(number, 12, color, strong: true);
            text.HorizontalAlignment = HorizontalAlignment.Center;
            if (!upright) text.Margin = new Thickness(5, 0, 0, 1);
            stack.Children.Add(text);
            return stack;
        }
    }

    // Opening

    public bool IsOpen => isOpen;

    /// Nobody has used it for a while, and nothing would be lost if it started again: output
    /// in the run box is left for half an hour.
    public bool IsQuiet(TimeSpan quiet, bool asked) => !isOpen && !pressed && !carried && showing is null && waiting.Count == 0 && model.RunBox.Running == 0 && !Panel.RunView.HasText
        && model.WorktreeBusy is null
        // A form or a question left in the panel waits half an hour, as output does.
        && (asked || DateTime.UtcNow - used >= (model.RunBox.Runs.Count == 0 && model.WorktreeForm is null && model.RemovalAsked is null ? quiet : TimeSpan.FromMinutes(30)));

    /// Out of sight while the next version starts.
    public void StepAside(bool aside)
    {
        watch.IsEnabled = !aside;
        // The next version needs the shortcut, too.
        UsePanelKey(!aside && model.Settings.Value.PanelKey);
        if (aside) Hide(); else { Show(); Settle(false); }
    }

    /// Ctrl+Alt+Shift+L from any program. False when another program has it.
    public bool UsePanelKey(bool on) => handle != 0 && Native.PanelShortcut(handle, on);

    /// Opens the panel with the keyboard in it, at its first button; Esc gives it back. A
    /// second press closes it.
    void OpenByKeyboard()
    {
        if (hidden || carried) return;
        if (isOpen) { SetOpen(false); return; }
        SetOpen(true);
        TakeKeyboard(true);
        Dispatcher.BeginInvoke(() => Panel.MoveFocus(new TraversalRequest(FocusNavigationDirection.First)), DispatcherPriority.Input);
    }

    /// `byHand`: a click or the menu, not the pointer alone.
    public void SetOpen(bool open, bool byHand = true)
    {
        (entered, left) = (null, null);
        if (isOpen == open) return;
        if (open && showing is { } toast)
        {
            // A toast opens the panel at its command or its section, and the keyboard stays
            // where it is.
            if (toast.Run is { } run) Panel.RunView.Reveal(run);
            else if (toast.Section is { } section) Panel.Reveal(section);
            model.AcknowledgeToast(toast);
            (showing, byHand) = (null, false);
        }
        isOpen = model.IsOpen = open;
        used = DateTime.UtcNow;
        // A quick click elsewhere closes it, and one comes and goes in 60 ms. The press that
        // opened it (the tray icon, a menu) is not one.
        watch.Interval = TimeSpan.FromMilliseconds(open ? 40 : 100);
        if (open) Native.Buttons();
        if (!open) TakeKeyboard(false);
        if (open && byHand && Panel.RunView.IsOpen) Panel.RunView.Open();
        Shape(true);
        if (!open && waiting.Count > 0) Next();
    }

    /// The program, or the desktop, the keyboard was with last, other than this one.
    void NoteFront()
    {
        var front = Native.GetForegroundWindow();
        if (front != 0 && front != handle && front != before && (Native.IsProgram(front) || front == Native.GetShellWindow())) before = front;
    }

    /// The run box needs the keyboard; afterwards the program that had it gets it back.
    void TakeKeyboard(bool wanted)
    {
        if (wanted)
        {
            hasKeyboard = true;
            NoteFront();
            Native.SetActivatable(handle, true);
            Activate();
            Native.SetForegroundWindow(handle);
            return;
        }
        // Also when it never asked for it: a screen reader that presses a button brings the
        // window to the front.
        bool had = Native.GetForegroundWindow() == handle;
        if (!hasKeyboard && !had) return;
        hasKeyboard = false;
        var back = before;
        Native.SetActivatable(handle, false);
        System.Windows.Input.Keyboard.ClearFocus();
        // Once WPF is done moving its own focus, which would bring this window forward again.
        // And only if it has not gone elsewhere by then, with a click.
        if (had) Dispatcher.BeginInvoke(() => { if (Native.GetForegroundWindow() == handle) Native.GiveKeyboard(back); }, DispatcherPriority.ContextIdle);
    }

    bool IsUnderPointer()
    {
        var at = Native.Cursor();
        if (handle == 0) return false;
        double scale = Native.Scale(handle);
        var place = PointToScreen(new Point(0, 0));
        var box = new Box(place.X + shape.X * scale, place.Y + shape.Y * scale, shape.Width * scale, shape.Height * scale);
        return box.Contains(at.X, at.Y);
    }

    /// Ten times a second: whether the pointer came or went, and what is in front.
    void Watch()
    {
        if (handle == 0 || carried) return;
        var (_, screen, _) = Mine();
        NoteFront();
        // What is below the widget changes less often than the pointer moves.
        var (fullScreen, maximized) = (hidden, slim);
        if (ticks++ % 3 == 0)
        {
            double scale = Native.Scale(handle);
            (fullScreen, maximized) = Native.Below(handle, new Native.Point { X = (int)((layout.Window.X + layout.Pill.MidX) * scale), Y = (int)((layout.Window.Y + layout.Pill.Y + 3) * scale) }, screen.Bounds);
        }
        if (fullScreen != hidden)
        {
            hidden = fullScreen;
            if (hidden) { SetOpen(false); waiting.Clear(); if (showing is not null) Next(); }
            (body.Visibility, entered) = (hidden ? Visibility.Hidden : Visibility.Visible, null);
        }
        if (hidden) return;
        // A maximized window has its tabs or its title there: only a lip stays.
        if (maximized != slim && !isOpen) { slim = maximized; if (layout.Edge == Edge.Home) Settle(true); }
        bool over = IsUnderPointer();
        var (down, clicked) = Native.Buttons();
        if (!isOpen && showing is not null)
        {
            // A toast doesn't open the panel under the pointer, and waits while it is there.
            entered = null;
            var now = DateTime.UtcNow;
            if (over) toastLeft = TimeSpan.FromTicks(Math.Max(toastLeft.Ticks, TimeSpan.FromSeconds(1).Ticks)); else toastLeft -= now - toastTick;
            toastTick = now;
            if (toastLeft <= TimeSpan.Zero) Next();
            return;
        }
        if (!isOpen)
        {
            entered = over && !down && !pressed ? entered ?? DateTime.UtcNow : null;
            if (entered is { } since && (DateTime.UtcNow - since).TotalSeconds >= OpenAfter) SetOpen(true, byHand: false);
            return;
        }
        bool menu = HasMenu(clicked);
        if (over) { left = DateTime.MaxValue; return; }
        // Opened from the menu, the keyboard or the welcome, it waits for the pointer to come
        // first, or for a click elsewhere: a quick one comes and goes between two looks.
        if (left is null && !down && !clicked) return;
        if (menu || (Panel.IsTyping && !down)) { left = DateTime.MaxValue; return; }
        if (left is null) { SetOpen(false); return; }
        if (left == DateTime.MaxValue) left = DateTime.UtcNow;
        if (down || (DateTime.UtcNow - left.Value).TotalSeconds >= CloseAfter) SetOpen(false);
    }

    // Moving

    void Press(object sender, MouseButtonEventArgs e)
    {
        entered = null;
        // With the panel open, its header is the handle; its buttons keep their clicks.
        if (isOpen && !(Panel.Header.IsMouseOver && e.OriginalSource is DependencyObject source && Find<Button>(source) is null)) return;
        (pressed, grabbed) = (true, Native.Cursor());
        CaptureMouse();
        e.Handled = true;
    }

    static T? Find<T>(DependencyObject? element) where T : DependencyObject
    {
        while (element is not null and not T) element = element is Visual ? VisualTreeHelper.GetParent(element) : LogicalTreeHelper.GetParent(element);
        return element as T;
    }

    void Drag(object sender, MouseEventArgs e)
    {
        if (!pressed) return;
        var now = Native.Cursor();
        if (!carried)
        {
            double moved = Math.Max(Math.Abs(now.X - grabbed.X), Math.Abs(now.Y - grabbed.Y));
            if (moved < DragFrom * Native.Scale(handle)) return;
            if (isOpen) { isOpen = model.IsOpen = false; TakeKeyboard(false); }
            carried = true;
            // It was seen: it goes, with those after it, and the pill is carried.
            showing = null;
            waiting.Clear();
            Native.AskForEscape(handle, true);
            // A flat pill in the middle of the window, under the pointer.
            layout = new DockLayout(new Place(Edge.Bottom), new Box(0, 0, 1920, 1040));
            DrawPill();
            Shape(false);
            body.CornerRadius = new CornerRadius(15);
        }
        double scale = Native.Scale(handle);
        Native.Move(handle, (int)(now.X - layout.Pill.MidX * scale), (int)(now.Y - layout.Pill.MidY * scale));
    }

    void Release(object sender, MouseButtonEventArgs e)
    {
        if (!pressed) return;
        pressed = false;
        if (carried) LetGo(true); else SetOpen(!isOpen);
        ReleaseMouseCapture();
        e.Handled = true;
    }

    /// Lets it go where it is, or back where it was.
    void LetGo(bool here)
    {
        (carried, pressed) = (false, false);
        Native.AskForEscape(handle, false);
        var at = Native.Cursor();
        if (here)
        {
            var all = Displays();
            var (display, _, scale) = all.FirstOrDefault(item => item.Screen.Bounds.Contains(at.X, at.Y), all[0]);
            model.Settings.Value.Place = DockLayout.Landing(at.X / scale, at.Y / scale, display);
            model.Settings.Save();
        }
        Land(at);
    }

    /// From under the pointer to its place: the window jumps there at once, and the shape
    /// glides from where it was.
    void Land(Native.Point from)
    {
        Settle(false);
        double scale = Native.Scale(handle);
        var corner = PointToScreen(new Point(0, 0));
        var target = shape;
        double x = Math.Clamp((from.X - corner.X) / scale - target.Width / 2, 0, Width - target.Width), y = Math.Clamp((from.Y - corner.Y) / scale - target.Height / 2, 0, Height - target.Height);
        if (!SystemParameters.ClientAreaAnimation) return;
        body.SetValue(Canvas.LeftProperty, x);
        body.SetValue(Canvas.TopProperty, y);
        foreach (var (property, value) in new[] { (Canvas.LeftProperty, target.X), (Canvas.TopProperty, target.Y) }) Glide(body, property, value, TimeSpan.FromMilliseconds(240));
    }

    /// The menu's Position: the middle of an edge of the display it is on.
    public void MoveTo(Edge edge)
    {
        var (display, _, _) = Mine();
        SetOpen(false);
        model.Settings.Value.Place = edge == Edge.Home ? Place.Home : new Place(edge, 0.5, display.Name);
        model.Settings.Save();
        Settle(false);
    }
}
