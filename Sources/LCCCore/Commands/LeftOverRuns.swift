import Darwin
import Foundation

/// A command the run box started, as written down while it runs: if the app ends without
/// stopping it (force quit, crash), the next launch finds it again.
public struct RunRecord: Codable, Equatable, Sendable {
    /// `LCC_RUN_KEY` in the command's environment: what its processes carry with them.
    public var key: String
    /// The shell that runs the command, which leads its process group.
    public var pid: Int32
    /// The shell's start, as the kernel has it.
    public var startedAt: Date
    public var command: String
    public var folder: String

    public init(key: String, pid: Int32, startedAt: Date, command: String, folder: String) {
        self.key = key
        self.pid = pid
        self.startedAt = startedAt
        self.command = command
        self.folder = folder
    }
}

/// Finds what is left of a recorded command: the shell that ran it, known by its number
/// and the moment it started, and the processes of its process group. While the shell
/// lives, macOS gives its number to no other process or group, so the group is the
/// command's. Once the shell has ended (a command that put itself in the background with
/// `&`), nothing is found: a group number can come back for another program.
///
/// macOS does not show other processes' environment, so the key the command carries can't
/// tell them apart.
public enum LeftOverRuns {
    /// The processes of `record` that still run, the shell first. `group` lists a process
    /// group's members; `info` reads a process.
    public static func members(
        of record: RunRecord,
        group: (Int32) -> [Int32] = LeftOverRuns.group(_:),
        info: (Int32) -> ProcessBSDInfo? = ProcessInfoReader.bsdInfo(of:),
        ownUID: uid_t = getuid()
    ) -> [Int32] {
        guard record.pid > 1, let shell = info(record.pid), shell.uid == ownUID,
              abs(shell.startedAt.timeIntervalSince(record.startedAt)) < 1 else { return [] }
        let rest = group(record.pid).filter { pid in
            guard pid > 1, pid != record.pid, let process = info(pid) else { return false }
            return process.uid == ownUID && process.startedAt >= record.startedAt.addingTimeInterval(-1)
        }
        return [record.pid] + rest
    }

    /// The processes in a process group.
    public static func group(_ id: Int32) -> [Int32] {
        guard id > 1 else { return [] }
        var pids = [Int32](repeating: 0, count: 256)
        let bytes = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(id), &pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard bytes > 0 else { return [] }
        return pids.prefix(Int(bytes) / MemoryLayout<Int32>.size).filter { $0 > 0 }
    }

    /// The records kept in `path`; empty when there are none or the file is damaged.
    public static func load(from path: String) -> [RunRecord] {
        guard let data = FileManager.default.contents(atPath: path) else { return [] }
        return (try? JSONDecoder().decode([RunRecord].self, from: data)) ?? []
    }

    /// Writes them for the user alone; an empty list removes the file.
    public static func save(_ records: [RunRecord], to path: String) {
        guard !records.isEmpty else {
            try? FileManager.default.removeItem(atPath: path)
            return
        }
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
    }
}
