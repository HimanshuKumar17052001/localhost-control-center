import Combine
import Foundation
import LCCCore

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

/// Docker/OrbStack containers, polled every 3s so exit and health alerts work
/// while the notch is collapsed. CPU and memory are only sampled while expanded.
@MainActor
final class ContainersStore: ObservableObject {
    static let pollInterval: TimeInterval = 3
    /// Containers restarted or stopped from the app raise no alerts for this long.
    static let suppressionWindow: TimeInterval = 15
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
    @Published var actionMessage: String?

    /// Receives the alerts of each poll.
    var onAlerts: (([ContainerAlert]) -> Void)?

    var isExpanded = false {
        didSet {
            guard isExpanded != oldValue else { return }
            if isExpanded {
                Task { await self.poll() }
            }
        }
    }

    var needsAttention: Bool {
        ContainerOverview.needsAttention(containers: containers, alertedIDs: alertedIDs)
    }

    var runningCount: Int {
        containers.filter { $0.state == .running }.count
    }

    private let defaults: UserDefaults
    private var client: DockerClient?
    /// Last successful poll, compared with the next one for alerts. Nil after
    /// launch or a lost connection so reconnecting raises no alerts.
    private var baseline: [DockerContainer]?
    private var samples: [String: (sample: DockerStatsSample, takenAt: Date)] = [:]
    private var suppressedUntil: [String: Date] = [:]
    private var pollTask: Task<Void, Never>?
    private var isPolling = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func start() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.poll()
                try? await Task.sleep(nanoseconds: UInt64(ContainersStore.pollInterval * 1_000_000_000))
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

    /// Clears the red attention state once the user has looked at the Containers tab.
    func acknowledgeAlerts() {
        if !alertedIDs.isEmpty { alertedIDs.removeAll() }
    }

    func poll() async {
        guard !isPolling else { return }
        isPolling = true
        defer { isPolling = false }

        let locator = DockerSocketLocator()
        let override = socketOverride
        guard let candidate = locator.locate(override: override) else {
            connection = .notFound(triedPaths: locator.candidates(override: override).map(\.path))
            resetAfterDisconnect()
            return
        }

        let client = self.client(for: candidate.path)
        do {
            let list = try await client.listContainers(all: true)
            connection = .connected(socketPath: candidate.path)
            apply(list)
            if isExpanded {
                await refreshStats(client: client, ids: list.filter { $0.state == .running }.map(\.id))
            }
        } catch {
            connection = .error(message: ContainersStore.describe(error), socketPath: candidate.path)
            resetAfterDisconnect()
        }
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

    /// Stops the container with this id (used by the Ports tab).
    func stopContainer(id: String) {
        guard let container = containers.first(where: { $0.id == id }) else { return }
        stop(container)
    }

    // MARK: - Private

    private var socketOverride: String? {
        defaults.string(forKey: ContainersStore.socketOverrideKey)
    }

    private func client(for path: String) -> DockerClient {
        if let client, client.socketPath == path { return client }
        let created = DockerClient(socketPath: path, timeout: 5)
        client = created
        return created
    }

    private func apply(_ list: [DockerContainer]) {
        let now = Date()
        suppressedUntil = suppressedUntil.filter { $0.value > now }

        if let baseline {
            let alerts = ContainerAlertDetector.diff(
                previous: baseline,
                current: list,
                suppressedIDs: Set(suppressedUntil.keys)
            )
            if !alerts.isEmpty {
                alertedIDs.formUnion(alerts.filter { $0.severity == .error }.map(\.containerID))
                onAlerts?(alerts)
            }
        }
        baseline = list

        let sorted = ContainerOverview.sorted(list)
        if sorted != containers { containers = sorted }
        let pruned = ContainerOverview.pruneAlertedIDs(alertedIDs, containers: list)
        if pruned != alertedIDs { alertedIDs = pruned }

        let running = Set(list.filter { $0.state == .running }.map(\.id))
        usage = usage.filter { running.contains($0.key) }
        samples = samples.filter { running.contains($0.key) }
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
        usage = updated
    }

    private func perform(
        _ verb: String,
        on container: DockerContainer,
        _ action: @escaping @Sendable (DockerClient, String) async throws -> Void
    ) {
        let id = container.id
        let name = container.displayName
        guard let client, !busyIDs.contains(id) else { return }
        suppress(id)
        busyIDs.insert(id)
        actionMessage = nil
        Task { [weak self] in
            var failure: String?
            do {
                try await action(client, id)
            } catch {
                failure = "Could not \(verb) \(name): \(ContainersStore.describe(error))"
            }
            guard let self else { return }
            self.suppress(id)
            self.busyIDs.remove(id)
            self.actionMessage = failure
            await self.poll()
        }
    }

    private func suppress(_ id: String) {
        suppressedUntil[id] = Date().addingTimeInterval(ContainersStore.suppressionWindow)
    }

    private func resetAfterDisconnect() {
        baseline = nil
        samples.removeAll()
        if !containers.isEmpty { containers = [] }
        if !usage.isEmpty { usage = [:] }
        if !alertedIDs.isEmpty { alertedIDs = [] }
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
