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

    /// An agent installed with npm runs as node: its package is in the command line.
    static let packages: [(String, AgentKind)] = [
        ("/@anthropic-ai/claude-code/", .claude), ("/@google/gemini-cli/", .gemini), ("/@openai/codex/", .codex),
    ]

    /// The agents among `pids`: the user's processes with a terminal, named like an agent,
    /// or node running an agent's package. Where an agent started another copy of itself
    /// (npm's codex starts the real one), only the innermost counts: that is the one its
    /// hooks name.
    public static func agents(
        pids: [Int32],
        info: (Int32) -> ProcessBSDInfo?,
        arguments: (Int32) -> [String]?,
        cwd: (Int32) -> String?,
        ownUID: uid_t = getuid()
    ) -> [Found] {
        var found: [Int32: AgentKind] = [:]
        var parents: [Int32: Int32] = [:]
        for pid in pids where pid > 1 {
            guard let process = info(pid), process.uid == ownUID, process.hasTerminal else { continue }
            parents[pid] = process.ppid
            let name = process.name.lowercased()
            if let agent = names[name] {
                found[pid] = agent
            } else if name.hasPrefix("node"), let script = arguments(pid)?.dropFirst().first(where: { !$0.hasPrefix("-") }) {
                // The script node runs, after its own options: an agent's package, or not.
                if let agent = packages.first(where: { script.contains($0.0) })?.1 { found[pid] = agent }
            }
        }
        // An agent above another of the same kind is its launcher.
        var launchers: Set<Int32> = []
        for (pid, agent) in found {
            var parent = parents[pid] ?? info(pid)?.ppid ?? 1
            for _ in 0..<8 where parent > 1 {
                if found[parent] == agent { launchers.insert(parent) }
                parent = parents[parent] ?? info(parent)?.ppid ?? 1
            }
        }
        return found.filter { !launchers.contains($0.key) }
            .map { Found(agent: $0.value, pid: $0.key, cwd: cwd($0.key)) }
            .sorted { $0.pid < $1.pid }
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
