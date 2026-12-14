import Foundation

public extension FlashAlertFactory {
    /// The toast for an agent session that needs the user, failed, ended abruptly, or
    /// finished a long turn. With details hidden it names only the agent and what it
    /// needs: no folder, command or file.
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
        return FlashAlert(
            kind: .agent,
            severity: severity,
            title: headline,
            subtitle: subtitle.isEmpty ? nil : subtitle,
            detail: session.cwd,
            targetTab: .agents,
            brief: FlashBrief(title: briefTitle, subtitle: nil)
        )
    }
}
