import Combine
import Darwin
import Foundation
import LCCCore

/// A permission prompt waiting in the notch.
struct PendingApproval: Identifiable, Equatable {
    let id: UUID
    let agent: AgentKind
    let sessionKey: String
    let request: AgentApprovalRequest
    let receivedAt: Date
    /// When the helper stops waiting and the terminal asks instead.
    let deadline: Date
    let projectName: String?
}

/// Coding agents' sessions, from their hooks and the process list, and the
/// permission prompts the notch can answer.
@MainActor
final class AgentsStore: ObservableObject {
    @Published private(set) var sessions: [AgentSession] = []
    @Published private(set) var approvals: [PendingApproval] = []
    @Published private(set) var listening = false
    @Published private(set) var serverError: String?
    @Published var actionMessage: String?
    /// Agents whose hooks are connected, read when the menu or the panel asks.
    @Published private(set) var connected: Set<AgentKind> = []

    /// Called for a change worth a toast.
    var onAttention: ((AgentTransition) -> Void)?

    private var state = AgentSessions()
    private var server: AgentSocketServer?
    private var watch: Task<Void, Never>?
    /// When each session started working, to toast only turns that took a while.
    private var workingSince: [String: Date] = [:]
    /// Seconds an approval card is shown before Allow and Deny respond.
    static let armDelay: TimeInterval = 1
    /// A finished turn that ran at least this long gets a toast.
    static let finishedToastAfter: TimeInterval = 30

    var needsAttention: Bool { sessions.contains { $0.state.needsAttention } || !approvals.isEmpty }

    func start() {
        refreshConnections()
        guard server == nil else { return }
        let server = AgentSocketServer(onGone: { [weak self] id in
            MainActor.assumeIsolated { self?.helperLeft(id) }
        }, handler: { [weak self] request in
            MainActor.assumeIsolated { self?.receive(request) }
        })
        do {
            try server.start()
            self.server = server
            listening = true
            serverError = nil
        } catch {
            serverError = error.localizedDescription
            listening = false
        }
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                self?.checkProcesses()
            }
        }
    }

    func stop() {
        watch?.cancel()
        watch = nil
        server?.stop()
        server = nil
        listening = false
    }

    func refreshConnections() {
        let now = Set(AgentConnector.connectable.filter { AgentConnector.state(of: $0) == .connected })
        if now != connected { connected = now }
    }

    /// Agents found on this Mac: their config folder exists.
    var installed: [AgentKind] {
        AgentConnector.connectable.filter { AgentConnector.state(of: $0) != .notInstalled }
    }

    // MARK: - Decisions

    func decide(_ id: UUID, _ decision: AgentDecision) {
        guard let approval = approvals.first(where: { $0.id == id }) else { return }
        // A card that just appeared may sit under a click meant for something else:
        // allow and deny count only once it has been on screen for a moment.
        if decision != .answerInTerminal, Date().timeIntervalSince(approval.receivedAt) < AgentsStore.armDelay { return }
        approvals.removeAll { $0.id == id }
        let output = decision.hookOutput(for: approval.agent, request: approval.request)
        let delivered = server?.respond(to: id, output: output) ?? false
        if !delivered, decision != .answerInTerminal {
            actionMessage = "\(approval.agent.displayName) stopped waiting; answer in the terminal."
        }
        apply(state.resolveApproval(id))
    }

    // MARK: - Events

    private func receive(_ request: AgentSocketServer.Request) {
        guard let event = request.envelope.event else { return }
        let pid = agentProcess(from: request.envelope.parentPIDs + [request.peerPID].compactMap { $0 }, agent: event.agent)
        var approvalID: UUID?
        if case .permissionRequested(let ask) = event.kind, request.awaitsDecision, event.agent.canAnswerApprovals {
            approvalID = request.id
            let key = AgentSessions.key(agent: event.agent, sessionID: event.sessionID, pid: pid)
            approvals.append(PendingApproval(
                id: request.id, agent: event.agent, sessionKey: key, request: ask, receivedAt: Date(),
                deadline: Date().addingTimeInterval(TimeInterval(request.envelope.wait)),
                projectName: event.cwd.map { ($0 as NSString).lastPathComponent }
            ))
        }
        apply(state.apply(event, pid: pid, approvalID: approvalID))
    }

    /// The helper went away or ran out of time: the terminal asks now.
    private func helperLeft(_ id: UUID) {
        guard approvals.contains(where: { $0.id == id }) else { return }
        approvals.removeAll { $0.id == id }
        apply(state.resolveApproval(id))
    }

    private func apply(_ transition: AgentTransition?) {
        sessions = state.ordered
        guard let transition else { return }
        let key = transition.session.id
        let now = Date()
        switch transition.session.state {
        case .working:
            if workingSince[key] == nil { workingSince[key] = now }
        case .finished:
            let started = workingSince.removeValue(forKey: key)
            if let started, now.timeIntervalSince(started) >= AgentsStore.finishedToastAfter { onAttention?(transition) }
        case .needsApproval, .waitingForInput, .failed, .endedAbruptly:
            workingSince.removeValue(forKey: key)
            onAttention?(transition)
        default:
            workingSince.removeValue(forKey: key)
        }
    }

    private func apply(_ transitions: [AgentTransition]) {
        if transitions.isEmpty { return }
        for transition in transitions { apply(transition) }
    }

    // MARK: - Processes

    /// Gone processes end their sessions abruptly; stopped ones are paused.
    private func checkProcesses() {
        var changes: [AgentTransition] = []
        var live: Set<Int32> = []
        for session in state.sessions.values where !session.state.isOver {
            guard let pid = session.pid else { continue }
            if let status = AgentsStore.processStatus(pid) {
                live.insert(pid)
                changes += state.processPaused(pid: pid, status == UInt32(SSTOP))
            } else {
                changes += state.processEnded(pid: pid)
            }
        }
        state.prune(livePIDs: live)
        // Approvals whose helper outlived its deadline (should not happen) go too.
        approvals.removeAll { $0.deadline.addingTimeInterval(5) < Date() }
        if changes.isEmpty {
            let ordered = state.ordered
            if ordered != sessions { sessions = ordered }
        } else {
            apply(changes)
        }
    }

    /// The agent behind a hook: starting from the helper's parent and grandparent (and
    /// the helper itself, if it is still there), the first process named like the
    /// agent, or else the first that is not a shell or a script runner.
    private func agentProcess(from starts: [Int32], agent: AgentKind) -> Int32? {
        var fallback: Int32?
        for start in starts {
            var pid = start
            for _ in 0..<12 {
                guard pid > 1, let info = ProcessInfoReader.bsdInfo(of: pid) else { break }
                let name = info.name.lowercased()
                if agent.processNames.contains(name) { return pid }
                if fallback == nil, !["zsh", "sh", "bash", "dash", "fish", "env", "login", "python3", "python", "bun"].contains(name) {
                    fallback = pid
                }
                pid = info.ppid
            }
        }
        return fallback
    }

    /// The kernel's status of a process (SRUN, SSLEEP, SSTOP...), nil when it is gone.
    /// A zombie (killed, not yet collected by its parent) counts as gone.
    static func processStatus(_ pid: Int32) -> UInt32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) else { return nil }
        return info.pbi_status
    }
}
