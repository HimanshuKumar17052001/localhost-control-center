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

    public static var current: AppPaths { AppPaths() }
    public static var appSupportDirectory: String { current.appSupportDirectory }
    public static var eventSocketPath: String { current.eventSocketPath }
    public static var installedHookPath: String { current.installedHookPath }
}
