namespace Lcc;

/// One `contexts:` entry of a kubeconfig.
public sealed record KubeContext(string Name, string? Cluster = null, string? Namespace = null)
{
    /// The namespace kubectl uses for it.
    public string EffectiveNamespace => Namespace ?? "default";
    /// The cluster part of the name: the end is what tells production from staging.
    public string ShortName => Kube.ShortName(Name);
}

/// What kubectl would use: the current context and the known ones.
public sealed record KubeConfig(string? Current, List<KubeContext> Contexts)
{
    public KubeContext? CurrentContext => Current is null ? null : Contexts.FirstOrDefault(item => item.Name == Current) ?? new KubeContext(Current);
}

/// Reads kubeconfig files, as the Mac app does (KubeConfig.swift). Only names are kept:
/// clusters, users and their credentials are skipped. Nothing here runs kubectl or asks a
/// cluster anything.
public static class Kube
{
    /// No kubeconfig is that large; one that is, is not read.
    const long MaxSize = 8 * 1024 * 1024;
    static readonly Dictionary<string, (DateTime Written, long Size, KubeConfig Config)> Read_ = [];

    /// The files kubectl reads: KUBECONFIG, separated by semicolons here, else ~\.kube\config.
    public static List<string> Paths(string? variable, string home)
    {
        var parts = (variable ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).Select(part => part.Trim('"')).Where(part => part.Length > 0).ToList();
        return parts.Count > 0 ? parts : [Path.Combine(home, ".kube", "config")];
    }

    /// The current context, from the files; null when there is none.
    public static KubeContext? Current(IEnumerable<string> paths) => Load(paths)?.CurrentContext;

    public static KubeConfig? Load(IEnumerable<string> paths)
    {
        var configs = new List<KubeConfig>();
        foreach (var path in paths)
        {
            try
            {
                // Through a link, the file it points to: `kubectl config use-context` changes that.
                var file = Files.Real(path);
                if (!file.Exists || file.Length > MaxSize) continue;
                // Read again only when it changed: it can be large, and it rarely changes.
                lock (Read_)
                    if (Read_.TryGetValue(path, out var seen) && seen.Written == file.LastWriteTimeUtc && seen.Size == file.Length) { configs.Add(seen.Config); continue; }
                var config = Parse(File.ReadAllText(file.FullName));
                lock (Read_) Read_[path] = (file.LastWriteTimeUtc, file.Length, config);
                configs.Add(config);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
        return configs.Count == 0 ? null : Merge(configs);
    }

    /// As kubectl merges these fields: the first file that names a current context wins, and
    /// so does the first context of a name.
    public static KubeConfig Merge(IEnumerable<KubeConfig> configs)
    {
        string? current = null;
        var contexts = new List<KubeContext>();
        var seen = new HashSet<string>();
        foreach (var config in configs)
        {
            current ??= config.Current;
            foreach (var context in config.Contexts) if (seen.Add(context.Name)) contexts.Add(context);
        }
        return new KubeConfig(current, contexts);
    }

    /// `current-context` and `contexts` of kubeconfig YAML, in the block style kubectl writes.
    public static KubeConfig Parse(string yaml)
    {
        string? current = null;
        var contexts = new List<KubeContext>();
        bool inContexts = false, open = false;
        string name = "";
        string? cluster = null, space = null;
        int itemIndent = -1, fieldIndent = -1;

        void Flush()
        {
            if (open && name.Length > 0) contexts.Add(new KubeContext(name, cluster, space));
            (open, name, cluster, space) = (false, "", null, null);
        }

        foreach (var line in yaml.Replace("\r\n", "\n").Split('\n'))
        {
            var trimmed = line.Trim();
            if (trimmed.Length == 0 || trimmed.StartsWith('#')) continue;
            int indent = line.Length - line.TrimStart(' ').Length;
            if (indent == 0 && !trimmed.StartsWith('-'))
            {
                Flush();
                (inContexts, itemIndent) = (false, -1);
                if (KeyValue(trimmed) is { } top)
                {
                    if (top.Key == "current-context") current = string.IsNullOrEmpty(top.Value) ? null : top.Value;
                    // The flow style ([...]) is not read.
                    else if (top.Key == "contexts") inContexts = top.Value is null || !top.Value.StartsWith('[');
                }
                continue;
            }
            if (!inContexts) continue;
            var body = trimmed;
            int keyIndent = indent;
            if ((body.StartsWith("- ") || body == "-") && (itemIndent < 0 || indent == itemIndent))
            {
                Flush();
                (open, itemIndent, fieldIndent) = (true, indent, -1);
                body = body[(body == "-" ? 1 : 2)..].Trim();
                keyIndent = indent + 2;
                if (body.Length == 0) continue;
            }
            if (!open || !(indent > itemIndent || keyIndent == itemIndent + 2) || KeyValue(body) is not { } pair) continue;
            // The item's own keys sit two past the dash; the context's fields one level deeper.
            if (keyIndent == itemIndent + 2)
            {
                if (pair.Key == "name") name = pair.Value ?? "";
                continue;
            }
            if (fieldIndent < 0) fieldIndent = keyIndent;
            if (keyIndent != fieldIndent) continue;
            if (pair.Key == "cluster") cluster = pair.Value;
            else if (pair.Key == "namespace") space = pair.Value;
        }
        Flush();
        return new KubeConfig(current, contexts);
    }

    /// `key: value`, with or without quotes. The value is null for `key:` alone.
    static (string Key, string? Value)? KeyValue(string text)
    {
        int colon = text.IndexOf(':');
        if (colon < 0) return null;
        var key = text[..colon].Trim();
        var value = text[(colon + 1)..].Trim();
        if (value.IndexOf(" #", StringComparison.Ordinal) is >= 0 and var hash && !value.StartsWith('"') && !value.StartsWith('\'')) value = value[..hash].Trim();
        if (value.Length >= 2 && ((value[0] == '"' && value[^1] == '"') || (value[0] == '\'' && value[^1] == '\''))) value = value[1..^1];
        return (key, value.Length == 0 ? null : value);
    }

    /// The cluster part of a context name:
    /// EKS `arn:aws:eks:region:account:cluster/prod-eks` is `prod-eks`, GKE
    /// `gke_project_zone_cluster` is `cluster`, and Teleport's `proxy.example.com-cluster`
    /// is `cluster`. Anything else stays as it is.
    public static string ShortName(string name)
    {
        if (name.StartsWith("arn:", StringComparison.Ordinal) && name.Split('/', StringSplitOptions.RemoveEmptyEntries) is [.., var last]) return last;
        if (name.StartsWith("gke_", StringComparison.Ordinal) && name.Split('_', StringSplitOptions.RemoveEmptyEntries) is [.., var end]) return end;
        int dot = name.LastIndexOf('.');
        if (dot >= 0 && !name.Contains('/') && !name.Contains(':'))
        {
            // A host before it: the part after the last dot starts with the domain's ending.
            var tail = name[(dot + 1)..];
            int dash = tail.IndexOf('-');
            if (dash >= 0)
            {
                var (ending, cluster) = (tail[..dash], tail[(dash + 1)..]);
                if (cluster.Length > 0 && ending.Length is >= 2 and <= 12 && ending.All(char.IsLetter)) return cluster;
            }
        }
        return name;
    }
}
