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

    /// A toast waits while the pointer is on it. Opened and closed again with the pointer
    /// elsewhere, the panel left it waiting for good.
    func testAClosedPanelSaysThatThePointerIsGone() {
        let monitor = HoverMonitor()
        var (inside, expanded, changes) = (true, false, [Bool]())
        monitor.hitRects = { inside ? [CGRect(x: -100_000, y: -100_000, width: 200_000, height: 200_000)] : [] }
        monitor.isExpanded = { expanded }
        monitor.isButtonDown = { true }
        monitor.onInsideChange = { changes.append($0) }
        monitor.mouseMoved()
        XCTAssertEqual(changes, [true])
        expanded = true
        monitor.stateDidChange(expanded: true)
        inside = false
        monitor.mouseMoved()
        XCTAssertEqual(changes, [true], "open, the panel is what matters")
        expanded = false
        monitor.stateDidChange(expanded: false)
        XCTAssertEqual(changes, [true, false])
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

    /// Dropped at its place, the widget is under the pointer: it opens when the pointer
    /// comes back, not by itself.
    func testAWidgetThatWasJustMovedWaitsForThePointerToLeave() {
        let monitor = HoverMonitor()
        var (inside, expands) = (true, 0)
        monitor.hitRects = { inside ? [CGRect(x: -100_000, y: -100_000, width: 200_000, height: 200_000)] : [] }
        monitor.onExpand = { expands += 1 }
        func move() {
            monitor.mouseMoved()
            RunLoop.main.run(until: Date().addingTimeInterval(HoverMonitor.expandDelay + 0.2))
        }
        monitor.isSuspended = true
        move()
        XCTAssertEqual(expands, 0, "in the hand")
        monitor.isSuspended = false
        move()
        XCTAssertEqual(expands, 0, "just dropped")
        inside = false
        move()
        inside = true
        monitor.mouseMoved()
        monitor.pressed()
        RunLoop.main.run(until: Date().addingTimeInterval(HoverMonitor.expandDelay + 0.2))
        XCTAssertEqual(expands, 0, "pressed: a click or a move begins")
        var down = true
        monitor.isButtonDown = { down }
        move()
        XCTAssertEqual(expands, 0, "a press that wobbles opens nothing")
        down = false
        move()
        XCTAssertEqual(expands, 1)
    }
}
