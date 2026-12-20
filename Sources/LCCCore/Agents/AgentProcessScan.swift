import Darwin
import Foundation

/// Finds coding agents running in a terminal by looking at the process list, for the ones
/// no hook has told the app about: started before the app, or with hooks not connected.
/// It only reads: names, parents, terminals, folders and command lines of the user's own
/// processes.
public enum AgentProcessScan {
    public struct Found: Equatable, Sendable {
        public var agent: AgentKind
        public var pid: Int32
        public var cwd: String?

        public init(agent: AgentKind, pid: Int32, cwd: String?) {
            self.agent = agent
            self.pid = pid
            self.cwd = cwd
        }
    }

    /// Programs that are one agent by their name alone.
    static let names: [String: AgentKind] = [
        "claude": .claude, "codex": .codex, "kiro-cli": .kiro, "kiro-cli-chat": .kiro, "gemini": .gemini, "cursor-agent": .cursor,
    ]

    /// An agent installed with npm or Homebrew runs as node: its package is in the path of
    /// the script node runs, once its links are followed (`/opt/homebrew/bin/gemini`).
    static let packages: [(String, AgentKind)] = [
        ("/@anthropic-ai/claude-code/", .claude), ("/@google/gemini-cli/", .gemini), ("/@openai/codex/", .codex),
        ("/cursor-agent/versions/", .cursor),
    ]

    /// The agents among `pids`: the user's processes with a terminal, named like an agent,
    /// or node running an agent's package. Where an agent started another copy of itself
    /// on its terminal (npm's codex starts the real one), only the inner one counts: that is
    /// the one its hooks name. `resolve` follows a path's links.
    public static func agents(
        pids: [Int32],
        info: (Int32) -> ProcessBSDInfo?,
        arguments: (Int32) -> [String]?,
        cwd: (Int32) -> String?,
        resolve: (String) -> String = AgentProcessScan.resolve(_:),
        ownUID: uid_t = getuid()
    ) -> [Found] {
        var found: [Int32: AgentKind] = [:]
        var processes: [Int32: ProcessBSDInfo] = [:]
        for pid in pids where pid > 1 {
            guard let process = info(pid), process.uid == ownUID, process.hasTerminal else { continue }
            processes[pid] = process
            let name = process.name.lowercased()
            if let agent = names[name] {
                found[pid] = agent
            } else if name.hasPrefix("node"), let script = arguments(pid)?.dropFirst().first(where: { !$0.hasPrefix("-") }) {
                // The script node runs, after its own options: an agent's package, or not.
                let path = resolve(script)
                if let agent = packages.first(where: { path.contains($0.0) || script.contains($0.0) })?.1 { found[pid] = agent }
            }
        }
        // An agent that started another of its kind on the same terminal is its launcher.
        // One on another terminal (a background session) is a session of its own.
        var launchers: Set<Int32> = []
        for (pid, agent) in found {
            guard let process = processes[pid], let parent = processes[process.ppid], found[process.ppid] == agent,
                  parent.terminal == process.terminal else { continue }
            launchers.insert(process.ppid)
        }
        return found.filter { !launchers.contains($0.key) }
            .map { Found(agent: $0.value, pid: $0.key, cwd: cwd($0.key)) }
            .sorted { $0.pid < $1.pid }
    }

    /// A path with its links followed; the path itself when that fails, or when looking
    /// there could make macOS ask for permission (Desktop, Documents, other apps' data).
    public static func resolve(_ path: String) -> String {
        guard path.hasPrefix("/"), !ProtectedFolders.mayPrompt(path), let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    /// Every process of the system, to look through.
    public static func allPIDs() -> [Int32] {
        var pids = [Int32](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size)))
        return Array(pids.prefix(max(count, 0))).filter { $0 > 1 }
    }

    /// A process's command line (KERN_PROCARGS2), for the user's own processes.
    public static func arguments(of pid: Int32) -> [String]? {
        guard pid > 0 else { return nil }
        var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return parseArguments(Array(buffer.prefix(size)))
    }

    /// The arguments in a KERN_PROCARGS2 buffer: their count, the program's path and its
    /// padding, then the arguments, each ending in a zero byte.
    static func parseArguments(_ buffer: [UInt8]) -> [String]? {
        guard buffer.count > 4 else { return nil }
        let count = buffer.prefix(4).withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        guard (0...4096).contains(count) else { return nil }
        var index = 4
        while index < buffer.count, buffer[index] != 0 { index += 1 }
        while index < buffer.count, buffer[index] == 0 { index += 1 }
        var words: [String] = []
        var start = index
        while index < buffer.count, words.count < count {
            if buffer[index] == 0 {
                words.append(String(decoding: buffer[start..<index], as: UTF8.self))
                start = index + 1
            }
            index += 1
        }
        return words.count == count ? words : nil
    }
}
