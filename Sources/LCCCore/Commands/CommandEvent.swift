import Foundation

/// A shell command that ran longer than the hook's threshold and has finished.
/// JSON shape (one line, sent by shell/lcc.zsh):
/// `{"type":"command_finished","command":"npm test","exit_code":0,"duration":134.2,
///   "cwd":"/Users/me/app","term_program":"iTerm.app","shell_pid":4242,"finished_at":1733900000.5}`
/// Optional: `"quick":true`, `"prod_context":"prod-eks"`, `"cluster_change":true`.
public struct CommandEvent: Codable, Hashable, Sendable, Identifiable {
    public static let finishedType = "command_finished"

    /// Local identity for UI lists; not part of the wire format.
    public let id: UUID
    public var type: String
    public var command: String
    public var exitCode: Int
    public var durationSeconds: Double
    public var cwd: String?
    public var termProgram: String?
    public var shellPID: Int?
    public var finishedAt: Date
    /// The hook sent this command although it ran shorter than its threshold, because
    /// it may matter anyway: a failure that may be a port clash (shown only if that
    /// port is really held), or a production change the user confirmed (listed, no
    /// toast). Otherwise it stays quiet, like any quick command.
    public var quick: Bool
    /// The production kubectl context the user said y to in the terminal (the hook's
    /// production check), nil for every other command.
    public var prodContext: String?
    /// The hook found that the command may change a Kubernetes cluster, aliases
    /// expanded. The app then offers Copy instead of Re-run.
    public var clusterChange: Bool
    /// Set by the app, never sent by the hook: the command ended because the app stopped
    /// one of its processes (Stop or Kill). Listed as stopped, without a failure toast.
    public var stoppedByApp = false

    enum CodingKeys: String, CodingKey {
        case type
        case command
        case exitCode = "exit_code"
        case durationSeconds = "duration"
        case cwd
        case termProgram = "term_program"
        case shellPID = "shell_pid"
        case finishedAt = "finished_at"
        case quick
        case prodContext = "prod_context"
        case clusterChange = "cluster_change"
    }

    public init(
        type: String = CommandEvent.finishedType,
        command: String,
        exitCode: Int,
        durationSeconds: Double,
        cwd: String? = nil,
        termProgram: String? = nil,
        shellPID: Int? = nil,
        finishedAt: Date = Date(),
        quick: Bool = false,
        prodContext: String? = nil,
        clusterChange: Bool = false
    ) {
        self.id = UUID()
        self.type = type
        self.command = command
        self.exitCode = exitCode
        self.durationSeconds = durationSeconds
        self.cwd = cwd
        self.termProgram = termProgram
        self.shellPID = shellPID
        self.finishedAt = finishedAt
        self.quick = quick
        self.prodContext = prodContext
        self.clusterChange = clusterChange
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = UUID()
        type = try container.decode(String.self, forKey: .type)
        command = try container.decode(String.self, forKey: .command)
        exitCode = try container.decode(Int.self, forKey: .exitCode)
        durationSeconds = try container.decode(Double.self, forKey: .durationSeconds)
        cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
        termProgram = try container.decodeIfPresent(String.self, forKey: .termProgram)
        shellPID = try container.decodeIfPresent(Int.self, forKey: .shellPID)
        if let seconds = try container.decodeIfPresent(Double.self, forKey: .finishedAt) {
            finishedAt = Date(timeIntervalSince1970: seconds)
        } else {
            finishedAt = Date()
        }
        quick = (try? container.decodeIfPresent(Bool.self, forKey: .quick)) ?? false
        let context = (try? container.decodeIfPresent(String.self, forKey: .prodContext)) ?? nil
        prodContext = context.flatMap { $0.isEmpty ? nil : String($0.prefix(512)) }
        clusterChange = (try? container.decodeIfPresent(Bool.self, forKey: .clusterChange)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encode(command, forKey: .command)
        try container.encode(exitCode, forKey: .exitCode)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encodeIfPresent(cwd, forKey: .cwd)
        try container.encodeIfPresent(termProgram, forKey: .termProgram)
        try container.encodeIfPresent(shellPID, forKey: .shellPID)
        try container.encode(finishedAt.timeIntervalSince1970, forKey: .finishedAt)
        if quick { try container.encode(true, forKey: .quick) }
        try container.encodeIfPresent(prodContext, forKey: .prodContext)
        if clusterChange { try container.encode(true, forKey: .clusterChange) }
    }

    public var succeeded: Bool { exitCode == 0 }

    /// Stopped on purpose, with Ctrl-C or from the app: listed in gray, no toast or sound.
    public var endedOnPurpose: Bool { wasInterrupted || stoppedByApp }

    /// Exit 130 (128 + SIGINT): stopped with Ctrl-C, usually on purpose (dev servers,
    /// watchers, port-forwards). Listed as interrupted rather than failed.
    public var wasInterrupted: Bool { exitCode == 130 }

    /// The terminal's name as people know it ("Terminal", not "Apple_Terminal").
    public var terminalName: String? { TerminalName.display(termProgram) }
}

/// Readable names for `TERM_PROGRAM` values.
public enum TerminalName {
    private static let known: [String: String] = [
        "apple_terminal": "Terminal",
        "iterm.app": "iTerm",
        "vscode": "VS Code",
        "warpterminal": "Warp",
        "ghostty": "Ghostty",
        "wezterm": "WezTerm",
        "hyper": "Hyper",
        "tabby": "Tabby",
        "zed": "Zed",
        "tmux": "tmux",
        "rio": "Rio",
    ]

    /// A known terminal's name; otherwise the value without ".app", with "_" as spaces.
    public static func display(_ termProgram: String?) -> String? {
        guard let raw = termProgram?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let name = known[raw.lowercased()] { return name }
        var name = raw
        if name.lowercased().hasSuffix(".app") { name = String(name.dropLast(4)) }
        name = name.replacingOccurrences(of: "_", with: " ")
        return name.isEmpty ? nil : name
    }
}

public enum CommandEventDecoder {
    public static let maxLineBytes = 64 * 1024
    public static let maxCommandLength = 2000
    static let maxCwdLength = 4096

    /// Decodes one newline-delimited JSON line. Returns nil for oversize lines,
    /// malformed JSON, missing fields or an unknown `type`.
    public static func decode(line: String) -> CommandEvent? {
        guard line.utf8.count <= maxLineBytes else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return decode(data: Data(trimmed.utf8))
    }

    public static func decode(data: Data) -> CommandEvent? {
        guard data.count <= maxLineBytes,
              var event = try? JSONDecoder().decode(CommandEvent.self, from: data),
              event.type == CommandEvent.finishedType else {
            return nil
        }
        guard event.durationSeconds.isFinite, event.durationSeconds >= 0 else { return nil }
        if event.command.count > maxCommandLength {
            event.command = String(event.command.prefix(maxCommandLength))
        }
        if let cwd = event.cwd, cwd.count > maxCwdLength {
            event.cwd = String(cwd.prefix(maxCwdLength))
        }
        return event
    }
}

/// Sent by the hook when a shell's AWS_PROFILE or KUBECONFIG changes (and on its
/// first prompt), so the app knows which profile and kubeconfig the newest shell uses.
/// `{"type":"shell_env","aws_profile":"dev","kubeconfig":"/Users/me/.kube/config","shell_pid":4242}`
public struct ShellEnvEvent: Codable, Hashable, Sendable {
    public static let type = "shell_env"

    public var type: String
    /// Empty or missing when the variable is not set.
    public var awsProfile: String?
    public var kubeconfig: String?
    public var shellPID: Int?

    enum CodingKeys: String, CodingKey {
        case type
        case awsProfile = "aws_profile"
        case kubeconfig
        case shellPID = "shell_pid"
    }

    public init(awsProfile: String?, kubeconfig: String?, shellPID: Int? = nil) {
        self.type = ShellEnvEvent.type
        self.awsProfile = awsProfile
        self.kubeconfig = kubeconfig
        self.shellPID = shellPID
    }

    public static func decode(line: String) -> ShellEnvEvent? {
        guard line.utf8.count <= 8 * 1024 else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("\"\(type)\""),
              var event = try? JSONDecoder().decode(ShellEnvEvent.self, from: Data(trimmed.utf8)),
              event.type == type else { return nil }
        if event.awsProfile?.isEmpty == true { event.awsProfile = nil }
        if event.kubeconfig?.isEmpty == true { event.kubeconfig = nil }
        if let profile = event.awsProfile, profile.count > 128 { event.awsProfile = String(profile.prefix(128)) }
        return event
    }
}
