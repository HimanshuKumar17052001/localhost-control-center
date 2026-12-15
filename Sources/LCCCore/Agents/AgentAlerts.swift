import Foundation

public extension FlashAlertFactory {
    /// The toast for an agent session that needs the user, failed, ended abruptly, or
    /// finished a long turn. With details hidden it names only the agent and what it
    /// needs: no folder, command or file. When the app knows the terminal or editor the
    /// agent runs in, the toast offers Show in it (a click anywhere on it does the same);
    /// not after the agent ended abruptly, since its tab is often what closed.
    static func agentAlert(for transition: AgentTransition) -> FlashAlert? {
        let session = transition.session
        let agent = session.agent.displayName
        let project = session.projectName
        let severity: FlashSeverity
        let headline: String
        switch session.state {
        case .needsApproval:
            severity = .warning
            headline = "\(agent) needs approval"
        case .waitingForInput:
            severity = .info
            headline = "\(agent) is waiting for you"
        case .failed(let reason):
            severity = .error
            headline = "\(agent) failed: \(reason)"
        case .endedAbruptly:
            severity = .error
            headline = "\(agent) ended abruptly"
        case .finished:
            severity = .success
            headline = "\(agent) finished"
        default:
            return nil
        }
        let subtitle = [project, session.detail].compactMap { $0 }.joined(separator: " · ")
        let briefTitle: String
        if case .failed = session.state { briefTitle = "\(agent) failed" } else { briefTitle = headline }
        var show: FlashAction?
        if let host = session.host, session.state != .endedAbruptly {
            show = FlashAction(kind: .showAgent(sessionID: session.id), label: "Show in \(host.name)", symbol: "arrow.up.forward.app",
                               accessibilityLabel: "Show \(agent) in \(host.name)")
        }
        return FlashAlert(
            kind: .agent,
            severity: severity,
            title: headline,
            subtitle: subtitle.isEmpty ? nil : subtitle,
            detail: session.cwd,
            targetTab: .agents,
            brief: FlashBrief(title: briefTitle, subtitle: nil),
            action: show
        )
    }

    /// The toast for a permission prompt the notch can answer: what the agent wants,
    /// with Deny and Allow. With details hidden it names the program or file only.
    static func approvalAlert(id: UUID, agent: AgentKind, project: String?, request: AgentApprovalRequest) -> FlashAlert {
        let verb = approvalVerb(tool: request.toolName)
        let summary = Redactor.redact(request.summary)
        return FlashAlert(
            kind: .agent,
            severity: .warning,
            title: "\(agent.displayName) wants to \(verb)",
            subtitle: summary.isEmpty ? request.toolName : summary,
            detail: summary,
            targetTab: .agents,
            brief: FlashBrief(title: "\(agent.displayName) wants to \(verb)", subtitle: briefTarget(request)),
            action: FlashAction(kind: .answerApproval(id: id, decision: .allowOnce), label: "Allow", symbol: "checkmark",
                                accessibilityLabel: "Allow \(agent.displayName) to \(verb)"),
            secondaryAction: FlashAction(kind: .answerApproval(id: id, decision: .deny), label: "Deny", symbol: "xmark",
                                         accessibilityLabel: "Deny"),
            note: project
        )
    }

    /// "run a command", "change a file", "read a file", "use the web", or "use <tool>".
    static func approvalVerb(tool: String) -> String {
        switch tool.lowercased() {
        case "bash", "shell", "exec", "execute_bash", "run_shell_command", "local_shell", "execute_command":
            return "run a command"
        case "edit", "write", "multiedit", "notebookedit", "fs_write", "apply_patch", "write_file", "replace":
            return "change a file"
        case "read", "fs_read", "read_file", "glob", "grep", "ls":
            return "read files"
        case "webfetch", "websearch", "web_fetch", "web_search", "google_web_search":
            return "use the web"
        default:
            return "use \(tool)"
        }
    }

    /// The program of a command or the name of a file, for a toast with details hidden.
    static func briefTarget(_ request: AgentApprovalRequest) -> String? {
        let summary = request.summary.trimmingCharacters(in: .whitespaces)
        guard !summary.isEmpty else { return nil }
        if summary.hasPrefix("/") || summary.hasPrefix("~") { return (summary as NSString).lastPathComponent }
        guard let first = summary.split(separator: " ").first else { return nil }
        let program = (String(first) as NSString).lastPathComponent
        return summary.contains(" ") ? program + " …" : program
    }
}
