import LCCCore
import SwiftUI

/// The hover panel: tab picker and the selected tab, laid out below the notch.
struct ExpandedView: View {
    @ObservedObject var state: NotchState
    @ObservedObject var alerts: AlertCenter
    @ObservedObject var ports: PortsStore
    @ObservedObject var containers: ContainersStore
    @ObservedObject var commands: CommandsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(PanelTab.allCases, id: \.self) { tab in
                    TabButton(
                        title: tab.title,
                        count: count(for: tab),
                        showsDot: tab == .containers && containers.needsAttention,
                        isSelected: state.selectedTab == tab
                    ) {
                        state.selectedTab = tab
                    }
                }
                Spacer(minLength: 0)
                if let alert = alerts.current {
                    Label(alert.title, systemImage: alert.symbolName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(NotchStyle.color(for: alert.severity))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 180, alignment: .trailing)
                }
            }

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
        .padding(.top, state.notchSize.height + 6)
        // 14pt inside the body, which starts after the top flare, so 14pt row
        // corners sit concentric with the 28pt bottom corners.
        .padding(.horizontal, NotchLayout.corners(for: .expanded).top + 14)
        .padding(.bottom, 14)
        .frame(width: NotchLayout.expandedSize.width, height: NotchLayout.expandedSize.height, alignment: .top)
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

private struct TabButton: View {
    let title: String
    let count: String?
    let showsDot: Bool
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                if let count {
                    Text(count)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(isSelected ? .black.opacity(0.6) : NotchStyle.tertiaryText)
                }
                if showsDot {
                    Circle().fill(NotchStyle.failure).frame(width: 6, height: 6)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(isSelected ? .black : NotchStyle.secondaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(isSelected ? Color.white : Color.white.opacity(0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
