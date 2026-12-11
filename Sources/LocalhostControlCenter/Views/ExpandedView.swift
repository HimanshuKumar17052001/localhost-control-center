import LCCCore
import SwiftUI

/// The hover panel: a segmented tab bar and the selected tab, laid out below the
/// notch. The current alert sits in the empty area right of the notch.
struct ExpandedView: View {
    @ObservedObject var state: NotchState
    @ObservedObject var alerts: AlertCenter
    @ObservedObject var ports: PortsStore
    @ObservedObject var containers: ContainersStore
    @ObservedObject var commands: CommandsStore
    @Namespace private var tabNamespace

    var body: some View {
        // 14pt inside the body, which starts after the shoulder and the ear, so
        // 14pt row corners sit concentric with the 28pt bottom corners.
        let sideInset = NotchLayout.outline(for: .expanded, notchHeight: state.notchSize.height).bodyInset + 14
        VStack(spacing: 10) {
            tabBar

            Group {
                switch state.selectedTab {
                case .ports:
                    PortsTab(ports: ports, containers: containers)
                case .containers:
                    ContainersTab(containers: containers)
                case .commands:
                    CommandsTab(commands: commands)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.top, state.notchSize.height + 8)
        .padding(.horizontal, sideInset)
        .padding(.bottom, 14)
        .frame(width: NotchLayout.expandedSize.width, height: NotchLayout.expandedSize.height, alignment: .top)
        .overlay(alignment: .topTrailing) {
            if let alert = alerts.current {
                // Tail truncation keeps the subject ("acme-worker-1 is unhe…",
                // "exit 1 · terraform ap…"); the tooltip has the full text.
                Label(alert.title, systemImage: alert.symbolName)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundColor(NotchStyle.color(for: alert.severity))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: alertMaxWidth(trailingInset: sideInset), alignment: .trailing)
                    .frame(height: state.notchSize.height)
                    .padding(.trailing, sideInset)
                    .help(alert.detail ?? alert.title)
            }
        }
    }

    /// One capsule track with a selection capsule that slides between segments.
    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(PanelTab.allCases, id: \.self) { tab in
                TabSegment(
                    title: tab.title,
                    count: count(for: tab),
                    showsDot: tab == .containers && containers.needsAttention,
                    isSelected: state.selectedTab == tab,
                    namespace: tabNamespace
                ) {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        state.selectedTab = tab
                    }
                }
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.white.opacity(0.06)))
    }

    /// Width left for the alert between the notch and the trailing inset, with a
    /// 12pt gap to the notch.
    private func alertMaxWidth(trailingInset: CGFloat) -> CGFloat {
        let side = (NotchLayout.expandedSize.width - state.notchSize.width) / 2
        return max(0, side - trailingInset - 12)
    }

    private func count(for tab: PanelTab) -> String? {
        switch tab {
        case .ports:
            return ports.hasLoaded && ports.lastError == nil ? "\(ports.ports.count)" : nil
        case .containers:
            guard case .connected = containers.connection else { return nil }
            return "\(containers.runningCount)/\(containers.containers.count)"
        case .commands:
            return commands.events.isEmpty ? nil : "\(commands.events.count)"
        }
    }
}

private struct TabSegment: View {
    let title: String
    let count: String?
    let showsDot: Bool
    let isSelected: Bool
    let namespace: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                if let count {
                    Text(count)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundColor(isSelected ? NotchStyle.secondaryText : NotchStyle.tertiaryText)
                }
                if showsDot {
                    Circle().fill(NotchStyle.failure).frame(width: 5, height: 5)
                }
            }
            .foregroundColor(isSelected ? NotchStyle.primaryText : NotchStyle.secondaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background {
                if isSelected {
                    Capsule()
                        .fill(Color.white.opacity(0.14))
                        .matchedGeometryEffect(id: "tabSelection", in: namespace)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
