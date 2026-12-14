import Foundation

/// CPU and memory figures for one container, derived from stats samples.
public struct ContainerResourceUsage: Hashable, Sendable {
    public var cpuPercent: Double?
    public var memoryUsed: UInt64?
    public var memoryLimit: UInt64?

    public init(cpuPercent: Double?, memoryUsed: UInt64?, memoryLimit: UInt64?) {
        self.cpuPercent = cpuPercent
        self.memoryUsed = memoryUsed
        self.memoryLimit = memoryLimit
    }
}

/// Pure math over `DockerStatsSample`s, matching what `docker stats` shows.
public enum ContainerStats {
    /// CPU usage between two samples taken by the app. `one-shot=true` leaves
    /// `precpu_stats` empty, so the previous sample has to come from the caller.
    ///
    /// Returns nil for the first sample, when the system counter did not advance,
    /// when a counter went backwards (container restarted) or when fields are missing.
    /// An idle container whose CPU counter did not move reports 0.
    public static func cpuPercent(previous: DockerStatsSample?, current: DockerStatsSample) -> Double? {
        guard let previous,
              let previousCPU = previous.cpuStats?.cpuUsage?.totalUsage,
              let currentCPU = current.cpuStats?.cpuUsage?.totalUsage,
              let previousSystem = previous.cpuStats?.systemCPUUsage,
              let currentSystem = current.cpuStats?.systemCPUUsage,
              let cpus = onlineCPUs(current) else {
            return nil
        }
        guard currentSystem > previousSystem, currentCPU >= previousCPU else { return nil }
        let cpuDelta = Double(currentCPU - previousCPU)
        let systemDelta = Double(currentSystem - previousSystem)
        return cpuDelta / systemDelta * Double(cpus) * 100
    }

    /// Memory in use excluding reclaimable page cache: usage minus inactive_file
    /// (cgroup v2), total_inactive_file or cache (cgroup v1). Never negative.
    public static func memoryUsed(_ sample: DockerStatsSample) -> UInt64? {
        guard let usage = sample.memoryStats?.usage else { return nil }
        let detail = sample.memoryStats?.stats
        let reclaimable = detail?.inactiveFile ?? detail?.totalInactiveFile ?? detail?.cache ?? 0
        return usage > reclaimable ? usage - reclaimable : 0
    }

    public static func memoryLimit(_ sample: DockerStatsSample) -> UInt64? {
        guard let limit = sample.memoryStats?.limit, limit > 0 else { return nil }
        return limit
    }

    public static func usage(previous: DockerStatsSample?, current: DockerStatsSample) -> ContainerResourceUsage {
        ContainerResourceUsage(
            cpuPercent: cpuPercent(previous: previous, current: current),
            memoryUsed: memoryUsed(current),
            memoryLimit: memoryLimit(current)
        )
    }

    /// Bytes received and sent since the container started, over all its interfaces,
    /// like the NET I/O column of `docker stats`.
    public static func networkBytes(_ sample: DockerStatsSample) -> (received: UInt64, sent: UInt64)? {
        guard let networks = sample.networks, !networks.isEmpty else { return nil }
        return networks.values.reduce((received: UInt64(0), sent: UInt64(0))) { total, interface in
            (total.received &+ (interface.rxBytes ?? 0), total.sent &+ (interface.txBytes ?? 0))
        }
    }

    /// Bytes read from and written to block devices since the container started, like
    /// the BLOCK I/O column of `docker stats`.
    public static func blockBytes(_ sample: DockerStatsSample) -> (read: UInt64, written: UInt64)? {
        guard let entries = sample.blkioStats?.ioServiceBytesRecursive else { return nil }
        var read: UInt64 = 0
        var written: UInt64 = 0
        for entry in entries {
            switch entry.op?.lowercased() {
            case "read": read &+= entry.value ?? 0
            case "write": written &+= entry.value ?? 0
            default: break
            }
        }
        return (read, written)
    }

    /// Processes and threads in the container, like the PIDS column of `docker stats`.
    public static func processCount(_ sample: DockerStatsSample) -> UInt64? {
        sample.pidsStats?.current
    }

    static func onlineCPUs(_ sample: DockerStatsSample) -> Int? {
        if let online = sample.cpuStats?.onlineCPUs, online > 0 { return online }
        if let perCPU = sample.cpuStats?.cpuUsage?.percpuUsage, !perCPU.isEmpty { return perCPU.count }
        return nil
    }
}
