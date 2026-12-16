import Foundation
import LCCCore

/// Copies the zsh hook, the agents' helper and the stand-ins for kubectl and the like from
/// the app bundle into Application Support, where ~/.zshrc, the agents' hooks and the
/// shells that the app starts find them.
enum HookInstaller {
    /// The bundled copy (Contents/Resources/<name>), or the repository copy when
    /// running unbundled with `swift run`.
    static func sourceURL(named name: String = "lcc") -> URL? {
        if let bundled = Bundle.main.url(forResource: name, withExtension: "zsh") {
            return bundled
        }
        // Sources/LocalhostControlCenter/HookInstaller.swift -> repository root.
        let repositoryCopy = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("shell/\(name).zsh")
        return FileManager.default.isReadableFile(atPath: repositoryCopy.path) ? repositoryCopy : nil
    }

    /// Copies the scripts, overwriting older versions. Returns an error description on failure.
    @discardableResult
    static func install() -> String? {
        for (name, destination) in [("lcc", AppPaths.installedHookPath), ("lcc-agent", AppPaths.installedAgentHelperPath)] {
            guard let source = sourceURL(named: name) else {
                return "\(name).zsh is missing from the app bundle"
            }
            do {
                try HookSetup.install(from: source, to: destination)
            } catch {
                return error.localizedDescription
            }
        }
        guard let source = sourceURL(named: "lcc-guard") else { return "lcc-guard.zsh is missing from the app bundle" }
        do {
            try ClusterGuard.install(from: source, besideHook: AppPaths.installedHookPath)
        } catch {
            return error.localizedDescription
        }
        return nil
    }
}
