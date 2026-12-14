import AppKit
import Combine
import Foundation
import LCCCore

/// Checks GitHub for a newer release a minute after launch and every 6 hours, unless
/// Check for Updates Automatically is off, and installs one when the user clicks
/// Update: `brew upgrade` in a terminal window for a Homebrew install, the release page
/// otherwise. Nothing installs without that click.
@MainActor
final class UpdatesStore: ObservableObject {
    @Published private(set) var available: ReleaseInfo?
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

    static let automaticKey = "checkForUpdates"
    /// The version a toast was last shown for, so each version is announced once.
    static let announcedKey = "announcedUpdate"

    let current: AppVersion?
    let currentText: String
    private let defaults: UserDefaults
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

    func stop() {
        loop?.cancel()
        loop = nil
    }

    private func schedule() {
        loop?.cancel()
        loop = Task { [weak self] in
            // A minute after launch; `-updateCheckDelay` shortens it for testing.
            let delay = self.map { $0.defaults.object(forKey: "updateCheckDelay") == nil ? 60 : $0.defaults.double(forKey: "updateCheckDelay") } ?? 60
            try? await Task.sleep(nanoseconds: UInt64(max(1, delay) * 1_000_000_000))
            while !Task.isCancelled {
                await self?.check(announce: true)
                try? await Task.sleep(nanoseconds: UInt64(UpdateCheck.interval * 1_000_000_000))
            }
        }
    }

    /// Asks GitHub. `announce` posts the toast for a version not announced before.
    @discardableResult
    func check(announce: Bool) async -> ReleaseInfo? {
        guard let current, !checking else { return available }
        checking = true
        defer { checking = false }
        do {
            let feed = defaults.string(forKey: "updateFeedURL").flatMap(URL.init(string:))
            let latest = try await UpdateCheck.fetchLatest(appVersion: currentText, feed: feed)
            lastChecked = Date()
            lastError = nil
            available = latest.version > current ? latest : nil
            if let found = available, announce, defaults.string(forKey: UpdatesStore.announcedKey) != found.tag {
                defaults.set(found.tag, forKey: UpdatesStore.announcedKey)
                onAvailable?(found)
            }
        } catch {
            lastError = error.localizedDescription
        }
        return available
    }

    /// Check for Updates… in the menu: says what it found.
    func checkFromMenu() {
        Task {
            let found = await check(announce: false)
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            if let found {
                alert.messageText = "Localhost Control Center \(found.version) is available"
                alert.informativeText = [found.summary, "You have \(currentText). \(installNote)"].compactMap { $0 }.joined(separator: "\n\n")
                alert.addButton(withTitle: "Update")
                alert.addButton(withTitle: "Release Notes")
                alert.addButton(withTitle: "Later")
                switch alert.runModal() {
                case .alertFirstButtonReturn: _ = install()
                case .alertSecondButtonReturn: NSWorkspace.shared.open(found.pageURL)
                default: break
                }
            } else if let lastError {
                alert.messageText = "Could not check for updates"
                alert.informativeText = lastError
                alert.runModal()
            } else {
                alert.messageText = "You have the latest version"
                alert.informativeText = "Localhost Control Center \(currentText) is the newest release."
                alert.runModal()
            }
        }
    }

    /// What Update does, in one sentence for the dialog.
    var installNote: String {
        switch InstallChannel.detect() {
        case .homebrew: return "Update runs brew upgrade in a terminal window, then opens the new version; macOS asks once to open it."
        case .manual: return "Update opens the release page to download it."
        }
    }

    /// Starts the update. Returns a message when it could not start.
    func install() -> String? {
        switch InstallChannel.detect() {
        case .homebrew(let brew):
            do {
                try TerminalLauncher.run(InstallChannel.upgradeCommand(brew: brew), in: nil)
                return nil
            } catch {
                return error.localizedDescription
            }
        case .manual:
            return NSWorkspace.shared.open(available?.pageURL ?? UpdateCheck.releasesPage) ? nil : "The release page did not open."
        }
    }
}
