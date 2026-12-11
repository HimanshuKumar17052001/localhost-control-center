import Foundation

/// Tabs of the expanded notch panel.
public enum PanelTab: String, CaseIterable, Hashable, Sendable {
    case ports
    case containers
    case commands

    public var title: String {
        switch self {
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

/// One message the notch flashes for a few seconds.
public struct FlashAlert: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case container
        case command
    }

    public let id: UUID
    public var kind: Kind
    public var severity: FlashSeverity
    /// One line for the notch, e.g. "npm test · 2m 14s" or "api exited (137)".
    public var title: String
    /// Extra context for tooltips and the expanded panel.
    public var detail: String?
    /// Tab opened when the flash is clicked.
    public var targetTab: PanelTab
    public var createdAt: Date

    public init(
        kind: Kind,
        severity: FlashSeverity,
        title: String,
        detail: String? = nil,
        targetTab: PanelTab,
        createdAt: Date = Date()
    ) {
        self.id = UUID()
        self.kind = kind
        self.severity = severity
        self.title = title
        self.detail = detail
        self.targetTab = targetTab
        self.createdAt = createdAt
    }

    /// SF Symbol shown next to the message.
    public var symbolName: String {
        switch (kind, severity) {
        case (.command, .error): return "xmark.circle.fill"
        case (.command, _): return "checkmark.circle.fill"
        case (.container, .error): return "exclamationmark.triangle.fill"
        case (.container, _): return "shippingbox.fill"
        }
    }

    /// SF Symbol for the source of the alert.
    public var sourceSymbolName: String {
        switch kind {
        case .command: return "terminal"
        case .container: return "shippingbox"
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
        let command = displayCommand(event.command, maxLength: maxCommandLength)
        let duration = Formatting.formatDuration(event.durationSeconds)
        let title = event.succeeded
            ? "\(command) · \(duration)"
            : "exit \(event.exitCode) · \(command)"

        var detailParts = [event.succeeded ? "Finished in \(duration)" : "Failed after \(duration)"]
        if let cwd = event.cwd, !cwd.isEmpty {
            detailParts.append(Formatting.shortenPath(cwd, home: home))
        }
        return FlashAlert(
            kind: .command,
            severity: event.succeeded ? .success : .error,
            title: title,
            detail: detailParts.joined(separator: " · "),
            targetTab: .commands,
            createdAt: event.finishedAt
        )
    }

    /// One flash per container alert, or a single combined flash when a poll
    /// reports more than `maxSeparateContainerAlerts` (e.g. `docker compose stop`).
    public static func alerts(for containerAlerts: [ContainerAlert], now: Date = Date()) -> [FlashAlert] {
        guard !containerAlerts.isEmpty else { return [] }
        if containerAlerts.count <= maxSeparateContainerAlerts {
            return containerAlerts.map { alert in
                FlashAlert(
                    kind: .container,
                    severity: alert.severity == .error ? .error : .info,
                    title: alert.message,
                    detail: nil,
                    targetTab: .containers,
                    createdAt: now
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
            createdAt: now
        )]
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
