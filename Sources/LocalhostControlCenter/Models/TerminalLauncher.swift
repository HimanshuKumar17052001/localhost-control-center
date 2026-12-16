import AppKit
import LCCCore

/// Runs a command in a new terminal window, visibly, in the directory it ran in
/// before. Used by Re-run (Commands) and Restart (stopped tunnels).
///
/// A short-lived `.command` file is written to Application Support/run and opened
/// with its default app (Terminal unless changed). The file deletes itself as soon
/// as it starts. The command runs in an interactive zsh so aliases and the hook
/// work, and the window stays open afterwards. A command that turns out to change a
/// cluster, read with the shell's aliases, is not run: no prompt would show its context.
enum TerminalLauncher {
    /// Give Terminal time to open a queued file, including a first-launch dialog.
    static let pendingLifetime: TimeInterval = 3600
    private static let scriptHeader = "#!/bin/zsh\nrm -f -- \"$0\"\n"
    enum LaunchError: LocalizedError {
        case couldNotOpen
        case unavailableDirectory(String)

        var errorDescription: String? {
            switch self {
            case .couldNotOpen:
                return "The terminal could not be opened."
            case .unavailableDirectory(let path):
                return "The original folder “\(Formatting.shortenPath(path))” is unavailable."
            }
        }
    }

    static func run(
        _ command: String, in directory: String?, runDirectory: String = AppPaths.runDirectory, hook: String = AppPaths.installedHookPath,
        guardFolder: String = AppPaths.guardDirectory, open: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) throws {
        if let directory {
            guard directory.hasPrefix("/"), !directory.utf8.contains(0) else {
                throw LaunchError.unavailableDirectory(directory)
            }
            // The terminal checks guarded folders itself, using its own access.
            if !ProtectedFolders.mayPrompt(directory), access(directory + "/.", X_OK) != 0 {
                throw LaunchError.unavailableDirectory(directory)
            }
        }
        if guardFolder == AppPaths.guardDirectory { HookInstaller.installGuard() }
        try FileManager.default.createDirectory(atPath: runDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = URL(fileURLWithPath: runDirectory).appendingPathComponent("lcc-\(UUID().uuidString).command")
        try Data(script(command: command, directory: directory, hook: hook, guardFolder: guardFolder).utf8).write(to: url, options: .withoutOverwriting)
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            guard open(url) else { throw LaunchError.couldNotOpen }
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + pendingLifetime) { expireLauncher(at: url) }
    }

    /// Resume cleanup after the app quits while Terminal is opening a launcher.
    static func recoverLaunchers(in directory: String = AppPaths.runDirectory) {
        let folder = URL(fileURLWithPath: directory)
        guard let info = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink != true,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else { return }
        for file in files { expireLauncher(at: file) }
    }

    private static func expireLauncher(at url: URL) {
        // Older builds used the first eight hex digits of the UUID.
        let name = url.deletingPathExtension().lastPathComponent
        guard url.pathExtension == "command", name.hasPrefix("lcc-") else { return }
        let id = name.dropFirst(4)
        guard UUID(uuidString: String(id)) != nil || (id.count == 8 && id.allSatisfy(\.isHexDigit)),
              (try? url.deletingLastPathComponent().resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, let modified = values.contentModificationDate else { return }
        let remaining = modified.timeIntervalSinceNow + pendingLifetime
        if remaining > 0 {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + min(remaining, pendingLifetime)) {
                expireLauncher(at: URL(fileURLWithPath: url.path))
            }
            return
        }
        guard let file = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? file.close() }
        let header = Data(scriptHeader.utf8)
        if (try? file.read(upToCount: header.count)) == header { _ = unlink(url.path) }
    }

    static func script(command: String, directory: String?, hook: String, guardFolder: String) -> String {
        // Enter the folder before shell startup, then check again after .zshrc:
        // the directory may have moved, or the shell may have changed directories.
        let destination = directory.map(quote) ?? "\"$HOME\""
        let cd = """
        builtin cd -q -- \(destination) || {
            builtin print -ru2 -- 'Localhost Control Center could not enter the original folder. Command stopped.'
            exit 1
        }
        """
        // Several lines stop at the first failure, as in the run box.
        let run = """
        \(cd)
        _lcc_run=$1
        shift
        (( ${+functions[_lcc_prod_changes]} )) || source \(quote(hook)) 2>/dev/null
        \(ClusterGuard.script)
        if (( ! ${+functions[_lcc_prod_changes]} )) || ! _lcc_guard \(quote(guardFolder)); then
            builtin print -ru2 -- 'Not run: it could not be checked whether this changes a cluster. Open Localhost Control Center again, or run it yourself below.'
            exit 1
        fi
        if _lcc_changes "$_lcc_run"; then
            builtin print -ru2 -- 'Not run: this may change a cluster. Check the context below, then run it yourself.'
            exit 1
        fi
        export LCC_GUARD_SHELL=$$
        [[ $_lcc_run == *$'\\n'* ]] && setopt err_exit interactive_comments
        eval "$_lcc_run"
        """
        return """
        \(scriptHeader)\(cd)
        LCC_RERUN=\(quote(command))
        print -r -- "$ $LCC_RERUN"
        /bin/zsh -i -c \(quote(run)) lcc "$LCC_RERUN"
        exec /bin/zsh -il

        """
    }

    /// Single-quotes a string for zsh.
    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
