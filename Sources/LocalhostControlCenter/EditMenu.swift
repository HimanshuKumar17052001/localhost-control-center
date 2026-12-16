import AppKit
import LCCCore

/// Command-A, C, V, X and Z in the panel's text fields. macOS finds these shortcuts in
/// the app's Edit menu, and an app without a menu bar has none unless it makes one. The
/// menu is never on screen. Quit, Hide and Close are left out on purpose: pressed while
/// the panel has the keyboard, they were meant for the app behind it.
@MainActor
enum EditMenu {
    static func make() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        // Of NSWindow, which declares neither of them.
        add(edit, "Undo", Selector(("undo:")), "z")
        add(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        add(edit, "Cut", #selector(NSText.cut(_:)), "x")
        add(edit, "Copy", #selector(NSText.copy(_:)), "c")
        add(edit, "Paste", #selector(NSText.paste(_:)), "v")
        add(edit, "Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift])
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")

        let main = NSMenu()
        // macOS takes the first one for the app's own menu.
        main.addItem(NSMenuItem())
        main.items[0].submenu = NSMenu()
        main.addItem(NSMenuItem(title: edit.title, action: nil, keyEquivalent: ""))
        main.items[1].submenu = edit
        return main
    }

    /// Without a target, an item goes to the text being edited, and is off without one.
    private static func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) {
        menu.addItem(withTitle: title, action: action, keyEquivalent: key).keyEquivalentModifierMask = modifiers
    }
}

/// The text fields' part of every shortcut and of a field's own menu: both pass here.
///
/// - A paste that is too long is turned down before the text is in the field, where macOS
///   would measure all of it while the panel stands still.
/// - After an undo the field tells its owner. macOS does not: an empty field would still
///   run the command that Command-Z took out of it.
final class PanelApplication: NSApplication {
    /// Asked about what the run box would hold; it says why when it does not take it.
    var runBoxRefuses: (String) -> Bool = { _ in false }

    override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        guard let editor = keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSTextField else {
            return super.sendAction(action, to: target, from: sender)
        }
        switch action {
        case #selector(NSText.paste(_:)), #selector(NSTextView.pasteAsPlainText(_:)):
            if let text = NSPasteboard.general.string(forType: .string), refuses(text, editor, isRunBox: PanelApplication.isRunBox(field)) { return true }
            return super.sendAction(action, to: target, from: sender)
        case Selector(("undo:")), Selector(("redo:")):
            let done = super.sendAction(action, to: target, from: sender)
            editor.didChangeText()
            return done
        default:
            return super.sendAction(action, to: target, from: sender)
        }
    }

    /// The run box's text while it has the keyboard.
    static var runBoxEditor: NSTextView? {
        guard let editor = NSApp?.keyWindow?.firstResponder as? NSTextView, let field = editor.delegate as? NSTextField, isRunBox(field) else { return nil }
        return editor
    }

    /// The only field of several lines.
    static func isRunBox(_ field: NSTextField) -> Bool { field.cell?.wraps == true }

    private func refuses(_ text: String, _ editor: NSTextView, isRunBox: Bool) -> Bool {
        let after = (editor.string as NSString).replacingCharacters(in: editor.selectedRange(), with: text)
        if isRunBox { return runBoxRefuses(after) }
        guard QuickCommand.tooLong(after) != nil else { return false }
        NSSound.beep()
        return true
    }
}
