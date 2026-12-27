using System.Text;

namespace Lcc;

public enum TunnelKind { PortForward, Ssh }

/// A `kubectl port-forward` or `ssh -L` among the listeners. These end without a word (the
/// pod restarted, the PC slept, the network changed), so they get rows of their own and can
/// be started again with the same command line, as on the Mac (Tunnel.swift).
public sealed record Tunnel(TunnelKind Kind, int Pid, string CommandLine, List<int> Ports, string Target, string? Namespace = null, string? Context = null)
{
    /// The same command line keeps its id when it starts again with another pid.
    public string Id => Tunnels.Key(Tunnels.Argv(CommandLine));
    public string KindLabel => Kind == TunnelKind.PortForward ? "port-forward" : "ssh -L";
    public string PortsLabel => string.Join(" ", Ports.Select(port => $":{port}"));

    /// "port-forward · ns shop · prod-eks".
    public string Detail
    {
        get
        {
            var parts = new List<string> { KindLabel };
            if (Ports.Count > 1) parts.Add(PortsLabel);
            if (Namespace is not null) parts.Add($"ns {Namespace}");
            if (Context is not null) parts.Add(Kube.ShortName(Context));
            return string.Join(" · ", parts);
        }
    }

    public override string ToString() => $"{Kind},{Pid},{CommandLine},{PortsLabel}";
}

/// A tunnel that was listening and is gone, kept with its folder until it is started again
/// or dismissed.
public sealed record StoppedTunnel(Tunnel Tunnel, string? Folder, DateTime StoppedAt);

public static class Tunnels
{
    /// The user's own listeners that are tunnels, a row per process, by their first port.
    public static List<Tunnel> Find(IEnumerable<Listener> ports)
    {
        var byPid = new Dictionary<int, Tunnel>();
        foreach (var port in ports.Where(port => port.Owner == Owner.Mine))
        {
            if (byPid.TryGetValue(port.Pid, out var known)) { if (!known.Ports.Contains(port.Port)) known.Ports.Add(port.Port); continue; }
            if (port.CommandLine is not { } line || Classify(line) is not { } tunnel) continue;
            byPid[port.Pid] = tunnel with { Pid = port.Pid, Ports = [port.Port] };
        }
        foreach (var tunnel in byPid.Values) tunnel.Ports.Sort();
        return byPid.Values.OrderBy(tunnel => tunnel.Ports[0]).ThenBy(tunnel => tunnel.Pid).ToList();
    }

    /// Null when the command line is no tunnel.
    public static Tunnel? Classify(string commandLine)
    {
        var words = Argv(commandLine);
        if (words.Count == 0) return null;
        var name = ClusterRule.Name(words[0]);
        if (name is "kubectl" or "oc" or "kubecolor" || name.StartsWith("kubectl.", StringComparison.Ordinal)) return Kubectl(words.Skip(1).ToList(), commandLine);
        if (name is "ssh" or "autossh") return Ssh(words.Skip(1).ToList(), commandLine);
        return null;
    }

    static readonly HashSet<string> KubeValues = ["--kubeconfig", "--address", "--pod-running-timeout", "--cluster", "--user", "--server", "-l", "--selector"];

    static Tunnel? Kubectl(List<string> words, string commandLine)
    {
        int verb = words.FindIndex(word => word is "port-forward" or "pf");
        if (verb < 0) return null;
        string? space = null, context = null;
        var positional = new List<string>();
        for (int i = 0; i < words.Count; i++)
        {
            var word = words[i];
            var next = i + 1 < words.Count ? words[i + 1] : null;
            if (i == verb) continue;
            if (Option(word, ["-n", "--namespace"], next) is { } named) { space = named.Value; i += named.Used; }
            else if (Option(word, ["--context"], next) is { } chosen) { context = chosen.Value; i += chosen.Used; }
            else if (!word.Contains('=') && KubeValues.Contains(word)) i++;
            else if (!word.StartsWith('-') && i > verb) positional.Add(word);
        }
        return positional.Count == 0 ? null : new Tunnel(TunnelKind.PortForward, 0, commandLine, [], positional[0], space, context);
    }

    /// ssh's options that take a value; the destination is the first other word.
    static readonly HashSet<char> SshValues = ['b', 'c', 'D', 'E', 'e', 'F', 'I', 'i', 'J', 'L', 'l', 'm', 'O', 'o', 'p', 'Q', 'R', 'S', 'W', 'w'];

    static Tunnel? Ssh(List<string> words, string commandLine)
    {
        bool forwards = false;
        string? destination = null;
        for (int i = 0; i < words.Count; i++)
        {
            var word = words[i];
            if (word.Length > 1 && word[0] == '-')
            {
                // Bundled, as in -NfL 8080:localhost:80 or -L8080:...
                for (int at = 1; at < word.Length; at++)
                {
                    if (word[at] == 'L') forwards = true;
                    if (!SshValues.Contains(word[at])) continue;
                    if (at == word.Length - 1) i++;
                    break;
                }
            }
            else destination ??= word;
        }
        return forwards && destination is not null ? new Tunnel(TunnelKind.Ssh, 0, commandLine, [], destination) : null;
    }

    static (string Value, int Used)? Option(string word, string[] names, string? next)
    {
        foreach (var name in names)
        {
            if (word == name && next is not null) return (next, 1);
            if (word.StartsWith(name + "=", StringComparison.Ordinal)) return (word[(name.Length + 1)..], 0);
        }
        return null;
    }

    /// A Windows command line as the program gets it (CommandLineToArgvW's rules): spaces
    /// part the words, quotes group them, and backslashes count only before a quote.
    public static List<string> Argv(string commandLine)
    {
        var words = new List<string>();
        var word = new StringBuilder();
        bool quoted = false, has = false;
        for (int i = 0; i < commandLine.Length; i++)
        {
            char c = commandLine[i];
            if (c == '\\')
            {
                int count = 0;
                while (i < commandLine.Length && commandLine[i] == '\\') { count++; i++; }
                if (i < commandLine.Length && commandLine[i] == '"')
                {
                    word.Append('\\', count / 2);
                    if (count % 2 == 1) word.Append('"'); else i--;
                }
                else { word.Append('\\', count); i--; }
                has = true;
            }
            else if (c == '"')
            {
                // Two quotes inside quotes are one.
                if (quoted && i + 1 < commandLine.Length && commandLine[i + 1] == '"') { word.Append('"'); i++; }
                else quoted = !quoted;
                has = true;
            }
            else if (c is ' ' or '\t' && !quoted)
            {
                if (has) words.Add(word.ToString());
                word.Clear();
                has = false;
            }
            else { word.Append(c); has = true; }
        }
        if (has) words.Add(word.ToString());
        return words;
    }

    /// A command by its program's name and its words, so `kubectl port-forward …` typed in
    /// the run box is the same as `"C:\tools\kubectl.exe" port-forward …` that runs.
    public static string Key(IReadOnlyList<string> words) => words.Count == 0 ? "" : string.Join(' ', words.Skip(1).Prepend(ClusterRule.Name(words[0])));

    /// The keys of every command in a line typed in the run box.
    public static IEnumerable<string> Keys(string typed) => ClusterRule.Commands(typed).Select(words => Key(words));

    /// What runs the command line again in PowerShell: every word quoted, so nothing in it
    /// is read as PowerShell, and the program called with &.
    public static string PowerShellCommand(string commandLine) => "& " + string.Join(' ', Argv(commandLine).Select(word => $"'{word.Replace("'", "''")}'"));
}

/// Which tunnels ended by themselves, scan after scan. One the app stopped, or one the run
/// box runs (which says itself when it ends), ends quietly.
public sealed class TunnelWatch
{
    public const int MaxStopped = 10;
    static readonly TimeSpan Window = TimeSpan.FromSeconds(60);

    readonly Dictionary<int, string?> folders = [];
    readonly List<(string Key, DateTime At)> explained = [];
    bool loaded;

    public List<Tunnel> Running { get; private set; } = [];
    /// Newest first.
    public List<StoppedTunnel> Stopped { get; } = [];

    /// The tunnels of this scan. `folderOf` reads a process's folder, once for each, while
    /// it still runs; `runBox` are the commands in the run box. Returns those that just
    /// ended by themselves, for a toast.
    public List<Tunnel> Update(List<Tunnel> current, Func<int, string?> folderOf, IEnumerable<string> runBox, DateTime now)
    {
        foreach (var tunnel in current) if (!folders.ContainsKey(tunnel.Pid)) folders[tunnel.Pid] = folderOf(tunnel.Pid);
        explained.RemoveAll(item => now - item.At > Window);
        var ids = current.Select(tunnel => tunnel.Id).ToHashSet();
        var mine = runBox.SelectMany(Tunnels.Keys).ToHashSet();
        var ended = new List<Tunnel>();
        if (loaded)
            foreach (var tunnel in Running.Where(tunnel => !ids.Contains(tunnel.Id)))
            {
                if (mine.Contains(tunnel.Id) || explained.Any(item => item.Key == tunnel.Id) || Stopped.Any(item => item.Tunnel.Id == tunnel.Id)) continue;
                Stopped.Insert(0, new StoppedTunnel(tunnel, folders.GetValueOrDefault(tunnel.Pid), now));
                ended.Add(tunnel);
            }
        if (Stopped.Count > MaxStopped) Stopped.RemoveRange(MaxStopped, Stopped.Count - MaxStopped);
        // Started again: it runs.
        Stopped.RemoveAll(item => ids.Contains(item.Tunnel.Id));
        foreach (var pid in folders.Keys.Where(pid => !current.Any(tunnel => tunnel.Pid == pid)).ToList()) folders.Remove(pid);
        (Running, loaded) = (current, true);
        return ended;
    }

    /// The app stops it: its end needs no toast.
    public void Explain(string commandLine, DateTime now) => explained.Add((Tunnels.Key(Tunnels.Argv(commandLine)), now));

    public bool Dismiss(StoppedTunnel stopped) => Stopped.Remove(stopped);
}
