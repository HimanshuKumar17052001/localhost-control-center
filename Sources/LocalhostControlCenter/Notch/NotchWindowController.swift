import AppKit
import Combine
import LCCCore
import SwiftUI

/// Owns the notch panel, sizes it for the collapsed, flashing and expanded
/// states, and expands or collapses it on hover.
@MainActor
final class NotchWindowController {
    private let panel: NotchPanel
    private let state: NotchState
    private let alertCenter: AlertCenter
    private let hover = HoverMonitor()
    private var geometry: NotchGeometry
    private var targetFrame: CGRect
    private var cancellables = Set<AnyCancellable>()

    init<Content: View>(state: NotchState, alertCenter: AlertCenter, content: Content) {
        self.state = state
        self.alertCenter = alertCenter
        geometry = ScreenGeometry.current()
        targetFrame = geometry.collapsedFrame(sideWidth: NotchLayout.collapsedWing)
        panel = NotchPanel(contentRect: targetFrame)

        let hostingView = NotchHostingView(rootView: content)
        // The controller decides the window size; SwiftUI must not resize the panel.
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(origin: .zero, size: targetFrame.size)
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView

        publishGeometry()
        configureHover()
        observe()
    }

    func show() {
        apply(expanded: state.isExpanded, alert: alertCenter.current, animated: false, force: true)
        panel.orderFrontRegardless()
        hover.start()
    }

    // MARK: - State

    private func observe() {
        // @Published emits before the property changes, so use the emitted values.
        state.$isExpanded
            .removeDuplicates()
            .combineLatest(alertCenter.$current.removeDuplicates())
            .dropFirst()
            .sink { [weak self] expanded, alert in
                self?.apply(expanded: expanded, alert: alert, animated: true, force: false)
            }
            .store(in: &cancellables)

        NotificationCenter.default
            .publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.screenParametersChanged() }
            .store(in: &cancellables)
    }

    private func apply(expanded: Bool, alert: FlashAlert?, animated: Bool, force: Bool) {
        let mode: NotchMode
        if expanded {
            mode = .expanded
        } else if let alert {
            mode = .flashing(alert)
        } else {
            mode = .collapsed
        }
        guard force || mode != state.mode else { return }

        let frame = self.frame(for: mode)
        targetFrame = frame
        if animated {
            let curve = NotchLayout.timingCurve
            withAnimation(.timingCurve(curve.c0x, curve.c0y, curve.c1x, curve.c1y, duration: NotchLayout.animationDuration)) {
                state.mode = mode
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NotchLayout.animationDuration
                context.timingFunction = CAMediaTimingFunction(
                    controlPoints: Float(curve.c0x), Float(curve.c0y), Float(curve.c1x), Float(curve.c1y)
                )
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            state.mode = mode
            panel.setFrame(frame, display: true)
        }
        hover.stateDidChange(expanded: expanded)
    }

    private func frame(for mode: NotchMode) -> CGRect {
        switch mode {
        case .collapsed:
            return geometry.collapsedFrame(sideWidth: NotchLayout.collapsedWing)
        case .flashing:
            return geometry.flashFrame(sideWidth: NotchLayout.flashWing, extraHeight: NotchLayout.flashLineHeight)
        case .expanded:
            return geometry.expandedFrame(size: NotchLayout.expandedSize)
        }
    }

    private func screenParametersChanged() {
        geometry = ScreenGeometry.current()
        publishGeometry()
        apply(expanded: state.isExpanded, alert: alertCenter.current, animated: false, force: true)
        panel.orderFrontRegardless()
    }

    private func publishGeometry() {
        state.hasNotch = geometry.hasNotch
        state.notchSize = geometry.notchRect.size
    }

    // MARK: - Hover

    private func configureHover() {
        hover.hitRects = { [weak self] in
            guard let self else { return [] }
            let outline = NotchLayout.outline(for: self.state.mode, notchHeight: self.geometry.notchHeight)
            return NotchOutline.hitRects(forWindowFrame: self.targetFrame, metrics: outline)
        }
        hover.isExpanded = { [weak self] in self?.state.isExpanded ?? false }
        hover.onExpand = { [weak self] in
            guard let self else { return }
            // Hovering a flash opens the tab it is about. Expand first so dismissing
            // the flash does not briefly collapse the panel.
            let alert = self.alertCenter.current
            if let alert { self.state.selectedTab = alert.targetTab }
            self.state.expand()
            if alert != nil { self.alertCenter.dismissCurrent() }
        }
        hover.onCollapse = { [weak self] in
            self?.state.collapse()
        }
    }
}
