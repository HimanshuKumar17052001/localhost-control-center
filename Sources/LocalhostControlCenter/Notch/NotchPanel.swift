import AppKit
import SwiftUI

/// Borderless, non-activating panel that sits over the notch on every Space.
final class NotchPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        // .statusBar shares a level with status items and can end up behind the
        // menu bar's own windows; a few levels above the main menu stays on top.
        // Set last: toggling isFloatingPanel would reset the level.
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
    }

    /// True only while the panel is open. Key status lets the panel's text field and
    /// Esc work; the app is never activated. The strip and the toast never take it, so
    /// a click on a toast's button leaves the keyboard with the app being typed in.
    var allowsKey = false

    override var canBecomeKey: Bool {
        #if DEBUG
        // Test copies beside someone at work, in a debug build only: `-demoNeverKey YES`
        // never takes the keyboard from them.
        if UserDefaults.standard.bool(forKey: "demoNeverKey") { return false }
        #endif
        return allowsKey
    }
    override var canBecomeMain: Bool { false }

    /// AppKit would push windows below the menu bar; the notch panel belongs there.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// An invisible window that takes key status from the notch panel for a moment and is
/// then ordered out, which hands the keyboard back to the app being typed in. A
/// non-activating panel stays key after it closes until something else is clicked;
/// keys typed meanwhile would land in the closed panel. Ordering the notch window
/// itself out would make the notch blink.
final class KeyReleasePanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Moves the keyboard away from `window` if it has it.
    func release(from window: NSWindow) {
        guard window.isKeyWindow else { return }
        setFrameOrigin(window.frame.origin)
        orderFrontRegardless()
        makeKey()
        orderOut(nil)
    }
}

/// Hosting view that reacts to the first click even when the panel is not key.
final class NotchHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
