namespace Lcc.App;

/// The form for a new worktree, open for one repository: the branches it can start from,
/// and the ignored files (`.env`) it would be without.
sealed record WorktreeDraft(Repo Repo, string Start, List<string> Branches, List<string> Files)
{
    public Guid Token { get; } = Guid.NewGuid();
}

/// A worktree that passed the checks, and waits for the second click.
sealed record RemovalAsked(Repo Repo, Removal Removal, DateTime Shown);

/// Making, removing and locking worktrees. Nothing changes without a click, one change
/// runs at a time, and git is asked off the window's thread.
sealed partial class Model
{
    List<(string Name, string Program)>? editors;

    public WorktreeDraft? WorktreeForm { get; private set; }
    public RemovalAsked? RemovalAsked { get; private set; }
    /// What the last worktree change said; `Problem` when it went wrong.
    public (string Text, bool Problem)? WorktreeNotice { get; set; }
    /// "Creating feat/login…": one change at a time.
    public string? WorktreeBusy { get; private set; }
    /// VS Code and Cursor, where they are installed.
    /// Found off the window's thread, once: a folder of the PATH on a network drive that is
    /// gone answers only after a long while.
    public List<(string Name, string Program)> EditorList
    {
        get
        {
            if (editors is null && !findsEditors)
            {
                findsEditors = true;
                Task.Run(() => Editors.Find()).ContinueWith(found => dispatcher.BeginInvoke(() => { editors = found.IsCompletedSuccessfully ? found.Result : []; Changed?.Invoke(); }), TaskScheduler.Default);
            }
            return editors ?? [];
        }
    }
    bool findsEditors;

    /// The panel closed: a question or a form left open there would wait unseen, and keep
    /// the app from updating itself.
    void PanelClosed()
    {
        if (RemovalAsked is null && WorktreeForm is null) return;
        (RemovalAsked, WorktreeForm) = (null, null);
        Changed?.Invoke();
    }

    /// Opens the form for a repository; `start` is the branch it begins at, or else the one
    /// its own folder is on.
    public async void StartWorktree(string commonFolder, string? start = null)
    {
        if (WorktreeBusy is not null) return;
        (WorktreeNotice, RemovalAsked) = (null, null);
        // A folded section would hide the form.
        if (Settings.Value.Folded.Remove("Worktrees")) Settings.Save();
        try
        {
            var draft = await Task.Run(() =>
            {
                if (Worktrees.Read(commonFolder, false) is not { } repo) return null;
                var main = repo.Worktrees.FirstOrDefault(item => item.IsMain && !item.IsBare);
                var source = (main ?? repo.Worktrees.FirstOrDefault(item => !item.IsBare && !item.IsGone))?.Path;
                return new WorktreeDraft(repo, start ?? main?.Branch ?? main?.Head ?? "HEAD", NewWorktree.Branches(commonFolder), source is null ? [] : WorktreeFiles.ToCopy(source));
            });
            if (draft is null) WorktreeNotice = ("Git could not read this repository.", true);
            WorktreeForm = draft;
        }
        // Only something more to show: the panel must not fail for it.
        catch (Exception error) { WorktreeNotice = ($"Git could not read this repository: {error.Message}", true); }
        Changed?.Invoke();
    }

    /// For the menu: a new worktree of the repository the run box is in, also its first.
    public async void StartWorktreeHere()
    {
        var folder = RunBox.Folder;
        if (await Task.Run(() => Worktrees.CommonFolder(folder)) is { } common) { StartWorktree(common); return; }
        WorktreeNotice = ($"{Folders.Short(folder)} is in no git repository. Go to one in the run box first (cd), then try again.", true);
        Changed?.Invoke();
    }

    public void CancelWorktree()
    {
        if (WorktreeForm is null) return;
        WorktreeForm = null;
        Changed?.Invoke();
    }

    /// Returns why it was not made, in git's own words where they are git's; the form stays
    /// open with it. On success the form goes and the list has the new worktree.
    public async Task<string?> CreateWorktree(string branch, string typedFolder, string start, bool copyFiles)
    {
        if (WorktreeForm is not { } draft) return null;
        branch = branch.Trim();
        if (NewWorktree.Problem(branch) is { } problem) return problem;
        var typed = typedFolder.Trim();
        if (typed.Length == 0) return "Type a folder.";
        var folder = typed == "~" || typed.StartsWith(@"~\", StringComparison.Ordinal) || typed.StartsWith("~/", StringComparison.Ordinal) ? Folders.Resolve(typed, Folders.Home) : typed;
        if (folder is null || !System.IO.Path.IsPathFullyQualified(folder)) return @"Type a full folder path, such as ~\code\shop-feat.";
        folder = System.IO.Path.GetFullPath(folder).TrimEnd('\\');
        if (WorktreeBusy is not null) return "Another change is still running.";
        WorktreeBusy = $"Creating {branch}…";
        try
        {
            var (made, missed) = await Task.Run(() =>
            {
                if (NewWorktree.Create(branch, folder, start, draft.Repo.CommonFolder) is { } failed) return (failed, new List<string>());
                var source = draft.Repo.Worktrees.FirstOrDefault(item => item.IsMain && !item.IsBare)?.Path;
                return ((string?)null, copyFiles && source is not null && draft.Files.Count > 0 ? WorktreeFiles.Copy(draft.Files, source, folder) : []);
            });
            if (made is not null) return made;
            WorktreeForm = null;
            var place = $"Created {branch} in {Folders.Short(folder)}";
            WorktreeNotice = missed.Count == 0 ? ($"{place}.", false) : ($"{place}, but could not copy {string.Join(", ", missed)}.", true);
        }
        catch (Exception error) { return error.Message; }
        finally { WorktreeBusy = null; }
        // Its repository is remembered, should it have been its first worktree.
        NoteRepo(folder);
        await ReadReposAfterChange();
        Changed?.Invoke();
        return null;
    }

    /// Agents the app knows to work in the folder, and their processes; the check finds
    /// other programs itself.
    (List<string> Names, IReadOnlySet<int> Pids) RunningIn(string path)
    {
        var agents = AgentList.Where(agent => agent.Folder is { } at && (at.Equals(path, StringComparison.OrdinalIgnoreCase) || at.StartsWith(path + "\\", StringComparison.OrdinalIgnoreCase))).ToList();
        return (agents.Select(agent => agent.Name).Distinct().ToList(), agents.Select(agent => agent.Pid).ToHashSet());
    }

    /// Checks the worktree, and asks when nothing keeps it. Says why when a rule does.
    public async void AskToRemove(Repo repo, Worktree worktree)
    {
        if (WorktreeBusy is not null) return;
        (WorktreeNotice, RemovalAsked, WorktreeForm) = (null, null, null);
        WorktreeBusy = $"Checking {worktree.Title}…";
        Changed?.Invoke();
        var running = RunningIn(worktree.Path);
        try
        {
            var (removal, problem) = await Task.Run(() => WorktreeRemoval.Check(worktree.Path, repo.CommonFolder, running.Names, running.Pids));
            if (removal is null) WorktreeNotice = ($"Not removed: {problem}", true);
            else if (removal.Refusal is { } refusal) WorktreeNotice = (refusal, false);
            else RemovalAsked = new RemovalAsked(repo, removal, DateTime.UtcNow);
        }
        catch (Exception error) { WorktreeNotice = ($"Not removed: {error.Message}", true); }
        finally { WorktreeBusy = null; }
        Changed?.Invoke();
    }

    public void CancelRemoval()
    {
        if (RemovalAsked is null) return;
        RemovalAsked = null;
        Changed?.Invoke();
    }

    /// The second click: checked once more, since the question may have waited a while,
    /// then the folder goes to the Recycle Bin.
    public async void RemoveWorktree(bool deleteBranch)
    {
        if (RemovalAsked is not { } asked || WorktreeBusy is not null) return;
        RemovalAsked = null;
        var worktree = asked.Removal.Worktree;
        WorktreeBusy = $"Removing {worktree.Title}…";
        Changed?.Invoke();
        var running = RunningIn(worktree.Path);
        try
        {
            var (problem, deleted) = await Task.Run(() => (WorktreeRemoval.Remove(worktree.Path, asked.Repo.CommonFolder, running.Names, deleteBranch, WorktreeRemoval.Recycle, out var commit, running.Pids), commit));
            if (problem is not null) WorktreeNotice = ($"Not removed: {problem}", true);
            else
            {
                var kept = deleted is { } commit ? $" Deleted its branch too (it was at {commit[..Math.Min(7, commit.Length)]})." : worktree.Branch is null ? "" : " The branch is still there.";
                WorktreeNotice = (worktree.IsGone ? $"Git forgot {worktree.Title}.{kept}" : $"Moved {worktree.Title} to the Recycle Bin.{kept}", false);
            }
        }
        catch (Exception error) { WorktreeNotice = ($"Not removed: {error.Message}", true); }
        finally { WorktreeBusy = null; }
        await ReadReposAfterChange();
        Changed?.Invoke();
    }

    /// Lock keeps a worktree from every cleanup, git's own included, until Unlock.
    public async void SetLocked(Repo repo, Worktree worktree, bool locked)
    {
        if (WorktreeBusy is not null) return;
        WorktreeNotice = null;
        try
        {
            if (await Task.Run(() => WorktreeRemoval.SetLocked(locked, worktree.Path, repo.CommonFolder)) is { } problem)
                WorktreeNotice = ($"Not {(locked ? "locked" : "unlocked")}: {problem}", true);
            else
            {
                // Shown at once: a read of the list that is under way may take a while.
                Repos = Repos.Select(item => item.CommonFolder != repo.CommonFolder ? item : item with { Worktrees = item.Worktrees.Select(tree => tree.Path == worktree.Path ? tree with { LockReason = locked ? "" : null } : tree).ToList() }).ToList();
                Changed?.Invoke();
            }
        }
        catch (Exception error) { WorktreeNotice = ($"Not {(locked ? "locked" : "unlocked")}: {error.Message}", true); }
        await ReadReposAfterChange();
        Changed?.Invoke();
    }

    /// Clean Up: git forgets the worktrees whose folders are gone. No file and no branch
    /// is deleted.
    public async void ForgetGoneWorktrees()
    {
        if (WorktreeBusy is not null) return;
        var folders = Repos.Where(repo => repo.Worktrees.Any(item => item.IsGone)).Select(repo => repo.CommonFolder).ToList();
        if (folders.Count == 0) return;
        WorktreeNotice = null;
        WorktreeBusy = "Cleaning up…";
        Changed?.Invoke();
        try
        {
            var counts = await Task.Run(() => folders.Select(WorktreeRemoval.ForgetGone).ToList());
            var (forgotten, kept) = (counts.Sum(item => item.Forgotten), counts.Sum(item => item.Kept));
            var stays = kept == 0 ? "" : $" Kept {kept}: locked, unfinished, on a drive that isn't there, or with commits on no branch.";
            WorktreeNotice = ($"Git forgot {forgotten} {(forgotten == 1 ? "worktree" : "worktrees")}.{stays}", false);
        }
        catch (Exception error) { WorktreeNotice = ($"Not cleaned up: {error.Message}", true); }
        finally { WorktreeBusy = null; }
        await ReadReposAfterChange();
        Changed?.Invoke();
    }

    /// In VS Code or Cursor, or in Explorer when `program` is null.
    public void OpenWorktree(string path, string? program)
    {
        if (Editors.Open(path, program) is not { } problem) return;
        WorktreeNotice = (problem, true);
        Changed?.Invoke();
    }

    /// The list right after a change, even when a read is under way.
    async Task ReadReposAfterChange()
    {
        // A read that started before the change would show what was there before it.
        for (int i = 0; readsRepos && i < 600; i++) await Task.Delay(50);
        foreach (var repo in Repos) slow.TryRemove(repo.CommonFolder, out _);
        await ReadRepos(true);
    }
}
