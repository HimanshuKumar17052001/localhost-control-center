import Foundation
import LCCCore

/// Keeps ~/Library/Application Support/LocalhostControlCenter/lcc.zsh in sync with
/// the hook shipped in the app bundle. Never touches ~/.zshrc.
enum HookInstaller {
    /// The bundled copy (Contents/Resources/lcc.zsh), or the repository copy when
    /// running unbundled with `swift run`.
    static func sourceURL() -> URL? {
        if let bundled = Bundle.main.url(forResource: "lcc", withExtension: "zsh") {
            return bundled
        }
        // Sources/LocalhostControlCenter/HookInstaller.swift -> repository root.
        let repositoryCopy = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("shell/lcc.zsh")
        return FileManager.default.isReadableFile(atPath: repositoryCopy.path) ? repositoryCopy : nil
    }

    /// Copies the hook into Application Support, overwriting older versions.
    /// Returns an error description on failure.
    @discardableResult
    static func install() -> String? {
        guard let source = sourceURL() else {
            return "lcc.zsh is missing from the app bundle"
        }
        do {
            try HookSetup.install(from: source, to: AppPaths.installedHookPath)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
