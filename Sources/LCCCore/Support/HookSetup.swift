import Foundation

public enum HookSetupError: Error, Equatable, LocalizedError {
    case sourceMissing(String)
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .sourceMissing(let path): return "The zsh hook was not found at \(path)"
        case .installFailed(let reason): return "Could not install the zsh hook: \(reason)"
        }
    }
}

/// Installing the zsh hook where ~/.zshrc can source it. ~/.zshrc itself changes only
/// through `ZshrcEditor`, when the user chooses Set Up zsh Hook or Remove zsh Hook.
public enum HookSetup {
    /// The line users add to ~/.zshrc. It uses $HOME so it works for any user.
    public static let zshrcLine =
        #"[[ -r "$HOME/Library/Application Support/LocalhostControlCenter/lcc.zsh" ]] && source "$HOME/Library/Application Support/LocalhostControlCenter/lcc.zsh""#

    /// Copies the hook script from `source` to `destination`, replacing any older
    /// copy. Creates the destination directory with mode 0700 when missing.
    public static func install(from source: URL, to destination: String = AppPaths.installedHookPath) throws {
        let fileManager = FileManager.default
        guard fileManager.isReadableFile(atPath: source.path) else {
            throw HookSetupError.sourceMissing(source.path)
        }
        let directory = (destination as NSString).deletingLastPathComponent
        do {
            if !fileManager.fileExists(atPath: directory) {
                try fileManager.createDirectory(
                    atPath: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            }
            let contents = try Data(contentsOf: source)
            try contents.write(to: URL(fileURLWithPath: destination), options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination)
        } catch {
            throw HookSetupError.installFailed(error.localizedDescription)
        }
    }

    /// True if an installed hook exists and matches `source` byte for byte.
    public static func isInstalled(_ source: URL?, at destination: String = AppPaths.installedHookPath) -> Bool {
        guard let installed = FileManager.default.contents(atPath: destination) else { return false }
        guard let source, let bundled = try? Data(contentsOf: source) else { return true }
        return installed == bundled
    }
}
