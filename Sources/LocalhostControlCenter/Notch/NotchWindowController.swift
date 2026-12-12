import AppKit
import Combine
import LCCCore
import SwiftUI

/// Owns the one notch window. The collapsed strip, the toast and the open panel
/// are three targets of one outline that `NotchMotion` animates; the window
/// itself never moves or resizes. Its transparent pixels pass clicks through to
/// the menu bar and windows below.
@MainActor
final class NotchWindowController {
    enum Target: Equatable {
        case collapsed
        case toast(FlashAlert)
        case expanded

        var rank: Int {
            switch self {
            case .collapsed: return 0
            case .toast: return 1
            case .expanded: return 2
            }
        }
    }

    let motion: NotchMotion
    private let window: NotchPanel
    private let material = SilhouetteMaterialView()
    private let state: NotchState
    private let alertCenter: AlertCenter
    private let hover = HoverMonitor()
    private var geometry: NotchGeometry
    private var target: Target = .collapsed
    private var targetParams: SilhouetteParams
    /// Height of the panel content below the body's top, reported by the panel.
    private var contentHeight: CGFloat = 300
    private var toastSize = CGSize(width: 240, height: 42)
    private var keyMonitor: Any?
    private var cancellables = Set<AnyCancellable>()

    init<Content: View>(
        state: NotchState,
        alertCenter: AlertCenter,
        content: (NotchMotion, @escaping (CGFloat) -> Void) -> Content
    ) {
        self.state = state
        self.alertCenter = alertCenter
        geometry = ScreenGeometry.current()
        let g = NotchWindowController.targetGeometry(geometry)
        targetParams = SilhouetteTargets.collapsed(g)
        motion = NotchMotion(resting: targetParams)
        window = NotchPanel(contentRect: geometry.expandedFrame(size: NotchLayout.windowSize))

        let container = NSView(frame: NSRect(origin: .zero, size: NotchLayout.windowSize))
        material.frame = container.bounds
        material.autoresizingMask = [.width, .height]
        container.addSubview(material)
        var reportHeight: (CGFloat) -> Void = { _ in }
        let hosting = NotchHostingView(rootView: content(motion) { reportHeight($0) })
        hosting.sizingOptions = []
        hosting.frame = container.bounds
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        window.contentView = container
        motion.attach(to: hosting)
        motion.onFrame = { [weak self] frame in self?.material.update(frame.params) }
        material.update(motion.frame.params)

        state.geometry = g
        state.hasNotch = geometry.hasNotch
        reportHeight = { [weak self] height in self?.contentHeightChanged(height) }
        configureHover()
        observe()
    }

    func show() {
        apply(animated: false)
        window.orderFrontRegardless()
        hover.start()
        installKeyMonitor()
    }

    /// Opened from the menu bar item: take keyboard focus so Esc works at once.
    func focusPanel() {
        if state.isExpanded { window.makeKey() }
    }

    // MARK: - Targets

    private static func targetGeometry(_ geometry: NotchGeometry) -> SilhouetteTargets.Geometry {
        SilhouetteTargets.Geometry(
            notchWidth: geometry.notchWidth, notchHeight: geometry.notchHeight,
            menuBarHeight: geometry.menuBarHeight, wing: NotchLayout.wing, flare: NotchLayout.flare
        )
    }

    private func currentTarget() -> Target {
        if state.isExpanded { return .expanded }
        if let alert = alertCenter.current { return .toast(alert) }
        return .collapsed
    }

    private func params(for target: Target) -> SilhouetteParams {
        let g = state.geometry
        switch target {
        case .collapsed:
            return SilhouetteTargets.collapsed(g)
        case .toast:
            return SilhouetteTargets.toast(g, contentSize: toastSize)
        case .expanded:
            let maxContent = NotchLayout.maxOutlineHeight - g.bodyTop
            return SilhouetteTargets.expanded(g, width: NotchLayout.panelWidth, contentHeight: min(contentHeight, maxContent))
        }
    }

    private func apply(animated: Bool) {
        let next = currentTarget()
        if case .toast(let alert) = next {
            toastSize = ToastView.size(for: alert)
            // The body is at least wide enough for its curves; lay the text out at that width.
            state.toastWidth = SilhouetteTargets.toast(state.geometry, contentSize: toastSize).bodyWidth
        }
        let nextParams = params(for: next)
        let growing: Bool
        if next.rank != target.rank {
            growing = next.rank > target.rank
        } else {
            growing = nextParams.height >= targetParams.height
        }
        target = next
        targetParams = nextParams
        let content: Double = next == .expanded ? 1 : 0
        let toast: Double
        if case .toast = next { toast = 1 } else { toast = 0 }
        let wings: Double = toast > 0 ? 0 : 1
        if animated {
            motion.transition(to: nextParams, content: content, toast: toast, wings: wings, growing: growing)
        } else {
            motion.jump(to: nextParams, content: content, toast: toast, wings: wings)
        }
        hover.stateDidChange(expanded: state.isExpanded)
    }

    private func contentHeightChanged(_ height: CGFloat) {
        guard abs(height - contentHeight) >= 0.5 else { return }
        contentHeight = height
        if target == .expanded { apply(animated: true) }
    }

    // MARK: - Observation

    private func observe() {
        // @Published emits before the property changes, so apply on the next turn.
        state.$isExpanded
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.apply(animated: true) }
            }
            .store(in: &cancellables)
        alertCenter.$current
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.apply(animated: true) }
            }
            .store(in: &cancellables)

        NotificationCenter.default
            .publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.screenParametersChanged() }
            .store(in: &cancellables)
    }

    private func screenParametersChanged() {
        geometry = ScreenGeometry.current()
        state.geometry = NotchWindowController.targetGeometry(geometry)
        state.hasNotch = geometry.hasNotch
        window.setFrame(geometry.expandedFrame(size: NotchLayout.windowSize), display: true)
        apply(animated: false)
        window.orderFrontRegardless()
    }

    // MARK: - Hover, clicks, Esc

    private func configureHover() {
        hover.window = window
        // The window is 408x600 but only the outline is visible: outside it the
        // window takes no mouse events, so clicks reach the menu bar and windows below.
        window.ignoresMouseEvents = true
        hover.onPointer = { [weak self] inside in
            guard let self, self.window.ignoresMouseEvents == inside else { return }
            self.window.ignoresMouseEvents = !inside
        }
        hover.hitRects = { [weak self] in
            guard let self else { return [] }
            return self.targetParams.hitRects(windowFrame: self.window.frame)
        }
        hover.isExpanded = { [weak self] in self?.state.isExpanded ?? false }
        // A toast pauses while the pointer is on it; a click on it opens the panel.
        hover.expandsOnHover = { [weak self] in self?.alertCenter.current == nil }
        hover.onInsideChange = { [weak self] inside in
            guard let self, self.alertCenter.current != nil else { return }
            if inside { self.alertCenter.pause() } else { self.alertCenter.resume() }
        }
        hover.onExpand = { [weak self] in
            self?.state.expand()
        }
        hover.onCollapse = { [weak self] in
            self?.state.collapse()
        }
        // Keyboard focus only once the pointer is in the panel body, so hovering the
        // notch while typing elsewhere never takes the keystrokes.
        hover.onMoveWhileExpanded = { [weak self] location in
            guard let self, self.state.isExpanded, !self.window.isKeyWindow else { return }
            let rects = self.targetParams.hitRects(windowFrame: self.window.frame)
            if rects.count > 1, rects[1].contains(location) { self.window.makeKey() }
        }
    }

    /// Esc closes the panel, unless a text field (renaming a port) is being edited.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53, self.state.isExpanded else { return event }
            if let responder = event.window?.firstResponder, responder is NSTextView { return event }
            self.state.collapse()
            return nil
        }
    }
}
