import CoreGraphics
import XCTest
@testable import LCCCore

final class WidgetDockTests: XCTestCase {
    /// A 1470x956 display with a 33pt menu bar and a 64pt Dock.
    private let visible = CGRect(x: 0, y: 64, width: 1470, height: 859)
    private let notch = CGRect(x: 594, y: 924, width: 283, height: 32)
    private var main: DockScreen { DockScreen(id: "main", frame: CGRect(x: 0, y: 0, width: 1470, height: 956), visible: visible, notch: notch, hasNotch: true, isHome: true) }
    /// A monitor without a notch beside it, with a 30pt menu bar.
    private var other: DockScreen { monitor(isHome: false) }
    private func monitor(isHome: Bool) -> DockScreen {
        let frame = CGRect(x: 1470, y: 0, width: 1920, height: 1080)
        let geometry = NotchGeometry(screenFrame: frame, safeAreaTop: 0, auxiliaryTopLeftWidth: nil, auxiliaryTopRightWidth: nil, menuBarHeight: 30)
        return DockScreen(id: "other", frame: frame, visible: CGRect(x: 1470, y: 0, width: 1920, height: 1050), notch: geometry.collapsedFrame(sideWidth: 52), hasNotch: false, isHome: isHome)
    }

    private func layout(_ edge: WidgetPlace.Edge, _ along: CGFloat, visible: CGRect? = nil) -> DockLayout {
        DockLayout(edge: edge, along: along, visible: visible ?? self.visible, windowSize: CGSize(width: 408, height: 660), panelWidth: 352)
    }

    func testAPlaceIsKeptAsText() {
        for place in [WidgetPlace.notch, .topCenter(screen: "37D8832A-2D66"), .edge(.right, along: 0.42, screen: "37D8832A-2D66"), .edge(.top, along: 0, screen: "x")] {
            XCTAssertEqual(WidgetPlace(text: place.text), place)
        }
        for text in ["", "center", "center a b", "right", "right x y", "middle 0.5 x", "right nan x", "right 0.5 a b"] { XCTAssertNil(WidgetPlace(text: text), text) }
        XCTAssertEqual(WidgetPlace(text: "left 7 x"), .edge(.left, along: 1, screen: "x"))
    }

    /// Wherever it is, the pill, the toast and the tallest panel are on the screen, clear of
    /// the menu bar and the Dock, and in the window that draws them.
    func testEverythingStaysOnTheScreenAtEveryPlace() {
        for area in [visible, CGRect(x: 0, y: 70, width: 1024, height: 504), CGRect(x: -1280, y: 200, width: 1280, height: 660), CGRect(x: 0, y: 0, width: 5120, height: 2850)] {
            for edge in WidgetPlace.Edge.allCases {
                for step in 0...20 {
                    let layout = layout(edge, CGFloat(step) / 20, visible: area)
                    let inside = area.insetBy(dx: DockLayout.gap - 0.01, dy: DockLayout.gap - 0.01)
                    let window = CGRect(x: 0, y: 0, width: 408, height: 660)
                    var shapes = [layout.pillShape, layout.toastShape(CGSize(width: 340, height: 80)), layout.toastShape(CGSize(width: 180, height: 44))]
                    shapes += [120, 400, 900].map { layout.panelShape(contentHeight: $0) }
                    for shape in shapes {
                        guard let rect = shape.floatingRect else { return XCTFail("no rectangle") }
                        XCTAssertTrue(window.contains(rect), "\(edge) \(step): \(rect) is cut by the window")
                        XCTAssertTrue(inside.contains(layout.onScreen(rect)), "\(edge) \(step): \(layout.onScreen(rect)) is off \(area)")
                        XCTAssertEqual(shape.hitRects(windowFrame: layout.windowFrame), [layout.onScreen(rect)])
                    }
                    // The panel opens where the pill is, not beside it.
                    for height in [60, 203, 900] {
                        let panel = layout.panelShape(contentHeight: CGFloat(height)).floatingRect!
                        XCTAssertTrue(panel.insetBy(dx: -0.01, dy: -0.01).contains(layout.pill), "\(edge) \(step) \(height)")
                    }
                }
            }
        }
    }

    func testThePanelGrowsAwayFromItsEdge() {
        XCTAssertFalse(layout(.right, 0.1).growsUp)
        XCTAssertTrue(layout(.right, 0.9).growsUp)
        XCTAssertFalse(layout(.top, 0.2).growsUp)
        XCTAssertTrue(layout(.bottom, 0.2).growsUp)
        for (edge, along) in [(WidgetPlace.Edge.right, 0.1), (.left, 0.9), (.bottom, 0.5), (.top, 0.5)] {
            let layout = layout(edge, along)
            let short = layout.panelShape(contentHeight: 200).floatingRect!, tall = layout.panelShape(contentHeight: 500).floatingRect!
            XCTAssertEqual(short.minX, tall.minX)
            XCTAssertEqual(layout.growsUp ? short.maxY : short.minY, layout.growsUp ? tall.maxY : tall.minY, "the side at the pill stays")
        }
    }

    func testItLandsAtTheNearestEdgeOfTheScreenUnderThePointer() {
        func landing(_ x: CGFloat, _ y: CGFloat) -> WidgetPlace { .landing(at: CGPoint(x: x, y: y), screens: [main, other]) }
        func edge(_ place: WidgetPlace) -> String {
            if case .edge(let edge, _, let screen) = place { return "\(edge) \(screen)" }
            return "notch"
        }
        XCTAssertEqual(edge(landing(40, 500)), "left main")
        XCTAssertEqual(edge(landing(1400, 500)), "right main")
        XCTAssertEqual(edge(landing(700, 120)), "bottom main")
        XCTAssertEqual(edge(landing(200, 880)), "top main")
        XCTAssertEqual(edge(landing(735, 955)), "notch")
        XCTAssertEqual(edge(landing(560, 850)), "notch", "near it is enough")
        XCTAssertEqual(edge(landing(3300, 500)), "right other")
        XCTAssertEqual(edge(landing(1900, 1079)), "top other")
        XCTAssertEqual(edge(landing(700, 5)), "bottom main", "over the Dock")
        XCTAssertEqual(WidgetPlace.landing(at: .zero, screens: []), .notch)
    }

    /// A pill there would float below the menu bar with a gap above it. It is the notch the
    /// app draws, at the very top, like on a Mac whose only display has none.
    func testTheTopCenterOfAScreenWithoutANotchIsADrawnOne() {
        let point = { (x: CGFloat, y: CGFloat) in WidgetPlace.landing(at: CGPoint(x: x, y: y), screens: [self.main, self.other]) }
        for (x, y) in [(2430, 1079), (2430, 1000), (2330, 1040), (2560, 960)] as [(CGFloat, CGFloat)] { XCTAssertEqual(point(x, y), .topCenter(screen: "other"), "\(x) \(y)") }
        XCTAssertEqual(point(2430, 800), .topCenter(screen: "other"), "also let go further down, when the top is the nearest edge")
        for x in [2200, 2660] as [CGFloat] {
            guard case .edge(.top, _, "other") = point(x, 1040) else { return XCTFail("beside it is the edge") }
        }
        XCTAssertEqual(other.notch.maxY, 1080, "at the top of the screen, not below the menu bar")
        XCTAssertEqual(other.notch.midX, 2430)
        XCTAssertEqual(WidgetPlace.landing(at: CGPoint(x: 2430, y: 1060), screens: [monitor(isHome: true)]), .notch, "on the only display it is the default place")
    }

    /// Where it was left by an earlier version, and what is plugged in now.
    func testWhereAPlaceShows() {
        let screens = [main, other]
        XCTAssertEqual(WidgetPlace(text: "top 0.4995 other")?.shown(on: screens), .topCenter(screen: "other"), "0.7.0 floated there")
        for text in ["top 0.2000 other", "top 0.8000 other", "bottom 0.5000 other", "right 0.5000 other", "top 0.5000 main", "notch", "center other"] {
            XCTAssertEqual(WidgetPlace(text: text)?.shown(on: screens).text, text)
        }
        for text in ["center other", "top 0.5000 other", "right 0.3000 other"] { XCTAssertEqual(WidgetPlace(text: text)?.shown(on: [main]), .notch, "unplugged") }
        XCTAssertEqual(WidgetPlace.topCenter(screen: "other").shown(on: [monitor(isHome: true)]), .notch, "the lid is closed")
    }

    func testWhatTheMenuOffers() {
        func titles(_ screen: DockScreen, _ screens: [DockScreen]) -> [String] { WidgetPlace.choices(on: screen, screens: screens).map(\.title) }
        XCTAssertEqual(titles(main, [main, other]), ["Notch", "Top Edge", "Left Edge", "Right Edge", "Bottom Edge"])
        XCTAssertEqual(titles(other, [main, other]), ["Notch", "Top Center", "Left Edge", "Right Edge", "Bottom Edge"])
        XCTAssertEqual(titles(monitor(isHome: true), [monitor(isHome: true)]), ["Top Center", "Left Edge", "Right Edge", "Bottom Edge"])
        var second = other
        second.id = "second"
        XCTAssertEqual(titles(second, [monitor(isHome: true), second]).prefix(2), ["Top Center of Main Display", "Top Center"])
        // Each is where it says, and one of them is ticked wherever it is.
        for (screen, screens) in [(main, [main, other]), (other, [main, other])] {
            for (title, place) in WidgetPlace.choices(on: screen, screens: screens) {
                XCTAssertEqual(WidgetPlace(text: place.text), place)
                XCTAssertEqual(place.shown(on: screens), place, title)
                XCTAssertEqual(WidgetPlace.choices(on: screen, screens: screens).filter { $0.place.isSameEdge(as: place) }.count, 1, title)
            }
        }
    }

    /// It flies to a drawn notch as a pill and is the notch when it arrives.
    func testTheDrawnNotchIsAsWideAsThePill() {
        let g = SilhouetteTargets.Geometry(notchWidth: NotchGeometry.fakeNotchWidth, notchHeight: 30, menuBarHeight: 30, wing: 52, flare: 6, isDrawn: true)
        XCTAssertEqual(SilhouetteTargets.collapsed(g).neckWidth, DockLayout.flatPill.width)
        XCTAssertEqual(SilhouetteTargets.toast(g, contentSize: CGSize(width: 240, height: 42)).neckWidth, DockLayout.flatPill.width, "it keeps its numbers over a toast")
    }

    func testThePillLandsUnderThePointer() {
        for (point, edge) in [(CGPoint(x: 1460, y: 300), WidgetPlace.Edge.right), (CGPoint(x: 400, y: 70), .bottom), (CGPoint(x: 5, y: 700), .left), (CGPoint(x: 250, y: 915), .top)] {
            guard case .edge(edge, let along, _) = WidgetPlace.landing(at: point, screens: [main]) else { return XCTFail("\(edge)") }
            let layout = layout(edge, along)
            let pill = layout.onScreen(layout.pill)
            XCTAssertEqual(edge.isSide ? pill.midY : pill.midX, edge.isSide ? point.y : point.x, accuracy: 0.01, "\(edge)")
        }
        // At a corner it stops at the end of the edge.
        XCTAssertEqual(WidgetPlace.landing(at: CGPoint(x: 1469, y: 66), screens: [main]), .edge(.right, along: 1, screen: "main"))
    }

    /// The pill turns into the panel and back with the notch's springs: one shape in every
    /// frame, resting exactly where the layout says.
    func testThePillGrowsIntoThePanelAndBack() {
        for (edge, along) in [(WidgetPlace.Edge.right, 0.45), (.bottom, 0.1), (.left, 0.95)] {
            let layout = layout(edge, along)
            let pill = layout.pillShape, panel = layout.panelShape(contentHeight: 480)
            var animator = SilhouetteAnimator(resting: pill)
            animator.reset(to: pill, contentOpacity: 0, toastOpacity: 0, wingsOpacity: 1)
            XCTAssertEqual(animator.frame.params, pill)
            animator.transition(to: panel, contentOpacity: 1, toastOpacity: 0, wingsOpacity: 0, growing: true, now: 10)
            let opening = animator.trajectory(from: 10, interval: 1.0 / 120)
            XCTAssertEqual(opening.frames.last?.params, panel)
            XCTAssertLessThan(opening.duration, 1)
            let window = CGRect(x: 0, y: 0, width: 408, height: 660)
            for frame in opening.frames { XCTAssertTrue(window.contains(frame.params.floatingRect!), "\(edge): \(frame.params.floatingRect!)") }
            animator.catchUp(to: 12)
            animator.transition(to: pill, contentOpacity: 0, toastOpacity: 0, wingsOpacity: 1, growing: false, now: 12)
            let closing = animator.trajectory(from: 12, interval: 1.0 / 120)
            XCTAssertEqual(closing.frames.last?.params, pill)
            for frame in closing.frames {
                XCTAssertGreaterThanOrEqual(frame.params.bodyWidth, pill.bodyWidth - 0.01)
                XCTAssertGreaterThanOrEqual(frame.params.height, pill.height - 0.01)
            }
        }
    }

    func testWhatItIsDraggedBy() {
        let g = SilhouetteTargets.Geometry(notchWidth: 179, notchHeight: 32, menuBarHeight: 33, wing: 52, flare: 6)
        let window = CGRect(x: 531.5, y: 296, width: 408, height: 660)
        func handle(_ params: SilhouetteParams, open: Bool) -> CGRect? { params.handleRect(windowFrame: window, isOpen: open, grip: 34) }
        XCTAssertEqual(handle(SilhouetteTargets.collapsed(g), open: false), CGRect(x: 594, y: 924, width: 283, height: 32), "all of the resting notch")
        XCTAssertEqual(handle(SilhouetteTargets.expanded(g, width: 352, contentHeight: 400), open: true), CGRect(x: 594, y: 915, width: 283, height: 41), "the strip above the panel")
        let layout = layout(.right, 0.4)
        XCTAssertEqual(layout.pillShape.handleRect(windowFrame: layout.windowFrame, isOpen: false, grip: 34), layout.onScreen(layout.pill))
        let panel = layout.panelShape(contentHeight: 400)
        let grip = panel.handleRect(windowFrame: layout.windowFrame, isOpen: true, grip: 34)!
        XCTAssertEqual(grip.height, 34)
        XCTAssertEqual(grip.maxY, panel.hitRects(windowFrame: layout.windowFrame)[0].maxY, "its top, where the grabber is")
    }
}
