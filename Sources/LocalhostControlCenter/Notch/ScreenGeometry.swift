import AppKit
import LCCCore

/// Reads notch measurements from NSScreen and hands them to LCCCore's NotchGeometry.
enum ScreenGeometry {
    /// The built-in notched display if there is one, else the one with the menu bar and the
    /// origin. Not NSScreen.main, which is wherever the keyboard is at the moment.
    @MainActor
    static func targetScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
    }

    @MainActor
    static func geometry(for screen: NSScreen) -> NotchGeometry {
        NotchGeometry(
            screenFrame: screen.frame,
            safeAreaTop: screen.safeAreaInsets.top,
            auxiliaryTopLeftWidth: screen.auxiliaryTopLeftArea?.width,
            auxiliaryTopRightWidth: screen.auxiliaryTopRightArea?.width,
            menuBarHeight: menuBarHeight(of: screen)
        )
    }

    @MainActor
    static func menuBarHeight(of screen: NSScreen) -> CGFloat {
        // visibleFrame excludes the menu bar unless it hides itself; the status bar
        // thickness covers that case so the panel never slides under the bar.
        max(screen.frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness, 0)
    }

    /// Used when no screen is reported at all (e.g. no window server connection).
    static let fallback = NotchGeometry(
        screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        safeAreaTop: 0,
        auxiliaryTopLeftWidth: nil,
        auxiliaryTopRightWidth: nil,
        menuBarHeight: 24
    )

    @MainActor
    static func current() -> NotchGeometry {
        targetScreen().map(geometry(for:)) ?? fallback
    }

    /// Every display, for moving the widget. The notch is where the app puts it by default:
    /// on the display with a notch, else at the top of the main one.
    @MainActor
    static func dockScreens() -> [DockScreen] {
        let home = targetScreen()
        return NSScreen.screens.map { screen in
            let notch = screen == home ? geometry(for: screen).collapsedFrame(sideWidth: NotchLayout.wing) : nil
            return DockScreen(id: id(of: screen), frame: screen.frame, visible: screen.visibleFrame, notch: notch)
        }
    }

    /// The same after a restart and when displays are plugged in again.
    private static func id(of screen: NSScreen) -> String {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return "display-\(number)" }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
