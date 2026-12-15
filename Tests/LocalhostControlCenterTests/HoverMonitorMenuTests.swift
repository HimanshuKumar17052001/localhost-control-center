import AppKit
import XCTest
@testable import LocalhostControlCenter

/// A menu opened from the panel keeps the panel open while the pointer is on the
/// menu, outside the panel; when the menu closes, the panel closes as usual.
@MainActor
final class HoverMonitorMenuTests: XCTestCase {
    func testTheOpenPanelWaitsForAMenuToClose() {
        let monitor = HoverMonitor()
        var inside = true
        var collapses = 0
        // A rect around the pointer wherever it is, or none: inside, or outside.
        monitor.hitRects = { inside ? [CGRect(x: -100_000, y: -100_000, width: 200_000, height: 200_000)] : [] }
        monitor.isExpanded = { true }
        monitor.onCollapse = { collapses += 1 }
        monitor.start()
        defer { monitor.stop() }
        monitor.stateDidChange(expanded: true)

        let menu = NSMenu()
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        inside = false
        monitor.mouseMoved()
        RunLoop.main.run(until: Date().addingTimeInterval(HoverMonitor.collapseDelay + 0.4))
        XCTAssertEqual(collapses, 0, "the pointer is on the menu: the panel stays")

        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        RunLoop.main.run(until: Date().addingTimeInterval(HoverMonitor.collapseDelay + 0.4))
        XCTAssertEqual(collapses, 1, "the menu closed with the pointer outside: the panel closes")
    }

    func testAPanelThatOpensIsNotHeldByAnEarlierMenu() {
        let monitor = HoverMonitor()
        var inside = true
        var collapses = 0
        monitor.hitRects = { inside ? [CGRect(x: -100_000, y: -100_000, width: 200_000, height: 200_000)] : [] }
        monitor.isExpanded = { true }
        monitor.onCollapse = { collapses += 1 }
        monitor.start()
        defer { monitor.stop() }

        // A menu whose end was never announced, then the panel opens.
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())
        monitor.stateDidChange(expanded: true)
        inside = false
        monitor.mouseMoved()
        RunLoop.main.run(until: Date().addingTimeInterval(HoverMonitor.collapseDelay + 0.4))
        XCTAssertEqual(collapses, 1)
    }

    func testThePanelStaysWhileTheUserTypesInIt() {
        let monitor = HoverMonitor()
        var (inside, typing, collapses) = (true, true, 0)
        monitor.hitRects = { inside ? [CGRect(x: -100_000, y: -100_000, width: 200_000, height: 200_000)] : [] }
        monitor.isExpanded = { true }
        monitor.holdsOpen = { typing }
        monitor.onCollapse = { collapses += 1 }
        monitor.start()
        defer { monitor.stop() }
        monitor.stateDidChange(expanded: true)
        inside = false
        monitor.mouseMoved()
        RunLoop.main.run(until: Date().addingTimeInterval(HoverMonitor.collapseDelay + 0.2))
        XCTAssertEqual(collapses, 0)
        typing = false
        monitor.mouseMoved()
        RunLoop.main.run(until: Date().addingTimeInterval(HoverMonitor.collapseDelay + 0.2))
        XCTAssertEqual(collapses, 1)
    }
}
