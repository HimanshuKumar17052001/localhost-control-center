import Darwin
import Foundation

/// What the Ports tab offers for one listening port.
public enum PortAction: Equatable, Sendable {
    /// An ordinary process: offer Kill, then Force Kill if it ignores SIGTERM.
    case kill
    /// The port is published by a container. Stopping the container is offered
    /// instead of killing the runtime's port forwarder.
    case stopContainer(id: String, name: String)
    /// A Docker/OrbStack/Colima helper with no matching container. Never killable.
    case managedByContainerRuntime
    /// pid 0 or 1 (kernel, launchd) or this app itself. Never killable.
    case protected
}

/// Links listening ports to Docker containers and decides which action the UI offers.
public enum PortContainerMatcher {
    /// The first container that still owns its published ports (running,
    /// restarting or paused) and publishes `port` on the host.
    public static func container(publishing port: UInt16, in containers: [DockerContainer]) -> DockerContainer? {
        containers.first { $0.isUp && $0.publishedPorts.contains(port) }
    }

    public static func action(
        for port: ListeningPort,
        containers: [DockerContainer],
        ownPID: Int32 = getpid()
    ) -> PortAction {
        if port.pid <= 1 || port.pid == ownPID {
            return .protected
        }
        if let container = container(publishing: port.port, in: containers) {
            return .stopContainer(id: container.id, name: container.displayName)
        }
        if KillPolicy.classify(processName: port.processName, commandLine: port.commandLine) == .managedByContainerRuntime {
            return .managedByContainerRuntime
        }
        return .kill
    }
}
