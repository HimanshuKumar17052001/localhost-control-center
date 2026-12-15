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

        var isToast: Bool {
            if case .toast = self { return true }
            return false
        }
    }

    let motion: NotchMotion
    private let window: NotchPanel
    private let surface: NotchSurface
    private let state: NotchState
    private let alertCenter: AlertCenter
    private let hover = HoverMonitor()
    private let keyRelease = KeyReleasePanel()
    private var geometry: NotchGeometry
    private var target: Target = .collapsed
    private var targetParams: SilhouetteParams
    /// Height of the panel content below the body's top, reported by the panel.
    private var contentHeight: CGFloat = 300
    private var toastSize = CGSize(width: 240, height: 42)
    private var keyMonitor: Any?
    private var cancellables = Set<AnyCancellable>()

    /// The three parts are separate SwiftUI views, each laid out once at its final
    /// size; the motion only clips and fades them.
    init<Wings: View, Toast: View, Panel: View>(
        state: NotchState,
        alertCenter: AlertCenter,
        @ViewBuilder wings: () -> Wings,
        @ViewBuilder toast: () -> Toast,
        panel: (@escaping (CGFloat) -> Void) -> Panel
    ) {
        self.state = state
        self.alertCenter = alertCenter
        geometry = ScreenGeometry.current()
        let g = NotchWindowController.targetGeometry(geometry)
        state.geometry = g
        state.hasNotch = geometry.hasNotch
        targetParams = SilhouetteTargets.collapsed(g)
        window = NotchPanel(contentRect: geometry.expandedFrame(size: NotchLayout.windowSize))

        var reportHeight: (CGFloat) -> Void = { _ in }
        func host<V: View>(_ view: V) -> NSView {
            let hosting = NotchHostingView(rootView: view.environment(\.colorScheme, .dark))
            hosting.sizingOptions = []
            return hosting
        }
        surface = NotchSurface(
            size: NotchLayout.windowSize,
            wings: host(WingsRoot(state: state, content: wings())),
            toast: host(BodyRoot(state: state, width: { $0.toastWidth }, content: toast())),
            panel: host(BodyRoot(state: state, width: { _ in NotchLayout.panelWidth }, content: panel { reportHeight($0) }))
        )
        surface.setGeometry(g)
        window.contentView = surface.view
        motion = NotchMotion(resting: targetParams, surface: surface)
        motion.reduceMotion = { AccessibilityDisplay.reduceMotion }
        surface.reduceTransparency = AccessibilityDisplay.reduceTransparency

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

    /// The open panel's body on screen, for placing a menu opened from its header.
    var panelBodyFrame: CGRect? {
        guard state.isExpanded else { return nil }
        let rects = targetParams.hitRects(windowFrame: window.frame)
        return rects.count > 1 ? rects[1] : nil
    }

    /// Opened from the menu bar item: take keyboard focus so Esc works at once. The
    /// panel may take the keyboard only once `apply` has run for the open state, on
    /// the next turn of the run loop.
    func focusPanel() {
        guard state.isExpanded else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.state.isExpanded else { return }
            self.window.allowsKey = true
            self.window.makeKey()
        }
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

    /// What a change of target is called in the motion log.
    private static func kind(from old: Target, to new: Target) -> String {
        switch (old, new) {
        case (.expanded, .expanded): return "resize"
        case (_, .expanded): return "open"
        case (.expanded, _): return "close"
        case (.toast, .toast): return "toast-next"
        case (_, .toast): return "toast-in"
        case (.toast, _): return "toast-out"
        default: return "rest"
        }
    }

    private func apply(animated: Bool) {
        let next = currentTarget()
        if case .toast(let alert) = next {
            toastSize = ToastView.size(for: alert, details: alertCenter.toastDetails)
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
        let kind = NotchWindowController.kind(from: target, to: next)
        target = next
        targetParams = nextParams
        let content: Double = next == .expanded ? 1 : 0
        let toast: Double = next.isToast ? 1 : 0
        let wings: Double = next.isToast ? 0 : 1
        surface.wings.acceptsHits = !next.isToast
        surface.toast.acceptsHits = next.isToast
        surface.panel.acceptsHits = next == .expanded
        window.allowsKey = next == .expanded
        // Closing: the keyboard goes back to the app being typed in.
        if next != .expanded { keyRelease.release(from: window) }
        surface.reduceTransparency = AccessibilityDisplay.reduceTransparency
        if animated {
            motion.transition(to: nextParams, content: content, toast: toast, wings: wings, growing: growing, kind: kind)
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
            .sink { [weak self] expanded in
                if !expanded { KeyboardNavigation.shared.end() }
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

        // The motion log notes where typing goes (tests check that toasts never take it).
        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification, object: window)
            .sink { _ in MotionProbe.note("key-on") }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: window)
            .sink { _ in MotionProbe.note("key-off") }
            .store(in: &cancellables)

        NotificationCenter.default
            .publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.screenParametersChanged() }
            .store(in: &cancellables)
        // Reduce Transparency and Reduce Motion apply as soon as they change.
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.surface.reduceTransparency = AccessibilityDisplay.reduceTransparency }
            .store(in: &cancellables)
    }

    private func screenParametersChanged() {
        geometry = ScreenGeometry.current()
        let g = NotchWindowController.targetGeometry(geometry)
        state.geometry = g
        state.hasNotch = geometry.hasNotch
        surface.setGeometry(g)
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
        // Text typed in a field here (a command, a branch name, a bookmark).
        hover.holdsOpen = { [weak self] in
            guard let self, self.window.isKeyWindow, let editor = self.window.firstResponder as? NSTextView else { return false }
            return editor.isEditable && !editor.string.isEmpty
        }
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
            // The pointer is back in use: rows show actions on hover only.
            KeyboardNavigation.shared.end()
            guard let self, self.state.isExpanded, !self.window.isKeyWindow else { return }
            let rects = self.targetParams.hitRects(windowFrame: self.window.frame)
            if rects.count > 1, rects[1].contains(location) { self.window.makeKey() }
        }
    }

    /// Esc closes the panel, unless a text field (renaming a port) is being edited.
    /// Tab starts keyboard use: the focused row then shows its actions.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.state.isExpanded else { return event }
            if event.keyCode == 48 { KeyboardNavigation.shared.begin() }
            guard event.keyCode == 53 else { return event }
            if let responder = event.window?.firstResponder, responder is NSTextView { return event }
            self.state.collapse()
            return nil
        }
    }
}

/// The accessibility display settings the notch follows. Each can also be forced on
/// for this app alone (`defaults write dev.localhostcontrolcenter.app reduceMotion
/// -bool YES`, same for `reduceTransparency`), to try it without changing the system.
enum AccessibilityDisplay {
    static var reduceMotion: Bool {
        UserDefaults.standard.bool(forKey: "reduceMotion") || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static var reduceTransparency: Bool {
        UserDefaults.standard.bool(forKey: "reduceTransparency") || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }
}

/// The wing counters, laid out over the strip at the top of the window.
struct WingsRoot<Content: View>: View {
    @ObservedObject var state: NotchState
    let content: Content

    var body: some View {
        content
            .frame(width: state.stripWidth, height: state.notchHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// The toast or the panel: `width` wide, at the top of its view (which starts at the
/// body's top).
struct BodyRoot<Content: View>: View {
    @ObservedObject var state: NotchState
    let width: (NotchState) -> CGFloat
    let content: Content

    var body: some View {
        content
            .frame(width: width(state))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
