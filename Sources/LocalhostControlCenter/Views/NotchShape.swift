import LCCCore
import SwiftUI

/// The notch silhouette: a flat top flush with the screen edge, ears that curve
/// out of the screen edge (collapsed) or out of the menu-bar band (flash and
/// expanded), and rounded bottom corners. The path comes from `NotchOutline`.
struct NotchShape: Shape {
    var metrics: NotchOutline.Metrics

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get {
            AnimatablePair(
                AnimatablePair(metrics.top, metrics.bottom),
                AnimatablePair(metrics.band, metrics.shoulder)
            )
        }
        set {
            metrics.top = newValue.first.first
            metrics.bottom = newValue.first.second
            metrics.band = newValue.second.first
            metrics.shoulder = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        Path(NotchOutline.path(in: rect, metrics: metrics))
    }
}
