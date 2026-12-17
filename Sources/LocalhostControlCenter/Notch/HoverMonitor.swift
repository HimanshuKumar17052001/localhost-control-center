import AppKit

/// Watches the mouse with global and local event monitors (no Accessibility
/// permission needed for mouse events) and reports hover-to-expand and
/// leave-to-collapse with small dwell times so passing the cursor over the menu
/// bar does not open the panel.
@MainActor
final class HoverMonitor {
    static let expandDelay: TimeInterval = 0.15
    /// At an edge of the screen the pointer passes more often, and the pill needs a moment
    /// to be grabbed before the panel takes its place.
    static let edgeExpandDelay: TimeInterval = 0.3
    static let collapseDelay: TimeInterval = 0.4

    /// Current hit area in screen coordinates: the visible parts of the
    /// collapsed, flashing or expanded panel, without the transparent strips
    /// beside its body.
    var hitRects: () -> [CGRect] = { [] }
    var isExpanded: () -> Bool = { false }
    var onExpand: () -> Void = {}
    var onCollapse: () -> Void = {}
    /// Every pointer move while the panel is open, in screen coordinates.
    var onMoveWhileExpanded: (CGPoint) -> Void = { _ in }
    /// False while a toast shows: hovering it pauses its timer instead of opening
    /// the panel, and a click opens the panel.
    var expandsOnHover: () -> Bool = { true }
    /// The pointer entered (true) or left (false) the visible outline while collapsed.
    var onInsideChange: (Bool) -> Void = { _ in }
    /// Every pointer move, with whether it is over the visible outline (any state).
    var onPointer: (Bool) -> Void = { _ in }
    /// True while the user types in the panel: a pointer that drifts off does not close it
    /// then. A click elsewhere still does.
    var holdsOpen: () -> Bool = { false }
    var expandDelay = HoverMonitor.expandDelay
    /// The widget is being moved: the pointer is on it all the time and means nothing.
    var isSuspended = false {
        didSet {
            cancelTimers()
            guard !isSuspended else { return }
            // Let go, the pointer is still on it; it opens the panel when it comes back.
            waitsForExit = true
            onPointer(isInside())
        }
    }
    private var waitsForExit = false
    /// A press on the widget is a click or the start of a move: nothing opens under it.
    var isButtonDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    /// Our own window: a click in it outside the visible outline (the shadow) closes the panel too.
    weak var window: NSWindow?

    private var wasInside = false

    private var monitors = MonitorTokens()
    /// Menus of this app open now (the panel's menu, a row's menu, a header's menu).
    /// While one is, the panel stays open: the pointer on the menu has left the panel
    /// but not the task. When the last one closes, the panel closes as usual if the
    /// pointer is outside it.
    private var openMenus = 0
    private var menuObservers: [NSObjectProtocol] = []
    private var expandTask: Task<Void, Never>?
    private var collapseTask: Task<Void, Never>?
    /// Auto-collapse only after the cursor has been inside the expanded panel,
    /// so opening it from the menu bar item does not close it right away.
    private var visitedSinceExpand = false

    func start() {
        guard monitors.isEmpty else { return }
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        monitors.add(NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] _ in
            self?.mouseMoved()
        })
        monitors.add(NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] event in
            self?.mouseMoved()
            return event
        })
        // Global monitors only see clicks that go to other apps, i.e. outside the panel.
        monitors.add(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.clickedElsewhere()
        })
        let center = NotificationCenter.default
        menuObservers.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuOpened() }
        })
        menuObservers.append(center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuClosed() }
        })
        // Clicks that reach our window but land outside the outline (its shadow).
        monitors.add(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, event.window === self.window, self.isExpanded(), !self.isInside() else { return event }
            self.onCollapse()
            return nil
        })
    }

    func stop() {
        monitors.removeAll()
        menuObservers.forEach(NotificationCenter.default.removeObserver)
        menuObservers.removeAll()
        openMenus = 0
        cancelTimers()
    }

    private func menuOpened() {
        openMenus += 1
        collapseTask?.cancel()
        collapseTask = nil
    }

    private func menuClosed() {
        openMenus = max(0, openMenus - 1)
        guard openMenus == 0, isExpanded(), visitedSinceExpand, !isInside(), collapseTask == nil else { return }
        collapseTask = delayed(HoverMonitor.collapseDelay) { [weak self] in
            guard let self else { return }
            self.collapseTask = nil
            if self.openMenus == 0 && !self.holdsOpen() && self.isExpanded() && !self.isInside() { self.onCollapse() }
        }
    }

    /// Called by the window controller after the panel state changed. `expanded`
    /// is passed in because @Published observers run before the property updates.
    func stateDidChange(expanded: Bool) {
        cancelTimers()
        // A panel that opens starts with no menu holding it open, so a lost "menu
        // closed" notice can never keep it open for good.
        if expanded { openMenus = 0 }
        visitedSinceExpand = expanded && isInside()
        wasInside = !expanded && isInside()
        // The pointer can have left while the panel was open, which nobody was told: a toast
        // that waited for it goes on.
        if !expanded && !wasInside { onInsideChange(false) }
    }

    // MARK: - Private

    private func isInside() -> Bool {
        // Extend the top edge: the cursor at the very top of the screen reports y == maxY.
        let location = NSEvent.mouseLocation
        return hitRects().contains { rect in
            var rect = rect
            rect.size.height += 4
            return rect.contains(location)
        }
    }

    /// A pointer move (from the event monitors; tests call it directly).
    func mouseMoved() {
        guard !isSuspended else { return }
        let inside = isInside()
        onPointer(inside)
        if !inside { waitsForExit = false }
        if isExpanded() {
            expandTask?.cancel()
            expandTask = nil
            onMoveWhileExpanded(NSEvent.mouseLocation)
            if inside {
                visitedSinceExpand = true
                collapseTask?.cancel()
                collapseTask = nil
            } else if visitedSinceExpand && collapseTask == nil && openMenus == 0 && !holdsOpen() {
                collapseTask = delayed(HoverMonitor.collapseDelay) { [weak self] in
                    guard let self else { return }
                    self.collapseTask = nil
                    if self.openMenus == 0 && !self.holdsOpen() && self.isExpanded() && !self.isInside() { self.onCollapse() }
                }
            }
        } else {
            collapseTask?.cancel()
            collapseTask = nil
            if inside != wasInside {
                wasInside = inside
                onInsideChange(inside)
            }
            if inside && (waitsForExit || isButtonDown() || !expandsOnHover()) {
                expandTask?.cancel()
                expandTask = nil
            } else if inside {
                if expandTask == nil {
                    expandTask = delayed(expandDelay) { [weak self] in
                        guard let self else { return }
                        self.expandTask = nil
                        if !self.isExpanded() && !self.isButtonDown() && self.isInside() { self.onExpand() }
                    }
                }
            } else {
                expandTask?.cancel()
                expandTask = nil
            }
        }
    }

    /// Pressed on the resting widget: a click or the start of a move, so the panel does not
    /// open under it.
    func pressed() {
        expandTask?.cancel()
        expandTask = nil
    }

    private func clickedElsewhere() {
        if openMenus == 0 && isExpanded() && !isInside() {
            onCollapse()
        }
    }

    private func delayed(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            action()
        }
    }

    private func cancelTimers() {
        expandTask?.cancel()
        expandTask = nil
        collapseTask?.cancel()
        collapseTask = nil
    }
}

/// NSEvent monitor tokens, removed when the owner goes away.
private final class MonitorTokens {
    private var tokens: [Any] = []

    var isEmpty: Bool { tokens.isEmpty }

    func add(_ token: Any?) {
        if let token { tokens.append(token) }
    }

    func removeAll() {
        tokens.forEach(NSEvent.removeMonitor)
        tokens.removeAll()
    }

    deinit {
        removeAll()
    }
}
