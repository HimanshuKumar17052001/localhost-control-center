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

/// Two faces (SF Pro, SF Mono) in two sizes (12 and 10.5).
enum PanelFont {
    static let title = Font.system(size: 12, weight: .medium)
    static let titleBold = Font.system(size: 12, weight: .semibold)
    static let number = Font.system(size: 12, weight: .semibold).monospacedDigit()
    static let code = Font.system(size: 12, weight: .regular, design: .monospaced)
    static let detail = Font.system(size: 10.5)
    static let detailCode = Font.system(size: 10.5, design: .monospaced)
    static let label = Font.system(size: 10.5, weight: .semibold)
    static let labelNumber = Font.system(size: 10.5, weight: .semibold).monospacedDigit()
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

    /// A 32pt list row: no background at rest, a soft fill while hovered.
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
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(color)
            .frame(width: 16)
            .accessibilityHidden(true)
    }
}

/// Two lines: a 12pt title and a 10.5pt detail, packed to fit a 32pt row.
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

/// The one trailing action grammar of every row: a neutral glyph at rest that
/// becomes a labeled, tinted pill while the row is hovered.
struct RowAction: View {
    let symbol: String
    let label: String
    var tint: Color = NotchStyle.primaryText
    let help: String
    let rowHovered: Bool
    let action: () -> Void
    @State private var isHovered = false

    /// Rows show their action only while hovered: a bare glyph at rest (an "x" on
    /// every row reads as dismiss, not terminate). Pass `rowHovered: true` for an
    /// action that must stay visible (Force Kill, Restart a stopped tunnel).
    var body: some View {
        if rowHovered {
            Button(action: action) {
                // The glyph and the pill carry the color; the label stays white, since
                // colored text on a pill of its own color drops below 4.5:1.
                HStack(spacing: 4) {
                    Image(systemName: symbol)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(tint)
                    Text(label).font(PanelFont.label)
                        .foregroundColor(NotchStyle.primaryText)
                }
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(Capsule().fill(tint.opacity(isHovered ? 0.22 : 0.14)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .help(help)
            .accessibilityLabel(label)
        }
    }
}

/// A glyph with a tooltip for rows that offer no action (system services).
struct RowStatusGlyph: View {
    let symbol: String
    let help: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(NotchStyle.secondaryText)
            .frame(width: 20, height: 20)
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
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(tint)
                .frame(width: 20, height: 20)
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
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().strokeBorder(color.opacity(0.6), lineWidth: 1))
            .help(help ?? text)
    }
}

/// One-line message at the top of a section.
struct Banner: View {
    let text: String
    var color: Color = NotchStyle.failure
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 12, weight: .medium))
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
        .padding(.vertical, 6)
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

/// Section title with a count, in the same style for every section.
struct PanelSection<Accessory: View, Content: View>: View {
    let title: String
    /// "15", "0/1": shown in the same style for every section.
    var count: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content
    @State private var isHovered = false

    /// Header: 12pt bold in the primary color with a hairline above, so it reads
    /// as a divider; the count in the secondary color, the same for every section.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(NotchStyle.hairline)
                .frame(height: 1)
                .padding(.horizontal, 8)
            HStack(spacing: 6) {
                // Stronger than a row title by size and color, not by a heavier weight.
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchStyle.primaryText)
                if let count {
                    Text(count)
                        .font(PanelFont.number)
                        .foregroundColor(NotchStyle.secondaryText)
                }
                Spacer(minLength: 4)
                accessory.opacity(isHovered ? 1 : 0)
            }
            .frame(height: 24)
            .padding(.horizontal, 8)
            content
        }
        .onHover { isHovered = $0 }
    }
}

extension PanelSection where Accessory == EmptyView {
    init(title: String, count: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, count: count, accessory: { EmptyView() }, content: content)
    }
}

/// Bridges to the clipboard for copy buttons.
enum Clipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
