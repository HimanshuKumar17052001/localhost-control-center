import AppKit
import LCCCore

/// Posted by the Commands section's setup note; the app delegate runs `ZshrcSetupFlow.setUp()`.
let zshHookSetupRequested = Notification.Name("dev.localhostcontrolcenter.app.zshHookSetup")

/// Asks before the app adds the hook's line to ~/.zshrc or takes it out, then says what
/// it did and where the copy of the old file is. Nothing changes without a click on the
/// dialog's button; Cancel and Esc leave the file alone.
@MainActor
enum ZshrcSetupFlow {
    static var zshrcPath: String { (NSHomeDirectory() as NSString).appendingPathComponent(".zshrc") }

    static func setUp() {
        if ZshrcEditor.zdotdirIsSet() {
            inform("~/.zshrc was not changed", "~/.zshenv sets ZDOTDIR, so zsh reads a .zshrc in another folder. Choose Copy zsh Hook Setup and add the line to that file.")
            return
        }
        if let failure = HookInstaller.install() {
            inform("The hook could not be installed", failure)
            return
        }
        switch ZshrcEditor.state(of: zshrcPath) {
        case .setUp:
            inform("~/.zshrc already has the hook's line", "Open a new terminal tab: it reports to the app at once.")
        case .problem(let reason):
            inform("~/.zshrc was not changed", reason)
        case .otherLine(let lines):
            let them = lines.count == 1 ? "it" : "them"
            confirm(
                "Replace the hook line in ~/.zshrc?",
                "~/.zshrc \(ZshrcEditor.describe(lines)) mentions the hook but is not its line, for example because its quotes turned curly when it was copied:\n\n\(preview(lines))\n\nThe app takes \(them) out and adds the right line at the end. A copy of the file is saved first.",
                button: "Replace"
            ) { try ZshrcEditor.addHook(to: zshrcPath, replacingOtherLines: true) }
        case .missing, .notSetUp:
            confirm(
                "Add the hook line to ~/.zshrc?",
                "The app adds a comment and this line at the end of ~/.zshrc, so new terminal tabs report long and failed commands:\n\n\(HookSetup.zshrcLine)\n\nA copy of the file is saved first. Remove zsh Hook in the menu takes the line out again.",
                button: "Add Line"
            ) { try ZshrcEditor.addHook(to: zshrcPath) }
        }
    }

    static func remove() {
        confirm(
            "Remove the hook line from ~/.zshrc?",
            "The app takes out its comment and the hook's line, nothing else. A copy of the file is saved first. Terminal tabs already open keep reporting until they close.",
            button: "Remove Line"
        ) { try ZshrcEditor.removeHook(from: zshrcPath) }
    }

    // MARK: - Dialogs

    private static func confirm(_ title: String, _ text: String, button: String, change: () throws -> String?) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            let backup = try change()
            let copy = backup.map { "\n\nThe file as it was is saved as \(tilde($0))." } ?? ""
            inform("Done", "Open a new terminal tab to use the change; tabs already open are not affected.\(copy)")
        } catch {
            inform("~/.zshrc was not changed", error.localizedDescription)
        }
    }

    private static func inform(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    /// The numbered lines as they are in the file, shortened.
    private static func preview(_ lines: [Int]) -> String {
        guard let text = try? String(contentsOfFile: zshrcPath, encoding: .utf8) else { return "" }
        let all = text.components(separatedBy: "\n")
        return lines.prefix(3).compactMap { number in
            guard number - 1 < all.count else { return nil }
            let line = all[number - 1].trimmingCharacters(in: .whitespaces)
            return "\(number): \(line.count > 160 ? String(line.prefix(160)) + "…" : line)"
        }.joined(separator: "\n")
    }

    private static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
