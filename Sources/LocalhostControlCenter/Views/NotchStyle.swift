import LCCCore
import SwiftUI

/// Colors and small building blocks shared by the notch views (white on black).
enum NotchStyle {
    static let primaryText = Color.white
    static let secondaryText = Color.white.opacity(0.62)
    static let tertiaryText = Color.white.opacity(0.42)
    static let rowBackground = Color.white.opacity(0.055)
    /// List rows. 14pt rows inset 14pt from the panel body sit concentric with
    /// its 28pt bottom corners.
    static let rowCornerRadius: CGFloat = 14
    /// Banners and small cards such as the code card in empty states.
    static let cardCornerRadius: CGFloat = 12
    /// Height of the fade at the bottom edge of scrolling lists.
    static let listFadeHeight: CGFloat = 18
    static let success = Color(red: 0.35, green: 0.85, blue: 0.45)
    static let warning = Color(red: 1.0, green: 0.78, blue: 0.25)
    static let failure = Color(red: 1.0, green: 0.38, blue: 0.35)
    static let info = Color(red: 0.45, green: 0.72, blue: 1.0)

    static func color(for severity: FlashSeverity) -> Color {
        switch severity {
        case .success: return success
        case .info: return info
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

/// Padding and rounded background shared by the rows of every tab.
private struct NotchRowModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous)
                    .fill(NotchStyle.rowBackground)
            )
    }
}

extension View {
    /// Styles the view as a list row in the expanded panel.
    func notchRow() -> some View {
        modifier(NotchRowModifier())
    }
}

/// Scrolling list of rows shared by the tabs, without scroll indicators. The
/// bottom edge fades out so a row cut by it reads as "more below", and the
/// content ends with padding of the same height so the last row clears the
/// fade once the list is scrolled to the end.
struct NotchList<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                content
            }
            .padding(.bottom, NotchStyle.listFadeHeight)
        }
        .scrollIndicators(.hidden)
        .mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: NotchStyle.listFadeHeight)
            }
        }
    }
}

/// Small rounded button that reads well on black.
struct PillButtonStyle: ButtonStyle {
    var tint: Color = .white

    func makeBody(configuration: Configuration) -> some View {
        PillButtonBody(configuration: configuration, tint: tint)
    }

    private struct PillButtonBody: View {
        let configuration: Configuration
        let tint: Color
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundColor(tint.opacity(isEnabled ? 1 : 0.4))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(tint.opacity(configuration.isPressed ? 0.28 : 0.14))
                )
                .contentShape(Capsule())
        }
    }
}

/// Tiny capsule label such as "LAN".
struct Badge: View {
    let text: String
    var color: Color = NotchStyle.warning

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.18)))
    }
}

/// One-line message strip at the top of a tab.
struct Banner: View {
    let text: String
    var color: Color = NotchStyle.failure
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundColor(color)
            Text(text)
                .font(.system(size: 11))
                .foregroundColor(NotchStyle.primaryText)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(NotchStyle.secondaryText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: NotchStyle.cardCornerRadius, style: .continuous)
                .fill(color.opacity(0.14))
        )
    }
}

/// Centered icon, title and explanation for empty or error states. If the
/// content is taller than the tab (a long error, many socket paths) it scrolls
/// instead of spilling over the tab bar.
struct EmptyStateView<Footer: View>: View {
    let symbol: String
    let title: String
    let message: String
    var symbolColor: Color = NotchStyle.tertiaryText
    var messageWidth: CGFloat = 340
    @ViewBuilder var footer: Footer

    var body: some View {
        ViewThatFits(in: .vertical) {
            stack
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ScrollView {
                stack
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var stack: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .regular))
                .foregroundColor(symbolColor)
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundColor(NotchStyle.primaryText)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.system(size: 11))
                .foregroundColor(NotchStyle.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: messageWidth)
            footer
        }
        .padding(.horizontal, 8)
    }
}

extension EmptyStateView where Footer == EmptyView {
    init(symbol: String, title: String, message: String) {
        self.init(symbol: symbol, title: title, message: message) { EmptyView() }
    }
}
