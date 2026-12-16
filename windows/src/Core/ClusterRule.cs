using System.Text;

namespace Lcc;

/// What may change a Kubernetes cluster. The app never runs such a command: it is offered
/// for copying, so the context can be checked in a terminal first. Any subcommand counts
/// as a change unless it is known to only read. Keep in step with ShellCommand.swift and
/// shell/lcc.zsh. The Guard program compiles this file, too.
public static class ClusterRule
{
    public const string Message = "Not run: this may change a cluster. Run it in your terminal, where you can check the context first.";

    /// Tools that can change a cluster, or that bring a kubectl of their own.
    public static readonly string[] Tools = ["kubectl", "kubecolor", "oc", "helm", "helm3", "tsh", "minikube", "k3s", "microk8s"];

    static readonly HashSet<string> KubeReads =
    [
        "get", "describe", "logs", "top", "explain", "api-resources", "api-versions", "version", "cluster-info", "diff", "wait",
        "events", "port-forward", "proxy", "config", "completion", "kustomize", "options", "plugin", "help",
    ];
    static readonly HashSet<string> OcReads = ["login", "logout", "project", "projects", "whoami", "status"];
    static readonly HashSet<string> HelmReads =
    [
        "list", "ls", "status", "history", "hist", "get", "show", "inspect", "search", "template", "lint", "version", "env", "repo",
        "dependency", "dep", "package", "pull", "fetch", "create", "plugin", "completion", "verify", "registry", "diff", "help",
    ];
    static readonly Dictionary<string, HashSet<string>> KubeReadPairs = new() { ["rollout"] = ["status", "history"], ["auth"] = ["can-i", "whoami"] };

    /// Options of kubectl and helm that take a value.
    static readonly HashSet<string> ValueOptions =
    [
        "-n", "--namespace", "--context", "--kube-context", "--kubeconfig", "--cluster", "--user", "-l", "--selector", "-o", "--output",
        "-c", "--container", "-s", "--server", "--token", "--as", "--as-group", "--as-uid", "--request-timeout", "--certificate-authority",
        "--client-certificate", "--client-key", "--cache-dir", "--tls-server-name", "--v", "-v", "--kube-apiserver", "--kube-token",
        "--kube-as-user", "--kube-as-group", "--kube-ca-file", "--kube-tls-server-name", "--registry-config", "--repository-config", "--repository-cache",
    ];

    /// Programs that run the command after them, with their options that take a value.
    static readonly Dictionary<string, HashSet<string>> Wrappers = new()
    {
        ["sudo"] = ["-u", "-g"], ["gsudo"] = ["-u", "--user", "-i", "--integrity"], ["env"] = ["-u"], ["nohup"] = [], ["time"] = [], ["xargs"] = ["-I", "-n", "-P", "-L"],
        ["start"] = [], ["start-process"] = [], ["call"] = [],
        ["tsh"] = ["--proxy", "--user", "--cluster", "-l", "--login", "-i", "--identity", "--auth", "-J", "--jumphost", "-k", "--add-keys-to-agent", "--ttl", "--mfa-mode"],
        ["minikube"] = ["-p", "--profile"], ["k3s"] = [], ["microk8s"] = [],
    };

    /// Programs that run a command line of their own, some of them where the stand-ins are
    /// not: in Linux, in a container, on another machine.
    static readonly HashSet<string> Shells = ["cmd", "powershell", "pwsh", "bash", "sh", "zsh", "wsl", "ssh"];
    static readonly Dictionary<string, HashSet<string>> ShellVerbs = new() { ["docker"] = ["exec", "run", "compose"], ["podman"] = ["exec", "run"], ["docker-compose"] = ["exec", "run"], ["tsh"] = ["ssh"], ["minikube"] = ["ssh"], ["az"] = ["invoke"] };
    /// They only look for a tool's name or install it.
    static readonly HashSet<string> Harmless = ["grep", "findstr", "which", "where", "apt", "apt-get"];

    /// "kubectl" for `C:\tools\kubectl.exe`.
    public static string Name(string word)
    {
        var name = word[(word.LastIndexOfAny(['/', '\\']) + 1)..].ToLowerInvariant();
        foreach (var extension in (string[])[".exe", ".cmd", ".bat", ".com", ".ps1"])
            if (name.EndsWith(extension)) return name[..^extension.Length];
        return name;
    }

    /// True when this one command, as its words, may change a cluster.
    public static bool Changes(IReadOnlyList<string> words)
    {
        int i = 0;
        while (i < words.Count)
        {
            var word = words[i++];
            var name = Name(word);
            if (name.Length == 0 || word is "&" or "." or "!" || IsAssignment(word)) continue;
            if (Shells.Contains(name) || (ShellVerbs.TryGetValue(name, out var verbs) && words.Skip(i).Any(verbs.Contains))) return Inside(string.Join(" ", words.Skip(i)));
            // The cluster itself.
            if (name == "minikube" && Positional(words.Skip(i), Wrappers[name]).FirstOrDefault() == "delete") return true;
            if (Wrappers.TryGetValue(name, out var valued))
            {
                while (i < words.Count && (words[i].StartsWith('-') || (name == "start" && words[i].StartsWith('/'))))
                    if (valued.Contains(words[i++]) && i < words.Count) i++;
                continue;
            }
            return name switch
            {
                "kubectl" or "kubecolor" or "oc" => KubeChanges(name, words.Skip(i)),
                "helm" or "helm3" => Positional(words.Skip(i)).FirstOrDefault() is { } verb && !HelmReads.Contains(verb),
                _ when name.StartsWith("kubectl.") => KubeChanges("kubectl", words.Skip(i)),
                _ => false,
            };
        }
        return false;
    }

    /// A command line for another shell. Its options, its keywords (`do`, `then`) and its
    /// quotes are not known here, so it is read from every word on, without quotes. A
    /// backslash is part of a path in one shell and an escape in another: both are read.
    static bool Inside(string text)
    {
        text = text.Replace("\\\r\n", " ").Replace("\\\n", " ").Replace("\"", "").Replace("'", "");
        bool nested = text.Contains('`') || text.Contains("$(");
        return ((string[])[text, text.Replace("\\", "")]).SelectMany(Commands).Any(words =>
        {
            var first = words.Find(word => word is not ("~" or "sudo") && !word.StartsWith('-') && !(word.StartsWith('/') && word.Length == 2));
            if (!nested && first is not null && Harmless.Contains(Name(first))) return false;
            return Enumerable.Range(0, words.Count).Any(start => IsTool(words[start]) && Changes(words.Skip(start).ToList()));
        });
    }

    static bool IsTool(string word) => Name(word) is var name && (Tools.Contains(name) || name.StartsWith("kubectl."));

    static bool KubeChanges(string tool, IEnumerable<string> arguments)
    {
        var words = Positional(arguments).Take(2).ToList();
        if (words.Count == 0 || KubeReads.Contains(words[0]) || (tool == "oc" && OcReads.Contains(words[0]))) return false;
        return !KubeReadPairs.TryGetValue(words[0], out var reads) || (words.Count > 1 && !reads.Contains(words[1]));
    }

    static IEnumerable<string> Positional(IEnumerable<string> arguments, HashSet<string>? valued = null)
    {
        bool skip = false;
        foreach (var word in arguments)
        {
            if (skip) skip = false;
            else if (!word.StartsWith('-')) yield return word;
            else skip = (valued ?? ValueOptions).Contains(word);
        }
    }

    static bool IsAssignment(string word)
    {
        int equals = word.IndexOf('=');
        return equals > 0 && (char.IsLetter(word[0]) || word[0] is '_' or '$') && word[1..equals].All(c => char.IsLetterOrDigit(c) || c is '_' or ':');
    }

    /// True when some command in the text may change a cluster. A quote that is never
    /// closed hides what follows it, so every line is read on its own as well. The shell
    /// checks again with its aliases, and the stand-ins check what is really called.
    public static bool TextChanges(string text) => Commands(text).Any(Changes) || text.Split('\n').Any(line => Commands(line).Any(Changes));

    /// The commands in a line of PowerShell, cmd or sh, as words without their quotes.
    public static IEnumerable<List<string>> Commands(string text)
    {
        var words = new List<string>();
        var word = new StringBuilder();
        bool has = false;
        char quote = '\0';
        void End()
        {
            if (has) words.Add(word.ToString());
            word.Clear();
            has = false;
        }
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            if (quote != '\0')
            {
                if (c == quote) quote = '\0'; else word.Append(c);
            }
            else if (c is '"' or '\'') (quote, has) = (c, true);
            else if (c is ' ' or '\t' or '\r' or ',') End();
            else if (c is ';' or '|' or '&' or '\n' or '(' or ')' or '{' or '}')
            {
                End();
                if (words.Count > 0) yield return words;
                words = [];
            }
            else if (c == '`' && i + 1 < text.Length)
            {
                // PowerShell's escape; before a line end the command goes on.
                if (text[++i] is '\n' or '\r') End(); else { word.Append(text[i]); has = true; }
            }
            else
            {
                word.Append(c);
                has = true;
            }
        }
        End();
        if (words.Count > 0) yield return words;
    }
}
