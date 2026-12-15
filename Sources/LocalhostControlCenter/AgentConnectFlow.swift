import AppKit
import LCCCore

/// Asks before the app adds its hooks to an agent's config or takes them out, and
/// says what it did. Nothing changes without a click on the dialog's button.
@MainActor
enum AgentConnectFlow {
    static func connect(_ agent: AgentKind) {
        if let failure = HookInstaller.install() {
            inform("The agent helper could not be installed", failure)
            return
        }
        let newerClaude = agent == .claude && AgentConnector.isNewerClaude(versionOutput: AgentConnector.claudeVersionOutput())
        let path = display(AgentConnector.configPath(for: agent))
        let events = AgentConnector.entries(for: agent, newerClaude: newerClaude).map(\.event)
        let file = agent == .kiro
            ? "adds its own file, \(path), so Kiro's other hooks stay as they are"
            : "adds hooks to \(path), after saving a copy of it. The file is rewritten with the same settings, in sorted order"
        let answers = agent.canAnswerApprovals
            ? "Permission prompts can be answered in the notch. Nothing is allowed without your click; with no click, the terminal asks after \(AgentConnector.approvalWait) seconds."
            : "\(agent.displayName) only reports its state: its permission prompts are answered in the terminal."
        let updating = AgentConnector.state(of: agent) == .outdated
        confirm(
            updating ? "Update \(agent.displayName)'s hooks?" : "Connect \(agent.displayName)?",
            "So the notch can show \(agent.displayName)'s sessions, the app \(file).\n\nEach hook runs the app's helper for one event: \(events.joined(separator: ", ")).\n\n\(answers) Disconnect takes the hooks out again.",
            button: updating ? "Update" : "Connect"
        ) {
            let backup = try AgentConnector.connect(agent, newerClaude: newerClaude)
            var done = "New \(agent.displayName) sessions report to the app."
            if agent == .codex { done += " Codex runs new hooks only after you trust them: in Codex, type /hooks and trust the Localhost Control Center hooks." }
            if let backup { done += "\n\nThe file as it was is saved as \(display(backup))." }
            return done
        }
    }

    static func disconnect(_ agent: AgentKind) {
        let path = display(AgentConnector.configPath(for: agent))
        let what = agent == .kiro ? "deletes its own file, \(path)" : "takes its hooks out of \(path), after saving a copy, and leaves everything else"
        confirm("Disconnect \(agent.displayName)?", "The app \(what). Sessions already running keep reporting until they end.", button: "Disconnect") {
            let backup = try AgentConnector.disconnect(agent)
            return "\(agent.displayName) no longer reports to the app." + (backup.map { "\n\nThe file as it was is saved as \(display($0))." } ?? "")
        }
    }

    private static func confirm(_ title: String, _ text: String, button: String, change: () throws -> String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            inform("Done", try change())
        } catch {
            inform("Nothing was changed", error.localizedDescription)
        }
    }

    private static func inform(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    private static func display(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
