import AppKit
import Combine
import LCCCore

/// Free space of the startup disk and, while it is almost full, the developer folders
/// that may be filling it. Free space is one cheap system call a minute. Folders are
/// sized only while the panel is open and the disk is low, never while idle, and the
/// result is kept for 5 minutes. Nothing is ever deleted.
@MainActor
final class DiskStore: ObservableObject {
    nonisolated static let warnKey = "warnDiskAlmostFull"
    nonisolated static let watchKey = "diskWatch"
    /// For trying the warning on a disk that is not full:
    /// `defaults write dev.localhostcontrolcenter.app diskWarnBelow -float 0.5` (and
    /// `diskRearmAbove`) set the thresholds as fractions of the disk.
    nonisolated static let warnBelowKey = "diskWarnBelow"
    nonisolated static let rearmAboveKey = "diskRearmAbove"
    static let pollInterval: TimeInterval = 60
    static let scanLifetime: TimeInterval = 300

    @Published private(set) var space: DiskSpace?
    @Published private(set) var watch: DiskWatch
    @Published private(set) var scan: DiskScanResult?
    @Published private(set) var isScanning = false
    /// Rows whose folder was gone when Reveal was pressed.
    @Published private(set) var goneIDs: Set<String> = []
    /// The menu bar item's Warn When Disk Is Almost Full (on by default).
    @Published var warnsWhenAlmostFull: Bool {
        didSet { defaults.set(warnsWhenAlmostFull, forKey: DiskStore.warnKey) }
    }

    /// Called when a dip starts: the one toast for it.
    var onLow: ((DiskSpace) -> Void)?
    /// Folders commands ran in and servers listened from, for their node_modules.
    var projectFolders: () -> [String] = { [] }
    /// What Docker says it uses (images, containers, volumes, build cache), nil without Docker.
    var dockerUsage: () async -> Int64? = { nil }

    /// Sizing runs only while the panel is open. It starts once the open motion is
    /// over, so the "Looking for big folders" row never redraws the panel mid-motion.
    var isExpanded = false {
        didSet {
            guard isExpanded != oldValue else { return }
            openDelay?.cancel()
            if isExpanded {
                openDelay = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(DiskStore.openSettle * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    self?.scanIfNeeded()
                }
            } else {
                cancelScan()
            }
        }
    }

    /// An open takes 617 ms at 60 Hz.
    static let openSettle: TimeInterval = 0.7

    private let defaults: UserDefaults
    private var pollTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var scanStop: StopFlag?
    private var openDelay: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [DiskStore.warnKey: true])
        warnsWhenAlmostFull = defaults.bool(forKey: DiskStore.warnKey)
        var watch = defaults.data(forKey: DiskStore.watchKey).flatMap { try? JSONDecoder().decode(DiskWatch.self, from: $0) } ?? DiskWatch()
        DiskStore.applyThresholds(&watch, defaults: defaults)
        self.watch = watch
    }

    /// The wing, the Disk jump link and the Disk section show.
    var showsLow: Bool { warnsWhenAlmostFull && watch.shows(now: Date()) }

    func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: UInt64(DiskStore.pollInterval * 1_000_000_000))
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        cancelScan()
    }

    func refresh() async {
        let read = await Task.detached(priority: .utility) { DiskSpace.read() }.value
        // Free bytes change all the time; publish only what the notch and panel show,
        // so a reading never redraws them for nothing.
        if read?.percentFree != space?.percentFree || read?.availableLabel != space?.availableLabel { space = read }
        var next = watch
        DiskStore.applyThresholds(&next, defaults: defaults)
        let startsDip = next.ingest(read)
        if next != watch {
            watch = next
            save()
        }
        if startsDip, warnsWhenAlmostFull, let read { onLow?(read) }
        scanIfNeeded()
    }

    /// Hides the wing, the link and the section until midnight.
    func hideForToday() {
        watch.hideForToday()
        save()
        cancelScan()
    }

    /// Shows the folder in Finder. A folder that is gone gets "Folder is gone" instead.
    func reveal(_ folder: DiskFolder) {
        guard let path = folder.revealPath else { return }
        guard FileManager.default.fileExists(atPath: path) else {
            goneIDs.insert(folder.id)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// Sizes the folders when the panel is open, the disk is low and the last result is
    /// older than 5 minutes.
    func scanIfNeeded() {
        guard showsLow, isExpanded, scanTask == nil else { return }
        if let scan, Date().timeIntervalSince(scan.scannedAt) < DiskStore.scanLifetime { return }
        if !isScanning { isScanning = true }
        let folders = projectFolders()
        let docker = dockerUsage
        let stop = StopFlag()
        scanStop = stop
        // The motion log (when on) notes each scan, so tests can see that none runs while closed.
        MotionProbe.note("disk-scan")
        scanTask = Task { [weak self] in
            // Docker answers on its own time; the folders do not wait for it.
            async let dockerBytes = docker()
            let sized = await Task.detached(priority: .utility) {
                DiskStore.sizeFolders(projectFolders: folders, stop: stop)
            }.value
            guard let self, !stop.isSet, let sized else { return }
            // Docker's last number stays until it answers, so its row does not blink.
            let before = self.scan?.folders.first { $0.id == DiskStore.dockerID }
            self.show(sized, docker: before)
            self.goneIDs = []
            let docker = await dockerBytes
            guard !stop.isSet else { return }
            self.show(sized, docker: docker.map {
                DiskFolder(id: DiskStore.dockerID, title: "Docker data", detail: "Images, containers and volumes, as Docker counts them", revealPath: nil, bytes: $0)
            })
            MotionProbe.note("disk-scan-done")
            self.scanTask = nil
            self.scanStop = nil
            self.isScanning = false
        }
    }

    private static let dockerID = "docker"

    private func show(_ sized: (folders: [DiskFolder], skipped: Int), docker: DiskFolder?) {
        scan = DiskScanResult(folders: DiskScanner.rows(sized.folders + (docker.map { [$0] } ?? [])), skippedForPermission: sized.skipped, scannedAt: Date())
    }

    /// The panel closed: the walk stops within a few thousand files. `isScanning` is
    /// left as it is (nobody sees it while closed, and changing it would redraw the
    /// panel during the close); the next open starts a new scan.
    private func cancelScan() {
        if scanTask != nil { MotionProbe.note("disk-scan-stopped") }
        scanStop?.set()
        scanStop = nil
        scanTask?.cancel()
        scanTask = nil
    }

    private func save() {
        if let data = try? JSONEncoder().encode(watch) { defaults.set(data, forKey: DiskStore.watchKey) }
    }

    private static func applyThresholds(_ watch: inout DiskWatch, defaults: UserDefaults) {
        let below = defaults.object(forKey: warnBelowKey) as? Double ?? DiskWatch.defaultWarnBelow
        let above = defaults.object(forKey: rearmAboveKey) as? Double ?? max(DiskWatch.defaultRearmAbove, below + 0.05)
        watch.warnBelow = below
        watch.rearmAbove = max(above, below)
    }

    /// Sizes every candidate folder, a few at a time. Runs off the main actor; stops
    /// early (nil) once `stop` is set because the panel closed.
    nonisolated static func sizeFolders(projectFolders: [String], stop: StopFlag) -> (folders: [DiskFolder], skipped: Int)? {
        let home = NSHomeDirectory()
        let (candidates, skipped) = DiskScanner.candidates(home: home, projectFolders: projectFolders) {
            FileManager.default.fileExists(atPath: $0)
        }
        var sized: [DiskFolder] = []
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: candidates.count) { index in
            let candidate = candidates[index]
            var total: Int64 = 0
            var largest: (path: String, bytes: Int64)?
            for path in candidate.paths {
                guard !stop.isSet, let bytes = DiskScanner.allocatedSize(of: path, isCancelled: { stop.isSet }) else { continue }
                total += bytes
                if bytes > (largest?.bytes ?? -1) { largest = (path, bytes) }
            }
            lock.lock()
            defer { lock.unlock() }
            guard let largest, !stop.isSet else { return }
            let detail = candidate.detail ?? Formatting.shortenPath(candidate.paths.count == 1 ? candidate.paths[0] : largest.path, home: home)
            let shownPath = candidate.id.hasPrefix("node-modules:") ? String(candidate.id.dropFirst("node-modules:".count)) : nil
            sized.append(DiskFolder(
                id: candidate.id, title: candidate.title,
                detail: shownPath.map { Formatting.shortenPath($0, home: home) } ?? detail,
                revealPath: candidate.paths.count == 1 ? candidate.paths[0] : largest.path, bytes: total
            ))
        }
        if stop.isSet { return nil }
        return (sized, skipped)
    }
}

/// A flag set once from the main actor and read by the walking threads.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
}
