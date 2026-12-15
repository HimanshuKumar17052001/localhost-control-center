import AppKit
import Combine
import Foundation
import LCCCore

/// The details of one container with the figures of a fresh stats sample.
struct ContainerInfo: Equatable {
    var details: ContainerDetails
    var network: (received: UInt64, sent: UInt64)?
    var disk: (read: UInt64, written: UInt64)?
    var processes: UInt64?

    static func == (lhs: ContainerInfo, rhs: ContainerInfo) -> Bool {
        lhs.details == rhs.details && lhs.processes == rhs.processes
            && lhs.network?.received == rhs.network?.received && lhs.network?.sent == rhs.network?.sent
            && lhs.disk?.read == rhs.disk?.read && lhs.disk?.written == rhs.disk?.written
    }
}

/// State of the connection to the Docker Engine API socket.
enum DockerConnection: Equatable {
    case searching
    case connected(socketPath: String)
    /// No candidate path exists as a socket.
    case notFound(triedPaths: [String])
    /// A socket exists but talking to it failed (daemon stopped, permission, timeout).
    case error(message: String, socketPath: String)

    var socketPath: String? {
        switch self {
        case .connected(let path), .error(_, let path): return path
        case .searching, .notFound: return nil
        }
    }
}

struct ContainerCounts: Equatable {
    var running: Int
    var total: Int
}

/// Docker/OrbStack containers, polled every 3s while the panel is open and every
/// 5s (10s on battery) while it is closed, so exit and health alerts still work.
/// CPU and memory are only sampled while the panel is open.
@MainActor
final class ContainersStore: ObservableObject {
    static let expandedInterval: TimeInterval = 3
    static let collapsedInterval: TimeInterval = 5
    static let batteryInterval: TimeInterval = 10
    /// Older stats samples are not used for CPU deltas.
    static let maxSampleAge: TimeInterval = 15
    /// UserDefaults key for a custom socket path (`defaults write dev.localhostcontrolcenter.app dockerSocketPath ...`).
    nonisolated static let socketOverrideKey = "dockerSocketPath"

    @Published private(set) var containers: [DockerContainer] = []
    @Published private(set) var usage: [String: ContainerResourceUsage] = [:]
    @Published private(set) var connection: DockerConnection = .searching
    /// Container ids with a restart/stop/start in flight.
    @Published private(set) var busyIDs: Set<String> = []
    /// Containers that raised an error alert and are still down or unhealthy.
    @Published private(set) var alertedIDs: Set<String> = []
    /// Restarting or unhealthy within the last couple of polls (no flicker in a restart loop).
    @Published private(set) var troubledIDs: Set<String> = []
    /// Muted by the user until they recover.
    @Published private(set) var acknowledgedIDs: Set<String> = []
    @Published var actionMessage: String?
    /// The message is about a stop started from a port row: Ports shows it, Containers does not.
    @Published private(set) var actionMessageFromPorts = false
    /// The app that runs the engine the app is connected to (Docker Desktop, OrbStack,
    /// Rancher Desktop), opened by a click on a container. Nil for Colima and others.
    @Published private(set) var dockerApp: DockerApp?

    /// Receives the alerts of each poll, with Docker's reason for each container that answered.
    var onAlerts: (([ContainerAlert], [String: ContainerExit]) -> Void)?
    /// Why each stopped container last stopped, by id (from Docker inspect). Asked when an
    /// alert fires, and for a few stopped containers per poll while the panel is open.
    @Published private(set) var exits: [String: ContainerExit] = [:]
    /// A toast waits at most this long for Docker's answer.
    static let alertInspectTimeout: TimeInterval = 1
    static let inspectsPerPoll = 6

    /// Opening the panel polls at once, with stats.
    var isExpanded = false {
        didSet {
            guard isExpanded != oldValue else { return }
            if isExpanded {
                Task { await self.poll() }
            }
        }
    }

    var needsAttention: Bool {
        ContainerOverview.needsAttention(
            containers: containers,
            alertedIDs: alertedIDs,
            troubledIDs: troubledIDs,
            acknowledgedIDs: acknowledgedIDs
        )
    }

    /// The row shows a Mute button for these.
    func canAcknowledge(_ container: DockerContainer) -> Bool {
        guard !acknowledgedIDs.contains(container.id) else { return false }
        return troubledIDs.contains(container.id) || alertedIDs.contains(container.id)
            || container.state == .restarting || (container.state == .running && container.health == .unhealthy)
    }

    /// Status level with the trouble hold applied, so a restart loop stays red.
    func statusLevel(of container: DockerContainer) -> ContainerStatusLevel {
        troubledIDs.contains(container.id) ? .failing : container.statusLevel
    }

    /// Running and total containers from the last successful poll, kept across
    /// launches; nil only before Docker has ever answered.
    @Published private(set) var lastKnownCounts: ContainerCounts?
    nonisolated static let lastCountsKey = "lastContainerCounts"

    /// "0/1": running of all containers.
    var countsLabel: String? {
        guard let counts = lastKnownCounts else { return nil }
        return "\(counts.running)/\(counts.total)"
    }

    var isReachable: Bool {
        switch connection {
        case .connected, .searching: return true
        case .notFound, .error: return false
        }
    }

    var runningCount: Int {
        containers.filter { $0.state == .running }.count
    }

    private let defaults: UserDefaults
    /// Client of the socket that answered the last poll; used for stats and actions.
    private var client: DockerClient?
    /// Baseline, suppression of app-initiated actions, held exit alerts and restart
    /// cooldowns. Reset on a lost connection so reconnecting raises no alerts.
    private var tracker = ContainerAlertTracker()
    private var samples: [String: (sample: DockerStatsSample, takenAt: Date)] = [:]
    private var pollTask: Task<Void, Never>?
    private var isPolling = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.array(forKey: ContainersStore.lastCountsKey) as? [Int], saved.count == 2 {
            lastKnownCounts = ContainerCounts(running: saved[0], total: saved[1])
        }
    }

    func start() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.poll()
                let interval = Power.interval(
                    expanded: self.isExpanded,
                    open: ContainersStore.expandedInterval,
                    closed: ContainersStore.collapsedInterval,
                    battery: ContainersStore.batteryInterval
                )
                // Hold trouble for two polls so one "running" poll in a loop does not flip it.
                self.tracker.troubleHold = 2 * interval + 2
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Candidate socket paths in priority order, for the "paths tried" banner and the menu.
    func socketCandidates() -> [DockerSocketCandidate] {
        DockerSocketLocator().candidates(override: socketOverride)
    }

    /// Opening the panel shows the crashed containers, so their red state clears.
    /// Ongoing problems (restart loops, unhealthy) stay red until muted or fixed.
    func markSeen() {
        if !alertedIDs.isEmpty { alertedIDs.removeAll() }
    }

    /// The user clicked an alert or Mute: no more alerts and no red notch for these
    /// containers until they have been running and healthy for a while.
    func acknowledge(ids: [String]) {
        guard !ids.isEmpty else { return }
        for id in ids { tracker.acknowledge(id: id) }
        publishTrackerState()
        alertedIDs.subtract(ids)
    }

    func poll() async {
        guard !isPolling else { return }
        isPolling = true
        defer { isPolling = false }

        let locator = DockerSocketLocator()
        let override = socketOverride
        // The socket checks, the requests and the decoding all run off the main actor.
        let existing = await Task.detached(priority: .utility) { locator.existingCandidates(override: override) }.value
        // A stale socket file (runtime not running) is skipped in favor of the next one.
        let cached = client
        let outcome = await DockerSocketSelection.firstAnswering(existing) { candidate in
            let client = cached.flatMap { $0.socketPath == candidate.path ? $0 : nil }
                ?? DockerClient(socketPath: candidate.path, timeout: 5)
            return (client, try await client.listContainers(all: true))
        }
        guard let outcome else {
            setConnection(.notFound(triedPaths: locator.candidates(override: override).map(\.path)))
            resetAfterDisconnect()
            return
        }

        switch outcome.result {
        case .success(let (client, list)):
            self.client = client
            setConnection(.connected(socketPath: outcome.candidate.path))
            let resolved = URL(fileURLWithPath: outcome.candidate.path).resolvingSymlinksInPath().path
            let app = DockerApp.behind(source: outcome.candidate.source, path: outcome.candidate.path, resolvedPath: resolved)
            if app != dockerApp { dockerApp = app }
            let alerts = apply(list)
            if !alerts.isEmpty {
                // Ask Docker why, for at most a second, so the toast can say it.
                let ids = alerts.compactMap { alert -> String? in
                    if case .unhealthy = alert { return nil }
                    return alert.containerID
                }
                let found = await inspectExits(client: client, ids: ids, timeout: ContainersStore.alertInspectTimeout)
                remember(found)
                onAlerts?(alerts, found)
            }
            if isExpanded {
                await refreshStats(client: client, ids: list.filter { $0.state == .running }.map(\.id))
                // Stopped containers in the panel say why too; a few per poll.
                let missing = list.filter { $0.state != .running && exits[$0.id] == nil }.prefix(ContainersStore.inspectsPerPoll).map(\.id)
                remember(await inspectExits(client: client, ids: Array(missing), timeout: 2))
            }
        case .failure(let error):
            setConnection(.error(message: ContainersStore.describe(error), socketPath: outcome.candidate.path))
            resetAfterDisconnect()
        }
    }

    /// Every write to a published value re-renders the views that show it, so a poll
    /// that finds nothing new writes nothing.
    private func setConnection(_ next: DockerConnection) {
        if next != connection { connection = next }
    }

    func restart(_ container: DockerContainer) {
        perform("restart", on: container) { client, id in try await client.restart(id: id) }
    }

    func stop(_ container: DockerContainer) {
        perform("stop", on: container) { client, id in try await client.stop(id: id) }
    }

    func start(_ container: DockerContainer) {
        perform("start", on: container) { client, id in try await client.start(id: id) }
    }

    /// Everything the container's details show, asked when they open and while they
    /// stay open. Nil when Docker does not answer.
    func info(for container: DockerContainer) async -> ContainerInfo? {
        guard let client else { return nil }
        let id = container.id
        async let details = try? client.inspect(id: id)
        async let sample = container.state == .running ? try? client.stats(id: id) : nil
        guard let found = await details else { return nil }
        let stats = await sample
        return ContainerInfo(
            details: found,
            network: stats.flatMap(ContainerStats.networkBytes),
            disk: stats.flatMap(ContainerStats.blockBytes),
            processes: stats.flatMap(ContainerStats.processCount)
        )
    }

    /// Opens Docker Desktop, OrbStack or Rancher Desktop, whichever runs the engine,
    /// with its window in front. Docker Desktop's window belongs to the app inside
    /// Docker.app, which is opened when it runs: opening Docker.app again would only
    /// reach its background process and show nothing.
    func openDockerApp() {
        guard let app = dockerApp else { return }
        let window = app.windowBundleIdentifier.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).first { !$0.isTerminated }?.bundleURL
        }
        guard let url = window ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleIdentifier) else {
            actionMessageFromPorts = false
            actionMessage = "\(app.name) is not installed in Applications."
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in
                self?.actionMessageFromPorts = false
                self?.actionMessage = "Could not open \(app.name): \(error.localizedDescription)"
            }
        }
    }

    /// What Docker says it uses on disk (images, containers, volumes, build cache), for
    /// the Disk section. Nil without a running engine or when it does not answer.
    func diskUsage() async -> Int64? {
        guard let client else { return nil }
        return try? await client.diskUsage().totalBytes
    }

    /// Stops the container with this id (used by the Ports tab and the port toast).
    /// `done` gets nil once it stopped, or what went wrong.
    func stopContainer(id: String, fromPorts: Bool = false, done: ((String?) -> Void)? = nil) {
        guard let container = containers.first(where: { $0.id == id }) else {
            done?("Docker no longer lists it.")
            return
        }
        perform("stop", on: container, fromPorts: fromPorts, done: done) { client, id in try await client.stop(id: id) }
    }

    // MARK: - Private

    private var socketOverride: String? {
        defaults.string(forKey: ContainersStore.socketOverrideKey)
    }

    /// What Docker says about each id, asked in parallel; ids that do not answer within
    /// `timeout` are left out (the toast then shows the bare exit code).
    private func inspectExits(client: DockerClient, ids: [String], timeout: TimeInterval) async -> [String: ContainerExit] {
        guard !ids.isEmpty else { return [:] }
        return await withTaskGroup(of: (String, ContainerExit)?.self) { group in
            for id in Set(ids) {
                group.addTask {
                    guard let exit = try? await client.inspectExit(id: id, timeout: timeout) else { return nil }
                    return (id, exit)
                }
            }
            var found: [String: ContainerExit] = [:]
            for await result in group {
                if let (id, exit) = result { found[id] = exit }
            }
            return found
        }
    }

    private func remember(_ found: [String: ContainerExit]) {
        guard !found.isEmpty else { return }
        let merged = exits.merging(found) { _, new in new }
        if merged != exits { exits = merged }
    }

    /// Returns the alerts of this poll; the caller adds Docker's reasons and posts them.
    private func apply(_ list: [DockerContainer]) -> [ContainerAlert] {
        let alerts = tracker.ingest(list)
        if !alerts.isEmpty {
            alertedIDs.formUnion(alerts.filter { $0.severity == .error }.map(\.containerID))
        }
        defer {
            // A container that runs again has no exit to explain; one that is gone takes its answer with it.
            let stopped = Set(list.filter { $0.state != .running }.map(\.id))
            let kept = exits.filter { stopped.contains($0.key) }
            if kept != exits { exits = kept }
        }

        publishTrackerState()

        let sorted = ContainerOverview.sorted(list)
        if sorted != containers { containers = sorted }
        let counts = ContainerCounts(running: list.filter { $0.state == .running }.count, total: list.count)
        if counts != lastKnownCounts {
            lastKnownCounts = counts
            defaults.set([counts.running, counts.total], forKey: ContainersStore.lastCountsKey)
        }
        let pruned = ContainerOverview.pruneAlertedIDs(alertedIDs, containers: list)
        if pruned != alertedIDs { alertedIDs = pruned }

        let running = Set(list.filter { $0.state == .running }.map(\.id))
        let kept = usage.filter { running.contains($0.key) }
        if kept != usage { usage = kept }
        samples = samples.filter { running.contains($0.key) }
        return alerts
    }

    private func refreshStats(client: DockerClient, ids: [String]) async {
        guard !ids.isEmpty else { return }
        let results = await withTaskGroup(of: (String, DockerStatsSample)?.self) { group -> [(String, DockerStatsSample)] in
            for id in ids {
                group.addTask {
                    guard let sample = try? await client.stats(id: id) else { return nil }
                    return (id, sample)
                }
            }
            var collected: [(String, DockerStatsSample)] = []
            for await item in group {
                if let item { collected.append(item) }
            }
            return collected
        }

        let now = Date()
        var updated = usage
        for (id, sample) in results {
            var previous: DockerStatsSample?
            if let last = samples[id], now.timeIntervalSince(last.takenAt) <= ContainersStore.maxSampleAge {
                previous = last.sample
            }
            var next = ContainerStats.usage(previous: previous, current: sample)
            // Keep showing the last CPU figure until a second sample allows a new one.
            if next.cpuPercent == nil, previous == nil {
                next.cpuPercent = updated[id]?.cpuPercent
            }
            updated[id] = next
            samples[id] = (sample, now)
        }
        if updated != usage { usage = updated }
    }

    private func perform(
        _ verb: String,
        on container: DockerContainer,
        fromPorts: Bool = false,
        done: ((String?) -> Void)? = nil,
        _ action: @escaping @Sendable (DockerClient, String) async throws -> Void
    ) {
        let id = container.id
        let name = container.displayName
        guard let client else {
            done?("Docker is not connected.")
            return
        }
        guard !busyIDs.contains(id) else {
            done?("It is already being changed.")
            return
        }
        suppress(id)
        busyIDs.insert(id)
        actionMessage = nil
        Task { [weak self] in
            var failure: String?
            var reason: String?
            do {
                try await action(client, id)
            } catch {
                reason = ContainersStore.describe(error)
                failure = "Could not \(verb) \(name): \(reason ?? "")"
            }
            guard let self else { return }
            self.suppress(id)
            self.busyIDs.remove(id)
            // A toast shows its own result; the panel banner is for the panel's buttons.
            if done == nil {
                self.actionMessageFromPorts = fromPorts
                self.actionMessage = failure
            }
            await self.poll()
            done?(reason)
        }
    }

    private func publishTrackerState() {
        let troubled = tracker.troubledIDs()
        if troubled != troubledIDs { troubledIDs = troubled }
        if tracker.acknowledgedIDs != acknowledgedIDs { acknowledgedIDs = tracker.acknowledgedIDs }
    }

    private func suppress(_ id: String) {
        tracker.suppress(id: id)
    }

    private func resetAfterDisconnect() {
        tracker.reset()
        samples.removeAll()
        if !containers.isEmpty { containers = [] }
        if !usage.isEmpty { usage = [:] }
        if !alertedIDs.isEmpty { alertedIDs = [] }
        publishTrackerState()
    }

    nonisolated static func describe(_ error: Error) -> String {
        switch error {
        case DockerClientError.transport(.connectionRefused):
            return "Docker is not running (connection refused)"
        case DockerClientError.transport(.permissionDenied):
            return "Permission denied opening the Docker socket"
        case DockerClientError.transport(.timeout):
            return "Docker did not answer in time"
        default:
            return error.localizedDescription
        }
    }
}
