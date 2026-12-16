import AppKit
import LCCCore
import XCTest
@testable import LocalhostControlCenter

/// What the mouse does to the widget, with made-up events on a window that is never shown.
@MainActor
final class WidgetMoverTests: XCTestCase {
    private var window: NSWindow!
    private var mover: WidgetMover!
    private var log: [String] = []

    override func setUp() async throws {
        await MainActor.run {
            window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 200, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            log = []
            mover = WidgetMover()
            mover.window = window
            mover.handle = { CGRect(x: 100, y: 100, width: 200, height: 200) }
            mover.onPress = { [unowned self] in log.append("press") }
            mover.onLift = { [unowned self] in log.append("lift") }
            mover.onMove = { [unowned self] _ in if log.last != "move" { log.append("move") } }
            mover.onDrop = { [unowned self] in log.append($0 == nil ? "back" : "drop") }
        }
    }

    /// `x` and `y` in the window. True when the app's views get the event, too.
    @discardableResult
    private func send(_ type: NSEvent.EventType, _ x: CGFloat = 50, _ y: CGFloat = 50) throws -> Bool {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        return mover.handle(event) != nil
    }

    func testAClickThatWobblesIsStillAClick() throws {
        XCTAssertTrue(try send(.leftMouseDown))
        XCTAssertTrue(try send(.leftMouseDragged, 53, 52))
        XCTAssertTrue(try send(.leftMouseUp, 53, 52))
        XCTAssertEqual(log, ["press"])
    }

    func testADragLiftsMovesAndDrops() throws {
        try send(.leftMouseDown)
        XCTAssertFalse(try send(.leftMouseDragged, 80, 50), "no button under it sees the drag")
        XCTAssertFalse(try send(.leftMouseDragged, 150, 50))
        XCTAssertFalse(try send(.leftMouseUp, 150, 50))
        XCTAssertEqual(log, ["press", "lift", "move", "drop"])
    }

    /// The screen locked or a dialog opened: the app never hears that the button went up.
    func testAReleaseThatNeverCameDoesNotLeaveItHanging() throws {
        for next in [NSEvent.EventType.mouseMoved, .leftMouseDown] {
            log = []
            try send(.leftMouseDown)
            try send(.leftMouseDragged, 90, 50)
            try send(next)
            XCTAssertEqual(log, ["press", "lift", "move", "drop"], "it lands where it is")
            log = []
            try send(.leftMouseUp)
            try send(.leftMouseDown)
            try send(.leftMouseDragged, 90, 50)
            try send(.leftMouseUp)
            XCTAssertEqual(log, ["press", "lift", "move", "drop"], "and can be moved again")
        }
    }

    func testEscPutsItBackAndTheRestOfTheDragDoesNothing() throws {
        try send(.leftMouseDown)
        try send(.leftMouseDragged, 90, 50)
        let esc = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        XCTAssertNil(mover.handle(esc))
        try send(.leftMouseDragged, 190, 50)
        XCTAssertFalse(try send(.leftMouseUp, 190, 50))
        XCTAssertEqual(log, ["press", "lift", "move", "back"])
        XCTAssertNotNil(mover.handle(esc), "a key is nobody's business when nothing moves")
    }

    func testLettingGoOfItWithoutADrop() throws {
        try send(.leftMouseDown)
        try send(.leftMouseDragged, 90, 50)
        mover.abandon()
        try send(.leftMouseUp, 90, 50)
        XCTAssertEqual(log, ["press", "lift", "move"])
    }

    func testAPressElsewhereMovesNothing() throws {
        mover.handle = { nil }
        try send(.leftMouseDown)
        XCTAssertTrue(try send(.leftMouseDragged, 150, 50))
        XCTAssertTrue(try send(.leftMouseUp, 150, 50))
        XCTAssertEqual(log, [])
    }
}
