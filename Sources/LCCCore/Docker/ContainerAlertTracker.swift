import Foundation

/// Turns consecutive container polls into alerts and keeps the state that lives
/// between polls, so the app's store only feeds it lists and forwards the result.
///
/// - The first poll after launch, or after `reset()` (lost connection), only records a baseline.
/// - Containers acted on from the app (`suppress(id:now:)`) raise nothing for `suppressionWindow`.
/// - Exit alerts are held for one poll and dropped if the container has been removed or
///   is up again by then. `docker compose down` stops each container and then removes it,
///   and a poll can land between the two steps.
/// - Repeating problems (crash loops, unhealthy) back off per container: the first alert
///   shows at once, the next after `backoff[0]` (5 min), then `backoff[1]` (15 min), then
///   every `backoff.last` (60 min). The count resets once the container has been
///   running and healthy for `recoveryPeriod`.
/// - `acknowledge(id:)` (the user clicked the alert or Mute) silences a container until
///   it recovers the same way.
/// - `troubledIDs(now:)` keeps a container in trouble for `troubleHold` after its last
///   bad poll, so a restart loop reads as one sustained problem instead of flickering.
public struct ContainerAlertTracker {
    public static let defaultSuppressionWindow: TimeInterval = 15
    public static let defaultBackoff: [TimeInterval] = [300, 900, 3600]
    public static let defaultRecoveryPeriod: TimeInterval = 600
    public static let defaultTroubleHold: TimeInterval = 8

    public var suppressionWindow: TimeInterval
    public var backoff: [TimeInterval]
    public var recoveryPeriod: TimeInterval
    public var troubleHold: TimeInterval

    /// The last poll, compared with the next one. Nil until the first poll.
    public private(set) var baseline: [DockerContainer]?
    /// Containers the user silenced; cleared when the container recovers.
    public private(set) var acknowledgedIDs: Set<String> = []
    private var suppressedUntil: [String: Date] = [:]
    private var heldExits: [ContainerAlert] = []
    private var repeats: [String: (count: Int, last: Date)] = [:]
    private var healthySince: [String: Date] = [:]
    private var lastTrouble: [String: Date] = [:]

    public init(
        suppressionWindow: TimeInterval = ContainerAlertTracker.defaultSuppressionWindow,
        backoff: [TimeInterval] = ContainerAlertTracker.defaultBackoff,
        recoveryPeriod: TimeInterval = ContainerAlertTracker.defaultRecoveryPeriod,
        troubleHold: TimeInterval = ContainerAlertTracker.defaultTroubleHold
    ) {
        self.suppressionWindow = suppressionWindow
        self.backoff = backoff.isEmpty ? ContainerAlertTracker.defaultBackoff : backoff
        self.recoveryPeriod = recoveryPeriod
        self.troubleHold = troubleHold
    }

    /// Silences alerts for a container the user is restarting, stopping or starting from the app.
    public mutating func suppress(id: String, now: Date = Date()) {
        suppressedUntil[id] = now.addingTimeInterval(suppressionWindow)
    }

    public func isSuppressed(id: String, now: Date = Date()) -> Bool {
        guard let until = suppressedUntil[id] else { return false }
        return until > now
    }

    /// The user has seen the problem: no more alerts for this container until it recovers.
    public mutating func acknowledge(id: String) {
        acknowledgedIDs.insert(id)
        heldExits.removeAll { $0.containerID == id }
    }

    /// Minimum gap before the next alert for a container that already alerted `count` times.
    public func gap(afterAlertCount count: Int) -> TimeInterval {
        guard count > 0 else { return 0 }
        return backoff[min(count - 1, backoff.count - 1)]
    }

    /// Containers that were restarting or unhealthy in a poll within the last `troubleHold`.
    public func troubledIDs(now: Date = Date()) -> Set<String> {
        Set(lastTrouble.filter { now.timeIntervalSince($0.value) <= troubleHold }.keys)
    }

    /// Feeds one successful poll and returns the alerts to show now.
    public mutating func ingest(_ containers: [DockerContainer], now: Date = Date()) -> [ContainerAlert] {
        suppressedUntil = suppressedUntil.filter { $0.value > now }
        let suppressed = Set(suppressedUntil.keys)
        let byID = Dictionary(containers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        updateRecovery(byID, now: now)

        let silenced = suppressed.union(acknowledgedIDs)
        // Exits from the previous poll count only if the container is still there and still down.
        var alerts = heldExits.filter { alert in
            guard !silenced.contains(alert.containerID), let container = byID[alert.containerID] else { return false }
            return container.state == .exited || container.state == .dead
        }
        heldExits = []

        if let baseline {
            for alert in ContainerAlertDetector.diff(previous: baseline, current: containers, suppressedIDs: silenced) {
                switch alert {
                case .exited:
                    heldExits.append(alert)
                case .restarting(let id, _, _), .unhealthy(let id, _):
                    if allowRepeat(id: id, now: now) { alerts.append(alert) }
                }
            }
        }

        baseline = containers
        return alerts
    }

    /// Forgets the baseline and held exits after a lost connection, so reconnecting
    /// does not alert for changes made while the app could not see them.
    public mutating func reset() {
        baseline = nil
        heldExits = []
        lastTrouble = [:]
    }

    // MARK: - Private

    private mutating func allowRepeat(id: String, now: Date) -> Bool {
        guard let previous = repeats[id] else {
            repeats[id] = (1, now)
            return true
        }
        guard now.timeIntervalSince(previous.last) >= gap(afterAlertCount: previous.count) else { return false }
        repeats[id] = (previous.count + 1, now)
        return true
    }

    /// Tracks trouble and healthy stretches; a container healthy for `recoveryPeriod`
    /// starts over with a fresh backoff and is no longer acknowledged.
    private mutating func updateRecovery(_ byID: [String: DockerContainer], now: Date) {
        for (id, container) in byID {
            let troubled = container.state == .restarting
                || (container.state == .running && container.health == .unhealthy)
            if troubled { lastTrouble[id] = now }

            if container.state == .running && container.health != .unhealthy {
                let since = healthySince[id] ?? now
                healthySince[id] = since
                if now.timeIntervalSince(since) >= recoveryPeriod {
                    repeats[id] = nil
                    acknowledgedIDs.remove(id)
                }
            } else {
                healthySince[id] = nil
            }
        }
        // Containers that are gone take their state with them.
        let present = Set(byID.keys)
        repeats = repeats.filter { present.contains($0.key) }
        healthySince = healthySince.filter { present.contains($0.key) }
        lastTrouble = lastTrouble.filter { present.contains($0.key) }
        acknowledgedIDs.formIntersection(present)
    }
}
