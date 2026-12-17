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
        // visibleFrame excludes the menu bar unless it is hidden, as over a full-screen app;
        // then it is as high as it was last seen on this display. The status bar thickness
        // covers a bar that was never seen, so the panel never slides under it.
        let key = "\(id(of: screen)) \(screen.frame.size)"
        let bar = screen.frame.maxY - screen.visibleFrame.maxY
        // While displays change, the two can be of different moments: no menu bar is that high.
        if bar < 60 { seenBars[key] = max(bar, seenBars[key] ?? 0) }
        return max(bar, NSStatusBar.system.thickness, seenBars[key] ?? 0)
    }

    @MainActor private static var seenBars: [String: CGFloat] = [:]

    /// Used when no screen is reported at all (e.g. no window server connection).
    static let fallback = NotchGeometry(
        screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        safeAreaTop: 0,
        auxiliaryTopLeftWidth: nil,
        auxiliaryTopRightWidth: nil,
        menuBarHeight: 24
    )

    /// The notch the widget is in, or comes back to: the one of its place's display when that
    /// is a top center, else the one it has by default.
    @MainActor
    static func geometry(for place: WidgetPlace) -> NotchGeometry {
        var screen = targetScreen()
        if case .topCenter(let wanted) = place { screen = NSScreen.screens.first { id(of: $0) == wanted } ?? screen }
        return screen.map(geometry(for:)) ?? fallback
    }

    /// Every display, for moving the widget.
    @MainActor
    static func dockScreens() -> [DockScreen] {
        let home = targetScreen()
        return NSScreen.screens.map { screen in
            let geometry = geometry(for: screen)
            return DockScreen(
                id: id(of: screen), frame: screen.frame, visible: screen.visibleFrame,
                notch: geometry.collapsedFrame(sideWidth: NotchLayout.wing), hasNotch: geometry.hasNotch, isHome: screen == home
            )
        }
    }

    /// The same after a restart and when displays are plugged in again.
    private static func id(of screen: NSScreen) -> String {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return "display-\(number)" }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
