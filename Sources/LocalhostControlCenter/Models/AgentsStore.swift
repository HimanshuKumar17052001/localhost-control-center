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
    /// The tool and its input, to match the PostToolUse of a prompt answered in the terminal.
    let fingerprint: String?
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
    /// Connected by an earlier version: Connect again adds the hooks added since.
    @Published private(set) var outdated: Set<AgentKind> = []

    /// Called for a change worth a toast.
    var onAttention: ((AgentTransition) -> Void)?
    /// A new prompt the notch can answer: its toast offers Deny and Allow.
    var onApprovalRequested: ((PendingApproval) -> Void)?
    /// A prompt was answered or went away, however it happened: its toast goes too.
    var onApprovalGone: ((UUID) -> Void)?

    private var state = AgentSessions()
    private var server: AgentSocketServer?
    private var watch: Task<Void, Never>?
    /// When each session started working, to toast only turns that took a while.
    private var workingSince: [String: Date] = [:]
    /// The agent process each session's app was looked up for (0 when none was found
    /// above the hook), so the lookup runs once per process, not on every event.
    /// Agent processes taken off the list with Clear, by their start: the scan leaves them out.
    private var cleared: [Int32: Date] = [:]
    private var hostLookedUp: [String: Int32] = [:]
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
            await self?.findRunning()
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                self?.checkProcesses()
                tick += 1
                if tick % 5 == 0 { await self?.findRunning() }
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
        let states = Dictionary(uniqueKeysWithValues: AgentConnector.connectable.map { ($0, AgentConnector.state(of: $0)) })
        let now = Set(states.filter { $0.value == .connected || $0.value == .outdated }.keys)
        if now != connected { connected = now }
        let old = Set(states.filter { $0.value == .outdated }.keys)
        if old != outdated { outdated = old }
    }

    /// Connect again for each agent connected by an earlier version, with the same dialog.
    func updateHooks() {
        for agent in outdated.sorted(by: { $0.rawValue < $1.rawValue }) { AgentConnectFlow.connect(agent) }
        refreshConnections()
    }

    /// Agents found on this Mac: their config folder exists.
    var installed: [AgentKind] {
        AgentConnector.connectable.filter { AgentConnector.state(of: $0) != .notInstalled }
    }

    // MARK: - Decisions

    /// Sends the choice to the agent. Returns why it did not reach it, or nil.
    @discardableResult
    func decide(_ id: UUID, _ decision: AgentDecision) -> String? {
        guard let approval = approvals.first(where: { $0.id == id }) else { return "This request was already answered." }
        // A card or toast that just appeared may sit under a click meant for something
        // else: allow and deny count only once it has been on screen for a moment.
        if decision != .answerInTerminal, Date().timeIntervalSince(approval.receivedAt) < AgentsStore.armDelay {
            return "Too soon after it appeared; click again."
        }
        let output = decision.hookOutput(for: approval.agent, request: approval.request)
        let delivered = server?.respond(to: id, output: output) ?? false
        drop(id)
        guard delivered || decision == .answerInTerminal else {
            return "\(approval.agent.displayName) stopped waiting; answer in its terminal."
        }
        return nil
    }

    // MARK: - The list

    /// Goes on with what the version before an update knew. Processes that ended meanwhile
    /// are noticed as ever.
    func restore(_ known: [AgentSession]) {
        // The agents whose prompts waited here ask in their terminals now.
        let known = known.map { session in
            var session = session
            session.pendingApprovals = []
            return session
        }
        state = AgentSessions(known)
        for session in known {
            hostLookedUp[session.id] = session.pid ?? 0
            if session.state == .working { workingSince[session.id] = session.since }
        }
        sessions = state.ordered
    }

    /// Checks every agent process now, as the 3-second check would: a session whose
    /// process is gone ends, and agents connected or disconnected meanwhile show.
    func refresh() {
        refreshConnections()
        checkProcesses()
    }

    /// Takes every session off the list, except those with a prompt waiting in the
    /// notch. Agents still running come back with their next hook event.
    func clear() {
        let keep = Set(approvals.map(\.sessionKey))
        // Found in the process list, they would be back at the next look: they stay off
        // until their hooks report.
        for session in state.sessions.values where !keep.contains(session.id) {
            if let pid = session.pid, let started = ProcessInfoReader.bsdInfo(of: pid)?.startedAt { cleared[pid] = started }
        }
        state.removeAll(except: keep)
        workingSince = workingSince.filter { keep.contains($0.key) }
        hostLookedUp = hostLookedUp.filter { keep.contains($0.key) }
        sessions = state.ordered
    }

    // MARK: - Showing an agent

    /// Brings the terminal or editor the session runs in forward, at its tab when the
    /// app can. False when that app is not known or no longer runs.
    @discardableResult
    func showHost(of sessionID: String) -> Bool {
        guard let host = state.sessions[sessionID]?.host else { return false }
        return AgentHostFocus.bringForward(host)
    }

    // MARK: - Events

    private func receive(_ request: AgentSocketServer.Request) {
        let envelope = request.envelope
        guard let event = envelope.event else { return }
        let found = agentProcess(from: envelope.parentPIDs + [request.peerPID].compactMap { $0 }, agent: event.agent)
        let pid = found?.pid
        let key = AgentSessions.key(agent: event.agent, sessionID: event.sessionID, pid: pid)

        // A prompt answered elsewhere leaves the notch at once: the tool it asked for ran
        // (answered in the terminal), or the user sent a new message.
        if envelope.isNewPrompt {
            resolve(approvals.filter { $0.sessionKey == key }.map(\.id))
        } else if envelope.isAfterTool, let fingerprint = envelope.toolFingerprint {
            let same = approvals.filter { $0.sessionKey == key && $0.fingerprint == fingerprint }
            // If the agent reworded the input, the one waiting prompt for the same tool is it.
            let tool = approvals.filter { $0.sessionKey == key && $0.fingerprint?.hasPrefix(fingerprint.prefix { $0 != "\u{1F}" } + "\u{1F}") == true }
            resolve((same.isEmpty && tool.count == 1 ? tool : same).map(\.id))
        }

        var added: PendingApproval?
        if case .permissionRequested(let ask) = event.kind, request.awaitsDecision, event.agent.canAnswerApprovals {
            let approval = PendingApproval(
                id: request.id, agent: event.agent, sessionKey: key, request: ask, receivedAt: Date(),
                deadline: Date().addingTimeInterval(TimeInterval(envelope.wait)),
                projectName: event.cwd.map { ($0 as NSString).lastPathComponent },
                fingerprint: envelope.toolFingerprint
            )
            approvals.append(approval)
            added = approval
        }
        var host: AgentHost?
        if hostLookedUp[key] != (pid ?? 0) {
            hostLookedUp[key] = pid ?? 0
            host = AgentHostFocus.find(agentPID: pid, hint: envelope.hostHint)
        }
        // A new conversation in the same agent process ends the ones it had before.
        if event.kind == .sessionStarted, let found, found.name == event.agent.programName {
            apply(state.endOthers(agent: event.agent, pid: found.pid, except: key))
        }
        apply(state.apply(event, pid: pid, approvalID: added?.id, host: host))
        reconcile()
        if let added { onApprovalRequested?(added) }
    }

    /// The helper went away or ran out of time: the terminal asks now.
    private func helperLeft(_ id: UUID) {
        guard approvals.contains(where: { $0.id == id }) else { return }
        drop(id)
    }

    /// Prompts answered elsewhere: the waiting helpers (if any are left) get no decision,
    /// so their agents carry on with what the user chose there.
    private func resolve(_ ids: [UUID]) {
        for id in ids {
            server?.respond(to: id, output: nil)
            drop(id)
        }
    }

    /// Removes a card, its session's claim on it and its toast.
    private func drop(_ id: UUID) {
        approvals.removeAll { $0.id == id }
        apply(state.resolveApproval(id))
        onApprovalGone?(id)
    }

    /// Cards whose session no longer waits on them (the turn ended, the user pressed
    /// Esc, the process went away) go, so nothing stale stays in the notch.
    private func reconcile() {
        let waiting = Set(state.sessions.values.flatMap(\.pendingApprovals))
        resolve(approvals.map(\.id).filter { !waiting.contains($0) })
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
        case .needsApproval:
            workingSince.removeValue(forKey: key)
            // A prompt the notch can answer has its own toast, with Deny and Allow.
            if transition.session.pendingApprovals.isEmpty { onAttention?(transition) }
        case .waitingForInput, .failed, .endedAbruptly:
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
        hostLookedUp = hostLookedUp.filter { state.sessions[$0.key] != nil }
        // Approvals whose helper outlived its deadline (should not happen) go too.
        resolve(approvals.filter { $0.deadline.addingTimeInterval(5) < Date() }.map(\.id))
        reconcile()
        if changes.isEmpty {
            let ordered = state.ordered
            if ordered != sessions { sessions = ordered }
        } else {
            apply(changes)
        }
    }

    /// Agents running in a terminal that no hook has told about (started before the app, or
    /// not connected) show as started, with the app they run in.
    private func findRunning() async {
        let found = await Task.detached(priority: .utility) {
            AgentProcessScan.agents(pids: AgentProcessScan.allPIDs(), info: ProcessInfoReader.bsdInfo(of:), arguments: AgentProcessScan.arguments(of:), cwd: ProcessInfoReader.cwd(of:))
        }.value
        var changes: [AgentTransition] = []
        cleared = cleared.filter { ProcessInfoReader.bsdInfo(of: $0.key)?.startedAt == $0.value }
        for agent in found where !state.sessions.values.contains(where: { $0.pid == agent.pid }) && cleared[agent.pid] == nil {
            let connectable = AgentConnector.connectable.contains(agent.agent) && !connected.contains(agent.agent)
            let detail = connectable ? "Connect \(agent.agent.displayName) in the menu to see what it does" : nil
            let host = AgentHostFocus.find(agentPID: agent.pid, hint: AgentHostHint())
            if let change = state.processStarted(agent: agent.agent, pid: agent.pid, cwd: agent.cwd, detail: detail, host: host) { changes.append(change) }
        }
        apply(changes)
        if changes.isEmpty, state.ordered != sessions { sessions = state.ordered }
    }

    /// The agent behind a hook: starting from the helper's parent and grandparent (and
    /// the helper itself, if it is still there), the first process named like the
    /// agent, or else the first that is not a shell or a script runner. `name` is the
    /// process's name, lowercased.
    private func agentProcess(from starts: [Int32], agent: AgentKind) -> (pid: Int32, name: String)? {
        var fallback: (pid: Int32, name: String)?
        for start in starts {
            var pid = start
            for _ in 0..<12 {
                guard pid > 1, let info = ProcessInfoReader.bsdInfo(of: pid) else { break }
                let name = info.name.lowercased()
                if agent.processNames.contains(name) { return (pid, name) }
                if fallback == nil, !["zsh", "sh", "bash", "dash", "fish", "env", "login", "python3", "python", "bun"].contains(name) {
                    fallback = (pid, name)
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
