using System.Runtime.InteropServices;

namespace Lcc;

/// Whether a branch's work is already in the repository's main branch, as the Mac app
/// works it out (WorktreeMerge.swift): the question before a worktree or its branch goes.
///
/// A branch merged with a merge commit is an ancestor of main. One that GitHub squashed is
/// not, but its files are the same there. If main has changed them since, merging the
/// branch again would still change nothing: `thorough` checks that by doing the merge on
/// the side, without touching any file, index or branch. That takes seconds in a big
/// repository, so it is asked for only when something is about to be removed.
public sealed class MergeCheck
{
    /// A branch that changed more files than this is not compared file by file: it did not
    /// start from that main branch, or not lately.
    public const int MaxFiles = 1000;

    readonly Func<string, string[], string?> git;

    public string CommonFolder { get; }
    /// The branches work is merged into, the remote's first: merged into any counts.
    public List<(string Name, string Commit)> Targets { get; }
    /// A git call took too long: what it says may be short of the answer.
    public bool WasSlow { get; private set; }

    /// `git` answers with git's output, or null when git failed or took too long.
    public MergeCheck(string commonFolder, Func<string, string[], string?>? git = null)
    {
        CommonFolder = commonFolder;
        this.git = git ?? ((folder, arguments) =>
        {
            var result = Worktrees.Exec(folder, arguments, 10_000);
            WasSlow |= result.TimedOut;
            return result.Ok ? result.Output : null;
        });
        Targets = Worktrees.MainBranches(commonFolder, this.git);
    }

    /// The main branches themselves are never "merged".
    public bool IsMain(string branch) => Targets.Any(target => target.Name == branch || target.Name == "origin/" + branch);

    /// Where the commit's changes already are ("main", "origin/main"), or null. Blocking.
    public string? Merged(string commit, bool thorough)
    {
        foreach (var target in Targets) if (IsAncestor(commit, target.Commit)) return target.Name;
        foreach (var target in Targets)
        {
            if (ChangedFiles(commit, target.Commit) is not { } files) continue;
            // Nothing but an empty commit, or the same files in both.
            if (files.Count == 0 || IsSame(files, commit, target.Commit)) return target.Name;
            if (thorough && AddsNothing(commit, target.Commit)) return target.Name;
        }
        return null;
    }

    bool IsAncestor(string commit, string target) => git(CommonFolder, ["rev-list", "--max-count=1", commit, "--not", target]) is { } missing && missing.Trim().Length == 0;

    /// The files the branch changed since it left `target`; null when there are too many.
    List<string>? ChangedFiles(string commit, string target)
    {
        if (git(CommonFolder, ["merge-base", target, commit])?.Trim() is not { Length: > 0 } fork) return null;
        if (git(CommonFolder, ["diff", "--name-only", "--no-renames", "--no-ext-diff", "-z", fork, commit]) is not { } output) return null;
        var files = output.Split('\0', StringSplitOptions.RemoveEmptyEntries).ToList();
        return files.Count > MaxFiles ? null : files;
    }

    /// `diff --quiet` ends with 1, a failure here, when they differ. In parts: a Windows
    /// command line holds about 32,000 characters.
    bool IsSame(List<string> files, string commit, string target)
    {
        for (int from = 0; from < files.Count;)
        {
            var part = new List<string>();
            for (int length = 0; from < files.Count && (part.Count == 0 || length + files[from].Length < 20_000); from++)
            {
                part.Add(files[from]);
                length += files[from].Length + 3;
            }
            if (git(CommonFolder, ["--literal-pathspecs", "diff", "--quiet", "--no-ext-diff", commit, target, "--", .. part]) is null) return false;
        }
        return true;
    }

    /// Merges the two with a scratch folder for git's objects, so the repository gets none.
    bool AddsNothing(string commit, string target)
    {
        var scratch = Path.Combine(Path.GetTempPath(), "lcc-merge-" + Guid.NewGuid().ToString("N"));
        try
        {
            Directory.CreateDirectory(scratch);
            var aside = new Dictionary<string, string> { ["GIT_OBJECT_DIRECTORY"] = scratch, ["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = Path.Combine(CommonFolder, "objects") };
            var merged = Worktrees.Exec(CommonFolder, ["-c", "merge.renames=false", "merge-tree", "--write-tree", "--no-messages", target, commit], 15_000, aside);
            WasSlow |= merged.TimedOut;
            return merged.Ok && git(CommonFolder, ["rev-parse", target + "^{tree}"])?.Trim() is { Length: > 0 } tree && merged.Output!.Trim() == tree;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return false; }
        finally { try { Directory.Delete(scratch, true); } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { } }
    }
}

/// Making a worktree, as the Mac app does (NewWorktree.swift): which folder it goes in,
/// and the git command for it.
public static class NewWorktree
{
    /// Where the worktree for `branch` goes unless the user types another folder: beside
    /// the repository's other worktrees, named the way they are, or else beside the
    /// repository as "shop-feat-login".
    public static string Folder(string branch, Repo repo)
    {
        var slug = Slug(branch);
        var name = repo.Name;
        // shop\.git and shop\.bare belong to the folder shop; shop.git is its own.
        var main = Path.GetFileName(repo.CommonFolder).StartsWith('.') ? Path.GetDirectoryName(repo.CommonFolder) ?? repo.CommonFolder : repo.CommonFolder;
        var beside = Path.GetDirectoryName(main) ?? main;
        // Agents make their own worktrees inside the repository (.claude\worktrees).
        var others = repo.Worktrees.Where(item => !item.IsMain && !item.IsBare && !item.IsGone && !IsAgents(item.Path)).ToList();
        if (others.LastOrDefault() is { } sibling && Path.GetDirectoryName(sibling.Path) is { } parent)
        {
            bool named = Path.GetFileName(sibling.Path).StartsWith(name + "-", StringComparison.OrdinalIgnoreCase);
            if (named || !parent.Equals(beside, StringComparison.OrdinalIgnoreCase)) return Path.Combine(parent, named ? $"{name}-{slug}" : slug);
        }
        return Path.Combine(beside, $"{name}-{slug}");
    }

    static bool IsAgents(string path) => ((string[])[".claude", ".codex", ".cursor"]).Any(folder => path.Contains(Path.DirectorySeparatorChar + folder + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase));

    /// "feat/Login page" becomes "feat-Login-page".
    public static string Slug(string branch)
    {
        var text = new string(branch.Select(letter => char.IsLetterOrDigit(letter) || letter is '.' or '_' ? letter : '-').ToArray());
        return string.Join('-', text.Split('-', StringSplitOptions.RemoveEmptyEntries));
    }

    /// What is wrong with the branch name before git is asked; null when nothing is.
    public static string? Problem(string branch) =>
        branch.Length == 0 ? "Type a branch name." : branch.StartsWith('-') ? "A branch name can't start with a dash." : branch.Any(char.IsWhiteSpace) ? "A branch name can't have spaces." : null;

    /// `git worktree add` for the branch: an existing one is checked out, one that only a
    /// remote has is tracked, and a new one starts at `start` with no upstream.
    public static List<string> Arguments(string branch, string folder, string start, bool local, string? remote) =>
        local ? ["worktree", "add", "--", folder, branch]
        : remote is not null ? ["worktree", "add", "--track", "-b", branch, "--", folder, remote]
        : ["worktree", "add", "--no-track", "-b", branch, "--", folder, start];

    /// Makes the worktree; returns what went wrong, null when it was made. Blocking: a big
    /// checkout takes a while.
    public static string? Create(string branch, string folder, string start, string commonFolder)
    {
        if (Problem(branch) is { } problem) return problem;
        if (!Path.IsPathFullyQualified(folder)) return @"Type a full folder path, such as ~\code\shop-feat.";
        if (Directory.Exists(folder) || File.Exists(folder)) return $"{Folders.Short(folder)} already exists. Pick another folder.";
        if (!Worktrees.Exec(commonFolder, ["check-ref-format", "--branch", branch]).Ok) return $"Git does not allow the branch name {branch}.";
        var listed = Worktrees.Exec(commonFolder, ["for-each-ref", "--format=%(refname)", $"refs/heads/{branch}", $"refs/remotes/*/{branch}"]);
        if (!listed.Ok) return listed.Problem;
        var refs = listed.Output!.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToList();
        var remotes = refs.Where(item => item.StartsWith("refs/remotes/", StringComparison.Ordinal)).ToList();
        var made = Worktrees.Exec(commonFolder, [.. Arguments(branch, folder, start, refs.Contains($"refs/heads/{branch}"), remotes.Count == 1 ? remotes[0]["refs/remotes/".Length..] : null)], 600_000, mayFetch: true);
        return made.Ok ? null : made.Problem;
    }

    /// Local branches, the most recently committed first.
    public static List<string> Branches(string commonFolder, int limit = 20) =>
        Worktrees.Exec(commonFolder, ["for-each-ref", "--sort=-committerdate", $"--count={limit}", "--format=%(refname:short)", "refs/heads"]) is { Ok: true } result
            ? result.Output!.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToList() : [];
}

/// Files git ignores that a new worktree needs to run: it starts with tracked files only,
/// so without its `.env` the project does not start.
public static class WorktreeFiles
{
    /// Paths in `source`, relative to it: what `.worktreeinclude` there names (Claude Code
    /// and Conductor read the same file), or else its `.env` files. Only ignored ones: a
    /// tracked file is in the new worktree already. Blocking.
    public static List<string> ToCopy(string source)
    {
        var include = Path.Combine(source, ".worktreeinclude");
        List<string> found;
        if (File.Exists(include))
            found = (Worktrees.Exec(source, ["ls-files", "--others", "--ignored", "--directory", $"--exclude-from={include}"], 15_000) is { Ok: true } listed ? listed.Output! : "")
                .Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).Select(item => item.TrimEnd('/')).ToList();
        else found = EnvironmentFiles(source);
        if (found.Count == 0) return [];
        // Exits 1 when none is ignored.
        var ignored = Worktrees.Exec(source, ["check-ignore", "--", .. found.Order(StringComparer.Ordinal).Take(200)], 10_000);
        return (ignored.Output ?? "").Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToList();
    }

    /// `.env` and `.env.*` a few folders deep, without folders that hold other people's
    /// code or another worktree. Paths with /, as git writes them.
    public static List<string> EnvironmentFiles(string source, int depth = 3)
    {
        var found = new List<string>();
        int looked = 0;
        void Look(string folder, int left)
        {
            var path = folder.Length == 0 ? source : Path.Combine(source, folder.Replace('/', Path.DirectorySeparatorChar));
            IEnumerable<FileSystemInfo> items;
            try { items = new DirectoryInfo(path).EnumerateFileSystemInfos().OrderBy(item => item.Name, StringComparer.Ordinal).ToList(); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Security.SecurityException) { return; }
            foreach (var item in items)
            {
                if (++looked >= 20_000) return;
                var relative = folder.Length == 0 ? item.Name : folder + "/" + item.Name;
                // A link is not followed: it may lead out of the repository.
                if (item.LinkTarget is not null) continue;
                if (item is FileInfo && (item.Name == ".env" || item.Name.StartsWith(".env.", StringComparison.Ordinal))) found.Add(relative);
                else if (item is DirectoryInfo && left > 0 && !item.Name.StartsWith('.') && !WorktreeRemoval.Generated.Contains(item.Name) && !Path.Exists(Path.Combine(item.FullName, ".git")))
                    Look(relative, left - 1);
            }
        }
        Look("", depth);
        return found;
    }

    /// Copies them, never over a file that is there. Returns the ones that could not be
    /// copied.
    public static List<string> Copy(IEnumerable<string> paths, string source, string destination) => paths.Where(path =>
    {
        if (Path.IsPathRooted(path) || path.Split('/', '\\').Contains("..")) return true;
        var target = Path.Combine(destination, path.Replace('/', Path.DirectorySeparatorChar));
        if (Path.Exists(target)) return false;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            var from = Path.Combine(source, path.Replace('/', Path.DirectorySeparatorChar));
            if (Directory.Exists(from)) CopyFolder(from, target); else File.Copy(from, target);
            return false;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return true; }
    }).ToList();

    static void CopyFolder(string from, string to)
    {
        Directory.CreateDirectory(to);
        foreach (var file in Directory.EnumerateFiles(from)) File.Copy(file, Path.Combine(to, Path.GetFileName(file)));
        foreach (var folder in Directory.EnumerateDirectories(from)) if (new DirectoryInfo(folder).LinkTarget is null) CopyFolder(folder, Path.Combine(to, Path.GetFileName(folder)));
    }
}

/// What `git status` says about one worktree, as the Mac reads it.
public sealed record WorktreeStatus(int Changed, int Untracked, int Conflicts, int? Ahead, int? Behind, List<string> Ignored)
{
    public int Uncommitted => Changed + Untracked;

    /// Untracked files are asked for by name: a `status.showUntrackedFiles=no` in the
    /// user's config must not make a worktree with new files look clean.
    public static string[] Arguments(bool ignored) =>
        ["status", "--porcelain=v2", "--branch", "--untracked-files=normal", "--no-renames", ignored ? "--ignored=traditional" : "--ignore-submodules=dirty"];

    public static WorktreeStatus Parse(string output)
    {
        int changed = 0, untracked = 0, conflicts = 0;
        int? ahead = null, behind = null;
        var ignored = new List<string>();
        foreach (var line in output.Replace("\r\n", "\n").Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            switch (line[0])
            {
                case '1' or '2': changed++; break;
                case 'u': changed++; conflicts++; break;
                case '?': untracked++; break;
                case '!' when line.Length > 2: ignored.Add(line[2..]); break;
                case '#':
                    var words = line.Split(' ');
                    if (words is [_, "branch.ab", var plus, var minus] && int.TryParse(plus.TrimStart('+'), out var a) && int.TryParse(minus.TrimStart('-'), out var b)) (ahead, behind) = (a, b);
                    break;
            }
        }
        return new(changed, untracked, conflicts, ahead, behind, ignored);
    }
}

/// What is known about a worktree just before it is removed, and the rules that decide
/// whether it may be (WorktreeRemoval.swift).
///
/// `git worktree remove` alone is not careful enough for one click: it deletes files git
/// ignores (an `.env` with keys in it) for good and without a word, and removes a worktree
/// whose commits are on no branch. So the app refuses the second, says the first, and
/// moves the folder to the Recycle Bin instead of deleting it.
public sealed record Removal(Worktree Worktree)
{
    /// With its ignored files; null when the folder is gone.
    public WorktreeStatus? Status { get; init; }
    /// "rebase", "merge"…: started there and not finished.
    public string? Unfinished { get; init; }
    public bool HasSubmodules { get; init; }
    /// No branch, remote branch or tag has the commit it is at.
    public bool CommitsOnNoBranch { get; init; }
    /// The main branch that already has everything its branch did ("main"), or null.
    public string? MergedInto { get; init; }
    /// Commits of its branch that no remote has; null without a remote.
    public int? NotPushed { get; init; }
    /// Agents and other programs running in it: "Claude Code", "node".
    public List<string> Running { get; init; } = [];
    /// A shell sits in it. On Windows that holds the folder: it could not be moved.
    public bool HasOpenShell { get; init; }
    /// Why the folder could not go to the Recycle Bin, such as a network drive.
    public string? NoRecycleBin { get; init; }
    /// Git's own folder for it (.git\worktrees\<name>) was not found.
    public bool NoGitFolder { get; init; }

    /// Why it stays, with what to do about it. Null when it may be removed.
    public string? Refusal
    {
        get
        {
            var name = Worktree.Title;
            if (Worktree.IsMain || Worktree.IsBare) return "This is the repository's own folder, not an extra worktree.";
            if (NoGitFolder) return $"Git's own folder for {name} was not found, so nothing about it could be checked. Remove it with git.";
            if (Worktree.LockReason is { } reason) return $"{name} is locked{(reason.Length == 0 ? "" : $" ({reason})")}. Unlock it first.";
            if (Running.Count > 0) return $"{string.Join(" and ", Running)} {(Running.Count == 1 ? "is" : "are")} running in {name}. Stop {(Running.Count == 1 ? "it" : "them")} first.";
            if (HasOpenShell) return $"A terminal is open in {name}, and Windows can't move a folder that one is in. Close it, or go to another folder there, first.";
            if (Unfinished is { } work) return $"{name} has an unfinished {work}. Finish or abort it first.";
            if (Status is { Uncommitted: > 0 and var count }) return $"{name} has {count} uncommitted {(count == 1 ? "file" : "files")}. Commit or stash {(count == 1 ? "it" : "them")} first.";
            if (HasSubmodules) return $"{name} has submodules, which may hold work of their own. Remove it with git.";
            if (CommitsOnNoBranch) return "Its commits are on no branch and would be lost. Make a branch there first: git switch -c name.";
            if (Status is null && !Worktree.IsGone) return $"Git could not check {name}, so it stays.";
            if (NoRecycleBin is { } why && !Worktree.IsGone) return why;
            return null;
        }
    }

    /// The confirmation's text: what goes, what stays, and what git would not have said.
    public string Explanation(string? home = null)
    {
        var folder = Folders.Short(Worktree.Path, home);
        var parts = new List<string> { Worktree.IsGone ? $"Its folder, {folder}, is already gone. Git forgets the worktree." : $"Its folder, {folder}, moves to the Recycle Bin." };
        if (Worktree.Branch is { } branch)
        {
            var commits = MergedInto is null && NotPushed is > 0 and var count ? $", with {(count == 1 ? "1 commit that is" : $"{count} commits that are")} not pushed" : "";
            parts.Add($"The branch {branch} stays{commits}{(MergedInto is null ? "" : ", unless you tick the box")}.");
        }
        var text = string.Join(' ', parts);
        if (WorktreeRemoval.IgnoredList(Status?.Ignored ?? []) is { } list)
            text += $"\n\nFiles git ignores go with it: {list}. They are in no commit, so take them out of the Recycle Bin if you still need them.";
        return text;
    }
}

/// Looking, removing, locking and forgetting. Everything here blocks; every git call has a
/// time limit, and nothing is ever forced.
public static partial class WorktreeRemoval
{
    /// Folders that a build or an install makes again, named last.
    public static readonly HashSet<string> Generated = new(StringComparer.OrdinalIgnoreCase)
    {
        "node_modules", ".build", "build", "dist", "out", "target", ".next", ".nuxt", ".turbo", ".cache", ".venv", "venv",
        "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", "bin", "obj", "packages", "vendor", "coverage", ".gradle", ".vs",
    };

    static readonly HashSet<string> Shells = new(StringComparer.OrdinalIgnoreCase) { "pwsh", "powershell", "cmd", "bash", "zsh", "sh", "fish", "nu", "wsl", "tmux" };
    /// Programs whose folder says nothing: the terminal's own, and git, which the app runs.
    static readonly HashSet<string> Passing = new(StringComparer.OrdinalIgnoreCase) { "git", "conhost", "OpenConsole", "WindowsTerminal", "explorer", "dllhost", "SearchProtocolHost" };

    /// ".env.local, notes.txt, node_modules and 3 more": what cannot be made again first.
    public static string? IgnoredList(IEnumerable<string> paths, int limit = 4)
    {
        bool IsGenerated(string path) => Generated.Contains(Path.GetFileName(path.TrimEnd('/')));
        var all = paths.ToList();
        var names = all.Where(path => !IsGenerated(path)).Concat(all.Where(IsGenerated)).Select(path => path.TrimEnd('/')).ToList();
        if (names.Count == 0) return null;
        var shown = names.Take(limit).ToList();
        if (names.Count > shown.Count) return $"{string.Join(", ", shown)} and {names.Count - shown.Count} more";
        return shown.Count == 1 ? shown[0] : $"{string.Join(", ", shown[..^1])} and {shown[^1]}";
    }

    /// Git's own folder of each linked worktree, by the worktree's path.
    public static Dictionary<string, string> AdminFolders(string commonFolder)
    {
        var found = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        try
        {
            foreach (var admin in Directory.EnumerateDirectories(Path.Combine(commonFolder, "worktrees")))
                if (Files.Small(Path.Combine(admin, "gitdir"), 64 * 1024)?.Trim() is { Length: > 0 } gitdir && Path.GetDirectoryName(Worktrees.Normal(Path.IsPathRooted(gitdir) ? gitdir : Path.Combine(admin, gitdir))) is { } path)
                    found[path] = admin;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        return found;
    }

    static readonly (string File, string Work)[] Marks = [("rebase-merge", "rebase"), ("rebase-apply", "rebase"), ("MERGE_HEAD", "merge"), ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert"), ("BISECT_LOG", "bisect")];

    /// "rebase", "merge"…, from the marks git leaves in the worktree's own folder.
    public static string? UnfinishedWork(string admin) => Marks.Where(mark => Path.Exists(Path.Combine(admin, mark.File))).Select(mark => mark.Work).FirstOrDefault();

    /// Everything the rules need, read fresh. `running` comes from the app: its agents,
    /// whose processes (`known`) are not named again.
    public static (Removal? Removal, string? Problem) Check(string path, string commonFolder, IEnumerable<string> running, IReadOnlySet<int>? known = null)
    {
        var listed = Worktrees.Exec(commonFolder, ["worktree", "list", "--porcelain"]);
        if (!listed.Ok) return (null, listed.Problem);
        if (Worktrees.ParseList(listed.Output!).FirstOrDefault(item => item.Path.Equals(path, StringComparison.OrdinalIgnoreCase)) is not { } worktree) return (null, "Git no longer lists this worktree.");
        var (programs, shell) = Processes(path, known);
        var removal = new Removal(worktree) { Running = running.Concat(programs).Distinct().Take(3).ToList(), HasOpenShell = shell, NoRecycleBin = WhyNoRecycleBin(path) };
        if (worktree.IsMain || worktree.IsBare) return (removal, null);
        // Without it nothing can be checked: not its commits, not a merge under way.
        if (!AdminFolders(commonFolder).TryGetValue(path, out var admin)) return (removal with { NoGitFolder = true }, null);
        removal = removal with { Unfinished = UnfinishedWork(admin), HasSubmodules = Directory.Exists(Path.Combine(admin, "modules")) };
        if (!worktree.IsGone && Directory.Exists(path))
        {
            // Every file is looked at, so a big worktree may take a while.
            var status = Worktrees.Exec(path, WorktreeStatus.Arguments(ignored: true), 30_000);
            if (status.Ok) removal = removal with { Status = WorktreeStatus.Parse(status.Output!) };
        }
        if (worktree.Head is { } head)
        {
            var check = new MergeCheck(commonFolder);
            if (worktree.Branch is { } branch && !check.IsMain(branch)) removal = removal with { MergedInto = check.Merged(head, thorough: true) };
            if (worktree.Branch is null)
            {
                var refs = Worktrees.Exec(commonFolder, ["for-each-ref", "--count=1", "--contains", head, "--format=%(refname)", "refs/heads", "refs/remotes", "refs/tags"], 20_000);
                // Not known is not "on a branch": it stays.
                removal = removal with { CommitsOnNoBranch = !refs.Ok || refs.Output!.Trim().Length == 0 };
            }
            else if (Worktrees.Exec(commonFolder, ["remote"]) is { Ok: true } remotes && remotes.Output!.Trim().Length > 0
                && Worktrees.Exec(commonFolder, ["rev-list", "--count", head, "--not", "--remotes"], 10_000) is { Ok: true } count && int.TryParse(count.Output!.Trim(), out var notPushed))
                removal = removal with { NotPushed = notPushed };
        }
        return (removal, null);
    }

    /// Checks again, moves the folder to the Recycle Bin, then has git forget the worktree,
    /// never with `--force`. Returns what went wrong, with nothing changed when a rule now
    /// says no. `deletingBranch` also deletes its branch, only when main has everything it
    /// did; `deleted` is then the branch's last commit, from which it can be made again.
    public static string? Remove(string path, string commonFolder, IEnumerable<string> running, bool deletingBranch, Func<string, string?> recycle, out string? deleted, IReadOnlySet<int>? known = null)
    {
        deleted = null;
        var (now, problem) = Check(path, commonFolder, running, known);
        if (now is null) return problem;
        if (now.Refusal is { } refusal) return refusal;
        if (!now.Worktree.IsGone && Directory.Exists(path) && recycle(path) is { } failed) return failed;
        var forgot = Worktrees.Exec(commonFolder, ["worktree", "remove", "--", path], 20_000);
        if (!forgot.Ok) return now.Worktree.IsGone ? forgot.Problem : $"The folder is in the Recycle Bin, but git still lists the worktree: {forgot.Problem}";
        if (!deletingBranch || now.MergedInto is null || now.Worktree.Branch is not { } branch || now.Worktree.Head is not { } commit) return null;
        // Only while it is still at the commit that was checked.
        var tip = Worktrees.Exec(commonFolder, ["rev-parse", "--verify", $"refs/heads/{branch}"]);
        if (!tip.Ok || tip.Output!.Trim() != commit) return $"The worktree is gone, but its branch {branch} stays: it has new commits.";
        var gone = Worktrees.Exec(commonFolder, ["branch", "-D", "--", branch]);
        if (!gone.Ok) return $"The worktree is gone, but its branch {branch} stays: {gone.Problem}";
        deleted = commit;
        return null;
    }

    /// Locked worktrees are kept by every cleanup, git's and the app's, until unlocked.
    public static string? SetLocked(bool locked, string path, string commonFolder) =>
        Worktrees.Exec(commonFolder, ["worktree", locked ? "lock" : "unlock", "--", path]) is { Ok: false } result ? result.Problem : null;

    /// Has git forget the worktrees whose folders are gone, one by one and by the same
    /// rules. One whose commits are on no branch stays: forgetting it would lose them. So
    /// does one on a drive that isn't there now, which may only be unplugged. Returns how
    /// many went and how many stayed.
    public static (int Forgotten, int Kept) ForgetGone(string commonFolder)
    {
        var listed = Worktrees.Exec(commonFolder, ["worktree", "list", "--porcelain"]);
        if (!listed.Ok) return (0, 0);
        int forgotten = 0, kept = 0;
        foreach (var worktree in Worktrees.ParseList(listed.Output!).Where(item => item.IsGone))
        {
            if (Path.GetPathRoot(worktree.Path) is not { Length: > 0 } root || !Directory.Exists(root) || Path.Exists(worktree.Path)) { kept++; continue; }
            if (Remove(worktree.Path, commonFolder, [], false, _ => "Its folder is back.", out _) is null) forgotten++; else kept++;
        }
        return (forgotten, kept);
    }

    /// The user's programs whose folder is `folder` or inside it, by name, and whether a
    /// shell is among them. Windows only: elsewhere there is nothing to read this way.
    public static (List<string> Programs, bool HasShell) Processes(string folder, IReadOnlySet<int>? known = null)
    {
        var programs = new SortedSet<string>(StringComparer.OrdinalIgnoreCase);
        bool shell = false;
        if (!OperatingSystem.IsWindows()) return ([], false);
        foreach (var process in System.Diagnostics.Process.GetProcesses())
        {
            using (process)
            {
                string name;
                try { name = process.ProcessName; } catch (InvalidOperationException) { continue; }
                if (process.Id == Environment.ProcessId || known?.Contains(process.Id) == true || Passing.Contains(name)) continue;
                if (Agents.Folder(process.Id) is not { } at || !(at.Equals(folder, StringComparison.OrdinalIgnoreCase) || at.StartsWith(folder + "\\", StringComparison.OrdinalIgnoreCase))) continue;
                if (Shells.Contains(name)) shell = true; else programs.Add(name);
            }
        }
        return (programs.Take(3).ToList(), shell);
    }

    /// A folder on a network or a removable drive has no Recycle Bin: Windows would delete
    /// it for good. Null when it has one.
    public static string? WhyNoRecycleBin(string path)
    {
        if (!OperatingSystem.IsWindows()) return null;
        if (path.StartsWith(@"\\", StringComparison.Ordinal)) return "This folder is on a network drive, which has no Recycle Bin. Remove it with git.";
        try
        {
            var drive = new DriveInfo(Path.GetPathRoot(path)!);
            return drive.DriveType switch
            {
                DriveType.Network => "This folder is on a network drive, which has no Recycle Bin. Remove it with git.",
                DriveType.Removable => "This folder is on a removable drive, which has no Recycle Bin. Remove it with git.",
                _ => null,
            };
        }
        catch (Exception error) when (error is ArgumentException or IOException) { return null; }
    }

    /// The app's window, which owns what Windows may ask while it moves a folder.
    public static nint DialogOwner { get; set; }

    /// Moves a folder to the Recycle Bin, quietly. Should Windows find it too big for the
    /// Recycle Bin, it asks before deleting it for good. Returns what went wrong. On a
    /// thread of its own, as the shell wants it (STA).
    public static string? Recycle(string folder)
    {
        if (!OperatingSystem.IsWindows()) return "The Recycle Bin is on Windows only.";
        if (WhyNoRecycleBin(folder) is { } why) return why;
        string? result = null;
        var thread = new Thread(() => result = RecycleHere(folder)) { IsBackground = true };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        return result;
    }

    static string? RecycleHere(string folder)
    {
        // Two zeros end the list of paths.
        var from = Marshal.StringToHGlobalUni(Path.GetFullPath(folder) + "\0");
        try
        {
            // Its question, should it ask one, comes above the panel.
            var operation = new FileOperation { Window = DialogOwner, Function = 3, From = from, Flags = 0x0040 | 0x0010 | 0x0004 | 0x0400 | 0x4000 };
            int code = SHFileOperationW(ref operation);
            if (Directory.Exists(folder))
                return code == 0 && operation.Aborted == 0 ? "Windows left the folder where it is." : $"Windows could not move it to the Recycle Bin (0x{code:X}). A program may have a file open in it: close it and try again.";
            return null;
        }
        finally { Marshal.FreeHGlobal(from); }
    }

    /// SHFILEOPSTRUCTW, as 64-bit Windows lays it out. `Function` 3 deletes; the flags
    /// allow undo (the Recycle Bin), ask nothing, show nothing, and warn before anything
    /// would be deleted for good.
    [StructLayout(LayoutKind.Sequential)]
    struct FileOperation
    {
        public nint Window;
        public uint Function;
        public nint From, To;
        public ushort Flags;
        public int Aborted;
        public nint Mappings, Title;
    }

    [LibraryImport("shell32.dll")]
    private static partial int SHFileOperationW(ref FileOperation operation);
}

/// Editors a worktree can be opened in, found where their installers put them.
public static class Editors
{
    /// "VS Code" and "Cursor", with their programs, the ones installed.
    public static List<(string Name, string Program)> Find(string? path = null, string? localAppData = null, string? programFiles = null)
    {
        path ??= Environment.GetEnvironmentVariable("PATH") ?? "";
        localAppData ??= Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        programFiles ??= Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        var onPath = path.Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).Select(folder => folder.Trim('"')).Where(folder => folder.Length > 0 && Path.IsPathFullyQualified(folder)).ToList();
        var found = new List<(string, string)>();
        // The command on the PATH is a script in <install>\bin; the program is beside bin.
        string? Program(string script, string exe, int up, params string[] usual) =>
            onPath.Select(folder => Path.Combine(folder, script)).Where(File.Exists)
                .Select(file => { var root = Path.GetDirectoryName(file); for (int i = 0; i < up && root is not null; i++) root = Path.GetDirectoryName(root); return root is null ? null : Path.Combine(root, exe); })
                .Concat(usual).FirstOrDefault(candidate => candidate is not null && File.Exists(candidate));
        if (Program("code.cmd", "Code.exe", 1, Path.Combine(localAppData, "Programs", "Microsoft VS Code", "Code.exe"), Path.Combine(programFiles, "Microsoft VS Code", "Code.exe")) is { } code) found.Add(("VS Code", code));
        if (Program("cursor.cmd", "Cursor.exe", 3, Path.Combine(localAppData, "Programs", "cursor", "Cursor.exe")) is { } cursor) found.Add(("Cursor", cursor));
        return found;
    }

    /// Opens the folder in the program, or in Explorer when it is null. Returns what went wrong.
    public static string? Open(string folder, string? program)
    {
        if (!Directory.Exists(folder)) return $"The folder {Folders.Short(folder)} is gone.";
        var start = new System.Diagnostics.ProcessStartInfo(program ?? "explorer.exe") { UseShellExecute = program is null };
        start.ArgumentList.Add(folder);
        try { System.Diagnostics.Process.Start(start)?.Dispose(); return null; }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or InvalidOperationException) { return $"Could not open it: {error.Message}"; }
    }
}
