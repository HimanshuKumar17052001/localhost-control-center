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

/// The resting notch: in the left wing the kubectl dot and the containers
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

    var body: some View {
        let content = WingContent(ports: ports, containers: containers, kube: kube, aws: aws, disk: disk)
        let side = NotchLayout.wing - NotchLayout.flare
        HStack(spacing: 0) {
            HStack(spacing: 3) {
                if let dot = content.kubeDot {
                    Circle().fill(dot).frame(width: 6, height: 6).padding(.trailing, 1)
                }
                Image(systemName: content.containerSymbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(content.containerColor)
                if let count = content.containerCount {
                    Text(count).font(PanelFont.notchNumber).foregroundColor(content.containerColor)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(width: side, alignment: .trailing)
            .padding(.trailing, 2)

            Spacer(minLength: 0)

            HStack(spacing: 3) {
                Image(systemName: content.rightSymbol)
                    .font(.system(size: 10.5, weight: .semibold))
                if let text = content.rightText {
                    Text(text).font(PanelFont.notchNumber)
                }
            }
            .foregroundColor(content.rightColor)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(width: side, alignment: .leading)
            .padding(.leading, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(content.rightAccessibility)
        }
        .padding(.horizontal, NotchLayout.flare)
        .contentShape(Rectangle())
        .onTapGesture { state.toggle() }
        .help(helpText)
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
        return parts.joined(separator: "\n")
    }
}
