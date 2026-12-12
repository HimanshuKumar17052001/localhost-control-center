import CoreGraphics
import Foundation

/// A damped spring that chases a target, keeping its velocity when the target
/// changes. `response` is the period of the undamped oscillation in seconds and
/// `damping` the damping ratio (1 = no overshoot), the same parameters as
/// SwiftUI's `.spring(response:dampingFraction:)`.
public struct SpringValue: Equatable, Sendable {
    public var value: Double
    public var velocity: Double = 0
    public var target: Double
    public var response: Double
    public var damping: Double

    public init(value: Double, response: Double, damping: Double) {
        self.value = value
        self.target = value
        self.response = response
        self.damping = damping
    }

    /// Within 0.01 (a fiftieth of a pixel at 2x, or 1% opacity) and nearly still.
    public var isSettled: Bool {
        abs(value - target) < 0.01 && abs(velocity) < 0.25
    }

    /// Advances by `dt` seconds in small fixed substeps (semi-implicit Euler).
    public mutating func step(_ dt: Double) {
        guard dt > 0 else { return }
        let omega = 2 * Double.pi / max(response, 0.01)
        let stiffness = omega * omega
        let friction = 2 * damping * omega
        var remaining = dt
        while remaining > 0 {
            let h = min(remaining, 1.0 / 960)
            velocity += (-stiffness * (value - target) - friction * velocity) * h
            value += velocity * h
            remaining -= h
        }
        if isSettled {
            value = target
            velocity = 0
        }
    }
}

/// What the notch shows besides its outline: the panel content, the toast and the
/// wing counters, each with its own opacity.
public struct SilhouetteFrame: Equatable, Sendable {
    public var params: SilhouetteParams
    public var contentOpacity: Double
    public var toastOpacity: Double
    public var wingsOpacity: Double

    public init(params: SilhouetteParams, contentOpacity: Double = 0, toastOpacity: Double = 0, wingsOpacity: Double = 1) {
        self.params = params
        self.contentOpacity = contentOpacity
        self.toastOpacity = toastOpacity
        self.wingsOpacity = wingsOpacity
    }
}

/// Moves the notch between its resting shapes with staged springs.
///
/// Opening (growing) over `duration` T: the width group (neck, body width, the
/// first `lip` points of the drop, fillets, shoulders) starts at once, the drop
/// (height, bottom radius) at 25% of T, and the content fades in from 60% of T.
/// Closing (shrinking) runs the same stages in reverse order: content fades out
/// at once, the drop starts at 10% of T and the width group at 20% of T, so the
/// content is gone first, then the height, and the width finishes last; the lip
/// trails (85% of T) so the narrowing shows below the menu bar. Opening reaches
/// its shape and full content in about 400ms (the drop then settles from a 3%
/// bounce); closing is within 2% of the strip by about 400ms.
/// Geometry springs use `response` 0.38 / damping 0.75; fades are critically
/// damped and short (0.16s) so they finish inside their stage.
///
/// While shrinking nothing passes its target, so the strip never gets smaller
/// than the collapsed notch and the counters are never clipped; the neck, which
/// sits in the menu bar, never overshoots either way.
public struct SilhouetteAnimator: Sendable {
    public static let duration: Double = 0.40
    public static let geometryResponse: Double = 0.38
    public static let geometryDamping: Double = 0.75
    public static let fadeResponse: Double = 0.16
    /// How much of the drop below the strip moves with the width stage, so the
    /// widening shows below the menu bar instead of inside it.
    public static let lip: CGFloat = 20
    public static let lipResponse: Double = 0.14
    public static let widthDamping: Double = 1.0
    /// Stage starts as fractions of `duration`.
    static let growDropDelay = 0.25
    static let growContentDelay = 0.6
    static let shrinkDropDelay = 0.1
    static let shrinkWidthDelay = 0.2
    static let shrinkLipDelay = 0.85
    /// Longest stretch integrated in one step.
    static let maxStep: Double = 0.1

    enum Field: CaseIterable {
        case neck, body, lip, drop, fillet, shoulder, bottom, content, toast, wings
    }

    public private(set) var frame: SilhouetteFrame
    private var springs: [Field: SpringValue] = [:]
    /// Target and the time it becomes active, per field.
    private var pending: [Field: (target: Double, at: Double)] = [:]
    /// Lower bound per field while shrinking (no undershoot).
    private var floors: [Field: Double] = [:]
    private var ceilings: [Field: Double] = [:]
    private var base: SilhouetteParams
    private var time: Double = 0

    public init(resting params: SilhouetteParams, wingsOpacity: Double = 1) {
        base = params
        frame = SilhouetteFrame(params: params, wingsOpacity: wingsOpacity)
        for field in Field.allCases {
            let isFade = field == .content || field == .toast || field == .wings
            springs[field] = SpringValue(
                value: 0,
                response: isFade ? Self.fadeResponse : Self.geometryResponse,
                damping: isFade ? 1 : Self.geometryDamping
            )
        }
        // The lip leads (no overshoot), so the body shows below the menu bar within
        // a few frames and its widening is visible.
        springs[.lip]?.response = Self.lipResponse
        springs[.lip]?.damping = 1
        // The sides are critically damped: they never pass their target, so the
        // width changes in every frame until it settles. The drop keeps the bounce.
        for field in [Field.neck, .body, .fillet, .shoulder] {
            springs[field]?.damping = Self.widthDamping
        }
        springs[.neck]?.value = Double(params.neckWidth)
        springs[.neck]?.target = Double(params.neckWidth)
        springs[.body]?.value = Double(params.bodyWidth)
        springs[.body]?.target = Double(params.bodyWidth)
        springs[.wings]?.value = wingsOpacity
        springs[.wings]?.target = wingsOpacity
        springs[.bottom]?.value = Double(params.bottom)
        springs[.bottom]?.target = Double(params.bottom)
        rebuildFrame()
    }

    public var isAnimating: Bool {
        !pending.isEmpty || springs.values.contains { !$0.isSettled }
    }

    /// Starts a transition to `target` at time `now` (seconds, any clock).
    public mutating func transition(
        to target: SilhouetteParams,
        contentOpacity: Double,
        toastOpacity: Double,
        wingsOpacity: Double,
        growing: Bool,
        now: Double
    ) {
        settleClock(now)
        // Constants of the geometry follow the target at once.
        base = target
        let extra = Double(max(target.height - target.stripHeight, 0))
        let lip = min(extra, Double(Self.lip))
        let targets: [Field: Double] = [
            .neck: Double(target.neckWidth),
            .body: Double(target.bodyWidth),
            .lip: lip,
            .drop: extra - lip,
            .fillet: Double(target.fillet),
            .shoulder: Double(target.shoulder),
            .bottom: Double(target.bottom),
            .content: contentOpacity,
            .toast: toastOpacity,
            .wings: wingsOpacity
        ]
        let t = Self.duration
        for (field, value) in targets {
            guard var spring = springs[field] else { continue }
            let isFade = field == .content || field == .toast || field == .wings
            let delay: Double
            if isFade {
                // Fades out start at once; fades in wait for the shape.
                let fadingIn = value > spring.value
                delay = fadingIn ? Self.growContentDelay * t : 0
            } else if field == .drop || field == .bottom {
                delay = (growing ? Self.growDropDelay : Self.shrinkDropDelay) * t
            } else if field == .lip {
                // The mirror of opening: the lip leads when the notch grows and
                // trails when it shrinks, so the body appears before it widens and
                // disappears after it has narrowed (no thin, wide sliver).
                delay = growing ? 0 : Self.shrinkLipDelay * t
            } else {
                delay = growing ? 0 : Self.shrinkWidthDelay * t
            }
            if delay <= 0 {
                spring.target = value
                pending[field] = nil
            } else {
                pending[field] = (value, now + delay)
            }
            springs[field] = spring
            let start = spring.value
            floors[field] = nil
            ceilings[field] = nil
            if field == .neck {
                floors[field] = min(start, value)
                ceilings[field] = max(start, value)
            } else if !growing && !isFade && value < start {
                floors[field] = value
            }
        }
        time = now
    }

    /// Jumps to `target` without animation (screen change, first show).
    public mutating func reset(to target: SilhouetteParams, contentOpacity: Double, toastOpacity: Double, wingsOpacity: Double) {
        self = SilhouetteAnimator(resting: target, wingsOpacity: wingsOpacity)
        let extra = Double(max(target.height - target.stripHeight, 0))
        let lip = min(extra, Double(Self.lip))
        set(.lip, lip)
        set(.drop, extra - lip)
        set(.fillet, Double(target.fillet))
        set(.shoulder, Double(target.shoulder))
        set(.content, contentOpacity)
        set(.toast, toastOpacity)
        rebuildFrame()
    }

    /// Advances the springs to time `now` and returns the frame to draw.
    @discardableResult
    public mutating func step(to now: Double) -> SilhouetteFrame {
        // After a stall (sleep, a blocked main thread) integrate at most `maxStep`:
        // the motion resumes from where it was instead of computing the gap.
        if now - time > Self.maxStep {
            let skipped = now - Self.maxStep - time
            time += skipped
            for (field, entry) in pending { pending[field] = (entry.target, entry.at + skipped) }
        }
        var clock = time
        // Activate pending targets at their exact times, so the stages line up.
        while clock < now {
            let next = pending.values.map(\.at).filter { $0 > clock && $0 < now }.min() ?? now
            advance(by: min(next, now) - clock)
            clock = min(next, now)
            for (field, entry) in pending where entry.at <= clock {
                springs[field]?.target = entry.target
                pending[field] = nil
            }
        }
        time = max(time, now)
        rebuildFrame()
        return frame
    }

    // MARK: - Private

    private mutating func set(_ field: Field, _ value: Double) {
        springs[field]?.value = value
        springs[field]?.target = value
        springs[field]?.velocity = 0
    }

    /// Brings the clock to `now`. A settled animator has nothing to integrate, so its
    /// clock just jumps (the first transition must not integrate from time 0).
    private mutating func settleClock(_ now: Double) {
        if !isAnimating || now - time > Self.maxStep {
            time = max(time, now)
        } else if now > time {
            step(to: now)
        }
    }

    private mutating func advance(by dt: Double) {
        guard dt > 0 else { return }
        for field in Field.allCases {
            guard var spring = springs[field] else { continue }
            spring.step(dt)
            if let floor = floors[field], spring.value < floor {
                spring.value = floor
                spring.velocity = max(spring.velocity, 0)
            }
            if let ceiling = ceilings[field], spring.value > ceiling {
                spring.value = ceiling
                spring.velocity = min(spring.velocity, 0)
            }
            springs[field] = spring
        }
    }

    private mutating func rebuildFrame() {
        func v(_ field: Field) -> Double { springs[field]?.value ?? 0 }
        var params = base
        params.neckWidth = CGFloat(v(.neck))
        params.bodyWidth = max(CGFloat(v(.body)), params.neckWidth)
        params.height = base.stripHeight + CGFloat(max(v(.lip), 0) + max(v(.drop), 0))
        params.fillet = CGFloat(max(v(.fillet), 0))
        params.shoulder = CGFloat(max(v(.shoulder), 0))
        params.bottom = CGFloat(max(v(.bottom), 0))
        frame = SilhouetteFrame(
            params: params,
            contentOpacity: min(max(v(.content), 0), 1),
            toastOpacity: min(max(v(.toast), 0), 1),
            wingsOpacity: min(max(v(.wings), 0), 1)
        )
    }
}
