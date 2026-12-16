import Darwin
import LCCCore
import SwiftUI

/// Tunnels, your ports, macOS system ports grouped in one row, and recently freed ports.
struct PortsSection: View {
    @ObservedObject var ports: PortsStore
    @ObservedObject var containers: ContainersStore

    private struct Entry: Identifiable {
        let port: ListeningPort
        let action: PortAction
        var id: String { port.id }

        var isSystem: Bool {
            switch action {
            case .systemService, .protected: return true
            default: return false
            }
        }

        var isAirPlay: Bool {
            if case .systemService(let label, _) = action { return label == "AirPlay Receiver" }
            return false
        }
    }

    var body: some View {
        let entries = ports.plainPorts.map { port in
            Entry(port: port, action: PortContainerMatcher.action(for: port, containers: containers.containers, ownPID: getpid()))
        }
        // Dev servers whose terminal is gone get their own group, one row per server.
        let leftEntries = entries.filter { !$0.isSystem && $0.action == .kill && $0.port.stopTarget != nil && ports.leftRunning[$0.port.pid] != nil }
        let leftPIDs = Set(leftEntries.map(\.port.pid))
        let left = leftPIDs.compactMap { pid -> (server: LeftRunningServer, ports: [ListeningPort])? in
            guard let server = ports.leftRunning[pid] else { return nil }
            return (server, leftEntries.filter { $0.port.pid == pid }.map(\.port).sorted { $0.port < $1.port })
        }.sorted { $0.ports.first?.port ?? 0 < $1.ports.first?.port ?? 0 }
        let own = entries.filter { !$0.isSystem && !leftPIDs.contains($0.port.pid) }
        let system = entries.filter(\.isSystem)

        PanelSection(tab: .ports, title: "Ports", count: (ports.hasLoaded ? ports.ports.count : ports.lastKnownCount).map(String.init)) {
            VStack(spacing: 0) {
                if let message = ports.actionMessage {
                    Banner(text: message, color: NotchStyle.warning) { ports.actionMessage = nil }
                }
                if containers.actionMessageFromPorts, let message = containers.actionMessage {
                    Banner(text: message) { containers.actionMessage = nil }
                }
                if let error = ports.lastError {
                    CompactNote(symbol: "exclamationmark.triangle", text: ports.ports.isEmpty ? "Could not list ports" : "Showing last known ports", detail: error, tint: NotchStyle.warning)
                } else if !ports.hasLoaded {
                    CompactNote(symbol: "network", text: "Scanning…")
                } else if entries.isEmpty && ports.tunnels.isEmpty {
                    CompactNote(symbol: "network.slash", text: "Nothing is listening")
                }
                ForEach(ports.stoppedTunnels) { stopped in
                    StoppedTunnelRow(stopped: stopped, onRestart: { ports.restart(stopped) }, onDismiss: { ports.dismiss(stopped) })
                }
                ForEach(ports.tunnels) { tunnel in
                    let listeners = ports.ports.filter { $0.pid == tunnel.pid }
                    let stubborn = listeners.first(where: ports.needsForce)
                    let port = stubborn ?? listeners.first { $0.port == tunnel.ports.first }
                    let canStop = port.map {
                        $0.stopTarget != nil && PortContainerMatcher.action(for: $0, containers: containers.containers) == .kill
                    } ?? false
                    TunnelRow(tunnel: tunnel, canStop: canStop, isStopping: ports.stoppingPIDs.contains(tunnel.pid),
                              needsForce: stubborn != nil) { force in
                        if let port { ports.kill(port, force: force, tunnelCommand: tunnel.commandLine) }
                    }
                }
                if !left.isEmpty {
                    Group_(
                        symbol: "moon.zzz",
                        title: "Left running · \(left.count)",
                        detail: "Servers whose terminal is gone",
                        help: "Dev servers still running after the terminal that started them closed",
                        accessibility: "Left running, \(left.count) \(left.count == 1 ? "server" : "servers")"
                    ) {
                        ForEach(left, id: \.server.pid) { item in
                            let stubborn = item.ports.first(where: ports.needsForce)
                            LeftRunningRow(
                                server: item.server,
                                ports: item.ports.map(\.port),
                                isKilling: ports.stoppingPIDs.contains(item.server.pid),
                                needsForce: stubborn != nil,
                                onStop: { force in ports.kill(stubborn ?? item.ports[0], force: force) },
                                onKeep: { ports.keep(item.server) }
                            )
                        }
                    }
                }
                let actions = Dictionary(own.map { ($0.port.id, $0.action) }, uniquingKeysWith: { first, _ in first })
                ForEach(PortListing.items(own.map(\.port))) { item in
                    switch item {
                    case .single(let port):
                        row(Entry(port: port, action: actions[port.id] ?? .kill))
                    case .group(let name, let members):
                        Group_(
                            symbol: "square.stack.3d.up",
                            title: "\(name) · \(members.count) ports",
                            detail: members.map { ":\($0.port)" }.joined(separator: " "),
                            help: "\(members.count) ports owned by \(name), \(Set(members.map(\.pid)).count) processes",
                            badge: members.contains(where: \.isExposedToNetwork) ? "LAN" : nil
                        ) {
                            ForEach(members) { port in
                                row(Entry(port: port, action: actions[port.id] ?? .kill), inGroup: true)
                            }
                        }
                    }
                }
                if !system.isEmpty {
                    Group_(
                        symbol: "gearshape",
                        title: "System · \(system.count) \(system.count == 1 ? "port" : "ports")",
                        detail: systemSummary(system),
                        help: "macOS services. launchd starts them again if they are killed.",
                        reveal: ports.revealSystemGroup
                    ) {
                        // AirPlay Receiver's ports are one row with the way to free them.
                        let airPlay = Array(Set(system.filter(\.isAirPlay).map(\.port.port))).sorted()
                        if !airPlay.isEmpty {
                            AirPlayRow(ports: airPlay) { SystemSettings.openAirPlayReceiver() }
                        }
                        ForEach(system.filter { !$0.isAirPlay }) { entry in row(entry) }
                    }
                }
                let freed = ports.recentlyFreed
                if !freed.isEmpty {
                    Group_(
                        symbol: "clock.arrow.circlepath",
                        title: "Recently freed · \(freed.count)",
                        detail: freed.first.map { "last: :\($0.port) \($0.holder.projectName ?? $0.holder.processName) · \(Formatting.formatRelativeTime($0.holder.lastSeen))" } ?? "",
                        help: "Who held a port before it was freed, for “address already in use”"
                    ) {
                        ForEach(freed, id: \.port) { entry in
                            FreedRow(port: entry.port, holder: entry.holder, label: ports.book.labels[entry.port])
                        }
                    }
                }
            }
        }
    }

    private func row(_ entry: Entry, inGroup: Bool = false) -> some View {
        PortRow(
            port: entry.port,
            label: ports.label(for: entry.port.port),
            inGroup: inGroup,
            action: entry.action,
            isKilling: ports.stoppingPIDs.contains(entry.port.pid),
            needsForce: ports.needsForce(entry.port),
            busyContainerIDs: containers.busyIDs,
            onKill: { force in ports.kill(entry.port, force: force) },
            onStopContainer: { id in containers.stopContainer(id: id, fromPorts: true) },
            onRename: { text in ports.setLabel(text, for: entry.port.port) }
        )
    }

    private func systemSummary(_ entries: [Entry]) -> String {
        let numbers = entries.map { ":\($0.port.port)" }.joined(separator: " ")
        var names: [String] = []
        for entry in entries {
            let name: String
            if case .systemService(let label, _) = entry.action, label != "System" { name = label } else { name = entry.port.processName }
            if !names.contains(name) { names.append(name) }
        }
        return "\(numbers) · \(names.joined(separator: ", "))"
    }
}

/// Every row in Ports starts its title after one 48pt column: the port number, or a
/// group's icon. Rows inside an open group start 8pt further in.
private enum PortColumn {
    static let width: CGFloat = 48
    static let inGroup: CGFloat = 8
}

/// A disclosure row with its children below when open.
private struct Group_<Children: View>: View {
    let symbol: String
    let title: String
    let detail: String
    let help: String
    var badge: String? = nil
    /// A change opens the group (a toast that points into it was clicked).
    var reveal: Int = 0
    /// VoiceOver's name for the group; "collapsed" or "expanded" is added.
    var accessibility: String? = nil
    @ViewBuilder var children: Children
    @State private var isOpen = false
    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { isOpen.toggle() }
            } label: {
                HStack(spacing: 8) {
                    RowIcon(symbol: symbol)
                        .frame(width: PortColumn.width, alignment: .leading)
                    RowText {
                        Text(title).font(PanelFont.title).foregroundColor(NotchStyle.primaryText)
                        if let badge {
                            Badge(text: badge, help: "At least one of these ports is reachable from other devices on your network")
                        }
                    } detail: {
                        Text(detail).font(PanelFont.detailCode).truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(PanelFont.glyph)
                        .foregroundColor(NotchStyle.secondaryText)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 24, height: 24)
                }
                .panelRow(hovered: isHovered)
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .help(help)
            .accessibilityLabel(accessibility.map { "\($0), \(isOpen ? "expanded" : "collapsed")" } ?? "\(title), \(detail)")
            if isOpen {
                children
            }
        }
        .onChange(of: reveal) { _ in isOpen = true }
    }
}

/// A dev server whose terminal is gone: its folder, what it runs and for how long, and
/// its ports at rest; Stop (SIGTERM) and Keep on hover. Force kill appears, and stays,
/// when it is still running 3 seconds after Stop.
private struct LeftRunningRow: View {
    let server: LeftRunningServer
    let ports: [UInt16]
    let isKilling: Bool
    let needsForce: Bool
    let onStop: (Bool) -> Void
    let onKeep: () -> Void
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared

    /// Hovered, or focused from the keyboard: the row shows its actions.
    private var revealed: Bool { isHovered || keyboard.reveals(focus) }

    var body: some View {
        HStack(spacing: 8) {
            RowText {
                Text(server.projectName).font(PanelFont.title).foregroundColor(NotchStyle.primaryText).truncationMode(.middle)
            } detail: {
                if needsForce {
                    Text("Still running after 3s").foregroundColor(NotchStyle.warning)
                } else {
                    Text("\(server.shortCommand), \(Formatting.formatAge(Date().timeIntervalSince(server.startedAt))), terminal is gone")
                        .truncationMode(.middle)
                }
            }
            .padding(.leading, PortColumn.width + 8 + PortColumn.inGroup)
            .help("\(Formatting.shortenPath(server.folder)) · pid \(server.pid)")
            Spacer(minLength: 4)
            if isKilling {
                Text("Stopping…").font(PanelFont.label).foregroundColor(NotchStyle.secondaryText)
            } else if needsForce {
                RowAction(symbol: "bolt.fill", label: "Force kill", tint: NotchStyle.failure, help: "Send SIGKILL to pid \(server.pid)", rowHovered: true) { onStop(true) }
                    .focused($focus, equals: .action(0))
            } else if revealed {
                RowAction(symbol: "stop.fill", label: "Stop", tint: NotchStyle.failure,
                          help: "Stop \(server.shortCommand). Sends a polite stop request.", rowHovered: true) { onStop(false) }
                    .accessibilityLabel("Stop \(server.shortCommand) in \(server.projectName), process \(server.pid)")
                    .focused($focus, equals: .action(0))
                IconButton(symbol: "eye.slash", help: "Keep. Do not list this server again", action: onKeep)
                    .focused($focus, equals: .action(1))
            } else {
                Text(ports.map { ":\(String($0))" }.joined(separator: " "))
                    .font(PanelFont.number)
                    .foregroundColor(NotchStyle.primaryText)
                    .lineLimit(1)
            }
        }
        .panelRow(hovered: revealed)
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(server.projectName), \(server.shortCommand), \(Formatting.formatAge(Date().timeIntervalSince(server.startedAt))), terminal is gone")
        .accessibilityValue(isKilling ? "Stopping" : needsForce ? "Still running after 3 seconds" : ports.map { "port \(String($0))" }.joined(separator: ", "))
        .rowCommands("\(server.projectName), \(server.shortCommand)", isKilling ? [] : needsForce
            ? [RowCommand(title: "Force kill with SIGKILL", risky: true) { onStop(true) }]
            : [RowCommand(title: "Stop with SIGTERM", risky: true) { onStop(false) },
               RowCommand(title: "Keep, do not list again", action: onKeep)])
    }
}

/// AirPlay Receiver's ports (5000, 7000) in one row: macOS holds them, not your app,
/// and System Settings is where they are freed.
private struct AirPlayRow: View {
    let ports: [UInt16]
    let onOpenSettings: () -> Void
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared

    private var portsText: String {
        let numbers = ports.map { String($0) }
        let list = numbers.count > 1 ? "\(numbers.dropLast().joined(separator: ", ")) and \(numbers.last ?? "")" : numbers.first ?? ""
        return "\(numbers.count > 1 ? "Ports" : "Port") \(list), used by macOS, not your app"
    }

    /// Hovered, or focused from the keyboard: the row shows its actions.
    private var revealed: Bool { isHovered || keyboard.reveals(focus) }

    var body: some View {
        HStack(spacing: 8) {
            RowIcon(symbol: "airplayvideo")
                .frame(width: PortColumn.width, alignment: .leading)
            RowText {
                Text("AirPlay Receiver").font(PanelFont.title).foregroundColor(NotchStyle.primaryText)
            } detail: {
                Text(portsText).truncationMode(.tail)
            }
            .padding(.leading, PortColumn.inGroup)
            Spacer(minLength: 4)
            RowAction(
                symbol: "gearshape", label: "Open Settings", tint: NotchStyle.info,
                help: "Turn off AirPlay Receiver in System Settings > General > AirDrop & Handoff to free the port",
                rowHovered: revealed, action: onOpenSettings
            )
            .focused($focus, equals: .action(0))
        }
        .panelRow(hovered: revealed)
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("AirPlay Receiver")
        .accessibilityValue(portsText)
        .rowCommands("AirPlay Receiver", [RowCommand(title: "Open Settings", action: onOpenSettings)])
    }
}

// MARK: - Port rows

private struct PortRow: View {
    let port: ListeningPort
    let label: String?
    var inGroup = false
    let action: PortAction
    let isKilling: Bool
    let needsForce: Bool
    let busyContainerIDs: Set<String>
    let onKill: (Bool) -> Void
    let onStopContainer: (String) -> Void
    let onRename: (String) -> Void
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared
    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool
    /// The command that stops another user's process was just copied.
    @State private var copied = false

    /// Hovered, or focused from the keyboard: the row shows its actions.
    private var revealed: Bool { isHovered || keyboard.reveals(focus) }

    var body: some View {
        HStack(spacing: 8) {
            Text(":\(String(port.port))")
                .font(PanelFont.number)
                .foregroundColor(NotchStyle.primaryText)
                .frame(width: PortColumn.width, alignment: .leading)

            RowText {
                if isEditing {
                    TextField("Name this port", text: $draft)
                        .textFieldStyle(.plain)
                        .font(PanelFont.title)
                        .focused($fieldFocused)
                        .onSubmit {
                            onRename(draft)
                            isEditing = false
                        }
                        .onExitCommand { isEditing = false }
                        .onAppear { fieldFocused = true }
                } else {
                    // Title: your name for the port, else the program (argv[0]), never
                    // lsof's file name when that is a version string.
                    if let label {
                        Text(label).font(PanelFont.titleBold).foregroundColor(NotchStyle.primaryText).layoutPriority(1)
                        Text(port.displayName).font(PanelFont.title).foregroundColor(NotchStyle.secondaryText)
                    } else {
                        Text(port.displayName).font(PanelFont.title).foregroundColor(NotchStyle.primaryText)
                    }
                    if port.isExposedToNetwork {
                        Badge(text: "LAN", help: "Reachable from other devices on your network: bound to all interfaces (\(port.addresses.joined(separator: ", ")))")
                    }
                }
            } detail: {
                if case .stopContainer(_, let name) = action {
                    Label(name, systemImage: "shippingbox")
                        .foregroundColor(NotchStyle.primaryText)
                        .layoutPriority(1)
                }
                if case .systemService(let label, _) = action, label != "System" {
                    Text(label).layoutPriority(1)
                }
                if case .otherUser(let user) = action {
                    Text("Run by \(user)").foregroundColor(NotchStyle.primaryText).layoutPriority(1)
                }
                Text(path)
                    .font(PanelFont.detailCode)
                    .truncationMode(.middle)
                    .help("pid \(port.pid) · \(port.processName) · \(Redactor.redact(port.commandLine ?? port.processName))")
            }
            .padding(.leading, inGroup ? PortColumn.inGroup : 0)

            Spacer(minLength: 4)
            if revealed && !isEditing {
                IconButton(symbol: "tag", help: label == nil ? "Name this port" : "Rename this port") {
                    draft = label ?? ""
                    isEditing = true
                }
                .focused($focus, equals: .action(0))
            }
            trailing
        }
        .panelRow(hovered: revealed)
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        // While renaming, the text field must stay reachable.
        .accessibilityElement(children: isEditing ? .contain : .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(accessibilityDetail)
        .rowCommands(accessibilityTitle, commands)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { copied = false }
        }
    }

    private var commands: [RowCommand] {
        guard !isEditing else { return [] }
        var list: [RowCommand] = []
        switch action {
        case .kill where port.stopTarget != nil && port.commandLine != nil && !isKilling:
            list.append(needsForce ? RowCommand(title: "Force kill with SIGKILL", risky: true) { onKill(true) }
                                   : RowCommand(title: "Kill with SIGTERM", risky: true) { onKill(false) })
        case .stopContainer(let id, let name) where !busyContainerIDs.contains(id):
            list.append(RowCommand(title: "Stop container \(name)", risky: true) { onStopContainer(id) })
        case .otherUser:
            list.append(RowCommand(title: "Copy \(stopCommand)", action: copyStop))
        default:
            break
        }
        list.append(RowCommand(title: label == nil ? "Name this port" : "Rename this port") {
            draft = label ?? ""
            isEditing = true
        })
        return list
    }

    private var stopCommand: String { "sudo kill \(port.pid)" }

    private func copyStop() {
        Clipboard.copy(stopCommand)
        copied = true
    }

    private var accessibilityTitle: String {
        var parts = ["Port \(String(port.port))"]
        if let label { parts.append(label) }
        parts.append(port.displayName)
        if port.isExposedToNetwork { parts.append("reachable from your network") }
        return parts.joined(separator: ", ")
    }

    private var accessibilityDetail: String {
        var parts: [String] = []
        switch action {
        case .kill:
            if port.stopTarget == nil || port.commandLine == nil {
                parts.append("could not verify a listener owned by you")
            } else if isKilling {
                parts.append("stopping")
            } else if needsForce {
                parts.append("still running after SIGTERM")
            }
        case .stopContainer(let id, let name):
            parts.append("container \(name)")
            if busyContainerIDs.contains(id) { parts.append("stopping") }
        case .managedByContainerRuntime:
            parts.append("forwarded by the container runtime")
        case .systemService(let label, let hint):
            parts.append(label == "System" ? hint : "\(label), \(hint)")
        case .otherUser(let user):
            parts.append("run by \(user), copy the command that stops it")
        case .protected:
            parts.append("part of macOS or this app")
        }
        parts.append(path)
        return parts.joined(separator: ", ")
    }

    /// Second line: what the program was started with (its arguments, after the
    /// version lsof saw), else its pid; the pid and addresses when ps could not read
    /// the command line. The path to the program is in the tooltip.
    private var path: String {
        guard let commandLine = port.commandLine, !commandLine.isEmpty else {
            return "pid \(port.pid) · \(port.addresses.joined(separator: " "))"
        }
        return port.rowDetail.map { Redactor.redact($0) } ?? "pid \(port.pid)"
    }

    @ViewBuilder
    private var trailing: some View {
        switch action {
        case .kill:
            if port.stopTarget == nil || port.commandLine == nil {
                RowStatusGlyph(symbol: "lock.fill", help: "Could not verify a listener owned by you")
            } else if isKilling {
                ProgressView().controlSize(.small).frame(width: 20)
            } else if needsForce {
                RowAction(symbol: "bolt.fill", label: "Force kill", tint: NotchStyle.failure, help: "Send SIGKILL to pid \(port.pid)", rowHovered: true) { onKill(true) }
                    .focused($focus, equals: .action(1))
            } else {
                RowAction(symbol: "xmark", label: "Kill", tint: NotchStyle.failure, help: "Send SIGTERM to pid \(port.pid)", rowHovered: revealed) { onKill(false) }
                    .focused($focus, equals: .action(1))
            }
        case .stopContainer(let id, let name):
            if busyContainerIDs.contains(id) {
                ProgressView().controlSize(.small).frame(width: 20)
            } else {
                RowAction(symbol: "stop.fill", label: "Stop container", tint: NotchStyle.warning, help: "docker stop \(name)", rowHovered: revealed) { onStopContainer(id) }
                    .focused($focus, equals: .action(1))
            }
        case .managedByContainerRuntime:
            RowStatusGlyph(symbol: "lock.fill", help: "Forwarded by the container runtime. Killing it would break every container.")
        case .systemService(_, let hint):
            RowStatusGlyph(symbol: "lock.fill", help: hint)
        case .otherUser(let user):
            if copied {
                Text("Copied").font(PanelFont.label).foregroundColor(NotchStyle.secondaryText)
            } else if revealed {
                RowAction(symbol: "doc.on.doc", label: "Copy sudo kill", tint: NotchStyle.info,
                          help: "\(user) runs it, and this app has no admin rights. Copies “\(stopCommand)” to run in your terminal.", rowHovered: true, action: copyStop)
                    .focused($focus, equals: .action(1))
            } else {
                RowStatusGlyph(symbol: "lock.fill", help: "Run by \(user)")
            }
        case .protected:
            RowStatusGlyph(symbol: "lock.fill", help: "Part of macOS or this app")
        }
    }
}

private struct FreedRow: View {
    let port: UInt16
    let holder: PortHolder
    let label: String?

    var body: some View {
        HStack(spacing: 8) {
            Text(":\(String(port))")
                .font(PanelFont.number)
                .foregroundColor(NotchStyle.secondaryText)
                .frame(width: PortColumn.width, alignment: .leading)
            RowText {
                Text(label ?? holder.processName).font(PanelFont.title).foregroundColor(NotchStyle.primaryText)
            } detail: {
                Text([holder.projectName, Formatting.formatRelativeTime(holder.lastSeen)].compactMap { $0 }.joined(separator: " · "))
            }
            .padding(.leading, PortColumn.inGroup)
            .help(holder.commandLine ?? holder.processName)
            Spacer(minLength: 4)
        }
        .panelRow(hovered: false)
    }
}

// MARK: - Tunnels

private struct TunnelRow: View {
    let tunnel: Tunnel
    let canStop: Bool
    let isStopping: Bool
    let needsForce: Bool
    let onStop: (Bool) -> Void
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared

    /// Hovered, or focused from the keyboard: the row shows its actions.
    private var revealed: Bool { isHovered || keyboard.reveals(focus) }

    var body: some View {
        HStack(spacing: 8) {
            Text(tunnel.ports.first.map { ":\(String($0))" } ?? "")
                .font(PanelFont.number)
                .foregroundColor(NotchStyle.primaryText)
                .frame(width: PortColumn.width, alignment: .leading)
            RowText {
                Image(systemName: tunnel.kind == .kubectlPortForward ? "steeringwheel" : "lock.shield")
                    .font(PanelFont.glyph)
                    .foregroundColor(NotchStyle.secondaryText)
                Text(tunnel.target).font(PanelFont.title).foregroundColor(NotchStyle.primaryText).truncationMode(.middle)
            } detail: {
                Text(TunnelRow.detail(tunnel))
            }
            .help(Redactor.redact(tunnel.commandLine))
            Spacer(minLength: 4)
            if !canStop {
                RowStatusGlyph(symbol: "lock.fill", help: "Could not verify a tunnel you can stop")
            } else if isStopping {
                ProgressView().controlSize(.small)
            } else if needsForce {
                RowAction(symbol: "bolt.fill", label: "Force kill", tint: NotchStyle.failure, help: "Send SIGKILL to pid \(tunnel.pid)", rowHovered: true) { onStop(true) }
                    .focused($focus, equals: .action(0))
            } else {
                RowAction(symbol: "xmark", label: "Stop", tint: NotchStyle.failure, help: "Send SIGTERM to pid \(tunnel.pid)", rowHovered: revealed) { onStop(false) }
                    .focused($focus, equals: .action(0))
            }
        }
        .panelRow(hovered: revealed)
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Port \(tunnel.ports.first.map { String($0) } ?? ""), tunnel to \(tunnel.target)")
        .accessibilityValue([TunnelRow.detail(tunnel), !canStop ? "could not verify a tunnel you can stop" : isStopping ? "stopping"
                             : needsForce ? "still running after SIGTERM" : nil].compactMap { $0 }.joined(separator: ", "))
        .rowCommands("Tunnel to \(tunnel.target)", !canStop || isStopping ? [] : needsForce
            ? [RowCommand(title: "Force kill with SIGKILL", risky: true) { onStop(true) }]
            : [RowCommand(title: "Stop with SIGTERM", risky: true) { onStop(false) }])
    }

    static func detail(_ tunnel: Tunnel) -> String {
        var parts = [tunnel.kindLabel]
        if tunnel.ports.count > 1 { parts.append(tunnel.portsLabel) }
        if let namespace = tunnel.namespace { parts.append("ns \(namespace)") }
        if let context = tunnel.context { parts.append(KubeProduction.shortName(context)) }
        return parts.joined(separator: " · ")
    }
}

private struct StoppedTunnelRow: View {
    let stopped: StoppedTunnel
    let onRestart: () -> Void
    let onDismiss: () -> Void
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared

    /// Hovered, or focused from the keyboard: the row shows its actions.
    private var revealed: Bool { isHovered || keyboard.reveals(focus) }

    var body: some View {
        HStack(spacing: 8) {
            Text(stopped.tunnel.ports.first.map { ":\(String($0))" } ?? "")
                .font(PanelFont.number)
                .foregroundColor(NotchStyle.secondaryText)
                .frame(width: PortColumn.width, alignment: .leading)
            RowText {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(PanelFont.glyph)
                    .foregroundColor(NotchStyle.warning)
                Text(stopped.tunnel.target).font(PanelFont.title).foregroundColor(NotchStyle.primaryText).truncationMode(.middle)
            } detail: {
                Text("\(stopped.tunnel.kindLabel) stopped \(Formatting.formatRelativeTime(stopped.stoppedAt))")
                    .foregroundColor(NotchStyle.warning)
            }
            .help(Redactor.redact(stopped.tunnel.commandLine))
            Spacer(minLength: 4)
            if revealed {
                IconButton(symbol: "xmark", help: "Dismiss", action: onDismiss)
                    .focused($focus, equals: .action(0))
            }
            RowAction(symbol: "arrow.clockwise", label: "Restart", tint: NotchStyle.success, help: "Run it again in a new terminal window", rowHovered: true, action: onRestart)
                .focused($focus, equals: .action(1))
        }
        .panelRow(hovered: revealed)
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Port \(stopped.tunnel.ports.first.map { String($0) } ?? ""), tunnel to \(stopped.tunnel.target), stopped")
        .accessibilityValue("\(stopped.tunnel.kindLabel) stopped \(Formatting.formatRelativeTime(stopped.stoppedAt))")
        .rowCommands("Tunnel to \(stopped.tunnel.target), stopped", [
            RowCommand(title: "Restart in a new terminal window", risky: true, action: onRestart),
            RowCommand(title: "Dismiss", action: onDismiss)
        ])
    }
}
