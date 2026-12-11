import CoreGraphics

/// The outline of the notch panel, in a y-down coordinate space (SwiftUI's), so
/// `rect.minY` is the top edge of the screen.
///
/// The top edge is flush with the screen across the full width. The two top
/// corners flare outward into the menu bar with a concave curve (the "ears"),
/// and the body between them hangs down with rounded bottom corners:
///
///     minX                              maxX
///      ________________________________        minY (screen edge)
///      \_                            _/        ears, radius t
///        |                          |
///        |           body           |
///         \_                      _/          bottom corners, radius b
///           ----------------------             maxY
///
/// `t` is the top (ear) radius and `b` the bottom corner radius. The body spans
/// `minX + t ... maxX - t`, so content should be inset by `t` on each side to
/// stay out of the mostly transparent ears.
public enum NotchOutline {
    public struct Radii: Equatable, Sendable {
        public var top: CGFloat
        public var bottom: CGFloat

        public init(top: CGFloat, bottom: CGFloat) {
            self.top = top
            self.bottom = bottom
        }
    }

    /// Radii that always fit in `size`: negative or non-finite values become 0,
    /// and both radii shrink by the same factor until `top + bottom` fits the
    /// height and `2 * (top + bottom)` fits the width. An empty size gives (0, 0).
    /// The radii animate while the window frame animates, so intermediate sizes
    /// can be smaller than the radii asked for.
    public static func clampedRadii(top: CGFloat, bottom: CGFloat, in size: CGSize) -> Radii {
        guard size.width > 0, size.height > 0 else { return Radii(top: 0, bottom: 0) }
        var top = top.isFinite ? max(0, top) : 0
        var bottom = bottom.isFinite ? max(0, bottom) : 0

        if top + bottom > size.height {
            let scale = size.height / (top + bottom)
            top *= scale
            bottom *= scale
        }
        if 2 * (top + bottom) > size.width {
            let scale = size.width / (2 * (top + bottom))
            top *= scale
            bottom *= scale
        }
        return Radii(top: top, bottom: bottom)
    }

    /// The closed outline in `rect`, using quad curves for the ears and the
    /// bottom corners (the same construction as boring.notch). Radii are clamped
    /// with `clampedRadii(top:bottom:in:)` first. Zero radii give `rect` itself.
    public static func path(in rect: CGRect, topRadius: CGFloat, bottomRadius: CGFloat) -> CGPath {
        let radii = clampedRadii(top: topRadius, bottom: bottomRadius, in: rect.size)
        let t = radii.top
        let b = radii.bottom
        let path = CGMutablePath()

        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // Left ear: concave curve from the screen edge down into the body.
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + t, y: rect.minY + t),
            control: CGPoint(x: rect.minX + t, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.minX + t, y: rect.maxY - b))
        // Bottom-left corner.
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + t + b, y: rect.maxY),
            control: CGPoint(x: rect.minX + t, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - t - b, y: rect.maxY))
        // Bottom-right corner.
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - t, y: rect.maxY - b),
            control: CGPoint(x: rect.maxX - t, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - t, y: rect.minY + t))
        // Right ear, back up to the screen edge.
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - t, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}
