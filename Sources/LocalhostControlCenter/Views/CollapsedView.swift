import LCCCore
import SwiftUI

/// The resting notch: a status icon in the left wing and the listening port
/// count in the right wing. Nothing is drawn under the physical notch.
struct CollapsedView: View {
    @ObservedObject var state: NotchState
    @ObservedObject var ports: PortsStore
    @ObservedObject var containers: ContainersStore

    var body: some View {
        let inset = NotchLayout.outline(for: .collapsed, notchHeight: state.notchSize.height).bodyInset
        let wing = NotchLayout.collapsedWing - inset
        HStack(spacing: 0) {
            Image(systemName: containers.needsAttention ? "exclamationmark.triangle.fill" : "network")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(containers.needsAttention ? NotchStyle.failure : NotchStyle.primaryText)
                .frame(width: wing)

            Spacer(minLength: state.notchSize.width)

            Text(portLabel)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(NotchStyle.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: wing)
        }
        // Keep the wings inside the body, clear of the transparent top flare.
        .padding(.horizontal, inset)
        .frame(height: state.notchSize.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture { state.toggle() }
        .help(helpText)
    }

    private var portLabel: String {
        if !ports.hasLoaded { return ":…" }
        if ports.lastError != nil && ports.ports.isEmpty { return ":?" }
        return ":\(ports.ports.count)"
    }

    private var helpText: String {
        var parts = ["\(ports.ports.count) listening ports"]
        if case .connected = containers.connection {
            parts.append("\(containers.runningCount) running containers")
        }
        return parts.joined(separator: ", ")
    }
}
