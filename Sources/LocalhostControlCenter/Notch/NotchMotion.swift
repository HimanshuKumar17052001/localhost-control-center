import AppKit
import Combine
import LCCCore
import QuartzCore

/// Drives the notch outline frame by frame. The collapsed strip, the toast and the
/// open panel are three targets of one `SilhouetteAnimator`; every display frame
/// steps the springs and publishes the frame the views draw, and `onFrame` lets
/// AppKit (the material mask) follow the same frame.
@MainActor
final class NotchMotion: ObservableObject {
    @Published private(set) var frame: SilhouetteFrame
    /// Called with every new frame, after `frame` is set.
    var onFrame: ((SilhouetteFrame) -> Void)?

    private var animator: SilhouetteAnimator
    private var link: AnyObject?
    private var timer: Timer?
    private weak var host: NSView?

    init(resting params: SilhouetteParams) {
        animator = SilhouetteAnimator(resting: params)
        frame = animator.frame
    }

    /// The view whose screen paces the display link (macOS 14+).
    func attach(to view: NSView) {
        host = view
    }

    func transition(to params: SilhouetteParams, content: Double, toast: Double, wings: Double, growing: Bool) {
        animator.transition(to: params, contentOpacity: content, toastOpacity: toast, wingsOpacity: wings, growing: growing, now: CACurrentMediaTime())
        startTicking()
    }

    func jump(to params: SilhouetteParams, content: Double, toast: Double, wings: Double) {
        stopTicking()
        animator.reset(to: params, contentOpacity: content, toastOpacity: toast, wingsOpacity: wings)
        publish(animator.frame)
    }

    var isAnimating: Bool { animator.isAnimating }

    // MARK: - Ticking

    private func startTicking() {
        guard link == nil, timer == nil else { return }
        if #available(macOS 14.0, *), let host {
            let displayLink = host.displayLink(target: self, selector: #selector(tick(_:)))
            displayLink.add(to: .main, forMode: .common)
            link = displayLink
        } else {
            let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.advance(to: CACurrentMediaTime()) }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        advance(to: CACurrentMediaTime())
    }

    private func stopTicking() {
        if #available(macOS 14.0, *), let displayLink = link as? CADisplayLink {
            displayLink.invalidate()
        }
        link = nil
        timer?.invalidate()
        timer = nil
    }

    @available(macOS 14.0, *)
    @objc private func tick(_ displayLink: CADisplayLink) {
        // Draw the state for the moment this frame reaches the screen.
        advance(to: displayLink.targetTimestamp)
    }

    private func advance(to time: CFTimeInterval) {
        publish(animator.step(to: time))
        if !animator.isAnimating { stopTicking() }
    }

    private func publish(_ next: SilhouetteFrame) {
        guard next != frame else { return }
        frame = next
        onFrame?(next)
    }
}

/// Dark HUD material cut to the notch outline. The mask is redrawn for every
/// frame of the motion, so the material follows the outline exactly.
final class SilhouetteMaterialView: NSVisualEffectView {
    private var drawn: SilhouetteParams?

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        appearance = NSAppearance(named: .darkAqua)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ params: SilhouetteParams) {
        guard params != drawn else { return }
        drawn = params
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        // Only the body below the menu bar shows material; the strip is drawn black above it.
        let path = params.path(windowWidth: size.width)
        maskImage = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(path)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            return true
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if let drawn {
            self.drawn = nil
            update(drawn)
        }
    }
}
