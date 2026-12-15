import Foundation

/// The rules for running a command from the notch, and the shell it runs in.
///
/// It is for one-off commands whose output is worth a glance (tests, a build, git). A
/// full-screen program or one that asks questions goes to the terminal, and so does
/// anything that may change a Kubernetes cluster: the terminal is where its context
/// shows and where the production check asks.
public enum QuickCommand {
    /// Why a command is not run in the notch.
    public enum Refusal: Equatable, Sendable {
        case empty
        /// It may change a cluster: offered for copying only, as in Commands and Bookmarks.
        case cluster
        /// It needs a real terminal: the program's name.
        case needsTerminal(String)
        /// Running there would make macOS ask for access to the folder for this app.
        case guardedFolder

        public var message: String {
            switch self {
            case .empty: return "Type a command."
            case .cluster: return "This may change a cluster. Copy it and check the context in your terminal first."
            case .needsTerminal(let program): return "\(program) needs a real terminal window."
            case .guardedFolder: return "macOS guards this folder, so the command runs in your terminal."
            }
        }
    }

    /// Checked before anything starts. Aliases are not visible here; the shell checks
    /// again with them (see `script`).
    public static func refusal(_ command: String, folder: String, home: String = NSHomeDirectory()) -> Refusal? {
        if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty }
        if ShellCommand.containsClusterChange(command) { return .cluster }
        if let program = interactiveProgram(command) { return .needsTerminal(program) }
        return ProtectedFolders.mayPrompt(folder, home: home) ? .guardedFolder : nil
    }

    /// Programs that take over the screen or ask for input.
    static let interactive: Set<String> = [
        "vim", "nvim", "vi", "view", "nano", "emacs", "pico", "less", "more", "man", "top", "htop", "btop", "watch",
        "ssh", "mosh", "telnet", "ftp", "sftp", "tmux", "screen", "fzf", "lazygit", "tig", "gitui", "k9s", "lazydocker",
        "ncdu", "ranger", "mc", "passwd", "su", "login",
    ]
    /// Ones that do so only without arguments: a prompt of their own.
    static let interactiveAlone: Set<String> = [
        "python", "python3", "node", "irb", "ruby", "php", "lua", "R", "ghci", "scala", "bun", "deno", "swift", "julia",
        "zsh", "bash", "sh", "fish", "psql", "mysql", "sqlite3", "redis-cli", "mongosh", "bc",
        "claude", "codex", "gemini", "kiro-cli", "opencode", "aider",
    ]

    static func interactiveProgram(_ command: String) -> String? {
        for token in ShellCommand.tokens(command) {
            if case .word("sudo") = token { return "sudo" }
        }
        for simple in ShellCommand.simpleCommands(command, includePipelineStages: true) {
            guard let program = simple.program else { continue }
            if interactive.contains(program) || (interactiveAlone.contains(program) && simple.arguments.isEmpty) { return program }
            if ["docker", "podman", "docker-compose"].contains(program),
               simple.arguments.contains(where: { ["-it", "-ti", "-i", "-t", "--interactive", "--tty"].contains($0) }) {
                return "An interactive \(program)"
            }
        }
        return nil
    }

    // MARK: - The shell

    /// Says where the shell's own startup output ends and what it decided.
    enum Mark: String, CaseIterable {
        case start, cluster, unchecked, folder
        var bytes: Data { Data("\u{1}lcc-run:\(rawValue)\u{1}\n".utf8) }
    }

    /// A login shell with the user's aliases and PATH. Before the command runs, the
    /// hook's own check reads it with aliases expanded, so `k delete …` is caught when k
    /// means kubectl; when that check is missing nothing runs. Interactive zsh ignores
    /// SIGTERM: the trap makes Stop end the line instead of going on to its next part.
    static let script = """
    unsetopt monitor 2>/dev/null
    trap 'exit 143' TERM
    _lcc_mark() { print -rn -- $'\\x01'"lcc-run:$1"$'\\x01\\n' }
    builtin cd -q -- "$LCC_RUN_FOLDER" 2>/dev/null || { _lcc_mark folder; exit 1 }
    (( ${+functions[_lcc_prod_changes]} )) || source "$LCC_RUN_HOOK" 2>/dev/null
    (( ${+functions[_lcc_prod_changes]} )) || { _lcc_mark unchecked; exit 1 }
    _lcc_prod_changes "$LCC_RUN_COMMAND" && { _lcc_mark cluster; exit 1 }
    _lcc_mark start
    unfunction _lcc_mark
    _lcc_run=$LCC_RUN_COMMAND
    unset LCC_RUN_COMMAND LCC_RUN_FOLDER LCC_RUN_HOOK
    eval "$_lcc_run"
    """

    static func environment(command: String, folder: String, hook: String, inherited: [String: String]) -> [String: String] {
        var environment = [
            "HOME": NSHomeDirectory(), "SHELL": "/bin/zsh", "LANG": "en_US.UTF-8",
            "PATH": "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            // Plain output, and no program that waits for a key.
            "TERM": "dumb", "NO_COLOR": "1", "CLICOLOR": "0", "PAGER": "cat", "GIT_PAGER": "cat", "MANPAGER": "cat",
            "GIT_TERMINAL_PROMPT": "0",
            "LCC_RUN_COMMAND": command, "LCC_RUN_FOLDER": folder, "LCC_RUN_HOOK": hook,
        ]
        for key in ["USER", "LOGNAME", "TMPDIR", "SSH_AUTH_SOCK", "LANG"] {
            if let value = inherited[key] { environment[key] = value }
        }
        return environment
    }

    /// How a run ended.
    public enum End: Equatable, Sendable {
        case exited(Int32)
        case refused(Refusal)
        /// The shell never got to the command.
        case notRun(String)
    }

    /// Starts `command` in `folder`. `onText` and `onEnd` come on a background queue.
    public static func start(
        _ command: String, in folder: String, hook: String = AppPaths.installedHookPath,
        inherited: [String: String] = ProcessInfo.processInfo.environment,
        onText: @escaping @Sendable (TerminalText) -> Void, onEnd: @escaping @Sendable (End) -> Void
    ) throws -> CommandRun {
        // Both closures run on the run's own serial queue.
        let output = Output()
        return try CommandRun(
            executable: "/bin/zsh", arguments: ["-lic", script],
            environment: environment(command: command, folder: folder, hook: hook, inherited: inherited), folder: "/",
            onOutput: { data in if output.take(data) { onText(output.text) } },
            onEnd: { code in onEnd(output.end(code)) }
        )
    }

    /// Drops what the shell's startup files print, and keeps what the command does.
    final class Output: @unchecked Sendable {
        private var head = Data()
        private(set) var mark: Mark?
        private(set) var text = TerminalText()

        /// True when there is new text to show.
        func take(_ data: Data) -> Bool {
            if mark != nil {
                text.append(data)
                return true
            }
            head.append(data)
            for candidate in Mark.allCases {
                guard let range = head.range(of: candidate.bytes) else { continue }
                mark = candidate
                text.append(head[range.upperBound...])
                head = Data()
                return true
            }
            // A chatty startup file: the mark is near the end if it is there at all.
            if head.count > 1_000_000 { head = head.suffix(1_000) }
            return false
        }

        func end(_ code: Int32) -> End {
            switch mark {
            case .start: return .exited(code)
            case .cluster: return .refused(.cluster)
            case .folder: return .notRun("The folder is gone or can't be opened.")
            case .unchecked: return .notRun("The shell could not check the command, so it was not run.")
            case nil: return code == 143 || code == 137 ? .exited(code) : .notRun("Your shell ended before it got to the command (exit \(code)).")
            }
        }
    }
}

/// A command offered under the field: a bookmark or one that ran before.
public struct CommandSuggestion: Identifiable, Equatable, Sendable {
    public var command: String
    /// The bookmark's name.
    public var name: String?
    public var folder: String?
    public var isBookmark: Bool

    public var id: String { "\(isBookmark)|\(folder ?? "")|\(command)" }

    public init(command: String, name: String? = nil, folder: String? = nil, isBookmark: Bool = false) {
        self.command = command
        self.name = name
        self.folder = folder
        self.isBookmark = isBookmark
    }

    /// The ones that fit what is typed, bookmarks first, then the newest. Each command
    /// once per folder. Left out: ones that can't run here, and ones that look like they
    /// hold a secret, which the list and the field would show.
    public static func matching(_ query: String, bookmarks: [CommandSuggestion], recent: [CommandSuggestion], limit: Int = 5) -> [CommandSuggestion] {
        let words = query.lowercased().split(separator: " ")
        var seen: Set<String> = []
        let fits = (bookmarks + recent).filter { item in
            let text = "\(item.command) \(item.name ?? "")".lowercased()
            guard words.allSatisfy({ text.contains($0) }), item.command != query.trimmingCharacters(in: .whitespaces),
                  !item.command.contains("\n"), !ShellCommand.containsClusterChange(item.command),
                  QuickCommand.interactiveProgram(item.command) == nil, Redactor.redact(item.command) == item.command else { return false }
            return seen.insert("\(item.folder ?? "")|\(item.command)").inserted
        }
        let typed = query.lowercased()
        let first = typed.isEmpty ? [] : fits.filter { $0.command.lowercased().hasPrefix(typed) }
        return Array((first + fits.filter { item in !first.contains(item) }).prefix(limit))
    }
}
