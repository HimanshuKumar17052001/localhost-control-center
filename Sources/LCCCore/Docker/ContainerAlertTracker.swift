import Foundation

/// Turns consecutive container polls into alerts and keeps the state that lives
/// between polls, so the app's store only feeds it lists and forwards the result.
///
/// - The first poll after launch, or after `reset()` (lost connection), only records a baseline.
/// - Containers acted on from the app (`suppress(id:now:)`) raise nothing for `suppressionWindow`.
/// - Exit alerts are held for one poll and dropped if the container has been removed or
///   is up again by then. `docker compose down` stops each container and then removes it,
///   and a poll can land between the two steps.
/// - Restart alerts (crash loops under a restart policy) repeat at most once per
///   `restartCooldown` for the same container. Docker backs off to one restart a minute.
public struct ContainerAlertTracker {
    public static let defaultSuppressionWindow: TimeInterval = 15
    public static let defaultRestartCooldown: TimeInterval = 300

    public var suppressionWindow: TimeInterval
    public var restartCooldown: TimeInterval

    /// The last poll, compared with the next one. Nil until the first poll.
    public private(set) var baseline: [DockerContainer]?
    private var suppressedUntil: [String: Date] = [:]
    private var heldExits: [ContainerAlert] = []
    private var lastRestartAlert: [String: Date] = [:]

    public init(
        suppressionWindow: TimeInterval = ContainerAlertTracker.defaultSuppressionWindow,
        restartCooldown: TimeInterval = ContainerAlertTracker.defaultRestartCooldown
    ) {
        self.suppressionWindow = suppressionWindow
        self.restartCooldown = restartCooldown
    }

    /// Silences alerts for a container the user is restarting, stopping or starting from the app.
    public mutating func suppress(id: String, now: Date = Date()) {
        suppressedUntil[id] = now.addingTimeInterval(suppressionWindow)
    }

    public func isSuppressed(id: String, now: Date = Date()) -> Bool {
        guard let until = suppressedUntil[id] else { return false }
        return until > now
    }

    /// Feeds one successful poll and returns the alerts to show now.
    public mutating func ingest(_ containers: [DockerContainer], now: Date = Date()) -> [ContainerAlert] {
        suppressedUntil = suppressedUntil.filter { $0.value > now }
        let suppressed = Set(suppressedUntil.keys)
        let byID = Dictionary(containers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // Exits from the previous poll count only if the container is still there and still down.
        var alerts = heldExits.filter { alert in
            guard !suppressed.contains(alert.containerID), let container = byID[alert.containerID] else { return false }
            return container.state == .exited || container.state == .dead
        }
        heldExits = []

        if let baseline {
            for alert in ContainerAlertDetector.diff(previous: baseline, current: containers, suppressedIDs: suppressed) {
                switch alert {
                case .exited:
                    heldExits.append(alert)
                case .restarting(let id, _, _):
                    if let last = lastRestartAlert[id], now.timeIntervalSince(last) < restartCooldown { continue }
                    lastRestartAlert[id] = now
                    alerts.append(alert)
                case .unhealthy:
                    alerts.append(alert)
                }
            }
        }

        baseline = containers
        lastRestartAlert = lastRestartAlert.filter { entry in
            byID[entry.key] != nil && now.timeIntervalSince(entry.value) < restartCooldown
        }
        return alerts
    }

    /// Forgets the baseline and held exits after a lost connection, so reconnecting
    /// does not alert for changes made while the app could not see them.
    public mutating func reset() {
        baseline = nil
        heldExits = []
    }
}
