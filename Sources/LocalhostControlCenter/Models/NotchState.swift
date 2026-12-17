import CoreGraphics
import Combine
import Foundation
import LCCCore

/// Sizes of the notch, the toast and the panel, in points.
enum NotchLayout {
    /// Wing beside the notch on each side when collapsed, flare included.
    static let wing: CGFloat = 52
    /// Concave flare where the strip meets the top edge of the screen.
    static let flare: CGFloat = 6
    /// Width of the open panel.
    static let panelWidth: CGFloat = 352
    /// Widest a toast gets before its command line is cut in the middle.
    static let maxToastWidth: CGFloat = 340
    /// Tallest the scrolling part of the panel gets before it scrolls.
    static let maxViewportHeight: CGFloat = 468
    static let rowHeight: CGFloat = 36
    /// The one notch window: the widest and tallest the outline gets (springs
    /// overshoot a little) plus room for the shadow. Transparent pixels pass
    /// clicks through to the windows and menu bar below.
    static let windowSize = CGSize(width: 408, height: 660)
    /// The outline never grows past this, whatever the content reports.
    static let maxOutlineHeight: CGFloat = 600
}

/// A request to scroll the panel to a section. The token makes a second click on
/// the same link scroll again.
struct ScrollRequest: Equatable {
    var tab: PanelTab
    var token = UUID()
}

/// Shared UI state of the notch and the panel.
@MainActor
final class NotchState: ObservableObject {
    /// What the user asked for (hover, click, menu, Esc).
    @Published var isExpanded = false
    @Published var scrollRequest: ScrollRequest?
    /// A real one; else the app draws it.
    @Published var hasNotch = false
    /// Width of the current toast's body; its content is laid out at exactly this width.
    @Published var toastWidth: CGFloat = 240
    @Published var geometry = SilhouetteTargets.Geometry(
        notchWidth: NotchGeometry.fakeNotchWidth, notchHeight: NotchGeometry.minimumFakeNotchHeight,
        menuBarHeight: 24, wing: NotchLayout.wing, flare: NotchLayout.flare
    )

    /// The edge the widget is at; nil in the notch.
    @Published var edge: WidgetPlace.Edge?
    /// The panel stands on the pill there and grows up.
    @Published var growsUp = false
    /// The room it has there.
    @Published var panelHeightLimit = CGFloat.infinity

    var notchHeight: CGFloat { geometry.notchHeight }
    var menuBarHeight: CGFloat { geometry.menuBarHeight }
    var stripWidth: CGFloat { geometry.notchWidth + 2 * geometry.wing }

    /// Opens the panel, at a section if one is named; a collapsed section expands.
    func expand(tab: PanelTab? = nil) {
        if let tab {
            SectionFolds.shared.expand(tab)
            scrollRequest = ScrollRequest(tab: tab)
        }
        if !isExpanded { isExpanded = true }
    }

    func collapse() {
        #if DEBUG
        // Screenshots, in a debug build only: `-demoKeepsPanelOpen YES` keeps the panel
        // open while the pointer is elsewhere.
        if UserDefaults.standard.bool(forKey: "demoKeepsPanelOpen") { return }
        #endif
        if isExpanded { isExpanded = false }
    }

    func toggle() {
        isExpanded.toggle()
    }

    /// Scrolls to a section (a header link): a collapsed one expands, since the user
    /// asked to see it.
    func jump(to tab: PanelTab) {
        SectionFolds.shared.expand(tab)
        scrollRequest = ScrollRequest(tab: tab)
    }
}
