namespace Lcc;

/// A message below the bar about a command that ended while the panel was closed.
public sealed record Toast(Guid Run, string Title, string? Side, string Detail, bool Failed)
{
    /// Long enough to read; a failure longer, since it asks for something.
    public TimeSpan Duration => TimeSpan.FromSeconds(Failed ? 8 : 4);
    /// What a screen reader says.
    public string Spoken => $"{(Failed ? "Failed" : "Done")}: {Title}{(Side is null ? "" : $", {Side}")}. {Detail}";
}

/// Which commands get a toast: the same rule as the Mac's. One that took 10 seconds or
/// more, which was waited for, and one that failed after 2 seconds or more. A quick
/// failure is seen where it was typed; a command that was stopped was meant to stop.
public static class Toasts
{
    public static readonly TimeSpan Long = TimeSpan.FromSeconds(10), FailedAfter = TimeSpan.FromSeconds(2);

    public static Toast? For(Guid run, string command, RunState state, int code, TimeSpan took)
    {
        if (state != RunState.Finished) return null;
        bool failed = code != 0;
        if (took < (failed ? FailedAfter : Long)) return null;
        var program = Program(command);
        return failed
            ? new Toast(run, $"{program} failed", $"exit {code}", $"after {Words(took)}", true)
            : new Toast(run, $"{program} is done", null, $"in {Words(took)}", false);
    }

    /// "npm" of `npm run build`, "pytest" of `& C:\tools\pytest.exe -q`. A variable set
    /// before it is not the program, and its value is no one's business.
    public static string Program(string command)
    {
        var words = ClusterRule.Commands(command).FirstOrDefault() ?? new List<string>();
        var name = Redact.Text(Bare(words.FirstOrDefault(word => word != "." && !word.Contains('=')) ?? ""));
        return name.Length is > 0 and <= 30 ? name : "A command";
    }

    /// As it was typed, without its folder and its ending.
    static string Bare(string word)
    {
        var name = word[(word.LastIndexOfAny(['/', '\\']) + 1)..];
        foreach (var ending in (string[])[".exe", ".cmd", ".bat", ".ps1"])
            if (name.EndsWith(ending, StringComparison.OrdinalIgnoreCase)) return name[..^ending.Length];
        return name;
    }

    public static string Words(TimeSpan time) => time.TotalSeconds < 60 ? $"{Math.Max(1, (int)time.TotalSeconds)}s" : time.TotalMinutes < 60 ? $"{(int)time.TotalMinutes}m {time.Seconds}s" : $"{(int)time.TotalHours}h {time.Minutes}m";
}
