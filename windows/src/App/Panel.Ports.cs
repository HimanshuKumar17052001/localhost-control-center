using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;

namespace Lcc.App;

/// The Ports section: tunnels first, then one row per port or per program with several,
/// Windows' own in one row, and who held the ports that were freed lately.
sealed partial class Panel
{
    const string Freed = "\u0001freed";
    readonly HashSet<string> openGroups = new(StringComparer.OrdinalIgnoreCase);
    /// The port whose name is being typed.
    int? naming;

    /// Gives the panel the keyboard, and back: for typing a port's name.
    public Action<bool> Keyboard { get; set; } = _ => { };
    /// Text is being typed: the panel stays open meanwhile, and Esc is the field's.
    public bool IsTyping => RunView.IsTyping || naming is not null || IsTypingWorktree;

    void DrawPorts()
    {
        var list = model.Ports;
        var (tunnels, stopped, freed) = (model.RunningTunnels, model.StoppedTunnels, model.RecentlyFreed);
        var now = DateTime.UtcNow;
        var state = string.Join('|', Folds, asking, naming, string.Join(',', openGroups),
            list is null ? "?" : string.Join(';', list.Select(item => $"{item.Port},{item.Pid},{item.Program},{item.OnNetwork},{item.Owner},{model.PortName(item.Port)}")),
            string.Join(';', tunnels), string.Join(';', stopped.Select(item => $"{item.Tunnel.Id},{PortListing.Ago(now - item.StoppedAt)}")),
            string.Join(';', freed.Select(item => $"{item.Port},{item.Holder.Program},{item.Holder.Project},{PortListing.Ago(now - item.Holder.LastSeen)},{model.PortName(item.Port)}")));
        Draw(ports, state, () =>
            Section(ports, "Ports", list?.Count(item => item.Owner != Owner.System).ToString(), () =>
            {
                if (list is null) { Plain(ports, "\uEC05", "Looking…"); return; }
                foreach (var item in stopped) ports.Children.Add(StoppedTunnelRow(item, now));
                foreach (var tunnel in tunnels) ports.Children.Add(TunnelRow(tunnel));
                var inTunnels = tunnels.Select(tunnel => tunnel.Pid).ToHashSet();
                var mine = list.Where(item => item.Owner is Owner.Mine or Owner.Runtime or Owner.Other && !inTunnels.Contains(item.Pid)).ToList();
                if (mine.Count == 0 && tunnels.Count == 0) Plain(ports, "\uEC05", "Nothing of yours is listening");
                foreach (var item in PortListing.Items(mine))
                {
                    if (!item.IsGroup) { ports.Children.Add(PortRow(item.Ports[0])); continue; }
                    bool open = openGroups.Contains(item.Name);
                    ports.Children.Add(GroupRow(item.Name, $"{item.Name} · {item.Ports.Count} ports", $"the ports of {item.Name}", item.PortsLabel, open, item.Ports.Any(port => port.OnNetwork)));
                    if (open) foreach (var port in item.Ports) ports.Children.Add(PortRow(port, inGroup: true));
                }
                var system = list.Where(item => item.Owner == Owner.System).ToList();
                if (system.Count > 0)
                    ports.Children.Add(Ui.Row(Ui.Icon("\uE72E"), 52, Ui.Text($"Windows · {system.Count} ports"), string.Join(" ", system.Select(item => $":{item.Port}").Distinct()), null));
                if (freed.Count > 0)
                {
                    bool open = openGroups.Contains(Freed);
                    var last = freed[0];
                    ports.Children.Add(GroupRow(Freed, $"Recently freed · {freed.Count}", "who held the ports freed lately", $"last: :{last.Port} {last.Holder.Project ?? last.Holder.Program} · {PortListing.Ago(now - last.Holder.LastSeen)}", open, false, "\uE81C"));
                    if (open) foreach (var (port, holder) in freed) ports.Children.Add(FreedRow(port, holder, now));
                }
            }));
    }

    /// A row that opens to list what is in it, with a click anywhere on it.
    FrameworkElement GroupRow(string key, string title, string what, string detail, bool open, bool onNetwork, string glyph = "\uE8FD")
    {
        void Toggle() { if (!openGroups.Remove(key)) openGroups.Add(key); Update(); }
        var lead = new StackPanel { Orientation = Orientation.Horizontal };
        lead.Children.Add(Ui.IconButton(open ? "\uE70D" : "\uE76C", open ? $"Hide {what}" : $"Show {what}", Toggle));
        lead.Children.Add(Ui.Icon(glyph, Ui.Quiet, 12));
        var words = new StackPanel { Orientation = Orientation.Horizontal };
        words.Children.Add(Ui.Text(title));
        if (onNetwork) words.Children.Add(Ui.Badge("LAN", Ui.Amber, "Other devices on your network can reach some of them"));
        var row = Ui.Row(lead, 52, words, detail, null);
        row.Cursor = Cursors.Hand;
        row.MouseLeftButtonUp += (_, e) => { if (e.OriginalSource is not DependencyObject source || !IsInButton(source)) { Toggle(); e.Handled = true; } };
        return row;
    }

    static bool IsInButton(DependencyObject? element)
    {
        while (element is not null and not Button) element = element is System.Windows.Media.Visual ? System.Windows.Media.VisualTreeHelper.GetParent(element) : LogicalTreeHelper.GetParent(element);
        return element is Button;
    }

    UIElement PortRow(Listener item, bool inGroup = false)
    {
        var name = model.PortName(item.Port);
        var title = new StackPanel { Orientation = Orientation.Horizontal };
        if (naming == item.Port) title.Children.Add(NameField(item.Port, name));
        else if (name is not null)
        {
            title.Children.Add(Ui.Text(name, strong: true));
            var program = Ui.Text(item.Program, 13, Ui.Quiet);
            program.Margin = new Thickness(6, 0, 0, 0);
            title.Children.Add(program);
        }
        else title.Children.Add(Ui.Text(item.Program));
        if (item.OnNetwork && naming != item.Port) title.Children.Add(Ui.Badge("LAN", Ui.Amber, "Other devices on your network can reach it"));
        var number = Ui.Text($":{item.Port}");
        if (inGroup) number.Margin = new Thickness(12, 0, 0, 0);
        var detail = item.Owner switch { Owner.Runtime => "Docker's port forwarder", Owner.Other => "Run by another user", _ => item.Arguments ?? $"pid {item.Pid}" };
        var tag = Ui.IconButton("\uE8EC", name is null ? $"Name port {item.Port}" : $"Rename port {item.Port}", () => StartNaming(item.Port));
        if (naming == item.Port) return Ui.Row(number, 52, title, detail, null);
        if (item.Owner != Owner.Mine)
            return Ui.Row(number, 52, title, detail, new Border { Child = Ui.Icon("\uE72E"), ToolTip = item.Owner == Owner.Runtime ? "Ending it would break every container" : "This app has no administrator rights" }, tag);
        var key = $"stop {item.Port} {item.Pid}";
        // Windows has no polite way to end a console program, so a second click confirms.
        var stop = asking == key
            ? Ui.Action($"End {item.Program}?", $"End {item.Program} on port {item.Port} now", () => { if (Confirmed) { asking = null; model.Stop(item); } }, "\uE71A", Ui.Red)
            : Ui.Action("Stop", $"Stop {item.Program} on port {item.Port}", () => Ask(key), "\uE71A", Ui.Red);
        var row = Ui.Row(number, 52, title, detail, asking == key ? stop : null, asking == key ? Array.Empty<UIElement>() : new UIElement[] { tag, stop });
        row.ToolTip = item.CommandLine;
        return row;
    }

    /// Return keeps the name, Esc leaves it as it was; an empty one takes it away.
    TextBox NameField(int port, string? name)
    {
        var field = Ui.Field($"Name for port {port}");
        (field.Text, field.Width, field.Padding) = (name ?? "", 190, new Thickness(0));
        field.ToolTip = "Return keeps it, Esc leaves it as it was. Empty takes the name away.";
        field.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Return) { model.NamePort(port, field.Text); StopNaming(); e.Handled = true; }
            else if (e.Key == Key.Escape) { StopNaming(); e.Handled = true; }
        };
        field.LostKeyboardFocus += (_, _) => { if (naming == port) StopNaming(); };
        field.Loaded += (_, _) => Dispatcher.BeginInvoke(() => { System.Windows.Input.Keyboard.Focus(field); field.SelectAll(); }, DispatcherPriority.Input);
        return field;
    }

    void StartNaming(int port)
    {
        naming = port;
        Keyboard(true);
        Update();
    }

    void StopNaming()
    {
        if (naming is null) return;
        naming = null;
        // The run box keeps the keyboard while it is open.
        if (!RunView.IsOpen) Keyboard(false);
        Dispatcher.BeginInvoke(Update);
    }

    UIElement TunnelRow(Tunnel tunnel)
    {
        var title = new StackPanel { Orientation = Orientation.Horizontal };
        var icon = Ui.Icon(tunnel.Kind == TunnelKind.PortForward ? "\uE968" : "\uE72E", Ui.Quiet, 11);
        icon.Margin = new Thickness(0, 0, 6, 0);
        title.Children.Add(icon);
        title.Children.Add(Ui.Text(tunnel.Target));
        var key = $"tunnel {tunnel.Pid}";
        var stop = asking == key
            ? Ui.Action($"End {tunnel.KindLabel}?", $"End the {tunnel.KindLabel} to {tunnel.Target} now", () => { if (Confirmed) { asking = null; model.StopTunnel(tunnel); } }, "\uE71A", Ui.Red)
            : Ui.Action("Stop", $"Stop the {tunnel.KindLabel} to {tunnel.Target}", () => Ask(key), "\uE71A", Ui.Red);
        var row = Ui.Row(Ui.Text(tunnel.Ports.Count > 0 ? $":{tunnel.Ports[0]}" : ""), 52, title, tunnel.Detail, asking == key ? stop : null, asking == key ? Array.Empty<UIElement>() : new UIElement[] { stop });
        row.ToolTip = Redact.Text(tunnel.CommandLine);
        return row;
    }

    UIElement StoppedTunnelRow(StoppedTunnel stopped, DateTime now)
    {
        var tunnel = stopped.Tunnel;
        var title = new StackPanel { Orientation = Orientation.Horizontal };
        var icon = Ui.Icon("\uE7BA", Ui.Amber, 11);
        icon.Margin = new Thickness(0, 0, 6, 0);
        title.Children.Add(icon);
        title.Children.Add(Ui.Text(tunnel.Target));
        var restart = Ui.Action("Restart", $"Restart {tunnel.KindLabel} {tunnel.Target} in a new terminal window", () => model.RestartTunnel(stopped), "\uE72C", Ui.Green);
        var row = Ui.Row(Ui.Text(tunnel.Ports.Count > 0 ? $":{tunnel.Ports[0]}" : "", 13, Ui.Quiet), 52, title, $"{tunnel.KindLabel} stopped {PortListing.Ago(now - stopped.StoppedAt)}", null,
            Ui.IconButton("\uE711", $"Dismiss {tunnel.KindLabel} {tunnel.Target}", () => model.DismissTunnel(stopped)), restart);
        row.ToolTip = Redact.Text(tunnel.CommandLine);
        return row;
    }

    UIElement FreedRow(int port, PortHolder holder, DateTime now)
    {
        var number = Ui.Text($":{port}", 13, Ui.Quiet);
        number.Margin = new Thickness(12, 0, 0, 0);
        var row = Ui.Row(number, 52, Ui.Text(model.PortName(port) ?? holder.Program), string.Join(" · ", new[] { holder.Project, PortListing.Ago(now - holder.LastSeen) }.OfType<string>()), null);
        row.ToolTip = holder.CommandLine ?? holder.Program;
        return row;
    }
}
