import CoreGraphics

/// The outline of the notch panel, in a y-down coordinate space (SwiftUI's), so
/// `rect.minY` is the top edge of the screen.
///
/// The top edge is flush with the screen across the full width. Without a band,
/// the two top corners flare outward into the menu bar with a concave curve
/// (the "ears"), and the body between them hangs down with rounded bottom
/// corners:
///
///     minX                              maxX
///      ________________________________        minY (screen edge)
///      \_                            _/        ears, radius t
///        |                          |
///        |           body           |
///         \_                      _/          bottom corners, radius b
///           ----------------------             maxY
///
/// With a band of height h, a strip spans the full width from the screen edge
/// down to `minY + h`, the menu-bar band beside the notch. The strip's outer
/// bottom corners are rounded with the shoulder radius s, and the ears curve
/// out of the bottom of the strip instead of the screen edge, so the side of
/// the outline turns from convex to concave in one S-curve:
///
///     minX                              maxX
///      ________________________________        minY (screen edge)
///     |                                |       band, height h
///      \__                          __/        shoulders s, then ears t
///         \_                      _/
///          |         body         |
///           \_                  _/             bottom corners, radius b
///             ------------------               maxY
///
/// In a full-screen space macOS paints the band black, so the strip is
/// invisible there and the panel's visible edge starts where the body leaves
/// the band. The ears round that junction. Over a visible menu bar the strip
/// reads as the panel growing out of the menu bar.
///
/// The body spans `minX + s + t ... maxX - s - t` (`Metrics.bodyInset`), so
/// content below the band should be inset by that much to stay out of the ears.
public enum NotchOutline {
    public struct Metrics: Equatable, Sendable {
        /// Ear radius: the concave curve from the screen edge, or from the
        /// bottom of the band, into the body.
        public var top: CGFloat
        /// Radius of the two rounded bottom corners.
        public var bottom: CGFloat
        /// Height of the full-width strip at the top. 0 puts the ears at the
        /// screen edge.
        public var band: CGFloat
        /// Convex radius of the strip's outer bottom corners, where it turns
        /// into the ears.
        public var shoulder: CGFloat

        public init(top: CGFloat, bottom: CGFloat, band: CGFloat = 0, shoulder: CGFloat = 0) {
            self.top = top
            self.bottom = bottom
            self.band = band
            self.shoulder = shoulder
        }

        /// Distance from each side of the rect to the side of the body.
        public var bodyInset: CGFloat { shoulder + top }
    }

    /// Metrics that always fit in `size`: negative or non-finite values become
    /// 0, the band is at most the height and the shoulder at most the band.
    /// `top` and `bottom` shrink by the same factor until they fit the height
    /// below the band, and `shoulder`, `top` and `bottom` shrink by the same
    /// factor until `2 * (shoulder + top + bottom)` fits the width. An empty
    /// size gives all zeros. The metrics animate while the window frame
    /// animates, so intermediate sizes can be smaller than the metrics asked for.
    public static func clamped(_ metrics: Metrics, in size: CGSize) -> Metrics {
        guard size.width > 0, size.height > 0 else { return Metrics(top: 0, bottom: 0) }
        func sanitized(_ value: CGFloat) -> CGFloat { value.isFinite ? max(0, value) : 0 }

        let band = min(sanitized(metrics.band), size.height)
        var shoulder = min(sanitized(metrics.shoulder), band)
        var top = sanitized(metrics.top)
        var bottom = sanitized(metrics.bottom)

        let room = size.height - band
        if top + bottom > room {
            let scale = room / (top + bottom)
            top *= scale
            bottom *= scale
        }
        let across = shoulder + top + bottom
        if 2 * across > size.width {
            let scale = size.width / (2 * across)
            shoulder *= scale
            top *= scale
            bottom *= scale
        }
        return Metrics(top: top, bottom: bottom, band: band, shoulder: shoulder)
    }

    /// The closed outline in `rect`, using quad curves for the shoulders, the
    /// ears and the bottom corners (the ears and corners are the same
    /// construction as boring.notch). Metrics are clamped with
    /// `clamped(_:in:)` first. All-zero metrics give `rect` itself.
    public static func path(in rect: CGRect, metrics: Metrics) -> CGPath {
        let m = clamped(metrics, in: rect.size)
        let s = m.shoulder
        let t = m.top
        let b = m.bottom
        // Where the ears start: the bottom of the band, or the screen edge.
        let earY = rect.minY + m.band
        let bodyLeft = rect.minX + s + t
        let bodyRight = rect.maxX - s - t
        let path = CGMutablePath()

        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // Left end of the band, rounded by the shoulder into the ear.
        path.addLine(to: CGPoint(x: rect.minX, y: earY - s))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + s, y: earY),
            control: CGPoint(x: rect.minX, y: earY)
        )
        // Left ear: concave curve down into the body.
        path.addQuadCurve(
            to: CGPoint(x: bodyLeft, y: earY + t),
            control: CGPoint(x: bodyLeft, y: earY)
        )
        path.addLine(to: CGPoint(x: bodyLeft, y: rect.maxY - b))
        // Bottom-left corner.
        path.addQuadCurve(
            to: CGPoint(x: bodyLeft + b, y: rect.maxY),
            control: CGPoint(x: bodyLeft, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: bodyRight - b, y: rect.maxY))
        // Bottom-right corner.
        path.addQuadCurve(
            to: CGPoint(x: bodyRight, y: rect.maxY - b),
            control: CGPoint(x: bodyRight, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: bodyRight, y: earY + t))
        // Right ear and shoulder, back up to the screen edge.
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - s, y: earY),
            control: CGPoint(x: bodyRight, y: earY)
        )
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: earY - s),
            control: CGPoint(x: rect.maxX, y: earY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.closeSubpath()
        return path
    }

    /// Where a panel at `frame` should count as hovered: the band across the
    /// full width, plus the body below it inset by `bodyInset` on each side, so
    /// the transparent strips beside the body are left out. The ears and the
    /// rounded corners are small and stay in.
    ///
    /// Unlike `path(in:metrics:)`, `frame` and the result are in AppKit screen
    /// coordinates (y up), so the band is the top of `frame`, below `frame.maxY`.
    public static func hitRects(forWindowFrame frame: CGRect, metrics: Metrics) -> [CGRect] {
        guard frame.width > 0, frame.height > 0 else { return [] }
        let m = clamped(metrics, in: frame.size)
        var rects: [CGRect] = []
        if m.band > 0 {
            rects.append(CGRect(x: frame.minX, y: frame.maxY - m.band, width: frame.width, height: m.band))
        }
        let body = CGRect(
            x: frame.minX + m.bodyInset,
            y: frame.minY,
            width: frame.width - 2 * m.bodyInset,
            height: frame.height - m.band
        )
        if body.width > 0, body.height > 0 {
            rects.append(body)
        }
        return rects
    }
}
