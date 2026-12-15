import AppKit
import LCCCore

/// An editor or terminal that can open a folder.
struct FolderApp: Identifiable, Equatable {
    var bundleIdentifier: String
    var name: String
    var url: URL

    var id: String { bundleIdentifier }
}

/// Opens a folder in an editor, a terminal or Finder: the same as dropping it on the
/// app's icon. The app last chosen is offered first the next time.
@MainActor
enum FolderOpener {
    static let defaultsKey = "worktreeOpenApp"
    static let finder = "com.apple.finder"

    /// Editors, then terminals. Only the ones on this Mac that say they open folders are
    /// offered; Terminal does, without saying so.
    static let editors = [
        "com.todesktop.230313mzl4w4u92", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders",
        "com.exafunction.windsurf", "dev.zed.Zed", "com.sublimetext.4", "com.panic.Nova",
    ]
    static let terminals = ["com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "com.apple.Terminal"]

    /// Asked of macOS at most once a minute: the rows need it each time they draw.
    private static var cached: (at: Date, apps: [FolderApp])?

    static var apps: [FolderApp] {
        if let cached, Date().timeIntervalSince(cached.at) < 60 { return cached.apps }
        let workspace = NSWorkspace.shared
        // The app's own folder: any folder does, and this one needs no permission.
        let sample = Bundle.main.bundleURL.deletingLastPathComponent()
        let able = Set(workspace.urlsForApplications(toOpen: sample).compactMap { Bundle(url: $0)?.bundleIdentifier } + ["com.apple.Terminal"])
        let apps = (editors + terminals).filter(able.contains).compactMap { id -> FolderApp? in
            guard let url = workspace.urlForApplication(withBundleIdentifier: id) else { return nil }
            let name = AgentHostFinder.displayName(bundleIdentifier: id, localizedName: url.deletingPathExtension().lastPathComponent)
            return FolderApp(bundleIdentifier: id, name: name, url: url)
        }
        cached = (Date(), apps)
        return apps
    }

    /// The one the row's button uses: the last chosen, or the first editor or terminal found.
    static func preferred(_ apps: [FolderApp], defaults: UserDefaults = .standard) -> FolderApp? {
        let chosen = defaults.string(forKey: defaultsKey)
        return apps.first { $0.bundleIdentifier == chosen } ?? apps.first
    }

    static func remember(_ app: FolderApp, defaults: UserDefaults = .standard) {
        defaults.set(app.bundleIdentifier, forKey: defaultsKey)
    }

    /// `failed` is called on the main thread with the reason, when it did not open.
    static func open(_ path: String, in app: FolderApp, failed: @escaping @MainActor (String) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([URL(fileURLWithPath: path, isDirectory: true)], withApplicationAt: app.url, configuration: configuration) { _, error in
            guard let reason = error?.localizedDescription else { return }
            Task { @MainActor in failed("\(app.name) did not open the folder: \(reason)") }
        }
    }

    static func showInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path, isDirectory: true)])
    }
}
