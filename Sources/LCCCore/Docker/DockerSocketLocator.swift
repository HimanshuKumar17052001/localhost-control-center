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

    /// Every candidate that exists as a socket, in priority order.
    public func existingCandidates(override: String? = nil) -> [DockerSocketCandidate] {
        candidates(override: override).filter { isSocket($0.path) }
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

/// Picks the socket to talk to when several exist. A socket file can outlive the
/// runtime that created it (a crash, a force quit, or a runtime that leaves it behind
/// when stopped), so a connection that nobody answers moves on to the next candidate
/// instead of hiding a runtime that is running further down the list.
public enum DockerSocketSelection {
    /// The candidate that answered, or the failure to report.
    public struct Outcome<Value: Sendable>: Sendable {
        public var candidate: DockerSocketCandidate
        public var result: Result<Value, Error>
    }

    /// True for errors that mean no engine is serving this socket: refused, gone, or not
    /// accessible. A timeout or an API error means an engine answered, so it is reported.
    public static func shouldTryNextCandidate(after error: Error) -> Bool {
        let transport: UnixHTTPError
        if case DockerClientError.transport(let wrapped) = error {
            transport = wrapped
        } else if let bare = error as? UnixHTTPError {
            transport = bare
        } else {
            return false
        }
        switch transport {
        case .connectionRefused, .socketNotFound, .permissionDenied:
            return true
        default:
            return false
        }
    }

    /// Runs `attempt` on each candidate in order and returns the first success. An error
    /// that `shouldTryNextCandidate` rejects is returned right away. When every candidate
    /// fails with a skippable error, the first (highest priority) failure is returned.
    /// Nil only when `candidates` is empty.
    public static func firstAnswering<Value: Sendable>(
        _ candidates: [DockerSocketCandidate],
        attempt: @Sendable (DockerSocketCandidate) async throws -> Value
    ) async -> Outcome<Value>? {
        var firstFailure: Outcome<Value>?
        for candidate in candidates {
            do {
                return Outcome(candidate: candidate, result: .success(try await attempt(candidate)))
            } catch {
                let failure = Outcome<Value>(candidate: candidate, result: .failure(error))
                guard shouldTryNextCandidate(after: error) else { return failure }
                if firstFailure == nil { firstFailure = failure }
            }
        }
        return firstFailure
    }
}
