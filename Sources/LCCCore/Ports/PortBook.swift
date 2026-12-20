import Darwin
import Foundation

/// Who last listened on a port, kept after it stops so "address already in use"
/// after a crash can be traced back to a project.
public struct PortHolder: Codable, Hashable, Sendable {
    public var processName: String
    /// Redacted command line.
    public var commandLine: String?
    /// Working directory of the process, when it could be read.
    public var cwd: String?
    public var lastSeen: Date

    public init(processName: String, commandLine: String? = nil, cwd: String? = nil, lastSeen: Date) {
        self.processName = processName
        self.commandLine = commandLine
        self.cwd = cwd
        self.lastSeen = lastSeen
    }

    /// Last path component of the working directory ("shop"), if any.
    public var projectName: String? {
        guard let cwd, !cwd.isEmpty, cwd != "/" else { return nil }
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? nil : name
    }
}

/// Port labels the user typed ("3000 -> shop frontend") and the last
/// holder of each port. Saved as JSON in Application Support.
public struct PortBook: Codable, Equatable, Sendable {
    public static let maxHistory = 200

    public var labels: [UInt16: String] = [:]
    public var holders: [UInt16: PortHolder] = [:]

    public init(labels: [UInt16: String] = [:], holders: [UInt16: PortHolder] = [:]) {
        self.labels = labels
        self.holders = holders
    }

    public func label(for port: UInt16) -> String? {
        labels[port]
    }

    /// Sets or clears (empty text) a label. Returns true if something changed.
    @discardableResult
    public mutating func setLabel(_ text: String, for port: UInt16) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? nil : String(trimmed.prefix(60))
        guard labels[port] != value else { return false }
        labels[port] = value
        return true
    }

    /// Records the current listeners. Returns true when the saved data changed in a
    /// way worth writing to disk (a new holder, not just a newer timestamp).
    @discardableResult
    public mutating func record(_ ports: [ListeningPort], cwds: [Int32: String], now: Date = Date()) -> Bool {
        var changed = false
        for port in ports {
            let holder = PortHolder(
                processName: port.processName,
                commandLine: port.commandLine.map(Redactor.redact),
                cwd: cwds[port.pid],
                lastSeen: now
            )
            if let existing = holders[port.port],
               existing.processName == holder.processName,
               existing.commandLine == holder.commandLine,
               existing.cwd == holder.cwd {
                holders[port.port]?.lastSeen = now
            } else {
                holders[port.port] = holder
                changed = true
            }
        }
        if holders.count > PortBook.maxHistory {
            let keep = holders.sorted { $0.value.lastSeen > $1.value.lastSeen }.prefix(PortBook.maxHistory)
            holders = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
            changed = true
        }
        return changed
    }

    /// Ports that are not listening now but were within `window`, newest first.
    public func recentlyFreed(listening: Set<UInt16>, now: Date = Date(), window: TimeInterval = 86_400, limit: Int = 5) -> [(port: UInt16, holder: PortHolder)] {
        holders
            .filter { !listening.contains($0.key) && now.timeIntervalSince($0.value.lastSeen) <= window }
            .sorted { $0.value.lastSeen > $1.value.lastSeen }
            .prefix(limit)
            .map { (port: $0.key, holder: $0.value) }
    }

    // JSON object keys must be strings.
    enum CodingKeys: String, CodingKey { case labels, holders }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawLabels = try container.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        let rawHolders = try container.decodeIfPresent([String: PortHolder].self, forKey: .holders) ?? [:]
        labels = Dictionary(uniqueKeysWithValues: rawLabels.compactMap { key, value in UInt16(key).map { ($0, value) } })
        holders = Dictionary(uniqueKeysWithValues: rawHolders.compactMap { key, value in UInt16(key).map { ($0, value) } })
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Dictionary(uniqueKeysWithValues: labels.map { (String($0.key), $0.value) }), forKey: .labels)
        try container.encode(Dictionary(uniqueKeysWithValues: holders.map { (String($0.key), $0.value) }), forKey: .holders)
    }

    public static func load(from path: String) -> PortBook {
        guard let data = FileManager.default.contents(atPath: path),
              let book = try? JSONDecoder().decode(PortBook.self, from: data) else { return PortBook() }
        return book
    }

    public func save(to path: String) throws {
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

/// Who started a process and when (proc_pidinfo PROC_PIDTBSDINFO, no subprocess).
public struct ProcessBSDInfo: Hashable, Sendable {
    public var ppid: Int32
    public var uid: uid_t
    public var startedAt: Date
    /// False when the process has no controlling terminal (its terminal closed, or it
    /// was started by launchd or a detached agent).
    public var hasTerminal: Bool
    /// The kernel's name for the process (up to 32 characters), e.g. "node", "npm".
    public var name: String
    /// Its terminal's device number, 0 without one.
    public var terminal: UInt32

    public init(ppid: Int32, uid: uid_t, startedAt: Date, hasTerminal: Bool, name: String = "", terminal: UInt32 = 0) {
        self.ppid = ppid
        self.uid = uid
        self.startedAt = startedAt
        self.hasTerminal = hasTerminal
        self.name = name
        self.terminal = hasTerminal ? terminal : 0
    }
}

public enum ProcessInfoReader {
    /// Parent, owner, start time and terminal of a process. Nil when it is gone or
    /// belongs to another user.
    public static func bsdInfo(of pid: Int32) -> ProcessBSDInfo? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let started = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000)
        // e_tdev is the controlling terminal's device, NODEV (all bits set) when there is none.
        let hasTerminal = info.e_tdev != UInt32.max && info.e_tdev != 0
        let name = withUnsafeBytes(of: info.pbi_name) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        let comm = withUnsafeBytes(of: info.pbi_comm) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return ProcessBSDInfo(ppid: Int32(info.pbi_ppid), uid: info.pbi_uid, startedAt: started, hasTerminal: hasTerminal, name: name.isEmpty ? comm : name, terminal: info.e_tdev)
    }

    /// The process's controlling terminal ("/dev/ttys009"), nil when it has none or is gone.
    public static func terminalPath(of pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.e_tdev != UInt32.max, info.e_tdev != 0,
              let name = devname(dev_t(bitPattern: info.e_tdev), S_IFCHR) else { return nil }
        let device = String(cString: name)
        guard device.hasPrefix("tty") else { return nil }
        return "/dev/" + device
    }

    /// Current working directory of a process via proc_pidinfo (no subprocess).
    /// Nil when the process is gone or belongs to another user.
    public static func cwd(of pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.isEmpty ? nil : path
    }

    /// A process that runs the program at `path`, links in it followed.
    public static func pid(running path: String) -> Int32? {
        // Not resolvingSymlinksInPath, which drops the "/private" that the kernel reports.
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        let path = String(cString: real)
        var pids = [Int32](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size)))
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        return pids.prefix(max(count, 0)).first { pid in
            pid > 0 && proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 && String(cString: buffer) == path
        }
    }
}
