using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace Lcc.App;

/// The run box: a field, the folder, and one row per command with its output.
sealed class RunView : Border
{
    const int LiveLines = 80;

    readonly Model model;
    readonly Action<bool> keyboard;
    readonly TextBox input = Ui.Field("Command"), filter = Ui.Field("Find a folder or type a path");
    readonly TextBlock hint = Ui.Text("", 12, Ui.Quiet, mono: true), folder = Ui.Text("", 11, Ui.Quiet), lines = Ui.Text("", 11, Ui.Quiet);
    readonly Button go;
    readonly StackPanel list = new(), refused = new(), rows = new();
    readonly Grid entry = new();
    readonly Dictionary<Guid, (string State, TextBlock Time, TextBox? Output)> shown = [];
    readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromMilliseconds(250) };
    Guid? expanded;
    bool browsing, grew;
    /// The folders inside one folder, read off the window's thread: a network drive may
    /// take its time.
    (string Folder, List<string> Names) inside = ("", []);
    string? looking;
    string listed = "";
    Refusal? said;

    RunBox Box => model.RunBox;

    public RunView(Model model, Action<bool> keyboard)
    {
        (this.model, this.keyboard) = (model, keyboard);
        (Background, CornerRadius, Padding, Margin) = (Ui.Hover, new CornerRadius(8), new Thickness(8), new Thickness(0, 0, 0, 4));
        AutomationProperties.SetName(this, "Run commands");
        (input.AcceptsReturn, input.TextWrapping, input.MaxLines, input.MaxHeight) = (true, TextWrapping.Wrap, 6, 112);
        input.ToolTip = "Enter runs it. Shift+Enter adds a line; several lines run in order.";
        input.PreviewKeyDown += FieldKey;
        input.TextChanged += (_, _) => Typed();
        // Ctrl+V, the field's own menu and text dragged in.
        DataObject.AddPastingHandler(input, (_, e) => { if (e.DataObject.GetData(DataFormats.UnicodeText, true) is string text && !Box.TakesPaste(text)) e.CancelCommand(); });
        filter.PreviewKeyDown += FilterKey;
        filter.TextChanged += (_, _) => DrawList();
        (hint.Margin, hint.IsHitTestVisible, hint.VerticalAlignment) = (new Thickness(11, 7, 0, 0), false, VerticalAlignment.Top);
        foreach (var part in (UIElement[])[input, filter, hint]) entry.Children.Add(part);

        var controls = new Grid { Margin = new Thickness(0, 5, 0, 2) };
        controls.ColumnDefinitions.Add(new ColumnDefinition());
        for (int i = 0; i < 3; i++) controls.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var place = new StackPanel { Orientation = Orientation.Horizontal };
        place.Children.Add(Ui.Icon("\uE8B7", Ui.Quiet, 11));
        folder.Margin = new Thickness(6, 0, 6, 0);
        folder.MaxWidth = 150;
        place.Children.Add(folder);
        place.Children.Add(Ui.Icon("\uE70D", Ui.Quiet, 8));
        var choose = Ui.Button(place, "Folder: choose another", () => Browse(!browsing));
        choose.HorizontalAlignment = HorizontalAlignment.Left;
        controls.Children.Add(choose.At(0));
        lines.Margin = new Thickness(0, 0, 6, 0);
        controls.Children.Add(lines.At(1));
        controls.Children.Add(Ui.Quietly("Close", "Close the run box", Close).At(2));
        go = Ui.Action("Run", "Run it", Start, "\uE768", Ui.Green);
        controls.Children.Add(go.At(3));

        var all = new StackPanel();
        foreach (var part in (UIElement[])[entry, controls, list, refused, rows]) all.Children.Add(part);
        Child = all;
        Box.OutputGrew += run => { if (run.Id == expanded) grew = true; };
        // It may have made folders.
        Box.Finished += run => { inside = ("", []); if (run.Id == expanded) grew = true; };
        clock.Tick += (_, _) => Tick();
        Update();
    }

    public bool IsOpen => Visibility == Visibility.Visible;
    /// Text waits in the field: the panel stays open meanwhile.
    public bool IsTyping => IsOpen && ((input.IsKeyboardFocused && input.Text.Length > 0) || filter.IsKeyboardFocused);

    public bool HasText => input.Text.Length > 0;

    public void Toggle() { if (IsOpen) Close(); else Open(); }

    public void Open(string? command = null, string? at = null)
    {
        Visibility = Visibility.Visible;
        if (at is not null && Folders.Exists(at)) Box.Folder = at;
        if (command is not null) { input.Text = command; input.CaretIndex = command.Length; }
        Browse(false);
        clock.Start();
        keyboard(true);
        Focus(input);
    }

    /// Shows a command's output, as a click on its toast asks. The keyboard stays where it is.
    public void Reveal(Guid run)
    {
        Visibility = Visibility.Visible;
        expanded = run;
        clock.Start();
        Update();
    }

    void Close()
    {
        Visibility = Visibility.Collapsed;
        clock.Stop();
        keyboard(false);
    }

    void Focus(TextBox box) => Dispatcher.BeginInvoke(() => Keyboard.Focus(box), DispatcherPriority.Input);

    // Typing

    void Typed()
    {
        int count = RunBox.LineCount(input.Text);
        go.IsEnabled = count > 0;
        lines.Text = count > 1 ? $"{count} lines, in order" : "";
        hint.Visibility = (browsing ? filter : input).Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        hint.Text = browsing ? "Find a folder or type a path" : Box.Running > 0 ? "Run another command" : "Run a command";
        DrawList();
    }

    void FieldKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Return && Keyboard.Modifiers == ModifierKeys.None) { Start(); e.Handled = true; }
        else if (e.Key == Key.Escape) { Close(); e.Handled = true; }
        else if (e.Key == Key.Tab && Keyboard.Modifiers == ModifierKeys.None && input.Text.StartsWith("cd ", StringComparison.OrdinalIgnoreCase))
        {
            // As in a shell, also when no folder fits or the list is still on its way.
            if (Completions() is [var first, ..]) Complete(first);
            e.Handled = true;
        }
    }

    void Start()
    {
        int before = Box.Runs.Count == 0 ? 0 : Box.Runs[0].Id.GetHashCode();
        if (!Box.Start(input.Text)) return;
        input.Clear();
        if (Box.Runs.Count > 0 && Box.Runs[0].Id.GetHashCode() != before) expanded = Box.Runs[0].Id;
        Update();
        Focus(input);
    }

    /// Folders that complete a `cd` being typed, as the whole command.
    List<string> Completions()
    {
        if (browsing || !input.Text.StartsWith("cd ", StringComparison.OrdinalIgnoreCase) || input.Text.Contains('\n')) return [];
        var typed = input.Text[3..].TrimStart().Trim('"', '\'').Replace('/', '\\');
        int cut = typed.LastIndexOf('\\') + 1;
        if (Folders.Resolve(typed[..cut], Box.Folder) is not { } folder) return [];
        return Folders.Matching(typed[cut..], Names(folder)).Take(6).Select(name => typed[..cut] + name + "\\").ToList();
    }

    /// The folders in a folder, or none yet: they are being read then, and drawn when they
    /// are there.
    List<string> Names(string folder)
    {
        if (inside.Folder == folder) return inside.Names;
        if (looking != folder)
        {
            looking = folder;
            Task.Run(() => Folders.Inside(folder)).ContinueWith(read => Dispatcher.BeginInvoke(() =>
            {
                if (looking != folder) return;
                (inside, looking) = ((folder, read.Result), null);
                DrawList();
            }), TaskScheduler.Default);
        }
        return [];
    }

    void Complete(string path)
    {
        input.Text = "cd " + (path.Contains(' ') ? $"'{path}'" : path);
        input.CaretIndex = input.Text.Length;
        Focus(input);
    }

    // Folders

    void Browse(bool on)
    {
        browsing = on;
        // Read again: there may be new folders by now.
        inside = ("", []);
        filter.Clear();
        (input.Visibility, filter.Visibility) = on ? (Visibility.Collapsed, Visibility.Visible) : (Visibility.Visible, Visibility.Collapsed);
        Typed();
        Focus(on ? filter : input);
    }

    void FilterKey(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape) { Browse(false); e.Handled = true; }
        else if (e.Key == Key.Return)
        {
            e.Handled = true;
            var typed = filter.Text.Trim();
            if (typed.Length == 0) { Browse(false); return; }
            if (Folders.Resolve(typed, Box.Folder) is { } path && Folders.Exists(path)) { Box.Folder = path; Browse(false); }
            else if (Folders.Matching(typed, Names(Box.Folder)) is [var first, ..]) Go(System.IO.Path.Combine(Box.Folder, first));
        }
    }

    /// Into a folder; the list stays for the next step.
    void Go(string path)
    {
        Box.Folder = path;
        filter.Clear();
        DrawList();
        Focus(filter);
    }

    void DrawList()
    {
        // Asking may start reading, so first; then only what is new is drawn, since a click
        // may be on its way to a line.
        var names = browsing ? Names(Box.Folder) : Completions();
        var now = string.Join('\n', browsing, input.Text, filter.Text, Box.Folder, names.Count, string.Join('|', names.Take(30)), Box.Runs.Count, string.Join('|', model.Settings.Value.Bookmarks));
        if (now == listed) return;
        listed = now;
        list.Children.Clear();
        if (browsing)
        {
            var typed = filter.Text.Trim();
            if (typed.Length == 0)
            {
                if (System.IO.Path.GetDirectoryName(Box.Folder) is { } parent) Line("\uE74A", parent, "Up", () => Go(parent));
                if (!Box.Folder.Equals(Folders.Home, StringComparison.OrdinalIgnoreCase)) Line("\uE80F", "Home", "~", () => Go(Folders.Home));
            }
            foreach (var name in Folders.Matching(typed, names).Take(8)) Line("\uE8B7", name, "\uE76C", () => Go(System.IO.Path.Combine(Box.Folder, name)));
            foreach (var recent in Box.Runs.Select(run => run.Folder).Concat(model.Settings.Value.Bookmarks.Select(item => item.Folder)).Distinct(StringComparer.OrdinalIgnoreCase)
                .Where(path => !path.Equals(Box.Folder, StringComparison.OrdinalIgnoreCase) && path.Contains(typed, StringComparison.OrdinalIgnoreCase)).Take(4))
                Line("\uE823", Folders.Short(recent), "Recent", () => { Box.Folder = recent; Browse(false); });
        }
        else if (names.Count > 0)
            foreach (var path in names) Line("\uE8B7", path, null, () => Complete(path));
        else if (input.Text.Length > 0 || Box.Runs.Count == 0)
            foreach (var item in model.Settings.Value.Bookmarks.Where(item => item.Command != input.Text && item.Command.Contains(input.Text.Trim(), StringComparison.OrdinalIgnoreCase)).Take(4))
                Line("\uE735", Redact.OneLine(item.Command), Folders.Short(item.Folder), () => Open(item.Command, item.Folder));

        void Line(string glyph, string text, string? note, Action pick)
        {
            var face = new DockPanel { Width = 300 };
            var icon = Ui.Icon(glyph, Ui.Quiet, 11);
            icon.Width = 20;
            face.Children.Add(icon);
            if (note is not null)
            {
                var side = note.Length == 1 && note[0] > 0xE000 ? Ui.Icon(note, Ui.Quiet, 8) : Ui.Text(note, 11, Ui.Quiet);
                side.MaxWidth = 130;
                DockPanel.SetDock(side, Dock.Right);
                face.Children.Add(side);
            }
            var words = Ui.Text(text, 11);
            face.Children.Add(words);
            var button = Ui.Button(face, text, pick);
            button.HorizontalContentAlignment = HorizontalAlignment.Left;
            list.Children.Add(button);
        }
    }

    // What runs

    public void Update()
    {
        folder.Text = Folders.Short(Box.Folder);
        Typed();
        DrawRefusal();
        // Rows are built again only when something about them but the time and the output
        // has changed.
        var states = Box.Runs.Select(run => (run, State: $"{run.State}|{run.Code}|{run.Id == expanded}|{model.Settings.IsBookmarked(run.Command, run.Folder)}")).ToList();
        if (states.Count == shown.Count && states.All(item => shown.TryGetValue(item.run.Id, out var old) && old.State == item.State)) return;
        shown.Clear();
        rows.Children.Clear();
        foreach (var (run, state) in states) rows.Children.Add(Row(run, state));
        Tick();
    }

    /// Why the last command was not run. Built again only when it says something else: a
    /// screen reader may be reading it.
    void DrawRefusal()
    {
        if (Box.Refused == said) return;
        said = Box.Refused;
        refused.Children.Clear();
        if (Box.Refused is not { } no) return;
        var words = Ui.Text(no.Message, 11);
        (words.TextWrapping, words.TextTrimming) = (TextWrapping.Wrap, TextTrimming.None);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(-4, 2, 0, 0) };
        if (no.Command.Length > 0) buttons.Children.Add(Ui.Quietly("Copy Command", "Copy the command", () => Panel.Copy(no.Command)));
        if (no.InTerminal) buttons.Children.Add(no.Command.Length > 0 && !ClusterRule.TextChanges(no.Command)
            ? Ui.Quietly("Run in Terminal", "Run it in a new terminal window", () => { model.RunInTerminal(no.Command, no.Folder ?? Box.Folder); Box.Dismiss(); })
            : Ui.Quietly("Open Terminal Here", "Open a terminal in this folder", () => model.OpenTerminal(Box.Folder)));
        buttons.Children.Add(Ui.Quietly("Dismiss", "Dismiss", Box.Dismiss));
        var all = new StackPanel();
        all.Children.Add(words);
        all.Children.Add(buttons);
        refused.Children.Add(new Border { Background = Ui.Solid(0xFF, 0xBD, 0x52, 41), CornerRadius = new CornerRadius(6), Padding = new Thickness(8, 6, 8, 4), Margin = new Thickness(0, 4, 0, 0), Child = all });
    }

    UIElement Row(Run run, string state)
    {
        bool open = run.Id == expanded, saved = model.Settings.IsBookmarked(run.Command, run.Folder);
        var (glyph, color, word) = run.State switch
        {
            RunState.Running => ("\uE768", Ui.Blue, "Running"), RunState.Stopped => ("\uE71A", Ui.Quiet, "Stopped"),
            _ when run.Code == 0 => ("\uE73E", Ui.Green, "Done"), _ => ("\uE783", Ui.Red, $"Failed, exit {run.Code}"),
        };
        var command = Redact.OneLine(run.Command);
        var face = new DockPanel { LastChildFill = true };
        var lead = Ui.Icon(glyph, color, 11);
        lead.Width = 18;
        face.Children.Add(lead);
        var time = Ui.Text("", 11, run.State == RunState.Finished && run.Code != 0 ? Ui.Red : Ui.Quiet);
        time.Margin = new Thickness(6, 0, 2, 0);
        DockPanel.SetDock(time, Dock.Right);
        face.Children.Add(time);
        face.Children.Add(Ui.Text(command, 12, mono: true));
        var header = Ui.Button(face, $"{command}, {word}. {(open ? "Hide" : "Show")} its output", () => { expanded = open ? null : run.Id; Update(); });
        (header.HorizontalContentAlignment, header.Height) = (HorizontalAlignment.Stretch, 28);

        var line = new DockPanel();
        foreach (var button in run.State == RunState.Running
            ? (Button[])[Ui.IconButton("\uE71A", $"Stop {command}", () => Box.Stop(run), Ui.Red)]
            : [Ui.IconButton("\uE711", $"Remove {command} from the list", () => Box.Remove(run)), Ui.IconButton("\uE72C", $"Run {command} again", () => { Box.Again(run); expanded = Box.Runs.FirstOrDefault()?.Id; Update(); })])
        {
            DockPanel.SetDock(button, Dock.Right);
            line.Children.Add(button);
        }
        var star = Ui.IconButton(saved ? "\uE735" : "\uE734", saved ? $"Remove {command} from Bookmarks" : $"Save {command} to Bookmarks", () => model.ToggleBookmark(run.Command, run.Folder), saved ? Ui.Blue : Ui.Quiet);
        DockPanel.SetDock(star, Dock.Right);
        line.Children.Add(star);
        line.Children.Add(header);

        var all = new StackPanel();
        all.Children.Add(line);
        TextBox? output = null;
        if (open)
        {
            output = Ui.Field($"Output of {command}");
            (output.IsReadOnly, output.TextWrapping, output.MaxHeight, output.FontSize, output.Margin) = (true, TextWrapping.Wrap, 170, 11, new Thickness(2, 2, 2, 0));
            output.VerticalScrollBarVisibility = ScrollBarVisibility.Auto;
            all.Children.Add(output);
            var below = new DockPanel { Margin = new Thickness(0, 2, 4, 2) };
            var copy = Ui.Quietly("Copy Output", "Copy the output", () => Panel.Copy(run.Output.Text));
            below.Children.Add(copy);
            below.Children.Add(Ui.Quietly("Open Terminal Here", "Open a terminal in this folder", () => model.OpenTerminal(run.Folder)));
            var where = Ui.Text(Folders.Short(run.Folder), 11, Ui.Quiet);
            where.HorizontalAlignment = HorizontalAlignment.Right;
            below.Children.Add(where);
            all.Children.Add(below);
            grew = true;
        }
        shown[run.Id] = (state, time, output);
        return new Border { Child = all, CornerRadius = new CornerRadius(6), Margin = new Thickness(0, 3, 0, 0), Background = open ? Ui.Solid(255, 255, 255, 13) : Brushes.Transparent };
    }

    /// The times, and the output that came since: at most four times a second, and not at
    /// all while nobody sees it.
    void Tick()
    {
        if (!IsVisible) return;
        bool waits = false;
        foreach (var run in Box.Runs)
        {
            if (!shown.TryGetValue(run.Id, out var row)) continue;
            var took = run.State == RunState.Running ? DateTime.UtcNow - run.Started : run.Took;
            row.Time.Text = run.State switch { RunState.Running => run.IsStopping ? "Stopping…" : Words(took), RunState.Stopped => "Stopped", _ when run.Code == 0 => $"Done in {Words(took)}", _ => $"Exit {run.Code}" };
            if (!grew || row.Output is null) continue;
            // Some of it is selected, to be copied: new text waits that long.
            if (row.Output.SelectionLength > 0 && row.Output.IsKeyboardFocused) { waits = true; continue; }
            var text = Redact.Text(run.State == RunState.Running ? run.Output.Tail(LiveLines) : run.Output.Text).TrimEnd('\n');
            row.Output.Text = text.Length > 0 ? text : run.State == RunState.Running ? "No output yet" : "No output";
            row.Output.ScrollToEnd();
        }
        grew = waits;
    }

    static string Words(TimeSpan time) => time.TotalSeconds < 60 ? $"{Math.Max(1, (int)time.TotalSeconds)}s" : time.TotalMinutes < 60 ? $"{(int)time.TotalMinutes}m {time.Seconds}s" : $"{(int)time.TotalHours}h {time.Minutes}m";
}
