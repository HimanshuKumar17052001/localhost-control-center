import LCCCore
import SwiftUI

/// Docker/OrbStack containers with status, CPU, memory and restart controls.
struct ContainersTab: View {
    @ObservedObject var containers: ContainersStore

    var body: some View {
        VStack(spacing: 6) {
            if let message = containers.actionMessage {
                Banner(text: message) { containers.actionMessage = nil }
            }
            content
        }
        .onAppear { containers.acknowledgeAlerts() }
    }

    @ViewBuilder
    private var content: some View {
        switch containers.connection {
        case .searching:
            EmptyStateView(symbol: "shippingbox", title: "Looking for Docker…", message: "Checking the Docker, OrbStack, Colima and Rancher Desktop sockets.")
        case .notFound(let tried):
            ConnectionProblemView(
                title: "Docker not running or socket not found",
                message: "Start Docker Desktop, OrbStack or Colima, or set a custom socket path.",
                paths: tried
            )
        case .error(let message, let path):
            ConnectionProblemView(
                title: "Docker not running or socket not reachable",
                message: message,
                paths: [path]
            )
        case .connected:
            if containers.containers.isEmpty {
                EmptyStateView(symbol: "shippingbox", title: "No containers", message: "Docker is running but has no containers.")
            } else {
                NotchList {
                    ForEach(containers.containers) { container in
                        ContainerRow(
                            container: container,
                            usage: containers.usage[container.id],
                            isBusy: containers.busyIDs.contains(container.id),
                            onRestart: { containers.restart(container) },
                            onStart: { containers.start(container) }
                        )
                    }
                }
            }
        }
    }
}

/// Docker could not be reached: what to do, every socket path that was tried
/// and the command for a custom socket path.
private struct ConnectionProblemView: View {
    let title: String
    let message: String
    let paths: [String]

    var body: some View {
        EmptyStateView(symbol: "shippingbox", title: title, message: message, symbolColor: NotchStyle.warning) {
            VStack(alignment: .leading, spacing: 2) {
                caption("Sockets tried")
                ForEach(paths, id: \.self) { path in
                    Text(Formatting.shortenPath(path))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(NotchStyle.tertiaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                caption("Custom socket")
                    .padding(.top, 6)
                Text("defaults write dev.localhostcontrolcenter.app dockerSocketPath /path/to/docker.sock")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(NotchStyle.secondaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: 420, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: NotchStyle.cardCornerRadius, style: .continuous)
                    .fill(NotchStyle.rowBackground)
            )
            .padding(.top, 4)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundColor(NotchStyle.tertiaryText)
            .padding(.bottom, 1)
    }
}

private struct ContainerRow: View {
    let container: DockerContainer
    let usage: ContainerResourceUsage?
    let isBusy: Bool
    let onRestart: () -> Void
    let onStart: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(NotchStyle.color(for: container.statusLevel))
                .frame(width: 7, height: 7)
                .help(container.status)

            // Each line has its own trailing value, so the stopped status only
            // competes with the name line and gives way to the name, and the
            // image line keeps its full width.
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(container.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(NotchStyle.primaryText)
                        .lineLimit(1)
                        .layoutPriority(2)
                    if let compose = container.composeLabel {
                        Text(compose)
                            .font(.system(size: 10))
                            .foregroundColor(NotchStyle.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if container.state == .running {
                        usageText(Formatting.formatPercent(usage?.cpuPercent), color: NotchStyle.primaryText)
                    } else {
                        Text(container.status)
                            .font(.system(size: 10))
                            .foregroundColor(NotchStyle.tertiaryText)
                            .lineLimit(1)
                            .layoutPriority(1)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Group {
                        Text(container.image)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let ports = container.publishedPortsLabel {
                            Text(ports)
                                .foregroundColor(NotchStyle.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(NotchStyle.tertiaryText)
                    .help(container.status)
                    Spacer(minLength: 6)
                    if container.state == .running {
                        usageText(
                            Formatting.formatMemory(used: usage?.memoryUsed, limit: usage?.memoryLimit),
                            color: NotchStyle.tertiaryText
                        )
                    }
                }
            }

            actions
        }
        .notchRow()
    }

    /// CPU or memory, right-aligned at the end of its line.
    private func usageText(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundColor(color)
            .lineLimit(1)
            .layoutPriority(1)
            .help("CPU and memory (used / limit)")
    }

    @ViewBuilder
    private var actions: some View {
        if isBusy {
            ProgressView().controlSize(.small).frame(width: 56)
        } else if container.canStart {
            Button("Start", action: onStart)
                .buttonStyle(PillButtonStyle(tint: NotchStyle.success))
        } else {
            Button("Restart", action: onRestart)
                .buttonStyle(PillButtonStyle())
                .help("docker restart \(container.displayName)")
        }
    }
}
