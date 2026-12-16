import AppKit
import Combine
import Foundation
import LCCCore

/// Checks GitHub for a newer release a minute after launch and every 6 hours, unless
/// Check for Updates Automatically is off. Update downloads it, checks it, puts it in
/// place and restarts the app, with its progress in the panel and no terminal. Nothing is
/// downloaded or installed without that click.
@MainActor
final class UpdatesStore: ObservableObject {
    enum Phase: Equatable {
        case idle
        /// 0...1
        case downloading(Double)
        case checking
        /// In place of a restart that would stop something: what that is.
        case ready(String)
        case restarting
        case failed(String)

        var isWorking: Bool {
            switch self {
            case .downloading, .checking, .restarting: return true
            case .idle, .ready, .failed: return false
            }
        }
    }

    /// A newer version that can be installed: the Homebrew tap lists it, too.
    @Published private(set) var available: ReleaseInfo?
    /// Released, but not checked and listed by the tap yet, which takes up to half an hour.
    @Published private(set) var upcoming: ReleaseInfo?
    @Published private(set) var phase = Phase.idle
    @Published private(set) var lastChecked: Date?
    @Published private(set) var checking = false
    @Published private(set) var lastError: String?
    @Published var automatic: Bool {
        didSet {
            defaults.set(automatic, forKey: UpdatesStore.automaticKey)
            automatic ? schedule() : loop?.cancel()
        }
    }

    /// Called once per new version found by an automatic check.
    var onAvailable: ((ReleaseInfo) -> Void)?
    /// The update ended without a restart: the version and why.
    var onFailed: ((String, String) -> Void)?
    /// What a restart would stop ("2 running commands"), if anything.
    var whatWouldStop: () -> String? = { nil }
    var quit: () -> Void = { NSApp.terminate(nil) }

    static let automaticKey = "checkForUpdates"
    /// The version a toast was last shown for, so each version is announced once.
    static let announcedKey = "announcedUpdate"
    /// Until the tap lists a new release.
    static let upcomingInterval: TimeInterval = 30 * 60

    let current: AppVersion?
    let currentText: String
    private let defaults: UserDefaults
    private var package: AppUpdater.Package?
    private var staged: (new: URL, target: URL)?
    /// The files of the update under way.
    private var workFolder: URL?
    private var loop: Task<Void, Never>?

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        currentText = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        current = AppVersion(currentText)
        automatic = defaults.object(forKey: UpdatesStore.automaticKey) as? Bool ?? true
    }

    func start() {
        if automatic { schedule() }
    }

    /// The app quits.
    func stop() {
        loop?.cancel()
        loop = nil
        // In the middle of an update, or before the restart into it.
        if let workFolder { AppUpdater.discard(workFolder) }
    }

    private func schedule() {
        loop?.cancel()
        loop = Task { [weak self] in
            // A minute after launch; `-updateCheckDelay` shortens it for testing.
            let delay = self.map { $0.defaults.object(forKey: "updateCheckDelay") == nil ? 60 : $0.defaults.double(forKey: "updateCheckDelay") } ?? 60
            try? await Task.sleep(nanoseconds: UInt64(max(1, delay) * 1_000_000_000))
            while !Task.isCancelled {
                await self?.check(announce: true)
                let pause = self?.upcoming == nil ? UpdateCheck.interval : UpdatesStore.upcomingInterval
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            }
        }
    }

    /// A local folder that stands in for GitHub and the tap, in debug builds only: what it
    /// holds would be installed.
    private var testFolder: URL? {
        #if DEBUG
        return defaults.string(forKey: "updateFeedURL").flatMap(URL.init(string:)).flatMap { $0.isFileURL ? $0.deletingLastPathComponent() : nil }
        #else
        return nil
        #endif
    }

    /// Asks GitHub, then the tap. `announce` posts the toast for a version not announced
    /// before.
    @discardableResult
    func check(announce: Bool) async -> ReleaseInfo? {
        // An update under way keeps what it was started for.
        guard let current, !checking, !phase.isWorking, staged == nil else { return available }
        checking = true
        defer { checking = false }
        do {
            let feed = defaults.string(forKey: "updateFeedURL").flatMap(URL.init(string:))
            let latest = try await UpdateCheck.fetchLatest(appVersion: currentText, feed: feed)
            let found = latest.version > current ? try await AppUpdater.fetchPackage(testFolder: testFolder) : nil
            lastChecked = Date()
            lastError = nil
            package = found?.version == latest.version ? found : nil
            available = package == nil ? nil : latest
            upcoming = latest.version > current && package == nil ? latest : nil
            if let found = available, announce, defaults.string(forKey: UpdatesStore.announcedKey) != found.tag {
                defaults.set(found.tag, forKey: UpdatesStore.announcedKey)
                onAvailable?(found)
            }
        } catch {
            lastError = error.localizedDescription
        }
        return available
    }

    /// Check for Updates… in the menu: says what it found. `onUpdate` shows the panel,
    /// where the progress is.
    func checkFromMenu(onUpdate: @escaping () -> Void) {
        Task {
            let found = await check(announce: false)
            let alert = NSAlert()
            if let found {
                alert.messageText = "Localhost Control Center \(found.version) is available"
                alert.informativeText = [found.summary, "You have \(currentText). \(UpdatesStore.installNote)"].compactMap { $0 }.joined(separator: "\n\n")
                alert.addButton(withTitle: "Update")
                alert.addButton(withTitle: "Release Notes")
                alert.addButton(withTitle: "Later")
                switch AppDialog.run(alert) {
                case .alertFirstButtonReturn: onUpdate()
                case .alertSecondButtonReturn: NSWorkspace.shared.open(found.pageURL)
                default: break
                }
            } else if let lastError {
                alert.messageText = "Could not check for updates"
                alert.informativeText = lastError
                AppDialog.run(alert)
            } else if let upcoming {
                alert.messageText = "Version \(upcoming.version) is almost ready"
                alert.informativeText = "It was just released and is being checked. Try again in half an hour."
                AppDialog.run(alert)
            } else {
                alert.messageText = "You have the latest version"
                alert.informativeText = "Localhost Control Center \(currentText) is the newest release."
                AppDialog.run(alert)
            }
        }
    }

    /// What Update does, for the dialog and the button's tooltip.
    static let installNote = "Update downloads it from GitHub, compares it with its published checksum and restarts the app. It opens no terminal and needs no password."

    // MARK: - Installing

    /// Starts the update. Returns a message when it can't start.
    @discardableResult
    func install() -> String? {
        if case .ready = phase {
            restart()
            return nil
        }
        guard !phase.isWorking, let package else { return nil }
        let target: URL, folder: URL
        do {
            target = try AppUpdater.target()
            folder = try AppUpdater.makeWorkFolder(for: target)
        } catch {
            phase = .failed(error.localizedDescription)
            return error.localizedDescription
        }
        phase = .downloading(0)
        workFolder = folder
        Task {
            do {
                let new = try await AppUpdater.prepare(package, in: folder, for: target, progress: { [weak self] share in
                    Task { @MainActor in self?.progressed(share) }
                }, checking: { [weak self] in
                    Task { @MainActor in self?.phase = .checking }
                })
                staged = (new, target)
                // A restart ends what runs in the run box: the user says when.
                if let busy = whatWouldStop() { phase = .ready(busy) } else { restart() }
            } catch {
                fail(error)
            }
        }
        return nil
    }

    private func progressed(_ share: Double) {
        guard case .downloading(let before) = phase, share - before >= 0.01 else { return }
        phase = .downloading(share)
    }

    /// The new version takes this one's place, and the old one waits beside it until the
    /// new one runs.
    private func restart() {
        guard let (new, target) = staged, let package else { return }
        phase = .restarting
        do {
            try AppUpdater.checkAgain(new, version: package.version, target: target, current: currentText)
            try AppUpdater.swap(new, target)
            do {
                try UpdateRelaunch.start(app: target, previous: new, from: currentText, to: package.version.description)
            } catch {
                try? AppUpdater.swap(new, target)
                throw error
            }
            staged = nil
            // The helper's now: the old version waits in it.
            workFolder = nil
            quit()
        } catch {
            AppUpdater.discard(new.deletingLastPathComponent())
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        staged = nil
        workFolder = nil
        phase = .failed(error.localizedDescription)
        onFailed?(package?.version.description ?? "", error.localizedDescription)
    }

    func openReleasePage() {
        NSWorkspace.shared.open(available?.pageURL ?? UpdateCheck.releasesPage)
    }
}
