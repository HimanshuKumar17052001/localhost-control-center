import LCCCore
import SwiftUI

/// A short alert: source icon beside the notch and a one-line message below it,
/// e.g. "✓ npm test · 2m 14s" or "✗ exit 1 · terraform apply". Clicking opens the
/// expanded panel on the related tab.
struct FlashView: View {
    let alert: FlashAlert
    let notchSize: CGSize
    let onOpen: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Image(systemName: alert.sourceSymbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(NotchStyle.secondaryText)
                    .frame(maxWidth: .infinity)
                Spacer(minLength: notchSize.width)
                Text(Formatting.formatRelativeTime(alert.createdAt))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(NotchStyle.tertiaryText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .frame(height: notchSize.height)

            HStack(spacing: 6) {
                Image(systemName: alert.symbolName)
                    .foregroundColor(color)
                Text(alert.title)
                    .foregroundColor(NotchStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .help(alert.detail ?? alert.title)
    }

    private var color: Color {
        NotchStyle.color(for: alert.severity)
    }
}
