import Combine
import SwiftUI

/// Whether the panel is being used from the keyboard: from the first Tab until the
/// pointer moves or the panel closes. Only then does keyboard focus on a row reveal
/// its actions, so the focus the panel takes when the pointer enters it changes
/// nothing on screen. Observed by the rows only, not by the panel, so it never
/// re-renders the panel while it opens.
@MainActor
final class KeyboardNavigation: ObservableObject {
    static let shared = KeyboardNavigation()

    @Published private(set) var isActive = false

    func begin() {
        if !isActive { isActive = true }
    }

    func end() {
        if isActive { isActive = false }
    }

    /// True when Tab has put keyboard focus on a row or on one of its buttons.
    func reveals(_ focus: RowFocus?) -> Bool {
        isActive && focus != nil
    }
}

/// Scrolls the panel to a row that keyboard focus moved to, so a row below the
/// visible part ("2 more below") does not take focus unseen. The panel sets `scroll`
/// once; the rows call it. A class, so handing it down never re-renders the rows.
@MainActor
final class RowRevealer {
    var scroll: ((AnyHashable) -> Void)?
}

private struct RowRevealerKey: EnvironmentKey {
    static let defaultValue: RowRevealer? = nil
}

extension EnvironmentValues {
    var rowRevealer: RowRevealer? {
        get { self[RowRevealerKey.self] }
        set { self[RowRevealerKey.self] = newValue }
    }
}

/// Where keyboard focus is in a row: on the row itself, or on one of its revealed
/// buttons (reachable with Tab when Keyboard navigation is on in System Settings).
enum RowFocus: Hashable {
    case row
    case action(Int)
}

extension View {
    /// Makes the row one Tab stop (macOS 14 and later). The row's own highlight shows
    /// focus instead of the system focus ring. Focus alone never runs an action: a
    /// button needs Space, and a named accessibility action must be picked by name.
    func rowFocus(_ focus: FocusState<RowFocus?>.Binding) -> some View {
        modifier(RowFocusModifier(focus: focus))
    }

    /// Command-C while the row has keyboard focus (macOS 14 and later).
    func onCopyKey(_ action: @escaping () -> Void) -> some View {
        modifier(CopyKeyModifier(action: action))
    }
}

private struct RowFocusModifier: ViewModifier {
    let focus: FocusState<RowFocus?>.Binding
    @Environment(\.rowRevealer) private var revealer
    /// The row's id for scrolling, stable for its lifetime.
    @State private var scrollID = UUID()

    func body(content: Content) -> some View {
        // Without focusEffectDisabled a ring would circle a row whenever the panel
        // takes the keyboard, so on macOS 13 rows stay out of the Tab order.
        if #available(macOS 14, *) {
            content
                .focusable()
                .focused(focus, equals: .row)
                .focusEffectDisabled()
                .id(scrollID)
                .onChange(of: focus.wrappedValue) { _, now in
                    // Only Tab scrolls: the pointer already shows where it is.
                    if now != nil, KeyboardNavigation.shared.isActive { revealer?.scroll?(scrollID) }
                }
        } else {
            content
        }
    }
}

private struct CopyKeyModifier: ViewModifier {
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.onKeyPress(keys: ["c"]) { press in
                guard press.modifiers == .command else { return .ignored }
                action()
                return .handled
            }
        } else {
            content
        }
    }
}

/// One action of a row, by name. A row lists its actions once; VoiceOver's Actions
/// menu and the menu Return or Space opens on a row focused from the keyboard both
/// show that list, so they always agree with each other and with the row's buttons.
struct RowCommand: Identifiable {
    let title: String
    /// Stops, kills, restarts, re-runs or switches something, or turns a safety check
    /// off. Listed after the harmless actions, below a divider in the keyboard menu.
    var risky = false
    let action: () -> Void

    var id: String { title }

    static let copyDetailsTitle = "Copy details"

    /// Harmless actions first, risky ones last. In an open menu Tab, like the down arrow,
    /// highlights the first item, so a stray Tab then Return must never stop or change
    /// anything. A row whose actions are all risky gets "Copy details" first, which
    /// copies the row's title.
    static func ordered(_ commands: [RowCommand], title: String) -> [RowCommand] {
        let harmless = commands.filter { !$0.risky }
        let risky = commands.filter(\.risky)
        guard !risky.isEmpty, harmless.isEmpty else { return harmless + risky }
        let copyDetails = RowCommand(title: copyDetailsTitle) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(title, forType: .string)
        }
        return [copyDetails] + risky
    }

    /// The keyboard menu's items in order, after `ordered`; nil is the divider above
    /// the first risky item.
    static func menuLayout(_ list: [RowCommand]) -> [RowCommand?] {
        var layout: [RowCommand?] = []
        for (index, command) in list.enumerated() {
            if command.risky, index > 0, !list[index - 1].risky { layout.append(nil) }
            layout.append(command)
        }
        return layout
    }
}

extension View {
    /// The row's actions, after its `accessibilityElement` modifiers. `title` heads the
    /// keyboard menu so it is clear which row the actions belong to.
    func rowCommands(_ title: String, _ commands: [RowCommand]) -> some View {
        modifier(RowCommandsModifier(title: title, commands: commands))
    }
}

private struct RowCommandsModifier: ViewModifier {
    let title: String
    let commands: [RowCommand]
    @State private var anchor = RowAnchor()

    func body(content: Content) -> some View {
        let list = RowCommand.ordered(commands, title: title)
        // Plain named actions, not Buttons inside accessibilityActions: SwiftUI was seen
        // firing such hidden Buttons on its own when an animation finished.
        let named = content
            .background(RowAnchorView(anchor: anchor))
            .modifier(NamedActions(commands: ArraySlice(list.reversed())))
        if #available(macOS 14, *) {
            named.onKeyPress(keys: [.return, .space]) { _ in
                // Only from Tab: the pointer has the buttons themselves.
                guard KeyboardNavigation.shared.isActive, !list.isEmpty else { return .ignored }
                showMenu(list)
                return .handled
            }
        } else {
            named
        }
    }

    /// Below the row, so the row stays readable. Nothing runs until an item is chosen;
    /// arrow keys and Tab only move the selection and Esc closes the menu. Risky items
    /// come last, below a divider.
    private func showMenu(_ list: [RowCommand]) {
        guard let view = anchor.view, let window = view.window else { return }
        let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
        let menu = ClosureMenu()
        menu.addHeader(title)
        for entry in RowCommand.menuLayout(list) {
            if let command = entry {
                menu.add(command.title, checked: false, enabled: true, action: command.action)
            } else {
                menu.addSeparator()
            }
        }
        // After the key event is handled: the menu runs its own loop until it closes.
        DispatchQueue.main.async {
            menu.popUp(at: NSPoint(x: rect.minX + 28, y: rect.minY))
            // Hand the keyboard back to the panel when the menu closes, so Tab, Return
            // and Esc keep working. A closed panel refuses it.
            if window.isVisible { window.makeKey() }
        }
    }
}

/// Each command as an accessibility action with its name. VoiceOver lists the last one
/// added first, so they are added in reverse to read harmless first. Nothing runs
/// unless an action is performed by name.
/// Plain named accessibility actions, one per command, in order.
struct NamedActions: ViewModifier {
    let commands: ArraySlice<RowCommand>

    func body(content: Content) -> some View {
        if let first = commands.first {
            AnyView(content.accessibilityAction(named: Text(first.title), first.action)
                .modifier(NamedActions(commands: commands.dropFirst())))
        } else {
            AnyView(content)
        }
    }
}

/// Where a row is on screen, read when its menu opens.
private final class RowAnchor {
    weak var view: NSView?
}

private struct RowAnchorView: NSViewRepresentable {
    let anchor: RowAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}
