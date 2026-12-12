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
            ToastView(alert: alert, details: alerts.toastDetails) { onOpen(alert) }
                .id(alert.id)
        }
    }
}

struct ToastView: View {
    let alert: FlashAlert
    /// Hide or show commands, folders and names (the menu bar item's Toast Details).
    var details: ToastDetails = .hide
    var onOpen: () -> Void = {}

    private var text: ToastText { alert.toastText(details) }

    static let horizontalPadding: CGFloat = 14
    static let verticalPadding: CGFloat = 7

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                Image(systemName: alert.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchStyle.color(for: alert.severity))
                    .accessibilityLabel(alert.severity == .error ? "Failed" : "Done")
                Text(text.title)
                    .font(showsCode ? PanelFont.code.weight(.medium) : PanelFont.titleBold)
                    .foregroundColor(NotchStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if let trailing = text.trailing {
                    Spacer(minLength: 10)
                    Text(trailing)
                        .font(PanelFont.number)
                        .foregroundColor(alert.severity == .error ? NotchStyle.failure : NotchStyle.primaryText)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            if let subtitle = text.subtitle {
                Text(subtitle)
                    .font(showsCode ? PanelFont.detailCode : PanelFont.detail)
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
        .help(text.detail ?? text.title)
    }

    /// A command and its folder are set in the code font; a hidden command toast
    /// ("npm failed", "after 43s") is plain text.
    private var showsCode: Bool {
        alert.kind == .command && (details == .show || alert.brief == nil)
    }

    /// The size the toast needs, measured by laying it out off screen.
    @MainActor
    static func size(for alert: FlashAlert, details: ToastDetails) -> CGSize {
        let host = NSHostingView(rootView: ToastView(alert: alert, details: details).fixedSize().environment(\.colorScheme, .dark))
        let size = host.fittingSize
        return CGSize(width: min(ceil(size.width), NotchLayout.maxToastWidth), height: ceil(size.height))
    }
}
