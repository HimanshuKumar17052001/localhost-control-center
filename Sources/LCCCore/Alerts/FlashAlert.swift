import Foundation

/// Tabs of the expanded notch panel.
/// Sections of the expanded panel, in display order. The header chips jump to them.
public enum PanelTab: String, CaseIterable, Hashable, Sendable {
    /// kubectl context and AWS session.
    case context
    case ports
    case containers
    case commands

    public var title: String {
        switch self {
        case .context: return "Context"
        case .ports: return "Ports"
        case .containers: return "Containers"
        case .commands: return "Commands"
        }
    }
}

public enum FlashSeverity: String, Hashable, Sendable {
    /// A command finished with exit code 0.
    case success
    /// Worth knowing, nothing broke (e.g. a container exited with code 0).
    case info
    /// A failed command, a crashed or unhealthy container.
    case error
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
        brief: FlashBrief? = nil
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
        case (.command, _): return "checkmark.circle.fill"
        case (.container, .error): return "exclamationmark.triangle.fill"
        case (.container, _): return "shippingbox.fill"
        case (.tunnel, _): return "point.3.connected.trianglepath.dotted"
        case (.aws, .error): return "key.slash"
        case (.aws, _): return "key.fill"
        }
    }

    /// SF Symbol for the source of the alert.
    public var sourceSymbolName: String {
        switch kind {
        case .command: return "terminal"
        case .container: return "shippingbox"
        case .tunnel: return "point.3.connected.trianglepath.dotted"
        case .aws: return "key"
        }
    }

    /// System sound played when the flash appears: Glass for good news, Basso for failures.
    public var soundName: String {
        severity == .error ? "Basso" : "Glass"
    }
}

/// Builds flash alerts from LCCCore events. Pure, so the message text is unit tested.
public enum FlashAlertFactory {
    /// Longest command shown in a flash before it is cut with "…".
    public static let maxCommandLength = 48
    /// More container alerts than this in one poll are combined into one flash.
    public static let maxSeparateContainerAlerts = 2

    /// "npm test · 2m 14s" on success, "exit 1 · terraform apply" on failure.
    /// Nil for commands stopped with Ctrl-C (exit 130): the user was at the keyboard
    /// and stopped it on purpose, so neither a flash nor the failure sound helps.
    /// They are still listed in the Commands tab.
    public static func alert(for event: CommandEvent, home: String = NSHomeDirectory()) -> FlashAlert? {
        guard !event.wasInterrupted else { return nil }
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
