namespace Lcc;

public enum RunState { Running, Finished, Stopped }

/// One command that runs or has run in the run box.
public sealed class Run
{
    public Guid Id { get; } = Guid.NewGuid();
    public required string Command { get; init; }
    public required string Folder { get; init; }
    public DateTime Started { get; } = DateTime.UtcNow;
    public RunState State { get; internal set; }
    public int Code { get; internal set; }
    public TimeSpan Took { get; internal set; }
    public OutputText Output { get; } = new();
    internal CommandRun? Process;
    /// Asked to stop, and still at it.
    public bool IsStopping => State == RunState.Running && Process?.WasStopped == true;
}

/// Why a command was not run. `InTerminal`: a terminal can, in `Folder`, where it was to run.
public sealed record Refusal(string Command, string Message, bool InTerminal, string? Folder = null);

/// Commands run from the widget, several at once. Everything here happens on one thread:
/// `post` brings what the commands report back to it.
public sealed class RunBox(Action<Action> post, string guardFolder, string? shell = null)
{
    public const int MaxRunning = 8, MaxKept = 8;
    /// What a paste may hold: a log on the clipboard is nothing to have one Enter away from running.
    public const int MaxLines = 200, MaxCharacters = 16_000;

    readonly string shell = shell ?? CommandRun.FindShell();
    string folder = Folders.Home;

    /// Newest first.
    public List<Run> Runs { get; } = [];
    public Refusal? Refused { get; private set; }
    public string Folder { get => folder; set { folder = value; Refused = null; Changed?.Invoke(); } }
    public int Running => Runs.Count(run => run.State == RunState.Running);
    /// Something to draw again; the run whose output grew, if only that.
    public event Action? Changed;
    public event Action<Run>? OutputGrew;
    public event Action<Run>? Finished;
    /// The shell found that a command, behind an alias or a function, may change a cluster.
    public event Action<string, string>? ClusterRefused;
    /// Puts the stand-ins in place, should they be gone.
    public Action Prepare { get; set; } = () => { };

    /// Runs the text beside whatever runs already. True when it was taken.
    public bool Start(string text)
    {
        var command = Clean(text);
        if (command.Length == 0) return false;
        if (Folders.DestinationOfCd(command) is { } path)
        {
            if (Folders.Resolve(path, folder) is { } target && Folders.Exists(target)) { Folder = target; return true; }
            return Refuse(command, $"There is no folder “{path}” in {Folders.Short(folder)}.", false, folder);
        }
        return Start(command, folder);
    }

    /// The run of this command in this folder that runs now, if one does.
    public Run? RunningOf(string command, string folder)
    {
        command = Clean(command);
        return Runs.FirstOrDefault(run => run.State == RunState.Running && run.Command == command && run.Folder.Equals(folder, StringComparison.OrdinalIgnoreCase));
    }

    /// A bookmark: in its own folder, beside whatever runs, while the box stays where it is.
    /// One that runs already is not started a second time. Null when it was not taken;
    /// `Refused` says why.
    public Run? RunHere(string command, string folder)
    {
        command = Clean(command);
        if (command.Length == 0) return null;
        if (RunningOf(command, folder) is { } running) return running;
        return Start(command, folder) ? Runs[0] : null;
    }

    bool Start(string command, string folder)
    {
        Refused = null;
        if (ClusterRule.TextChanges(command)) return Refuse(command, "This may change a cluster. Copy it and check the context in your terminal first.", false, folder);
        if (Interactive(command) is { } program) return Refuse(command, $"{program} needs a real terminal window.", true, folder);
        if (Running >= MaxRunning) return Refuse(command, $"{MaxRunning} commands are running here. Stop one first.", true, folder);
        var run = new Run { Command = command, Folder = folder };
        try
        {
            Prepare();
            run.Process = new CommandRun(command, folder, guardFolder, shell,
                text => post(() => { run.Output.Append(text); OutputGrew?.Invoke(run); }), end => post(() => Ended(run, end)));
        }
        catch (Exception error) { return Refuse(command, $"Could not start PowerShell: {error.Message}", true, folder); }
        Runs.Insert(0, run);
        while (Runs.Count > MaxKept && Runs.FindLastIndex(item => item.State != RunState.Running) is >= 0 and var index) Runs.RemoveAt(index);
        Changed?.Invoke();
        return true;
    }

    bool Refuse(string command, string message, bool inTerminal, string? folder = null)
    {
        Refused = new Refusal(command, message, inTerminal, folder);
        Changed?.Invoke();
        return false;
    }

    void Ended(Run run, RunEnd end)
    {
        if (end.Kind != EndKind.Exited)
        {
            Runs.Remove(run);
            if (end.Kind == EndKind.Cluster) ClusterRefused?.Invoke(run.Command, run.Folder);
            Refuse(run.Command, end.Kind switch
            {
                EndKind.Cluster => "This may change a cluster. Copy it and check the context in your terminal first.",
                EndKind.Unchecked => "The command could not be checked, so it was not run.",
                _ => end.Message!,
            }, end.Kind == EndKind.NotRun, run.Folder);
            return;
        }
        run.State = run.Process!.WasStopped ? RunState.Stopped : RunState.Finished;
        run.Code = end.Code;
        run.Took = DateTime.UtcNow - run.Started;
        // It changed the folder (`cd api; npm i`): so does the box, unless the user moved on.
        if (end.Folder is { } last && folder == run.Folder && Runs.FirstOrDefault() == run && Folders.Exists(last)) folder = last;
        Changed?.Invoke();
        Finished?.Invoke(run);
    }

    public void Stop(Run run) { if (run.State == RunState.Running) run.Process!.Stop(); }

    /// Again, in the folder it ran in.
    public void Again(Run run) { if (run.State != RunState.Running && Start(run.Command, run.Folder)) Remove(run); }

    public void Remove(Run run)
    {
        if (run.State != RunState.Running && Runs.Remove(run)) Changed?.Invoke();
    }

    public void Dismiss() { Refused = null; Changed?.Invoke(); }

    /// The app quits: nothing it started stays behind unseen.
    public void StopAll() { foreach (var run in Runs) if (run.State == RunState.Running) run.Process!.End(); }

    /// No prompts copied along from a guide, and no comments before the first command.
    public static string Clean(string text)
    {
        var lines = text.Replace("\r\n", "\n").Trim().Split('\n').SkipWhile(line => line.Trim().Length == 0 || line.TrimStart().StartsWith('#')).ToList();
        if (lines.Count == 0) return "";
        foreach (var prompt in (string[])["$ ", "> ", "PS> "])
            if (lines[0].StartsWith(prompt)) { lines = lines.Select(line => line.StartsWith(prompt) ? line[prompt.Length..] : line).ToList(); break; }
        return string.Join('\n', lines);
    }

    /// Why a paste is too long. Null when it is not.
    public static string? TooLong(string text)
    {
        int lines = text.AsSpan().Count('\n') + 1;
        var size = lines > MaxLines ? $"{lines:N0} lines, and this box takes up to {MaxLines}"
            : text.Length > MaxCharacters ? $"{text.Length:N0} characters, and this box takes up to {MaxCharacters:N0}" : null;
        return size is null ? null : $"That is {size}. Save it as a file and run that instead.";
    }

    /// False says why the text is not taken.
    public bool TakesPaste(string text) => TooLong(text) is not { } message || Refuse("", message, false);

    public static int LineCount(string text) => Clean(text).Split('\n').Count(line => line.Trim().Length > 0 && !line.TrimStart().StartsWith('#'));

    static readonly HashSet<string> Full = ["vim", "nvim", "vi", "nano", "less", "more", "top", "htop", "btop", "ssh", "telnet", "ftp", "sftp", "lazygit", "tig", "k9s", "lazydocker", "edit"];
    static readonly HashSet<string> Alone = ["python", "python3", "py", "node", "irb", "ruby", "php", "lua", "bun", "deno", "powershell", "pwsh", "cmd", "bash", "wsl", "psql", "mysql", "sqlite3", "redis-cli", "mongosh", "claude", "codex", "gemini", "diskpart"];

    /// A program that takes over the screen or asks for input.
    public static string? Interactive(string command)
    {
        foreach (var words in ClusterRule.Commands(command))
        {
            var name = ClusterRule.Name(words[0]);
            if (Full.Contains(name) || (Alone.Contains(name) && words.Count == 1)) return name;
            // `docker build -t app .` has a -t as well.
            if (name is "docker" or "podman" or "docker-compose" && words.Any(word => word is "run" or "exec") && words.Any(word => word is "-it" or "-ti" or "-i" or "-t" or "--interactive" or "--tty")) return $"An interactive {name}";
        }
        return null;
    }
}
