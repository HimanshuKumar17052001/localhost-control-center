import LCCCore
import SwiftUI

/// Coding agents' sessions, with their permission prompts on top.
struct AgentsSection: View {
    @ObservedObject var agents: AgentsStore

    var body: some View {
        PanelSection(title: "Agents", count: agents.sessions.isEmpty ? nil : String(agents.sessions.filter { !$0.state.isOver }.count)) {
            VStack(spacing: 2) {
                if let message = agents.actionMessage {
                    Banner(text: message) { agents.actionMessage = nil }
                }
                if !agents.outdated.isEmpty {
                    let names = agents.outdated.map(\.displayName).sorted().joined(separator: ", ")
                    CompactNote(symbol: "arrow.triangle.2.circlepath", text: "Update hooks for \(names)",
                                detail: "So a prompt answered in the terminal leaves the notch at once", tint: NotchStyle.info) {
                        Button("Update") { agents.updateHooks() }
                            .buttonStyle(QuietButtonStyle())
                            .help("Shows the change, saves a copy of each config, then adds the new hook")
                    }
                }
                if let error = agents.serverError {
                    CompactNote(symbol: "exclamationmark.triangle", text: "Not listening for agents", detail: error, tint: NotchStyle.warning)
                }
                ForEach(agents.approvals) { approval in
                    ApprovalCard(approval: approval) { agents.decide(approval.id, $0) }
                }
                if agents.sessions.isEmpty && agents.approvals.isEmpty {
                    CompactNote(symbol: "sparkles", text: "No agent sessions",
                                detail: agents.connected.isEmpty ? "Connect your agents in the menu: Connect Agents" : "Sessions show up here when an agent starts")
                } else {
                    ForEach(agents.sessions) { session in
                        AgentRow(session: session)
                    }
                }
            }
        }
    }
}

/// One permission prompt, answered with the agent's own options. Nothing is allowed
/// without a click on Allow; Answer in Terminal hands it to the agent's usual prompt.
private struct ApprovalCard: View {
    let approval: PendingApproval
    let decide: (AgentDecision) -> Void
    @FocusState private var focus: RowFocus?
    /// Allow and Deny respond after the card has been shown for a moment.
    @State private var armed = false

    private var title: String {
        let place = approval.projectName.map { " · \($0)" } ?? ""
        return "\(approval.agent.displayName) wants to use \(approval.request.toolName)\(place)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(NotchStyle.warning)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(title)
                    .font(PanelFont.titleBold)
                    .foregroundColor(NotchStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = max(0, Int(approval.deadline.timeIntervalSince(context.date).rounded()))
                    Text("terminal in \(left)s")
                        .font(PanelFont.labelNumber)
                        .foregroundColor(NotchStyle.secondaryText)
                        .help("After this the agent asks in its terminal as usual")
                }
            }
            Text(approval.request.summary)
                .font(PanelFont.detailCode)
                .foregroundColor(NotchStyle.primaryText)
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 22)
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button("Answer in Terminal") { decide(.answerInTerminal) }
                    .buttonStyle(QuietButtonStyle())
                    .help("No answer from here: the agent asks in its terminal now")
                Group {
                    RowAction(symbol: "xmark", label: "Deny", tint: NotchStyle.failure,
                              help: "Deny this request. The agent is told you denied it.", rowHovered: true) { decide(.deny) }
                    if !approval.request.sessionSuggestions.isEmpty {
                        RowAction(symbol: "checkmark.circle", label: "Allow for session", tint: NotchStyle.success,
                                  help: "Allow, and apply the agent's own suggestion for the rest of this session", rowHovered: true) { decide(.allowForSession) }
                    }
                    RowAction(symbol: "checkmark", label: "Allow", tint: NotchStyle.success,
                              help: "Allow this one request", rowHovered: true) { decide(.allowOnce) }
                }
                .disabled(!armed)
                .opacity(armed ? 1 : 0.45)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous)
                .fill(NotchStyle.warning.opacity(0.12))
        )
        .reportsRowFrame()
        .task(id: approval.id) {
            let left = AgentsStore.armDelay - Date().timeIntervalSince(approval.receivedAt)
            if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
            armed = true
        }
        .rowFocus($focus)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(approval.request.summary)
        .rowCommands(title, commands)
    }

    /// Allowing is the risky choice: last, below the divider, never what a stray key picks.
    private var commands: [RowCommand] {
        var list = [
            RowCommand(title: "Answer in Terminal") { decide(.answerInTerminal) },
            RowCommand(title: "Deny") { decide(.deny) },
        ]
        if !approval.request.sessionSuggestions.isEmpty {
            list.append(RowCommand(title: "Allow for this session", risky: true) { decide(.allowForSession) })
        }
        list.append(RowCommand(title: "Allow once", risky: true) { decide(.allowOnce) })
        return list
    }
}

/// One agent session: the agent, its project, its state and for how long.
private struct AgentRow: View {
    let session: AgentSession
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared

    private var color: Color {
        switch session.state {
        case .needsApproval: return NotchStyle.warning
        case .waitingForInput: return NotchStyle.info
        case .working, .finished: return NotchStyle.success
        case .failed, .endedAbruptly: return NotchStyle.failure
        case .started, .interrupted, .paused, .ended: return NotchStyle.secondaryText
        }
    }

    private var stateText: String {
        let age = Formatting.formatAge(Date().timeIntervalSince(session.since))
        return session.state.isOver ? "\(session.state.label) \(age) ago" : "\(session.state.label) · \(age)"
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .frame(width: 16)
                .accessibilityHidden(true)
            RowText {
                Text(session.agent.displayName).font(PanelFont.titleBold).foregroundColor(NotchStyle.primaryText).layoutPriority(1)
                if let project = session.projectName {
                    Text(project).font(PanelFont.title).foregroundColor(NotchStyle.secondaryText)
                }
            } detail: {
                if let detail = session.detail {
                    Text(detail).truncationMode(.tail)
                } else if let cwd = session.cwd {
                    Text(Formatting.shortenPath(cwd)).truncationMode(.middle)
                }
            }
            .help(session.cwd ?? "")
            Spacer(minLength: 4)
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                Text(stateText)
                    .font(PanelFont.detail)
                    .foregroundColor(session.state.needsAttention ? color : NotchStyle.secondaryText)
                    .lineLimit(1)
            }
        }
        .panelRow(hovered: isHovered || keyboard.reveals(focus))
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([session.agent.displayName, session.projectName].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue([stateText, session.detail].compactMap { $0 }.joined(separator: ", "))
    }
}
