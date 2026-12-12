import Foundation

/// A dev server that kept running after the terminal it was started from went away
/// (`nohup npm run dev &`, then the tab was closed).
public struct LeftRunningServer: Hashable, Sendable {
    public var pid: Int32
    public var startedAt: Date
    /// The server's folder ("~/web"); its last part titles the row.
    public var folder: String
    /// "next dev", "node server.js".
    public var shortCommand: String

    public init(pid: Int32, startedAt: Date, folder: String, shortCommand: String) {
        self.pid = pid
        self.startedAt = startedAt
        self.folder = folder
        self.shortCommand = shortCommand
    }

    /// Identifies this run of the server: a kept server shows again once it restarts
    /// (new pid or start time).
    public var keepKey: String { LeftRunning.keepKey(pid: pid, startedAt: startedAt) }

    /// "web".
    public var projectName: String { (folder as NSString).lastPathComponent }
}

/// Tells left-running dev servers apart from everything else that listens with no
/// terminal: launchd and Homebrew services, apps and their helpers, editors.
///
/// A listener is left running when it runs a known dev runtime, has no controlling
/// terminal, and its chain of parents up to launchd (pid 1) has no terminal either and
/// starts with a dev tool or a shell that runs in a project folder. A service started by
/// launchd runs in `/`; an app's helpers hang under the app, whose executable is in an
/// app bundle.
public enum LeftRunning {
    /// What the listener itself must be.
    static let runtimes: Set<String> = [
        "node", "nodejs", "bun", "deno", "python", "ruby", "java", "php", "beam.smp", "dotnet"
    ]
    /// What may start the orphaned chain, besides the runtimes.
    static let starters: Set<String> = [
        "npm", "npx", "yarn", "pnpm", "pnpx", "bunx", "sh", "bash", "zsh", "dash", "fish",
        "make", "go", "cargo", "uv", "poetry", "pipenv", "rails", "bundle", "foreman", "overmind", "honcho", "concurrently"
    ]
    static let maxDepth = 8

    /// "python3.12" counts as python, "Python" (the framework binary) too.
    static func isRuntime(_ name: String) -> Bool {
        let name = name.lowercased()
        if runtimes.contains(name) { return true }
        return name.hasPrefix("python") || name.hasPrefix("node")
    }

    /// A `go run` server is a binary built in Go's temporary folder.
    static func isGoRunBinary(_ commandLine: String?) -> Bool {
        commandLine?.contains("/go-build") == true && commandLine?.contains("/exe/") == true
    }

    /// The server if `port`'s process is left running. `info` and `cwd` read a process
    /// (`ProcessInfoReader`); `isKillable` is false for runtimes' forwarders, system
    /// services and this app (the Ports tab's own classification).
    public static func server(
        for port: ListeningPort,
        isKillable: Bool,
        info: (Int32) -> ProcessBSDInfo?,
        cwd: (Int32) -> String?,
        ownUID: uid_t = getuid()
    ) -> LeftRunningServer? {
        guard isKillable, port.pid > 1, let commandLine = port.commandLine, !commandLine.isEmpty else { return nil }
        guard isRuntime(port.displayName) || isRuntime(port.processName) || isGoRunBinary(commandLine) else { return nil }
        guard let own = info(port.pid), own.uid == ownUID, !own.hasTerminal else { return nil }
        guard let folder = cwd(port.pid), folder != "/" else { return nil }

        // Up the parents to launchd: none may have a terminal, and the top one must be a
        // dev tool or shell working in a project folder, not an app or a launchd job.
        var top = (pid: port.pid, info: own)
        var depth = 0
        while top.info.ppid != 1 {
            depth += 1
            guard depth <= maxDepth, top.info.ppid > 1, let parent = info(top.info.ppid), !parent.hasTerminal else { return nil }
            top = (top.info.ppid, parent)
        }
        if top.pid != port.pid {
            let name = top.info.name.lowercased()
            guard isRuntime(name) || starters.contains(name) else { return nil }
            guard let topFolder = cwd(top.pid), topFolder != "/" else { return nil }
        }
        return LeftRunningServer(pid: port.pid, startedAt: own.startedAt, folder: folder, shortCommand: shortCommand(commandLine))
    }

    public static func keepKey(pid: Int32, startedAt: Date) -> String {
        "\(pid):\(Int(startedAt.timeIntervalSince1970))"
    }

    /// The command without paths, at most three words: "next dev" for
    /// `/opt/homebrew/bin/node /Users/me/web/node_modules/.bin/next dev`,
    /// "node server.js", "python -m http.server".
    public static func shortCommand(_ commandLine: String) -> String {
        var words = commandLine.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return commandLine }
        // node running a tool from node_modules/.bin reads as the tool.
        if words.count > 1, isRuntime((words[0] as NSString).lastPathComponent), words[1].contains("/node_modules/") {
            words.removeFirst()
        }
        let short = words.prefix(3).map { word -> String in
            guard word.contains("/") else { return word }
            return (word as NSString).lastPathComponent
        }
        var text = short.joined(separator: " ")
        if let first = short.first, first.hasPrefix("Python") {
            text = "python" + text.dropFirst(first.count)
        }
        return text
    }
}
