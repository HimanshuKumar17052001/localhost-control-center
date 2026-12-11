import Foundation

public enum AlertSeverity: String, Hashable, Sendable {
    case info
    case error
}

/// Something worth flashing the notch for.
public enum ContainerAlert: Hashable, Sendable {
    /// A container that was running is now exited or dead.
    case exited(id: String, name: String, exitCode: Int?)
    /// A running container crashed and its restart policy is restarting it
    /// ("Restarting (1) 2 seconds ago"). Crash loops never reach `exited`.
    case restarting(id: String, name: String, exitCode: Int?)
    /// A container's health check changed to unhealthy.
    case unhealthy(id: String, name: String)

    /// Exit codes of a requested stop: 0 for a clean shutdown and 143 (128 + SIGTERM)
    /// for `docker stop` / `docker compose stop`. Nothing but a person or a tool sends SIGTERM.
    public static let stopExitCodes: Set<Int> = [0, 143]

    public var containerID: String {
        switch self {
        case .exited(let id, _, _), .restarting(let id, _, _), .unhealthy(let id, _): return id
        }
    }

    public var name: String {
        switch self {
        case .exited(_, let name, _), .restarting(_, let name, _), .unhealthy(_, let name): return name
        }
    }

    /// Requested stops (exit 0 or 143) are informational; crashes, crash loops
    /// and failed health checks are errors.
    public var severity: AlertSeverity {
        switch self {
        case .exited(_, _, let code):
            guard let code else { return .error }
            return ContainerAlert.stopExitCodes.contains(code) ? .info : .error
        case .restarting(_, _, let code):
            return code == 0 ? .info : .error
        case .unhealthy:
            return .error
        }
    }

    /// Short text for the notch, e.g. "api exited (137)", "api restarting (exit 1)" or "db is unhealthy".
    public var message: String {
        switch self {
        case .exited(_, let name, let code):
            if let code { return "\(name) exited (\(code))" }
            return "\(name) stopped"
        case .restarting(_, let name, let code):
            if let code { return "\(name) restarting (exit \(code))" }
            return "\(name) is restarting"
        case .unhealthy(_, let name):
            return "\(name) is unhealthy"
        }
    }
}

public enum ContainerAlertDetector {
    /// Compares two consecutive polls of `/containers/json?all=true`.
    ///
    /// - An empty `previous` (first poll after launch) yields no alerts.
    /// - Containers that disappeared yield no alerts (e.g. `docker compose down`).
    /// - Containers in `suppressedIDs` (recently restarted or stopped from the app) yield no alerts.
    /// - `running` to `restarting` is a crash under a restart policy and yields `.restarting`.
    public static func diff(
        previous: [DockerContainer],
        current: [DockerContainer],
        suppressedIDs: Set<String> = []
    ) -> [ContainerAlert] {
        guard !previous.isEmpty else { return [] }
        let previousByID = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var alerts: [ContainerAlert] = []
        for container in current {
            guard !suppressedIDs.contains(container.id),
                  let before = previousByID[container.id] else { continue }

            let wasRunning = before.state == .running || before.state == .restarting
            let isDown = container.state == .exited || container.state == .dead
            if wasRunning && isDown {
                alerts.append(.exited(id: container.id, name: container.displayName, exitCode: container.exitCode))
                continue
            }

            if before.state == .running && container.state == .restarting {
                alerts.append(.restarting(id: container.id, name: container.displayName, exitCode: container.exitCode))
                continue
            }

            if container.health == .unhealthy && before.health != .unhealthy {
                alerts.append(.unhealthy(id: container.id, name: container.displayName))
            }
        }
        return alerts
    }
}
