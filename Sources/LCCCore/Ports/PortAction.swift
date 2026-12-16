import Darwin
import Foundation

/// What the Ports tab offers for one listening port.
public enum PortAction: Hashable, Sendable {
    /// An ordinary process: offer Kill, then Force Kill if it ignores SIGTERM.
    case kill
    /// The row is the container runtime's forwarder for a port a container publishes.
    /// Stopping the container is offered instead of killing the forwarder.
    case stopContainer(id: String, name: String)
    /// A Docker/OrbStack/Colima helper with no matching container. Never killable.
    case managedByContainerRuntime
    /// A macOS system service that launchd restarts right away. `label` is shown
    /// instead of Kill and `hint` explains how to free the port.
    case systemService(label: String, hint: String)
    /// Another user's process, such as a server started with sudo. This app has no admin
    /// rights, so it only says how to stop it.
    case otherUser(String)
    /// pid 0 or 1 (kernel, launchd) or this app itself. Never killable.
    case protected
}

/// Links listening ports to Docker containers and decides which action the UI offers.
public enum PortContainerMatcher {
    /// Ports AirPlay Receiver (served by ControlCenter) listens on.
    static let airPlayReceiverPorts: Set<UInt16> = [5000, 7000]

    /// The first container that still owns its published ports (running,
    /// restarting or paused) and publishes `port` over TCP on the host.
    public static func container(publishing port: UInt16, in containers: [DockerContainer]) -> DockerContainer? {
        containers.first { $0.isUp && $0.publishedPorts.contains(port) }
    }

    /// Only a container runtime's forwarder stands in for a container. A native
    /// process can listen on the same port number on another address (Homebrew
    /// Postgres on 127.0.0.1:5432 next to a compose db on *:5432), and it keeps Kill.
    public static func action(
        for port: ListeningPort,
        containers: [DockerContainer],
        ownPID: Int32 = getpid()
    ) -> PortAction {
        if port.pid <= 1 || port.pid == ownPID {
            return .protected
        }
        switch KillPolicy.classify(processName: port.processName, commandLine: port.commandLine) {
        case .managedByContainerRuntime:
            if let container = container(publishing: port.port, in: containers) {
                return .stopContainer(id: container.id, name: container.displayName)
            }
            return .managedByContainerRuntime
        case .systemService:
            return systemServiceAction(processName: port.processName, port: port.port)
        case .killable where port.isOtherUsers:
            return .otherUser(port.user ?? "another user")
        case .killable:
            // When the owner cannot be told apart from a runtime forwarder (no command
            // line, or a bare ssh that Lima/Colima may use for forwarding), a container
            // publishing the same port wins and the safe action is offered.
            if isAmbiguousForwarder(port), let container = container(publishing: port.port, in: containers) {
                return .stopContainer(id: container.id, name: container.displayName)
            }
            return .kill
        }
    }

    /// True for listeners that could be a VM's port forwarder: no command line at all,
    /// or an ssh process (older Lima/Colima forward ports with `ssh -L`).
    static func isAmbiguousForwarder(_ port: ListeningPort) -> Bool {
        guard let commandLine = port.commandLine?.trimmingCharacters(in: .whitespaces), !commandLine.isEmpty else {
            return true
        }
        let name = port.processName.lowercased()
        let executable = (commandLine.split(separator: " ", maxSplits: 1).first.map(String.init) ?? "") as NSString
        return name == "ssh" || executable.lastPathComponent.lowercased() == "ssh"
    }

    static func systemServiceAction(processName: String, port: UInt16) -> PortAction {
        if processName == "ControlCenter", airPlayReceiverPorts.contains(port) {
            return .systemService(
                label: "AirPlay Receiver",
                hint: "macOS AirPlay Receiver listens here. Turn it off in System Settings > General > AirDrop & Handoff to free the port."
            )
        }
        return .systemService(
            label: "System",
            hint: "A macOS system service. launchd starts it again right away if it is killed."
        )
    }
}
