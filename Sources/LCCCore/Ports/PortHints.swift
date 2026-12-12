import Foundation

/// A port a command meant to listen on: named in the command (`--port 3000`, `PORT=3000`,
/// `-p 8080:80`), or the usual port of the dev server it runs (Flask 5000, Rails 3000).
public struct PortHint: Hashable, Sendable {
    public enum Source: Hashable, Sendable {
        case named
        case frameworkDefault(String)
    }

    public var port: UInt16
    public var source: Source

    public init(port: UInt16, source: Source) {
        self.port = port
        self.source = source
    }

    public var isNamed: Bool { source == .named }
}

/// Reads which ports a failed command tried to listen on. It never guesses beyond the
/// command's own words, its package script and a short list of dev servers' default
/// ports: if none of them names a port, there is no hint.
///
/// Servers that move to the next free port when theirs is taken (Vite, Astro, Nuxt,
/// Hugo, serve) cannot fail on a clash, so they give no hint. Vite does fail when
/// `strictPort` is set, on the command line or in its config. Clients that connect to a
/// port (`psql -p 5432`, `redis-cli -p 6379`) and tools whose `-p` means a pid or a
/// count (`ps -p`, `xargs -P`) give no hint either.
public enum PortHints {
    /// `read` returns a file from the command's folder by name, or nil. It is called
    /// only for the files the command needs: package.json for `npm run dev`, the Vite
    /// config for `vite`. Call this off the main thread.
    public static func hints(for command: String, read: (String) -> String? = { _ in nil }) -> [PortHint] {
        guard let simple = ShellCommand.main(command) else { return [] }
        return hints(simple, read: read, depth: 0)
    }

    /// The `scripts` of a package.json; empty when the file has none or does not parse.
    public static func packageScripts(json: Data) -> [String: String] {
        struct Package: Decodable { var scripts: [String: String]? }
        return (try? JSONDecoder().decode(Package.self, from: json))?.scripts ?? [:]
    }

    // MARK: - Internal

    static let packageManagers: Set<String> = ["npm", "pnpm", "yarn", "bun"]

    /// Servers that take the next free port instead of failing.
    static let movesToFreePort: Set<String> = ["astro", "nuxt", "nuxi", "hugo", "serve", "live-server"]

    /// Programs whose port flags name a port they connect to, or whose `-p` is a pid, a
    /// count or a prompt. None of them listens.
    static let notListeners: Set<String> = [
        "ssh", "scp", "sftp", "mosh", "autossh", "telnet", "ftp", "rsync", "git",
        "psql", "pg_dump", "pg_dumpall", "pg_restore", "pg_isready", "createdb", "dropdb",
        "mysql", "mysqldump", "mysqladmin", "mariadb", "redis-cli", "valkey-cli",
        "mongo", "mongosh", "mongodump", "mongorestore", "cqlsh", "clickhouse-client",
        "curl", "wget", "http", "https", "xh", "grpcurl", "websocat", "wscat", "nmap", "ping",
        "ps", "lsof", "kill", "pkill", "pgrep", "top", "htop", "sample", "lldb", "gdb",
        "xargs", "parallel", "make", "ls", "cat", "grep", "rg", "find", "mkdir", "cp", "mv",
        "rm", "tar", "zip", "unzip", "head", "tail", "sort", "ssh-keygen", "openssl"
    ]

    /// The program a runner starts: `npx -y next dev` gives next, `bundle exec rails s`
    /// rails, `uv run flask run` flask.
    static func runProgram(program: String, args: [String]) -> (program: String, args: [String])? {
        var rest = args[...]
        switch program {
        case "npx", "bunx", "pnpx":
            break
        case "bundle", "poetry", "pipenv", "uv":
            guard let verb = rest.first, verb == "exec" || verb == "run" else { return nil }
            rest = rest.dropFirst()
        default:
            return nil
        }
        while let flag = rest.first, flag.hasPrefix("-") { rest = rest.dropFirst() }
        guard let first = rest.first else { return nil }
        return ((first as NSString).lastPathComponent, Array(rest.dropFirst()))
    }

    static func hints(_ simple: ShellCommand.Simple, read: (String) -> String?, depth: Int) -> [PortHint] {
        var named: [UInt16] = []
        if let value = simple.assignments["PORT"], let port = port(value) { named.append(port) }
        guard var program = simple.program else { return unique(named.map(namedHint)) }
        var args = simple.arguments

        // A package script: read the script's own command, with the flags after `--`.
        if packageManagers.contains(program) {
            let (script, passed) = scriptName(program: program, args: args)
            // A script may run another one ("dev": "npm run serve"); three levels at most.
            if depth < 3, let script,
               let json = read("package.json"),
               let body = packageScripts(json: Data(json.utf8))[script],
               let inner = ShellCommand.main(([body] + passed.map(quoted)).joined(separator: " ")) {
                return unique(named.map(namedHint) + hints(inner, read: read, depth: depth + 1))
            }
            // A script that cannot be read: only the ports its flags name.
            named += explicitPorts(program: "", args: passed)
            return unique(named.map(namedHint))
        }
        // npx next dev, bundle exec rails s, uv run flask run: the program is a later word.
        if let inner = runProgram(program: program, args: args) {
            program = inner.program
            args = inner.args
        }
        if notListeners.contains(program) || movesToFreePort.contains(program) { return [] }
        if program == "go", args.first != "run" { return [] }
        if program == "vite" { return viteHints(args: args, read: read) }

        named += explicitPorts(program: program, args: args)
        if !named.isEmpty { return unique(named.map(namedHint)) }
        if let (port, name) = defaultPort(program: program, args: args) {
            return [PortHint(port: port, source: .frameworkDefault(name))]
        }
        return []
    }

    static func namedHint(_ port: UInt16) -> PortHint { PortHint(port: port, source: .named) }

    /// Vite takes the next free port unless `strictPort` is set, so only a strict Vite
    /// can fail on a clash. Its port is the one the command names, else the config's
    /// `port:`, else 5173 (4173 for `vite preview`).
    static func viteHints(args: [String], read: (String) -> String?) -> [PortHint] {
        let config = viteConfig(args: args, read: read)
        let strict = args.contains("--strictPort") || args.contains("--strict-port")
            || config.map { $0.range(of: #"strictPort\s*:\s*true"#, options: .regularExpression) != nil } == true
        guard strict else { return [] }
        let named = explicitPorts(program: "vite", args: args)
        if !named.isEmpty { return unique(named.map(namedHint)) }
        let isPreview = args.first { !$0.hasPrefix("-") } == "preview"
        let port = (isPreview ? nil : config.flatMap(configPort)) ?? (isPreview ? 4173 : 5173)
        return [PortHint(port: port, source: .frameworkDefault("Vite"))]
    }

    static let viteConfigNames = [
        "vite.config.ts", "vite.config.mts", "vite.config.js", "vite.config.mjs", "vite.config.cjs", "vite.config.cts"
    ]

    static func viteConfig(args: [String], read: (String) -> String?) -> String? {
        if let flag = args.firstIndex(where: { $0 == "--config" || $0 == "-c" }), flag + 1 < args.count {
            return read(args[flag + 1])
        }
        for name in viteConfigNames {
            if let text = read(name) { return text }
        }
        return nil
    }

    /// The first `port: N` of a Vite config that is not inside `hmr: { }` or
    /// `preview: { }`.
    static func configPort(_ config: String) -> UInt16? {
        guard let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z_$.])port\s*:\s*(\d{2,5})"#) else { return nil }
        let text = config as NSString
        for match in regex.matches(in: config, range: NSRange(location: 0, length: text.length)) {
            guard let range = Range(match.range, in: config) else { continue }
            let key = enclosingKey(config[..<range.lowerBound])
            if key == "hmr" || key == "preview" { continue }
            if let value = port(text.substring(with: match.range(at: 1))) { return value }
        }
        return nil
    }

    /// The key of the object literal that `before` ends inside: for
    /// `server: { hmr: { port: 1 }, port: 2 }`, "hmr" at the first port and "server" at
    /// the second.
    static func enclosingKey(_ before: Substring) -> String? {
        var depth = 0
        var index = before.endIndex
        while index > before.startIndex {
            index = before.index(before: index)
            let character = before[index]
            if character == "}" {
                depth += 1
            } else if character == "{" {
                if depth > 0 {
                    depth -= 1
                    continue
                }
                // The name before `: {` or ` = {`.
                let head = before[..<index].reversed().drop { " \t\n:=".contains($0) }
                let name = head.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                return name.isEmpty ? nil : String(name.reversed())
            }
        }
        return nil
    }

    /// `npm run dev -- --port 3001` gives ("dev", ["--port", "3001"]); `yarn dev` and
    /// `npm start` name their script directly.
    static func scriptName(program: String, args: [String]) -> (String?, [String]) {
        var words = args
        var passed: [String] = []
        if let dashes = words.firstIndex(of: "--") {
            passed = Array(words[words.index(after: dashes)...])
            words = Array(words[..<dashes])
        }
        let positional = words.filter { !$0.hasPrefix("-") }
        guard let first = positional.first else { return (nil, passed) }
        if first == "run" || first == "run-script" {
            return (positional.dropFirst().first, passed)
        }
        // npm only runs start, test and restart without `run`; the others run any script.
        if program == "npm" {
            return (["start", "test", "restart"].contains(first) ? first : nil, passed)
        }
        // yarn and pnpm forward flags after the script name too.
        let afterScript = words.drop { $0 != first }.dropFirst().filter { $0 != "--" }
        return (first, passed.isEmpty ? Array(afterScript) : passed)
    }

    /// Ports the arguments name: `--port N`, `--port=N`, `-p N`, `--bind host:N`, docker's
    /// `-p host:container`, `kubectl port-forward pod 8080:80`, Django's
    /// `runserver [host:]N`, `python -m http.server N`.
    static func explicitPorts(program: String, args: [String]) -> [UInt16] {
        if ["docker", "podman", "nerdctl"].contains(program) { return publishedPorts(args) }
        if program == "kubectl" || program == "oc" { return forwardedPorts(args) }
        var found: [UInt16] = []
        var index = 0
        while index < args.count {
            let arg = args[index]
            let next = index + 1 < args.count ? args[index + 1] : nil
            defer { index += 1 }
            if arg.contains(">") || arg.contains("<") { continue }
            for flag in ["--port", "--listen", "--http-port", "--server-port", "--server.port"] where arg.hasPrefix(flag + "=") {
                if let port = port(String(arg.dropFirst(flag.count + 1))) { found.append(port) }
            }
            if ["--port", "-p", "-P", "--listen", "-l", "--http-port", "--server-port", "--server.port"].contains(arg),
               let next, let port = port(next) {
                found.append(port)
                index += 1
            } else if ["--bind", "-b", "--host-port"].contains(arg), let next, let port = portAfterColon(next) {
                found.append(port)
                index += 1
            } else if arg.hasPrefix("--bind="), let port = portAfterColon(String(arg.dropFirst(7))) {
                found.append(port)
            } else if arg == "runserver", let next, !next.hasPrefix("-"), let port = portAfterColon(next) ?? port(next) {
                found.append(port)
                index += 1
            } else if arg == "http.server", let next, let port = port(next) {
                found.append(port)
                index += 1
            } else if arg == "-S", let next, let port = portAfterColon(next) {
                // php -S localhost:8000
                found.append(port)
                index += 1
            }
        }
        return found
    }

    /// Host ports of `docker run -p`: "8080:80", "127.0.0.1:8080:80", "8080:80/udp".
    static func publishedPorts(_ args: [String]) -> [UInt16] {
        var found: [UInt16] = []
        var index = 0
        while index < args.count {
            let arg = args[index]
            defer { index += 1 }
            if arg == "-p" || arg == "--publish", index + 1 < args.count {
                if let port = dockerHostPort(args[index + 1]) { found.append(port) }
                index += 1
            } else if arg.hasPrefix("--publish="), let port = dockerHostPort(String(arg.dropFirst(10))) {
                found.append(port)
            } else if arg.hasPrefix("-p"), arg.count > 2, let port = dockerHostPort(String(arg.dropFirst(2))) {
                found.append(port)
            }
        }
        return found
    }

    /// Local ports of `kubectl port-forward <resource> 8080:80 9090`; `:80` picks a
    /// random local port and is skipped.
    static func forwardedPorts(_ args: [String]) -> [UInt16] {
        guard let verb = args.firstIndex(of: "port-forward") else { return [] }
        var found: [UInt16] = []
        var sawResource = false
        var index = verb + 1
        let takesValue: Set<String> = ["-n", "--namespace", "--address", "--context", "--kubeconfig", "--pod-running-timeout", "--cluster", "--user"]
        while index < args.count {
            let arg = args[index]
            defer { index += 1 }
            if arg.hasPrefix("-") {
                if takesValue.contains(arg) { index += 1 }
                continue
            }
            guard sawResource else {
                sawResource = true
                continue
            }
            let local = arg.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            if let port = port(local) { found.append(port) }
        }
        return found
    }

    /// The usual port of a dev server the command runs, with its name. Only servers
    /// that fail, or stop to ask, when that port is taken.
    static func defaultPort(program: String, args: [String]) -> (UInt16, String)? {
        let first = args.first { !$0.hasPrefix("-") }
        switch program {
        case "next": return (first == nil || first == "dev" || first == "start") ? (3000, "Next.js") : nil
        case "react-scripts": return first == "start" ? (3000, "Create React App") : nil
        case "ng": return first == "serve" ? (4200, "Angular") : nil
        case "gatsby": return first == "develop" ? (8000, "Gatsby") : nil
        case "flask": return first == "run" ? (5000, "Flask") : nil
        case "rails": return (first == "s" || first == "server") ? (3000, "Rails") : nil
        case "uvicorn", "hypercorn", "gunicorn", "fastapi": return (8000, program == "fastapi" ? "FastAPI" : program)
        case "jekyll": return (first == "serve" || first == "s") ? (4000, "Jekyll") : nil
        case "json-server": return (3000, program)
        case "expo", "react-native": return first == "start" ? (8081, "Metro") : nil
        case "storybook": return first == "dev" ? (6006, "Storybook") : nil
        case "start-storybook": return (6006, "Storybook")
        case "mvn", "mvnw": return args.contains("spring-boot:run") ? (8080, "Spring Boot") : nil
        case "gradle", "gradlew": return args.contains("bootRun") ? (8080, "Spring Boot") : nil
        default:
            break
        }
        if program.hasPrefix("python") {
            if let module = args.firstIndex(of: "-m"), module + 1 < args.count {
                switch args[module + 1] {
                case "http.server": return (8000, "http.server")
                case "flask": return args.contains("run") ? (5000, "Flask") : nil
                case "uvicorn": return (8000, "uvicorn")
                default: return nil
                }
            }
            if args.contains(where: { ($0 as NSString).lastPathComponent == "manage.py" }), args.contains("runserver") {
                return (8000, "Django")
            }
        }
        return nil
    }

    static func port(_ text: String) -> UInt16? {
        guard let value = Int(text), (1...65535).contains(value) else { return nil }
        return UInt16(value)
    }

    /// "localhost:8000", "0.0.0.0:8000", ":8000" or "[::1]:8000" give 8000.
    static func portAfterColon(_ text: String) -> UInt16? {
        guard let colon = text.lastIndex(of: ":") else { return nil }
        return port(String(text[text.index(after: colon)...]))
    }

    /// docker -p values: "8080:80" and "127.0.0.1:8080:80" give 8080 (the host port);
    /// "8080:80/udp" ignores the protocol. A bare "80" publishes container port 80 on a
    /// random host port, so it gives nothing.
    static func dockerHostPort(_ value: String) -> UInt16? {
        let bare = value.split(separator: "/").first.map(String.init) ?? value
        let parts = bare.split(separator: ":").map(String.init)
        guard parts.count >= 2 else { return nil }
        return port(parts[parts.count - 2])
    }

    /// A word ready to be read back by `ShellCommand`: quoted when it holds a space or
    /// a shell character.
    static func quoted(_ word: String) -> String {
        guard word.contains(where: { " \t'\"\\;&|<>".contains($0) }) else { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func unique(_ hints: [PortHint]) -> [PortHint] {
        var seen: Set<UInt16> = []
        return hints.filter { seen.insert($0.port).inserted }
    }
}
