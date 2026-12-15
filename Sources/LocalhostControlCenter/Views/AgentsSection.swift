import LCCCore
import SwiftUI

/// Coding agents' sessions, with their permission prompts on top.
struct AgentsSection: View {
    @ObservedObject var agents: AgentsStore
    /// Closed when an agent's terminal comes forward: the user is going there.
    let state: NotchState

    /// Refresh shows a checkmark for a moment, as Copy does.
    @State private var refreshed = false

    var body: some View {
        PanelSection(tab: .agents, title: "Agents",
                     count: agents.sessions.isEmpty ? nil : String(agents.sessions.filter { !$0.state.isOver }.count),
                     attention: agents.needsAttention,
                     headerActions: [
                        RowCommand(title: "Refresh agents") { agents.refresh() },
                        RowCommand(title: "Clear the list") { agents.clear() },
                     ]) {
            HStack(spacing: 0) {
                IconButton(symbol: refreshed ? "checkmark" : "arrow.clockwise",
                           help: "Refresh: check which agents are still running",
                           tint: refreshed ? NotchStyle.success : NotchStyle.secondaryText) {
                    agents.refresh()
                    refreshed = true
                }
                IconButton(symbol: "xmark.circle",
                           help: "Clear the list. Agents that are still running come back with their next update.") {
                    agents.clear()
                }
                .disabled(agents.sessions.isEmpty)
            }
            .task(id: refreshed) {
                guard refreshed else { return }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if !Task.isCancelled { refreshed = false }
            }
        } content: {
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
                    ApprovalCard(approval: approval) { decision in
                        agents.decide(approval.id, decision)
                        // Answering in the terminal: take the user there.
                        if decision == .answerInTerminal, agents.showHost(of: approval.sessionKey) { state.collapse() }
                    }
                }
                if agents.sessions.isEmpty && agents.approvals.isEmpty {
                    CompactNote(symbol: "terminal", text: "No agent sessions",
                                detail: agents.connected.isEmpty ? "Connect your agents in the menu: Connect Agents" : "Sessions show up here when an agent starts")
                } else {
                    // A session whose prompt has a card above is said once, by the card.
                    let asking = Set(agents.approvals.map(\.sessionKey))
                    ForEach(agents.sessions.filter { !asking.contains($0.id) }) { session in
                        AgentRow(session: session) { show(session) }
                    }
                }
            }
        }
    }

    private func show(_ session: AgentSession) {
        if agents.showHost(of: session.id) {
            state.collapse()
        } else if let host = session.host {
            agents.actionMessage = "\(host.name) is no longer running."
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

    /// "Claude Code wants to run a command", the same words as its toast.
    private var title: String {
        "\(approval.agent.displayName) wants to \(FlashAlertFactory.approvalVerb(tool: approval.request.toolName))"
    }

    /// For VoiceOver and the keyboard menu: the title with the project.
    private var fullTitle: String {
        [title, approval.projectName.map { "in \($0)" }].compactMap { $0 }.joined(separator: " ")
    }

    /// The panel's one colored card: an amber dot and a faint amber fill, because it
    /// is the one thing waiting for a decision. Allow is the light button; Deny and
    /// In Terminal stay quiet.
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                StatusDot(color: NotchStyle.warning)
                Text(title)
                    .font(PanelFont.titleBold)
                    .foregroundColor(NotchStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = max(0, Int(approval.deadline.timeIntervalSince(context.date).rounded()))
                    HStack(spacing: 4) {
                        Image(systemName: "timer").font(PanelFont.glyph)
                        Text("\(left)s").font(PanelFont.labelNumber)
                    }
                    .foregroundColor(NotchStyle.secondaryText)
                    .help("Waits \(left) more seconds for you here; then the agent asks in its terminal")
                    .accessibilityLabel("\(left) seconds left, then the terminal asks")
                }
            }
            Text(Redactor.redact(approval.request.summary))
                .font(PanelFont.detailCode)
                .foregroundColor(NotchStyle.primaryText)
                .lineLimit(3)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 24)
            HStack(spacing: 8) {
                if let project = approval.projectName {
                    Text(project)
                        .font(PanelFont.detail)
                        .foregroundColor(NotchStyle.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.leading, 24)
                }
                Spacer(minLength: 4)
                Button("In Terminal") { decide(.answerInTerminal) }
                    .buttonStyle(QuietButtonStyle())
                    .help("Answer in the terminal: the agent asks there now, and its terminal comes forward")
                Group {
                    RowAction(symbol: "xmark", label: "Deny", tint: NotchStyle.secondaryText,
                              help: "Deny this request. The agent is told you denied it.", rowHovered: true) { decide(.deny) }
                    if !approval.request.sessionSuggestions.isEmpty {
                        RowAction(symbol: "checkmark.circle", label: "Allow for session", tint: NotchStyle.secondaryText,
                                  help: "Allow, and apply the agent's own suggestion for the rest of this session", rowHovered: true) { decide(.allowForSession) }
                    }
                    RowAction(symbol: "checkmark", label: "Allow",
                              help: "Allow this one request", rowHovered: true, prominent: true) { decide(.allowOnce) }
                }
                .disabled(!armed)
                .opacity(armed ? 1 : 0.45)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous)
                .fill(NotchStyle.warning.opacity(0.10))
        )
        .reportsRowFrame()
        .task(id: approval.id) {
            let left = AgentsStore.armDelay - Date().timeIntervalSince(approval.receivedAt)
            if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
            armed = true
        }
        .rowFocus($focus)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fullTitle)
        .accessibilityValue(Redactor.redact(approval.request.summary))
        .rowCommands(fullTitle, commands)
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

/// One agent session: the agent, its project, its state and for how long. Hovered,
/// it offers Show in the terminal or editor the agent runs in.
private struct AgentRow: View {
    let session: AgentSession
    let onShow: () -> Void
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared

    private var revealed: Bool { isHovered || keyboard.reveals(focus) }

    /// The app it runs in, while the agent may still be there.
    private var host: AgentHost? { session.state.isOver ? nil : session.host }

    private var color: Color {
        switch session.state {
        case .needsApproval: return NotchStyle.warning
        case .waitingForInput: return NotchStyle.info
        case .working, .finished: return NotchStyle.success
        case .failed, .endedAbruptly: return NotchStyle.failure
        case .started, .interrupted, .paused, .ended: return NotchStyle.secondaryText
        }
    }

    /// "Working", "Working · 3 min", "Ended 5 min ago": seconds are noise here.
    private var stateText: String {
        let seconds = Date().timeIntervalSince(session.since)
        let age = Formatting.formatAge(seconds)
        if session.state.isOver { return seconds < 60 ? "\(session.state.label) just now" : "\(session.state.label) \(age) ago" }
        return seconds < 60 ? session.state.label : "\(session.state.label) · \(age)"
    }

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(color: color)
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
            if let host {
                RowAction(symbol: "arrow.up.forward.app", label: "Show in \(host.name)", tint: NotchStyle.info,
                          help: host.tabScript == nil ? "Bring \(host.name) forward" : "Bring \(host.name) forward at this agent's tab",
                          rowHovered: revealed, action: onShow)
                    .focused($focus, equals: .action(0))
            }
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                Text(stateText)
                    .font(PanelFont.detail)
                    .foregroundColor(session.state.needsAttention ? color : NotchStyle.secondaryText)
                    .lineLimit(1)
            }
        }
        .panelRow(hovered: revealed)
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([session.agent.displayName, session.projectName].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue([stateText, session.detail].compactMap { $0 }.joined(separator: ", "))
        .rowCommands(session.agent.displayName, host.map { [RowCommand(title: "Show in \($0.name)", action: onShow)] } ?? [])
    }
}
