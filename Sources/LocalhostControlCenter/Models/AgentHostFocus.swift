import AppKit
import CoreServices
import LCCCore

/// Finds the terminal or editor a coding agent runs in, and brings it forward.
///
/// The app is the first one with a Dock icon above the agent's process (iTerm2 above
/// its shell, VS Code above its terminal's helper), or else the one the hook's
/// environment names, if it runs (under tmux). Terminal and iTerm2 also select the
/// agent's own tab, found by its terminal device through AppleScript: macOS asks once
/// whether this app may control them. Without that permission the app still comes
/// forward, at whatever window it had in front.
@MainActor
enum AgentHostFocus {
    /// The app above the agent's process. `agentPID` may be nil when the agent was not
    /// found above its hook; the environment's hint is used alone then.
    static func find(agentPID: Int32?, hint: AgentHostHint) -> AgentHost? {
        var steps: [AgentHostFinder.Step] = []
        var seen: Set<Int32> = []
        var pid = agentPID ?? 0
        while pid > 1, steps.count < 16, seen.insert(pid).inserted, let info = ProcessInfoReader.bsdInfo(of: pid) {
            let app = NSRunningApplication(processIdentifier: pid)
            let regular = app.map { $0.activationPolicy == .regular && !$0.isTerminated } ?? false
            steps.append(AgentHostFinder.Step(pid: pid, appBundleIdentifier: regular ? app?.bundleIdentifier : nil))
            pid = info.ppid
        }
        guard let found = AgentHostFinder.find(steps: steps, hint: hint, excluding: Bundle.main.bundleIdentifier, running: {
            AgentHostFocus.running(bundleIdentifier: $0)?.processIdentifier
        }) else { return nil }
        let app = NSRunningApplication(processIdentifier: found.pid)
        return AgentHost(
            name: AgentHostFinder.displayName(bundleIdentifier: found.bundleIdentifier, localizedName: app?.localizedName),
            bundleIdentifier: found.bundleIdentifier,
            pid: found.pid,
            tty: agentPID.flatMap(ProcessInfoReader.terminalPath(of:)),
            pane: hint.pane
        )
    }

    /// Brings the app forward, at the agent's tab and pane when it can. False when the app
    /// no longer runs; nothing is started then.
    @discardableResult
    static func bringForward(_ host: AgentHost) -> Bool {
        guard let app = runningApp(host), let url = app.bundleURL else { return false }
        let target = host.bundleIdentifier
        // tmux, WezTerm, osascript and the permission check wait, so they run on a
        // background queue.
        DispatchQueue.global(qos: .userInitiated).async {
            // In tmux the tab to select is the one of the terminal that shows the session.
            let client = host.pane.flatMap { AgentPanes.select($0, for: host) }
            guard let script = AgentHost.tabScript(for: target), let tty = client ?? host.tty else {
                DispatchQueue.main.async { AgentHostFocus.activate(url) }
                return
            }
            let permission = AgentHostFocus.automationPermission(target)
            // Allowed before: select the tab first, so the app comes forward at it.
            if permission == noErr { _ = AgentHostFocus.run(script, argument: tty, timeout: 3) }
            DispatchQueue.main.async {
                AgentHostFocus.activate(url) {
                    // Not asked yet: the app is already in front; macOS now asks once,
                    // and the tab is selected if the user allows it.
                    guard permission == OSStatus(errAEEventWouldRequireUserConsent) else { return }
                    DispatchQueue.global(qos: .userInitiated).async {
                        _ = AgentHostFocus.run(script, argument: tty, timeout: 120)
                    }
                }
            }
        }
        return true
    }

    /// The app if it still runs: the same process with the same bundle id, or else the
    /// running copy of that app (it restarted).
    static func runningApp(_ host: AgentHost) -> NSRunningApplication? {
        if let app = NSRunningApplication(processIdentifier: host.pid), !app.isTerminated,
           app.bundleIdentifier == host.bundleIdentifier {
            return app
        }
        return running(bundleIdentifier: host.bundleIdentifier)
    }

    private static func running(bundleIdentifier: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .first { $0.activationPolicy == .regular && !$0.isTerminated }
    }

    /// Like a click on its Dock icon: the app comes forward, unhidden, on its Space.
    /// `done` runs once macOS has handled it, on a background queue.
    private static func activate(_ url: URL, done: @escaping @Sendable () -> Void = {}) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in done() }
    }

    /// Whether this app may send Apple events to the target, without asking:
    /// noErr, errAEEventWouldRequireUserConsent (not asked yet) or errAEEventNotPermitted.
    nonisolated private static func automationPermission(_ bundleIdentifier: String) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
        guard let desc = target.aeDesc else { return OSStatus(errAEEventNotPermitted) }
        return AEDeterminePermissionToAutomateTarget(desc, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
    }

    /// Runs the script with osascript, one `-e` per line, and the argument as `argv`.
    /// Stopped after `timeout` seconds. True when it found the tab.
    nonisolated private static func run(_ lines: [String], argument: String, timeout: TimeInterval) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = lines.flatMap { ["-e", $0] } + [argument]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return false }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return false
        }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return process.terminationStatus == 0 && text.trimmingCharacters(in: .whitespacesAndNewlines) == "found"
    }
}
