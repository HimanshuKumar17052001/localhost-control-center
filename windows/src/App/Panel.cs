using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace Lcc.App;

/// The open panel: the header, the run box and the sections in one scrolling list. It is
/// built again when what it shows has changed, and left alone otherwise, so a row keeps
/// the pointer and the keyboard.
sealed partial class Panel : Grid
{
    readonly Model model;
    readonly StackPanel sections = new() { Margin = new Thickness(8, 0, 8, 8), VerticalAlignment = VerticalAlignment.Top };
    readonly ScrollViewer scroller = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Focusable = false };
    readonly StackPanel agents = new(), worktrees = new(), context = new(), ports = new(), containers = new(), bookmarks = new();
    readonly RunView run;
    readonly Border notice = new();
    readonly Dictionary<object, string> drawn = [];
    string? asking;
    /// The list of kubectl contexts to switch to is open.
    bool switching;
    DateTime asked;
    readonly DispatcherTimer forget = new() { Interval = TimeSpan.FromSeconds(4) };

    /// Dragging this moves the widget.
    public FrameworkElement Header { get; }
    public Action ShowMenu { get; set; } = () => { };
    public RunView RunView => run;
    /// What is in it needs more or less room than before.
    public event Action? Resized;

    public Panel(Model model, Action<bool> keyboard)
    {
        this.model = model;
        Width = DockLayout.PanelWidth;
        Focusable = false;
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition());
        run = new RunView(model, keyboard) { Visibility = Visibility.Collapsed };

        var bar = new Grid { Height = 36, Background = Brushes.Transparent, Cursor = Cursors.SizeAll, ToolTip = "Drag to move" };
        var start = Ui.IconButton("\uE756", "Run a command", () => run.Toggle());
        (start.HorizontalAlignment, start.Margin) = (HorizontalAlignment.Left, new Thickness(8, 4, 0, 0));
        var menu = Ui.IconButton("\uE712", "Menu", () => ShowMenu());
        (menu.HorizontalAlignment, menu.Margin) = (HorizontalAlignment.Right, new Thickness(0, 4, 8, 0));
        var grip = new Border { Width = 36, Height = 4, CornerRadius = new CornerRadius(2), Background = Ui.Solid(255, 255, 255, 71), VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center, IsHitTestVisible = false };
        bar.Children.Add(grip);
        bar.Children.Add(start);
        bar.Children.Add(menu);
        Header = bar;
        Children.Add(bar);

        foreach (var section in (UIElement[])[welcome, run, notice, agents, worktrees, context, ports, containers, bookmarks]) sections.Children.Add(section);
        scroller.Content = sections;
        sections.SizeChanged += (_, _) => Resized?.Invoke();
        SetRow(scroller, 1);
        Children.Add(scroller);
        forget.Tick += (_, _) => { forget.Stop(); asking = null; Update(); };
        model.Changed += Update;
        Update();
    }

    /// Opens a section, as a click on a toast about it asks, and scrolls to it.
    public void Reveal(string title)
    {
        if (model.Settings.Value.Folded.Remove(title)) model.Settings.Save();
        Update();
        Dispatcher.BeginInvoke(() =>
        {
            foreach (var section in sections.Children.OfType<StackPanel>())
                if (section.Visibility == Visibility.Visible && section.Children.OfType<Button>().FirstOrDefault() is { } header && AutomationProperties.GetName(header).EndsWith(" " + title, StringComparison.Ordinal))
                {
                    section.BringIntoView();
                    return;
                }
        }, DispatcherPriority.Loaded);
    }

    /// What all of it needs, without scrolling.
    public double ContentHeight
    {
        get
        {
            sections.Measure(new Size(DockLayout.PanelWidth, double.PositiveInfinity));
            return Math.Ceiling(36 + sections.DesiredSize.Height);
        }
    }

    void Update()
    {
        DrawWelcome();
        run.Update();
        Draw(notice, model.Notice ?? "", () =>
        {
            notice.Child = model.Notice is null ? null : Note(model.Notice, () => { model.Notice = null; Update(); });
        });
        DrawAgents();
        DrawWorktrees();
        DrawContext();
        DrawPorts();
        DrawContainers();
        DrawBookmarks();
    }

    string Folds => string.Join(',', model.Settings.Value.Folded);

    /// Runs `build` only when the state, written down, is another one than last time.
    void Draw(object part, string state, Action build)
    {
        if (drawn.TryGetValue(part, out var last) && last == state) return;
        drawn[part] = state;
        build();
    }

    static UIElement Note(string text, Action dismiss)
    {
        var line = new DockPanel { Margin = new Thickness(10, 6, 4, 6) };
        var close = Ui.IconButton("\uE711", "Dismiss", dismiss);
        DockPanel.SetDock(close, Dock.Right);
        line.Children.Add(close);
        var words = Ui.Text(text, 11);
        (words.TextWrapping, words.TextTrimming) = (TextWrapping.Wrap, TextTrimming.None);
        line.Children.Add(words);
        return new Border { Background = Ui.Solid(0xFF, 0xBD, 0x52, 41), CornerRadius = new CornerRadius(8), Margin = new Thickness(0, 0, 0, 6), Child = line };
    }

    // Sections

    void Section(StackPanel into, string title, string? count, Action rows)
    {
        into.Children.Clear();
        bool folded = model.Settings.Value.Folded.Contains(title);
        var face = new StackPanel { Orientation = Orientation.Horizontal };
        face.Children.Add(Ui.Icon(folded ? "\uE76C" : "\uE70D", Ui.Quiet, 9));
        var name = Ui.Text(title, 12, Ui.Quiet, strong: true);
        name.Margin = new Thickness(7, 0, 6, 0);
        face.Children.Add(name);
        if (count is not null) face.Children.Add(Ui.Text(count, 12, Ui.Quiet));
        var header = Ui.Button(face, folded ? $"Expand {title}" : $"Collapse {title}", () =>
        {
            if (!model.Settings.Value.Folded.Remove(title)) model.Settings.Value.Folded.Add(title);
            model.Settings.Save();
            Update();
        });
        (header.HorizontalContentAlignment, header.Margin) = (HorizontalAlignment.Left, new Thickness(0, 6, 0, 0));
        into.Children.Add(new Border { Height = 1, Background = Ui.Line, Margin = new Thickness(8, 4, 8, 0) });
        into.Children.Add(header);
        if (!folded) rows();
    }

    void DrawPorts()
    {
        var list = model.Ports;
        var folds = string.Join(',', model.Settings.Value.Folded);
        Draw(ports, $"{folds}|{asking}|{(list is null ? "?" : string.Join(';', list.Select(item => $"{item.Port},{item.Pid},{item.Program},{item.OnNetwork},{item.Owner}")))}", () =>
            Section(ports, "Ports", list?.Count.ToString(), () =>
            {
                if (list is null) { Plain(ports, "\uEC05", "Looking…"); return; }
                var mine = list.Where(item => item.Owner is Owner.Mine or Owner.Runtime or Owner.Other).OrderBy(item => item.Port >= 49152).ThenBy(item => item.Port).ToList();
                if (mine.Count == 0) Plain(ports, "\uEC05", "Nothing of yours is listening");
                foreach (var item in mine) ports.Children.Add(PortRow(item));
                var system = list.Where(item => item.Owner == Owner.System).ToList();
                if (system.Count > 0)
                    ports.Children.Add(Ui.Row(Ui.Icon("\uE72E"), 52, Ui.Text($"Windows · {system.Count} ports"), string.Join(" ", system.Select(item => $":{item.Port}").Distinct()), null));
            }));
    }

    UIElement PortRow(Listener item)
    {
        var title = new StackPanel { Orientation = Orientation.Horizontal };
        title.Children.Add(Ui.Text(item.Program));
        if (item.OnNetwork) title.Children.Add(Ui.Badge("LAN", Ui.Amber, "Other devices on your network can reach it"));
        var number = Ui.Text($":{item.Port}");
        var detail = item.Owner switch { Owner.Runtime => "Docker's port forwarder", Owner.Other => "Run by another user", _ => item.Arguments ?? $"pid {item.Pid}" };
        if (item.Owner != Owner.Mine)
            return Ui.Row(number, 52, title, detail, new Border { Child = Ui.Icon("\uE72E"), ToolTip = item.Owner == Owner.Runtime ? "Ending it would break every container" : "This app has no administrator rights" });
        var key = $"stop {item.Port} {item.Pid}";
        // Windows has no polite way to end a console program, so a second click confirms.
        var stop = asking == key
            ? Ui.Action($"End {item.Program}?", $"End {item.Program} on port {item.Port} now", () => { if (Confirmed) { asking = null; model.Stop(item); } }, "\uE71A", Ui.Red)
            : Ui.Action("Stop", $"Stop {item.Program} on port {item.Port}", () => Ask(key), "\uE71A", Ui.Red);
        var row = Ui.Row(number, 52, title, detail, asking == key ? stop : null, asking == key ? Array.Empty<UIElement>() : new UIElement[] { stop });
        row.ToolTip = item.CommandLine;
        return row;
    }

    /// The second half of a double-click lands on the button that confirms: it does not
    /// count.
    bool Confirmed => (DateTime.UtcNow - asked).TotalMilliseconds > System.Windows.Forms.SystemInformation.DoubleClickTime + 100;

    void Ask(string key)
    {
        (asking, asked) = (key, DateTime.UtcNow);
        forget.Stop();
        forget.Start();
        Update();
    }

    void DrawContainers()
    {
        var list = model.Containers;
        containers.Visibility = list is null ? Visibility.Collapsed : Visibility.Visible;
        if (list is null) return;
        Draw(containers, $"{string.Join(',', model.Settings.Value.Folded)}|{asking}|{string.Join(',', model.Busy)}|{string.Join(';', list.Select(item => $"{item.Id},{item.State},{item.Status}"))}", () =>
            Section(containers, "Containers", $"{list.Count(item => item.IsRunning)}/{list.Count}", () =>
            {
                if (list.Count == 0) Plain(containers, "\uE7B8", "No containers");
                foreach (var item in list)
                {
                    var key = $"container {item.Id}";
                    bool busy = model.Busy.Contains(item.Id);
                    var dot = new Border { Width = 8, Height = 8, CornerRadius = new CornerRadius(4), Background = item.IsRunning ? Ui.Green : item.NeedsAttention ? Ui.Red : Ui.Quiet };
                    var actions = busy ? (UIElement[])[] : item.IsRunning
                        ? asking == key + "restart"
                            ? [Ui.Action("Restart it?", $"Restart {item.Name} now", () => { if (Confirmed) { asking = null; model.Do("restart", item); } }, "\uE72C", Ui.Amber)]
                            : asking == key
                            ? [Ui.Action("Stop it?", $"Stop {item.Name} now", () => { if (Confirmed) { asking = null; model.Do("stop", item); } }, "\uE71A", Ui.Red)]
                            : [Ui.IconButton("\uE72C", $"Restart {item.Name}", () => Ask(key + "restart")), Ui.Action("Stop", $"Stop {item.Name}", () => Ask(key), "\uE71A", Ui.Red)]
                        : [Ui.Action("Start", $"Start {item.Name}", () => model.Do("start", item), "\uE768", Ui.Green)];
                    var portsText = item.Ports.Length == 0 ? "" : "  " + string.Join(" ", item.Ports.Select(port => $":{port}"));
                    containers.Children.Add(Ui.Row(dot, 26, Ui.Text(item.Name), busy ? "Working…" : item.Status + portsText, null, actions));
                }
            }));
    }

    /// Coding agents that run now, found by their processes.
    void DrawAgents()
    {
        var list = model.AgentList;
        agents.Visibility = list.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        if (list.Count == 0) return;
        var now = DateTime.UtcNow;
        Draw(agents, $"{Folds}|{string.Join(';', list.Select(item => $"{item.Pid},{item.Folder},{Since(item.Started, now)}"))}", () => Section(agents, "Agents", list.Count.ToString(), () =>
        {
            foreach (var item in list)
            {
                // The folder's name: a long path would be cut where the name is.
                var place = item.Folder is null ? null : FolderName(item.Folder);
                var actions = new List<UIElement> { Ui.IconButton("\uE8A7", $"Show {item.Name}'s window", () => model.ShowAgent(item)) };
                if (item.Folder is { } folder) actions.Add(Ui.IconButton("\uE756", $"Open a terminal in {place}", () => model.OpenTerminal(folder)));
                var row = Ui.Row(Ui.Icon("\uE99A", Ui.Green, 12), 26, Ui.Text(item.Name), place, Ui.Text(Since(item.Started, now), 11, Ui.Quiet), [.. actions]);
                if (item.Folder is not null) row.ToolTip = Folders.Short(item.Folder);
                agents.Children.Add(row);
            }
        }));
    }

    static string FolderName(string folder) => System.IO.Path.GetFileName(folder.TrimEnd('\\')) is { Length: > 0 } name ? name : folder;

    static string Since(DateTime started, DateTime now)
    {
        var time = now - started;
        return time.TotalMinutes < 1 ? "just now" : time.TotalHours < 1 ? $"{(int)time.TotalMinutes} min" : time.TotalDays < 1 ? $"{(int)time.TotalHours} h {time.Minutes} min" : $"{(int)time.TotalDays} d";
    }

    /// The worktrees of the repositories commands ran in. Nothing here changes them.
    void DrawWorktrees()
    {
        var items = model.Repos.SelectMany(repo => repo.Worktrees.Where(item => !item.IsBare && !item.IsGone).Select(item => (Repo: repo, Item: item))).ToList();
        worktrees.Visibility = items.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        if (items.Count == 0) return;
        Draw(worktrees, $"{Folds}|{string.Join(';', items.Select(entry => $"{entry.Item.Path},{entry.Item.Branch},{entry.Item.Changed},{entry.Item.MergedInto}"))}", () => Section(worktrees, "Worktrees", items.Count.ToString(), () =>
        {
            foreach (var (repo, item) in items)
            {
                var title = new StackPanel { Orientation = Orientation.Horizontal };
                title.Children.Add(Ui.Text(item.Title));
                if (item.MergedInto is { } into) title.Children.Add(Ui.Badge("Merged", Ui.Green, $"Its commits are in {into}"));
                var changes = item.Changed is { } count ? Ui.Text(count == 0 ? "clean" : $"{count} changed", 11, count == 0 ? Ui.Quiet : Ui.Amber) : null;
                var row = Ui.Row(Ui.Icon(item.IsMain ? "\uE80F" : "\uE8B7", Ui.Quiet, 12), 26, title, item.IsMain ? repo.Name : $"{repo.Name} · {FolderName(item.Path)}", changes,
                    Ui.IconButton("\uE768", $"Run commands in {item.Title}", () => run.Open(null, item.Path), Ui.Green),
                    Ui.IconButton("\uE756", $"Open a terminal in {item.Title}", () => model.OpenTerminal(item.Path)));
                row.ToolTip = Folders.Short(item.Path);
                worktrees.Children.Add(row);
            }
        }));
    }

    /// The kubectl context and the AWS profile the next command will use.
    void DrawContext()
    {
        var (kube, aws) = (model.Cluster, model.Cloud);
        context.Visibility = kube is null && aws is null ? Visibility.Collapsed : Visibility.Visible;
        if (kube is null && aws is null) return;
        var now = DateTime.UtcNow;
        bool production = kube is not null && model.IsProduction(kube.Name);
        Draw(context, $"{Folds}|{kube}|{production}|{aws}|{aws?.Remaining(now)}|{switching}|{model.IsSwitching}|{string.Join(',', model.Contexts.Select(item => $"{item.Name}/{model.IsProduction(item.Name)}"))}", () => Section(context, "Context", null, () =>
        {
            if (kube is { } current)
            {
                var title = new StackPanel { Orientation = Orientation.Horizontal };
                title.Children.Add(Ui.Text(current.ShortName, strong: production));
                if (production) title.Children.Add(Ui.Badge("Prod", Ui.Red, "You marked this context as production"));
                var mark = production
                    ? Ui.Action("Not prod", $"Stop treating {current.ShortName} as production", () => model.ToggleProduction(current.Name), "\uE7C1")
                    : Ui.Action("Mark prod", $"Mark {current.ShortName} as production", () => model.ToggleProduction(current.Name), "\uE7C1", Ui.Red);
                var change = model.IsSwitching ? Ui.Text("Switching…", 11, Ui.Quiet)
                    : (UIElement)Ui.Action(switching ? "Close" : "Switch", switching ? "Close the list of contexts" : "Switch the kubectl context", () => { switching = !switching; if (switching) _ = model.ReadContexts(); Update(); }, switching ? null : "\uE8AB");
                var row = Ui.Row(Ui.Icon("\uE968", production ? Ui.Red : Ui.Quiet, 12), 26, title, $"namespace {current.EffectiveNamespace}", null, mark, change);
                row.ToolTip = $"kubectl context {current.Name}";
                context.Children.Add(row);
                // kubectl config use-context: kubectl changes its own file; no cluster is asked.
                if (switching && !model.IsSwitching)
                    foreach (var other in model.Contexts.Where(item => item.Name != current.Name).Take(12))
                    {
                        bool prod = model.IsProduction(other.Name);
                        var face = new DockPanel { Width = 330 };
                        var badge = prod ? Ui.Badge("Prod", Ui.Red, "You marked this context as production") : null;
                        if (badge is not null) { DockPanel.SetDock(badge, Dock.Right); face.Children.Add(badge); }
                        face.Children.Add(Ui.Text($"{other.ShortName}  ·  {other.EffectiveNamespace}", 12));
                        var pick = Ui.Button(face, $"Switch to {other.ShortName}{(prod ? " (production)" : "")}", () => { switching = false; model.SwitchContext(other.Name); });
                        (pick.HorizontalContentAlignment, pick.Margin, pick.ToolTip) = (HorizontalAlignment.Left, new Thickness(34, 0, 8, 0), other.Name);
                        context.Children.Add(pick);
                    }
            }
            if (aws is not null)
            {
                var left = aws.Left(now);
                var color = left is not { } time ? Ui.Quiet : time <= TimeSpan.FromMinutes(2) ? Ui.Red : time <= TimeSpan.FromMinutes(10) ? Ui.Amber : Ui.Quiet;
                var actions = aws.LoginCommand is { } login ? new UIElement[] { Ui.Action("Copy login", $"Copy {login}", () => Copy(login), "\uE8C8") } : Array.Empty<UIElement>();
                var remaining = aws.Remaining(now) is { } words ? Ui.Text(words, 11, color) : null;
                context.Children.Add(Ui.Row(Ui.Icon("\uE753", Ui.Quiet, 12), 26, Ui.Text(aws.Profile), aws.Detail, remaining, actions));
            }
        }));
    }

    static void Plain(StackPanel into, string glyph, string text) => into.Children.Add(Ui.Row(Ui.Icon(glyph), 26, Ui.Text(text, 13, Ui.Quiet), null, null));

    /// The clipboard may be held by another program for a moment.
    public static void Copy(string text)
    {
        for (int attempt = 0; attempt < 5; attempt++)
            try { Clipboard.SetDataObject(text, true); return; } catch (System.Runtime.InteropServices.COMException) { System.Threading.Thread.Sleep(30); }
    }
}
