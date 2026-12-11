import CoreGraphics
import Combine
import Foundation
import LCCCore

/// What the notch panel currently shows. The window controller sets it together
/// with the panel frame so SwiftUI content and window size change in step.
enum NotchMode: Equatable {
    case collapsed
    case flashing(FlashAlert)
    case expanded
}

/// Sizes of the three panel states, in points.
enum NotchLayout {
    /// Wings on each side of the notch when collapsed. The wing includes the
    /// top flare (`outline(for: .collapsed, ...).top`), so about 46pt per side
    /// shows the icon and the port count, and less of the menu bar is covered.
    static let collapsedWing: CGFloat = 52
    /// Wings while a flash is showing.
    static let flashWing: CGFloat = 150
    /// Height of the message line below the notch while flashing.
    static let flashLineHeight: CGFloat = 30
    /// 2 x 22pt of shoulders and ears plus a 492pt body.
    static let expandedSize = CGSize(width: 536, height: 340)
    static let animationDuration: TimeInterval = 0.26
    /// Cubic bezier control points of the ease-out curve shared by the SwiftUI
    /// content change and the window frame animation, so both move together.
    static let timingCurve: (c0x: Double, c0y: Double, c1x: Double, c1y: Double) = (0.2, 0.9, 0.25, 1.0)

    /// The notch outline in each mode. The flash and expanded panels reach
    /// below the notch, so a strip covers the menu-bar band beside the notch
    /// (`notchHeight` tall) and the ears curve out of the bottom of that band.
    /// In a full-screen space the band is black and the panel's visible edge
    /// starts there, so that is where the curve has to be. The collapsed strip
    /// is only as tall as the notch, so its ears start at the screen edge.
    static func outline(for mode: NotchMode, notchHeight: CGFloat) -> NotchOutline.Metrics {
        switch mode {
        case .collapsed:
            return NotchOutline.Metrics(top: 6, bottom: 12)
        case .flashing:
            return NotchOutline.Metrics(top: 8, bottom: 18, band: notchHeight, shoulder: 6)
        case .expanded:
            return NotchOutline.Metrics(top: 14, bottom: 28, band: notchHeight, shoulder: 8)
        }
    }
}

/// Shared UI state of the notch panel.
@MainActor
final class NotchState: ObservableObject {
    /// What the user asked for (hover, click, menu). The controller derives `mode` from it.
    @Published var isExpanded = false
    @Published var selectedTab: PanelTab = .ports
    @Published var mode: NotchMode = .collapsed
    @Published var hasNotch = false
    @Published var notchSize = CGSize(width: NotchGeometry.fakeNotchWidth, height: NotchGeometry.minimumFakeNotchHeight)

    func expand(tab: PanelTab? = nil) {
        if let tab { selectedTab = tab }
        if !isExpanded { isExpanded = true }
    }

    func collapse() {
        if isExpanded { isExpanded = false }
    }

    func toggle() {
        isExpanded.toggle()
    }
}
