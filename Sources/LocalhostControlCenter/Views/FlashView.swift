import AppKit
import LCCCore
import SwiftUI

/// A toast below the notch, sized to its text: the glyph, the command or message
/// and its duration (or "exit 1") on the first line, the working directory on the
/// second. A failure differs by glyph shape (octagon, triangle) and by its exit
/// code, not only by color. Clicking it opens the panel at the related section.
/// The current toast, or the last one while it animates away.
struct ToastHost: View {
    @ObservedObject var alerts: AlertCenter
    let onOpen: (FlashAlert) -> Void

    var body: some View {
        if let alert = alerts.current ?? alerts.lastShown {
            ToastView(alert: alert) { onOpen(alert) }
                .id(alert.id)
        }
    }
}

struct ToastView: View {
    let alert: FlashAlert
    var onOpen: () -> Void = {}

    static let horizontalPadding: CGFloat = 14
    static let verticalPadding: CGFloat = 7

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                Image(systemName: alert.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchStyle.color(for: alert.severity))
                    .accessibilityLabel(alert.severity == .error ? "Failed" : "Done")
                Text(alert.title)
                    .font(alert.kind == .command ? PanelFont.code.weight(.medium) : PanelFont.titleBold)
                    .foregroundColor(NotchStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if let trailing = alert.trailing {
                    Spacer(minLength: 10)
                    Text(trailing)
                        .font(PanelFont.number)
                        .foregroundColor(alert.severity == .error ? NotchStyle.failure : NotchStyle.primaryText)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            if let subtitle = alert.subtitle {
                Text(subtitle)
                    .font(alert.kind == .command ? PanelFont.detailCode : PanelFont.detail)
                    .foregroundColor(NotchStyle.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, 20)
            }
        }
        .padding(.horizontal, ToastView.horizontalPadding)
        .padding(.vertical, ToastView.verticalPadding)
        .frame(maxWidth: NotchLayout.maxToastWidth)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .help(alert.detail ?? alert.title)
    }

    /// The size the toast needs, measured by laying it out off screen.
    @MainActor
    static func size(for alert: FlashAlert) -> CGSize {
        let host = NSHostingView(rootView: ToastView(alert: alert).fixedSize().environment(\.colorScheme, .dark))
        let size = host.fittingSize
        return CGSize(width: min(ceil(size.width), NotchLayout.maxToastWidth), height: ceil(size.height))
    }
}
