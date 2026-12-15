import AppKit
import LCCCore
import SwiftUI

/// A toast below the notch, sized to its text: the glyph, the command or message
/// and its duration (or "exit 1") on the first line, the working directory on the
/// second, and at most one button on a third. A failure differs by glyph shape
/// (octagon, triangle) and by its exit code, not only by color. Clicking it opens the
/// panel at the related section, or, on an agent's toast with Show, brings the agent's
/// terminal forward; the button takes its own click.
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
    /// The button line: a 24pt button in a 32pt line, under the text.
    static let actionLineHeight: CGFloat = 32
    /// The leading glyph's column; the lines below start after it.
    static let leadWidth: CGFloat = 16
    static let leadGap: CGFloat = 8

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
            // Show leaves no result line: the agent's window comes forward instead.
            if case .showAgent = action.kind { continue }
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
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: ToastView.leadGap) {
                lead
                    .frame(width: ToastView.leadWidth)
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
                    .padding(.leading, ToastView.leadWidth + ToastView.leadGap)
            }
            if !buttons.isEmpty {
                HStack(spacing: 8) {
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
                .padding(.leading, ToastView.leadWidth + ToastView.leadGap)
                .frame(height: ToastView.actionLineHeight, alignment: .bottom)
            }
        }
        .task(id: alert.id) {
            guard alert.approvalID != nil else { return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            armed = true
        }
    }

    /// An agent's prompt leads with the amber status dot, like its card in the panel:
    /// it is a question, not a result. Results keep their glyph, whose shape (circle,
    /// octagon, triangle) tells success from failure without color.
    @ViewBuilder
    private var lead: some View {
        if alert.approvalID != nil {
            Circle().fill(NotchStyle.warning).frame(width: 8, height: 8)
        } else {
            Image(systemName: alert.symbolName)
                .font(.system(size: 14))
                .foregroundColor(NotchStyle.color(for: alert.severity))
        }
    }

    /// A command and its folder are set in the code font, and so is the command an
    /// agent asks to run (its title stays prose); a hidden command toast ("npm failed",
    /// "after 43s") is plain text.
    private var showsCode: Bool {
        (alert.kind == .command || alert.approvalID != nil) && (details == .show || alert.brief == nil)
    }
}

/// A toast's button, the same as the panel's row actions: the glyph in the action's
/// color on a neutral fill; Allow is the light button. It acts on the first click
/// and never takes keyboard focus.
private struct ToastButton: View {
    let action: FlashAction
    let isWorking: Bool
    let perform: () -> Void
    @State private var isHovered = false

    /// An agent's answers stay neutral (Allow is set apart by its fill instead); other
    /// actions keep their color on the glyph: red to stop, blue for the rest.
    private var tint: Color {
        if action.isApprovalAnswer { return NotchStyle.secondaryText }
        return action.isStop ? NotchStyle.failure : NotchStyle.info
    }

    var body: some View {
        Button(action: perform) {
            if isWorking {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini).frame(width: 12, height: 12)
                    Text(action.isStop && !action.isApprovalAnswer ? "Stopping…" : action.label)
                        .font(PanelFont.label)
                        .foregroundColor(NotchStyle.primaryText)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(ControlShape.shape.fill(Color.white.opacity(0.09)))
            } else {
                ControlLabel(symbol: action.symbol, label: action.label, tint: tint,
                             prominent: action.isApprovalAnswer && action.isAllow, isHovered: isHovered)
            }
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(isWorking)
        .onHover { isHovered = $0 }
        .help(action.accessibilityLabel)
        .accessibilityLabel(action.accessibilityLabel)
    }
}
