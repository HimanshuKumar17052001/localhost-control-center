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
