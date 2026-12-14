import AppKit
import Carbon.HIToolbox

/// Posted on the main thread when the panel's keyboard shortcut is pressed.
let panelHotKeyPressed = Notification.Name("dev.localhostcontrolcenter.app.panelHotKey")

/// Control-Option-Command-L opens or closes the panel from any app, so the panel and
/// its menu stay reachable when macOS hides the menu bar item behind the notch. Three
/// modifiers avoid the shortcuts editors use (Option-Command-L reformats code in
/// JetBrains IDEs). A Carbon hot key needs no Accessibility permission.
/// `defaults write dev.localhostcontrolcenter.app panelHotKey -bool NO` turns it off.
@MainActor
final class PanelHotKey {
    static let defaultsKey = "panelHotKey"
    /// Shown next to Open Panel in the menu.
    static let keyEquivalent = "l"
    static let modifiers: NSEvent.ModifierFlags = [.control, .option, .command]

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// False when it is turned off or another app already holds the combination.
    @discardableResult
    func register() -> Bool {
        guard PanelHotKey.isEnabled, hotKey == nil else { return false }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            NotificationCenter.default.post(name: panelHotKeyPressed, object: nil)
            return noErr
        }, 1, &pressed, nil, &handler)
        guard installed == noErr else { return false }
        // 'LCCC'
        let id = EventHotKeyID(signature: OSType(0x4C43_4343), id: 1)
        let modifiers = UInt32(controlKey | optionKey | cmdKey)
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_L), modifiers, id, GetApplicationEventTarget(), 0, &hotKey)
        if status != noErr {
            if let handler { RemoveEventHandler(handler) }
            handler = nil
            hotKey = nil
            return false
        }
        return true
    }
}
