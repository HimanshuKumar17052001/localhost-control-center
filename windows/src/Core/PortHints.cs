using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Lcc;

/// A port a command meant to listen on: named in it (`--port 3000`, `$env:PORT=3000`,
/// `-p 8080:80`), or the usual port of the dev server it runs (`Framework`: Flask 5000).
public sealed record PortHint(int Port, string? Framework = null)
{
    public bool IsNamed => Framework is null;
}

/// Which ports a failed command tried to listen on, as on the Mac (PortHints.swift). It
/// never guesses beyond the command's own words, its package script and a short list of
/// dev servers' usual ports: when none of them names a port, there is no hint.
///
/// Servers that move to the next free port when theirs is taken (Vite, Astro, Nuxt, Hugo,
/// serve) can't fail on it, so they give no hint; Vite does with `strictPort`. Clients
/// that connect to a port (`psql -p 5432`) and tools whose `-p` is a pid or a count give
/// none either.
public static partial class PortHints
{
    /// `read` gives a file of the command's folder by its relative path, or null; it is
    /// asked only for what the command needs: package.json for `npm run dev`, Vite's
    /// config for `vite`. It reads the disk, so not on the window's thread.
    public static List<PortHint> For(string command, Func<string, string?>? read = null)
    {
        read ??= _ => null;
        if (Main(command) is not { } main) return [];
        // `cd web; npm run dev` reads web\package.json.
        return Hints(main.Words, main.Variables, name => read(main.Folder.Length == 0 ? name : Path.Combine(main.Folder, name)), 0);
    }

    /// The command that does the work, with the variables set before it and the folder it
    /// went to: the last statement that is not `cd`, a variable or the like, without what
    /// is piped after it and without wrappers such as `sudo` or `cmd /c`.
    public sealed record Statement(List<string> Words, Dictionary<string, string> Variables, string Folder);

    static readonly HashSet<string> Bookkeeping =
    [
        "cd", "chdir", "sl", "set-location", "pushd", "popd", "push-location", "pop-location", "export", "set", "setx", "unset", "source", ".",
        "alias", "set-alias", "clear", "cls", "clear-host", "true", ":", "echo", "write-host", "write-output",
    ];
    static readonly Dictionary<string, HashSet<string>> Wrappers = new()
    {
        ["sudo"] = ["-u", "-g"], ["gsudo"] = ["-u", "--user"], ["env"] = ["-u"], ["time"] = [], ["nohup"] = [], ["exec"] = [], ["command"] = [], ["call"] = [],
    };

    public static Statement? Main(string command)
    {
        var variables = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        Statement? last = null;
        string folder = "";
        foreach (var part in Parts(command))
        {
            if (ClusterRule.Commands(part).FirstOrDefault() is not { Count: > 0 } words) continue;
            // $env:PORT=3000, $env:PORT = '3000', set PORT=3000, export PORT=3000
            if (Assignment(words) is { } set) { variables[set.Name] = set.Value; continue; }
            var name = ClusterRule.Name(words[0]);
            if (name is "cd" or "chdir" or "sl" or "set-location" or "pushd" or "push-location" && words.Count == 2 && !Path.IsPathRooted(words[1]) && !words[1].StartsWith('~'))
                folder = Path.Combine(folder, words[1].Replace('/', Path.DirectorySeparatorChar).Replace('\\', Path.DirectorySeparatorChar));
            if (Bookkeeping.Contains(name)) continue;
            var own = new Dictionary<string, string>(variables, StringComparer.OrdinalIgnoreCase);
            var rest = Unwrap(words, own);
            if (rest.Count > 0) last = new Statement(rest, own, folder);
        }
        return last;
    }

    /// Statements at the top level: parted by ;, &&, || and line ends, each up to its first |.
    static IEnumerable<string> Parts(string text)
    {
        var part = new StringBuilder();
        char quote = '\0';
        bool piped = false;
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            if (quote != '\0') { if (c == quote) quote = '\0'; if (!piped) part.Append(c); continue; }
            if (c is '"' or '\'') { quote = c; if (!piped) part.Append(c); continue; }
            bool twice = i + 1 < text.Length && text[i + 1] == c;
            if (c is ';' or '\n' || (c is '&' or '|' && twice))
            {
                yield return part.ToString();
                (part, piped) = (new StringBuilder(), false);
                if (twice && c is '&' or '|') i++;
                continue;
            }
            if (c == '|') { piped = true; continue; }
            if (!piped) part.Append(c);
        }
        yield return part.ToString();
    }

    static (string Name, string Value)? Assignment(List<string> words)
    {
        var first = words[0];
        if (first.StartsWith("$env:", StringComparison.OrdinalIgnoreCase))
        {
            var text = string.Join(' ', words)[5..];
            int equals = text.IndexOf('=');
            return equals > 0 ? (text[..equals].Trim(), text[(equals + 1)..].Trim()) : null;
        }
        if (ClusterRule.Name(first) is "set" or "export" && words.Count >= 2 && SimpleAssignment(words[1]) is { } pair) return pair;
        // Any other PowerShell variable: no command.
        return first.StartsWith('$') ? ("", "") : null;
    }

    static (string Name, string Value)? SimpleAssignment(string word)
    {
        int equals = word.IndexOf('=');
        return equals > 0 && (char.IsLetter(word[0]) || word[0] == '_') && word[..equals].All(c => char.IsLetterOrDigit(c) || c == '_') ? (word[..equals], word[(equals + 1)..]) : null;
    }

    /// Without sudo, env, cross-env, `cmd /c` and the like. The variables set on the way
    /// (`PORT=3000 npm run dev`, `cross-env PORT=3000 next dev`) go into `variables`.
    static List<string> Unwrap(List<string> words, Dictionary<string, string> variables)
    {
        for (int depth = 0; depth < 6 && words.Count > 0; depth++)
        {
            int start = 0;
            while (start < words.Count && SimpleAssignment(words[start]) is { } pair) { variables[pair.Name] = pair.Value; start++; }
            words = words.Skip(start).ToList();
            if (words.Count == 0) break;
            var name = ClusterRule.Name(words[0]);
            if (name == "cmd" && words.Count > 2 && words[1].ToLowerInvariant() is "/c" or "/k") { words = words.Skip(2).ToList(); continue; }
            if (name == "cross-env") { words = words.Skip(1).ToList(); continue; }
            if (!Wrappers.TryGetValue(name, out var valued)) break;
            int i = 1;
            while (i < words.Count && words[i].StartsWith('-')) if (valued.Contains(words[i++]) && i < words.Count) i++;
            words = words.Skip(i).ToList();
        }
        return words;
    }

    static readonly HashSet<string> PackageManagers = ["npm", "pnpm", "yarn", "bun"];
    static readonly HashSet<string> MovesOn = ["astro", "nuxt", "nuxi", "hugo", "serve", "live-server"];
    static readonly HashSet<string> NotListeners =
    [
        "ssh", "scp", "sftp", "mosh", "autossh", "telnet", "ftp", "rsync", "git", "psql", "pg_dump", "pg_dumpall", "pg_restore", "pg_isready", "createdb", "dropdb",
        "mysql", "mysqldump", "mysqladmin", "mariadb", "redis-cli", "valkey-cli", "mongo", "mongosh", "mongodump", "mongorestore", "cqlsh", "clickhouse-client",
        "curl", "wget", "http", "https", "xh", "grpcurl", "websocat", "wscat", "nmap", "ping", "tracert", "ps", "kill", "pkill", "taskkill", "tasklist", "netstat",
        "xargs", "parallel", "make", "ls", "dir", "cat", "type", "grep", "rg", "findstr", "find", "mkdir", "md", "cp", "copy", "mv", "move", "rm", "del", "tar", "zip",
        "unzip", "head", "tail", "sort", "ssh-keygen", "openssl", "test-netconnection", "invoke-webrequest", "invoke-restmethod", "iwr", "irm", "get-process", "stop-process",
    ];

    static List<PortHint> Hints(List<string> words, Dictionary<string, string> variables, Func<string, string?> read, int depth)
    {
        var named = new List<int>();
        if (variables.TryGetValue("PORT", out var value) && Port(value.Trim('"', '\'')) is { } fromVariable) named.Add(fromVariable);
        var program = ClusterRule.Name(words[0]);
        var args = words.Skip(1).ToList();

        if (PackageManagers.Contains(program))
        {
            var (script, passed) = ScriptName(program, args);
            // A script may run another ("dev": "npm run serve"): three levels at most.
            if (depth < 3 && script is not null && read("package.json") is { } json && Scripts(json).TryGetValue(script, out var body)
                && Main(string.Join(' ', passed.Select(Quoted).Prepend(body))) is { } inner)
            {
                var merged = new Dictionary<string, string>(inner.Variables, StringComparer.OrdinalIgnoreCase);
                foreach (var (name, setting) in variables) merged.TryAdd(name, setting);
                return Unique([.. named.Select(port => new PortHint(port)), .. Hints(inner.Words, merged, read, depth + 1)]);
            }
            named.AddRange(Explicit("", passed));
            return Unique(named.Select(port => new PortHint(port)));
        }
        // npx next dev, bundle exec rails s, uv run flask run: the program is a later word.
        if (RunProgram(program, args) is { } run)
        {
            // npx cross-env PORT=3000 next dev
            var inner = Unwrap([run.Program, .. run.Args], variables = new Dictionary<string, string>(variables, StringComparer.OrdinalIgnoreCase));
            if (inner.Count == 0) return Unique(named.Select(port => new PortHint(port)));
            if (named.Count == 0 && variables.TryGetValue("PORT", out var set) && Port(set.Trim('"', '\'')) is { } fromInner) named.Add(fromInner);
            (program, args) = (ClusterRule.Name(inner[0]), inner.Skip(1).ToList());
        }
        if (NotListeners.Contains(program) || MovesOn.Contains(program)) return [];
        if (program == "go" && args.FirstOrDefault() != "run") return [];
        if (program == "vite") return Vite(args, read);
        named.AddRange(Explicit(program, args));
        if (named.Count > 0) return Unique(named.Select(port => new PortHint(port)));
        return Default(program, args) is { } usual ? [new PortHint(usual.Port, usual.Name)] : [];
    }

    static (string Program, List<string> Args)? RunProgram(string program, List<string> args)
    {
        var rest = args.AsEnumerable();
        switch (program)
        {
            case "npx" or "bunx" or "pnpx": break;
            case "bundle" or "poetry" or "pipenv" or "uv" when args.FirstOrDefault() is "exec" or "run": rest = rest.Skip(1); break;
            default: return null;
        }
        var left = rest.SkipWhile(word => word.StartsWith('-')).ToList();
        return left.Count == 0 ? null : (ClusterRule.Name(left[0]), left.Skip(1).ToList());
    }

    /// The `scripts` of a package.json; none when it has none or isn't JSON.
    public static Dictionary<string, string> Scripts(string json)
    {
        var found = new Dictionary<string, string>();
        try
        {
            using var document = JsonDocument.Parse(json, new JsonDocumentOptions { CommentHandling = JsonCommentHandling.Skip, AllowTrailingCommas = true });
            if (document.RootElement.ValueKind == JsonValueKind.Object && document.RootElement.TryGetProperty("scripts", out var scripts) && scripts.ValueKind == JsonValueKind.Object)
                foreach (var script in scripts.EnumerateObject()) if (script.Value.ValueKind == JsonValueKind.String) found[script.Name] = script.Value.GetString()!;
        }
        catch (JsonException) { }
        return found;
    }

    /// `npm run dev -- --port 3001` gives ("dev", ["--port", "3001"]); `yarn dev` and
    /// `npm start` name their script themselves.
    static (string? Script, List<string> Passed) ScriptName(string program, List<string> args)
    {
        var words = args;
        var passed = new List<string>();
        if (words.IndexOf("--") is >= 0 and var dashes) { passed = words.Skip(dashes + 1).ToList(); words = words.Take(dashes).ToList(); }
        var positional = words.Where(word => !word.StartsWith('-')).ToList();
        if (positional.Count == 0) return (null, passed);
        var first = positional[0];
        if (first is "run" or "run-script") return (positional.Skip(1).FirstOrDefault(), passed);
        // npm runs only start, test and restart without `run`; the others any script.
        if (program == "npm") return (first is "start" or "test" or "restart" ? first : null, passed);
        // yarn and pnpm pass the flags after the script's name on as well.
        var after = words.SkipWhile(word => word != first).Skip(1).Where(word => word != "--").ToList();
        return (first, passed.Count == 0 ? after : passed);
    }

    /// Vite takes the next free port unless `strictPort` is set. Its port is the one the
    /// command names, else the config's `port:`, else 5173 (4173 for `vite preview`).
    static List<PortHint> Vite(List<string> args, Func<string, string?> read)
    {
        string? config = null;
        if (args.FindIndex(word => word is "--config" or "-c") is >= 0 and var flag && flag + 1 < args.Count) config = read(args[flag + 1]);
        else foreach (var name in (string[])["vite.config.ts", "vite.config.mts", "vite.config.js", "vite.config.mjs", "vite.config.cjs", "vite.config.cts"]) if ((config = read(name)) is not null) break;
        bool strict = args.Contains("--strictPort") || args.Contains("--strict-port") || (config is not null && StrictPort().IsMatch(config));
        if (!strict) return [];
        var named = Explicit("vite", args);
        if (named.Count > 0) return Unique(named.Select(port => new PortHint(port)));
        bool preview = args.FirstOrDefault(word => !word.StartsWith('-')) == "preview";
        return [new PortHint((preview ? null : config is null ? null : ConfigPort(config)) ?? (preview ? 4173 : 5173), "Vite")];
    }

    [GeneratedRegex(@"strictPort\s*:\s*true")]
    private static partial Regex StrictPort();
    [GeneratedRegex(@"(?<![A-Za-z_$.])port\s*:\s*(\d{2,5})")]
    private static partial Regex PortKey();

    /// The first `port: N` of a Vite config that is not inside `hmr: { }` or `preview: { }`.
    public static int? ConfigPort(string config)
    {
        foreach (Match match in PortKey().Matches(config))
        {
            if (EnclosingKey(config[..match.Index]) is "hmr" or "preview") continue;
            if (Port(match.Groups[1].Value) is { } port) return port;
        }
        return null;
    }

    /// The key of the object `before` ends inside: "hmr" at the first port of
    /// `server: { hmr: { port: 1 }, port: 2 }`, "server" at the second.
    static string? EnclosingKey(string before)
    {
        int depth = 0;
        for (int i = before.Length - 1; i >= 0; i--)
        {
            if (before[i] == '}') depth++;
            else if (before[i] == '{')
            {
                if (depth > 0) { depth--; continue; }
                int end = i - 1;
                while (end >= 0 && " \t\r\n:=".Contains(before[end])) end--;
                int start = end;
                while (start >= 0 && (char.IsLetterOrDigit(before[start]) || before[start] == '_')) start--;
                return end > start ? before[(start + 1)..(end + 1)] : null;
            }
        }
        return null;
    }

    static readonly string[] PortFlags = ["--port", "--listen", "--http-port", "--server-port", "--server.port"];

    /// Ports the words name: `--port N`, `--port=N`, `-p N`, `--bind host:N`, docker's `-p
    /// host:container`, `kubectl port-forward pod 8080:80`, Django's `runserver [host:]N`,
    /// `python -m http.server N`, `php -S localhost:8000`.
    static List<int> Explicit(string program, List<string> args)
    {
        if (program is "docker" or "podman" or "nerdctl") return Published(args);
        if (program is "kubectl" or "oc") return Forwarded(args);
        var found = new List<int>();
        for (int i = 0; i < args.Count; i++)
        {
            var arg = args[i];
            var next = i + 1 < args.Count ? args[i + 1] : null;
            if (arg.Contains('>') || arg.Contains('<')) continue;
            foreach (var flag in PortFlags) if (arg.StartsWith(flag + "=", StringComparison.Ordinal) && Port(arg[(flag.Length + 1)..]) is { } port) found.Add(port);
            if (arg is "--port" or "-p" or "-P" or "--listen" or "-l" or "--http-port" or "--server-port" or "--server.port" && next is not null && Port(next) is { } value) { found.Add(value); i++; }
            else if (arg is "--bind" or "-b" or "--host-port" && next is not null && AfterColon(next) is { } bound) { found.Add(bound); i++; }
            else if (arg.StartsWith("--bind=", StringComparison.Ordinal) && AfterColon(arg[7..]) is { } equals) found.Add(equals);
            else if (arg == "runserver" && next is not null && !next.StartsWith('-') && (AfterColon(next) ?? Port(next)) is { } django) { found.Add(django); i++; }
            else if (arg == "http.server" && next is not null && Port(next) is { } served) { found.Add(served); i++; }
            else if (arg == "-S" && next is not null && AfterColon(next) is { } php) { found.Add(php); i++; }
        }
        return found;
    }

    /// Host ports of `docker run -p`: 8080:80, 127.0.0.1:8080:80, 8080:80/udp. A bare 80
    /// is a random host port.
    static List<int> Published(List<string> args)
    {
        var found = new List<int>();
        for (int i = 0; i < args.Count; i++)
        {
            var arg = args[i];
            string? value = arg is "-p" or "--publish" && i + 1 < args.Count ? args[++i] : arg.StartsWith("--publish=", StringComparison.Ordinal) ? arg[10..] : arg.StartsWith("-p", StringComparison.Ordinal) && arg.Length > 2 && arg[1] == 'p' ? arg[2..] : null;
            if (value is null) continue;
            var parts = value.Split('/')[0].Split(':');
            if (parts.Length >= 2 && Port(parts[^2]) is { } port) found.Add(port);
        }
        return found;
    }

    /// Local ports of `kubectl port-forward <resource> 8080:80 9090`; `:80` is a random one.
    static List<int> Forwarded(List<string> args)
    {
        int verb = args.IndexOf("port-forward");
        if (verb < 0) return [];
        var found = new List<int>();
        bool resource = false;
        HashSet<string> valued = ["-n", "--namespace", "--address", "--context", "--kubeconfig", "--pod-running-timeout", "--cluster", "--user"];
        for (int i = verb + 1; i < args.Count; i++)
        {
            if (args[i].StartsWith('-')) { if (valued.Contains(args[i])) i++; continue; }
            if (!resource) { resource = true; continue; }
            if (Port(args[i].Split(':')[0]) is { } port) found.Add(port);
        }
        return found;
    }

    /// The usual port of a dev server, with its name. Only servers that fail, or stop to
    /// ask, when it is taken.
    static (int Port, string Name)? Default(string program, List<string> args)
    {
        var first = args.FirstOrDefault(word => !word.StartsWith('-'));
        switch (program)
        {
            case "next": return first is null or "dev" or "start" ? (3000, "Next.js") : null;
            case "react-scripts": return first == "start" ? (3000, "Create React App") : null;
            case "ng": return first == "serve" ? (4200, "Angular") : null;
            case "gatsby": return first == "develop" ? (8000, "Gatsby") : null;
            case "flask": return first == "run" ? (5000, "Flask") : null;
            case "rails": return first is "s" or "server" ? (3000, "Rails") : null;
            case "uvicorn" or "hypercorn" or "gunicorn" or "fastapi" or "waitress-serve": return (8000, program == "fastapi" ? "FastAPI" : program);
            case "jekyll": return first is "serve" or "s" ? (4000, "Jekyll") : null;
            case "json-server": return (3000, program);
            case "expo" or "react-native": return first == "start" ? (8081, "Metro") : null;
            case "storybook": return first == "dev" ? (6006, "Storybook") : null;
            case "start-storybook": return (6006, "Storybook");
            case "mvn" or "mvnw": return args.Contains("spring-boot:run") ? (8080, "Spring Boot") : null;
            case "gradle" or "gradlew": return args.Contains("bootRun") ? (8080, "Spring Boot") : null;
        }
        if (program is "python" or "python3" or "py" || program.StartsWith("python3.", StringComparison.Ordinal))
        {
            if (args.IndexOf("-m") is >= 0 and var module && module + 1 < args.Count)
                return args[module + 1] switch { "http.server" => (8000, "http.server"), "flask" when args.Contains("run") => (5000, "Flask"), "uvicorn" => (8000, "uvicorn"), _ => null };
            if (args.Any(word => Path.GetFileName(word.Replace('\\', '/')) == "manage.py") && args.Contains("runserver")) return (8000, "Django");
        }
        return null;
    }

    static int? Port(string text) => int.TryParse(text, out int value) && value is >= 1 and <= 65535 ? value : null;

    /// localhost:8000, 0.0.0.0:8000, :8000, [::1]:8000.
    static int? AfterColon(string text) => text.LastIndexOf(':') is >= 0 and var colon ? Port(text[(colon + 1)..]) : null;

    /// A word that reads back as itself.
    static string Quoted(string word) => word.Any(c => " \t'\";&|<>".Contains(c)) ? $"'{word.Replace("'", "''")}'" : word;

    static List<PortHint> Unique(IEnumerable<PortHint> hints) => hints.DistinctBy(hint => hint.Port).ToList();
}
