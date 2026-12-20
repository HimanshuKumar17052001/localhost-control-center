using System.Diagnostics;
using System.Text;

namespace Lcc;

/// One working folder of a repository, as `git worktree list` reports it, with what the
/// app found out about it.
public sealed record Worktree(string Path, string? Head = null, string? Branch = null, bool IsMain = false, bool IsBare = false, bool IsGone = false)
{
    /// "feat/login", or the folder's name when no branch is checked out.
    public string Title => Branch ?? System.IO.Path.GetFileName(Path.TrimEnd('\\'));
    /// Files changed, added or deleted and not committed. Null when git could not say.
    public int? Changed { get; init; }
    /// The main branch it is merged into ("main", "origin/main"), or null.
    public string? MergedInto { get; init; }
}

/// A repository with its worktrees.
public sealed record Repo(string CommonFolder, List<Worktree> Worktrees)
{
    /// The folder's name, without git's own folder: "shop" for C:\code\shop\.git.
    public string Name => Worktrees.FirstOrDefault(item => item.IsMain)?.Path is { } main ? System.IO.Path.GetFileName(main.TrimEnd('\\')) : System.IO.Path.GetFileName(System.IO.Path.GetDirectoryName(CommonFolder.TrimEnd('\\')) ?? CommonFolder);
    public bool HasLinked => Worktrees.Any(item => !item.IsMain && !item.IsBare);
}

/// Reads git worktrees, as the Mac app does (WorktreeScanner.swift), without changing
/// anything: no locks are taken (GIT_OPTIONAL_LOCKS=0) and no program a repository names
/// is started (core.fsmonitor=false).
public static class Worktrees
{
    public const int MaxRead = 20;

    /// The folders of the repositories `folder` is in; null when it is in none.
    public static string? CommonFolder(string folder) =>
        Git(folder, "rev-parse", "--path-format=absolute", "--git-common-dir") is { } output && output.Trim() is { Length: > 0 } path ? Normal(path) : null;

    /// A repository's worktrees with their changes. Null when git can't list them.
    public static Repo? Read(string commonFolder)
    {
        if (!Directory.Exists(commonFolder) || Git(commonFolder, "worktree", "list", "--porcelain") is not { } output) return null;
        var list = ParseList(output);
        if (list.Count == 0) return null;
        // Only a repository with worktrees is shown, so only then is more asked.
        if (!list.Any(item => !item.IsMain && !item.IsBare)) return new Repo(commonFolder, list);
        var targets = MainBranches(commonFolder);
        var read = list.Select((item, index) =>
        {
            // Each takes git a moment: a repository with very many is not read whole.
            if (index >= MaxRead) return item;
            if (item.IsBare || item.IsGone || !Directory.Exists(item.Path)) return item with { IsGone = item.IsGone || (!item.IsBare && !Directory.Exists(item.Path)) };
            var changed = Git(item.Path, "status", "--porcelain=v1", "-z", "--untracked-files=normal") is { } status ? CountChanges(status) : (int?)null;
            string? merged = null;
            if (item.Branch is { } branch && item.Head is { } head && !targets.Any(target => target.Name == branch || target.Name == "origin/" + branch) && !IsUntouched(commonFolder, branch, head))
                merged = targets.FirstOrDefault(target => IsAncestor(commonFolder, head, target.Commit)).Name;
            return item with { Changed = changed, MergedInto = merged };
        }).ToList();
        return new Repo(commonFolder, read);
    }

    /// `git worktree list --porcelain`: blocks of `key value` lines, the main one first.
    public static List<Worktree> ParseList(string output)
    {
        var list = new List<Worktree>();
        foreach (var line in output.Replace("\r\n", "\n").Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            int space = line.IndexOf(' ');
            var (key, value) = space < 0 ? (line, "") : (line[..space], line[(space + 1)..]);
            if (key == "worktree") { list.Add(new Worktree(Normal(value), IsMain: list.Count == 0)); continue; }
            if (list.Count == 0) continue;
            var last = list[^1];
            list[^1] = key switch
            {
                "HEAD" => last with { Head = value },
                "branch" => last with { Branch = value.StartsWith("refs/heads/", StringComparison.Ordinal) ? value["refs/heads/".Length..] : value },
                "bare" => last with { IsBare = true },
                "prunable" => last with { IsGone = true },
                _ => last,
            };
        }
        return list;
    }

    /// Entries of `git status --porcelain=v1 -z`. A renamed or copied file names its old path
    /// as well, in an entry of its own.
    public static int CountChanges(string status)
    {
        var parts = status.Split('\0');
        int count = 0;
        for (int i = 0; i < parts.Length; i++)
        {
            if (parts[i].Length < 4) continue;
            count++;
            if (parts[i][0] is 'R' or 'C' || parts[i][1] is 'R' or 'C') i++;
        }
        return count;
    }

    /// The branches work is merged into, the remote's first.
    static List<(string Name, string Commit)> MainBranches(string commonFolder)
    {
        var names = new List<string> { "main", "master", "develop" };
        if (Git(commonFolder, "symbolic-ref", "--quiet", "refs/remotes/origin/HEAD")?.Trim() is { Length: > 0 } noted && noted.StartsWith("refs/remotes/origin/", StringComparison.Ordinal) && noted["refs/remotes/origin/".Length..] is var name && !names.Contains(name)) names.Add(name);
        var refs = names.Select(item => "refs/remotes/origin/" + item).Concat(names.Select(item => "refs/heads/" + item)).ToList();
        var found = (Git(commonFolder, ["for-each-ref", "--format=%(objectname) %(refname)", .. refs]) ?? "").Split('\n', StringSplitOptions.RemoveEmptyEntries)
            .Select(line => line.Trim().Split(' ', 2)).Where(parts => parts.Length == 2).ToDictionary(parts => parts[1], parts => parts[0]);
        return refs.Where(found.ContainsKey).Select(item => (item.Replace("refs/heads/", "").Replace("refs/remotes/", ""), found[item])).ToList();
    }

    static bool IsAncestor(string commonFolder, string commit, string target) => Git(commonFolder, "rev-list", "--max-count=1", commit, "--not", target) is { } missing && missing.Trim().Length == 0;

    /// Still where it was made: nothing was committed on it, so a worktree made a minute ago
    /// is not "merged".
    static bool IsUntouched(string commonFolder, string branch, string commit)
    {
        try
        {
            var log = System.IO.Path.Combine(commonFolder, "logs", "refs", "heads", branch.Replace('/', '\\'));
            if (!File.Exists(log)) return false;
            using var reader = new StreamReader(log);
            // "<old> <new> name <mail> time\tbranch: Created from main"
            var words = (reader.ReadLine() ?? "").Split(' ', 3);
            return words.Length > 1 && words[1] == commit;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return false; }
    }

    static string Normal(string path)
    {
        try { return System.IO.Path.GetFullPath(path.Trim().Replace('/', '\\')).TrimEnd('\\'); }
        catch { return path.Trim(); }
    }

    /// Runs git in `folder` and gives its output; null when it failed, took too long or isn't
    /// installed.
    public static string? Git(string folder, params string[] arguments)
    {
        var start = new ProcessStartInfo("git")
        {
            WorkingDirectory = folder, UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = true,
            StandardOutputEncoding = new UTF8Encoding(false), StandardErrorEncoding = new UTF8Encoding(false),
        };
        foreach (var argument in (string[])["-c", "core.fsmonitor=false", "-c", "core.quotePath=false", .. arguments]) start.ArgumentList.Add(argument);
        start.Environment["GIT_OPTIONAL_LOCKS"] = "0";
        start.Environment["GIT_TERMINAL_PROMPT"] = "0";
        try
        {
            using var process = Process.Start(start);
            if (process is null) return null;
            process.StandardInput.Close();
            var output = process.StandardOutput.ReadToEndAsync();
            _ = process.StandardError.ReadToEndAsync();
            if (!process.WaitForExit(5000))
            {
                try { process.Kill(true); } catch (Exception) { }
                return null;
            }
            return process.ExitCode == 0 ? output.Result : null;
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or IOException or InvalidOperationException) { return null; }
    }
}
