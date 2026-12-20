import Foundation

/// Filesystem locations shared by the app and the zsh hook. The defaults in
/// shell/lcc.zsh must match `eventSocketPath`.
public struct AppPaths: Sendable {
    public static let directoryName = "LocalhostControlCenter"

    public var homeDirectory: String

    public init(homeDirectory: String = NSHomeDirectory()) {
        self.homeDirectory = homeDirectory
    }

    /// ~/Library/Application Support/LocalhostControlCenter
    public var appSupportDirectory: String {
        (homeDirectory as NSString)
            .appendingPathComponent("Library/Application Support")
            .appending("/\(AppPaths.directoryName)")
    }

    /// <appSupport>/events.sock
    public var eventSocketPath: String {
        (appSupportDirectory as NSString).appendingPathComponent("events.sock")
    }

    /// <appSupport>/lcc.zsh, the copy of the hook that users source from ~/.zshrc.
    public var installedHookPath: String {
        (appSupportDirectory as NSString).appendingPathComponent("lcc.zsh")
    }

    /// <appSupport>/agents.sock: coding agents' hook events, and decisions sent back.
    public var agentSocketPath: String {
        (appSupportDirectory as NSString).appendingPathComponent("agents.sock")
    }

    /// <appSupport>/lcc-agent.zsh, the helper agents' hooks run.
    public var installedAgentHelperPath: String {
        (appSupportDirectory as NSString).appendingPathComponent("lcc-agent.zsh")
    }

    /// ~/Library/Caches/<bundle id>/guard: the stand-ins for kubectl and the like. Not in
    /// Application Support, whose space breaks `KUBECTL=$(which kubectl)` in scripts. The app
    /// writes them again whenever they are needed.
    public var guardDirectory: String {
        (homeDirectory as NSString).appendingPathComponent("Library/Caches/dev.localhostcontrolcenter.app/guard")
    }

    /// <appSupport>/ports.json: port labels and the last holder of each port.
    public var portBookPath: String {
        (appSupportDirectory as NSString).appendingPathComponent("ports.json")
    }

    /// <appSupport>/bookmarks.json: saved commands, readable by the user only.
    public var bookmarksPath: String {
        (appSupportDirectory as NSString).appendingPathComponent("bookmarks.json")
    }

    /// <appSupport>/worktrees.json: repositories that have git worktrees.
    public var worktreesPath: String {
        (appSupportDirectory as NSString).appendingPathComponent("worktrees.json")
    }

    /// <appSupport>/runs.json: the run box's commands while they run, so that what a
    /// force quit left behind is found at the next launch.
    public var runRecordsPath: String {
        (appSupportDirectory as NSString).appendingPathComponent("runs.json")
    }

    /// <appSupport>/run: short-lived .command files for Re-run and Restart.
    public var runDirectory: String {
        (appSupportDirectory as NSString).appendingPathComponent("run")
    }

    /// <appSupport>/prod-check: "on", then one production context per line, while the
    /// production check is turned on (the hook's LCC_PROD_FILE). Absent while it is off.
    public var prodCheckPath: String {
        (appSupportDirectory as NSString).appendingPathComponent("prod-check")
    }

    public static var current: AppPaths { AppPaths() }
    public static var appSupportDirectory: String { current.appSupportDirectory }
    public static var eventSocketPath: String { current.eventSocketPath }
    public static var installedHookPath: String { current.installedHookPath }
    public static var guardDirectory: String { current.guardDirectory }
    public static var portBookPath: String { current.portBookPath }
    public static var bookmarksPath: String { current.bookmarksPath }
    public static var worktreesPath: String { current.worktreesPath }
    public static var agentSocketPath: String { current.agentSocketPath }
    public static var installedAgentHelperPath: String { current.installedAgentHelperPath }
    public static var runDirectory: String { current.runDirectory }
    public static var prodCheckPath: String { current.prodCheckPath }
}

/// The file the hook's production check reads: "on", then the production contexts.
public enum ProdCheckFile {
    public static func contents(contexts: Set<String>) -> String {
        (["on"] + contexts.sorted().filter { !$0.isEmpty && !$0.contains("\n") }).joined(separator: "\n") + "\n"
    }

    /// Writes the file while the check is on and removes it while it is off. Returns
    /// an error description on failure.
    @discardableResult
    public static func sync(enabled: Bool, contexts: Set<String>, path: String = AppPaths.prodCheckPath) -> String? {
        do {
            if enabled {
                try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try Data(contents(contexts: contexts).utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
            } else if FileManager.default.fileExists(atPath: path) {
                try FileManager.default.removeItem(atPath: path)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
