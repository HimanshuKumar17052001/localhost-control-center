import AppKit

/// Watches the mouse with global and local event monitors (no Accessibility
/// permission needed for mouse events) and reports hover-to-expand and
/// leave-to-collapse with small dwell times so passing the cursor over the menu
/// bar does not open the panel.
@MainActor
final class HoverMonitor {
    static let expandDelay: TimeInterval = 0.15
    static let collapseDelay: TimeInterval = 0.4

    /// Current hit area in screen coordinates: the visible parts of the
    /// collapsed, flashing or expanded panel, without the transparent strips
    /// beside its body.
    var hitRects: () -> [CGRect] = { [] }
    var isExpanded: () -> Bool = { false }
    var onExpand: () -> Void = {}
    var onCollapse: () -> Void = {}

    private var monitors = MonitorTokens()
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
    }

    func stop() {
        monitors.removeAll()
        cancelTimers()
    }

    /// Called by the window controller after the panel state changed. `expanded`
    /// is passed in because @Published observers run before the property updates.
    func stateDidChange(expanded: Bool) {
        cancelTimers()
        visitedSinceExpand = expanded && isInside()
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

    private func mouseMoved() {
        let inside = isInside()
        if isExpanded() {
            expandTask?.cancel()
            expandTask = nil
            if inside {
                visitedSinceExpand = true
                collapseTask?.cancel()
                collapseTask = nil
            } else if visitedSinceExpand && collapseTask == nil {
                collapseTask = delayed(HoverMonitor.collapseDelay) { [weak self] in
                    guard let self else { return }
                    self.collapseTask = nil
                    if self.isExpanded() && !self.isInside() { self.onCollapse() }
                }
            }
        } else {
            collapseTask?.cancel()
            collapseTask = nil
            if inside {
                if expandTask == nil {
                    expandTask = delayed(HoverMonitor.expandDelay) { [weak self] in
                        guard let self else { return }
                        self.expandTask = nil
                        if !self.isExpanded() && self.isInside() { self.onExpand() }
                    }
                }
            } else {
                expandTask?.cancel()
                expandTask = nil
            }
        }
    }

    private func clickedElsewhere() {
        if isExpanded() && !isInside() {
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
