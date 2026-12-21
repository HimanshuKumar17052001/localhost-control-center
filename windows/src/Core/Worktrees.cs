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
    /// Git took too long here: it is left alone for a while.
    public bool Slow { get; init; }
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

    /// A repository's worktrees; with `details`, also what changed in each and whether it is
    /// merged, which takes git longer: that is for while the panel is open. Null when git
    /// can't list them. Once git takes too long, nothing more is asked of it here.
    public static Repo? Read(string commonFolder, bool details)
    {
        bool slow = false;
        string? Ask(string folder, params string[] arguments)
        {
            if (slow) return null;
            var output = Run(folder, arguments, out bool late);
            slow |= late;
            return output;
        }
        if (!Directory.Exists(commonFolder)) return null;
        if (Ask(commonFolder, "worktree", "list", "--porcelain") is not { } output) return slow ? new Repo(commonFolder, []) { Slow = true } : null;
        var list = ParseList(output);
        if (list.Count == 0) return null;
        // Only a repository with worktrees is shown, so only then is more asked.
        if (!details || !list.Any(item => !item.IsMain && !item.IsBare)) return new Repo(commonFolder, list);
        var targets = MainBranches(commonFolder, Ask);
        var read = list.Select((item, index) =>
        {
            // Each takes git a moment: a repository with very many is not read whole.
            if (index >= MaxRead || slow) return item;
            if (item.IsBare || item.IsGone || !Directory.Exists(item.Path)) return item with { IsGone = item.IsGone || (!item.IsBare && !Directory.Exists(item.Path)) };
            var changed = Ask(item.Path, "status", "--porcelain=v1", "-z", "--untracked-files=normal") is { } status ? CountChanges(status) : (int?)null;
            string? merged = null;
            if (item.Branch is { } branch && item.Head is { } head && !targets.Any(target => target.Name == branch || target.Name == "origin/" + branch) && !IsUntouched(commonFolder, branch, head))
                merged = targets.FirstOrDefault(target => Ask(commonFolder, "rev-list", "--max-count=1", head, "--not", target.Commit) is { } missing && missing.Trim().Length == 0).Name;
            return item with { Changed = changed, MergedInto = merged };
        }).ToList();
        return new Repo(commonFolder, read) { Slow = slow };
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
    static List<(string Name, string Commit)> MainBranches(string commonFolder, Func<string, string[], string?> git)
    {
        var names = new List<string> { "main", "master", "develop" };
        if (git(commonFolder, ["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"])?.Trim() is { Length: > 0 } noted && noted.StartsWith("refs/remotes/origin/", StringComparison.Ordinal) && noted["refs/remotes/origin/".Length..] is var name && !names.Contains(name)) names.Add(name);
        var refs = names.Select(item => "refs/remotes/origin/" + item).Concat(names.Select(item => "refs/heads/" + item)).ToList();
        var found = (git(commonFolder, ["for-each-ref", "--format=%(objectname) %(refname)", .. refs]) ?? "").Split('\n', StringSplitOptions.RemoveEmptyEntries)
            .Select(line => line.Trim().Split(' ', 2)).Where(parts => parts.Length == 2).ToDictionary(parts => parts[1], parts => parts[0]);
        return refs.Where(found.ContainsKey).Select(item => (item.Replace("refs/heads/", "").Replace("refs/remotes/", ""), found[item])).ToList();
    }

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
    public static string? Git(string folder, params string[] arguments) => Run(folder, arguments, out _);

    static string? git;

    /// git.exe from PATH, from folders written in full only: Windows would look in the app's
    /// own folder and the current one first, and a git.exe there (in Downloads, say) is not
    /// for running. Else where Git for Windows installs it.
    public static string? FindGit(string? path, string? programFiles)
    {
        var folders = (path ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).Select(folder => folder.Trim('"')).Where(folder => folder.Length > 0 && System.IO.Path.IsPathFullyQualified(folder));
        var candidates = folders.Select(folder => System.IO.Path.Combine(folder, "git.exe"));
        if (programFiles is { Length: > 0 }) candidates = candidates.Append(System.IO.Path.Combine(programFiles, "Git", "cmd", "git.exe"));
        return candidates.FirstOrDefault(File.Exists);
    }

    static string? Run(string folder, string[] arguments, out bool timedOut)
    {
        timedOut = false;
        if ((git ??= FindGit(Environment.GetEnvironmentVariable("PATH"), Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles))) is not { } program) return null;
        var start = new ProcessStartInfo(program)
        {
            WorkingDirectory = folder, UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = true,
            StandardOutputEncoding = new UTF8Encoding(false), StandardErrorEncoding = new UTF8Encoding(false),
        };
        foreach (var argument in (string[])["-c", "core.fsmonitor=false", "-c", "core.quotePath=false", .. arguments]) start.ArgumentList.Add(argument);
        // Nothing the app was started with (GIT_DIR and the like) changes which repository is
        // read, and a partial clone fetches nothing for a read.
        foreach (var name in start.Environment.Keys.Where(name => name.StartsWith("GIT_", StringComparison.OrdinalIgnoreCase)).ToList()) start.Environment.Remove(name);
        start.Environment["GIT_OPTIONAL_LOCKS"] = "0";
        start.Environment["GIT_TERMINAL_PROMPT"] = "0";
        start.Environment["GIT_NO_LAZY_FETCH"] = "1";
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
                timedOut = true;
                return null;
            }
            return process.ExitCode == 0 ? output.Result : null;
        }
        catch (Exception error) when (error is System.ComponentModel.Win32Exception or IOException or InvalidOperationException) { return null; }
    }
}
