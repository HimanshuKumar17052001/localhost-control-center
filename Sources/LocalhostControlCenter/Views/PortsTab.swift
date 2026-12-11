import Darwin
import LCCCore
import SwiftUI

/// Listening ports with the owning process and a kill (or container stop) action.
struct PortsTab: View {
    @ObservedObject var ports: PortsStore
    @ObservedObject var containers: ContainersStore

    var body: some View {
        VStack(spacing: 6) {
            if let message = ports.actionMessage {
                Banner(text: message, color: NotchStyle.warning) { ports.actionMessage = nil }
            }
            if let message = containers.actionMessage {
                Banner(text: message) { containers.actionMessage = nil }
            }
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        if let error = ports.lastError, ports.ports.isEmpty {
            EmptyStateView(
                symbol: "exclamationmark.triangle",
                title: "Could not list ports",
                message: error
            ) {
                Button("Retry") { Task { await ports.refresh() } }
                    .buttonStyle(PillButtonStyle())
            }
        } else if !ports.hasLoaded {
            EmptyStateView(symbol: "network", title: "Scanning…", message: "Looking for TCP ports in the LISTEN state.")
        } else if ports.ports.isEmpty {
            EmptyStateView(
                symbol: "network.slash",
                title: "Nothing is listening",
                message: "No process has a TCP port open in the LISTEN state."
            )
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(ports.ports) { port in
                        PortRow(
                            port: port,
                            action: PortContainerMatcher.action(for: port, containers: containers.containers, ownPID: ownPID),
                            isKilling: ports.killingIDs.contains(port.id),
                            needsForce: ports.stubbornPIDs.contains(port.pid),
                            busyContainerIDs: containers.busyIDs,
                            onKill: { force in ports.kill(port, force: force) },
                            onStopContainer: { id in containers.stopContainer(id: id) }
                        )
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private var ownPID: Int32 { getpid() }
}

private struct PortRow: View {
    let port: ListeningPort
    let action: PortAction
    let isKilling: Bool
    let needsForce: Bool
    let busyContainerIDs: Set<String>
    let onKill: (Bool) -> Void
    let onStopContainer: (String) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(":\(String(port.port))")
                .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundColor(NotchStyle.primaryText)
                .frame(width: 58, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(port.processName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(NotchStyle.primaryText)
                        .lineLimit(1)
                    Text("pid \(String(port.pid))")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(NotchStyle.tertiaryText)
                    if port.isExposedToNetwork {
                        Badge(text: "LAN")
                            .help("Bound to all interfaces (\(port.addresses.joined(separator: ", "))): reachable from other machines on the network")
                    }
                }
                HStack(spacing: 6) {
                    // On the second line the container name has room next to the
                    // forwarder's command line, which truncates first.
                    if case .stopContainer(_, let name) = action {
                        Label(name, systemImage: "shippingbox")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(NotchStyle.info)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                    Text(commandLine)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(NotchStyle.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(port.commandLine ?? port.processName)
                }
            }

            Spacer(minLength: 6)
            actionView
        }
        .notchRow()
    }

    private var commandLine: String {
        guard let commandLine = port.commandLine, !commandLine.isEmpty else {
            return port.addresses.joined(separator: " ")
        }
        return Formatting.truncateMiddle(Formatting.shortenPath(commandLine), maxLength: 160)
    }

    @ViewBuilder
    private var actionView: some View {
        switch action {
        case .kill:
            if isKilling {
                ProgressView().controlSize(.small).frame(width: 60)
            } else if needsForce {
                Button("Force Kill") { onKill(true) }
                    .buttonStyle(PillButtonStyle(tint: NotchStyle.failure))
                    .help("Send SIGKILL to pid \(String(port.pid))")
            } else {
                Button("Kill") { onKill(false) }
                    .buttonStyle(PillButtonStyle(tint: NotchStyle.failure))
                    .help("Send SIGTERM to pid \(String(port.pid))")
            }
        case .stopContainer(let id, let name):
            if busyContainerIDs.contains(id) {
                ProgressView().controlSize(.small).frame(width: 60)
            } else {
                Button("Stop Container") { onStopContainer(id) }
                    .buttonStyle(PillButtonStyle(tint: NotchStyle.warning))
                    .help("docker stop \(name)")
            }
        case .managedByContainerRuntime:
            Text("Managed by Docker")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(NotchStyle.tertiaryText)
                .help("This port is forwarded by the container runtime. Killing it would break every container.")
        case .systemService(let label, let hint):
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(NotchStyle.tertiaryText)
                .lineLimit(1)
                .help(hint)
        case .protected:
            Text("System")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(NotchStyle.tertiaryText)
        }
    }
}
