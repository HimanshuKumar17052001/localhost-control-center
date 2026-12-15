import AppKit
import LCCCore
import SwiftUI

/// Which cluster and which AWS account the next command will hit.
struct ContextSection: View {
    @ObservedObject var kube: KubeStore
    @ObservedObject var aws: AWSStore

    var body: some View {
        PanelSection(tab: .context, title: "Context") {
            VStack(spacing: 0) {
                if let message = kube.actionMessage {
                    Banner(text: message) { kube.actionMessage = nil }
                }
                if let context = kube.current {
                    KubeRow(kube: kube, context: context)
                    if kube.showsProdCheckOffer {
                        ProdCheckOffer(context: KubeProduction.shortName(context.name)) {
                            kube.setProdCheck(true)
                        } onNotNow: {
                            kube.dismissProdCheckOffer()
                        }
                    }
                }
                if let status = aws.status {
                    AWSRow(status: status, now: aws.now)
                }
            }
        }
    }
}

private struct KubeRow: View {
    @ObservedObject var kube: KubeStore
    let context: KubeContext
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared

    /// Hovered, or focused from the keyboard: the row shows its actions.
    private var revealed: Bool { isHovered || keyboard.reveals(focus) }

    var body: some View {
        let production = kube.isProduction
        HStack(spacing: 8) {
            // The same red dot as the collapsed notch for a production context.
            ZStack {
                // Icons take their text's color; red only means production.
                RowIcon(symbol: "steeringwheel", color: production ? NotchStyle.failure : NotchStyle.secondaryText)
                if production {
                    Circle().fill(NotchStyle.failure).frame(width: 6, height: 6).offset(x: 6, y: -6)
                }
            }
            RowText {
                // The cluster name only: the end of a context name tells prod from UAT.
                Text(KubeProduction.shortName(context.name))
                    .font(PanelFont.titleBold)
                    .foregroundColor(NotchStyle.primaryText)
                    .truncationMode(.middle)
                    .help(context.name)
                if production {
                    Badge(text: "Prod", color: NotchStyle.failure, help: "You marked this context as production")
                }
            } detail: {
                Text("namespace \(context.effectiveNamespace)")
            }
            Spacer(minLength: 4)
            if kube.isSwitching {
                ProgressView().controlSize(.small)
            } else {
                // Marking production is one click on the row; the list is kept in Settings too.
                RowAction(
                    symbol: production ? "flag.slash" : "flag.fill",
                    label: production ? "Not prod" : "Mark prod",
                    tint: production ? NotchStyle.primaryText : NotchStyle.failure,
                    help: production ? "Stop treating this context as production" : "Treat this context as production: red in the notch and here",
                    rowHovered: revealed
                ) {
                    kube.setProduction(context.name, !production)
                }
                .focused($focus, equals: .action(0))
                SwitchButton(kube: kube, current: context)
                    .focused($focus, equals: .action(1))
            }
        }
        .panelRow(hovered: revealed)
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        // The Switch button stays a child; its contexts are named actions too.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("kubectl context \(KubeProduction.shortName(context.name))\(production ? ", production" : ""), namespace \(context.effectiveNamespace)")
        .rowCommands("kubectl context \(KubeProduction.shortName(context.name))", commands(production: production))
    }
}

extension KubeRow {
    /// Marking production, and switching to each other context by name.
    fileprivate func commands(production: Bool) -> [RowCommand] {
        guard !kube.isSwitching else { return [] }
        // Unmarking turns the terminal's y/N check off for this context: risky.
        var list = [RowCommand(title: production ? "Stop treating as production" : "Mark as production", risky: production) {
            kube.setProduction(context.name, !production)
        }]
        for item in kube.config?.contexts ?? [] where item.name != context.name {
            let suffix = kube.isProduction(item.name) ? " (production)" : ""
            list.append(RowCommand(title: "Switch to \(KubeProduction.shortName(item.name))\(suffix)", risky: true) {
                kube.switchTo(item.name)
            })
        }
        return list
    }
}

/// Offered once, the first time the current context is production: the terminal can
/// ask y/N before a change to it. Not now, or no answer, changes nothing.
private struct ProdCheckOffer: View {
    let context: String
    let onTurnOn: () -> Void
    let onNotNow: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(NotchStyle.info)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Also ask y/N in the terminal before changes to \(context)?")
                    .font(PanelFont.detail)
                    .foregroundColor(NotchStyle.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text("Reads such as get, describe and logs never ask.")
                        .font(PanelFont.detail)
                        .foregroundColor(NotchStyle.secondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    RowAction(symbol: "checkmark", label: "Turn on", tint: NotchStyle.info,
                              help: "Turn on the production check. The menu bar item turns it off.", rowHovered: true, action: onTurnOn)
                    Button("Not now", action: onNotNow).buttonStyle(QuietButtonStyle())
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous)
                .fill(NotchStyle.info.opacity(0.12))
        )
        .reportsRowFrame()
    }
}

/// "Switch ▾": a labeled menu of every context, production ones marked.
private struct SwitchButton: View {
    @ObservedObject var kube: KubeStore
    let current: KubeContext
    @State private var isHovered = false

    var body: some View {
        Button {
            let menu = ClosureMenu()
            menu.addHeader("Switch kubectl context")
            for item in kube.config?.contexts ?? [] {
                let suffix = kube.isProduction(item.name) ? "  ● production" : ""
                menu.add(KubeProduction.shortName(item.name) + suffix, checked: item.name == current.name, enabled: item.name != current.name) {
                    kube.switchTo(item.name)
                }
            }
            menu.popUpAtMouse()
        } label: {
            HStack(spacing: 4) {
                Text("Switch").font(PanelFont.label)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .medium))
            }
            .foregroundColor(NotchStyle.primaryText)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(ControlShape.shape.fill(Color.white.opacity(isHovered ? 0.16 : 0.09)))
            .contentShape(ControlShape.shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Switch kubectl context (kubectl config use-context)")
        .accessibilityLabel("Switch kubectl context")
    }
}

private struct AWSRow: View {
    let status: AWSSessionStatus
    let now: Date
    @State private var isHovered = false
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            RowIcon(symbol: isExpired ? "key.slash" : "key.fill", color: tint)
            RowText {
                Text("AWS \(status.profile)")
                    .font(PanelFont.titleBold)
                    .foregroundColor(NotchStyle.primaryText)
                if let role = status.roleName {
                    Text(role).font(PanelFont.title).foregroundColor(NotchStyle.secondaryText)
                }
            } detail: {
                Text(detailLine)
            }
            Spacer(minLength: 4)
            if let login = status.loginCommand, status.isTemporary, isExpired || isSoon || status.expiresAt == .distantPast {
                RowAction(symbol: copied ? "checkmark" : "doc.on.doc", label: "Copy login", help: "Copy “\(login)”", rowHovered: true) {
                    Clipboard.copy(login)
                    copied = true
                }
            }
            // A countdown only for credentials that run out.
            if status.isTemporary, let remaining {
                Text(remaining)
                    .font(PanelFont.number)
                    .foregroundColor(tint)
                    .help(status.expiresAt.map { "Expires \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
            }
        }
        .panelRow(hovered: isHovered)
        .onHover { isHovered = $0 }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { copied = false }
        }
    }

    private var left: TimeInterval? { status.secondsLeft(now: now) }
    private var isExpired: Bool { status.isTemporary && status.expiresAt != nil && (left ?? 1) <= 0 }
    private var isSoon: Bool { (left ?? .infinity) <= 10 * 60 }

    private var remaining: String? {
        if status.expiresAt == .distantPast { return "logged out" }
        return status.remainingLabel(now: now)
    }

    /// Green with time to spare, amber under 10 minutes, red under 2 and when expired.
    private var tint: Color {
        guard status.isTemporary else { return NotchStyle.secondaryText }
        if isExpired || (left ?? .infinity) <= 2 * 60 { return NotchStyle.failure }
        if isSoon { return NotchStyle.warning }
        return status.expiresAt == nil ? NotchStyle.secondaryText : NotchStyle.success
    }

    private var detailLine: String {
        let kind: String
        switch status.kind {
        case .sso: kind = "SSO"
        case .assumedRole: kind = status.expiresAt == nil ? "assumed role · run a command to refresh" : "assumed role"
        case .sessionKeys: kind = "session credentials"
        case .staticKeys: kind = ""
        case .credentialProcess: kind = "credential_process"
        case .unknown: kind = "profile"
        }
        // Long-lived keys: the account and region, not "no expiry".
        let parts = [kind.isEmpty ? nil : kind, status.accountLine].compactMap { $0 }
        if parts.isEmpty { return status.kind == .staticKeys ? "long-lived keys" : "profile" }
        return parts.joined(separator: " · ")
    }
}

/// An NSMenu whose items run closures, shown at the mouse pointer.
final class ClosureMenu: NSObject {
    private let menu = NSMenu()
    private var actions: [() -> Void] = []

    override init() {
        super.init()
        menu.autoenablesItems = false
    }

    func addHeader(_ title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }

    func add(_ title: String, checked: Bool, enabled: Bool, action: @escaping () -> Void) {
        let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: "")
        item.target = self
        item.tag = actions.count
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        actions.append(action)
        menu.addItem(item)
    }

    func addSeparator() {
        menu.addItem(.separator())
    }

    func popUpAtMouse() {
        popUp(at: NSEvent.mouseLocation)
    }

    /// Opens with its top left at `point`, in screen coordinates.
    func popUp(at point: NSPoint) {
        // Blocks until the menu closes, so `self` stays alive for the actions.
        menu.popUp(positioning: nil, at: point, in: nil)
    }

    @objc private func run(_ sender: NSMenuItem) {
        guard actions.indices.contains(sender.tag) else { return }
        actions[sender.tag]()
    }
}
