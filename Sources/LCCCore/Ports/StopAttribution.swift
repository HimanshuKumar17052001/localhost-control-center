import Foundation

/// A process the app stopped (Stop or Kill in the panel or a toast), with the
/// processes above it at that moment. The shell that started it is among them.
public struct StopRecord: Equatable, Sendable {
    public var pid: Int32
    /// The stopped process and its parents, up to launchd.
    public var lineage: Set<Int32>
    public var at: Date

    public init(pid: Int32, lineage: Set<Int32>, at: Date) {
        self.pid = pid
        self.lineage = lineage
        self.at = at
    }

    /// `pid` and its parents, read with `info` before the process is signaled (once it
    /// has exited, its parent can no longer be read).
    public static func lineage(of pid: Int32, info: (Int32) -> ProcessBSDInfo?, maxDepth: Int = 32) -> Set<Int32> {
        var result: Set<Int32> = [pid]
        var current = pid
        for _ in 0..<maxDepth {
            guard let parent = info(current)?.ppid, parent > 1, result.insert(parent).inserted else { break }
            current = parent
        }
        return result
    }
}

/// Tells a command the app stopped from one that failed. A server stopped from the
/// panel ends with exit 143 (SIGTERM) or 137 (SIGKILL), and some tools exit 1 when
/// their child is stopped; none of that is a crash the developer needs to hear about.
public enum StopAttribution {
    /// How long after a stop a shell's report that its command ended is put down to it.
    public static let window: TimeInterval = 15

    /// True when `event` reports a command that ended because the app stopped one of
    /// its processes: it did not succeed and was not stopped with Ctrl-C, the shell that
    /// sent it is a parent of a process the app stopped, and it ended within `window`
    /// after that stop. A failure in another shell, such as the command that found the
    /// port taken, stays a failure.
    public static func explains(_ event: CommandEvent, stops: [StopRecord]) -> Bool {
        guard !event.succeeded, !event.wasInterrupted,
              let shell = event.shellPID, shell > 1, shell <= Int(Int32.max) else { return false }
        let shellPID = Int32(shell)
        return stops.contains { stop in
            stop.lineage.contains(shellPID)
                && stop.pid != shellPID
                && event.finishedAt >= stop.at.addingTimeInterval(-1)
                && event.finishedAt <= stop.at.addingTimeInterval(window)
        }
    }
}
