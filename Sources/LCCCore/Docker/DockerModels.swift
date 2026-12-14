import Foundation

public enum ContainerState: String, Hashable, Sendable, Decodable {
    case created
    case running
    case paused
    case restarting
    case removing
    case exited
    case dead
    case unknown

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ContainerState(rawValue: raw.lowercased()) ?? .unknown
    }
}

public enum ContainerHealth: String, Hashable, Sendable {
    case healthy
    case unhealthy
    case starting
    /// No health check configured, or the container is not running.
    case none
}

public struct DockerPort: Hashable, Sendable, Decodable {
    public var ip: String?
    public var privatePort: UInt16
    public var publicPort: UInt16?
    public var type: String

    enum CodingKeys: String, CodingKey {
        case ip = "IP"
        case privatePort = "PrivatePort"
        case publicPort = "PublicPort"
        case type = "Type"
    }

    public init(ip: String? = nil, privatePort: UInt16, publicPort: UInt16? = nil, type: String = "tcp") {
        self.ip = ip
        self.privatePort = privatePort
        self.publicPort = publicPort
        self.type = type
    }
}

/// One entry of `GET /containers/json?all=true`.
public struct DockerContainer: Hashable, Sendable, Identifiable, Decodable {
    public static let composeProjectLabel = "com.docker.compose.project"
    public static let composeServiceLabel = "com.docker.compose.service"

    public var id: String
    /// Names without the leading '/'.
    public var names: [String]
    public var image: String
    public var state: ContainerState
    /// Human readable status, e.g. "Up 3 minutes (healthy)" or "Exited (137) 5 seconds ago".
    public var status: String
    public var ports: [DockerPort]
    public var labels: [String: String]
    /// Health reported directly by newer engines (API 1.52+); older engines only encode it in `status`.
    public var reportedHealth: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case names = "Names"
        case image = "Image"
        case state = "State"
        case status = "Status"
        case ports = "Ports"
        case labels = "Labels"
        case health = "Health"
    }

    private struct HealthSummary: Decodable {
        var status: String?
        enum CodingKeys: String, CodingKey { case status = "Status" }
    }

    public init(
        id: String,
        names: [String],
        image: String,
        state: ContainerState,
        status: String,
        ports: [DockerPort] = [],
        labels: [String: String] = [:],
        reportedHealth: String? = nil
    ) {
        self.id = id
        self.names = names.map(DockerContainer.stripSlash)
        self.image = image
        self.state = state
        self.status = status
        self.ports = ports
        self.labels = labels
        self.reportedHealth = reportedHealth
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        names = (try container.decodeIfPresent([String].self, forKey: .names) ?? []).map(DockerContainer.stripSlash)
        image = try container.decodeIfPresent(String.self, forKey: .image) ?? ""
        state = try container.decodeIfPresent(ContainerState.self, forKey: .state) ?? .unknown
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
        ports = try container.decodeIfPresent([DockerPort].self, forKey: .ports) ?? []
        labels = try container.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        reportedHealth = (try? container.decodeIfPresent(HealthSummary.self, forKey: .health))?.status
    }

    public var shortID: String { String(id.prefix(12)) }

    public var displayName: String { names.first ?? shortID }

    public var composeProject: String? { labels[DockerContainer.composeProjectLabel] }

    public var composeService: String? { labels[DockerContainer.composeServiceLabel] }

    public var health: ContainerHealth {
        if let reported = reportedHealth?.lowercased(), !reported.isEmpty {
            switch reported {
            case "healthy": return .healthy
            case "unhealthy": return .unhealthy
            case "starting": return .starting
            default: break
            }
        }
        return DockerContainer.parseHealth(status: status)
    }

    /// Exit code from a status such as "Exited (137) 5 seconds ago" or "Restarting (1) 2 seconds ago".
    public var exitCode: Int? { DockerContainer.parseExitCode(status: status) }

    /// "5 minutes ago" from "Exited (137) 5 minutes ago"; nil for other statuses.
    public var statusAge: String? {
        guard status.hasPrefix("Exited ("), let close = status.firstIndex(of: ")") else { return nil }
        let rest = status[status.index(after: close)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }

    /// Host TCP ports published by this container, deduplicated across IPv4/IPv6 bindings.
    public var publishedPorts: [UInt16] { publishedPorts(type: "tcp") }

    /// Host UDP ports published by this container. Never matched against TCP listeners.
    public var publishedUDPPorts: [UInt16] { publishedPorts(type: "udp") }

    private func publishedPorts(type: String) -> [UInt16] {
        Array(Set(ports.filter { $0.type.lowercased() == type }.compactMap(\.publicPort))).sorted()
    }

    public static func parseHealth(status: String) -> ContainerHealth {
        let lower = status.lowercased()
        if lower.contains("(unhealthy)") { return .unhealthy }
        if lower.contains("(health: starting)") { return .starting }
        if lower.contains("(healthy)") { return .healthy }
        return .none
    }

    public static func parseExitCode(status: String) -> Int? {
        for prefix in ["Exited (", "Restarting ("] where status.hasPrefix(prefix) {
            let rest = status.dropFirst(prefix.count)
            guard let close = rest.firstIndex(of: ")") else { return nil }
            return Int(rest[..<close])
        }
        return nil
    }

    private static func stripSlash(_ name: String) -> String {
        name.hasPrefix("/") ? String(name.dropFirst()) : name
    }
}

/// `GET /containers/{id}/stats?stream=false&one-shot=true`. Every field is optional
/// because OrbStack, Docker Desktop and cgroup v1/v2 hosts report different subsets.
public struct DockerStatsSample: Hashable, Sendable, Decodable {
    public var cpuStats: CPUStats?
    public var memoryStats: MemoryStats?
    /// Per interface, such as eth0. Absent with network mode none or host.
    public var networks: [String: NetworkStats]?
    public var blkioStats: BlkioStats?
    public var pidsStats: PidsStats?

    enum CodingKeys: String, CodingKey {
        case cpuStats = "cpu_stats"
        case memoryStats = "memory_stats"
        case networks
        case blkioStats = "blkio_stats"
        case pidsStats = "pids_stats"
    }

    public struct NetworkStats: Hashable, Sendable, Decodable {
        public var rxBytes: UInt64?
        public var txBytes: UInt64?

        enum CodingKeys: String, CodingKey {
            case rxBytes = "rx_bytes"
            case txBytes = "tx_bytes"
        }
    }

    public struct BlkioStats: Hashable, Sendable, Decodable {
        /// One entry per device and operation; Docker sends null when there are none.
        public var ioServiceBytesRecursive: [BlkioEntry]?

        enum CodingKeys: String, CodingKey {
            case ioServiceBytesRecursive = "io_service_bytes_recursive"
        }
    }

    public struct BlkioEntry: Hashable, Sendable, Decodable {
        /// "read" and "write" with cgroup v2, "Read" and "Write" with v1.
        public var op: String?
        public var value: UInt64?
    }

    public struct PidsStats: Hashable, Sendable, Decodable {
        public var current: UInt64?
    }

    public struct CPUStats: Hashable, Sendable, Decodable {
        public var cpuUsage: CPUUsage?
        public var systemCPUUsage: UInt64?
        public var onlineCPUs: Int?

        enum CodingKeys: String, CodingKey {
            case cpuUsage = "cpu_usage"
            case systemCPUUsage = "system_cpu_usage"
            case onlineCPUs = "online_cpus"
        }
    }

    public struct CPUUsage: Hashable, Sendable, Decodable {
        public var totalUsage: UInt64?
        public var percpuUsage: [UInt64]?

        enum CodingKeys: String, CodingKey {
            case totalUsage = "total_usage"
            case percpuUsage = "percpu_usage"
        }
    }

    public struct MemoryStats: Hashable, Sendable, Decodable {
        public var usage: UInt64?
        public var limit: UInt64?
        public var stats: MemoryDetail?
    }

    public struct MemoryDetail: Hashable, Sendable, Decodable {
        /// cgroup v2
        public var inactiveFile: UInt64?
        /// cgroup v1
        public var totalInactiveFile: UInt64?
        /// cgroup v1
        public var cache: UInt64?

        enum CodingKeys: String, CodingKey {
            case inactiveFile = "inactive_file"
            case totalInactiveFile = "total_inactive_file"
            case cache
        }
    }

    public init(cpuStats: CPUStats? = nil, memoryStats: MemoryStats? = nil, networks: [String: NetworkStats]? = nil,
                blkioStats: BlkioStats? = nil, pidsStats: PidsStats? = nil) {
        self.cpuStats = cpuStats
        self.memoryStats = memoryStats
        self.networks = networks
        self.blkioStats = blkioStats
        self.pidsStats = pidsStats
    }
}
