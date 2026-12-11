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
    /// Icon and text wings on each side of the notch when collapsed.
    static let collapsedWing: CGFloat = 70
    /// Wings while a flash is showing.
    static let flashWing: CGFloat = 150
    /// Height of the message line below the notch while flashing.
    static let flashLineHeight: CGFloat = 30
    static let expandedSize = CGSize(width: 520, height: 340)
    static let animationDuration: TimeInterval = 0.2

    static func cornerRadius(for mode: NotchMode) -> CGFloat {
        switch mode {
        case .collapsed: return 9
        case .flashing: return 14
        case .expanded: return 20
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
