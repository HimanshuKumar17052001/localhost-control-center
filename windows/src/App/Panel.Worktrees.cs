using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;

namespace Lcc.App;

/// The Worktrees section: the worktrees of the repositories commands ran in, a form for a
/// new one, and the question before one goes. Nothing changes without a click.
sealed partial class Panel
{
    /// Gives the window the keyboard, for the form's fields; set by the constructor.
    Action<bool> worktreeKeyboard = _ => { };
    /// The form, kept while it is open: a redraw must not take the typing away.
    Guid? formFor;
    Border? form;
    TextBox? branchField, folderField;
    TextBlock? branchHint, formProblem, startWords;
    StackPanel? startList;
    CheckBox? copyBox, branchBox;
    string start = "";
    bool typedFolder, settingFolder, creating, choosingRepo;

    /// Words wait in the form's fields: the panel stays open meanwhile.
    public bool IsTypingWorktree => form is not null && model.WorktreeForm is not null && (branchField!.IsKeyboardFocused || folderField!.IsKeyboardFocused);

    void DrawWorktrees()
    {
        var items = model.Repos.SelectMany(repo => repo.Worktrees.Where(item => !item.IsBare && !item.IsGone).Select(item => (Repo: repo, Item: item))).ToList();
        int gone = model.Repos.Sum(repo => repo.Worktrees.Count(item => item.IsGone));
        var (draft, asked, notice, busy) = (model.WorktreeForm, model.RemovalAsked, model.WorktreeNotice, model.WorktreeBusy);
        bool shown = items.Count > 0 || gone > 0 || draft is not null || asked is not null || notice is not null || busy is not null;
        worktrees.Visibility = shown ? Visibility.Visible : Visibility.Collapsed;
        if (!shown) { formFor = null; form = null; return; }
        // While the form is open nothing else is drawn again: the user is typing in it.
        var rows = draft is not null ? $"form {draft.Token}" : $"{busy}|{choosingRepo}|{model.EditorList.Count}|{string.Join(';', items.Select(entry => $"{entry.Item.Path},{entry.Item.Branch},{entry.Item.Changed},{entry.Item.MergedInto},{entry.Item.LockReason is not null}:{entry.Item.LockReason}"))}|{gone}";
        Draw(worktrees, $"{Folds}|{asking}|{notice}|{asked?.Removal.Worktree.Path}|{rows}", () =>
        {
            Section(worktrees, "Worktrees", items.Count == 0 ? null : items.Count.ToString(), () =>
            {
                if (notice is { } said) worktrees.Children.Add(WorktreeNote(said.Text, said.Problem));
                if (draft is not null) worktrees.Children.Add(Form(draft));
                else if (busy is not null) worktrees.Children.Add(Ui.Row(Ui.Icon("\uE895", Ui.Quiet, 12), 26, Ui.Text(busy, 13, Ui.Quiet), null, null));
                if (choosingRepo && draft is null) foreach (var repo in model.Repos)
                    {
                        var choice = Ui.Button(Ui.Text($"New worktree in {repo.Name}", 12), $"New worktree in {repo.Name}", () => { choosingRepo = false; model.StartWorktree(repo.CommonFolder); });
                        (choice.HorizontalContentAlignment, choice.Margin) = (HorizontalAlignment.Left, new Thickness(8, 0, 8, 0));
                        worktrees.Children.Add(choice);
                    }
                if (asked is not null) worktrees.Children.Add(Question(asked));
                foreach (var (repo, item) in items) worktrees.Children.Add(WorktreeRow(repo, item, model.Repos.Count > 1));
                if (gone > 0) worktrees.Children.Add(GoneRow(gone));
            });
            // A + at the end of the header, for a new one.
            if (worktrees.Children.Count > 1 && worktrees.Children[1] is UIElement header)
            {
                worktrees.Children.RemoveAt(1);
                var line = new Grid();
                line.Children.Add(header);
                var add = Ui.IconButton("\uE710", "New worktree", NewClicked);
                (add.HorizontalAlignment, add.VerticalAlignment, add.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Bottom, new Thickness(0, 0, 4, 0));
                add.IsEnabled = model.WorktreeBusy is null;
                line.Children.Add(add);
                worktrees.Children.Insert(1, line);
            }
        });
    }

    /// One repository: its form opens at once. More: they are listed to choose from.
    void NewClicked()
    {
        if (model.Repos.Count == 1) model.StartWorktree(model.Repos[0].CommonFolder);
        else if (model.Repos.Count == 0) model.StartWorktreeHere();
        else { choosingRepo = !choosingRepo; Update(); }
    }

    UIElement WorktreeRow(Repo repo, Worktree item, bool manyRepos)
    {
        var title = new StackPanel { Orientation = Orientation.Horizontal };
        title.Children.Add(Ui.Text(item.Title));
        if (item.MergedInto is { } into) title.Children.Add(Ui.Badge("Merged", Ui.Green, $"Its commits are in {into}"));
        if (item.LockReason is { } reason) title.Children.Add(Ui.Badge("Locked", Ui.Quiet, reason.Length == 0 ? "Kept from every cleanup until you unlock it" : $"Locked: {reason}"));
        var changes = item.Changed is { } count ? Ui.Text(count == 0 ? "clean" : $"{count} changed", 11, count == 0 ? Ui.Quiet : Ui.Amber) : null;
        bool free = model.WorktreeBusy is null && model.WorktreeForm is null;
        var actions = new List<UIElement>
        {
            Ui.IconButton("\uE768", $"Run commands in {item.Title}", () => run.Open(null, item.Path), Ui.Green),
            Ui.IconButton("\uE756", $"Open a terminal in {item.Title}", () => model.OpenTerminal(item.Path)),
        };
        // The first editor installed, else Explorer.
        actions.Add(model.EditorList is [var editor, ..]
            ? Ui.IconButton("\uE8A7", $"Open {item.Title} in {editor.Name}", () => model.OpenWorktree(item.Path, editor.Program))
            : Ui.IconButton("\uE838", $"Show {item.Title} in Explorer", () => model.OpenWorktree(item.Path, null)));
        if (!item.IsMain && free)
        {
            actions.Add(item.LockReason is null
                ? Ui.IconButton("\uE72E", $"Lock {item.Title}: keep it from every cleanup", () => model.SetLocked(repo, item, true))
                : Ui.IconButton("\uE785", $"Unlock {item.Title}", () => model.SetLocked(repo, item, false)));
            actions.Add(Ui.IconButton("\uE74D", $"Remove {item.Title}", () => model.AskToRemove(repo, item), Ui.Red));
        }
        var place = item.IsMain ? repo.Name : manyRepos ? $"{repo.Name} · {FolderName(item.Path)}" : FolderName(item.Path);
        var row = Ui.Row(Ui.Icon(item.IsMain ? "\uE80F" : "\uE8B7", Ui.Quiet, 12), 26, title, place, changes, [.. actions]);
        row.ToolTip = Folders.Short(item.Path);
        return row;
    }

    /// Folders deleted by hand, which git still lists: forgotten in two clicks.
    UIElement GoneRow(int gone)
    {
        var words = gone == 1 ? "1 folder is gone" : $"{gone} folders are gone";
        var action = asking == "worktrees gone"
            ? Ui.Action($"Forget {gone}?", "Clean up now: git forgets them. No file and no branch is deleted.", () => { if (Confirmed) { asking = null; model.ForgetGoneWorktrees(); } }, "\uE74D", Ui.Amber)
            : Ui.Action("Clean Up", "Clean up: have git forget them. No file and no branch is deleted.", () => Ask("worktrees gone"));
        action.IsEnabled = model.WorktreeBusy is null;
        return Ui.Row(Ui.Icon("\uE897", Ui.Quiet, 12), 26, Ui.Text(words), gone == 1 ? "Git still lists its worktree" : "Git still lists their worktrees", action);
    }

    UIElement WorktreeNote(string text, bool problem)
    {
        var line = new DockPanel { Margin = new Thickness(10, 6, 4, 6) };
        var close = Ui.IconButton("\uE711", "Dismiss", () => { model.WorktreeNotice = null; Update(); });
        DockPanel.SetDock(close, Dock.Right);
        line.Children.Add(close);
        var words = Ui.Text(text, 11);
        (words.TextWrapping, words.TextTrimming) = (TextWrapping.Wrap, TextTrimming.None);
        line.Children.Add(words);
        return new Border { Background = problem ? Ui.Solid(0xFF, 0x8F, 0x87, 41) : Ui.Solid(0x8C, 0xC7, 0xFF, 36), CornerRadius = new CornerRadius(8), Margin = new Thickness(0, 4, 0, 4), Child = line };
    }

    /// "Remove the worktree feat/login?", with what goes and what stays.
    UIElement Question(RemovalAsked asked)
    {
        var removal = asked.Removal;
        var name = removal.Worktree.Title;
        var all = new StackPanel();
        all.Children.Add(Ui.Text($"Remove the worktree {name}?", 12, strong: true));
        var words = Ui.Text(removal.Explanation(), 11);
        (words.TextWrapping, words.TextTrimming, words.Margin) = (TextWrapping.Wrap, TextTrimming.None, new Thickness(0, 4, 0, 4));
        all.Children.Add(words);
        // Offered only when nothing on the branch is missing from main, and never ticked.
        branchBox = null;
        if (removal.Worktree.Branch is { } branch && removal.MergedInto is { } main)
        {
            branchBox = new CheckBox { Content = Ui.Text($"Also delete the branch {branch}: {main} has all its changes", 11), Foreground = Ui.Ink, IsChecked = false, Margin = new Thickness(0, 0, 0, 4) };
            AutomationProperties.SetName(branchBox, $"Also delete the branch {branch}");
            all.Children.Add(branchBox);
        }
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        buttons.Children.Add(Ui.Quietly("Cancel", "Cancel: keep it", model.CancelRemoval));
        var remove = Ui.Action("Move to Recycle Bin", $"Remove {name} now", () =>
        {
            // The second half of a double-click on the trash does not count.
            if ((DateTime.UtcNow - asked.Shown).TotalMilliseconds > System.Windows.Forms.SystemInformation.DoubleClickTime + 100) model.RemoveWorktree(branchBox?.IsChecked == true);
        }, "\uE74D", Ui.Red);
        remove.Margin = new Thickness(6, 0, 0, 0);
        buttons.Children.Add(remove);
        all.Children.Add(buttons);
        return new Border { Background = Ui.Solid(0xFF, 0xBD, 0x52, 30), CornerRadius = new CornerRadius(8), Padding = new Thickness(10, 8, 10, 8), Margin = new Thickness(0, 4, 0, 4), Child = all };
    }

    // The form

    /// A branch, where it starts and the folder it goes in. Enter makes it, Esc cancels. A
    /// branch that is there already is checked out as it is.
    UIElement Form(WorktreeDraft draft)
    {
        if (formFor == draft.Token && form is not null) return form;
        formFor = draft.Token;
        (start, typedFolder, creating) = (draft.Start, false, false);
        var all = new StackPanel();
        var top = new DockPanel { Margin = new Thickness(0, 0, 0, 4) };
        startWords = Ui.Text("", 11, Ui.Quiet);
        var face = new StackPanel { Orientation = Orientation.Horizontal };
        face.Children.Add(startWords);
        face.Children.Add(new TextBlock { Text = "\uE70D", FontFamily = Ui.Icons, FontSize = 8, Foreground = Ui.Quiet, Margin = new Thickness(4, 1, 0, 0), VerticalAlignment = VerticalAlignment.Center });
        var choose = Ui.Button(face, "Start from: choose a branch", () => { if (startList is not null) startList.Visibility = startList.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible; });
        choose.IsEnabled = draft.Branches.Count > 0;
        DockPanel.SetDock(choose, Dock.Right);
        top.Children.Add(choose);
        top.Children.Add(Ui.Text($"New worktree in {draft.Repo.Name}", 12, strong: true));
        all.Children.Add(top);

        startList = new StackPanel { Visibility = Visibility.Collapsed, Margin = new Thickness(0, 0, 0, 4) };
        foreach (var name in draft.Branches)
        {
            var pick = Ui.Button(Ui.Text(name, 11), $"Start from {name}", () => { start = name; startList!.Visibility = Visibility.Collapsed; Typed(draft); });
            pick.HorizontalContentAlignment = HorizontalAlignment.Left;
            startList.Children.Add(pick);
        }
        all.Children.Add(startList);

        branchField = Ui.Field("Branch name");
        branchHint = Ui.Text("Branch, such as feat/login", 12, Ui.Quiet, mono: true);
        (branchHint.Margin, branchHint.IsHitTestVisible, branchHint.VerticalAlignment) = (new Thickness(11, 0, 0, 0), false, VerticalAlignment.Center);
        var branchLine = new Grid { Margin = new Thickness(0, 0, 0, 4) };
        branchLine.Children.Add(branchField);
        branchLine.Children.Add(branchHint);
        all.Children.Add(branchLine);
        folderField = Ui.Field("Folder");
        folderField.ToolTip = "Where its files go. It follows the branch name until you type here.";
        all.Children.Add(folderField);

        copyBox = null;
        if (draft.Files.Count > 0)
        {
            var files = draft.Files.Count > 2 ? $"{draft.Files[0]}, {draft.Files[1]} and {draft.Files.Count - 2} more" : string.Join(" and ", draft.Files);
            copyBox = new CheckBox { Content = Ui.Text($"Copy {files}", 11), Foreground = Ui.Ink, IsChecked = true, Margin = new Thickness(0, 6, 0, 0), ToolTip = $"Git ignores these, so a new worktree starts without them: {string.Join(", ", draft.Files)}" };
            AutomationProperties.SetName(copyBox, $"Copy {files}");
            all.Children.Add(copyBox);
        }

        var bottom = new DockPanel { Margin = new Thickness(0, 6, 0, 0) };
        var create = Ui.Action("Create", "Create the worktree", () => Create(draft), "\uE73E", Ui.Blue);
        DockPanel.SetDock(create, Dock.Right);
        var cancel = Ui.Quietly("Cancel", "Cancel the new worktree", Cancel);
        DockPanel.SetDock(cancel, Dock.Right);
        bottom.Children.Add(create);
        bottom.Children.Add(cancel);
        formProblem = Ui.Text("", 11, Ui.Red);
        (formProblem.TextWrapping, formProblem.TextTrimming) = (TextWrapping.Wrap, TextTrimming.None);
        AutomationProperties.SetLiveSetting(formProblem, AutomationLiveSetting.Polite);
        bottom.Children.Add(formProblem);
        all.Children.Add(bottom);

        foreach (var field in (TextBox[])[branchField, folderField])
            field.PreviewKeyDown += (_, e) =>
            {
                if (e.Key == Key.Return) { Create(draft); e.Handled = true; }
                else if (e.Key == Key.Escape) { Cancel(); e.Handled = true; }
            };
        branchField.TextChanged += (_, _) => Typed(draft);
        folderField.TextChanged += (_, _) => { if (!settingFolder) typedFolder = folderField.Text.Length > 0; };
        form = new Border { Background = Ui.Hover, CornerRadius = new CornerRadius(8), Padding = new Thickness(8), Margin = new Thickness(0, 4, 0, 4), Child = all };
        AutomationProperties.SetName(form, "New worktree form");
        // A click in it asks for the keyboard, as in the run box.
        form.PreviewMouseLeftButtonDown += (_, _) => { if (!IsTypingWorktree) worktreeKeyboard(true); };
        Typed(draft);
        worktreeKeyboard(true);
        Dispatcher.BeginInvoke(() => { if (branchField is not null) System.Windows.Input.Keyboard.Focus(branchField); }, DispatcherPriority.Input);
        return form;
    }

    /// The folder follows the branch name, and the start says whether the branch is there.
    void Typed(WorktreeDraft draft)
    {
        if (branchField is null || folderField is null) return;
        var branch = branchField.Text.Trim();
        branchHint!.Visibility = branchField.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        bool exists = draft.Branches.Contains(branch);
        startWords!.Text = exists ? "Existing branch" : $"From {(start.Length == 40 ? start[..7] : start)}";
        formProblem!.Text = "";
        if (typedFolder) return;
        settingFolder = true;
        folderField.Text = branch.Length == 0 ? "" : Folders.Short(NewWorktree.Folder(branch, draft.Repo));
        settingFolder = false;
    }

    async void Create(WorktreeDraft draft)
    {
        if (creating || branchField is null || folderField is null) return;
        creating = true;
        formProblem!.Text = $"Creating {branchField.Text.Trim()}…";
        formProblem.Foreground = Ui.Quiet;
        foreach (var field in (TextBox[])[branchField, folderField]) field.IsReadOnly = true;
        var problem = await model.CreateWorktree(branchField.Text, folderField.Text, start, copyBox?.IsChecked == true);
        creating = false;
        if (problem is null) { Done(); return; }
        foreach (var field in (TextBox[])[branchField, folderField]) field.IsReadOnly = false;
        (formProblem.Text, formProblem.Foreground) = (problem, Ui.Red);
        System.Windows.Input.Keyboard.Focus(branchField);
    }

    void Cancel()
    {
        if (creating) return;
        model.CancelWorktree();
        Done();
    }

    /// The form went: the keyboard goes back, unless the run box has a use for it.
    void Done()
    {
        (form, formFor) = (null, null);
        if (!run.IsOpen) worktreeKeyboard(false);
    }
}
