import CoreGraphics

/// One frame of the notch outline: the collapsed strip, the toast and the open
/// panel are three sets of these numbers, and every frame of a transition is
/// another set in between. All values are in points, in a y-down space whose
/// top edge is the top of the screen.
///
/// The strip hangs from the screen edge with flares at the top. Below the menu
/// bar, at `bodyTop`, the outline can step out (fillet, then shoulder) into a
/// wider body. While `height` is at or above `bodyTop` only the strip shows, and
/// its bottom corners square off as it reaches `bodyTop`; below `bodyTop` the
/// body grows from a zero-height line, and its radii grow with it. Each value
/// changes continuously, so the outline never jumps between frames.
public struct SilhouetteParams: Equatable, Sendable {
    /// Width of the strip between its flares (the neck).
    public var neckWidth: CGFloat
    /// Width of the body below `bodyTop`.
    public var bodyWidth: CGFloat
    /// Bottom of the outline.
    public var height: CGFloat
    /// Where the body starts: below the menu bar, so the wider body never covers it.
    public var bodyTop: CGFloat
    public var flare: CGFloat
    public var fillet: CGFloat
    public var shoulder: CGFloat
    /// Bottom corners of the body.
    public var bottom: CGFloat
    /// Bottom corners of the strip when there is no body (the collapsed notch).
    public var stripBottom: CGFloat
    /// Height of the collapsed strip; the strip's corners are fully round there.
    public var stripHeight: CGFloat

    /// Away from the notch the outline is one rounded rectangle, `bodyWidth` by `height`
    /// with `bottom` as its radius: no neck and no flares. This is the point of it that
    /// its size changes away from, in the window.
    public struct Floating: Equatable, Sendable {
        public var x: CGFloat
        public var y: CGFloat
        /// Where in the rectangle that point is: 0 left or top, 1 right or bottom.
        public var unitX: CGFloat
        public var unitY: CGFloat
    }

    public var floating: Floating?

    /// A rounded rectangle held at `unit`, in window coordinates (y down).
    public static func floating(_ rect: CGRect, held unit: CGPoint, radius: CGFloat) -> SilhouetteParams {
        var params = SilhouetteParams(
            neckWidth: 0, bodyWidth: rect.width, height: rect.height, bodyTop: 0,
            flare: 0, fillet: 0, shoulder: 0, bottom: radius, stripBottom: 0, stripHeight: 0
        )
        params.floating = Floating(x: rect.minX + rect.width * unit.x, y: rect.minY + rect.height * unit.y, unitX: unit.x, unitY: unit.y)
        return params
    }

    /// The rounded rectangle, when there is one.
    public var floatingRect: CGRect? {
        floating.map { CGRect(x: $0.x - bodyWidth * $0.unitX, y: $0.y - height * $0.unitY, width: max(bodyWidth, 0), height: max(height, 0)) }
    }

    public init(
        neckWidth: CGFloat, bodyWidth: CGFloat, height: CGFloat, bodyTop: CGFloat,
        flare: CGFloat, fillet: CGFloat, shoulder: CGFloat, bottom: CGFloat,
        stripBottom: CGFloat, stripHeight: CGFloat
    ) {
        self.neckWidth = neckWidth
        self.bodyWidth = bodyWidth
        self.height = height
        self.bodyTop = bodyTop
        self.flare = flare
        self.fillet = fillet
        self.shoulder = shoulder
        self.bottom = bottom
        self.stripBottom = stripBottom
        self.stripHeight = stripHeight
    }

    /// Width of the strip including its flares.
    public var stripWidth: CGFloat { neckWidth + 2 * flare }

    /// True once the body shows below `bodyTop`.
    public var hasBody: Bool { height > bodyTop + 0.01 && bodyWidth > neckWidth + 0.01 }

    /// The rect the outline fills and the metrics to draw it with, for a window
    /// `windowWidth` wide with the outline centered in it.
    public func layout(windowWidth: CGFloat) -> (rect: CGRect, metrics: NotchSilhouette.Metrics) {
        let neck = max(neckWidth, 0)
        let flare = max(flare, 0)
        let height = max(self.height, 0)
        // How far the body steps out past the neck on each side, and that as a share
        // of the flare: 1 for a body with shoulders, 0 for one as narrow as the neck.
        let side = max((bodyWidth - neck) / 2, 0)
        let ears = flare > 0 ? min(side / flare, 1) : 1
        guard hasBody else {
            // Only the strip, with round bottom corners. When a body with shoulders is
            // about to grow out of it (opening), the corners square off by the time
            // the strip reaches the body's top, where the body appears. With no body to
            // meet (the end of a close narrows the body into the neck first) they stay
            // round, so the notch slides back into the menu bar in its own shape.
            let span = max(bodyTop - stripHeight, 0.001)
            let squaring = ears * min(max((height - stripHeight) / span, 0), 1)
            let width = neck + 2 * flare
            let rect = CGRect(x: (windowWidth - width) / 2, y: 0, width: width, height: height)
            return (rect, NotchSilhouette.Metrics(
                neckWidth: neck, neckDepth: flare, flare: flare,
                bottom: stripBottom * (1 - squaring), bodyInset: flare
            ))
        }
        let body = max(bodyWidth, neck)
        let width = max(body, neck + 2 * flare)
        let rect = CGRect(x: (windowWidth - width) / 2, y: 0, width: width, height: height)
        // The fillet grows with the body, so it does not pop in when the body appears.
        let room = height - bodyTop
        // Bottom corners: the body's, turning into the strip's as the body narrows into
        // the neck. A body that is barely wider than the neck and shallower than its
        // corners lets them start above its top (the step there is too small to see),
        // so a close ends on round corners instead of a square bar. A step of half a
        // point or more stays below the menu bar.
        let corner = stripBottom + (bottom - stripBottom) * ears
        let rise = (1 - ears) * max(corner - room, 0)
        let menuBarBottom = bodyTop - SilhouetteTargets.bodyGap
        let highest = flare + (menuBarBottom - flare) * SilhouetteParams.smoothstep(side / 0.5)
        let neckDepth = max(bodyTop - rise, min(highest, bodyTop))
        return (rect, NotchSilhouette.Metrics(
            neckWidth: neck, neckDepth: neckDepth, flare: flare,
            fillet: min(fillet, room), shoulder: shoulder, bottom: corner,
            bodyInset: (width - body) / 2
        ))
    }

    /// 0 below 0, 1 above 1, and an S-curve between: no kink where a blend starts or ends.
    static func smoothstep<T: BinaryFloatingPoint>(_ x: T) -> T {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    public func path(windowWidth: CGFloat) -> CGPath {
        if let rect = floatingRect {
            // Never exactly 0: every frame's path then has the same parts, as animating needs.
            let radius = max(min(bottom, rect.width / 2, rect.height / 2), 0.01)
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        let (rect, metrics) = layout(windowWidth: windowWidth)
        return NotchSilhouette.path(in: rect, metrics: metrics)
    }

    /// Visible parts as AppKit screen rects (y up) for a window at `windowFrame`
    /// whose top edge is the top of the screen.
    public func hitRects(windowFrame: CGRect) -> [CGRect] {
        if let rect = floatingRect { return [SilhouetteParams.onScreen(rect, windowFrame)] }
        let (rect, metrics) = layout(windowWidth: windowFrame.width)
        let frame = CGRect(x: windowFrame.minX + rect.minX, y: windowFrame.maxY - rect.height, width: rect.width, height: rect.height)
        return NotchSilhouette.hitRects(forWindowFrame: frame, metrics: metrics)
    }

    /// The panel's or toast's own part of it, without the strip in the menu bar.
    public func bodyRect(windowFrame: CGRect) -> CGRect? {
        if let rect = floatingRect { return SilhouetteParams.onScreen(rect, windowFrame) }
        let rects = hitRects(windowFrame: windowFrame)
        return rects.count > 1 ? rects[1] : nil
    }

    /// Where the widget is dragged by: all of it at rest; with something open, the strip
    /// in the menu bar, or the top `grip` of a panel that has none.
    public func handleRect(windowFrame: CGRect, isOpen: Bool, grip: CGFloat) -> CGRect? {
        let rects = hitRects(windowFrame: windowFrame)
        guard let first = rects.first else { return nil }
        guard isOpen else { return rects.reduce(first) { $0.union($1) } }
        return floating == nil ? first : CGRect(x: first.minX, y: first.maxY - grip, width: first.width, height: grip)
    }

    private static func onScreen(_ rect: CGRect, _ window: CGRect) -> CGRect {
        CGRect(x: window.minX + rect.minX, y: window.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// The three resting shapes of the notch.
public enum SilhouetteTargets {
    public struct Geometry: Equatable, Sendable {
        public var notchWidth: CGFloat
        public var notchHeight: CGFloat
        public var menuBarHeight: CGFloat
        /// Wing beside the notch on each side when collapsed, flare included.
        public var wing: CGFloat
        public var flare: CGFloat
        /// The app draws this notch, on a screen that has none.
        public var isDrawn: Bool

        public init(notchWidth: CGFloat, notchHeight: CGFloat, menuBarHeight: CGFloat, wing: CGFloat, flare: CGFloat, isDrawn: Bool = false) {
            self.notchWidth = notchWidth
            self.notchHeight = notchHeight
            self.menuBarHeight = menuBarHeight
            self.wing = wing
            self.flare = flare
            self.isDrawn = isDrawn
        }

        /// The body starts this far below the screen edge: `bodyGap` under the menu
        /// bar, so the fillets (8pt) sit entirely below it.
        public var bodyTop: CGFloat { max(menuBarHeight, notchHeight) + SilhouetteTargets.bodyGap }
    }

    /// Space between the menu bar and the top of the body.
    public static let bodyGap: CGFloat = 8
    static let fillet: CGFloat = 8
    static let shoulder: CGFloat = 14
    static let stripBottom: CGFloat = 12
    static let bodyBottom: CGFloat = 16

    /// The resting strip: the notch plus a wing on each side.
    public static func collapsed(_ g: Geometry) -> SilhouetteParams {
        let neck = g.notchWidth + 2 * g.wing - 2 * g.flare
        // The body is as narrow as the neck: it grows out of the neck when the panel
        // opens and goes back into it when it closes, so both ends of a motion are the
        // notch's own shape.
        return SilhouetteParams(
            neckWidth: neck, bodyWidth: neck, height: g.notchHeight, bodyTop: g.bodyTop,
            flare: g.flare, fillet: 0, shoulder: 0, bottom: bodyBottom,
            stripBottom: stripBottom, stripHeight: g.notchHeight
        )
    }

    /// The open panel: the strip with its wings, then a `width` body whose content
    /// is `contentHeight` tall below `bodyTop`.
    public static func expanded(_ g: Geometry, width: CGFloat, contentHeight: CGFloat) -> SilhouetteParams {
        var params = collapsed(g)
        params.bodyWidth = max(width, params.stripWidth)
        params.height = g.bodyTop + max(contentHeight, 0)
        params.fillet = fillet
        params.shoulder = shoulder
        return params
    }

    /// A toast: the wings retract into the notch (the neck is just wider than the
    /// notch), and a body sized to its content hangs below the menu bar. A drawn notch
    /// stays as it is, with its numbers: there is nothing for the wings to go into.
    public static func toast(_ g: Geometry, contentSize: CGSize) -> SilhouetteParams {
        var params = collapsed(g)
        if !g.isDrawn { params.neckWidth = g.notchWidth + 4 }
        let minimumBody = params.neckWidth + 2 * (fillet + shoulder)
        params.bodyWidth = max(contentSize.width, minimumBody)
        params.height = g.bodyTop + max(contentSize.height, 0)
        params.fillet = fillet
        params.shoulder = shoulder
        return params
    }
}
