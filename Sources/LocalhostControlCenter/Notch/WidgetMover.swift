import AppKit
import LCCCore

/// Moves the widget with the mouse: press it, drag it, and let go near the edge where it
/// should stay. While it moves, an outline shows where it will land. Esc puts it back.
@MainActor
final class WidgetMover {
    weak var window: NSWindow?
    /// Where a press may start a move, in screen coordinates; nil when nothing may.
    var handle: () -> CGRect? = { nil }
    var onPress: () -> Void = {}
    /// The widget leaves its place and becomes a pill under the pointer.
    var onLift: () -> Void = {}
    /// The pointer, and where the widget would land.
    var onMove: (CGPoint) -> Void = { _ in }
    /// Let go there; nil when it was cancelled.
    var onDrop: (WidgetPlace?) -> Void = { _ in }

    /// A click wobbles a little; a move goes further.
    static let threshold: CGFloat = 5

    private enum Phase {
        case idle
        case pressed(CGPoint)
        case moving
        /// Cancelled, with the button still down.
        case ignoring
    }

    private var phase = Phase.idle
    private var monitor: Any?
    private let outline = LandingOutline()
    private var landing: WidgetPlace?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved, .keyDown]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    /// Something else decides where it goes (a display change, the Position menu): the
    /// hand lets go without a drop.
    func abandon() {
        guard case .moving = phase else { return }
        phase = .ignoring
        landing = nil
        outline.hide()
    }

    /// Nil swallows the event. (Tests call it directly.)
    func handle(_ event: NSEvent) -> NSEvent? {
        let point = WidgetMover.location(of: event)
        switch (event.type, phase) {
        case (.mouseMoved, .moving), (.leftMouseDown, .moving):
            // The button is up, or down again: its release went elsewhere (the screen
            // locked, a dialog opened). It lands where it is.
            finish(landing, next: .idle)
            return nil
        case (.leftMouseDown, _):
            phase = .idle
            if event.window === window, handle()?.contains(point) == true {
                phase = .pressed(point)
                onPress()
            }
            return event
        case (.leftMouseDragged, .pressed(let start)):
            guard hypot(point.x - start.x, point.y - start.y) > WidgetMover.threshold else { return event }
            releaseButton(event)
            phase = .moving
            onLift()
            moved(to: point)
            return nil
        case (.leftMouseDragged, .moving):
            moved(to: point)
            return nil
        case (.leftMouseUp, .moving):
            finish(landing, next: .idle)
            return nil
        case (.leftMouseDragged, .ignoring):
            return nil
        case (.leftMouseUp, .ignoring):
            phase = .idle
            return nil
        case (.leftMouseUp, _):
            phase = .idle
            return event
        case (.keyDown, .moving):
            if event.keyCode == 53 { finish(nil, next: .ignoring) }
            return nil
        default:
            return event
        }
    }

    /// On the screen. Not from the event's place in the window, which is moving.
    private static func location(of event: NSEvent) -> CGPoint {
        guard event.type != .keyDown, event.type != .mouseMoved, let place = event.cgEvent?.location, let top = NSScreen.screens.first?.frame.maxY else { return NSEvent.mouseLocation }
        return CGPoint(x: place.x, y: top - place.y)
    }

    private func moved(to point: CGPoint) {
        let screens = ScreenGeometry.dockScreens()
        let place = WidgetPlace.landing(at: point, screens: screens)
        if let landing, !landing.isSameEdge(as: place) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .drawCompleted)
        }
        landing = place
        onMove(point)
        if let window { outline.show(place, on: screens, below: window) }
    }

    private func finish(_ place: WidgetPlace?, next: Phase) {
        phase = next
        landing = nil
        outline.hide()
        onDrop(place)
    }

    /// The press began on a button or a link: it is let go far away, so it does not act.
    private func releaseButton(_ event: NSEvent) {
        guard let window, let up = NSEvent.mouseEvent(
            with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000), modifierFlags: [], timestamp: event.timestamp,
            windowNumber: window.windowNumber, context: nil, eventNumber: event.eventNumber, clickCount: 0, pressure: 0
        ) else { return }
        window.sendEvent(up)
    }
}

private extension WidgetPlace {
    func isSameEdge(as other: WidgetPlace) -> Bool {
        switch (self, other) {
        case (.notch, .notch): return true
        case (.edge(let a, _, let one), .edge(let b, _, let two)): return a == b && one == two
        default: return false
        }
    }
}

/// The empty shape where the widget will land.
@MainActor
private final class LandingOutline {
    private let panel: NSPanel
    private let shape = CAShapeLayer()

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let view = LayerHostView(frame: .zero)
        // Light on dark windows, dark-edged on light ones.
        shape.fillColor = NSColor.white.withAlphaComponent(0.22).cgColor
        shape.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
        shape.lineWidth = 1.5
        shape.shadowColor = NSColor.black.cgColor
        shape.shadowOpacity = 0.6
        shape.shadowRadius = 2
        shape.shadowOffset = .zero
        view.root.addSublayer(shape)
        panel.contentView = view
    }

    func show(_ place: WidgetPlace, on screens: [DockScreen], below window: NSWindow) {
        guard let rect = rect(of: place, on: screens) else { return hide() }
        let room: CGFloat = 4
        panel.setFrame(rect.insetBy(dx: -room, dy: -room), display: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let inner = CGRect(x: room, y: room, width: rect.width, height: rect.height)
        let radius = min(rect.width, rect.height) / 2
        shape.path = CGPath(roundedRect: inner, cornerWidth: radius, cornerHeight: radius, transform: nil)
        CATransaction.commit()
        panel.level = window.level
        panel.order(.below, relativeTo: window.windowNumber)
    }

    func hide() { panel.orderOut(nil) }

    private func rect(of place: WidgetPlace, on screens: [DockScreen]) -> CGRect? {
        switch place {
        case .notch:
            return screens.compactMap(\.notch).first
        case .edge(let edge, let along, let id):
            guard let screen = screens.first(where: { $0.id == id }) else { return nil }
            let layout = DockLayout(edge: edge, along: along, visible: screen.visible, windowSize: NotchLayout.windowSize, panelWidth: NotchLayout.panelWidth)
            return layout.onScreen(layout.pill)
        }
    }
}

/// Slides a window to a place with the widget's own spring. The window is moved from the
/// main thread, which is enough for a small, short motion.
@MainActor
final class WindowFlight {
    private var timer: Timer?

    func cancel() {
        timer?.invalidate()
        timer = nil
    }

    func fly(_ window: NSWindow, to origin: CGPoint, animated: Bool, then done: @escaping () -> Void) {
        cancel()
        guard animated else {
            window.setFrameOrigin(origin)
            done()
            return
        }
        var x = SpringValue(value: window.frame.minX, response: 0.34, damping: 1), y = SpringValue(value: window.frame.minY, response: 0.34, damping: 1)
        x.target = origin.x
        y.target = origin.y
        var last = CACurrentMediaTime()
        let interval = 1 / Double(max(window.screen?.maximumFramesPerSecond ?? 60, 60))
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window else { return }
                let now = CACurrentMediaTime()
                x.step(min(now - last, 0.1))
                y.step(min(now - last, 0.1))
                last = now
                // Half a point from the end nothing moves visibly any more.
                let arrived = hypot(x.value - origin.x, y.value - origin.y) < 0.5
                window.setFrameOrigin(arrived ? origin : CGPoint(x: x.value, y: y.value))
                if arrived {
                    self.cancel()
                    done()
                }
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}
