import CoreGraphics

/// The outline of the notch window in every state, in a y-down space (SwiftUI's),
/// so `rect.minY` is the top edge of the screen.
///
/// A neck as wide as the notch hangs from the screen edge, with small concave
/// flares where it meets the top edge. At `neckDepth` (just below the menu bar)
/// the sides curve outward with a concave fillet into a wider body, which has
/// rounded top and bottom corners. Only the neck is inside the menu bar, so the
/// frontmost app's menus beside the notch stay uncovered:
///
///              ___________                  minY (screen edge)
///             \_ notch   _/                 flares, radius f
///               |  neck  |
///      ________/          \________         neckDepth: fillets s, corners c
///     |                            |
///     |            body            |
///      \__________________________/         bottom corners b
///
/// The collapsed notch is the same outline with the body as wide as the neck and
/// no fillets: flares at the screen edge and rounded bottom corners. Every value
/// is a plain number, so SwiftUI can morph between states.
public enum NotchSilhouette {
    public struct Metrics: Equatable, Sendable {
        /// Width of the neck, centered in the rect.
        public var neckWidth: CGFloat
        /// Distance from the top edge to the top of the body.
        public var neckDepth: CGFloat
        /// Concave flare where the neck meets the screen edge.
        public var flare: CGFloat
        /// Concave fillet where the neck turns into the body.
        public var fillet: CGFloat
        /// Convex top corners of the body.
        public var shoulder: CGFloat
        /// Convex bottom corners of the body.
        public var bottom: CGFloat
        /// Distance from each side of the rect to the body.
        public var bodyInset: CGFloat

        public init(neckWidth: CGFloat, neckDepth: CGFloat, flare: CGFloat, fillet: CGFloat = 0, shoulder: CGFloat = 0, bottom: CGFloat, bodyInset: CGFloat = 0) {
            self.neckWidth = neckWidth
            self.neckDepth = neckDepth
            self.flare = flare
            self.fillet = fillet
            self.shoulder = shoulder
            self.bottom = bottom
            self.bodyInset = bodyInset
        }

        /// The collapsed or flash-free notch: one rounded block of `width` with flares.
        public static func block(width: CGFloat, flare: CGFloat, bottom: CGFloat) -> Metrics {
            Metrics(neckWidth: width - 2 * flare, neckDepth: flare, flare: flare, bottom: bottom, bodyInset: flare)
        }
    }

    /// Metrics that fit `size`: negative or non-finite values become 0, the neck
    /// fits between the flares, the body is at least as wide as the neck, and the
    /// radii fit the space they curve through.
    public static func clamped(_ m: Metrics, in size: CGSize) -> Metrics {
        guard size.width > 0, size.height > 0 else {
            return Metrics(neckWidth: 0, neckDepth: 0, flare: 0, bottom: 0)
        }
        func clean(_ value: CGFloat) -> CGFloat { value.isFinite ? max(0, value) : 0 }
        var r = Metrics(
            neckWidth: clean(m.neckWidth), neckDepth: clean(m.neckDepth), flare: clean(m.flare),
            fillet: clean(m.fillet), shoulder: clean(m.shoulder), bottom: clean(m.bottom), bodyInset: clean(m.bodyInset)
        )
        r.neckWidth = min(r.neckWidth, size.width)
        // Flares sit beside the neck inside the rect.
        r.flare = min(r.flare, (size.width - r.neckWidth) / 2)
        // The body is no narrower than the neck.
        r.bodyInset = min(r.bodyInset, (size.width - r.neckWidth) / 2)
        let side = (size.width - r.neckWidth) / 2 - r.bodyInset
        r.neckDepth = min(max(r.neckDepth, r.flare), size.height)
        r.fillet = min(r.fillet, max(r.neckDepth - r.flare, 0))
        // Fillet and shoulder share the step from the neck to the body side.
        if r.fillet + r.shoulder > side {
            let scale = side > 0 ? side / (r.fillet + r.shoulder) : 0
            r.fillet *= scale
            r.shoulder *= scale
        }
        let bodyWidth = size.width - 2 * r.bodyInset
        let room = size.height - r.neckDepth
        r.shoulder = min(r.shoulder, room)
        if r.shoulder + r.bottom > room {
            let scale = room > 0 ? room / (r.shoulder + r.bottom) : 0
            r.shoulder *= scale
            r.bottom *= scale
        }
        r.bottom = min(r.bottom, bodyWidth / 2)
        return r
    }

    public static func path(in rect: CGRect, metrics: Metrics) -> CGPath {
        let m = clamped(metrics, in: rect.size)
        let neckLeft = rect.midX - m.neckWidth / 2
        let neckRight = rect.midX + m.neckWidth / 2
        let bodyLeft = rect.minX + m.bodyInset
        let bodyRight = rect.maxX - m.bodyInset
        let depth = rect.minY + m.neckDepth
        let f = m.flare, s = m.fillet, c = m.shoulder, b = m.bottom

        let path = CGMutablePath()
        path.move(to: CGPoint(x: neckLeft - f, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: neckLeft, y: rect.minY + f), control: CGPoint(x: neckLeft, y: rect.minY))
        path.addLine(to: CGPoint(x: neckLeft, y: depth - s))
        path.addQuadCurve(to: CGPoint(x: neckLeft - s, y: depth), control: CGPoint(x: neckLeft, y: depth))
        path.addLine(to: CGPoint(x: bodyLeft + c, y: depth))
        path.addQuadCurve(to: CGPoint(x: bodyLeft, y: depth + c), control: CGPoint(x: bodyLeft, y: depth))
        path.addLine(to: CGPoint(x: bodyLeft, y: rect.maxY - b))
        path.addQuadCurve(to: CGPoint(x: bodyLeft + b, y: rect.maxY), control: CGPoint(x: bodyLeft, y: rect.maxY))
        path.addLine(to: CGPoint(x: bodyRight - b, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: bodyRight, y: rect.maxY - b), control: CGPoint(x: bodyRight, y: rect.maxY))
        path.addLine(to: CGPoint(x: bodyRight, y: depth + c))
        path.addQuadCurve(to: CGPoint(x: bodyRight - c, y: depth), control: CGPoint(x: bodyRight, y: depth))
        path.addLine(to: CGPoint(x: neckRight + s, y: depth))
        path.addQuadCurve(to: CGPoint(x: neckRight, y: depth - s), control: CGPoint(x: neckRight, y: depth))
        path.addLine(to: CGPoint(x: neckRight, y: rect.minY + f))
        path.addQuadCurve(to: CGPoint(x: neckRight + f, y: rect.minY), control: CGPoint(x: neckRight, y: rect.minY))
        path.closeSubpath()
        return path
    }

    /// The visible parts as AppKit screen rects (y up) for a window at `frame`:
    /// the neck (with its flares) and the body. The transparent corners beside
    /// the neck are left out, so the menu bar there stays clickable.
    public static func hitRects(forWindowFrame frame: CGRect, metrics: Metrics) -> [CGRect] {
        guard frame.width > 0, frame.height > 0 else { return [] }
        let m = clamped(metrics, in: frame.size)
        let neck = CGRect(
            x: frame.midX - m.neckWidth / 2 - m.flare,
            y: frame.maxY - m.neckDepth,
            width: m.neckWidth + 2 * m.flare,
            height: m.neckDepth
        )
        let body = CGRect(x: frame.minX + m.bodyInset, y: frame.minY, width: frame.width - 2 * m.bodyInset, height: frame.height - m.neckDepth)
        return [neck, body].filter { $0.width > 0 && $0.height > 0 }
    }
}

extension NotchSilhouette {
    /// The fixed numbers of one notch. The outline at any window size follows from them.
    public struct Style: Equatable, Sendable {
        /// Collapsed width: the notch plus a wing on each side.
        public var stripWidth: CGFloat
        /// Width of the open panel and of a flash.
        public var expandedWidth: CGFloat
        /// Top edge to the top of the body: the menu bar plus a little, so the
        /// shoulders sit below the menu bar.
        public var neckDepth: CGFloat
        public var flare: CGFloat
        public var fillet: CGFloat
        public var shoulder: CGFloat
        public var collapsedBottom: CGFloat
        public var expandedBottom: CGFloat

        public init(stripWidth: CGFloat, expandedWidth: CGFloat, neckDepth: CGFloat, flare: CGFloat, fillet: CGFloat, shoulder: CGFloat, collapsedBottom: CGFloat, expandedBottom: CGFloat) {
            self.stripWidth = stripWidth
            self.expandedWidth = max(expandedWidth, stripWidth + 1)
            self.neckDepth = neckDepth
            self.flare = flare
            self.fillet = fillet
            self.shoulder = shoulder
            self.collapsedBottom = collapsedBottom
            self.expandedBottom = expandedBottom
        }

        /// The strip without its flares, so the open panel's neck lines up with
        /// the collapsed strip's sides.
        public var neckWidth: CGFloat { stripWidth - 2 * flare }
    }

    /// The outline for a window of `size`. At the strip's width it is the
    /// collapsed block; as the window widens to `expandedWidth` the neck keeps the
    /// strip's width and the body grows shoulders below the menu bar. Animating
    /// the window frame therefore morphs one shape into the other.
    public static func metrics(for size: CGSize, style: Style) -> Metrics {
        let span = style.expandedWidth - style.stripWidth
        let t = min(max((size.width - style.stripWidth) / span, 0), 1)
        let flare = style.flare
        return Metrics(
            neckWidth: style.neckWidth,
            neckDepth: flare + t * (style.neckDepth - flare),
            flare: flare,
            fillet: t * style.fillet,
            shoulder: t * style.shoulder,
            bottom: style.collapsedBottom + t * (style.expandedBottom - style.collapsedBottom),
            bodyInset: flare * (1 - t)
        )
    }

    public static func path(in rect: CGRect, style: Style) -> CGPath {
        path(in: rect, metrics: metrics(for: rect.size, style: style))
    }

    public static func hitRects(forWindowFrame frame: CGRect, style: Style) -> [CGRect] {
        hitRects(forWindowFrame: frame, metrics: metrics(for: frame.size, style: style))
    }
}
