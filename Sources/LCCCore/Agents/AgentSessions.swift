import Foundation

/// Where an agent session stands.
public enum AgentState: Equatable, Sendable, Codable {
    /// Started; no prompt yet.
    case started
    case working
    /// A permission prompt waits for an answer, in the notch or the terminal.
    case needsApproval
    /// The agent waits for the user's next message or an answer to a question.
    case waitingForInput
    /// The last turn finished.
    case finished
    case failed(String)
    /// The user stopped the turn (Esc).
    case interrupted
    /// The agent's process is stopped (Ctrl-Z, `kill -STOP`).
    case paused
    case ended
    /// The process went away without the agent saying the session ended: closed
    /// terminal, crash or `kill -9`.
    case endedAbruptly

    /// The user is needed: shown first, and announced with a toast.
    public var needsAttention: Bool {
        switch self {
        case .needsApproval, .waitingForInput, .failed, .endedAbruptly: return true
        default: return false
        }
    }

    public var isOver: Bool { self == .ended || self == .endedAbruptly }

    public var label: String {
        switch self {
        case .started: return "Started"
        case .working: return "Working"
        case .needsApproval: return "Needs approval"
        case .waitingForInput: return "Waiting for you"
        case .finished: return "Finished"
        case .failed: return "Failed"
        case .interrupted: return "Interrupted"
        case .paused: return "Paused"
        case .ended: return "Ended"
        case .endedAbruptly: return "Ended abruptly"
        }
    }
}

public struct AgentSession: Equatable, Sendable, Identifiable, Codable {
    public var id: String
    public var agent: AgentKind
    public var sessionID: String?
    public var cwd: String?
    /// The agent's own process, found above its hook process.
    public var pid: Int32?
    public var state: AgentState
    /// When the current state began.
    public var since: Date
    /// The last message, error, or the request waiting for approval.
    public var detail: String?
    public var lastEvent: Date
    /// Permission prompts this session waits on, oldest first.
    public var pendingApprovals: [UUID]
    /// The terminal or editor it runs in, when the app found it.
    public var host: AgentHost? = nil
    /// Found in the process list, with no hook to say how it ended: its end is not a crash.
    public var foundRunning: Bool? = nil

    public var projectName: String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        return (cwd as NSString).lastPathComponent
    }
}

/// A state change worth telling the user about.
public struct AgentTransition: Equatable, Sendable {
    public var session: AgentSession
    public var previous: AgentState?
}

/// Every agent session the hooks and the process list told the app about.
public struct AgentSessions: Sendable {
    public private(set) var sessions: [String: AgentSession] = [:]
    /// Ended sessions stay listed this long.
    public static let endedKeep: TimeInterval = 10 * 60
    /// Sessions with no event for this long are dropped (the process list keeps live ones).
    public static let staleAfter: TimeInterval = 12 * 60 * 60

    /// `sessions`: what an earlier run of the app knew.
    public init(_ sessions: [AgentSession] = []) {
        self.sessions = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    }

    public static func key(agent: AgentKind, sessionID: String?, pid: Int32?) -> String {
        if let sessionID { return "\(agent.rawValue):\(sessionID)" }
        if let pid { return "\(agent.rawValue):pid:\(pid)" }
        return "\(agent.rawValue):unknown"
    }

    /// Applies one hook event. `approvalID` names the permission prompt the notch can
    /// answer, when the event is one; `host` the app the agent runs in, when it was just
    /// looked up. Returns the change when the state changed.
    @discardableResult
    public mutating func apply(_ event: AgentEvent, pid: Int32?, approvalID: UUID? = nil, host: AgentHost? = nil, now: Date = Date()) -> AgentTransition? {
        let key = AgentSessions.key(agent: event.agent, sessionID: event.sessionID, pid: pid)
        // Found in the process list before its hooks said anything: this is that row.
        let found = AgentSessions.key(agent: event.agent, sessionID: nil, pid: pid)
        var known = sessions[key]
        if key != found, known == nil, var listed = sessions[found], !listed.state.isOver {
            sessions.removeValue(forKey: found)
            listed.id = key
            listed.sessionID = event.sessionID
            // What it said while nothing was known ("Connect …") is past.
            listed.detail = nil
            listed.foundRunning = nil
            known = listed
        }
        var session = known ?? AgentSession(
            id: key, agent: event.agent, sessionID: event.sessionID, cwd: event.cwd, pid: pid,
            state: .started, since: now, detail: nil, lastEvent: now, pendingApprovals: []
        )
        let previous = known?.state
        if let cwd = event.cwd { session.cwd = cwd }
        if let pid { session.pid = pid }
        if let host { session.host = host }
        session.lastEvent = now

        let next: AgentState
        switch event.kind {
        case .sessionStarted:
            next = .started
            session.pendingApprovals = []
            session.detail = nil
        case .working:
            next = session.pendingApprovals.isEmpty ? .working : .needsApproval
        case .permissionRequested(let request):
            if let approvalID { session.pendingApprovals.append(approvalID) }
            session.detail = "\(request.toolName): \(request.summary)"
            next = .needsApproval
        case .needsPermissionNotice(let message):
            if session.pendingApprovals.isEmpty, let message { session.detail = message }
            next = .needsApproval
        case .waitingForInput(let message):
            if let message { session.detail = message }
            next = session.pendingApprovals.isEmpty ? .waitingForInput : .needsApproval
        case .finished(let message):
            session.pendingApprovals = []
            session.detail = message ?? session.detail
            next = .finished
        case .failed(let message):
            session.pendingApprovals = []
            session.detail = message
            next = .failed(message)
        case .interrupted:
            session.pendingApprovals = []
            next = .interrupted
        case .sessionEnded:
            session.pendingApprovals = []
            next = .ended
        }
        return set(&session, to: next, key: key, previous: previous, now: now)
    }

    /// A permission prompt was answered (in the notch or the terminal) or its hook went
    /// away: the agent carries on.
    @discardableResult
    public mutating func resolveApproval(_ id: UUID, now: Date = Date()) -> AgentTransition? {
        guard let key = sessions.first(where: { $0.value.pendingApprovals.contains(id) })?.key,
              var session = sessions[key] else { return nil }
        session.pendingApprovals.removeAll { $0 == id }
        guard session.pendingApprovals.isEmpty, session.state == .needsApproval else {
            sessions[key] = session
            return nil
        }
        return set(&session, to: .working, key: key, previous: session.state, now: now)
    }

    /// The process list no longer has this agent process.
    @discardableResult
    public mutating func processEnded(pid: Int32, now: Date = Date()) -> [AgentTransition] {
        var changes: [AgentTransition] = []
        for (key, value) in sessions where value.pid == pid && !value.state.isOver {
            var session = value
            session.pendingApprovals = []
            let end: AgentState = value.foundRunning == true ? .ended : .endedAbruptly
            if let change = set(&session, to: end, key: key, previous: value.state, now: now) { changes.append(change) }
        }
        return changes
    }

    /// The process list shows this agent process stopped (state T) or running again.
    @discardableResult
    public mutating func processPaused(pid: Int32, _ paused: Bool, now: Date = Date()) -> [AgentTransition] {
        var changes: [AgentTransition] = []
        for (key, value) in sessions where value.pid == pid && !value.state.isOver {
            var session = value
            if paused, value.state != .paused {
                if let change = set(&session, to: .paused, key: key, previous: value.state, now: now) { changes.append(change) }
            } else if !paused, value.state == .paused {
                if let change = set(&session, to: session.pendingApprovals.isEmpty ? .working : .needsApproval,
                                    key: key, previous: value.state, now: now) { changes.append(change) }
            }
        }
        return changes
    }

    /// An agent process the hooks never mentioned: shown as started, so a session
    /// started without hooks (or before they were connected) still appears.
    @discardableResult
    public mutating func processStarted(agent: AgentKind, pid: Int32, cwd: String?, detail: String? = nil, host: AgentHost? = nil, now: Date = Date()) -> AgentTransition? {
        guard !sessions.values.contains(where: { $0.pid == pid }) else { return nil }
        let key = AgentSessions.key(agent: agent, sessionID: nil, pid: pid)
        var session = AgentSession(id: key, agent: agent, sessionID: nil, cwd: cwd, pid: pid, state: .started,
                                   since: now, detail: detail, lastEvent: now, pendingApprovals: [])
        session.host = host
        session.foundRunning = true
        return set(&session, to: .started, key: key, previous: nil, now: now)
    }

    /// A new session started in the same agent process: the conversations it had
    /// before are over (`/clear`, `/resume`, a new chat), even when no SessionEnd said
    /// so. Only for a process that is the agent itself; one process runs one
    /// conversation at a time.
    @discardableResult
    public mutating func endOthers(agent: AgentKind, pid: Int32, except key: String, now: Date = Date()) -> [AgentTransition] {
        var changes: [AgentTransition] = []
        // One found in the process list is not a conversation: its hook takes the row over.
        for (other, value) in sessions where other != key && value.agent == agent && value.pid == pid && !value.state.isOver && value.sessionID != nil {
            var session = value
            session.pendingApprovals = []
            if let change = set(&session, to: .ended, key: other, previous: value.state, now: now) { changes.append(change) }
        }
        return changes
    }

    /// Takes sessions off the list, except the ones named. An agent still running
    /// comes back with its next hook event.
    public mutating func removeAll(except keep: Set<String>) {
        sessions = sessions.filter { keep.contains($0.key) }
    }

    /// Drops ended sessions after a while, and sessions silent for half a day.
    public mutating func prune(now: Date = Date(), livePIDs: Set<Int32>? = nil) {
        sessions = sessions.filter { _, session in
            if session.state.isOver { return now.timeIntervalSince(session.since) < AgentSessions.endedKeep }
            if let pid = session.pid, let livePIDs, livePIDs.contains(pid) { return true }
            return now.timeIntervalSince(session.lastEvent) < AgentSessions.staleAfter
        }
    }

    /// Sessions that need the user first, then running ones, newest first.
    public var ordered: [AgentSession] {
        sessions.values.sorted { lhs, rhs in
            func rank(_ state: AgentState) -> Int {
                if state.needsAttention { return 0 }
                if state.isOver { return 2 }
                return 1
            }
            if rank(lhs.state) != rank(rhs.state) { return rank(lhs.state) < rank(rhs.state) }
            return lhs.lastEvent > rhs.lastEvent
        }
    }

    private mutating func set(_ session: inout AgentSession, to next: AgentState, key: String, previous: AgentState?, now: Date) -> AgentTransition? {
        let changed = session.state != next || previous == nil
        if session.state != next { session.since = now }
        session.state = next
        sessions[key] = session
        return changed ? AgentTransition(session: session, previous: previous) : nil
    }
}
