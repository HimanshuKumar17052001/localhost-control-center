import AppKit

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
