import LCCCore
import SwiftUI

/// Docker/OrbStack containers with status, CPU, memory, restart and mute.
struct ContainersSection: View {
    @ObservedObject var containers: ContainersStore

    /// "0/1": running of all, the same reading as the collapsed notch.
    private var count: String? { containers.countsLabel }

    var body: some View {
        PanelSection(title: "Containers", count: count) {
            VStack(spacing: 0) {
                if let message = containers.actionMessage {
                    Banner(text: message) { containers.actionMessage = nil }
                }
                content
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch containers.connection {
        case .searching:
            CompactNote(symbol: "shippingbox", text: "Looking for Docker…")
        case .notFound(let tried):
            ConnectionProblem(text: "Docker is not running", detail: "Start Docker Desktop, OrbStack or Colima", paths: tried)
        case .error(let message, let path):
            ConnectionProblem(text: "Docker socket not reachable", detail: message, paths: [path])
        case .connected:
            if containers.containers.isEmpty {
                CompactNote(symbol: "shippingbox", text: "No containers")
            } else {
                ForEach(containers.containers) { container in
                    ContainerRow(
                        container: container,
                        level: containers.statusLevel(of: container),
                        usage: containers.usage[container.id],
                        exit: containers.exits[container.id],
                        isBusy: containers.busyIDs.contains(container.id),
                        isMuted: containers.acknowledgedIDs.contains(container.id),
                        canMute: containers.canAcknowledge(container),
                        onRestart: { containers.restart(container) },
                        onStart: { containers.start(container) },
                        onMute: { containers.acknowledge(ids: [container.id]) }
                    )
                }
            }
        }
    }
}

/// Docker could not be reached: one row, with the socket paths behind Details.
private struct ConnectionProblem: View {
    let text: String
    let detail: String
    let paths: [String]
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CompactNote(symbol: "shippingbox", text: text, detail: detail, tint: NotchStyle.warning) {
                Button(showsDetails ? "Hide" : "Details") {
                    withAnimation(.easeOut(duration: 0.18)) { showsDetails.toggle() }
                }
                .buttonStyle(QuietButtonStyle())
            }
            if showsDetails {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(paths, id: \.self) { path in
                        Text(Formatting.shortenPath(path)).lineLimit(1).truncationMode(.middle)
                    }
                    Text("defaults write dev.localhostcontrolcenter.app dockerSocketPath /path/to/docker.sock")
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                }
                .font(PanelFont.detailCode)
                .foregroundColor(NotchStyle.secondaryText)
                .padding(.horizontal, 32)
                .padding(.bottom, 6)
                .reportsRowFrame()
            }
        }
    }
}

private struct ContainerRow: View {
    let container: DockerContainer
    let level: ContainerStatusLevel
    let usage: ContainerResourceUsage?
    /// Why it last stopped, when Docker has told us.
    let exit: ContainerExit?
    let isBusy: Bool
    let isMuted: Bool
    let canMute: Bool
    let onRestart: () -> Void
    let onStart: () -> Void
    let onMute: () -> Void
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared

    /// Hovered, or focused from the keyboard: the row shows its actions.
    private var revealed: Bool { isHovered || keyboard.reveals(focus) }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(NotchStyle.color(for: level))
                .frame(width: 8, height: 8)
                .frame(width: 16)
                .help(container.status)
                .accessibilityLabel(container.status)

            RowText {
                Text(container.displayName).font(PanelFont.titleBold).foregroundColor(NotchStyle.primaryText).layoutPriority(1)
                if isMuted {
                    Image(systemName: "bell.slash.fill")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(NotchStyle.secondaryText)
                        .help("Alerts muted until it has been healthy for 10 minutes")
                }
                if let compose = container.composeLabel {
                    Text(compose).font(PanelFont.title).foregroundColor(NotchStyle.secondaryText)
                }
            } detail: {
                if container.state == .running {
                    Text(container.image).font(PanelFont.detailCode).truncationMode(.middle)
                } else {
                    Text(stoppedDetail).truncationMode(.tail)
                }
                if let ports = container.publishedPortsLabel {
                    Text(ports).font(PanelFont.detailCode)
                }
            }
            .help("\(container.image) · \(container.status)")

            Spacer(minLength: 4)

            if container.state == .running {
                // Only measured values: CPU needs two samples, so it appears a poll
                // after the panel opens instead of showing a dash.
                VStack(alignment: .trailing, spacing: 0) {
                    if let cpu = usage?.cpuPercent, cpu.isFinite {
                        Text(Formatting.formatPercent(cpu)).font(PanelFont.number).foregroundColor(NotchStyle.primaryText)
                    }
                    if let used = usage?.memoryUsed {
                        Text(Formatting.formatMemory(used: used, limit: usage?.memoryLimit)).font(PanelFont.detail).foregroundColor(NotchStyle.secondaryText)
                    }
                }
                .lineLimit(1)
                .help("CPU and memory (used / limit)")
            }
            actions
        }
        .panelRow(hovered: revealed)
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([container.displayName, container.composeLabel, container.status, isMuted ? "alerts muted" : nil]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(accessibilityDetail)
        .rowCommands(container.displayName, commands)
    }

    private var commands: [RowCommand] {
        guard !isBusy else { return [] }
        var list: [RowCommand] = []
        if canMute { list.append(RowCommand(title: "Mute alerts", action: onMute)) }
        list.append(container.canStart ? RowCommand(title: "Start container", risky: true, action: onStart)
                                       : RowCommand(title: "Restart container", risky: true, action: onRestart))
        return list
    }

    private var accessibilityDetail: String {
        var parts = [container.state == .running ? container.image : stoppedDetail]
        if container.state == .running {
            if let cpu = usage?.cpuPercent, cpu.isFinite { parts.append("CPU \(Formatting.formatPercent(cpu))") }
            if let used = usage?.memoryUsed { parts.append("memory \(Formatting.formatMemory(used: used, limit: usage?.memoryLimit))") }
        }
        if let ports = container.publishedPortsLabel { parts.append(ports) }
        if isBusy { parts.append("working") }
        return parts.joined(separator: ", ")
    }

    /// "Out of memory (reported by Docker), 5 minutes ago" once Docker has said why;
    /// "Restarted 4 times. Last exit 137: ..." for a restart loop; else Docker's status.
    private var stoppedDetail: String {
        guard let exit else { return container.status }
        if container.state == .restarting {
            let last = ExitReason.lastExit(exitCode: exit.exitCode, oomKilled: exit.oomKilled)
            let count = exit.restartCount ?? 0
            let head = count >= FlashAlertFactory.restartLoopCount ? "Restarted \(count) times" : "Restarting"
            return [head, last].compactMap { $0 }.joined(separator: ". ")
        }
        guard let summary = exit.summary else { return container.status }
        return [summary, container.statusAge].compactMap { $0 }.joined(separator: ", ")
    }

    @ViewBuilder
    private var actions: some View {
        if isBusy {
            ProgressView().controlSize(.small).frame(width: 20)
        } else {
            if canMute {
                RowAction(symbol: "bell.slash", label: "Mute", help: "No more alerts for \(container.displayName) until it recovers", rowHovered: revealed, action: onMute)
                    .focused($focus, equals: .action(0))
            }
            if container.canStart {
                RowAction(symbol: "play.fill", label: "Start", tint: NotchStyle.success, help: "docker start \(container.displayName)", rowHovered: revealed, action: onStart)
                    .focused($focus, equals: .action(1))
            } else {
                RowAction(symbol: "arrow.clockwise", label: "Restart", help: "docker restart \(container.displayName)", rowHovered: revealed, action: onRestart)
                    .focused($focus, equals: .action(1))
            }
        }
    }
}
