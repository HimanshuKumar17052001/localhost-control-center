import LCCCore
import SwiftUI

/// Root of the notch panel. Draws the black notch shape and switches between
/// the collapsed, flashing and expanded content.
struct NotchRootView: View {
    @ObservedObject var state: NotchState
    @ObservedObject var alerts: AlertCenter
    let ports: PortsStore
    let containers: ContainersStore
    let commands: CommandsStore

    var body: some View {
        let corners = NotchLayout.corners(for: state.mode)
        let shape = NotchShape(topRadius: corners.top, bottomRadius: corners.bottom)
        ZStack(alignment: .top) {
            shape.fill(Color.black)
            content
                .transition(.opacity)
        }
        .clipShape(shape)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var content: some View {
        switch state.mode {
        case .collapsed:
            CollapsedView(state: state, ports: ports, containers: containers)
        case .flashing(let alert):
            FlashView(alert: alert, notchSize: state.notchSize) {
                state.expand(tab: alert.targetTab)
                alerts.dismissCurrent()
            }
        case .expanded:
            ExpandedView(state: state, alerts: alerts, ports: ports, containers: containers, commands: commands)
        }
    }
}
