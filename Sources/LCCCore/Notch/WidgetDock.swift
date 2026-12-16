import CoreGraphics
import Foundation

/// Where the widget lives: in the notch, or at a place along an edge of a screen.
public enum WidgetPlace: Equatable, Sendable {
    public enum Edge: String, CaseIterable, Sendable {
        case top, bottom, left, right

        /// A side edge: the widget is upright there.
        public var isSide: Bool { self == .left || self == .right }
    }

    case notch
    /// `along` is 0...1 from the left or the top; `screen` is the display's UUID.
    case edge(Edge, along: CGFloat, screen: String)

    /// As kept in the app's settings: "notch", or "right 0.42 37D8832A-…".
    public init?(text: String) {
        if text == "notch" {
            self = .notch
            return
        }
        let parts = text.split(separator: " ")
        guard parts.count == 3, let edge = Edge(rawValue: String(parts[0])), let along = Double(parts[1]), along.isFinite else { return nil }
        self = .edge(edge, along: CGFloat(min(max(along, 0), 1)), screen: String(parts[2]))
    }

    public var text: String {
        switch self {
        case .notch: return "notch"
        case .edge(let edge, let along, let screen): return "\(edge.rawValue) \(String(format: "%.4f", Double(along))) \(screen)"
        }
    }
}

/// One display, in AppKit screen coordinates (y up).
public struct DockScreen: Equatable, Sendable {
    public var id: String
    public var frame: CGRect
    /// Without the menu bar and the Dock.
    public var visible: CGRect
    /// The resting strip around the notch, on the display that has it.
    public var notch: CGRect?

    public init(id: String, frame: CGRect, visible: CGRect, notch: CGRect? = nil) {
        self.id = id
        self.frame = frame
        self.visible = visible
        self.notch = notch
    }
}

/// The widget at an edge: a small pill with the notch's counters that grows into the toast
/// and the panel and shrinks back, like the notch. Everything stays clear of the menu bar,
/// the Dock and the screen's edges. The pill's side of the panel never moves: a panel
/// opened near the bottom grows up.
///
/// The app has one window of a fixed size that never resizes; this says where it stands,
/// and where the shapes are in it. Window coordinates are y down, like the silhouette's.
public struct DockLayout: Equatable, Sendable {
    /// Between the widget and the edge.
    public static let gap: CGFloat = 6
    /// From the window's edges to the panel: room for its shadow.
    static let sideRoom: CGFloat = 28
    static let topRoom: CGFloat = 24
    static let bottomRoom: CGFloat = 36
    /// The tallest the panel gets. The space is kept clear, so a panel that grows while it
    /// is open never has to move.
    static let maxPanelHeight: CGFloat = 568

    public static let flatPill = CGSize(width: 116, height: 30)
    public static let uprightPill = CGSize(width: 40, height: 88)
    static let panelRadius: CGFloat = 16

    public let edge: WidgetPlace.Edge
    /// In screen coordinates.
    public let windowFrame: CGRect
    /// In the window.
    public let pill: CGRect
    /// The panel and the toast stand on the pill's bottom edge instead of hanging from its top.
    public let growsUp: Bool
    public let panelHeightLimit: CGFloat
    private let panelLeft: CGFloat
    private let panelWidth: CGFloat
    /// The edge of the panel that stays: its bottom when it grows up, else its top.
    private let panelRest: CGFloat

    public init(edge: WidgetPlace.Edge, along: CGFloat, visible: CGRect, windowSize: CGSize, panelWidth: CGFloat) {
        let gap = DockLayout.gap
        let size = DockLayout.pillSize(at: edge)
        self.edge = edge
        self.panelWidth = panelWidth
        panelHeightLimit = max(min(DockLayout.maxPanelHeight, visible.height - 2 * gap), 0)
        // In the visible area, y down.
        func place(_ length: CGFloat, in room: CGFloat) -> CGFloat { gap + min(max(along, 0), 1) * max(room - 2 * gap - length, 0) }
        func fitted(_ start: CGFloat, _ length: CGFloat, in room: CGFloat) -> CGFloat { max(min(start, room - gap - length), gap) }
        var pill = CGRect(origin: .zero, size: size)
        switch edge {
        case .left: pill.origin = CGPoint(x: gap, y: place(size.height, in: visible.height))
        case .right: pill.origin = CGPoint(x: visible.width - gap - size.width, y: place(size.height, in: visible.height))
        case .top: pill.origin = CGPoint(x: place(size.width, in: visible.width), y: gap)
        case .bottom: pill.origin = CGPoint(x: place(size.width, in: visible.width), y: visible.height - gap - size.height)
        }
        growsUp = edge == .bottom || (edge.isSide && pill.midY > visible.height / 2)
        let left: CGFloat
        switch edge {
        case .left: left = gap
        case .right: left = visible.width - gap - panelWidth
        case .top, .bottom: left = fitted(pill.midX - panelWidth / 2, panelWidth, in: visible.width)
        }
        let windowLeft = left - DockLayout.sideRoom
        let windowTop: CGFloat
        if growsUp {
            let rest = max(pill.maxY, gap + panelHeightLimit)
            windowTop = rest + DockLayout.bottomRoom - windowSize.height
            panelRest = rest - windowTop
        } else {
            let rest = fitted(pill.minY, panelHeightLimit, in: visible.height)
            windowTop = rest - DockLayout.topRoom
            panelRest = rest - windowTop
        }
        panelLeft = DockLayout.sideRoom
        self.pill = pill.offsetBy(dx: -windowLeft, dy: -windowTop)
        windowFrame = CGRect(x: visible.minX + windowLeft, y: visible.maxY - windowTop - windowSize.height, width: windowSize.width, height: windowSize.height)
    }

    /// In the user's hand: a flat pill in the middle of the window. With a display above and
    /// one below, macOS shows a window only on the one that has most of it.
    public static func carried(windowSize: CGSize) -> DockLayout { DockLayout(windowSize: windowSize) }

    private init(windowSize: CGSize) {
        edge = .bottom
        growsUp = true
        windowFrame = CGRect(origin: .zero, size: windowSize)
        let size = DockLayout.flatPill
        pill = CGRect(x: (windowSize.width - size.width) / 2, y: (windowSize.height - size.height) / 2, width: size.width, height: size.height)
        (panelHeightLimit, panelLeft, panelWidth, panelRest) = (pill.height, pill.minX, pill.width, pill.maxY)
    }

    public static func pillSize(at edge: WidgetPlace.Edge) -> CGSize { edge.isSide ? uprightPill : flatPill }

    /// Where the panel's content is, from the top of the tallest panel to its bottom.
    public var panelArea: CGRect {
        CGRect(x: panelLeft, y: growsUp ? panelRest - panelHeightLimit : panelRest, width: panelWidth, height: panelHeightLimit)
    }

    /// A toast: at the pill, on its side of the panel's width.
    public func toastRect(_ size: CGSize) -> CGRect {
        let x: CGFloat
        switch edge {
        case .left: x = panelLeft
        case .right: x = panelLeft + panelWidth - size.width
        case .top, .bottom: x = min(max(pill.midX - size.width / 2, panelLeft), panelLeft + panelWidth - size.width)
        }
        return CGRect(x: x, y: growsUp ? pill.maxY - size.height : pill.minY, width: size.width, height: size.height)
    }

    public var pillShape: SilhouetteParams { shape(pill, radius: min(pill.width, pill.height) / 2) }

    public func toastShape(_ size: CGSize) -> SilhouetteParams { shape(toastRect(size), radius: DockLayout.panelRadius) }

    public func panelShape(contentHeight: CGFloat) -> SilhouetteParams {
        // It covers the pill, so it opens under the pointer however little is in it.
        let height = min(max(contentHeight, growsUp ? panelRest - pill.minY : pill.maxY - panelRest), panelHeightLimit)
        return shape(CGRect(x: panelLeft, y: growsUp ? panelRest - height : panelRest, width: panelWidth, height: height), radius: DockLayout.panelRadius)
    }

    /// The pill as it is carried, lying flat, at the middle of this layout's pill.
    public var carriedShape: SilhouetteParams {
        let size = DockLayout.flatPill
        return shape(CGRect(x: pill.midX - size.width / 2, y: pill.midY - size.height / 2, width: size.width, height: size.height), radius: size.height / 2)
    }

    /// Held by the side that stays, so the shape grows away from the edge.
    private func shape(_ rect: CGRect, radius: CGFloat) -> SilhouetteParams {
        let unit = CGPoint(x: edge == .left ? 0 : edge == .right ? 1 : 0.5, y: growsUp ? 1 : 0)
        return .floating(rect, held: unit, radius: radius)
    }

    /// Window coordinates to the screen's.
    public func onScreen(_ rect: CGRect) -> CGRect {
        CGRect(x: windowFrame.minX + rect.minX, y: windowFrame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
}

public extension WidgetPlace {
    /// How close to the notch's strip a drop counts as the notch.
    static let notchReach = CGSize(width: 70, height: 90)

    /// Where the widget goes when it is let go at `point`: the notch when it is near, else
    /// the nearest edge of the screen the pointer is on.
    static func landing(at point: CGPoint, screens: [DockScreen]) -> WidgetPlace {
        func distance(_ rect: CGRect) -> CGFloat { hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY)) }
        guard let screen = screens.min(by: { distance($0.frame) < distance($1.frame) }) else { return .notch }
        if let notch = screen.notch, notch.insetBy(dx: -notchReach.width, dy: -notchReach.height).contains(point) { return .notch }
        let area = screen.visible
        let edges: [(Edge, CGFloat)] = [
            (.left, point.x - area.minX), (.right, area.maxX - point.x), (.bottom, point.y - area.minY), (.top, area.maxY - point.y),
        ]
        guard let edge = edges.min(by: { $0.1 < $1.1 })?.0 else { return .notch }
        let size = DockLayout.pillSize(at: edge)
        // The pill's middle follows the pointer along the edge.
        let (start, room) = edge.isSide ? (area.maxY - point.y - size.height / 2, area.height - size.height) : (point.x - area.minX - size.width / 2, area.width - size.width)
        let free = room - 2 * DockLayout.gap
        return .edge(edge, along: free > 0 ? min(max((start - DockLayout.gap) / free, 0), 1) : 0.5, screen: screen.id)
    }
}
