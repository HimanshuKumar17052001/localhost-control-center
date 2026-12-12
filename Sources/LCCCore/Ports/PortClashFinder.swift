import Darwin
import Foundation

/// Finds the listener that holds a port a failed command wanted.
public enum PortClashFinder {
    /// The first hint whose port is held by a process that was already running when the
    /// command started. A listener that started later is the command's own child or a
    /// server started since, not the cause. Nil when no hinted port is held, or its
    /// holder has exited.
    ///
    /// - Parameters:
    ///   - listeners: a scan of the hinted ports.
    ///   - commandStartedAt: the failed command's start (its finish minus its duration).
    ///   - info: start time and owner of a pid (`ProcessInfoReader.bsdInfo`).
    ///   - isAlive: whether a pid exists, for holders whose info cannot be read.
    ///   - cwd: a process's folder (`ProcessInfoReader.cwd`).
    public static func clash(
        hints: [PortHint],
        listeners: [ListeningPort],
        containers: [DockerContainer],
        commandStartedAt: Date,
        info: (Int32) -> ProcessBSDInfo? = ProcessInfoReader.bsdInfo(of:),
        isAlive: (Int32) -> Bool = ProcessControl.isAlive(pid:),
        cwd: (Int32) -> String? = ProcessInfoReader.cwd(of:),
        ownUID: uid_t = getuid(),
        ownUser: String = NSUserName(),
        ownPID: Int32 = getpid()
    ) -> PortClash? {
        for hint in hints {
            let holders = listeners
                .filter { $0.port == hint.port && $0.pid != ownPID }
                .sorted { $0.pid < $1.pid }
            for holder in holders {
                let bsd = info(holder.pid)
                if bsd == nil, !isAlive(holder.pid) { continue }
                if let started = bsd?.startedAt, started >= commandStartedAt { continue }
                let isMine = bsd.map { $0.uid == ownUID } ?? (holder.user == ownUser)
                return PortClash(
                    hint: hint,
                    holder: holder,
                    holderCwd: isMine ? cwd(holder.pid) : nil,
                    holderStartedAt: bsd?.startedAt,
                    holderIsMine: isMine,
                    holderAction: PortContainerMatcher.action(for: holder, containers: containers, ownPID: ownPID)
                )
            }
        }
        return nil
    }

    /// True when `pid` still listens on `port` and started at `startedAt` (to the
    /// second), so a Stop can never reach a process that reused the pid.
    public static func stillHolds(
        pid: Int32,
        port: UInt16,
        startedAt: Date?,
        listeners: [ListeningPort],
        info: (Int32) -> ProcessBSDInfo? = ProcessInfoReader.bsdInfo(of:)
    ) -> Bool {
        guard listeners.contains(where: { $0.pid == pid && $0.port == port }) else { return false }
        guard let startedAt else { return true }
        guard let now = info(pid)?.startedAt else { return false }
        return abs(now.timeIntervalSince(startedAt)) < 1
    }
}
