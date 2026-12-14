import Foundation

/// Adds the app's hook entries to a coding agent's own config, or takes them out, only
/// when the user chooses Connect or Disconnect. Like `ZshrcEditor`: the change is shown
/// first, a copy of the file is saved (mode 0600), entries are never added twice, and
/// Disconnect removes only the app's entries.
///
/// - Claude Code: `~/.claude/settings.json`, merged into its `hooks`.
/// - Codex: `~/.codex/hooks.json`, merged. Codex runs new hooks only after the user
///   trusts them once with `/hooks`.
/// - Kiro: its own file, `~/.kiro/hooks/localhost-control-center.json`.
/// - Gemini CLI: `~/.gemini/settings.json`, merged. Status only: its hooks cannot allow.
public enum AgentConnector {
    /// Agents with a hook setup the app can write.
    public static let connectable: [AgentKind] = [.claude, .codex, .kiro, .gemini]

    /// Every command the app adds contains this, which is how Disconnect finds them.
    public static let marker = "LocalhostControlCenter/lcc-agent.zsh"

    /// Seconds the helper waits for a decision in the notch before the terminal asks.
    public static let approvalWait = 60

    public enum State: Equatable, Sendable {
        /// The agent's config folder does not exist: not installed, or never run.
        case notInstalled
        case notConnected
        case connected
        /// Connected by an earlier version: Connect again adds the hooks added since.
        case outdated
        case problem(String)
    }

    public enum ConnectError: Error, Equatable, LocalizedError {
        case notInstalled(AgentKind)
        case unreadable(String)
        case writeFailed(String)

        public var errorDescription: String? {
            switch self {
            case .notInstalled(let agent): return "\(agent.displayName) has no config folder yet. Run it once, then connect."
            case .unreadable(let reason): return reason
            case .writeFailed(let reason): return "Could not write the config: \(reason)"
            }
        }
    }

    /// One hook the app registers.
    public struct Entry: Equatable, Sendable {
        public var event: String
        public var matcher: String?
        /// Seconds (milliseconds for Gemini CLI are converted when written).
        public var timeout: Int
    }

    // MARK: - Where and what

    public static func configDirectory(for agent: AgentKind, home: String = NSHomeDirectory()) -> String {
        let name: String
        switch agent {
        case .claude: name = ".claude"
        case .codex: name = ".codex"
        case .kiro: name = ".kiro"
        case .gemini: name = ".gemini"
        case .cursor: name = ".cursor"
        }
        return (home as NSString).appendingPathComponent(name)
    }

    public static func configPath(for agent: AgentKind, home: String = NSHomeDirectory()) -> String {
        let directory = configDirectory(for: agent, home: home)
        switch agent {
        case .claude, .gemini: return (directory as NSString).appendingPathComponent("settings.json")
        case .codex: return (directory as NSString).appendingPathComponent("hooks.json")
        case .kiro: return (directory as NSString).appendingPathComponent("hooks/localhost-control-center.json")
        case .cursor: return (directory as NSString).appendingPathComponent("hooks.json")
        }
    }

    /// The command a hook runs. `$HOME` is expanded by the shell the agent runs it in.
    public static func command(agent: AgentKind, event: String) -> String {
        #"/bin/zsh -f "$HOME/Library/Application Support/LocalhostControlCenter/lcc-agent.zsh" "# + "\(agent.rawValue) \(event)"
    }

    /// The hooks registered for an agent. `newerClaude` adds the events Claude Code
    /// 2.1.335 and later know (StopFailure, Interrupt); older versions might reject them.
    public static func entries(for agent: AgentKind, newerClaude: Bool = false) -> [Entry] {
        let permission = Entry(event: "PermissionRequest", matcher: "*", timeout: approvalWait + 30)
        // After a tool runs: a prompt answered in the terminal leaves the notch at once.
        let afterTool = Entry(event: "PostToolUse", matcher: "*", timeout: 10)
        switch agent {
        case .claude:
            var list = [
                Entry(event: "SessionStart", matcher: nil, timeout: 10),
                Entry(event: "UserPromptSubmit", matcher: nil, timeout: 10),
                permission,
                afterTool,
                Entry(event: "Notification", matcher: "", timeout: 10),
                Entry(event: "Stop", matcher: nil, timeout: 10),
                Entry(event: "SessionEnd", matcher: nil, timeout: 5),
            ]
            if newerClaude {
                list.insert(Entry(event: "StopFailure", matcher: nil, timeout: 10), at: 6)
                list.insert(Entry(event: "Interrupt", matcher: nil, timeout: 5), at: 7)
            }
            return list
        case .codex:
            return [
                Entry(event: "SessionStart", matcher: nil, timeout: 10),
                Entry(event: "UserPromptSubmit", matcher: nil, timeout: 10),
                permission,
                afterTool,
                Entry(event: "Stop", matcher: nil, timeout: 10),
                // Codex caps these two at 3 seconds.
                Entry(event: "Interrupt", matcher: nil, timeout: 3),
                Entry(event: "SessionEnd", matcher: nil, timeout: 3),
            ]
        case .kiro:
            return [
                Entry(event: "SessionStart", matcher: nil, timeout: 10),
                Entry(event: "UserPromptSubmit", matcher: nil, timeout: 10),
                Entry(event: "PermissionRequest", matcher: nil, timeout: approvalWait + 30),
                Entry(event: "PostToolUse", matcher: nil, timeout: 10),
                Entry(event: "Stop", matcher: nil, timeout: 10),
                Entry(event: "SessionEnd", matcher: nil, timeout: 5),
            ]
        case .gemini:
            return [
                Entry(event: "SessionStart", matcher: nil, timeout: 10),
                Entry(event: "BeforeAgent", matcher: nil, timeout: 10),
                Entry(event: "Notification", matcher: nil, timeout: 10),
                Entry(event: "AfterAgent", matcher: nil, timeout: 10),
                Entry(event: "SessionEnd", matcher: nil, timeout: 5),
            ]
        case .cursor:
            return []
        }
    }

    /// True for Claude Code 2.1.335 and later ("2.1.346 (Claude Code)").
    public static func isNewerClaude(versionOutput: String?) -> Bool {
        guard let first = versionOutput?.split(separator: " ").first else { return false }
        let parts = first.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 3 else { return false }
        return (parts[0], parts[1], parts[2]) >= (2, 1, 335)
    }

    /// `claude --version` from the usual install places, or nil when Claude Code is
    /// not found or does not answer within 5 seconds.
    public static func claudeVersionOutput(home: String = NSHomeDirectory()) -> String? {
        let candidates = ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                          "\(home)/.claude/local/claude", "\(home)/.npm-global/bin/claude"]
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }),
              let output = try? ProcessRunner.run(executable: binary, arguments: ["--version"], timeout: 5),
              output.status == 0 else { return nil }
        return output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - State

    public static func state(of agent: AgentKind, home: String = NSHomeDirectory()) -> State {
        guard connectable.contains(agent) else { return .notConnected }
        guard FileManager.default.fileExists(atPath: configDirectory(for: agent, home: home)) else { return .notInstalled }
        let path = configPath(for: agent, home: home)
        guard FileManager.default.fileExists(atPath: path) else { return .notConnected }
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return .problem("\(display(path, home: home)) could not be read.") }
        // JSON may write "/" as "\/" (a tool that rewrote the file); read it either way.
        let text = raw.replacingOccurrences(of: "\\/", with: "/")
        guard text.contains(marker) else { return .notConnected }
        // The PostToolUse hook came with 0.3.1; without it a prompt answered in the terminal
        // stays in the notch until its time is up. The app's commands end in "<agent> <event>".
        if [.claude, .codex, .kiro].contains(agent), !text.contains("\(agent.rawValue) PostToolUse") {
            return .outdated
        }
        return .connected
    }

    // MARK: - Connect and disconnect

    /// Adds the app's hooks. Returns the backup's path, or nil when there was no file.
    @discardableResult
    public static func connect(_ agent: AgentKind, home: String = NSHomeDirectory(), newerClaude: Bool = false, now: Date = Date()) throws -> String? {
        guard connectable.contains(agent) else { throw ConnectError.unreadable("\(agent.displayName) cannot be connected yet.") }
        guard FileManager.default.fileExists(atPath: configDirectory(for: agent, home: home)) else { throw ConnectError.notInstalled(agent) }
        let path = configPath(for: agent, home: home)
        let entries = entries(for: agent, newerClaude: newerClaude)

        if agent == .kiro {
            // The app's own file: written whole, nothing of Kiro's is touched.
            let hooks: [[String: Any]] = entries.map { entry in
                ["name": "Localhost Control Center: \(entry.event)", "trigger": entry.event,
                 "action": ["type": "command", "command": command(agent: agent, event: entry.event)],
                 "timeout": entry.timeout, "enabled": true]
            }
            let directory = (path as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try write(["version": "v1", "hooks": hooks], to: path, permissions: 0o644)
            return nil
        }

        let existing = try readObject(path, home: home)
        var settings = existing ?? [:]
        var hooks = (settings["hooks"] as? [String: Any]) ?? [:]
        if settings["hooks"] != nil, !(settings["hooks"] is [String: Any]) {
            throw ConnectError.unreadable("\(display(path, home: home)) has a \"hooks\" value that is not an object, so the app leaves it alone.")
        }
        // Remove earlier entries first, so connecting again replaces them instead of adding twice.
        hooks = withoutOurs(hooks)
        for entry in entries {
            var handler: [String: Any] = ["type": "command", "command": command(agent: agent, event: entry.event)]
            handler["timeout"] = agent == .gemini ? entry.timeout * 1000 : entry.timeout
            if agent == .gemini { handler["name"] = "localhost-control-center-\(entry.event)" }
            var group: [String: Any] = ["hooks": [handler]]
            if let matcher = entry.matcher { group["matcher"] = matcher }
            var list = (hooks[entry.event] as? [Any]) ?? []
            list.append(group)
            hooks[entry.event] = list
        }
        settings["hooks"] = hooks
        let backup = existing == nil ? nil : try saveBackup(of: path, now: now)
        try write(settings, to: path, permissions: existing == nil ? 0o644 : nil)
        return backup
    }

    /// Takes out the app's hooks, and nothing else. Returns the backup's path, or nil
    /// when nothing had to change.
    @discardableResult
    public static func disconnect(_ agent: AgentKind, home: String = NSHomeDirectory(), now: Date = Date()) throws -> String? {
        let path = configPath(for: agent, home: home)
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        if agent == .kiro {
            try FileManager.default.removeItem(atPath: path)
            return nil
        }
        guard var settings = try readObject(path, home: home),
              let hooks = settings["hooks"] as? [String: Any] else { return nil }
        let kept = withoutOurs(hooks)
        guard NSDictionary(dictionary: kept) != NSDictionary(dictionary: hooks) else { return nil }
        let backup = try saveBackup(of: path, now: now)
        if kept.isEmpty { settings.removeValue(forKey: "hooks") } else { settings["hooks"] = kept }
        try write(settings, to: path, permissions: nil)
        return backup
    }

    /// The hooks without any handler whose command is the app's; groups and events
    /// left empty go too.
    static func withoutOurs(_ hooks: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (event, value) in hooks {
            guard let groups = value as? [Any] else { result[event] = value; continue }
            var keptGroups: [Any] = []
            for group in groups {
                guard var object = group as? [String: Any], let handlers = object["hooks"] as? [Any] else {
                    keptGroups.append(group)
                    continue
                }
                let keptHandlers = handlers.filter { handler in
                    !(((handler as? [String: Any])?["command"] as? String)?.contains(marker) ?? false)
                }
                if keptHandlers.count == handlers.count { keptGroups.append(group); continue }
                if keptHandlers.isEmpty { continue }
                object["hooks"] = keptHandlers
                keptGroups.append(object)
            }
            if !keptGroups.isEmpty { result[event] = keptGroups }
        }
        return result
    }

    // MARK: - Files

    /// The file's JSON object, or nil when there is no file. A file that is not a JSON
    /// object throws, so it is never overwritten.
    private static func readObject(_ path: String, home: String) throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let data = FileManager.default.contents(atPath: path) else {
            throw ConnectError.unreadable("\(display(path, home: home)) could not be read.")
        }
        guard data.count <= 5_000_000 else {
            throw ConnectError.unreadable("\(display(path, home: home)) is unusually large, so the app leaves it alone.")
        }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ConnectError.unreadable("\(display(path, home: home)) is not valid JSON, so the app leaves it alone. Fix it, then connect again.")
        }
        return object
    }

    private static func write(_ object: [String: Any], to path: String, permissions: Int?) throws {
        do {
            var data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            data.append(0x0A)
            let target = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            let existing = (try? FileManager.default.attributesOfItem(atPath: target.path))?[.posixPermissions]
            try data.write(to: target, options: .atomic)
            if let mode = existing ?? permissions.map({ NSNumber(value: $0) }) {
                try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: target.path)
            }
        } catch {
            throw ConnectError.writeFailed(error.localizedDescription)
        }
    }

    private static func saveBackup(of path: String, now: Date) throws -> String {
        guard let data = FileManager.default.contents(atPath: path) else { throw ConnectError.writeFailed("the backup could not be read") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = "\(path).lcc-backup-\(formatter.string(from: now))"
        var candidate = base
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate) {
            candidate = "\(base)-\(counter)"
            counter += 1
        }
        guard FileManager.default.createFile(atPath: candidate, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw ConnectError.writeFailed("the backup could not be saved")
        }
        return candidate
    }

    static func display(_ path: String, home: String) -> String {
        path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
