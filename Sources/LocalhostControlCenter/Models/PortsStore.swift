import AppKit
import Combine
import Foundation
import LCCCore

/// A tunnel that was listening and is gone. Kept until restarted or dismissed.
struct StoppedTunnel: Identifiable, Hashable {
    var tunnel: Tunnel
    var cwd: String?
    var stoppedAt: Date

    var id: String { tunnel.id }
}

/// Listening TCP ports, refreshed with lsof in the background, plus the tunnels
/// among them, user labels and the last holder of each port.
@MainActor
final class PortsStore: ObservableObject {
    static let expandedInterval: TimeInterval = 3
    static let collapsedInterval: TimeInterval = 15
    static let batteryInterval: TimeInterval = 30
    /// A Ctrl-C'd tunnel command this recent explains a tunnel that went away.
    static let interruptMatchWindow: TimeInterval = 60

    @Published private(set) var ports: [ListeningPort] = []
    /// `kubectl port-forward` and `ssh -L` processes that are listening now.
    @Published private(set) var tunnels: [Tunnel] = []
    @Published private(set) var stoppedTunnels: [StoppedTunnel] = []
    @Published private(set) var book = PortBook()
    @Published private(set) var lastError: String?
    @Published private(set) var hasLoaded = false
    /// The last count a scan returned, kept across launches and failed scans, so
    /// the collapsed notch always has a real number to show.
    @Published private(set) var lastKnownCount: Int? = UserDefaults.standard.object(forKey: PortsStore.lastCountKey) as? Int
    nonisolated static let lastCountKey = "lastPortCount"
    @Published private(set) var stoppingPIDs: Set<Int32> = []
    /// Only a listener that still held its port after SIGTERM is eligible for Force Kill.
    @Published private(set) var stubbornTargets: Set<ListenerTarget> = []
    /// Result of the last kill, shown as a banner in the Ports section.
    @Published var actionMessage: String?
    /// Dev servers whose terminal is gone, by pid, without the ones the user keeps.
    @Published private(set) var leftRunning: [Int32: LeftRunningServer] = [:]
    /// Servers the user chose to keep ("pid:start"), kept across launches. A server that
    /// restarts has a new key, so it is listed again.
    @Published private(set) var keptServers: Set<String> = Set(UserDefaults.standard.stringArray(forKey: PortsStore.keptKey) ?? [])
    nonisolated static let keptKey = "keptServers"
    /// Bumped to open the System group (the AirPlay toast was clicked).
    @Published var revealSystemGroup = 0

    /// Ports that do not belong to a tunnel (tunnels have their own rows).
    var plainPorts: [ListeningPort] {
        let tunnelPIDs = Set(tunnels.map(\.pid))
        return ports.filter { !tunnelPIDs.contains($0.pid) }
    }

    var recentlyFreed: [(port: UInt16, holder: PortHolder)] {
        book.recentlyFreed(listening: Set(ports.map(\.port)))
    }

    /// Called when a tunnel stops without the user pressing Ctrl-C on it.
    var onTunnelStopped: ((Tunnel) -> Void)?

    /// Poll faster while the panel is open. Opening scans at once, so the list is
    /// fresh; closing only slows the schedule down (a scan would land mid-close and
    /// redraw a list nobody sees).
    var isExpanded = false {
        didSet {
            if isExpanded != oldValue { restartPolling(scanNow: isExpanded) }
        }
    }

    private let containers: ContainersStore
    private let scanner = PortScanner(timeout: 3)
    private let scanAll: @Sendable () throws -> [ListeningPort]
    private let bookPath: String
    private var pollTask: Task<Void, Never>?
    private var isScanning = false
    private var cwds: [Int32: String] = [:]
    private var recentInterrupts: [(command: String, at: Date)] = []
    /// Processes this app stopped in the last minute, with their parents, so the shell
    /// that reports their command ending can be told the app stopped it.
    private var recentStops: [StopRecord] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var lastSave = Date()

    init(
        containers: ContainersStore, bookPath: String = AppPaths.portBookPath,
        scanAll: @escaping @Sendable () throws -> [ListeningPort] = { try PortScanner().scan() }
    ) {
        self.scanAll = scanAll
        self.containers = containers
        self.bookPath = bookPath
        book = PortBook.load(from: bookPath)
    }

    func start() {
        restartPolling()
        // Apps starting or quitting often open or close ports; look sooner.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshSoon() }
            })
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers = []
    }

    /// lsof, ps and the working-directory lookups run off the main actor; only the
    /// results are applied here.
    func refresh() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        let scanAll = self.scanAll
        let known = Set(cwds.keys)
        let ownPID = getpid()
        let outcome = await Task.detached(priority: .utility) { () -> Result<(ports: [ListeningPort], cwds: [Int32: String], leftRunning: [Int32: LeftRunningServer]), Error> in
            Result {
                let scanStarted = Date()
                var ports = try scanAll()
                let pids = Set(ports.map(\.pid))
                let processes = Dictionary(uniqueKeysWithValues: pids.compactMap { pid in
                    ProcessInfoReader.bsdInfo(of: pid).map { (pid, $0) }
                })
                for index in ports.indices {
                    let port = ports[index]
                    if let process = processes[port.pid], process.uid == getuid(), process.startedAt <= scanStarted {
                        ports[index].ownedProcessStart = process.startedAt
                    }
                }
                var found: [Int32: String] = [:]
                for pid in pids where !known.contains(pid) {
                    if let cwd = ProcessInfoReader.cwd(of: pid) { found[pid] = cwd }
                }
                // Dev servers whose terminal is gone (a few proc_pidinfo calls each).
                var left: [Int32: LeftRunningServer] = [:]
                for port in ports where left[port.pid] == nil && port.pid != ownPID {
                    let killable = KillPolicy.classify(processName: port.processName, commandLine: port.commandLine) == .killable
                    if let server = LeftRunning.server(for: port, isKillable: killable, info: { processes[$0] ?? ProcessInfoReader.bsdInfo(of: $0) }, cwd: ProcessInfoReader.cwd(of:)) {
                        left[port.pid] = server
                    }
                }
                return (ports, found, left)
            }
        }.value
        switch outcome {
        case .success(let scan):
            apply(scan.ports, newCwds: scan.cwds)
            applyLeftRunning(scan.leftRunning)
            // Unchanged values are not written: every write re-renders the list.
            if lastError != nil { lastError = nil }
        case .failure(let error):
            lastError = error.localizedDescription
        }
        if !hasLoaded { hasLoaded = true }
    }

    // MARK: - Labels

    func label(for port: UInt16) -> String? {
        book.label(for: port)
    }

    func setLabel(_ text: String, for port: UInt16) {
        guard book.setLabel(text, for: port) else { return }
        saveBook()
    }

    // MARK: - Tunnels

    /// The hook reported a command stopped with Ctrl-C. If it was a tunnel, its
    /// disappearance is on purpose and raises nothing.
    /// True when `event` reports a command that ended because this app stopped one of
    /// its processes.
    func stopExplains(_ event: CommandEvent, now: Date = Date()) -> Bool {
        recentStops.removeAll { now.timeIntervalSince($0.at) > 60 }
        return StopAttribution.explains(event, stops: recentStops)
    }

    func noteInterrupted(command: String) {
        let key = PortsStore.normalize(command)
        recentInterrupts.append((key, Date()))
        // The tunnel may already have been marked stopped by an earlier scan.
        stoppedTunnels.removeAll { PortsStore.normalize($0.tunnel.commandLine) == key }
    }

    func restart(_ stopped: StoppedTunnel) {
        do {
            try TerminalLauncher.run(stopped.tunnel.commandLine, in: stopped.cwd)
            stoppedTunnels.removeAll { $0.id == stopped.id }
            refreshSoon(after: 3)
        } catch {
            actionMessage = "Could not restart: \(error.localizedDescription)"
        }
    }

    func dismiss(_ stopped: StoppedTunnel) {
        stoppedTunnels.removeAll { $0.id == stopped.id }
    }

    func needsForce(_ port: ListeningPort) -> Bool {
        guard let target = port.stopTarget else { return false }
        return stubbornTargets.contains(target)
    }

    /// The row supplies the target that was visible when the action was chosen.
    func kill(_ port: ListeningPort, force: Bool, tunnelCommand: String? = nil) {
        guard let target = port.stopTarget else {
            actionMessage = ProcessControlError.cannotVerify.localizedDescription
            Task { await refresh() }
            return
        }
        Task {
            let outcome = await stopHolder(target, force: force, tunnelCommand: tunnelCommand)
            let label = "\(port.processName) (pid \(port.pid))"
            switch outcome {
            case .stopped:
                actionMessage = nil
            case .stillRunning:
                actionMessage = force ? "\(label) is still running after SIGKILL" : "\(label) ignored SIGTERM. Use Force Kill to send SIGKILL."
            case .failed(let message):
                actionMessage = message
            }
        }
    }

    // MARK: - Left running

    /// Keep: not listed as left running again until it restarts.
    func keep(_ server: LeftRunningServer) {
        keptServers.insert(server.keepKey)
        UserDefaults.standard.set(Array(keptServers).sorted(), forKey: PortsStore.keptKey)
        leftRunning[server.pid] = nil
    }

    private func applyLeftRunning(_ found: [Int32: LeftRunningServer]) {
        let shown = found.filter { !keptServers.contains($0.value.keepKey) }
        if shown != leftRunning { leftRunning = shown }
        // Forget kept servers that no longer listen, so the list does not grow.
        let listening = Set(ports.map(\.pid))
        let kept = keptServers.filter { key in key.split(separator: ":").first.flatMap { Int32($0) }.map(listening.contains) ?? false }
        if kept != keptServers {
            keptServers = kept
            UserDefaults.standard.set(Array(kept).sorted(), forKey: PortsStore.keptKey)
        }
    }

    // MARK: - Port taken

    /// How long a Stop from a toast waits for the process to release its port.
    static let stopWait: TimeInterval = 3

    /// The listener that holds a port the failed command wanted, or nil. Reads the
    /// command's package.json or Vite config when it needs them and scans only the
    /// hinted ports (about 35 ms), all off the main actor.
    func findClash(for event: CommandEvent, containers: [DockerContainer]) async -> PortClash? {
        let scanner = self.scanner
        return await Task.detached(priority: .userInitiated) { () -> PortClash? in
            let folder = event.cwd.flatMap { $0.isEmpty ? nil : $0 }
            let hints = PortHints.hints(for: event.command) { name in
                // In Documents, Desktop, iCloud Drive and the like, reading package.json
                // would make macOS ask for access: only the command's own words count there.
                guard let folder else { return nil }
                let path = ((folder as NSString).appendingPathComponent(name) as NSString).standardizingPath
                guard !ProtectedFolders.mayPrompt(folder), !ProtectedFolders.mayPrompt(path) else { return nil }
                return PortsStore.readSmallFile(path)
            }
            guard !hints.isEmpty, let listeners = try? scanner.scan(ports: hints.map(\.port)), !listeners.isEmpty else { return nil }
            let started = event.finishedAt.addingTimeInterval(-event.durationSeconds)
            return PortClashFinder.clash(hints: hints, listeners: listeners, containers: containers, commandStartedAt: started)
        }.value
    }

    enum StopOutcome: Equatable {
        /// The process let go of the port. `stillHeldBy` names another listener on it.
        case stopped(stillHeldBy: String?)
        /// It still listens after `stopWait`; the panel row now offers Force kill.
        case stillRunning
        case failed(String)
    }

    func scan(port: UInt16) async -> [ListeningPort]? {
        let scanner = self.scanner
        return await Task.detached(priority: .userInitiated) { try? scanner.scan(ports: [port]) }.value
    }

    /// Shared by the panel and the toast. A follow-up must observe the same eligible
    /// listener after the grace period before Force Kill becomes available.
    func stopHolder(_ target: ListenerTarget, force: Bool = false, tunnelCommand: String? = nil) async -> StopOutcome {
        guard stoppingPIDs.insert(target.pid).inserted else { return .failed("A stop is already in progress.") }
        defer { stoppingPIDs.remove(target.pid) }
        let outcome = await signalAndCheck(target, force: force, tunnelCommand: tunnelCommand)
        await refresh()
        return outcome
    }

    private func signalAndCheck(_ target: ListenerTarget, force: Bool, tunnelCommand: String?) async -> StopOutcome {
        guard let before = await scan(port: target.port) else {
            return .failed("Could not list the ports.")
        }
        guard !force || stubbornTargets.contains(target) else {
            return .failed("Force Kill is no longer available for this listener.")
        }
        // Read before the signal: once the process exits, its parents cannot be read.
        let lineage = StopRecord.lineage(of: target.pid, info: ProcessInfoReader.bsdInfo(of:))
        switch ProcessControl.terminate(target, listeners: before, containers: containers.containers, force: force) {
        case .failure(let error):
            stubbornTargets.remove(target)
            return .failed(error.localizedDescription)
        case .success:
            // Recorded in the same main-actor turn as the signal, before the shell can
            // report the command ending.
            recentStops.append(StopRecord(pid: target.pid, lineage: lineage, at: Date()))
            if let tunnelCommand { noteInterrupted(command: tunnelCommand) }
        }

        let deadline = ContinuousClock.now + .seconds(PortsStore.stopWait)
        repeat {
            try? await Task.sleep(for: .milliseconds(250))
            let finalCheck = ContinuousClock.now >= deadline
            if let now = await scan(port: target.port) {
                let error = ProcessControl.refusal(toStop: target, listeners: now, containers: containers.containers)
                if error == .listenerChanged {
                    stubbornTargets.remove(target)
                    return .stopped(stillHeldBy: now.first?.displayName)
                }
                if finalCheck {
                    if let error {
                        stubbornTargets.remove(target)
                        return .failed(error.localizedDescription)
                    }
                    stubbornTargets.insert(target)
                    return .stillRunning
                }
            } else if finalCheck {
                stubbornTargets.remove(target)
                return .failed("Could not check the port after sending the signal.")
            }
        } while !Task.isCancelled
        return .failed("Port check was cancelled.")
    }

    /// A text file of at most 256 KB (package.json, vite.config.ts), or nil.
    nonisolated static func readSmallFile(_ path: String) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber, size.intValue <= 256 * 1024,
              let data = FileManager.default.contents(atPath: path) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Private

    private func apply(_ result: [ListeningPort], newCwds: [Int32: String]) {
        let now = Date()
        if result != ports { ports = result }
        if lastKnownCount != result.count {
            lastKnownCount = result.count
            UserDefaults.standard.set(result.count, forKey: PortsStore.lastCountKey)
        }
        let stubborn = stubbornTargets.intersection(result.compactMap(\.stopTarget))
        if stubborn != stubbornTargets { stubbornTargets = stubborn }

        // Working directories: read once per new pid (during the scan), forget exited ones.
        let pids = Set(result.map(\.pid))
        cwds = cwds.filter { pids.contains($0.key) }.merging(newCwds) { known, _ in known }

        // New holders are saved at once; "last seen" times every few minutes.
        if book.record(result, cwds: cwds, now: now) || now.timeIntervalSince(lastSave) > 300 { saveBook() }
        // Only the user's own: Restart runs a tunnel's command line again, as this user.
        updateTunnels(TunnelDetector.tunnels(in: result.filter { !$0.isOtherUsers }), now: now)
    }

    private func updateTunnels(_ current: [Tunnel], now: Date) {
        recentInterrupts.removeAll { now.timeIntervalSince($0.at) > PortsStore.interruptMatchWindow }
        let currentIDs = Set(current.map(\.id))
        if hasLoaded {
            for tunnel in tunnels where !currentIDs.contains(tunnel.id) {
                let key = PortsStore.normalize(tunnel.commandLine)
                if recentInterrupts.contains(where: { $0.command == key }) { continue }
                guard !stoppedTunnels.contains(where: { $0.id == tunnel.id }) else { continue }
                stoppedTunnels.insert(StoppedTunnel(tunnel: tunnel, cwd: cwds[tunnel.pid] ?? book.holders[tunnel.ports.first ?? 0]?.cwd, stoppedAt: now), at: 0)
                onTunnelStopped?(tunnel)
            }
        }
        // A restarted tunnel is running again.
        if stoppedTunnels.contains(where: { currentIDs.contains($0.id) }) {
            stoppedTunnels.removeAll { currentIDs.contains($0.id) }
        }
        if current != tunnels { tunnels = current }
    }

    /// Writes the port book off the main actor.
    private func saveBook() {
        lastSave = Date()
        let book = self.book
        let path = bookPath
        Task { [weak self] in
            let failure = await Task.detached(priority: .utility) { () -> String? in
                do {
                    try book.save(to: path)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let failure { self?.actionMessage = "Could not save port names: \(failure)" }
        }
    }

    private func refreshSoon(after seconds: TimeInterval = 1) {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            await self?.refresh()
        }
    }

    private func restartPolling(scanNow: Bool = true) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var scan = scanNow
            while !Task.isCancelled {
                guard let self else { return }
                if scan { await self.refresh() }
                scan = true
                let interval = Power.interval(
                    expanded: self.isExpanded,
                    open: PortsStore.expandedInterval,
                    closed: PortsStore.collapsedInterval,
                    battery: PortsStore.batteryInterval
                )
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    /// Command line with the executable reduced to its name, so the typed
    /// `kubectl port-forward ...` matches ps's `/opt/homebrew/bin/kubectl port-forward ...`.
    static func normalize(_ command: String) -> String {
        var words = command.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let first = words.first else { return "" }
        words[0] = (first as NSString).lastPathComponent
        return words.joined(separator: " ")
    }
}
