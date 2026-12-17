import CoreGraphics
import Foundation

/// Where the notch is on a screen, in AppKit screen coordinates (origin at the
/// bottom-left of the primary display, y grows upward). Screens without a notch
/// get a drawn one, a small tab at the top center.
public struct NotchGeometry: Equatable, Sendable {
    /// Between the wings of a drawn notch. There is no camera to go around, so the tab is
    /// only as wide as its numbers need, and leaves the menu bar to the menus.
    public static let fakeNotchWidth: CGFloat = 48
    public static let minimumFakeNotchHeight: CGFloat = 24

    public var screenFrame: CGRect
    public var hasNotch: Bool
    /// The hardware notch, or the middle of the drawn one.
    public var notchRect: CGRect
    /// Height of the menu bar band at the top of the screen (at least the notch height).
    public var menuBarHeight: CGFloat

    public var notchWidth: CGFloat { notchRect.width }
    public var notchHeight: CGFloat { notchRect.height }

    /// - Parameters:
    ///   - screenFrame: `NSScreen.frame`
    ///   - safeAreaTop: `NSScreen.safeAreaInsets.top` (0 on screens without a notch)
    ///   - auxiliaryTopLeftWidth: `NSScreen.auxiliaryTopLeftArea?.width`
    ///   - auxiliaryTopRightWidth: `NSScreen.auxiliaryTopRightArea?.width`
    ///   - menuBarHeight: `screen.frame.maxY - screen.visibleFrame.maxY`
    public init(
        screenFrame: CGRect,
        safeAreaTop: CGFloat,
        auxiliaryTopLeftWidth: CGFloat?,
        auxiliaryTopRightWidth: CGFloat?,
        menuBarHeight: CGFloat
    ) {
        self.screenFrame = screenFrame
        self.menuBarHeight = max(menuBarHeight, safeAreaTop, 0)

        if safeAreaTop > 0,
           let left = auxiliaryTopLeftWidth,
           let right = auxiliaryTopRightWidth,
           screenFrame.width - left - right > 0 {
            hasNotch = true
            // The left auxiliary area ends where the notch begins.
            notchRect = CGRect(
                x: screenFrame.minX + left,
                y: screenFrame.maxY - safeAreaTop,
                width: screenFrame.width - left - right,
                height: safeAreaTop
            )
        } else {
            hasNotch = false
            let width = min(NotchGeometry.fakeNotchWidth, screenFrame.width)
            let height = max(menuBarHeight, NotchGeometry.minimumFakeNotchHeight)
            notchRect = CGRect(
                x: screenFrame.midX - width / 2,
                y: screenFrame.maxY - height,
                width: width,
                height: height
            )
        }
    }

    /// The notch widened by `sideWidth` on each side, for the icon and text wings.
    public func collapsedFrame(sideWidth: CGFloat) -> CGRect {
        let frame = CGRect(
            x: notchRect.minX - sideWidth,
            y: notchRect.minY,
            width: notchRect.width + 2 * sideWidth,
            height: notchRect.height
        )
        return clampedToScreen(frame)
    }

    /// The collapsed frame widened to `sideWidth` per side and extended
    /// `extraHeight` below the notch, so a one-line message fits under it.
    public func flashFrame(sideWidth: CGFloat, extraHeight: CGFloat) -> CGRect {
        let frame = CGRect(
            x: notchRect.minX - sideWidth,
            y: notchRect.minY - max(extraHeight, 0),
            width: notchRect.width + 2 * sideWidth,
            height: notchRect.height + max(extraHeight, 0)
        )
        return clampedToScreen(frame)
    }

    /// The window everything is drawn in, hanging from the top edge, centered under the
    /// notch. It keeps its size on a screen that is shorter, since what it shows is laid out
    /// for that size from its top: the rest of it, which is empty, is past the bottom edge.
    public func expandedFrame(size: CGSize) -> CGRect {
        CGRect(x: notchRect.midX - size.width / 2, y: screenFrame.maxY - size.height, width: size.width, height: size.height)
    }

    /// The lowest the panel may reach, from the top of the screen.
    public func lowestPanelEdge(tallest: CGFloat) -> CGFloat {
        min(tallest, screenFrame.height - DockLayout.gap)
    }

    private func clampedToScreen(_ frame: CGRect) -> CGRect {
        var result = frame
        result.size.width = min(result.width, screenFrame.width)
        result.size.height = min(result.height, screenFrame.height)
        result.origin.x = min(max(result.minX, screenFrame.minX), screenFrame.maxX - result.width)
        result.origin.y = min(max(result.minY, screenFrame.minY), screenFrame.maxY - result.height)
        return result
    }
}
