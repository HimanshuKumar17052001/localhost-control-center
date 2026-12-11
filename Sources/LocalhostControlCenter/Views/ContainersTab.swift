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
                ScrollView {
                    LazyVStack(spacing: 6) {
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
                .scrollIndicators(.hidden)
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

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(container.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(NotchStyle.primaryText)
                        .lineLimit(1)
                    if let compose = container.composeLabel {
                        Text(compose)
                            .font(.system(size: 10))
                            .foregroundColor(NotchStyle.secondaryText)
                            .lineLimit(1)
                    }
                }
                HStack(spacing: 6) {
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
            }

            Spacer(minLength: 6)

            if container.state == .running {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Formatting.formatPercent(usage?.cpuPercent))
                        .foregroundColor(NotchStyle.primaryText)
                    Text(Formatting.formatMemory(used: usage?.memoryUsed, limit: usage?.memoryLimit))
                        .foregroundColor(NotchStyle.tertiaryText)
                }
                .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .help("CPU and memory (used / limit)")
            } else {
                Text(container.status)
                    .font(.system(size: 10))
                    .foregroundColor(NotchStyle.tertiaryText)
                    .lineLimit(1)
                    .frame(maxWidth: 120, alignment: .trailing)
            }

            actions
        }
        .notchRow()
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
