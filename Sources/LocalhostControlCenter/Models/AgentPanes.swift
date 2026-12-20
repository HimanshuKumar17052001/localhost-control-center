import Foundation
import LCCCore

/// Goes to a coding agent's pane in tmux or WezTerm, with their own command-line tools.
/// Both only select: nothing is typed, run or closed. Without the tool, or when the pane
/// is gone, nothing happens and the terminal still comes forward.
enum AgentPanes {
    /// Selects the pane. For tmux, returns the device of a terminal attached to the pane's
    /// session: the tab to bring forward.
    nonisolated static func select(_ pane: AgentPane) -> String? {
        switch pane {
        case .tmux(let socket, let id):
            guard let tmux = tool(tmuxPaths), isOwnSocket(socket) else { return nil }
            let target = ["-S", socket]
            // The session it is in; also whether the pane still exists.
            guard let session = run(tmux, target + ["display-message", "-p", "-t", id, "#{session_id}"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  session.hasPrefix("$") else { return nil }
            _ = run(tmux, target + ["select-window", "-t", id])
            _ = run(tmux, target + ["select-pane", "-t", id])
            let clients = run(tmux, target + ["list-clients", "-t", session, "-F", "#{client_tty}"]) ?? ""
            return clients.split(separator: "\n").lazy.compactMap { AgentHost.validTTY(String($0)) }.first
        case .wezterm(let id):
            guard let wezterm = tool(weztermPaths) else { return nil }
            _ = run(wezterm, ["cli", "activate-pane", "--pane-id", id])
            return nil
        }
    }

    static let tmuxPaths = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/opt/local/bin/tmux", "/usr/bin/tmux"]
    static let weztermPaths = ["/Applications/WezTerm.app/Contents/MacOS/wezterm", "/opt/homebrew/bin/wezterm", "/usr/local/bin/wezterm"]

    nonisolated private static func tool(_ paths: [String]) -> String? {
        paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// A tmux server's socket of this user's: tmux is only ever asked about one of theirs.
    nonisolated static func isOwnSocket(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFSOCK && info.st_uid == getuid()
    }

    /// Its output, nil when it failed or took over 2 seconds.
    nonisolated static func run(_ tool: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return nil }
        if done.wait(timeout: .now() + 2) == .timedOut {
            process.terminate()
            return nil
        }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return process.terminationStatus == 0 ? text : nil
    }
}
