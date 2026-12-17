import AppKit
import Combine
import LCCCore
import SwiftUI

/// Owns the one notch window. The collapsed strip, the toast and the open panel
/// are three targets of one outline that `NotchMotion` animates; the window
/// itself never resizes. Its transparent pixels pass clicks through to
/// the menu bar and windows below.
///
/// The widget can be dragged to an edge of any screen (WidgetMover). There the same
/// window, views and motion draw a pill that grows into the toast and the panel
/// (DockLayout); only then does the window move.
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
    private let mover = WidgetMover()
    private let flight = WindowFlight()
    /// Where the user wants it. It stays so when that display is unplugged.
    private(set) var place: WidgetPlace
    /// Set at an edge; nil in the notch, and while that edge's display is missing.
    private var layout: DockLayout?
    /// In the user's hand or on its way to its place: only the pill shows.
    private(set) var isMoving = false
    /// In the hand only: the window has the keyboard then, for Esc.
    private var isHeld = false
    private let defaults: UserDefaults
    static let placeKey = "widgetPlace"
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
        defaults: UserDefaults = .standard,
        @ViewBuilder wings: () -> Wings,
        @ViewBuilder toast: () -> Toast,
        panel: (@escaping (CGFloat) -> Void) -> Panel
    ) {
        self.state = state
        self.alertCenter = alertCenter
        self.defaults = defaults
        place = defaults.string(forKey: NotchWindowController.placeKey).flatMap(WidgetPlace.init(text:)) ?? .notch
        geometry = ScreenGeometry.geometry(for: place)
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
            panel: host(BodyRoot(state: state, width: { _ in NotchLayout.panelWidth }, followsGrowth: true, content: panel { reportHeight($0) }))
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
        settle()
        apply(animated: false)
        window.orderFrontRegardless()
        hover.start()
        mover.start()
        installKeyMonitor()
    }

    /// The open panel's body on screen, for placing a menu opened from its header.
    var panelBodyFrame: CGRect? {
        state.isExpanded ? targetParams.bodyRect(windowFrame: window.frame) : nil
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
            menuBarHeight: geometry.menuBarHeight, wing: NotchLayout.wing, flare: NotchLayout.flare, isDrawn: !geometry.hasNotch
        )
    }

    private func currentTarget() -> Target {
        if isMoving { return .collapsed }
        if state.isExpanded { return .expanded }
        if let alert = alertCenter.current { return .toast(alert) }
        return .collapsed
    }

    private func params(for target: Target) -> SilhouetteParams {
        if let layout {
            switch target {
            case .collapsed: return layout.pillShape
            case .toast: return layout.toastShape(toastSize)
            case .expanded: return layout.panelShape(contentHeight: contentHeight)
            }
        }
        let g = state.geometry
        switch target {
        case .collapsed:
            return SilhouetteTargets.collapsed(g)
        case .toast:
            return SilhouetteTargets.toast(g, contentSize: toastSize)
        case .expanded:
            let maxContent = geometry.lowestPanelEdge(tallest: NotchLayout.maxOutlineHeight) - g.bodyTop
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
            state.toastWidth = layout == nil ? SilhouetteTargets.toast(state.geometry, contentSize: toastSize).bodyWidth : toastSize.width
            if let layout { surface.placeToast(layout.toastRect(toastSize)) }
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
        // The notch keeps its counters above the panel, a drawn one above a toast too; the
        // pill turns into either.
        let showsWings = layout == nil ? !next.isToast || state.geometry.isDrawn : next == .collapsed
        let wings: Double = showsWings ? 1 : 0
        surface.wings.acceptsHits = showsWings
        surface.toast.acceptsHits = next.isToast
        surface.panel.acceptsHits = next == .expanded
        window.allowsKey = next == .expanded || isHeld
        // Closing: the keyboard goes back to the app being typed in.
        if !window.allowsKey { keyRelease.release(from: window) }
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
        // Started over a full-screen app, the menu bar's height shows only once it is left.
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.layout == nil, !self.isMoving, self.target == .collapsed, ScreenGeometry.geometry(for: self.shownPlace) != self.geometry else { return }
                self.settle()
                self.apply(animated: false)
            }
            .store(in: &cancellables)
        // Reduce Transparency and Reduce Motion apply as soon as they change.
        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.surface.reduceTransparency = AccessibilityDisplay.reduceTransparency }
            .store(in: &cancellables)
    }

    private func screenParametersChanged() {
        mover.abandon()
        flight.cancel()
        isMoving = false
        isHeld = false
        hover.isSuspended = false
        settle()
        apply(animated: false)
        window.orderFrontRegardless()
    }

    /// The place on the displays there are now.
    var shownPlace: WidgetPlace { place.shown(on: ScreenGeometry.dockScreens()) }

    /// Sets the window, the drawing and the views up for the widget's place.
    private func settle() {
        let place = shownPlace
        geometry = ScreenGeometry.geometry(for: place)
        let g = NotchWindowController.targetGeometry(geometry)
        state.geometry = g
        state.hasNotch = geometry.hasNotch
        layout = layout(for: place)
        if let layout {
            surface.setLayout(layout)
            window.setFrame(layout.windowFrame, display: true)
        } else {
            surface.setGeometry(g)
            window.setFrame(geometry.expandedFrame(size: NotchLayout.windowSize), display: true)
        }
        describe(layout)
    }

    private func describe(_ layout: DockLayout?) {
        if state.edge != layout?.edge { state.edge = layout?.edge }
        if state.growsUp != (layout?.growsUp ?? false) { state.growsUp = layout?.growsUp ?? false }
        // In the notch only a short screen limits it: it fits on any other.
        let lowest = geometry.lowestPanelEdge(tallest: NotchLayout.maxOutlineHeight)
        let limit = layout?.panelHeightLimit ?? (lowest < NotchLayout.maxOutlineHeight ? lowest - state.geometry.bodyTop : .infinity)
        if state.panelHeightLimit != limit { state.panelHeightLimit = limit }
        hover.expandDelay = layout == nil ? HoverMonitor.expandDelay : HoverMonitor.edgeExpandDelay
    }

    private func layout(for place: WidgetPlace) -> DockLayout? {
        guard case .edge(let edge, let along, let id) = place, let screen = ScreenGeometry.dockScreens().first(where: { $0.id == id }) else { return nil }
        return DockLayout(edge: edge, along: along, visible: screen.visible, windowSize: NotchLayout.windowSize, panelWidth: NotchLayout.panelWidth)
    }

    // MARK: - Moving

    /// The menu's Position: the places on the screen it is on, and the notch.
    var choices: [(title: String, place: WidgetPlace)] {
        let screens = ScreenGeometry.dockScreens(), center = isHeld ? carriedCenter : restingCenter
        guard let screen = screens.first(where: { $0.frame.contains(center) }) ?? screens.first else { return [] }
        return WidgetPlace.choices(on: screen, screens: screens)
    }

    /// Moves it to one of them.
    func move(to place: WidgetPlace) {
        // On its way somewhere; in the hand, it leaves the hand.
        guard !isMoving || isHeld else { return }
        let center = isHeld ? carriedCenter : restingCenter
        mover.abandon()
        land(at: place, from: center)
    }

    /// The middle of what shows at rest, on screen.
    private var restingCenter: CGPoint {
        let rect = layout.map { $0.onScreen($0.pill) } ?? geometry.notchRect
        return CGPoint(x: rect.midX, y: rect.midY)
    }

    private func configureMover() {
        mover.window = window
        // The whole resting widget; with the panel open, the strip above it or its header.
        mover.handle = { [weak self] in
            guard let self, !self.isMoving, !self.target.isToast else { return nil }
            var handle = self.targetParams.handleRect(windowFrame: self.window.frame, isOpen: self.target == .expanded, grip: NotchWindowController.grabHeight)
            // The pointer at the very top of the screen is on the edge, not inside.
            handle?.size.height += 4
            return handle
        }
        mover.onPress = { [weak self] in self?.hover.pressed() }
        mover.onLift = { [weak self] in self?.lift() }
        mover.onMove = { [weak self] point in self?.carry(to: point) }
        mover.onDrop = { [weak self] place in
            guard let self else { return }
            self.land(at: place ?? self.place, from: self.carriedCenter)
        }
    }

    /// The grabber and the links of an open panel away from the notch.
    static let grabHeight: CGFloat = 34

    private static let carried = DockLayout.carried(windowSize: NotchLayout.windowSize)

    private var carriedCenter: CGPoint {
        let pill = NotchWindowController.carried.pill
        return CGPoint(x: window.frame.minX + pill.midX, y: window.frame.maxY - pill.midY)
    }

    private func lift() {
        flight.cancel()
        hover.isSuspended = true
        isMoving = true
        isHeld = true
        window.ignoresMouseEvents = false
        let carried = NotchWindowController.carried
        layout = carried
        surface.setLayout(carried)
        describe(carried)
        state.isExpanded = false
        apply(animated: false)
        window.makeKey()
    }

    private func carry(to point: CGPoint) {
        let pill = NotchWindowController.carried.pill
        window.setFrameOrigin(CGPoint(x: point.x - pill.midX, y: point.y + pill.midY - window.frame.height))
    }

    /// From wherever it is to its place, turning into that place's shape on the way.
    private func land(at next: WidgetPlace, from center: CGPoint) {
        place = next
        defaults.set(next.text, forKey: NotchWindowController.placeKey)
        hover.isSuspended = true
        isMoving = true
        isHeld = false
        state.isExpanded = false
        let animated = !AccessibilityDisplay.reduceMotion
        let shown = shownPlace
        let layout = layout(for: shown)
        // To the notch it flies as a pill and opens its wings there.
        let flying = layout ?? NotchWindowController.carried
        self.layout = flying
        surface.setLayout(flying)
        describe(flying)
        let pill = flying.pill
        window.setFrameOrigin(CGPoint(x: center.x - pill.midX, y: center.y + pill.midY - window.frame.height))
        // Nothing is clicked on its way, and the rest of the window is in the way of others.
        window.ignoresMouseEvents = true
        motion.jump(to: flying.carriedShape, content: 0, toast: 0, wings: 1)
        target = .collapsed
        apply(animated: animated)
        let notch = ScreenGeometry.geometry(for: shown).notchRect
        let goal = layout?.windowFrame.origin ?? CGPoint(x: notch.midX - pill.midX, y: notch.midY + pill.midY - window.frame.height)
        flight.fly(window, to: goal, animated: animated) { [weak self] in self?.landed() }
    }

    private func landed() {
        isMoving = false
        settle()
        if layout == nil {
            var closed = SilhouetteTargets.collapsed(state.geometry)
            // A drawn notch is as wide as the pill it came as: it has its numbers at once.
            if geometry.hasNotch {
                closed.neckWidth = state.geometry.notchWidth
                closed.bodyWidth = closed.neckWidth
            }
            motion.jump(to: closed, content: 0, toast: 0, wings: geometry.hasNotch ? 0 : 1)
        }
        // A toast that came meanwhile shows now.
        apply(animated: true)
        hover.isSuspended = false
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
            if self.targetParams.bodyRect(windowFrame: self.window.frame)?.contains(location) == true { self.window.makeKey() }
        }
        configureMover()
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
        let pill = state.edge.map(DockLayout.pillSize)
        content
            .frame(width: pill?.width ?? state.stripWidth, height: pill?.height ?? state.notchHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// The toast or the panel: `width` wide, at the top of its view (which starts at the
/// body's top). A panel that grows up stands at the bottom of it.
struct BodyRoot<Content: View>: View {
    @ObservedObject var state: NotchState
    let width: (NotchState) -> CGFloat
    var followsGrowth = false
    let content: Content

    var body: some View {
        content
            .frame(width: width(state))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: followsGrowth && state.growsUp ? .bottom : .top)
    }
}
