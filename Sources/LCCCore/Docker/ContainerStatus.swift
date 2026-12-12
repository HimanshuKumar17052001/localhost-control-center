import Foundation

/// Traffic-light status of a container row.
public enum ContainerStatusLevel: String, Hashable, Sendable {
    /// Green: running, healthy or without a health check.
    case running
    /// Yellow: health check starting, restarting, created, paused or being removed.
    case transitioning
    /// Red: unhealthy, exited or dead.
    case failing
}

extension DockerContainer {
    /// Running, restarting or paused: the container still owns its published ports.
    public var isUp: Bool {
        state == .running || state == .restarting || state == .paused
    }

    /// Exited or created containers can be started again.
    public var canStart: Bool {
        state == .exited || state == .created
    }

    public var statusLevel: ContainerStatusLevel {
        switch state {
        case .running:
            switch health {
            case .unhealthy: return .failing
            case .starting: return .transitioning
            case .healthy, .none: return .running
            }
        case .restarting, .created, .paused, .removing, .unknown:
            return .transitioning
        case .exited, .dead:
            return .failing
        }
    }

    /// "project/service" for compose containers, nil otherwise.
    public var composeLabel: String? {
        switch (composeProject, composeService) {
        case let (project?, service?): return "\(project)/\(service)"
        case let (project?, nil): return project
        case let (nil, service?): return service
        case (nil, nil): return nil
        }
    }

    /// Published host ports for a row, TCP first: ":3000 :5432 :53/udp". Nil when none.
    public var publishedPortsLabel: String? {
        let labels = publishedPorts.map { ":\($0)" } + publishedUDPPorts.map { ":\($0)/udp" }
        return labels.isEmpty ? nil : labels.joined(separator: " ")
    }
}

/// Summaries over the whole container list, used by the collapsed notch and the list order.
public enum ContainerOverview {
    /// True when a running container is unhealthy, a container is in a restart
    /// loop, or a container that raised an error alert (crashed while the app was
    /// watching) is still down. Old exited containers that never alerted do not
    /// count, so leftovers do not keep the notch red.
    ///
    /// `troubledIDs` (restarting or unhealthy in the last few seconds) keeps the notch
    /// red through a restart loop's short "running" phases. Acknowledged containers
    /// never count.
    public static func needsAttention(
        containers: [DockerContainer],
        alertedIDs: Set<String>,
        troubledIDs: Set<String> = [],
        acknowledgedIDs: Set<String> = []
    ) -> Bool {
        containers.contains { container in
            if acknowledgedIDs.contains(container.id) { return false }
            if troubledIDs.contains(container.id) { return true }
            if container.state == .running && container.health == .unhealthy { return true }
            if container.state == .restarting { return true }
            return alertedIDs.contains(container.id) && (container.state == .exited || container.state == .dead)
        }
    }

    /// Keeps alerted ids only while their container still exists and is down, restarting or unhealthy.
    public static func pruneAlertedIDs(_ ids: Set<String>, containers: [DockerContainer]) -> Set<String> {
        let stillBad = containers.filter { container in
            container.state == .exited || container.state == .dead || container.state == .restarting
                || container.health == .unhealthy
        }
        return ids.intersection(stillBad.map(\.id))
    }

    /// Containers that are up first, then by compose project and name.
    public static func sorted(_ containers: [DockerContainer]) -> [DockerContainer] {
        containers.sorted { lhs, rhs in
            if lhs.isUp != rhs.isUp { return lhs.isUp }
            let lhsProject = lhs.composeProject ?? ""
            let rhsProject = rhs.composeProject ?? ""
            if lhsProject != rhsProject {
                return lhsProject.localizedStandardCompare(rhsProject) == .orderedAscending
            }
            let order = lhs.displayName.localizedStandardCompare(rhs.displayName)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.id < rhs.id
        }
    }
}
