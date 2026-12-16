import AppKit
import LCCCore
import QuartzCore

/// The notch outline drawn with Core Animation, and the three content views clipped
/// to it. From back to front: the shadow (below the menu bar, outside the outline),
/// the HUD material, the tint (black in the menu bar, fading to `materialTint` below
/// it), the hairline (below the menu bar), the strip (the outline inside the menu bar,
/// always opaque black), then the wing counters, the toast and the panel.
///
/// Every layer that follows the outline gets the same path. A motion is a sampled
/// trajectory that `play` hands to Core Animation as keyframe animations, so the
/// render server moves the shape and the main thread does nothing until it ends.
/// The SwiftUI content is laid out once at its final size and only clipped and
/// faded: it does not know the motion exists.
@MainActor
final class NotchSurface {
    let view: NSView
    let wings: ContentHolderView
    let toast: ContentHolderView
    let panel: ContentHolderView

    private let size: CGSize
    /// At an edge of the screen the whole outline is body: nothing of it is in the menu
    /// bar, so there is no black strip and the tint is even.
    private var isFloating = false
    private var menuBand: CGFloat = 25
    private var bodyTop: CGFloat = 32

    private let shadowHost = LayerHostView()
    private let shadowContainer = CALayer()
    private let shadowClip = CAShapeLayer()
    private let shadowLayer = CALayer()

    private let materialHolder: ContentHolderView
    private let material = NSVisualEffectView()

    private let overHost = LayerHostView()
    private let tint = CAGradientLayer()
    private let tintMask = CAShapeLayer()
    private let hairlineContainer = CALayer()
    private let hairlineClip = CALayer()
    private let hairline = CAShapeLayer()
    private let stripContainer = CALayer()
    private let stripClip = CALayer()
    private let strip = CAShapeLayer()

    /// Over a bright wallpaper the HUD material alone renders about #D2D2D2; this much
    /// black over it keeps every text style above 4.5:1 (see NotchStyle).
    var materialTint: Double = 0.76 { didSet { updateTint() } }
    /// Reduce Transparency: an opaque body instead of the material.
    var reduceTransparency = false {
        didSet {
            guard reduceTransparency != oldValue else { return }
            material.isHidden = reduceTransparency
            updateTint()
        }
    }

    init(size: CGSize, wings wingsContent: NSView, toast toastContent: NSView, panel panelContent: NSView) {
        self.size = size
        let bounds = NSRect(origin: .zero, size: size)
        view = PassThroughView(frame: bounds)
        view.wantsLayer = true

        material.material = .hudWindow
        material.blendingMode = .behindWindow
        material.state = .active
        material.appearance = NSAppearance(named: .darkAqua)
        materialHolder = ContentHolderView(content: material, frame: bounds)
        materialHolder.acceptsHits = false
        wings = ContentHolderView(content: wingsContent, frame: bounds)
        toast = ContentHolderView(content: toastContent, frame: bounds)
        panel = ContentHolderView(content: panelContent, frame: bounds)

        for host in [shadowHost, overHost] {
            host.frame = bounds
        }
        let layerFrame = CGRect(origin: .zero, size: size)

        // Shadow: an empty layer casts the outline's shadow; the container's even-odd
        // mask keeps it outside the outline and below the menu bar.
        shadowContainer.frame = layerFrame
        shadowClip.frame = layerFrame
        shadowClip.fillRule = .evenOdd
        shadowContainer.mask = shadowClip
        shadowLayer.frame = layerFrame
        shadowLayer.shadowColor = NSColor.black.cgColor
        shadowLayer.shadowRadius = 14
        shadowLayer.shadowOffset = CGSize(width: 0, height: -6)
        shadowLayer.shadowOpacity = 0
        shadowContainer.addSublayer(shadowLayer)
        shadowHost.root.addSublayer(shadowContainer)

        tint.frame = layerFrame
        tint.startPoint = CGPoint(x: 0.5, y: 1)
        tint.endPoint = CGPoint(x: 0.5, y: 0)
        tintMask.frame = layerFrame
        tint.mask = tintMask
        overHost.root.addSublayer(tint)

        hairlineContainer.frame = layerFrame
        hairlineClip.backgroundColor = NSColor.black.cgColor
        hairlineContainer.mask = hairlineClip
        hairline.frame = layerFrame
        hairline.fillColor = nil
        hairline.strokeColor = NSColor.white.withAlphaComponent(0.10).cgColor
        hairline.lineWidth = 1
        hairlineContainer.addSublayer(hairline)
        overHost.root.addSublayer(hairlineContainer)

        stripContainer.frame = layerFrame
        stripClip.backgroundColor = NSColor.black.cgColor
        stripContainer.mask = stripClip
        strip.frame = layerFrame
        strip.fillColor = NSColor.black.cgColor
        stripContainer.addSublayer(strip)
        overHost.root.addSublayer(stripContainer)

        for subview in [shadowHost, materialHolder, overHost, wings, toast, panel] as [NSView] {
            subview.frame = bounds
            view.addSubview(subview)
        }
        updateTint()
    }

    /// The menu bar and the body's top, which fix the gradient and the clips.
    func setGeometry(_ g: SilhouetteTargets.Geometry) {
        isFloating = false
        updateTint()
        menuBand = g.menuBarHeight + 1
        bodyTop = g.bodyTop
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hairlineClip.frame = belowMenuBar
        // The opaque strip stops exactly at the menu bar's bottom edge: everything
        // below it is body, which fades while it is shallow. (Reaching one point lower,
        // as it did, drew the last point of a closing body as a black line.)
        let menuBar = g.menuBarHeight
        stripClip.frame = CGRect(x: 0, y: size.height - menuBar, width: size.width, height: menuBar)
        let h = size.height
        tint.locations = [0, NSNumber(value: Double(bodyTop / h)), NSNumber(value: Double(min((bodyTop + 28) / h, 1))), 1]
        CATransaction.commit()
        // Each content view covers only its own part of the window, so a pointer move
        // reaches one SwiftUI view instead of three full-window ones: the wings the strip,
        // the toast the first lines below the body's top, the panel everything below it.
        let strip = max(g.notchHeight, g.menuBarHeight)
        wings.frame = CGRect(x: 0, y: size.height - strip, width: size.width, height: strip)
        toast.frame = CGRect(x: 0, y: max(size.height - bodyTop - NotchSurface.toastBand, 0), width: size.width, height: NotchSurface.toastBand)
        panel.frame = CGRect(x: 0, y: 0, width: size.width, height: max(size.height - bodyTop, 0))
    }

    /// The same for a place at an edge of the screen.
    func setLayout(_ layout: DockLayout) {
        isFloating = true
        updateTint()
        menuBand = 0
        bodyTop = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hairlineClip.frame = belowMenuBar
        stripClip.frame = .zero
        CATransaction.commit()
        wings.frame = flipped(layout.pill)
        panel.frame = flipped(layout.panelArea)
    }

    /// At an edge a toast stands at the pill, so its place depends on its size.
    func placeToast(_ rect: CGRect) { toast.frame = flipped(rect) }

    private func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The tallest a toast gets, two lines and their padding with room to spare.
    static let toastBand: CGFloat = 96

    /// Shows a frame at once (no motion), stopping any motion that is playing.
    func show(_ frame: SilhouetteFrame) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        removeMotion()
        setModel(frame)
        CATransaction.commit()
    }

    /// Plays a sampled motion on the render server. The layers' own values are set to
    /// the last frame, so the shape rests there when the animations end.
    func play(_ trajectory: SilhouetteTrajectory) {
        guard trajectory.frames.count > 1, let last = trajectory.frames.last else {
            if let frame = trajectory.frames.last { show(frame) }
            return
        }
        let frames = trajectory.frames
        let paths = frames.map { outline($0.params) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setModel(last)
        animate("path", paths, [materialHolder.maskLayer, tintMask, hairline, strip], trajectory)
        for holder in [wings, toast, panel] {
            animate("path", paths.map { translated($0, into: holder) }, [holder.maskLayer], trajectory)
        }
        animate("shadowPath", paths, [shadowLayer], trajectory)
        animate("path", paths.map(shadowClipPath), [shadowClip], trajectory)
        animate("shadowOpacity", frames.map { NSNumber(value: Float(shadowOpacity($0))) }, [shadowLayer], trajectory)
        animate("opacity", frames.map { NSNumber(value: Float($0.wingsOpacity)) }, wings.layer.map { [$0] } ?? [], trajectory)
        animate("opacity", frames.map { NSNumber(value: Float($0.toastOpacity)) }, toast.layer.map { [$0] } ?? [], trajectory)
        animate("opacity", frames.map { NSNumber(value: Float($0.contentOpacity)) }, panel.layer.map { [$0] } ?? [], trajectory)
        if frames.contains(where: { $0.bodyOpacity < 1 }) {
            let body = frames.map { NSNumber(value: Float($0.bodyOpacity)) }
            animate("opacity", body, bodyFadeLayers, trajectory)
        }
        CATransaction.commit()
    }

    /// What fades with `bodyOpacity`. The material fades through its mask: at a view
    /// alpha of 0 AppKit stops drawing the HUD material at once, mid-animation, which
    /// left the tint alone (a grey band) for the last frames of a close.
    private var bodyFadeLayers: [CALayer] {
        [materialHolder.maskLayer, tint, hairlineContainer, shadowContainer]
    }

    // MARK: - Private

    private static let motionKey = "notch.motion."

    private var belowMenuBar: CGRect {
        CGRect(x: 0, y: 0, width: size.width, height: max(size.height - menuBand, 0))
    }

    /// The outline in layer coordinates (y up), from the y-down outline of the params.
    private func outline(_ params: SilhouetteParams) -> CGPath {
        var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
        return params.path(windowWidth: size.width).copy(using: &flip) ?? CGPath(rect: .zero, transform: nil)
    }

    /// Even-odd: the area below the menu bar minus the outline.
    private func shadowClipPath(_ outline: CGPath) -> CGPath {
        let path = CGMutablePath()
        path.addRect(belowMenuBar)
        path.addPath(outline)
        return path
    }

    /// The shadow follows the motion's own shadow fade (in with the drop, out at the
    /// start of a close), so it never pops; the collapsed strip has none.
    private func shadowOpacity(_ frame: SilhouetteFrame) -> Double {
        0.45 * frame.shadowStrength
    }

    /// The outline in a content view's own coordinates.
    private func translated(_ path: CGPath, into holder: NSView) -> CGPath {
        var shift = CGAffineTransform(translationX: -holder.frame.minX, y: -holder.frame.minY)
        return path.copy(using: &shift) ?? path
    }

    private func setModel(_ frame: SilhouetteFrame) {
        let path = outline(frame.params)
        for layer in [materialHolder.maskLayer, tintMask, hairline, strip] {
            layer.path = path
        }
        for holder in [wings, toast, panel] {
            holder.maskLayer.path = translated(path, into: holder)
        }
        shadowLayer.shadowPath = path
        shadowClip.path = shadowClipPath(path)
        shadowLayer.shadowOpacity = Float(shadowOpacity(frame))
        wings.alphaValue = CGFloat(frame.wingsOpacity)
        toast.alphaValue = CGFloat(frame.toastOpacity)
        panel.alphaValue = CGFloat(frame.contentOpacity)
        for layer in bodyFadeLayers {
            layer.opacity = Float(frame.bodyOpacity)
        }
    }

    private func animate(_ keyPath: String, _ values: [Any], _ layers: [CALayer], _ trajectory: SilhouetteTrajectory) {
        let discrete = trajectory.isDiscrete
        // Discrete keyframes hold each value for one interval: one more key time.
        let intervals = discrete ? values.count : values.count - 1
        let keyTimes = (0...intervals).map { NSNumber(value: Double($0) / Double(intervals)) }
        for layer in layers {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = values
            animation.keyTimes = keyTimes
            animation.duration = Double(intervals) * trajectory.interval
            animation.calculationMode = discrete ? .discrete : .linear
            // The trajectory started when it was sampled; start the animation then too,
            // so the shape on screen matches the springs' time.
            animation.beginTime = layer.convertTime(trajectory.start, from: nil)
            animation.isRemovedOnCompletion = true
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            layer.add(animation, forKey: NotchSurface.motionKey + keyPath)
        }
    }

    private func removeMotion() {
        let layers: [CALayer?] = [
            materialHolder.maskLayer, tintMask, hairline, strip, wings.maskLayer, toast.maskLayer, panel.maskLayer,
            shadowLayer, shadowClip, wings.layer, toast.layer, panel.layer, materialHolder.layer, tint, hairlineContainer, shadowContainer
        ]
        for layer in layers.compactMap({ $0 }) {
            for key in layer.animationKeys() ?? [] where key.hasPrefix(NotchSurface.motionKey) {
                layer.removeAnimation(forKey: key)
            }
        }
    }

    private func updateTint() {
        let black = NSColor.black.cgColor
        let body = reduceTransparency
            ? NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.12, alpha: 1).cgColor
            : NSColor.black.withAlphaComponent(CGFloat(materialTint)).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.colors = isFloating ? [body, body, body, body] : [black, black, body, body]
        CATransaction.commit()
    }
}

/// A view whose layer tree is ours (layer-hosting): AppKit leaves its sublayers alone.
/// It never takes clicks.
final class LayerHostView: NSView {
    let root = CALayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer = root
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Holds one content view, clipped by a shape layer and faded as a whole. It takes
/// clicks only while `acceptsHits`.
final class ContentHolderView: NSView {
    let maskLayer = CAShapeLayer()
    var acceptsHits = true

    init(content: NSView, frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.mask = maskLayer
        maskLayer.frame = bounds
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        if layer?.mask !== maskLayer { layer?.mask = maskLayer }
        maskLayer.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard acceptsHits, !isHidden, alphaValue > 0.01 else { return nil }
        return super.hitTest(point)
    }
}

/// The window's content view: clicks that no holder takes go to nobody (the window
/// ignores mouse events outside the outline anyway).
final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
