import AppKit
import LCCCore
import SwiftUI

/// Colors of the notch and the panel. Both are always dark (black notch, dark HUD
/// material), so the colors are fixed rather than following the system appearance.
/// Every text color clears 4.5:1 against the panel background on light and dark
/// wallpapers (measured, see the README).
enum NotchStyle {
    static let primaryText = Color.white.opacity(0.94)
    static let secondaryText = Color.white.opacity(0.68)
    /// Hovered rows: light enough to see, dark enough that red text on them clears 4.5:1.
    static let hoverFill = Color.white.opacity(0.06)
    /// Hairline around the panel: white at 10%.
    static let hairline = Color.white.opacity(0.10)
    /// Black laid over the HUD material so text keeps its contrast over bright wallpapers.
    /// Measured on screen: over a pure white window the HUD material alone renders
    /// about #D2D2D2. At 0.76 the body stays near #323232 (#3F3F3F on a hovered row),
    /// where every text style below clears 4.5:1, the red included; over dark
    /// content it is close to black.
    static let materialTint = 0.76
    /// The panel's bottom corners (16) minus its 8pt inset.
    static let rowCornerRadius: CGFloat = 8
    static let success = Color(red: 0.45, green: 0.90, blue: 0.55)
    static let warning = Color(red: 1.0, green: 0.74, blue: 0.32)
    static let failure = Color(red: 1.0, green: 0.56, blue: 0.53)
    static let info = Color(red: 0.55, green: 0.78, blue: 1.0)

    static func color(for severity: FlashSeverity) -> Color {
        switch severity {
        case .success: return success
        case .info: return info
        case .warning: return warning
        case .error: return failure
        }
    }

    static func color(for level: ContainerStatusLevel) -> Color {
        switch level {
        case .running: return success
        case .transitioning: return warning
        case .failing: return failure
        }
    }
}

/// Two faces (SF Pro, SF Mono) in three sizes: 13 for titles, 12 for code and section
/// labels (SF Mono at 12 reads as large as SF Pro at 13), 11 for details. Two weights,
/// regular and medium: hierarchy comes from size and color, not from bold.
enum PanelFont {
    static let title = Font.system(size: 13)
    static let titleBold = Font.system(size: 13, weight: .medium)
    static let number = Font.system(size: 13).monospacedDigit()
    static let code = Font.system(size: 12, design: .monospaced)
    static let detail = Font.system(size: 11)
    static let detailCode = Font.system(size: 11, design: .monospaced)
    static let label = Font.system(size: 11, weight: .medium)
    static let labelNumber = Font.system(size: 11).monospacedDigit()
    static let section = Font.system(size: 12, weight: .medium)
    static let glyph = Font.system(size: 11, weight: .medium)
    /// The collapsed notch's counts, sized for the menu bar beside them.
    static let notchNumber = Font.system(size: 12, weight: .semibold).monospacedDigit()
}

/// The one small radius for buttons and badges (rows use 8, the panel 16).
enum ControlShape {
    static let radius: CGFloat = 6
    static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }
}

// MARK: - Rows

/// Coordinate spaces the panel uses to find row edges (content) and rows hidden
/// below the visible part of the scroll view (viewport).
enum PanelSpace {
    static let content = "panel.content"
    static let viewport = "panel.viewport"
}

struct RowMetric: Equatable {
    /// Bottom of the row in the scroll content.
    var contentMaxY: CGFloat
    /// Top and bottom of the row relative to the visible part of the scroll view.
    var viewportMinY: CGFloat
    var viewportMaxY: CGFloat
}

struct RowMetricsKey: PreferenceKey {
    static let defaultValue: [RowMetric] = []
    static func reduce(value: inout [RowMetric], nextValue: () -> [RowMetric]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// Reports this view's edges so the panel can stop its visible area at a row
    /// boundary and count the rows below it.
    func reportsRowFrame() -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(key: RowMetricsKey.self, value: [RowMetric(
                    contentMaxY: proxy.frame(in: .named(PanelSpace.content)).maxY,
                    viewportMinY: proxy.frame(in: .named(PanelSpace.viewport)).minY,
                    viewportMaxY: proxy.frame(in: .named(PanelSpace.viewport)).maxY
                )])
            }
        )
    }

    /// A 36pt list row: no background at rest, a soft fill while hovered.
    func panelRow(hovered: Bool) -> some View {
        self
            .padding(.horizontal, 8)
            .frame(height: NotchLayout.rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous)
                    .fill(hovered ? NotchStyle.hoverFill : .clear)
            )
            .contentShape(Rectangle())
            .reportsRowFrame()
    }
}

/// Leading icon of a row, 16pt wide so titles line up.
struct RowIcon: View {
    let symbol: String
    var color: Color = NotchStyle.secondaryText

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13))
            .foregroundColor(color)
            .frame(width: 16)
            .accessibilityHidden(true)
    }
}

/// The status dot in a row's leading column: the panel's one way to say how
/// something is doing (green running or done, amber waiting, red failed). The row's
/// text always says it too, so color is never the only signal.
struct StatusDot: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .frame(width: 16)
            .accessibilityHidden(true)
    }
}

/// Two lines: a 13pt title and an 11pt detail, packed to fit a 36pt row.
struct RowText<Title: View, Detail: View>: View {
    @ViewBuilder var title: Title
    @ViewBuilder var detail: Detail

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) { title }
                .lineLimit(1)
            HStack(spacing: 6) { detail }
                .font(PanelFont.detail)
                .foregroundColor(NotchStyle.secondaryText)
                .lineLimit(1)
        }
    }
}

/// The one trailing action grammar of every row: a labeled button that shows while
/// the row is hovered.
struct RowAction: View {
    let symbol: String
    let label: String
    var tint: Color = NotchStyle.primaryText
    let help: String
    let rowHovered: Bool
    /// The one answer a card is asking for (Allow): a light fill with dark text.
    var prominent = false
    let action: () -> Void
    @State private var isHovered = false

    /// Rows show their action only while hovered: a bare glyph at rest (an "x" on
    /// every row reads as dismiss, not terminate). Pass `rowHovered: true` for an
    /// action that must stay visible (Force Kill, Restart a stopped tunnel).
    var body: some View {
        if rowHovered {
            Button(action: action) {
                ControlLabel(symbol: symbol, label: label, tint: tint, prominent: prominent, isHovered: isHovered)
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .help(help)
            .accessibilityLabel(label)
        }
    }
}

/// A button's face: glyph and label on a 24pt rounded rectangle. Only the glyph
/// carries the action's color; the label stays in the text color and the fill stays
/// neutral, so a row of buttons is not a row of colors.
struct ControlLabel: View {
    let symbol: String?
    let label: String
    var tint: Color = NotchStyle.primaryText
    var prominent = false
    var isHovered = false

    /// Dark text on the light fill of a prominent button.
    private static let ink = Color.black.opacity(0.86)

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(PanelFont.glyph)
                    .foregroundColor(prominent ? ControlLabel.ink : tint)
            }
            Text(label)
                .font(PanelFont.label)
                .foregroundColor(prominent ? ControlLabel.ink : NotchStyle.primaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(
            ControlShape.shape.fill(prominent
                ? Color.white.opacity(isHovered ? 1 : 0.9)
                : Color.white.opacity(isHovered ? 0.16 : 0.09))
        )
        .contentShape(ControlShape.shape)
    }
}

/// A glyph with a tooltip for rows that offer no action (system services).
struct RowStatusGlyph: View {
    let symbol: String
    let help: String

    var body: some View {
        Image(systemName: symbol)
            .font(PanelFont.glyph)
            .foregroundColor(NotchStyle.secondaryText)
            .frame(width: 24, height: 24)
            .help(help)
            .accessibilityLabel(help)
    }
}

/// Small icon button revealed on row hover (re-run, copy, rename).
struct IconButton: View {
    let symbol: String
    let help: String
    var tint: Color = NotchStyle.secondaryText
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundColor(tint)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Plain text button for rare actions (Clear, Show all, Details).
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(PanelFont.label)
            .foregroundColor(configuration.isPressed ? NotchStyle.primaryText : NotchStyle.secondaryText)
            .contentShape(Rectangle())
    }
}

/// Short capsule label such as "PROD", with an explanation on hover.
struct Badge: View {
    let text: String
    var color: Color = NotchStyle.warning
    var help: String?

    var body: some View {
        // Outlined rather than filled: the colored text then sits on the row's own
        // background and keeps 4.5:1, hovered rows included.
        Text(text)
            .font(PanelFont.label)
            .foregroundColor(color)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(color.opacity(0.6), lineWidth: 1))
            .help(help ?? text)
    }
}

/// One-line message at the top of a section.
struct Banner: View {
    let text: String
    var color: Color = NotchStyle.failure
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13))
                .foregroundColor(color)
            Text(text)
                .font(PanelFont.detail)
                .foregroundColor(NotchStyle.primaryText)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onDismiss {
                IconButton(symbol: "xmark", help: "Dismiss", action: onDismiss)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous)
                .fill(color.opacity(0.16))
        )
        .reportsRowFrame()
    }
}

/// One-row empty or problem state.
struct CompactNote<Accessory: View>: View {
    let symbol: String
    let text: String
    var detail: String?
    var tint: Color = NotchStyle.secondaryText
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 8) {
            RowIcon(symbol: symbol, color: tint)
            RowText {
                Text(text).font(PanelFont.title).foregroundColor(NotchStyle.secondaryText)
            } detail: {
                if let detail { Text(detail).truncationMode(.middle) }
            }
            Spacer(minLength: 4)
            accessory
        }
        .panelRow(hovered: false)
    }
}

extension CompactNote where Accessory == EmptyView {
    init(symbol: String, text: String, detail: String? = nil, tint: Color = NotchStyle.secondaryText) {
        self.init(symbol: symbol, text: text, detail: detail, tint: tint) { EmptyView() }
    }
}

/// Section title with a count, in the same style for every section. A click on the
/// header collapses or expands the section (Option-click: every section), and the
/// choice is kept. VoiceOver also offers Show Only, Expand All and Collapse All.
struct PanelSection<Accessory: View, Content: View>: View {
    let tab: PanelTab
    let title: String
    /// "15", "0/1": shown in the same style for every section.
    var count: String?
    /// Something here waits for the user (an agent's prompt): a collapsed header shows
    /// its count in amber, so it is not missed.
    var attention: Bool
    /// The accessory's buttons by name, for VoiceOver: the accessory itself shows only
    /// while the section is hovered or its header has keyboard focus.
    var headerActions: [RowCommand]
    let accessory: Accessory
    let content: Content
    @ObservedObject private var folds = SectionFolds.shared
    @ObservedObject private var keyboard = KeyboardNavigation.shared
    @FocusState private var focus: RowFocus?
    @State private var isHovered = false

    init(tab: PanelTab, title: String, count: String? = nil, attention: Bool = false, headerActions: [RowCommand] = [],
         @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.tab = tab
        self.title = title
        self.count = count
        self.attention = attention
        self.headerActions = headerActions
        self.accessory = accessory()
        self.content = content()
    }

    private var collapsed: Bool { folds.isCollapsed(tab) }

    /// Header: a hairline, then a chevron and a quiet 12pt label in the secondary
    /// color with its count, like a sidebar heading. The rows carry the primary color;
    /// the label sits closer to its own rows (4pt) than to the section above (12pt).
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(NotchStyle.hairline)
                .frame(height: 1)
                .padding(.horizontal, 8)
            HStack(spacing: 6) {
                header
                accessory.opacity(isHovered || keyboard.reveals(focus) ? 1 : 0)
            }
            .frame(height: 24)
            .padding(.top, 8)
            .padding(.horizontal, 8)
            if !collapsed {
                content
            }
        }
        .onHover { isHovered = $0 }
    }

    /// A plain Button, like the header links: SwiftUI was seen firing hidden
    /// accessibility Buttons and context menu items by itself, so the header has
    /// neither, and its other choices are named actions.
    private var header: some View {
        Button {
            toggle(all: NSEvent.modifierFlags.contains(.option))
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(NotchStyle.secondaryText)
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .frame(width: 10)
                Text(title)
                    .font(PanelFont.section)
                    .foregroundColor(NotchStyle.secondaryText)
                if let count {
                    Text(count)
                        .font(Font.system(size: 12).monospacedDigit())
                        .foregroundColor(collapsed && attention ? NotchStyle.warning : NotchStyle.secondaryText)
                }
                Spacer(minLength: 4)
            }
            .frame(height: 24)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: ControlShape.radius, style: .continuous)
                    .fill(keyboard.reveals(focus) ? NotchStyle.hoverFill : .clear)
                    .padding(.horizontal, -4)
            )
        }
        .buttonStyle(.plain)
        .help(collapsed ? "Expand \(title) (Option-click: every section)" : "Collapse \(title) (Option-click: every section)")
        .rowFocus($focus)
        .modifier(ReturnOrSpace { toggle(all: false) })
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel([title, count].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
        .modifier(NamedActions(commands: ArraySlice([
            RowCommand(title: "Show only \(title)") { folds.showOnly(tab) },
            RowCommand(title: "Expand all sections") { folds.setAll(collapsed: false) },
            RowCommand(title: "Collapse all sections") { folds.setAll(collapsed: true) },
        ] + headerActions)))
    }

    private func toggle(all: Bool) {
        let fold = !collapsed
        let change = { all ? folds.setAll(collapsed: fold) : folds.set(tab, collapsed: fold) }
        if AccessibilityDisplay.reduceMotion { change() } else { withAnimation(.easeOut(duration: 0.18), change) }
    }
}

/// Return or Space on a header focused from the keyboard (macOS 14 and later).
private struct ReturnOrSpace: ViewModifier {
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.onKeyPress(keys: [.return, .space]) { _ in
                guard KeyboardNavigation.shared.isActive else { return .ignored }
                action()
                return .handled
            }
        } else {
            content
        }
    }
}

extension PanelSection where Accessory == EmptyView {
    init(tab: PanelTab, title: String, count: String? = nil, attention: Bool = false, @ViewBuilder content: () -> Content) {
        self.init(tab: tab, title: title, count: count, attention: attention, accessory: { EmptyView() }, content: content)
    }
}

/// Bridges to the clipboard for copy buttons.
enum Clipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
