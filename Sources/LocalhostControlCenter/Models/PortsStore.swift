import Combine
import Foundation
import LCCCore

/// Listening TCP ports, refreshed with lsof in the background.
@MainActor
final class PortsStore: ObservableObject {
    static let expandedInterval: TimeInterval = 3
    static let collapsedInterval: TimeInterval = 10
    /// Wait after SIGTERM before deciding the process ignored it.
    static let forceKillDelay: TimeInterval = 2

    @Published private(set) var ports: [ListeningPort] = []
    @Published private(set) var lastError: String?
    @Published private(set) var hasLoaded = false
    /// Port ids with a kill in flight.
    @Published private(set) var killingIDs: Set<String> = []
    /// Pids that still listen after SIGTERM; the UI offers Force Kill for them.
    @Published private(set) var stubbornPIDs: Set<Int32> = []
    /// Result of the last kill, shown as a banner in the Ports tab.
    @Published var actionMessage: String?

    /// Poll faster while the panel is open.
    var isExpanded = false {
        didSet {
            if isExpanded != oldValue { restartPolling() }
        }
    }

    private let scanner = PortScanner(timeout: 3)
    private var pollTask: Task<Void, Never>?
    private var isScanning = false

    func start() {
        restartPolling()
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    func refresh() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        do {
            let result = try await scanner.scanAsync()
            ports = result
            lastError = nil
            stubbornPIDs.formIntersection(result.map(\.pid))
        } catch {
            lastError = error.localizedDescription
        }
        hasLoaded = true
    }

    /// Sends SIGTERM (or SIGKILL when `force`), refreshes after ~0.5s and, if the
    /// process still listens after 2s, marks it so the row offers Force Kill.
    func kill(_ port: ListeningPort, force: Bool) {
        let pid = port.pid
        let id = port.id
        let label = "\(port.processName) (pid \(pid))"
        switch ProcessControl.terminate(pid: pid, force: force) {
        case .success:
            actionMessage = nil
            killingIDs.insert(id)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                await self?.refresh()
                try? await Task.sleep(nanoseconds: UInt64((PortsStore.forceKillDelay - 0.5) * 1_000_000_000))
                guard let self else { return }
                await self.refresh()
                self.killingIDs.remove(id)
                let stillListening = self.ports.contains { $0.pid == pid }
                if stillListening && ProcessControl.isAlive(pid: pid) {
                    if force {
                        self.actionMessage = "\(label) is still running after SIGKILL"
                    } else {
                        self.stubbornPIDs.insert(pid)
                        self.actionMessage = "\(label) ignored SIGTERM. Use Force Kill to send SIGKILL."
                    }
                } else {
                    self.stubbornPIDs.remove(pid)
                }
            }
        case .failure(.alreadyGone):
            stubbornPIDs.remove(pid)
            Task { await self.refresh() }
        case .failure(let error):
            actionMessage = "\(label): \(error.localizedDescription)"
        }
    }

    private func restartPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                let interval = self.isExpanded ? PortsStore.expandedInterval : PortsStore.collapsedInterval
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }
}
