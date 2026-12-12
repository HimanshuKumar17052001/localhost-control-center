import AppKit
import LCCCore

/// Runs a command in a new terminal window, visibly, in the directory it ran in
/// before. Used by Re-run (Commands) and Restart (stopped tunnels).
///
/// A short-lived `.command` file is written to Application Support/run and opened
/// with its default app (Terminal unless changed). The file deletes itself as soon
/// as it starts. The command runs in an interactive zsh so aliases and the hook
/// work, and the window stays open afterwards.
enum TerminalLauncher {
    enum LaunchError: LocalizedError {
        case couldNotOpen

        var errorDescription: String? { "The terminal could not be opened." }
    }

    static func run(_ command: String, in directory: String?) throws {
        let folder = AppPaths.runDirectory
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = (folder as NSString).appendingPathComponent("lcc-\(UUID().uuidString.prefix(8)).command")
        try script(command: command, directory: directory).write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        guard NSWorkspace.shared.open(URL(fileURLWithPath: path)) else {
            try? FileManager.default.removeItem(atPath: path)
            throw LaunchError.couldNotOpen
        }
    }

    static func script(command: String, directory: String?) -> String {
        let cd = directory.map { "cd -- \(quote($0)) 2>/dev/null || cd ~" } ?? "cd ~"
        return """
        #!/bin/zsh
        rm -f -- "$0"
        \(cd)
        LCC_RERUN=\(quote(command))
        print -r -- "$ $LCC_RERUN"
        /bin/zsh -i -c "$LCC_RERUN"
        exec /bin/zsh -il

        """
    }

    /// Single-quotes a string for zsh.
    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
