import AppKit

/// Every dialog the app shows goes through here.
///
/// The notch panel floats a few levels above the menu bar, and a dialog waits for
/// its answer before anything else in the app runs. A dialog opened under the open
/// panel would be hidden, and the app would seem stuck. So the panel closes first,
/// the app comes forward, and the dialog is lifted above the notch window: macOS
/// puts a modal dialog back to its usual level when it starts, so the level is set
/// once it is up.
@MainActor
enum AppDialog {
    /// Closes the notch panel. Set by the app delegate.
    static var closePanel: () -> Void = {}

    /// Above the notch window (main menu + 3).
    static let level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)

    @discardableResult
    static func run(_ alert: NSAlert) -> NSApplication.ModalResponse {
        prepare(alert.window)
        defer { giveBack() }
        return alert.runModal()
    }

    /// An open or save panel.
    static func run(_ panel: NSSavePanel) -> NSApplication.ModalResponse {
        prepare(panel)
        defer { giveBack() }
        return panel.runModal()
    }

    /// A one-button dialog with a title and a message.
    static func inform(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        run(alert)
    }

    /// The app that was in front, kept through one dialog after another.
    private static var before: NSRunningApplication?

    /// This app has no window to stay in front for: without this, what is typed next goes
    /// nowhere until a click.
    private static func giveBack() {
        guard let before, NSApp.isActive else { return }
        if #available(macOS 14, *) {
            NSApp.yieldActivation(to: before)
            before.activate()
        } else {
            before.activate(options: .activateIgnoringOtherApps)
        }
    }

    private static func prepare(_ window: NSWindow) {
        if let front = NSWorkspace.shared.frontmostApplication, front != .current { before = front }
        closePanel()
        NSApp.activate(ignoringOtherApps: true)
        // Timers wake the run loop (a queued block alone may wait for the next event),
        // and fire once the dialog's own run loop is going; the second one catches a
        // reset that comes later.
        for delay in [0, 0.1] {
            RunLoop.main.add(Timer(timeInterval: delay, repeats: false) { _ in
                MainActor.assumeIsolated {
                    guard window.isVisible else { return }
                    window.level = level
                    window.orderFrontRegardless()
                }
            }, forMode: .modalPanel)
        }
    }
}
