import LCCCore
import SwiftUI

/// Colors and small building blocks shared by the notch views (white on black).
enum NotchStyle {
    static let primaryText = Color.white
    static let secondaryText = Color.white.opacity(0.62)
    static let tertiaryText = Color.white.opacity(0.42)
    static let rowBackground = Color.white.opacity(0.06)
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
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(tint.opacity(isEnabled ? 1 : 0.4))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(tint.opacity(configuration.isPressed ? 0.32 : 0.16))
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
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(color.opacity(0.14)))
    }
}

/// Centered icon, title and explanation for empty or error states.
struct EmptyStateView<Footer: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder var footer: Footer

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .regular))
                .foregroundColor(NotchStyle.tertiaryText)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(NotchStyle.primaryText)
            Text(message)
                .font(.system(size: 11))
                .foregroundColor(NotchStyle.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            footer
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension EmptyStateView where Footer == EmptyView {
    init(symbol: String, title: String, message: String) {
        self.init(symbol: symbol, title: title, message: message) { EmptyView() }
    }
}
