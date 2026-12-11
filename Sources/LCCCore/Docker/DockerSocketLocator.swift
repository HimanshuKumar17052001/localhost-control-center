import Darwin
import Foundation

/// A place where a Docker-compatible Engine API socket may live.
public struct DockerSocketCandidate: Hashable, Sendable {
    public enum Source: String, Sendable {
        case override
        case dockerHost
        case orbStack
        case dockerDesktop
        case colima
        case rancherDesktop
        case system
    }

    public var path: String
    public var source: Source

    public init(path: String, source: Source) {
        self.path = path
        self.source = source
    }

    public var sourceDescription: String {
        switch source {
        case .override: return "Custom path"
        case .dockerHost: return "DOCKER_HOST"
        case .orbStack: return "OrbStack"
        case .dockerDesktop: return "Docker Desktop"
        case .colima: return "Colima"
        case .rancherDesktop: return "Rancher Desktop"
        case .system: return "System (/var/run)"
        }
    }
}

/// Finds the Docker Engine socket for Docker Desktop, OrbStack, Colima,
/// Rancher Desktop or a custom path.
public struct DockerSocketLocator {
    public var homeDirectory: String
    public var environment: [String: String]
    /// Returns true if `path` is a Unix socket, following symlinks. Injectable for tests.
    public var isSocket: (String) -> Bool

    public init(
        homeDirectory: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isSocket: @escaping (String) -> Bool = DockerSocketLocator.isUnixSocket
    ) {
        self.homeDirectory = homeDirectory
        self.environment = environment
        self.isSocket = isSocket
    }

    /// All candidates in priority order, without duplicates.
    public func candidates(override: String? = nil) -> [DockerSocketCandidate] {
        var list: [DockerSocketCandidate] = []

        if let override = override?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            let path = override.hasPrefix("unix://")
                ? (DockerSocketLocator.socketPath(fromDockerHost: override) ?? "")
                : expandTilde(override)
            if !path.isEmpty {
                list.append(DockerSocketCandidate(path: path, source: .override))
            }
        }
        if let host = environment["DOCKER_HOST"], let path = DockerSocketLocator.socketPath(fromDockerHost: host) {
            list.append(DockerSocketCandidate(path: path, source: .dockerHost))
        }

        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        list.append(DockerSocketCandidate(path: "\(home)/.orbstack/run/docker.sock", source: .orbStack))
        list.append(DockerSocketCandidate(path: "\(home)/.docker/run/docker.sock", source: .dockerDesktop))
        list.append(DockerSocketCandidate(path: "\(home)/.colima/default/docker.sock", source: .colima))
        list.append(DockerSocketCandidate(path: "\(home)/.rd/docker.sock", source: .rancherDesktop))
        list.append(DockerSocketCandidate(path: "/var/run/docker.sock", source: .system))

        var seen = Set<String>()
        return list.filter { seen.insert($0.path).inserted }
    }

    /// The first candidate that exists as a socket, or nil.
    public func locate(override: String? = nil) -> DockerSocketCandidate? {
        candidates(override: override).first { isSocket($0.path) }
    }

    /// Extracts the filesystem path from `unix:///path/to/docker.sock`.
    /// Returns nil for tcp://, ssh:// and other non-Unix hosts.
    public static func socketPath(fromDockerHost host: String) -> String? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("unix://") else { return nil }
        let path = String(trimmed.dropFirst("unix://".count))
        guard path.hasPrefix("/"), path.count > 1 else { return nil }
        return path
    }

    /// stat() follows symlinks, so /var/run/docker.sock pointing at a user socket counts.
    public static func isUnixSocket(_ path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFSOCK
    }

    private func expandTilde(_ path: String) -> String {
        if path == "~" { return homeDirectory }
        if path.hasPrefix("~/") { return (homeDirectory as NSString).appendingPathComponent(String(path.dropFirst(2))) }
        return path
    }
}
