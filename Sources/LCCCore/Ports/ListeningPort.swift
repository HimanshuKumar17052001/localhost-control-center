import Foundation

/// A TCP port in the LISTEN state together with the process that owns it.
/// One value per (pid, port): IPv4 and IPv6 listeners of the same process are merged.
public struct ListeningPort: Identifiable, Hashable, Sendable {
    public var pid: Int32
    public var processName: String
    public var user: String?
    public var port: UInt16
    /// Bound addresses as reported by lsof, e.g. ["*", "[::1]"].
    public var addresses: [String]
    /// Full command line from ps, when available.
    public var commandLine: String?

    public var id: String { "\(pid):\(port)" }

    /// True when any bound address accepts connections from other machines
    /// (wildcard binds), rather than loopback only.
    public var isExposedToNetwork: Bool {
        addresses.contains(where: ListeningPort.isWildcardAddress)
    }

    public init(
        pid: Int32,
        processName: String,
        user: String? = nil,
        port: UInt16,
        addresses: [String],
        commandLine: String? = nil
    ) {
        self.pid = pid
        self.processName = processName
        self.user = user
        self.port = port
        self.addresses = addresses
        self.commandLine = commandLine
    }

    public static func isWildcardAddress(_ address: String) -> Bool {
        address == "*" || address == "0.0.0.0" || address == "[::]" || address == "::"
    }
}
