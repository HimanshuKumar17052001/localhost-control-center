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
        /// The shell had no check to read it with, so nobody knows what it does.
        case unchecked

        public var message: String {
            switch self {
            case .empty: return "Type a command."
            case .cluster: return "This may change a cluster. Copy it and check the context in your terminal first."
            case .needsTerminal(let program): return "\(program) needs a real terminal window."
            case .guardedFolder: return "macOS guards this folder, so the command runs in your terminal."
            case .unchecked: return "The shell could not check the command, so it was not run."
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

    // MARK: - Several lines

    /// What the box takes. A macOS text field measures all that follows for every line it
    /// shows: 2,000 lines froze the panel for 13 seconds, 4,000 for a minute. And a log on
    /// the clipboard is nothing to have one Return away from running.
    static let maxLines = 200
    static let maxCharacters = 16_000
    /// Lines times words that the code font has no letters for, such as emoji, Hindi or
    /// Chinese: each takes as long as some 300 plain letters.
    static let maxForeign = 5_000

    /// Why the box does not take this text. Nil when it does.
    public static func tooLong(_ text: String) -> String? {
        // A line end at the end starts no line.
        let lines = text.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 } - (text.utf8.last == 10 ? 1 : 0)
        let what: String
        if lines > maxLines {
            what = "\(lines.formatted()) lines, and this box takes up to \(maxLines)"
        } else if text.utf8.count > maxCharacters, text.count > maxCharacters {
            what = "\(text.count.formatted()) characters, and this box takes up to \(maxCharacters.formatted())"
        } else if lines * foreignWords(text) > maxForeign {
            what = "\(lines) lines with more emoji or non-Latin letters than this box can show quickly"
        } else {
            return nil
        }
        return "That would be \(what). Save it as a file and run that instead."
    }

    private static func foreignWords(_ text: String) -> Int {
        var count = 0, inside = false
        for scalar in text.unicodeScalars {
            let isForeign = scalar.value >= 0x590 && !(0x1E00...0x25FF).contains(scalar.value)
            if isForeign, !inside { count += 1 }
            inside = isForeign
        }
        return count
    }

    /// What was typed or pasted, ready to run: no "$ " prompts copied along from a guide,
    /// and no comments before the first command. Everything else stays as it is, since a
    /// line may be part of a quoted text or a here-document; the shell skips comments.
    public static func clean(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        var rest = lines.drop(while: isLayout)
        if rest.first?.hasPrefix("$ ") == true, !text.contains("<<") {
            rest = ArraySlice(rest.map { $0.hasPrefix("$ ") ? String($0.dropFirst(2)) : $0 })
        }
        // A lone comment is left to the shell, which says what it is.
        return rest.isEmpty ? lines.joined(separator: "\n") : rest.joined(separator: "\n")
    }

    /// Lines with something to run.
    public static func lineCount(_ text: String) -> Int {
        clean(text).components(separatedBy: "\n").filter { !isLayout($0) }.count
    }

    private static func isLayout(_ line: String) -> Bool {
        let start = line.drop { $0 == " " || $0 == "\t" }
        return start.isEmpty || start.hasPrefix("#")
    }

    // MARK: - The shell

    /// Says where the shell's own startup output ends and what it decided, and at the end
    /// which folder it is in. `key` is new for every run and only the shell has it, so
    /// nothing a command prints is taken for a mark.
    enum Mark: String, CaseIterable {
        case start, cluster, unchecked, folder
        func bytes(key: String) -> Data { Data("\u{1}lcc-run:\(key):\(rawValue)\u{1}\n".utf8) }
        static func end(key: String) -> Data { Data("\u{1}lcc-run:\(key):end:".utf8) }
        static let close = Data("\u{1}\n".utf8)
    }

    /// A login shell with the user's aliases and PATH. Before the command runs, the
    /// hook's own check reads it with aliases expanded, so `k delete …` is caught when k
    /// means kubectl; when that check is missing nothing runs. ClusterGuard's stand-ins then
    /// watch the tools themselves. Interactive zsh ignores SIGTERM: the trap makes Stop end the
    /// line instead of going on to its next part.
    ///
    /// Several lines run in order, each shown before its output as a terminal does, and
    /// the first that fails ends the run: what follows "cd build" must not run elsewhere.
    /// A command may span lines, so lines are added up until zsh can read them. `&&`,
    /// `||` and a backslash at the end read as complete to zsh but are not, and neither is
    /// `while read x`, unless its short form of loops is off.
    static let script = """
    unsetopt monitor 2>/dev/null
    trap 'exit 143' TERM
    _lcc_key=$LCC_RUN_KEY
    _lcc_mark() { print -rn -- $'\\x01'"lcc-run:$_lcc_key:$1"$'\\x01\\n' }
    builtin cd -q -- "$LCC_RUN_FOLDER" 2>/dev/null || { _lcc_mark folder; exit 1 }
    (( ${+functions[_lcc_prod_changes]} )) || source "$LCC_RUN_HOOK" 2>/dev/null
    (( ${+functions[_lcc_prod_changes]} )) || { _lcc_mark unchecked; exit 1 }
    \(ClusterGuard.script)
    _lcc_changes "$LCC_RUN_COMMAND" && { _lcc_mark cluster; exit 1 }
    _lcc_guard "$LCC_RUN_GUARD" || { _lcc_mark unchecked; exit 1 }
    _lcc_mark start
    _lcc_run=$LCC_RUN_COMMAND
    unset LCC_RUN_COMMAND LCC_RUN_FOLDER LCC_RUN_HOOK LCC_RUN_GUARD LCC_RUN_KEY
    _lcc_reads() {
        setopt localoptions no_short_loops
        unfunction _lcc_try 2>/dev/null
        functions[_lcc_try]=$1 2>/dev/null
        (( ${+functions[_lcc_try]} ))
    }
    [[ $_lcc_run == *$'\\n'* ]] && setopt interactive_comments
    if [[ $_lcc_run != *$'\\n'* || $_lcc_run == *'<<'* ]] || ! _lcc_reads "$_lcc_run"; then
        # Lines that can't be told apart: zsh itself ends the run at the first failure.
        [[ $_lcc_run == *$'\\n'* ]] && setopt err_exit
        eval "$_lcc_run"
        _lcc_code=$?
        unsetopt err_exit
    else
        _lcc_code=0
        _lcc_part=
        for _lcc_line in "${(@f)_lcc_run}"; do
            # Between commands, blank lines and comments are only layout.
            [[ -z $_lcc_part && ${_lcc_line//[[:blank:]]/} == (|'#'*) ]] && continue
            _lcc_part+=$_lcc_line
            # Its words without comments: "test -f x || # or else" goes on, too.
            _lcc_words=(${(Z:Cn:)_lcc_part})
            if [[ $_lcc_part == *\\\\ || ${_lcc_words[-1]-} == ('&&'|'||') ]] || ! _lcc_reads "$_lcc_part"; then
                _lcc_part+=$'\\n'
                continue
            fi
            print -r -- "$ $_lcc_part"
            # A line before may have changed the PATH.
            _lcc_front
            eval "$_lcc_part"
            _lcc_code=$?
            _lcc_part=
            (( _lcc_code == 0 )) || break
        done
        # Never complete, such as "npm test &&" at the end: zsh says so, or runs it.
        [[ -z $_lcc_part || $_lcc_code != 0 ]] || { eval "$_lcc_part"; _lcc_code=$? }
    fi
    _lcc_mark "end:$PWD"
    exit $_lcc_code
    """

    static func environment(command: String, folder: String, hook: String, guardFolder: String, key: String, inherited: [String: String]) -> [String: String] {
        var environment = [
            "HOME": NSHomeDirectory(), "SHELL": "/bin/zsh", "LANG": "en_US.UTF-8",
            "PATH": "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            // Plain output, and no program that waits for a key.
            "TERM": "dumb", "NO_COLOR": "1", "CLICOLOR": "0", "PAGER": "cat", "GIT_PAGER": "cat", "MANPAGER": "cat",
            "GIT_TERMINAL_PROMPT": "0",
            "LCC_RUN_COMMAND": command, "LCC_RUN_FOLDER": folder, "LCC_RUN_HOOK": hook, "LCC_RUN_GUARD": guardFolder, "LCC_RUN_KEY": key,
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

    /// Starts `command` in `folder`. `onText` and `onEnd` come on a background queue;
    /// `onEnd` also gets the folder the shell ended in, as `cd` changes it.
    public static func start(
        _ command: String, in folder: String, hook: String = AppPaths.installedHookPath, guardFolder: String = AppPaths.guardDirectory,
        inherited: [String: String] = ProcessInfo.processInfo.environment, key: String = UUID().uuidString,
        onText: @escaping @Sendable (TerminalText) -> Void, onEnd: @escaping @Sendable (End, String?) -> Void
    ) throws -> CommandRun {
        // Both closures run on the run's own serial queue.
        let output = Output(key: key)
        return try CommandRun(
            executable: "/bin/zsh", arguments: ["-lic", script],
            environment: environment(command: command, folder: folder, hook: hook, guardFolder: guardFolder, key: output.key, inherited: inherited), folder: "/",
            onOutput: { data in if output.take(data) { onText(output.text) } },
            onEnd: { code in
                let end = output.end(code)
                if output.flush() { onText(output.text) }
                onEnd(end, output.folder)
            }
        )
    }

    /// Drops what the shell's startup files print, and keeps what the command does.
    final class Output: @unchecked Sendable {
        /// Marks the command's output in the shell's, and names its processes (`LCC_RUN_KEY`).
        let key: String

        init(key: String = UUID().uuidString) { self.key = key }

        private var head = Data()
        private(set) var mark: Mark?
        private(set) var text = TerminalText()
        /// Where the shell was when it ended.
        private(set) var folder: String?
        /// The end of what came so far, when it may be the first part of the last mark.
        private var held = Data()

        /// True when there is new text to show.
        func take(_ data: Data) -> Bool {
            if mark != nil { return add(data) }
            head.append(data)
            for candidate in Mark.allCases {
                guard let range = head.range(of: candidate.bytes(key: key)) else { continue }
                mark = candidate
                let rest = Data(head[range.upperBound...])
                head = Data()
                _ = add(rest)
                return true
            }
            // A chatty startup file: the mark is near the end if it is there at all.
            if head.count > 1_000_000 { head = head.suffix(1_000) }
            return false
        }

        /// Text goes through; the shell's last mark gives the folder instead.
        private func add(_ data: Data) -> Bool {
            let data = held + data
            held = Data()
            let end = Mark.end(key: key)
            if let start = data.range(of: end) {
                if let close = data.range(of: Mark.close, in: start.upperBound..<data.endIndex) {
                    folder = String(decoding: data[start.upperBound..<close.lowerBound], as: UTF8.self)
                    text.append(data[..<start.lowerBound] + data[close.upperBound...])
                    return true
                }
                held = Data(data[start.lowerBound...])
                text.append(data[..<start.lowerBound])
                return true
            }
            let tail = data.suffix(end.count - 1)
            if let control = tail.lastIndex(of: 1), end.starts(with: data[control...]) { held = Data(data[control...]) }
            text.append(data.dropLast(held.count))
            return data.count > held.count
        }

        /// After the end nothing can complete a mark: what was held back is text.
        func flush() -> Bool {
            guard !held.isEmpty else { return false }
            text.append(held)
            held = Data()
            return true
        }

        func end(_ code: Int32) -> End {
            switch mark {
            case .start: return .exited(code)
            case .cluster: return .refused(.cluster)
            case .folder: return .notRun("The folder is gone or can't be opened.")
            case .unchecked: return .refused(.unchecked)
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
                  !ShellCommand.containsClusterChange(item.command),
                  QuickCommand.interactiveProgram(item.command) == nil, Redactor.redact(item.command) == item.command else { return false }
            return seen.insert("\(item.folder ?? "")|\(item.command)").inserted
        }
        let typed = query.lowercased()
        let first = typed.isEmpty ? [] : fits.filter { $0.command.lowercased().hasPrefix(typed) }
        return Array((first + fits.filter { item in !first.contains(item) }).prefix(limit))
    }
}
