import AppKit
import XCTest
@testable import LocalhostControlCenter

/// What the shortcuts do in the running app is checked by Tests/keys on GitHub's Macs.
@MainActor
final class EditMenuTests: XCTestCase {
    private var items: [NSMenuItem] { EditMenu.make().items.flatMap { $0.submenu?.items ?? [] }.filter { !$0.isSeparatorItem } }

    func testTheShortcutsOfEveryTextField() {
        let found = Dictionary(uniqueKeysWithValues: items.map { (shortcut($0), $0.action.map(NSStringFromSelector) ?? "") })
        XCTAssertEqual(found, ["⌘a": "selectAll:", "⌘c": "copy:", "⌘v": "paste:", "⌘x": "cut:", "⌘z": "undo:", "⇧⌘z": "redo:", "⌥⇧⌘v": "pasteAsPlainText:"])
    }

    func testTheyActOnTheTextBeingEdited() {
        XCTAssertTrue(items.allSatisfy { $0.target == nil })
        XCTAssertTrue(EditMenu.make().items.allSatisfy { $0.submenu?.autoenablesItems == true }, "off without a text, so a row's own Command-C still works")
    }

    private func shortcut(_ item: NSMenuItem) -> String {
        let flags = item.keyEquivalentModifierMask
        return (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + item.keyEquivalent
    }
}
