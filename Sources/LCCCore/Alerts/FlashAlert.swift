import Foundation

/// Tabs of the expanded notch panel.
/// Sections of the expanded panel, in display order. The header chips jump to them.
public enum PanelTab: String, CaseIterable, Hashable, Sendable {
    /// Coding agents' sessions and their permission prompts; only while there are some.
    case agents
    /// kubectl context and AWS session.
    case context
    /// Git worktrees; only while a repository has some.
    case worktrees
    case ports
    case containers
    case commands
    /// Saved commands.
    case bookmarks
    /// Only while the disk is almost full.
    case disk

    public var title: String {
        switch self {
        case .agents: return "Agents"
        case .context: return "Context"
        case .worktrees: return "Worktrees"
        case .ports: return "Ports"
        case .containers: return "Containers"
        case .commands: return "Commands"
        case .bookmarks: return "Bookmarks"
        case .disk: return "Disk"
        }
    }

    /// SF Symbol for its link when the names don't fit, the same as in its rows and the
    /// collapsed notch.
    public var symbolName: String {
        switch self {
        case .agents: return "sparkles"
        case .context: return "steeringwheel"
        case .worktrees: return "arrow.triangle.branch"
        case .ports: return "dot.radiowaves.left.and.right"
        case .containers: return "shippingbox"
        case .commands: return "clock.arrow.circlepath"
        case .bookmarks: return "bookmark"
        case .disk: return "internaldrive"
        }
    }
}

public enum FlashSeverity: String, Hashable, Sendable {
    /// A command finished with exit code 0.
    case success
    /// Worth knowing, nothing broke (e.g. a container exited with code 0).
    case info
    /// Nothing failed yet, but soon will (the disk is almost full). Amber, and it
    /// stays and sounds like a failure.
    case warning
    /// A failed command, a crashed or unhealthy container.
    case error

    /// Failures and warnings stay longer and use the Basso sound.
    public var isProblem: Bool { self == .error || self == .warning }
}

/// How much a toast says. A screen share cannot be detected reliably, so by default
/// (`hide`) toasts leave out command arguments, folder paths, AWS profiles and accounts,
/// and cluster names. Ports, process names, container names and sizes stay. The panel
/// always shows everything.
public enum ToastDetails: String, CaseIterable, Hashable, Sendable {
    case hide
    case show

    public static let defaultsKey = "toastDetails"
}

/// What a toast shows when details are hidden.
public struct FlashBrief: Hashable, Sendable {
    public var title: String
    public var subtitle: String?

    public init(title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }
}

/// The button a toast offers. Its label names the target ("Stop next-server").
public struct FlashAction: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// SIGTERM, after checking that `pid` (started at `startedAt`) still holds `port`.
        case stopProcess(pid: Int32, startedAt: Date?, port: UInt16, name: String)
        /// `docker stop` on the container that publishes the port.
        case stopContainer(id: String, name: String, port: UInt16)
        /// System Settings > General > AirDrop & Handoff, where AirPlay Receiver is turned off.
        case openAirPlaySettings
        /// Downloads the newer version, checks it and restarts the app.
        case installUpdate(version: String)
        /// Answers a coding agent's permission prompt.
        case answerApproval(id: UUID, decision: AgentDecision)
        /// Brings the terminal or editor an agent session runs in forward, at its tab.
        case showAgent(sessionID: String)
    }

    public var kind: Kind
    public var label: String
    public var symbol: String
    /// For VoiceOver: "Stop next-server, process 4121".
    public var accessibilityLabel: String

    public init(kind: Kind, label: String, symbol: String, accessibilityLabel: String? = nil) {
        self.kind = kind
        self.label = label
        self.symbol = symbol
        self.accessibilityLabel = accessibilityLabel ?? label
    }

    /// True for actions that end something (shown in the failure color).
    public var isStop: Bool {
        switch kind {
        case .stopProcess, .stopContainer: return true
        case .answerApproval(_, let decision): return decision == .deny
        case .openAirPlaySettings, .installUpdate, .showAgent: return false
        }
    }

    /// An answer to an agent's prompt.
    public var isApprovalAnswer: Bool {
        if case .answerApproval = kind { return true }
        return false
    }

    /// True for Allow on an agent's prompt (shown in the success color).
    public var isAllow: Bool {
        if case .answerApproval(_, let decision) = kind { return decision == .allowOnce || decision == .allowForSession }
        return false
    }
}

/// A failed command and the listener that holds the port it wanted.
public struct PortClash: Hashable, Sendable {
    public var hint: PortHint
    public var holder: ListeningPort
    /// The holder's folder, shown only when toast details are shown.
    public var holderCwd: String?
    public var holderStartedAt: Date?
    /// False when another user owns the holder: no Stop button then.
    public var holderIsMine: Bool
    /// What the Ports tab would offer for the holder (Kill, Stop container, a system service).
    public var holderAction: PortAction

    public init(hint: PortHint, holder: ListeningPort, holderCwd: String?, holderStartedAt: Date?, holderIsMine: Bool, holderAction: PortAction) {
        self.hint = hint
        self.holder = holder
        self.holderCwd = holderCwd
        self.holderStartedAt = holderStartedAt
        self.holderIsMine = holderIsMine
        self.holderAction = holderAction
    }
}

/// The text a toast draws for one `ToastDetails` choice.
public struct ToastText: Hashable, Sendable {
    public var title: String
    public var trailing: String?
    public var subtitle: String?
    /// Tooltip.
    public var detail: String?
}

/// One message the notch flashes for a few seconds.
public struct FlashAlert: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case container
        case command
        case tunnel
        case aws
        /// A command failed because something else holds its port.
        case port
        /// The startup disk is almost full.
        case disk
        /// A coding agent needs approval or input, failed, or ended abruptly.
        case agent
        /// A newer version of the app is out.
        case update
    }

    public let id: UUID
    public var kind: Kind
    public var severity: FlashSeverity
    /// The main line, e.g. "npm test" or "api exited (137)".
    public var title: String
    /// Short value at the end of the main line: "2m 14s", or "exit 1" for a failure.
    public var trailing: String?
    /// Second line, e.g. the working directory.
    public var subtitle: String?
    /// Extra context for tooltips.
    public var detail: String?
    /// Tab opened when the flash is clicked.
    public var targetTab: PanelTab
    public var createdAt: Date
    /// Containers this alert is about. Clicking the flash acknowledges them, which
    /// silences their repeats until they recover.
    public var containerIDs: [String]
    /// The toast's text when details are hidden; nil when the alert has nothing to hide
    /// (container names, ports and sizes are not hidden).
    public var brief: FlashBrief?
    /// One button on the toast, for the one obvious fix. It has its own click; the rest
    /// of the toast still opens the panel, except on an agent's toast with Show, where
    /// it shows the agent too.
    public var action: FlashAction?
    /// A second button, before the first: Deny next to Allow on an agent's prompt.
    public var secondaryAction: FlashAction?
    /// Quiet text at the end of the button line (an agent's project). Shown only with
    /// toast details shown.
    public var note: String?

    /// Shown without a sound.
    public var isSilent = false

    /// The agent's prompt this toast answers, if it does.
    public var approvalID: UUID? {
        for candidate in [action, secondaryAction] {
            if case .answerApproval(let id, _)? = candidate?.kind { return id }
        }
        return nil
    }

    public init(
        kind: Kind,
        severity: FlashSeverity,
        title: String,
        trailing: String? = nil,
        subtitle: String? = nil,
        detail: String? = nil,
        targetTab: PanelTab,
        createdAt: Date = Date(),
        containerIDs: [String] = [],
        brief: FlashBrief? = nil,
        action: FlashAction? = nil,
        secondaryAction: FlashAction? = nil,
        note: String? = nil
    ) {
        self.id = UUID()
        self.containerIDs = containerIDs
        self.kind = kind
        self.severity = severity
        self.title = title
        self.trailing = trailing
        self.subtitle = subtitle
        self.detail = detail
        self.targetTab = targetTab
        self.createdAt = createdAt
        self.brief = brief
        self.action = action
        self.secondaryAction = secondaryAction
        self.note = note
    }

    /// What the toast draws: the brief text when details are hidden, everything otherwise.
    /// A hidden toast has no tooltip, since the tooltip carries the full text.
    public func toastText(_ details: ToastDetails) -> ToastText {
        if details == .hide, let brief {
            return ToastText(title: brief.title, trailing: trailing, subtitle: brief.subtitle, detail: nil)
        }
        return ToastText(title: title, trailing: trailing, subtitle: subtitle, detail: detail)
    }

    /// SF Symbol shown next to the message.
    public var symbolName: String {
        switch (kind, severity) {
        // A failure differs by shape (octagon vs circle), not only by color.
        case (.command, .error): return "xmark.octagon.fill"
        // Commands left running from before the app quit.
        case (.command, .warning): return "exclamationmark.circle.fill"
        case (.command, _): return "checkmark.circle.fill"
        case (.container, .error): return "exclamationmark.triangle.fill"
        case (.container, _): return "shippingbox.fill"
        case (.tunnel, _): return "point.3.connected.trianglepath.dotted"
        case (.aws, .error): return "key.slash"
        case (.aws, _): return "key.fill"
        case (.port, .error): return "xmark.octagon.fill"
        case (.port, _): return "checkmark.circle.fill"
        case (.disk, _): return "exclamationmark.triangle.fill"
        case (.agent, .error): return "xmark.octagon.fill"
        case (.agent, .success): return "checkmark.circle.fill"
        case (.agent, _): return "hand.raised.fill"
        case (.update, _): return "arrow.down.circle.fill"
        }
    }

    /// SF Symbol for the source of the alert.
    public var sourceSymbolName: String {
        switch kind {
        case .command: return "terminal"
        case .container: return "shippingbox"
        case .tunnel: return "point.3.connected.trianglepath.dotted"
        case .aws: return "key"
        case .port: return "network"
        case .disk: return "internaldrive"
        case .agent: return "sparkles"
        case .update: return "arrow.down.app"
        }
    }

    /// System sound played when the flash appears: Glass for good news, Basso for
    /// failures and warnings.
    public var soundName: String {
        severity.isProblem ? "Basso" : "Glass"
    }
}

/// Builds flash alerts from LCCCore events. Pure, so the message text is unit tested.
public enum FlashAlertFactory {
    /// Longest command shown in a flash before it is cut with "…".
    public static let maxCommandLength = 48
    /// More container alerts than this in one poll are combined into one flash.
    public static let maxSeparateContainerAlerts = 2

    /// "npm test · 2m 14s" on success, "exit 1 · terraform apply" on failure.
    /// Nil for commands stopped on purpose, with Ctrl-C (exit 130) or from the app's
    /// Stop or Kill: neither a flash nor the failure sound helps. They are still listed
    /// in the Commands tab.
    public static func alert(for event: CommandEvent, home: String = NSHomeDirectory()) -> FlashAlert? {
        guard !event.endedOnPurpose else { return nil }
        let command = displayCommand(Redactor.redact(event.command), maxLength: maxCommandLength)
        let duration = Formatting.formatDuration(event.durationSeconds)
        let cwd = event.cwd.flatMap { $0.isEmpty ? nil : Formatting.shortenPath($0, home: home) }

        var detailParts = [event.succeeded ? "Finished in \(duration)" : "Failed after \(duration)"]
        if let cwd { detailParts.append(cwd) }
        // Toast: the command, then "11s" or "exit 1" at the end of the line, and
        // the directory (with the duration for failures) on the second line.
        let subtitleParts = [cwd, event.succeeded ? nil : duration].compactMap { $0 }
        // Details hidden: only the program, as in "npm failed", "exit 1", "after 43s".
        let program = ShellCommand.programName(Redactor.redact(event.command)) ?? "Command"
        let brief = event.succeeded
            ? FlashBrief(title: "\(program) finished")
            : FlashBrief(title: "\(program) failed", subtitle: "after \(duration)")
        return FlashAlert(
            kind: .command,
            severity: event.succeeded ? .success : .error,
            title: command,
            trailing: event.succeeded ? duration : "exit \(event.exitCode)",
            subtitle: subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: " · "),
            detail: detailParts.joined(separator: " · "),
            targetTab: .commands,
            createdAt: event.finishedAt,
            brief: brief
        )
    }

    /// A restart loop reads as "api restarted 4 times" from this many restarts.
    public static let restartLoopCount = 3

    /// One flash per container alert, or a single combined flash when a poll
    /// reports more than `maxSeparateContainerAlerts` (e.g. `docker compose stop`).
    /// `exits` holds what Docker said about each container (by id), when it answered in
    /// time: the toast then says why it stopped.
    public static func alerts(
        for containerAlerts: [ContainerAlert], exits: [String: ContainerExit] = [:], now: Date = Date()
    ) -> [FlashAlert] {
        guard !containerAlerts.isEmpty else { return [] }
        if containerAlerts.count <= maxSeparateContainerAlerts {
            return containerAlerts.map { alert in
                let text = containerText(alert, exit: exits[alert.containerID])
                return FlashAlert(
                    kind: .container,
                    severity: alert.severity == .error ? .error : .info,
                    title: text.title,
                    trailing: text.trailing,
                    subtitle: text.subtitle,
                    detail: nil,
                    targetTab: .containers,
                    createdAt: now,
                    containerIDs: [alert.containerID]
                )
            }
        }

        let count = containerAlerts.count
        let allExited = containerAlerts.allSatisfy { if case .exited = $0 { return true } else { return false } }
        let allRestarting = containerAlerts.allSatisfy { if case .restarting = $0 { return true } else { return false } }
        let allUnhealthy = containerAlerts.allSatisfy { if case .unhealthy = $0 { return true } else { return false } }
        let title: String
        if allExited {
            title = "\(count) containers stopped"
        } else if allRestarting {
            title = "\(count) containers restarting"
        } else if allUnhealthy {
            title = "\(count) containers are unhealthy"
        } else {
            title = "\(count) container problems"
        }
        let anyError = containerAlerts.contains { $0.severity == .error }
        return [FlashAlert(
            kind: .container,
            severity: anyError ? .error : .info,
            title: title,
            detail: containerAlerts.map(\.message).joined(separator: ", "),
            targetTab: .containers,
            createdAt: now,
            containerIDs: containerAlerts.map(\.containerID)
        )]
    }

    /// Title, trailing value and second line of one container's toast: "api stopped",
    /// "137", "Out of memory (reported by Docker)". Without Docker's answer the second
    /// line falls back to the bare code.
    static func containerText(_ alert: ContainerAlert, exit: ContainerExit?) -> (title: String, trailing: String?, subtitle: String?) {
        switch alert {
        case .exited(_, let name, let statusCode):
            let code = exit?.exitCode ?? statusCode
            let reason = exit.flatMap(\.summary) ?? code.map { "Exited with code \($0)" }
            return ("\(name) stopped", code.map(String.init), reason)
        case .restarting(_, let name, let statusCode):
            let code = exit?.exitCode ?? statusCode
            let restarts = exit?.restartCount ?? 0
            let title = restarts >= restartLoopCount ? "\(name) restarted \(restarts) times" : "\(name) is restarting"
            let reason = ExitReason.lastExit(exitCode: code, oomKilled: exit?.oomKilled ?? false)
            return (title, code.map(String.init), reason)
        case .unhealthy:
            return (alert.message, nil, nil)
        }
    }

    /// The toast for a command that failed on a busy port: who holds it and the one fix.
    /// "Port 3000 is in use" / "next-server, running 2 days" / Stop next-server. A port
    /// from a framework default says "may be". AirPlay Receiver gets Open System
    /// Settings, never Stop. The folder appears only when toast details are shown.
    public static func alert(forPortClash clash: PortClash, event: CommandEvent, now: Date = Date(), home: String = NSHomeDirectory()) -> FlashAlert {
        let port = clash.hint.port
        let name = Formatting.truncateMiddle(clash.holder.displayName, maxLength: 24)
        let age = clash.holderStartedAt.map { ", running \(Formatting.formatAge(now.timeIntervalSince($0)))" } ?? ""
        let folder = clash.holderCwd.flatMap { $0.isEmpty ? nil : " in \(Formatting.shortenPath($0, home: home))" } ?? ""
        let trailing = "exit \(event.exitCode)"

        func make(_ title: String, _ subtitle: String, brief: String? = nil, action: FlashAction? = nil) -> FlashAlert {
            FlashAlert(
                kind: .port, severity: .error, title: title, trailing: trailing, subtitle: subtitle,
                detail: "\(title). \(subtitle)", targetTab: .ports, createdAt: event.finishedAt,
                brief: brief.map { FlashBrief(title: title, subtitle: $0) }, action: action
            )
        }

        switch clash.holderAction {
        case .systemService(let label, _) where label == "AirPlay Receiver":
            return make(
                "Port \(port) is AirPlay Receiver", "Not your app. Turn it off in System Settings.",
                action: FlashAction(kind: .openAirPlaySettings, label: "Open System Settings", symbol: "gearshape")
            )
        case .systemService:
            return make("Port \(port) is used by macOS", "\(name), not your app")
        case .stopContainer(let id, let containerName):
            let stop = FlashAction(
                kind: .stopContainer(id: id, name: containerName, port: port),
                label: "Stop \(Formatting.truncateMiddle(containerName, maxLength: 18))", symbol: "stop.fill",
                accessibilityLabel: "Stop container \(containerName)"
            )
            return make("Port \(port) is in use", "Docker container \(containerName)", action: stop)
        case .otherUser(let user):
            return make("Port \(port) is in use", "\(name)\(age), run by \(user). Stop it in a terminal with sudo.")
        case .managedByContainerRuntime, .protected:
            return make("Port \(port) is in use", "\(name), part of the system or the container runtime")
        case .kill:
            let title = clash.hint.isNamed ? "Port \(port) is in use" : "Port \(port) may be why this failed"
            let lead = clash.hint.isNamed ? name : "Held by \(name)"
            guard clash.holderIsMine else {
                return make(title, "\(lead)\(folder)\(age). Another user owns it.", brief: "\(lead)\(age). Another user owns it.")
            }
            guard clash.holderStartedAt != nil, clash.holder.commandLine != nil else {
                return make(title, "\(lead)\(folder)\(age). Could not verify this process.", brief: "\(lead)\(age). Could not verify this process.")
            }
            let stop = FlashAction(
                kind: .stopProcess(pid: clash.holder.pid, startedAt: clash.holderStartedAt, port: port, name: clash.holder.displayName),
                label: "Stop \(Formatting.truncateMiddle(clash.holder.displayName, maxLength: 18))", symbol: "stop.fill",
                accessibilityLabel: "Stop \(clash.holder.displayName), process \(clash.holder.pid)"
            )
            return make(title, "\(lead)\(folder)\(age)", brief: folder.isEmpty ? nil : "\(lead)\(age)", action: stop)
        }
    }

    /// Only a successful scan with no listener on the selected port confirms its release.
    public static func portStatusAfterStop(port: UInt16, listeners: [ListeningPort]?) -> String {
        guard let listeners else { return "Could not check port \(port)." }
        if let holder = listeners.first(where: { $0.port == port }) {
            return "\(Formatting.truncateMiddle(holder.displayName, maxLength: 24)) still holds port \(port)."
        }
        return "Port \(port) is free. Run your command again."
    }

    /// What a toast's button did, shown in place of the toast for a few seconds.
    public static func alert(forActionResult action: FlashAction, succeeded: Bool, message: String? = nil, now: Date = Date()) -> FlashAlert {
        switch action.kind {
        case .stopContainer(_, let name, let port):
            let shown = Formatting.truncateMiddle(name, maxLength: 24)
            return FlashAlert(
                kind: .port, severity: succeeded ? .success : .error,
                title: succeeded ? "Stopped \(shown)" : "Could not stop \(shown)",
                subtitle: message ?? (succeeded ? "Could not check port \(port)." : "Check the container in the panel."),
                targetTab: .ports, createdAt: now
            )
        case .stopProcess(_, _, let port, let name):
            let shown = Formatting.truncateMiddle(name, maxLength: 24)
            if succeeded {
                return FlashAlert(
                    kind: .port, severity: .success, title: "Stopped \(shown)",
                    subtitle: message ?? "Port \(port) is free. Run your command again.", targetTab: .ports, createdAt: now
                )
            }
            return FlashAlert(
                kind: .port, severity: .error, title: "Could not stop \(shown)",
                subtitle: message ?? "It did not exit. Open the panel and use Force kill.", targetTab: .ports, createdAt: now
            )
        case .openAirPlaySettings:
            if !succeeded {
                return FlashAlert(
                    kind: .port, severity: .error, title: "Could not open System Settings",
                    subtitle: message ?? "Open it and turn off AirPlay Receiver under AirDrop & Handoff.", targetTab: .ports, createdAt: now
                )
            }
            return FlashAlert(
                kind: .port, severity: .info, title: "Opened System Settings",
                subtitle: "Turn off AirPlay Receiver under AirDrop & Handoff.", targetTab: .ports, createdAt: now
            )
        case .answerApproval(_, let decision):
            if !succeeded {
                return FlashAlert(
                    kind: .agent, severity: .warning, title: "The agent stopped waiting",
                    subtitle: message ?? "Answer in its terminal.", targetTab: .agents, createdAt: now
                )
            }
            let title: String
            switch decision {
            case .allowOnce: title = "Allowed"
            case .allowForSession: title = "Allowed for this session"
            case .deny: title = "Denied"
            case .answerInTerminal: title = "Answer in the terminal"
            }
            return FlashAlert(kind: .agent, severity: decision == .deny ? .info : .success, title: title,
                              subtitle: message, targetTab: .agents, createdAt: now)
        case .showAgent:
            // Showing needs no result line: the terminal itself comes forward. This is
            // the line for when it could not.
            return FlashAlert(
                kind: .agent, severity: succeeded ? .info : .warning,
                title: succeeded ? "Brought forward" : "Could not bring it forward",
                subtitle: message ?? (succeeded ? nil : "The app is no longer running."), targetTab: .agents, createdAt: now
            )
        case .installUpdate(let version):
            if !succeeded {
                return FlashAlert(
                    kind: .update, severity: .error, title: "Could not start the update to \(version)",
                    subtitle: message ?? "Choose Check for Updates in the menu to try again.", targetTab: .ports, createdAt: now
                )
            }
            return FlashAlert(
                kind: .update, severity: .info, title: "Updating to \(version)",
                subtitle: message ?? "The app restarts when it is ready.", targetTab: .ports, createdAt: now
            )
        }
    }

    /// "Disk is almost full" / "12 GB left. Click to see what is big." with "8% free"
    /// at the end of the line. Sizes are not secrets, so nothing is hidden.
    public static func alert(forLowDisk space: DiskSpace, now: Date = Date()) -> FlashAlert {
        FlashAlert(
            kind: .disk, severity: .warning, title: "Disk is almost full", trailing: "\(space.percentLabel) free",
            subtitle: "\(space.availableLabel) left. Click to see what is big.",
            detail: "\(space.availableLabel) of \(DiskSpace.formatBytes(space.total)) free", targetTab: .disk, createdAt: now
        )
    }

    /// Commands of the run box that a force quit or a crash left running, found at launch:
    /// "npm run dev still runs" / "Started in the run box before the app quit". The command
    /// is hidden with toast details hidden.
    public static func alert(forLeftOver commands: [String], now: Date = Date()) -> FlashAlert {
        let count = commands.count
        let title = count == 1 ? "\(displayCommand(commands[0], maxLength: 40)) still runs" : "\(count) commands still run"
        let lead = count == 1 ? "A command" : "\(count) commands"
        return FlashAlert(
            kind: .command, severity: .warning, title: title,
            subtitle: "Started in the run box before the app quit. Click to stop or keep.",
            targetTab: .commands, createdAt: now,
            brief: FlashBrief(title: "\(lead) from the run box still \(count == 1 ? "runs" : "run")", subtitle: "Click to stop or keep.")
        )
    }

    /// "port-forward svc/api :8080 stopped".
    public static func alert(forStoppedTunnel tunnel: Tunnel, now: Date = Date()) -> FlashAlert {
        let title = "\(tunnel.kindLabel) \(tunnel.target) \(tunnel.portsLabel) stopped"
        return FlashAlert(
            kind: .tunnel,
            severity: .error,
            title: title,
            detail: Redactor.redact(tunnel.commandLine),
            targetTab: .ports,
            createdAt: now,
            // The tooltip holds the full command line; the hidden toast has none.
            brief: FlashBrief(title: title)
        )
    }

    /// "AWS dev expires in 5m" / "AWS dev session expired". With details hidden:
    /// "AWS session: 5m left" / "AWS session expired", without the profile.
    public static func alert(forAWS status: AWSSessionStatus, now: Date = Date()) -> FlashAlert {
        let expired = status.isExpired(now: now)
        let left = status.remainingLabel(now: now) ?? ""
        return FlashAlert(
            kind: .aws,
            severity: expired ? .error : .info,
            title: expired ? "AWS \(status.profile) session expired" : "AWS \(status.profile): \(left)",
            detail: status.loginCommand.map { "Renew with: \($0)" },
            targetTab: .context,
            createdAt: now,
            brief: FlashBrief(title: expired ? "AWS session expired" : "AWS session: \(left)")
        )
    }

    /// First non-empty line of a command, trimmed, never longer than `maxLength`
    /// characters. Long lines are cut with "…"; multi-line commands end in " …".
    public static func displayCommand(_ command: String, maxLength: Int) -> String {
        guard maxLength > 0 else { return "" }
        let lines = command
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let text = lines.first else { return "" }
        let suffix = lines.count > 1 ? " …" : ""
        if text.count + suffix.count <= maxLength {
            return text + suffix
        }
        return String(text.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
