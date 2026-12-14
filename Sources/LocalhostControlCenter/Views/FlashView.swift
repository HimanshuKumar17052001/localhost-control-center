import AppKit
import LCCCore
import SwiftUI

/// A toast below the notch, sized to its text: the glyph, the command or message
/// and its duration (or "exit 1") on the first line, the working directory on the
/// second, and at most one button on a third. A failure differs by glyph shape
/// (octagon, triangle) and by its exit code, not only by color. Clicking it opens the
/// panel at the related section; the button takes its own click.
/// The current toast, or the last one while it animates away.
struct ToastHost: View {
    @ObservedObject var alerts: AlertCenter
    let onOpen: (FlashAlert) -> Void
    let onAction: (FlashAlert, FlashAction) -> Void

    var body: some View {
        if let alert = alerts.current ?? alerts.lastShown {
            ToastView(alert: alert, details: alerts.toastDetails, phase: alerts.actionPhase) {
                onOpen(alert)
            } onAction: { action in
                onAction(alert, action)
            }
            .id(alert.id)
        }
    }
}

struct ToastView: View {
    let alert: FlashAlert
    /// Hide or show commands, folders and names (the menu bar item's Toast Details).
    var details: ToastDetails = .hide
    var phase: AlertCenter.ActionPhase = .idle
    var onOpen: () -> Void = {}
    var onAction: (FlashAction) -> Void = { _ in }

    static let horizontalPadding: CGFloat = 14
    static let verticalPadding: CGFloat = 7
    /// The button line: a 20pt capsule in a 28pt line, under the text.
    static let actionLineHeight: CGFloat = 28

    var body: some View {
        // The result of a button press fades in over the toast's own text, which stays
        // (invisible) underneath so the toast keeps its size.
        ZStack(alignment: .leading) {
            ToastContent(alert: alert, details: details, isWorking: phase == .working, onAction: onAction)
                .opacity(result == nil ? 1 : 0)
                .allowsHitTesting(result == nil)
                .accessibilityHidden(result != nil)
            if let result {
                ToastContent(alert: result, details: details, isWorking: false, onAction: { _ in })
                    .transition(.opacity)
            }
        }
        .animation(AccessibilityDisplay.reduceMotion ? nil : .easeInOut(duration: 0.18), value: result?.id)
        .padding(.horizontal, ToastView.horizontalPadding)
        .padding(.vertical, ToastView.verticalPadding)
        .frame(maxWidth: NotchLayout.maxToastWidth)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .help(text.detail ?? text.title)
    }

    private var result: FlashAlert? {
        if case .done(let result) = phase { return result }
        return nil
    }

    private var text: ToastText { (result ?? alert).toastText(details) }

    /// The size the toast needs, measured by laying it out off screen. The result of
    /// its button replaces the text in place at the same size, so the toast is also
    /// wide enough for the usual results ("Port 3000 is free. Run your command again.").
    @MainActor
    static func size(for alert: FlashAlert, details: ToastDetails) -> CGSize {
        var size = measure(alert, details: details)
        for action in [alert.secondaryAction, alert.action].compactMap({ $0 }) {
            for succeeded in [true, false] {
                var message: String?
                if succeeded, case .stopContainer(_, _, let port) = action.kind {
                    message = FlashAlertFactory.portStatusAfterStop(port: port, listeners: [])
                }
                let result = FlashAlertFactory.alert(forActionResult: action, succeeded: succeeded, message: message)
                size.width = max(size.width, measure(result, details: details).width)
            }
        }
        return CGSize(width: min(size.width, NotchLayout.maxToastWidth), height: size.height)
    }

    @MainActor
    private static func measure(_ alert: FlashAlert, details: ToastDetails) -> CGSize {
        let host = NSHostingView(rootView: ToastView(alert: alert, details: details).fixedSize().environment(\.colorScheme, .dark))
        let size = host.fittingSize
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }
}

/// The lines of one toast.
private struct ToastContent: View {
    let alert: FlashAlert
    let details: ToastDetails
    let isWorking: Bool
    let onAction: (FlashAction) -> Void

    private var text: ToastText { alert.toastText(details) }

    /// An agent's prompt appears without warning, maybe under a click meant for
    /// something else: its buttons respond after a second.
    @State private var armed = false

    private var buttons: [FlashAction] { [alert.secondaryAction, alert.action].compactMap { $0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                Image(systemName: alert.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchStyle.color(for: alert.severity))
                    .accessibilityLabel(AlertCenter.lead(for: alert.severity))
                Text(text.title)
                    .font(showsCode && alert.kind == .command ? PanelFont.code.weight(.medium) : PanelFont.titleBold)
                    .foregroundColor(NotchStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if let trailing = text.trailing {
                    Spacer(minLength: 10)
                    Text(trailing)
                        .font(PanelFont.number)
                        .foregroundColor(alert.severity.isProblem ? NotchStyle.color(for: alert.severity) : NotchStyle.primaryText)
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
            if !buttons.isEmpty {
                HStack(spacing: 6) {
                    ForEach(buttons, id: \.self) { action in
                        ToastButton(action: action, isWorking: isWorking) { onAction(action) }
                            .disabled(alert.approvalID != nil && !armed)
                            .opacity(alert.approvalID != nil && !armed ? 0.45 : 1)
                    }
                    if let note = alert.note, details == .show {
                        Spacer(minLength: 12)
                        Text(note)
                            .font(PanelFont.detail)
                            .foregroundColor(NotchStyle.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .padding(.leading, 20)
                .frame(height: ToastView.actionLineHeight, alignment: .bottom)
            }
        }
        .task(id: alert.id) {
            guard alert.approvalID != nil else { return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            armed = true
        }
    }

    /// A command and its folder are set in the code font, and so is the command an
    /// agent asks to run (its title stays prose); a hidden command toast ("npm failed",
    /// "after 43s") is plain text.
    private var showsCode: Bool {
        (alert.kind == .command || alert.approvalID != nil) && (details == .show || alert.brief == nil)
    }
}

/// The one button a toast may carry: a capsule with the glyph in the action's color
/// and a white label, like the panel's row actions. It acts on the first click and
/// never takes keyboard focus.
private struct ToastButton: View {
    let action: FlashAction
    let isWorking: Bool
    let perform: () -> Void
    @State private var isHovered = false

    private var tint: Color { action.isStop ? NotchStyle.failure : action.isAllow ? NotchStyle.success : NotchStyle.info }

    var body: some View {
        Button(action: perform) {
            HStack(spacing: 4) {
                if isWorking {
                    ProgressView().controlSize(.mini).frame(width: 12, height: 12)
                } else {
                    Image(systemName: action.symbol)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(tint)
                }
                Text(isWorking && action.isStop && !action.isApprovalAnswer ? "Stopping…" : action.label)
                    .font(PanelFont.label)
                    .foregroundColor(NotchStyle.primaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Capsule().fill(tint.opacity(isHovered && !isWorking ? 0.26 : 0.16)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(isWorking)
        .onHover { isHovered = $0 }
        .help(action.accessibilityLabel)
        .accessibilityLabel(action.accessibilityLabel)
    }
}
