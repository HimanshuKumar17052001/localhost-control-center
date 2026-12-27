using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;

namespace Lcc.App;

/// Commands from the user's own PowerShell windows, and setting up the hook that reports
/// them. Nothing in a profile changes without a click on the card's button.
sealed partial class Panel
{
    readonly StackPanel commands = new();
    /// The card that shows what setting up or removing the hook changes; null while closed.
    string? hookCard;

    /// The menu's Set Up PowerShell Hook: opens the panel's card for it.
    public void ShowHookSetup()
    {
        hookCard = model.HookIsSetUp ? "remove" : "add";
        _ = model.ReadHook(true);
        Reveal("Commands");
    }

    void DrawCommands()
    {
        var list = model.Commands;
        var now = DateTime.Now;
        var hook = string.Join(';', model.Hook.Select(item => $"{item.Target.Path},{item.State.Status},{string.Join(' ', item.State.Lines)},{item.State.Problem},{item.Blocked}"));
        Draw(commands, $"{Folds}|{hookCard}|{model.ChecksHook}|{hook}|{model.CommandsProblem}|{model.HookReported:t}|{string.Join(';', list.Select(item => $"{item.Id},{Ago(item.FinishedAt, now)},{model.Settings.IsBookmarked(item.Command, item.Folder ?? Folders.Home)}"))}", () =>
            Section(commands, "Commands", list.Count > 0 ? list.Count.ToString() : null, () =>
            {
                if (model.CommandsProblem is { } problem) Plain(commands, "\uE7BA", problem);
                if (hookCard is not null) { commands.Children.Add(HookCard(hookCard)); return; }
                foreach (var item in list) commands.Children.Add(CommandRow(item, now));
                if (list.Count > 0)
                {
                    var clear = Ui.Quietly("Clear", "Clear the list of commands", model.ClearCommands);
                    (clear.HorizontalAlignment, clear.Margin) = (HorizontalAlignment.Right, new Thickness(0, 0, 8, 2));
                    commands.Children.Add(clear);
                }
                else if (model.HookIsSetUp)
                {
                    var remove = Ui.Quietly("Remove…", "Remove the PowerShell hook", () => { hookCard = "remove"; _ = model.ReadHook(false); Update(); });
                    commands.Children.Add(Ui.Row(Ui.Icon("\uE756"), 26, Ui.Text("No commands since the app started", 13, Ui.Quiet),
                        model.HookReported is { } at ? $"A PowerShell window reported at {at:t}" : "A new PowerShell window reports its long commands", remove));
                }
                else
                {
                    var setUp = Ui.Action("Set Up", "Set up the PowerShell hook", () => { hookCard = "add"; _ = model.ReadHook(true); Update(); }, "\uE710");
                    commands.Children.Add(Ui.Row(Ui.Icon("\uE756"), 26, Ui.Text("Toasts for long and failed commands"), "Typed in your PowerShell windows", setUp));
                }
            }));
    }

    UIElement CommandRow(CommandEvent item, DateTime now)
    {
        var display = Redact.OneLine(item.Command);
        bool failed = !item.Succeeded && !item.WasInterrupted;
        var dot = new Border { Width = 8, Height = 8, CornerRadius = new CornerRadius(4), Background = item.WasInterrupted ? Ui.Quiet : failed ? Ui.Red : Ui.Green };
        AutomationProperties.SetName(dot, item.WasInterrupted ? "Interrupted" : failed ? $"Failed, exit {item.ExitCode}" : "Done");
        var parts = new List<string>();
        if (item.WasInterrupted) parts.Add("interrupted");
        else if (failed) parts.Add($"exit {item.ExitCode}");
        parts.Add(Toasts.Words(TimeSpan.FromSeconds(item.Duration)));
        if (item.Folder is { } folder) parts.Add(Folders.Short(folder));
        if (item.Terminal is { } terminal) parts.Add(terminal);
        var folderOrHome = item.Folder ?? Folders.Home;
        bool saved = model.Settings.IsBookmarked(item.Command, folderOrHome);
        var actions = new List<UIElement>();
        // A command that may change a cluster is for copying: the context is checked in a terminal first.
        if (!item.ChangesCluster) actions.Add(Ui.IconButton("\uE72C", $"Run {display} again in a new terminal window", () => model.RerunCommand(item)));
        actions.Add(Ui.IconButton("\uE8C8", $"Copy {display}", () => Copy(item.Command)));
        actions.Add(Ui.IconButton(saved ? "\uE735" : "\uE734", saved ? $"Remove {display} from Bookmarks" : $"Save {display} to Bookmarks", () => model.ToggleBookmark(item.Command, folderOrHome), saved ? Ui.Blue : Ui.Quiet));
        var row = Ui.Row(dot, 26, Ui.Text(display, 12, mono: true), string.Join(" · ", parts), Ui.Text(Ago(item.FinishedAt, now), 11, Ui.Quiet), [.. actions]);
        row.ToolTip = Redact.Text(item.Command);
        AutomationProperties.SetName(row, $"{display}, {(item.WasInterrupted ? "interrupted" : failed ? $"failed, exit {item.ExitCode}" : "done")}");
        return row;
    }

    /// What adding or removing the hook changes, before anything does.
    UIElement HookCard(string mode)
    {
        var all = new StackPanel();
        void Words(string text, Brush? color = null, bool strong = false)
        {
            var words = Ui.Text(text, strong ? 12 : 11, color, strong: strong);
            (words.TextWrapping, words.TextTrimming, words.Margin) = (TextWrapping.Wrap, TextTrimming.None, new Thickness(0, 0, 0, 4));
            all.Children.Add(words);
        }
        bool adding = mode == "add";
        Words(adding ? "Toasts for commands in your PowerShell windows" : "Remove the PowerShell hook", strong: true);
        Words(adding
            ? "A command that runs 10 seconds or more, or fails after 2 seconds or more, shows a toast when it ends, and is listed here. The app adds this line at the end of each profile below, after saving a copy of it next to it:"
            : "The app takes this line out of each profile below, after saving a copy of it next to it:");
        var line = Ui.Field("The line for the profile");
        (line.Text, line.IsReadOnly, line.TextWrapping, line.FontSize, line.Margin) = (model.HookLine, true, TextWrapping.Wrap, 11, new Thickness(0, 0, 0, 6));
        all.Children.Add(line);
        if (model.ChecksHook) Words("Asking PowerShell which scripts it runs…", Ui.Quiet);
        foreach (var item in model.Hook)
        {
            var (state, color) = item.Blocked is { } blocked ? (blocked, Ui.Amber) : item.State.Status switch
            {
                ProfileStatus.Missing => ("will be made", Ui.Quiet),
                ProfileStatus.NotSetUp => ("the line goes at its end", Ui.Quiet),
                ProfileStatus.SetUp => (adding ? "has it already" : "the line comes out", Ui.Green),
                ProfileStatus.OtherLine => ($"{ProfileEditor.Describe(item.State.Lines)} mentions the hook but is not its line: Replace takes it out", Ui.Amber),
                _ => (item.State.Problem ?? "can't be changed", Ui.Amber),
            };
            Words($"{item.Target.Shell}: {Folders.Short(item.Target.Path)}, {state}.", color);
        }
        if (adding && model.Hook.Any(item => item.Blocked is not null))
            Words("To allow it there, you could run Set-ExecutionPolicy -Scope CurrentUser RemoteSigned in that shell yourself. The app never changes it.", Ui.Quiet);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(-4, 2, 0, 0) };
        bool others = model.Hook.Any(item => item.State.Status == ProfileStatus.OtherLine && item.Blocked is null);
        if (adding && !model.ChecksHook && model.Hook.Any(item => item.CanAdd) && !others)
            buttons.Children.Add(Ui.Action("Add the line", "Add the line", () => { hookCard = null; _ = model.AddHook(false); }, "\uE710", Ui.Green));
        if (adding && !model.ChecksHook && others)
            buttons.Children.Add(Ui.Action("Replace it", "Replace the other line with the hook's line", () => { hookCard = null; _ = model.AddHook(true); }, "\uE8AB", Ui.Amber));
        if (!adding && model.HookIsSetUp)
            buttons.Children.Add(Ui.Action("Remove the line", "Remove the line", () => { hookCard = null; _ = model.RemoveHook(); }, "\uE74D", Ui.Red));
        buttons.Children.Add(Ui.Quietly("Cancel", "Cancel", () => { hookCard = null; Update(); }));
        all.Children.Add(buttons);
        return new Border { Background = Ui.Hover, CornerRadius = new CornerRadius(8), Padding = new Thickness(10, 8, 10, 6), Margin = new Thickness(0, 2, 0, 4), Child = all };
    }

    static string Ago(DateTime at, DateTime now)
    {
        var time = now - at.ToLocalTime();
        return time.TotalMinutes < 1 ? "now" : time.TotalHours < 1 ? $"{(int)time.TotalMinutes} min ago" : time.TotalDays < 1 ? $"{(int)time.TotalHours} h ago" : at.ToLocalTime().ToString("d MMM");
    }
}
