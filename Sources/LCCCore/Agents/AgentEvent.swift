import Foundation

/// A coding agent the app follows through its own hooks.
public enum AgentKind: String, CaseIterable, Codable, Sendable {
    case claude
    case codex
    case kiro
    case gemini
    case cursor

    public var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .kiro: return "Kiro"
        case .gemini: return "Gemini CLI"
        case .cursor: return "Cursor"
        }
    }

    /// Whether the agent's hooks can answer its permission prompts (allow or deny).
    /// Gemini CLI and Cursor only report.
    public var canAnswerApprovals: Bool {
        switch self {
        case .claude, .codex, .kiro: return true
        case .gemini, .cursor: return false
        }
    }

    /// The agent's own program, which runs one conversation at a time. A process found
    /// by another of its names (node) may run several.
    public var programName: String { processNames[0] }

    /// Process names the agent runs under, for finding it above its hook process.
    public var processNames: [String] {
        switch self {
        // Installed through npm, a JavaScript agent runs as node.
        case .claude: return ["claude", "node"]
        case .codex: return ["codex"]
        case .kiro: return ["kiro-cli", "kiro-cli-chat", "q", "kiro"]
        case .gemini: return ["gemini", "node"]
        case .cursor: return ["cursor-agent", "node"]
        }
    }
}

/// What a hook said happened, the same for every agent.
public enum AgentEventKind: Equatable, Sendable {
    case sessionStarted
    /// The user sent a prompt, or the agent is using tools: it is working.
    case working
    /// The agent asks to run a tool and waits for a decision.
    case permissionRequested(AgentApprovalRequest)
    /// The agent says it needs the user's permission (a notification, no decision possible).
    case needsPermissionNotice(String?)
    /// The agent waits for the user's next message or an answer to a question.
    case waitingForInput(String?)
    /// A turn finished.
    case finished(String?)
    /// A turn ended on an error (rate limit, authentication, server error...).
    case failed(String)
    /// The user stopped the turn (Esc).
    case interrupted
    case sessionEnded(String?)
}

/// One permission prompt the notch can answer.
public struct AgentApprovalRequest: Equatable, Sendable {
    public var toolName: String
    /// What the tool would do, in one line: the command, the file, or the input in short.
    public var summary: String
    /// Suggestions that only last for this session ("allow for this session"), as the
    /// agent sent them. Suggestions that save a rule stay in the terminal.
    public var sessionSuggestions: [JSONValue]

    public init(toolName: String, summary: String, sessionSuggestions: [JSONValue] = []) {
        self.toolName = toolName
        self.summary = summary
        self.sessionSuggestions = sessionSuggestions
    }
}

/// One hook call, decoded.
public struct AgentEvent: Equatable, Sendable {
    public var agent: AgentKind
    /// The hook's event name, as the agent calls it.
    public var hookEvent: String
    public var sessionID: String?
    public var cwd: String?
    public var kind: AgentEventKind

    public init(agent: AgentKind, hookEvent: String, sessionID: String?, cwd: String?, kind: AgentEventKind) {
        self.agent = agent
        self.hookEvent = hookEvent
        self.sessionID = sessionID
        self.cwd = cwd
        self.kind = kind
    }
}

/// The line the helper (`lcc-agent.zsh`) sends: which agent, which hook event, how
/// long it waits for a decision, and the hook's own JSON unchanged.
public struct AgentEnvelope: Equatable, Sendable {
    public static let version = 1
    /// Requests and events larger than this are refused.
    public static let maxLineBytes = 2 * 1024 * 1024

    public var agent: AgentKind
    public var hookEvent: String
    /// Seconds the helper waits for a decision; 0 when it does not wait.
    public var wait: Int
    public var payload: [String: JSONValue]
    /// The helper's parent and grandparent: one of them is the agent.
    public var parentPIDs: [Int32]
    /// The app the agent's environment names, for when its process tree leads to none.
    public var hostHint: AgentHostHint

    public init(agent: AgentKind, hookEvent: String, wait: Int, payload: [String: JSONValue], parentPIDs: [Int32] = [],
                hostHint: AgentHostHint = AgentHostHint()) {
        self.agent = agent
        self.hookEvent = hookEvent
        self.wait = wait
        self.payload = payload
        self.parentPIDs = parentPIDs
        self.hostHint = hostHint
    }

    public static func decode(line: String) -> AgentEnvelope? {
        guard line.utf8.count <= maxLineBytes,
              let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)),
              case .object(let object) = value,
              object["v"]?.intValue == version,
              let agent = object["agent"]?.stringValue.flatMap(AgentKind.init(rawValue:)),
              let event = object["event"]?.stringValue, !event.isEmpty, event.count <= 64 else { return nil }
        let wait = max(0, min(object["wait"]?.intValue ?? 0, 3600))
        let parents = [object["ppid"]?.intValue, object["gppid"]?.intValue]
            .compactMap { $0 }.filter { $0 > 1 && $0 <= Int(Int32.max) }.map { Int32($0) }
        let pane = AgentPane(tmuxPane: object["tmuxPane"]?.stringValue, tmuxSocket: object["tmuxSocket"]?.stringValue, weztermPane: object["weztermPane"]?.stringValue)
        let hint = AgentHostHint(bundleIdentifier: object["app"]?.stringValue, termProgram: object["term"]?.stringValue, pane: pane)
        guard case .object(let payload)? = object["payload"] else {
            return AgentEnvelope(agent: agent, hookEvent: event, wait: wait, payload: [:], parentPIDs: parents, hostHint: hint)
        }
        return AgentEnvelope(agent: agent, hookEvent: event, wait: wait, payload: payload, parentPIDs: parents, hostHint: hint)
    }

    /// What happened, in terms the panel understands. Nil for events the app ignores.
    public var event: AgentEvent? {
        let kind: AgentEventKind
        switch hookEvent.lowercased() {
        case "sessionstart":
            kind = .sessionStarted
        case "userpromptsubmit", "beforeagent", "pretooluse", "posttooluse", "subagentstart", "beforetool", "aftertool":
            kind = .working
        case "permissionrequest":
            kind = .permissionRequested(approvalRequest)
        case "notification":
            kind = notificationKind
        case "stop", "afteragent", "subagentstop":
            if hookEvent.lowercased() == "subagentstop" { kind = .working } else {
                // Cursor's stop reports how the turn ended.
                let status = string("status")?.lowercased()
                if status == "error" || status == "failed" {
                    kind = .failed(string("error") ?? "The turn ended with an error")
                } else if status == "aborted" || status == "cancelled" {
                    kind = .interrupted
                } else {
                    kind = .finished(string("last_assistant_message").map(AgentEnvelope.firstLine))
                }
            }
        case "stopfailure":
            kind = .failed(failureText)
        case "interrupt":
            kind = .interrupted
        case "sessionend":
            kind = .sessionEnded(string("reason"))
        default:
            return nil
        }
        return AgentEvent(
            agent: agent,
            hookEvent: hookEvent,
            sessionID: string("session_id") ?? string("conversation_id") ?? string("sessionId"),
            cwd: string("cwd") ?? workspaceRoot,
            kind: kind
        )
    }

    /// The tool and its input, so a later PostToolUse can say which permission prompt
    /// was answered elsewhere (in the terminal).
    public var toolFingerprint: String? {
        guard let tool = string("tool_name") ?? string("tool") else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(payload["tool_input"] ?? .null) else { return tool }
        return tool + "\u{1F}" + String(decoding: data, as: UTF8.self)
    }

    /// A tool ran or failed: any prompt for that same call was answered.
    public var isAfterTool: Bool {
        ["posttooluse", "posttoolusefailure", "aftertool"].contains(hookEvent.lowercased())
    }

    /// The user sent a new message: earlier prompts are moot.
    public var isNewPrompt: Bool { hookEvent.lowercased() == "userpromptsubmit" }

    // MARK: - Reading the payload

    private func string(_ key: String) -> String? {
        guard let text = payload[key]?.stringValue, !text.isEmpty else { return nil }
        return text
    }

    private var workspaceRoot: String? {
        guard case .array(let roots)? = payload["workspace_roots"] else { return nil }
        return roots.first?.stringValue
    }

    private var notificationKind: AgentEventKind {
        let type = (string("notification_type") ?? string("type") ?? "").lowercased()
        let message = string("message").map(AgentEnvelope.firstLine)
        if type.contains("permission") { return .needsPermissionNotice(message) }
        if type.contains("idle") || type.contains("input") || type.hasPrefix("elicitation") { return .waitingForInput(message) }
        if type.contains("completed") { return .finished(message) }
        // Other notifications (sign-in, quota) say nothing about the session's state.
        return .waitingForInput(message)
    }

    private var failureText: String {
        let error = string("error") ?? "error"
        let readable: String
        switch error {
        case "rate_limit": readable = "Rate limited"
        case "authentication_failed": readable = "Sign-in failed"
        case "billing_error": readable = "Billing problem"
        case "server_error": readable = "Server error"
        case "max_output_tokens": readable = "Reply too long"
        case "model_not_found": readable = "Model not found"
        default: readable = error.replacingOccurrences(of: "_", with: " ").capitalized
        }
        guard let details = string("error_details") else { return readable }
        return "\(readable): \(AgentEnvelope.firstLine(details))"
    }

    private var approvalRequest: AgentApprovalRequest {
        let tool = string("tool_name") ?? string("tool") ?? "Tool"
        var summary = ""
        if case .object(let input)? = payload["tool_input"] {
            for key in ["command", "cmd", "file_path", "path", "url", "pattern", "query", "description"] {
                if let text = input[key]?.stringValue, !text.isEmpty { summary = text; break }
                if key == "command", case .array(let parts)? = input[key] {
                    summary = parts.compactMap(\.stringValue).joined(separator: " ")
                    if !summary.isEmpty { break }
                }
            }
            if summary.isEmpty, let data = try? JSONEncoder().encode(JSONValue.object(input)) {
                summary = String(decoding: data, as: UTF8.self)
            }
        } else if let text = string("command") {
            summary = text
        }
        var session: [JSONValue] = []
        if case .array(let suggestions)? = payload["permission_suggestions"] {
            session = suggestions.filter {
                if case .object(let suggestion) = $0 { return suggestion["destination"]?.stringValue == "session" }
                return false
            }
        }
        return AgentApprovalRequest(toolName: tool, summary: AgentEnvelope.oneLine(summary, limit: 400), sessionSuggestions: session)
    }

    static func firstLine(_ text: String) -> String {
        oneLine(text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text, limit: 160)
    }

    static func oneLine(_ text: String, limit: Int) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }
}

/// Any JSON value, for hook payloads whose shape differs between agents and versions.
public enum JSONValue: Hashable, Sendable, Codable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        if case .number(let value) = self, value.isFinite, value == value.rounded() { return Int(value) }
        return nil
    }
}
