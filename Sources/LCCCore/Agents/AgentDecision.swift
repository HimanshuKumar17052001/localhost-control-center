import Foundation

/// The user's answer to a permission prompt, clicked in the notch.
public enum AgentDecision: Equatable, Sendable {
    case allowOnce
    /// Allow, and apply the agent's own suggestions that last for this session only.
    case allowForSession
    case deny
    /// No decision: the agent shows its usual prompt in the terminal.
    case answerInTerminal

    /// The reason the agent's model is given for a denial.
    public static let denialMessage = "The user denied this from Localhost Control Center."

    /// The line the helper prints as the hook's output, in the agent's own format. Nil
    /// for no decision, so the helper prints nothing and the agent asks in the terminal.
    public func hookOutput(for agent: AgentKind, request: AgentApprovalRequest) -> String? {
        guard agent.canAnswerApprovals else { return nil }
        var decision: [String: JSONValue]
        switch self {
        case .answerInTerminal:
            return nil
        case .allowOnce:
            decision = ["behavior": .string("allow")]
        case .allowForSession:
            decision = ["behavior": .string("allow")]
            if agent == .claude, !request.sessionSuggestions.isEmpty {
                decision["updatedPermissions"] = .array(request.sessionSuggestions)
            }
        case .deny:
            decision = ["behavior": .string("deny"), "message": .string(AgentDecision.denialMessage)]
        }
        var output: [String: JSONValue] = ["decision": .object(decision)]
        // Kiro's documented output has no event name; Claude Code and Codex name it.
        if agent != .kiro { output["hookEventName"] = .string("PermissionRequest") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(JSONValue.object(["hookSpecificOutput": .object(output)])) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
