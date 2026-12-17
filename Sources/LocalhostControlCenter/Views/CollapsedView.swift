import AppKit
import LCCCore
import SwiftUI

/// What the two wings show. Every number has a glyph in front of it, and the
/// values are the last known ones, so the strip is never empty or a placeholder.
struct WingContent: Equatable {
    /// Red for a production kubectl context, grey for others, nil without one.
    var kubeDot: Color?
    var containerSymbol: String
    var containerColor: Color
    /// "0/1": running of all containers. Nil when Docker never answered.
    var containerCount: String?
    var rightSymbol: String
    var rightText: String?
    var rightColor: Color
    var rightAccessibility: String

    @MainActor
    init(ports: PortsStore, containers: ContainersStore, kube: KubeStore, aws: AWSStore, disk: DiskStore) {
        if kube.current != nil {
            kubeDot = kube.isProduction ? NotchStyle.failure : Color.white.opacity(0.5)
        }
        if containers.needsAttention {
            containerSymbol = "exclamationmark.triangle.fill"
            containerColor = NotchStyle.failure
        } else {
            containerSymbol = "shippingbox.fill"
            // Docker not running: the glyph dims; the count stays the last known one.
            containerColor = containers.isReachable ? NotchStyle.primaryText : NotchStyle.secondaryText
        }
        containerCount = containers.countsLabel

        let status = aws.status
        let left = status?.secondsLeft(now: aws.now)
        if let status, status.isTemporary, let left, status.expiresAt != .distantPast, left <= 10 * 60 {
            rightSymbol = left <= 0 ? "key.slash" : "key.fill"
            rightText = left <= 0 ? "exp" : "\(max(Int((left / 60).rounded(.up)), 0))m"
            rightColor = left <= 2 * 60 ? NotchStyle.failure : NotchStyle.warning
            rightAccessibility = left <= 0 ? "AWS credentials expired" : "AWS credentials expire in \(rightText ?? "")"
        } else if disk.showsLow, let space = disk.space {
            // While the disk is almost full (until it is over 15% again, or hidden for today).
            rightSymbol = "internaldrive"
            rightText = space.percentLabel
            rightColor = NotchStyle.warning
            rightAccessibility = "Disk, \(space.percentFree) percent free"
        } else {
            rightSymbol = "dot.radiowaves.left.and.right"
            let count = ports.hasLoaded ? ports.ports.count : ports.lastKnownCount
            rightText = count.map(String.init)
            rightColor = NotchStyle.primaryText
            rightAccessibility = "Listening ports, \(rightText ?? "unknown")"
        }
    }
}

/// The resting widget, the same counters wherever it is. In the notch: in the left wing the kubectl dot and the containers
/// ("0/1" running of all), in the right wing the listening ports, or an AWS
/// countdown when temporary credentials run out within 10 minutes. Each wing is
/// at most 52pt; names live in the panel.
struct CollapsedView: View {
    @ObservedObject var state: NotchState
    @ObservedObject var ports: PortsStore
    @ObservedObject var containers: ContainersStore
    @ObservedObject var kube: KubeStore
    @ObservedObject var aws: AWSStore
    @ObservedObject var disk: DiskStore
    let onTap: () -> Void

    var body: some View {
        let content = WingContent(ports: ports, containers: containers, kube: kube, aws: aws, disk: disk)
        Group {
            switch state.edge {
            case nil where state.hasNotch: wings(content)
            case nil, .top, .bottom: flat(content)
            case .left, .right: upright(content)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .help(helpText)
    }

    /// Beside the notch.
    private func wings(_ content: WingContent) -> some View {
        let side = NotchLayout.wing - NotchLayout.flare
        return HStack(spacing: 0) {
            HStack(spacing: 3) {
                kubeDot(content).padding(.trailing, 1)
                containerGlyph(content)
                containerCount(content)
            }
            .frame(width: side, alignment: .trailing)
            .padding(.trailing, 2)
            Spacer(minLength: 0)
            HStack(spacing: 3) {
                rightGlyph(content)
                rightText(content)
            }
            .frame(width: side, alignment: .leading)
            .padding(.leading, 2)
            .modifier(RightCounter(content: content))
        }
        .padding(.horizontal, NotchLayout.flare)
    }

    /// The pill along the top or the bottom of a screen, and the tab the app draws at the top
    /// of one without a notch.
    private func flat(_ content: WingContent) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                kubeDot(content)
                containerGlyph(content)
                containerCount(content)
            }
            HStack(spacing: 4) {
                rightGlyph(content)
                rightText(content)
            }
            .modifier(RightCounter(content: content))
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The pill at a side: each number under its glyph, as wide as the pill allows.
    private func upright(_ content: WingContent) -> some View {
        VStack(spacing: 8) {
            VStack(spacing: 1) {
                containerGlyph(content).overlay(alignment: .topLeading) { kubeDot(content).offset(x: -8, y: -3) }
                containerCount(content)
            }
            VStack(spacing: 1) {
                rightGlyph(content)
                rightText(content)
            }
            .modifier(RightCounter(content: content))
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func kubeDot(_ content: WingContent) -> some View {
        if let dot = content.kubeDot { Circle().fill(dot).frame(width: 6, height: 6) }
    }

    private func containerGlyph(_ content: WingContent) -> some View {
        Image(systemName: content.containerSymbol).font(.system(size: 10.5, weight: .semibold)).foregroundColor(content.containerColor)
    }

    @ViewBuilder
    private func containerCount(_ content: WingContent) -> some View {
        if let count = content.containerCount { Text(count).font(PanelFont.notchNumber).foregroundColor(content.containerColor) }
    }

    private func rightGlyph(_ content: WingContent) -> some View {
        Image(systemName: content.rightSymbol).font(.system(size: 10.5, weight: .semibold))
    }

    @ViewBuilder
    private func rightText(_ content: WingContent) -> some View {
        if let text = content.rightText { Text(text).font(PanelFont.notchNumber) }
    }

    private var helpText: String {
        var parts: [String] = []
        if let context = kube.current {
            parts.append("kubectl \(KubeProduction.shortName(context.name)) · \(context.effectiveNamespace)\(kube.isProduction ? " (production)" : "")")
        }
        if let status = aws.status {
            parts.append("AWS \(status.profile)\(status.remainingLabel(now: aws.now).map { " · \($0)" } ?? "")")
        }
        if let counts = containers.lastKnownCounts {
            parts.append("Containers: \(counts.running) running of \(counts.total)\(containers.isReachable ? "" : " (Docker not running)")")
        }
        parts.append("Listening ports: \(ports.hasLoaded ? ports.ports.count : (ports.lastKnownCount ?? 0))")
        if disk.showsLow, let space = disk.space {
            parts.append("Disk: \(space.percentLabel) free (\(space.availableLabel))")
        }
        parts.append("Drag it to any edge of the screen")
        return parts.joined(separator: "\n")
    }
}

/// The ports, the credentials' time or the disk: one element with one name.
private struct RightCounter: ViewModifier {
    let content: WingContent

    func body(content view: Content) -> some View {
        view
            .foregroundColor(content.rightColor)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(content.rightAccessibility)
    }
}
