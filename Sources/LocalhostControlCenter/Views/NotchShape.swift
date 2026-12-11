import LCCCore
import SwiftUI

/// The notch silhouette: a flat top flush with the screen edge, top corners that
/// flare outward into the menu bar, and rounded bottom corners, so the panel
/// blends into the hardware notch. The path comes from `NotchOutline`.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set {
            topRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        Path(NotchOutline.path(in: rect, topRadius: topRadius, bottomRadius: bottomRadius))
    }
}
