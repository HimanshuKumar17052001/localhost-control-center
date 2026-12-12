import LCCCore
import SwiftUI

/// The notch outline at the current motion frame.
struct SilhouetteShape: Shape {
    var params: SilhouetteParams

    func path(in rect: CGRect) -> Path {
        Path(params.path(windowWidth: rect.width))
    }
}

/// Root of the one notch window. Everything is always in the hierarchy; only the
/// motion frame changes. From back to front: the shadow (below the menu bar), the
/// tint over the HUD material (the material itself is an AppKit view behind this
/// one), the hairline, the wing counters, the toast and the panel content. Each
/// layer is clipped to the outline of the same frame.
struct NotchRootView<Wings: View, Toast: View, Panel: View>: View {
    @ObservedObject var state: NotchState
    let motion: NotchMotion
    @ViewBuilder var wings: Wings
    @ViewBuilder var toast: Toast
    @ViewBuilder var panel: Panel

    var body: some View {
        ZStack(alignment: .top) {
            SurfaceLayer(motion: motion, menuBarHeight: state.menuBarHeight)
            MotionLayer(motion: motion, opacity: \.wingsOpacity) {
                wings
                    .frame(width: state.stripWidth, height: state.notchHeight)
            }
            MotionLayer(motion: motion, opacity: \.toastOpacity) {
                toast
                    .frame(width: state.toastWidth)
                    .padding(.top, state.geometry.bodyTop)
            }
            MotionLayer(motion: motion, opacity: \.contentOpacity, hitTesting: state.isExpanded) {
                panel
                    .frame(width: NotchLayout.panelWidth)
                    .padding(.top, state.geometry.bodyTop)
            }
        }
        .frame(width: NotchLayout.windowSize.width, height: NotchLayout.windowSize.height, alignment: .top)
        .environment(\.colorScheme, .dark)
    }
}

/// Shadow, tint and hairline of the outline. Inside the menu bar the strip is
/// solid black so it reads as part of the notch; below it the tint fades from
/// black to 70% over the material within 28pt.
private struct SurfaceLayer: View {
    @ObservedObject var motion: NotchMotion
    let menuBarHeight: CGFloat

    var body: some View {
        let params = motion.frame.params
        let shape = SilhouetteShape(params: params)
        // The shadow grows in with the body, so the collapsed strip has none.
        let depth = min(max((params.height - params.bodyTop) / 40, 0), 1)
        ZStack(alignment: .top) {
            ZStack {
                shape.fill(Color.black)
                    .shadow(color: .black.opacity(0.45 * depth), radius: 14, y: 6)
                shape.fill(Color.black).blendMode(.destinationOut)
            }
            .compositingGroup()
            .mask(BelowMenuBar(menuBarHeight: menuBarHeight))

            shape.fill(LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: min((params.bodyTop) / max(params.height, 1), 1)),
                    .init(color: .black.opacity(NotchStyle.materialTint), location: min((params.bodyTop + 28) / max(params.height, 1), 1))
                ],
                startPoint: .top, endPoint: .bottom
            ))
            .frame(height: max(params.height, 1))
            .frame(maxHeight: .infinity, alignment: .top)

            shape.stroke(NotchStyle.hairline, lineWidth: 1)
                .mask(BelowMenuBar(menuBarHeight: menuBarHeight))
        }
        .allowsHitTesting(false)
    }
}

/// Clips its content to the outline of the current frame and fades it.
private struct MotionLayer<Content: View>: View {
    @ObservedObject var motion: NotchMotion
    let opacity: KeyPath<SilhouetteFrame, Double>
    var hitTesting = true
    @ViewBuilder var content: Content

    var body: some View {
        let frame = motion.frame
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .opacity(frame[keyPath: opacity])
            .clipShape(SilhouetteShape(params: frame.params))
            .allowsHitTesting(hitTesting && frame[keyPath: opacity] > 0.5)
    }
}

/// Everything below the menu bar (and its 1pt shadow line).
private struct BelowMenuBar: View {
    let menuBarHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: menuBarHeight + 1)
            Color.black
        }
    }
}
