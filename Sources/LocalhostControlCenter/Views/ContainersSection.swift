import LCCCore
import SwiftUI

/// Docker/OrbStack containers with status, CPU, memory, restart and mute.
struct ContainersSection: View {
    @ObservedObject var containers: ContainersStore

    /// "0/1": running of all, the same reading as the collapsed notch.
    private var count: String? { containers.countsLabel }

    var body: some View {
        PanelSection(tab: .containers, title: "Containers", count: count) {
            VStack(spacing: 0) {
                if !containers.actionMessageFromPorts, let message = containers.actionMessage {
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
                        onStop: { containers.stop(container) },
                        onMute: { containers.acknowledge(ids: [container.id]) },
                        appName: containers.dockerApp?.name,
                        onOpenApp: containers.dockerApp == nil ? nil : { containers.openDockerApp() },
                        loadInfo: { await containers.info(for: container) }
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
    let onStop: () -> Void
    let onMute: () -> Void
    /// Docker Desktop, OrbStack or Rancher Desktop; nil when no app runs the engine.
    let appName: String?
    let onOpenApp: (() -> Void)?
    let loadInfo: () async -> ContainerInfo?
    @State private var isHovered = false
    @State private var showsInfo = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared

    /// Hovered, or focused from the keyboard: the row shows its actions.
    private var revealed: Bool { isHovered || keyboard.reveals(focus) }

    var body: some View {
        VStack(spacing: 0) {
            row
            if showsInfo {
                ContainerInfoView(container: container, usage: usage, appName: appName, load: loadInfo, onOpenApp: onOpenApp)
                    .transition(.opacity)
            }
        }
    }

    private var row: some View {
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
        .panelRow(hovered: revealed || showsInfo)
        .onHover { isHovered = $0 }
        // A click on the row, outside its buttons, opens the app that runs Docker.
        .contentShape(Rectangle())
        .onTapGesture { onOpenApp?() }
        .help(appName.map { "Click to open \($0)" } ?? "")
        .rowFocus($focus)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([container.displayName, container.composeLabel, container.status, isMuted ? "alerts muted" : nil]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(accessibilityDetail)
        .rowCommands(container.displayName, commands)
    }

    private var commands: [RowCommand] {
        var list = [RowCommand(title: showsInfo ? "Hide details" : "Show details") { toggleInfo() }]
        if let appName, let onOpenApp { list.append(RowCommand(title: "Open in \(appName)", action: onOpenApp)) }
        guard !isBusy else { return list }
        if canMute { list.append(RowCommand(title: "Mute alerts", action: onMute)) }
        if container.state == .running { list.append(RowCommand(title: "Stop container", risky: true, action: onStop)) }
        list.append(container.canStart ? RowCommand(title: "Start container", risky: true, action: onStart)
                                       : RowCommand(title: "Restart container", risky: true, action: onRestart))
        return list
    }

    private func toggleInfo() {
        withAnimation(.easeOut(duration: 0.18)) { showsInfo.toggle() }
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
        RowAction(symbol: showsInfo ? "info.circle.fill" : "info.circle", label: "Details",
                  help: showsInfo ? "Hide the details" : "CPU, memory, network, disk, processes and restarts",
                  rowHovered: revealed, action: toggleInfo)
            .focused($focus, equals: .action(3))
        if isBusy {
            ProgressView().controlSize(.small).frame(width: 20)
        } else {
            if canMute {
                RowAction(symbol: "bell.slash", label: "Mute", help: "No more alerts for \(container.displayName) until it recovers", rowHovered: revealed, action: onMute)
                    .focused($focus, equals: .action(0))
            }
            if container.state == .running {
                RowAction(symbol: "stop.fill", label: "Stop", help: "docker stop \(container.displayName)", rowHovered: revealed, action: onStop)
                    .focused($focus, equals: .action(2))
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

/// The (i) details of a container, under its row: what `docker stats` and
/// `docker inspect` would show, refreshed every 5 seconds while open.
private struct ContainerInfoView: View {
    let container: DockerContainer
    let usage: ContainerResourceUsage?
    let appName: String?
    let load: () async -> ContainerInfo?
    let onOpenApp: (() -> Void)?
    @State private var info: ContainerInfo?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let info {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
                    ForEach(lines(info), id: \.label) { line in
                        GridRow {
                            Text(line.label).foregroundColor(NotchStyle.secondaryText)
                            Text(line.value)
                                .font(line.code ? PanelFont.detailCode : PanelFont.detail)
                                .foregroundColor(NotchStyle.primaryText)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                    }
                }
            } else if failed {
                Text("Docker did not answer.").foregroundColor(NotchStyle.secondaryText)
            } else {
                ProgressView().controlSize(.small)
            }
            if let appName, let onOpenApp {
                Button("Open in \(appName)", action: onOpenApp).buttonStyle(QuietButtonStyle())
            }
        }
        .font(PanelFont.detail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 32)
        .padding(.trailing, 8)
        .padding(.vertical, 4)
        .reportsRowFrame()
        .task(id: container.id) {
            while !Task.isCancelled {
                if let next = await load() {
                    if next != info { info = next }
                    failed = false
                } else if info == nil {
                    failed = true
                }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private struct Line {
        let label: String
        let value: String
        var code = false
    }

    private func lines(_ info: ContainerInfo) -> [Line] {
        let details = info.details
        let now = Date()
        var lines = [Line(label: "State", value: state(details, now: now))]
        if let image = details.image { lines.append(Line(label: "Image", value: image, code: true)) }
        if let command = details.command { lines.append(Line(label: "Command", value: command, code: true)) }
        if container.state == .running {
            if let cpu = usage?.cpuPercent, cpu.isFinite { lines.append(Line(label: "CPU", value: Formatting.formatPercent(cpu))) }
            if let used = usage?.memoryUsed { lines.append(Line(label: "Memory", value: Formatting.formatMemory(used: used, limit: usage?.memoryLimit))) }
            if let network = info.network {
                lines.append(Line(label: "Network", value: "\(bytes(network.received)) in · \(bytes(network.sent)) out"))
            }
            if let disk = info.disk {
                lines.append(Line(label: "Disk", value: "\(bytes(disk.read)) read · \(bytes(disk.written)) written"))
            }
            if let processes = info.processes { lines.append(Line(label: "Processes", value: "\(processes)")) }
        }
        if let ports = container.publishedPortsLabel { lines.append(Line(label: "Ports", value: ports, code: true)) }
        let restarts = details.restartCount ?? 0
        let policy = details.restartPolicy.map { " (policy \($0))" } ?? ""
        if restarts > 0 || !policy.isEmpty { lines.append(Line(label: "Restarts", value: "\(restarts)\(policy)")) }
        if let created = details.created { lines.append(Line(label: "Created", value: Formatting.formatRelativeTime(created, now: now))) }
        lines.append(Line(label: "ID", value: container.shortID, code: true))
        return lines
    }

    /// "Running, healthy, up 2 hours", "Exited 137 (out of memory), 5 min ago", "Created, never started".
    private func state(_ details: ContainerDetails, now: Date) -> String {
        var parts = [(details.state ?? container.state.rawValue).capitalized]
        // Docker keeps the last health result after a stop; it only means something while running.
        if container.state == .running, let health = details.health { parts.append(health) }
        if container.state == .running, let started = details.startedAt {
            parts.append("up \(Formatting.formatAge(now.timeIntervalSince(started)))")
        } else if let finished = details.finishedAt {
            if let reason = ExitReason.summary(exitCode: details.exitCode, oomKilled: details.oomKilled) { parts.append(reason) }
            parts.append("\(Formatting.formatAge(now.timeIntervalSince(finished))) ago")
        } else if details.startedAt == nil {
            parts.append("never started")
        }
        return parts.joined(separator: ", ")
    }

    private func bytes(_ count: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: count), countStyle: .file)
    }
}
