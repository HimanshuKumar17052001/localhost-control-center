import AppKit

/// Panes of System Settings the app links to.
enum SystemSettings {
    /// General > AirDrop & Handoff, where AirPlay Receiver (ports 5000 and 7000) is
    /// turned off. Falls back to System Settings itself when the pane does not open.
    /// Opening a pane changes no setting.
    @discardableResult
    static func openAirPlayReceiver() -> Bool {
        let urls = [
            "x-apple.systempreferences:com.apple.AirDrop-Handoff-Settings.extension",
            "x-apple.systempreferences:"
        ].compactMap(URL.init(string:))
        return urls.contains { NSWorkspace.shared.open($0) }
    }
}
