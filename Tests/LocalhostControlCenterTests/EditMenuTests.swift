import AppKit
import SwiftUI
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

    /// In the run box, as a paste arrives: a whole log must neither freeze the panel nor be
    /// one Return away from running.
    func testTheRunBoxTakesNoWholeLog() throws {
        let store = QuickRunStore(home: "/tmp", records: NSTemporaryDirectory() + "lcc-runs-\(UUID().uuidString).json")
        store.open()
        let window = NSPanel(contentRect: NSRect(x: -3000, y: -3000, width: 340, height: 600), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: RunBox(store: store).frame(width: 340, height: 600))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func spin() { RunLoop.main.run(until: Date() + 0.1) }
        spin()
        // The field may be a new one after each step.
        func editor() throws -> NSTextView {
            let field = try XCTUnwrap(textField(in: window.contentView))
            XCTAssertTrue(PanelApplication.isRunBox(field))
            if field.currentEditor() == nil { window.makeFirstResponder(field) }
            return try XCTUnwrap(field.currentEditor() as? NSTextView)
        }
        func insert(_ text: String) throws {
            let editor = try editor()
            editor.insertText(text, replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
            spin()
        }

        try insert("git status")
        XCTAssertEqual(store.command, "git status")
        try insert((1...400).map { "\nline \($0)" }.joined())
        XCTAssertEqual(store.command, "git status", "what was there stays")
        XCTAssertEqual(try editor().string, "git status", "and shows")
        XCTAssertEqual(store.refused?.message, "That would be 401 lines, and this box takes up to 200. Save it as a file and run that instead.")
        try insert(" -s")
        XCTAssertEqual(store.command, "git status -s")

        store.browse()
        spin()
        XCTAssertFalse(PanelApplication.isRunBox(try XCTUnwrap(textField(in: window.contentView))), "a field of one line")
    }

    private func textField(in view: NSView?) -> NSTextField? {
        (view as? NSTextField) ?? view?.subviews.lazy.compactMap { self.textField(in: $0) }.first
    }

    private func shortcut(_ item: NSMenuItem) -> String {
        let flags = item.keyEquivalentModifierMask
        return (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + item.keyEquivalent
    }
}
