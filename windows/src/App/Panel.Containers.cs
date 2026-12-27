using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;

namespace Lcc.App;

/// The Containers section: a row per container with its Compose service, what it uses and
/// why it stopped, its details below it on request, and a click on it for Docker Desktop.
sealed partial class Panel
{
    /// Text that changes with every stats sample, set in place: drawing the rows again for
    /// it would take the pointer and the keyboard from them.
    readonly List<(string Id, TextBlock Block, Func<ContainerUsage, string> Text)> live = [];

    void DrawContainers()
    {
        var list = model.Containers;
        containers.Visibility = list is null ? Visibility.Collapsed : Visibility.Visible;
        if (list is null) { live.Clear(); return; }
        var now = DateTime.UtcNow;
        var app = model.DockerApp;
        var details = model.DetailsOf is { } open && list.FirstOrDefault(item => item.Id == open) is { } shown ? DetailsLines(shown, now) : null;
        string About(Container item) => $"{item.Id},{item.State},{item.Status},{item.Compose},{item.Image},{string.Join(' ', item.Ports)},{model.ContainerExits.GetValueOrDefault(item.Id)},{model.IsAcknowledged(item)},{model.CanAcknowledge(item)},{model.IsContainerTroubled(item)}";
        Draw(containers, $"{Folds}|{asking}|{string.Join(',', model.Busy)}|{app?.Name}|{model.DetailsOf}|{model.DetailsFailed}|{(details is null ? "" : string.Join(';', details.Select(line => $"{line.Label}={line.Value}")))}|{string.Join(';', list.Select(About))}", () =>
        {
            live.Clear();
            Section(containers, "Containers", $"{list.Count(item => item.IsRunning)}/{list.Count}", () =>
            {
                if (list.Count == 0) Plain(containers, "\uE7B8", "No containers");
                foreach (var item in list)
                {
                    containers.Children.Add(ContainerRow(item, app));
                    if (model.DetailsOf == item.Id) containers.Children.Add(DetailsView(item, details ?? [], app));
                }
            });
        });
        foreach (var (id, block, text) in live) block.Text = model.ContainerUsage.TryGetValue(id, out var usage) ? text(usage) : "";
    }

    FrameworkElement ContainerRow(Container item, DockerApp? app)
    {
        var key = $"container {item.Id}";
        bool busy = model.Busy.Contains(item.Id), troubled = model.IsContainerTroubled(item), open = model.DetailsOf == item.Id;
        // As on the Mac: green when it runs well, amber on its way, red when it needs you. A
        // container that ended well long ago stays quiet.
        var color = troubled || (item.IsRunning && item.IsUnhealthy) || (item.IsDown && item.NeedsAttention) ? Ui.Red
            : item.IsRunning && item.Health != "starting" ? Ui.Green
            : item.State is "restarting" or "created" or "paused" or "removing" || item.Health == "starting" ? Ui.Amber : Ui.Quiet;
        var dot = new Border { Width = 8, Height = 8, CornerRadius = new CornerRadius(4), Background = color, ToolTip = item.Status };

        var title = new StackPanel { Orientation = Orientation.Horizontal };
        title.Children.Add(Ui.Text(item.Name, strong: true));
        if (model.IsAcknowledged(item))
        {
            var muted = Ui.Icon("\uE7ED", Ui.Quiet, 10);
            (muted.Margin, muted.ToolTip) = (new Thickness(5, 0, 0, 0), "Alerts muted until it has been healthy for 10 minutes");
            System.Windows.Automation.AutomationProperties.SetName(muted, "alerts muted");
            title.Children.Add(muted);
        }
        if (item.Compose is { } compose)
        {
            var words = Ui.Text(compose, 12, Ui.Quiet);
            words.Margin = new Thickness(6, 0, 0, 0);
            title.Children.Add(words);
        }
        var ports = item.Ports.Length == 0 ? "" : "  " + string.Join(" ", item.Ports.Select(port => $":{port}"));
        var detail = busy ? "Working…" : (item.IsRunning ? item.Image : Stopped(item)) + ports;

        // Only what was measured: CPU needs two samples, so it comes a moment after the panel opens.
        UIElement? usage = null;
        if (item.IsRunning)
        {
            var text = Ui.Text("", 11, Ui.Quiet);
            text.ToolTip = "CPU and memory (used / limit)";
            live.Add((item.Id, text, use => use.CpuPercent is null && use.MemoryUsed is null ? "" : $"{ContainerStats.Percent(use.CpuPercent)} · {ContainerStats.Memory(use.MemoryUsed, null)}"));
            usage = text;
        }

        var actions = new List<UIElement> { Ui.IconButton("\uE946", open ? $"Hide the details of {item.Name}" : $"Details of {item.Name}", () => model.ShowDetails(open ? null : item.Id), open ? Ui.Blue : null) };
        if (!busy)
        {
            if (model.CanAcknowledge(item)) actions.Add(Ui.IconButton("\uE7ED", $"Stop alerts for {item.Name}", () => model.AcknowledgeContainer(item.Id)));
            if (asking == key + "restart") actions = [Ui.Action("Restart it?", $"Restart {item.Name} now", () => { if (Confirmed) { asking = null; model.DoContainer("restart", item); } }, "\uE72C", Ui.Amber)];
            else if (asking == key) actions = [Ui.Action("Stop it?", $"Stop {item.Name} now", () => { if (Confirmed) { asking = null; model.DoContainer("stop", item); } }, "\uE71A", Ui.Red)];
            else
            {
                if (item.CanStart) actions.Add(Ui.Action("Start", $"Start {item.Name}", () => model.DoContainer("start", item), "\uE768", Ui.Green));
                else actions.Add(Ui.IconButton("\uE72C", $"Restart {item.Name}", () => Ask(key + "restart")));
                // Also one that keeps restarting: Stop ends the loop.
                if (item.IsUp) actions.Add(Ui.Action("Stop", $"Stop {item.Name}", () => Ask(key), "\uE71A", Ui.Red));
            }
        }
        var row = Ui.Row(dot, 26, title, detail, usage, [.. actions]);
        row.ToolTip = app is null ? $"{item.Image} · {item.Status}" : $"{item.Image} · {item.Status}\nClick to open {app.Name}";
        if (app is not null)
        {
            row.Cursor = Cursors.Hand;
            // A click on the row itself; its buttons keep theirs.
            row.MouseLeftButtonUp += (_, e) => { if (!OnButton(e.OriginalSource as DependencyObject)) model.OpenDockerApp(); };
        }
        return row;
    }

    /// "Out of memory (reported by Docker), 5 minutes ago" once Docker said why; "Restarted
    /// 4 times. Last exit 137: …" for a restart loop; else Docker's own status.
    string Stopped(Container item)
    {
        if (model.ContainerExits.GetValueOrDefault(item.Id) is not { } exit) return item.Status;
        if (item.State == "restarting")
        {
            int count = exit.RestartCount ?? 0;
            return string.Join(". ", new[] { count >= ContainerToasts.RestartLoop ? $"Restarted {count} times" : "Restarting", ExitReason.LastExit(exit.ExitCode, exit.OomKilled) }.OfType<string>());
        }
        return exit.Summary is { } summary ? string.Join(", ", new[] { summary, item.StatusAge }.OfType<string>()) : item.Status;
    }

    sealed record Line(string Label, string Value, bool Code = false, Func<ContainerUsage, string?>? Live = null);

    /// What the details show, but what changes with every sample.
    List<Line> DetailsLines(Container item, DateTime now)
    {
        if (model.Details is not { } details) return [];
        var lines = new List<Line> { new("State", details.StateText(item.IsRunning, now)) };
        if (details.Image is { } image) lines.Add(new("Image", image, true));
        if (details.Command is { } command) lines.Add(new("Command", Redact.Text(command), true));
        if (item.IsRunning)
        {
            lines.Add(new("CPU", "", Live: use => use.CpuPercent is null ? null : ContainerStats.Percent(use.CpuPercent)));
            lines.Add(new("Memory", "", Live: use => use.MemoryUsed is null ? null : ContainerStats.Memory(use.MemoryUsed, use.MemoryLimit)));
            lines.Add(new("Network", "", Live: use => use.NetworkIn is { } read && use.NetworkOut is { } sent ? $"{ContainerStats.Bytes(read)} in · {ContainerStats.Bytes(sent)} out" : null));
            lines.Add(new("Disk", "", Live: use => use.DiskRead is { } read && use.DiskWritten is { } written ? $"{ContainerStats.Bytes(read)} read · {ContainerStats.Bytes(written)} written" : null));
            lines.Add(new("Processes", "", Live: use => use.Processes?.ToString()));
        }
        if (item.Ports.Length > 0) lines.Add(new("Ports", string.Join(" ", item.Ports.Select(port => $":{port}")), true));
        int restarts = details.RestartCount ?? 0;
        if (restarts > 0 || details.RestartPolicy is not null) lines.Add(new("Restarts", $"{restarts}{(details.RestartPolicy is { } policy ? $" (policy {policy})" : "")}"));
        if (details.Created is { } created) lines.Add(new("Created", $"{DockerDate.Age(now - created)} ago"));
        lines.Add(new("ID", item.ShortId, true));
        return lines;
    }

    UIElement DetailsView(Container item, List<Line> lines, DockerApp? app)
    {
        var all = new StackPanel { Margin = new Thickness(42, 0, 12, 6) };
        if (lines.Count == 0) all.Children.Add(Ui.Text(model.DetailsFailed ? "Docker did not answer." : "Asking Docker…", 11, Ui.Quiet));
        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(72) });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        foreach (var line in lines)
        {
            int at = grid.RowDefinitions.Count;
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var label = Ui.Text(line.Label, 11, Ui.Quiet);
            var value = Ui.Text(line.Value, 11, mono: line.Code);
            (value.TextWrapping, value.TextTrimming, value.Margin) = (TextWrapping.Wrap, TextTrimming.None, new Thickness(0, 1, 0, 1));
            if (line.Live is { } text) live.Add((item.Id, value, use => text(use) ?? "–"));
            Grid.SetRow(label, at);
            Grid.SetRow(value, at);
            grid.Children.Add(label.At(0));
            grid.Children.Add(value.At(1));
        }
        all.Children.Add(grid);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(-4, 2, 0, 0) };
        buttons.Children.Add(Ui.Quietly("Copy ID", $"Copy the ID of {item.Name}", () => Copy(item.Id)));
        if (app is not null) buttons.Children.Add(Ui.Quietly($"Open {app.Name}", $"Open {app.Name}", model.OpenDockerApp));
        all.Children.Add(buttons);
        // Not under the pointer: running containers show their numbers without one.
        return new Border { Child = all, Background = Brushes.Transparent };
    }

    static bool OnButton(DependencyObject? element)
    {
        while (element is not null and not System.Windows.Controls.Primitives.ButtonBase) element = element is Visual ? VisualTreeHelper.GetParent(element) : LogicalTreeHelper.GetParent(element);
        return element is not null;
    }
}
