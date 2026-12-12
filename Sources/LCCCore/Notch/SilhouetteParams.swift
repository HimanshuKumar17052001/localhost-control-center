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
        guard hasBody else {
            // Only the strip: round bottom corners at the collapsed height, square
            // by the time the strip reaches the body's top.
            let span = max(bodyTop - stripHeight, 0.001)
            let squaring = min(max((height - stripHeight) / span, 0), 1)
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
        return (rect, NotchSilhouette.Metrics(
            neckWidth: neck, neckDepth: bodyTop, flare: flare,
            fillet: min(fillet, room), shoulder: shoulder, bottom: bottom,
            bodyInset: (width - body) / 2
        ))
    }

    public func path(windowWidth: CGFloat) -> CGPath {
        let (rect, metrics) = layout(windowWidth: windowWidth)
        return NotchSilhouette.path(in: rect, metrics: metrics)
    }

    /// Visible parts as AppKit screen rects (y up) for a window at `windowFrame`
    /// whose top edge is the top of the screen.
    public func hitRects(windowFrame: CGRect) -> [CGRect] {
        let (rect, metrics) = layout(windowWidth: windowFrame.width)
        let frame = CGRect(x: windowFrame.minX + rect.minX, y: windowFrame.maxY - rect.height, width: rect.width, height: rect.height)
        return NotchSilhouette.hitRects(forWindowFrame: frame, metrics: metrics)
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

        public init(notchWidth: CGFloat, notchHeight: CGFloat, menuBarHeight: CGFloat, wing: CGFloat, flare: CGFloat) {
            self.notchWidth = notchWidth
            self.notchHeight = notchHeight
            self.menuBarHeight = menuBarHeight
            self.wing = wing
            self.flare = flare
        }

        /// The body starts this far below the screen edge: 8pt under the menu bar,
        /// so the fillets (8pt) sit entirely below it.
        public var bodyTop: CGFloat { max(menuBarHeight, notchHeight) + 8 }
    }

    static let fillet: CGFloat = 8
    static let shoulder: CGFloat = 14
    static let stripBottom: CGFloat = 12
    static let bodyBottom: CGFloat = 16

    /// The resting strip: the notch plus a wing on each side.
    public static func collapsed(_ g: Geometry) -> SilhouetteParams {
        let neck = g.notchWidth + 2 * g.wing - 2 * g.flare
        // The body starts as wide as the strip, so its widening shows from the
        // first frame it appears below the menu bar.
        return SilhouetteParams(
            neckWidth: neck, bodyWidth: neck + 2 * g.flare, height: g.notchHeight, bodyTop: g.bodyTop,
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
    /// notch), and a body sized to its content hangs below the menu bar.
    public static func toast(_ g: Geometry, contentSize: CGSize) -> SilhouetteParams {
        var params = collapsed(g)
        params.neckWidth = g.notchWidth + 4
        let minimumBody = params.neckWidth + 2 * (fillet + shoulder)
        params.bodyWidth = max(contentSize.width, minimumBody)
        params.height = g.bodyTop + max(contentSize.height, 0)
        params.fillet = fillet
        params.shoulder = shoulder
        return params
    }
}
