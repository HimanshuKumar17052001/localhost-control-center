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
/// wing counters, each with its own opacity. `bodyOpacity` fades the outline below
/// the menu bar (material, tint, shadow, hairline); only Reduce Motion uses it: the
/// springs keep the outline solid and move its shape. `shadowOpacity` scales the
/// drop shadow, which fades in with the drop and out at the start of a close. The
/// strip inside the menu bar is always opaque.
public struct SilhouetteFrame: Equatable, Sendable {
    public var params: SilhouetteParams
    public var contentOpacity: Double
    public var toastOpacity: Double
    public var wingsOpacity: Double
    public var bodyOpacity: Double
    public var shadowOpacity: Double

    public init(
        params: SilhouetteParams, contentOpacity: Double = 0, toastOpacity: Double = 0,
        wingsOpacity: Double = 1, bodyOpacity: Double = 1, shadowOpacity: Double = 1
    ) {
        self.params = params
        self.contentOpacity = contentOpacity
        self.toastOpacity = toastOpacity
        self.wingsOpacity = wingsOpacity
        self.bodyOpacity = bodyOpacity
        self.shadowOpacity = shadowOpacity
    }

    /// How strong the drop shadow is, 0...1: the shadow's own fade, and never more
    /// than the body's depth allows (a shallow body casts a light shadow).
    public var shadowStrength: Double {
        let depth = Double(max(params.height - params.bodyTop, 0))
        return shadowOpacity * SilhouetteParams.smoothstep(depth / 40)
    }
}

extension SilhouetteFrame {
    /// Within a quarter point and half a percent of opacity: no visible difference.
    func isClose(to other: SilhouetteFrame) -> Bool {
        let a = params, b = other.params
        let geometry = [
            (a.neckWidth, b.neckWidth), (a.bodyWidth, b.bodyWidth), (a.height, b.height),
            (a.fillet, b.fillet), (a.shoulder, b.shoulder), (a.bottom, b.bottom),
            (a.floating?.x ?? 0, b.floating?.x ?? 0), (a.floating?.y ?? 0, b.floating?.y ?? 0)
        ]
        let opacities = [
            (contentOpacity, other.contentOpacity), (toastOpacity, other.toastOpacity),
            (wingsOpacity, other.wingsOpacity), (bodyOpacity, other.bodyOpacity),
            (shadowOpacity, other.shadowOpacity)
        ]
        return geometry.allSatisfy { abs($0 - $1) <= 0.25 } && opacities.allSatisfy { abs($0 - $1) <= 0.005 }
    }
}

/// A motion sampled ahead of time: `frames[i]` is the frame at `start + i * interval`,
/// the last one is the resting frame. Core Animation plays it on the render server,
/// so the main thread does no work while the notch moves.
public struct SilhouetteTrajectory: Equatable, Sendable {
    public var start: Double
    public var interval: Double
    public var frames: [SilhouetteFrame]

    public init(start: Double, interval: Double, frames: [SilhouetteFrame]) {
        self.start = start
        self.interval = interval
        self.frames = frames
    }

    /// Show each frame as it is, without blending into the next (the Reduce Motion
    /// cross-fade switches shapes from one frame to the next).
    public var isDiscrete = false

    public var duration: Double { Double(max(frames.count - 1, 0)) * interval }
    public var end: Double { start + duration }

    /// The frame on screen at `time`: the first frame before the start, the last one
    /// after the end (the shape rests there), nil for an empty trajectory.
    public func frame(at time: Double) -> SilhouetteFrame? {
        guard !frames.isEmpty else { return nil }
        guard interval > 0, time > start else { return frames[0] }
        let index = Int((time - start) / interval)
        return frames[min(index, frames.count - 1)]
    }

    /// Reduce Motion: nothing moves. What disappears fades out on the old shape, then
    /// the new shape is shown and what appears fades in; each half takes
    /// `duration / 2`, and a half with nothing to fade is skipped.
    public static func crossfade(
        from: SilhouetteFrame, to: SilhouetteFrame, start: Double, interval: Double, duration: Double = 0.15
    ) -> SilhouetteTrajectory {
        let fromBody = from.params.hasBody, toBody = to.params.hasBody
        // The body survives the switch only when both shapes have one.
        let keptBody: Double = fromBody && toBody ? 1 : 0
        // What is left of the old shape once everything that goes away has faded.
        var middle = from
        middle.contentOpacity = min(from.contentOpacity, to.contentOpacity)
        middle.toastOpacity = min(from.toastOpacity, to.toastOpacity)
        middle.wingsOpacity = min(from.wingsOpacity, to.wingsOpacity)
        if fromBody { middle.bodyOpacity = keptBody }
        // The new shape as first shown: its body hidden unless it was kept.
        var shown = middle
        shown.params = to.params
        shown.bodyOpacity = toBody ? keptBody : 1
        var end = to
        end.bodyOpacity = 1
        let fadesOut = middle != from, fadesIn = shown != end

        // Intervals: the fade-out, one for the switch, then the fade-in.
        let total = max(Int((duration / interval).rounded()), 2)
        let outSteps = fadesOut ? (fadesIn ? (total - 1) / 2 : total - 1) : 0
        let inSteps = fadesIn ? total - 1 - outSteps : 0

        func blend(_ a: SilhouetteFrame, _ b: SilhouetteFrame, _ p: Double) -> SilhouetteFrame {
            SilhouetteFrame(
                params: a.params,
                contentOpacity: a.contentOpacity + (b.contentOpacity - a.contentOpacity) * p,
                toastOpacity: a.toastOpacity + (b.toastOpacity - a.toastOpacity) * p,
                wingsOpacity: a.wingsOpacity + (b.wingsOpacity - a.wingsOpacity) * p,
                bodyOpacity: a.bodyOpacity + (b.bodyOpacity - a.bodyOpacity) * p,
                shadowOpacity: a.shadowOpacity + (b.shadowOpacity - a.shadowOpacity) * p
            )
        }
        var frames = [from]
        if outSteps > 0 {
            for i in 1...outSteps { frames.append(blend(from, middle, Double(i) / Double(outSteps))) }
        }
        frames.append(shown)
        if inSteps > 0 {
            for i in 1...inSteps { frames.append(blend(shown, end, Double(i) / Double(inSteps))) }
        }
        frames[frames.count - 1] = end
        var trajectory = SilhouetteTrajectory(start: start, interval: interval, frames: frames)
        trajectory.isDiscrete = true
        return trajectory
    }
}

/// Moves the notch between its resting shapes with springs.
///
/// Opening (growing) is staged over `duration` T: the width group (neck, body width,
/// the first `lip` points of the drop, fillets, shoulders) starts at once, the drop
/// (height, bottom radius) at 25% of T, and the content fades in from 60% of T. It
/// reaches its shape and full content in about 400ms; the drop then settles from a
/// 3% bounce. Geometry springs use `response` 0.38 / damping 0.75; fades are
/// critically damped and short (0.16s) so they finish inside their stage.
///
/// Closing (shrinking) is one motion back into the notch. The content fades out at
/// once; from 10% of T the whole shape moves on critically damped springs. The body's
/// step past the neck shrinks in proportion to its depth, so the shape keeps its
/// proportions on the way in and is as narrow as the neck when it reaches the menu
/// bar; then the notch's own round-cornered shape slides back up into it. Nothing
/// waits between the panel and the notch. Each part aims a little past its target
/// (`shrinkLanding` of its travel) and stops on it, so the last points do not creep:
/// the shape is back in the notch in about 350ms. The lip joins the drop, so the
/// height retracts as one value.
///
/// Nothing passes its target while shrinking, so the strip never gets smaller than
/// the collapsed notch and the counters are never clipped; the neck, which sits in
/// the menu bar, never overshoots either way.
public struct SilhouetteAnimator: Sendable {
    public static let duration: Double = 0.40
    public static let geometryResponse: Double = 0.38
    public static let geometryDamping: Double = 0.75
    public static let fadeResponse: Double = 0.16
    /// How much of the drop below the strip moves with the width stage when opening,
    /// so the widening shows below the menu bar instead of inside it.
    public static let lip: CGFloat = 20
    public static let lipResponse: Double = 0.14
    public static let widthDamping: Double = 1.0
    /// The height's spring while closing (critically damped).
    public static let shrinkResponse: Double = 0.34
    /// The sides' spring while closing: quicker than the height, so they reach the
    /// neck a few frames before the bottom reaches the menu bar.
    public static let shrinkWidthResponse: Double = 0.30
    /// While closing, each part aims this fraction of its travel past its target and
    /// stops on it: it arrives at a few points a frame instead of creeping in.
    public static let shrinkLanding: Double = 0.03
    /// The drop shadow's fade (critically damped): out from the start of a close, so
    /// it is gone before the body is shallow; in with the drop when opening.
    public static let shadowResponse: Double = 0.24
    /// Stage starts as fractions of `duration`.
    static let growDropDelay = 0.25
    static let growContentDelay = 0.6
    /// A close waits this long before the shape moves, so the content is mostly faded.
    static let shrinkDelay = 0.1
    /// Longest stretch integrated in one step.
    static let maxStep: Double = 0.1

    enum Field: CaseIterable {
        case neck, body, lip, drop, fillet, shoulder, bottom, content, toast, wings, shadow
        /// Where a floating shape is held. It moves with the size it belongs to: across
        /// with the width, up and down with the drop.
        case holdX, holdY

        static let geometry: [Field] = [.neck, .body, .lip, .drop, .fillet, .shoulder, .bottom, .holdX, .holdY]
        /// On the drop's spring, and started with it.
        var isVertical: Bool { self == .drop || self == .bottom || self == .holdY }

        var isFade: Bool { self == .content || self == .toast || self == .wings }
    }

    public private(set) var frame: SilhouetteFrame
    private var springs: [Field: SpringValue] = [:]
    /// Target and the time it becomes active, per field.
    private var pending: [Field: (target: Double, at: Double)] = [:]
    /// Lower bound per field while shrinking (no undershoot).
    private var floors: [Field: Double] = [:]
    private var ceilings: [Field: Double] = [:]
    /// Where each field rests when its motion ends (a landing spring aims past it).
    private var goals: [Field: Double] = [:]
    /// Fields that aim past their goal and stop on it: the shape, while closing.
    private var landing: Set<Field> = []
    /// After a close the lip is part of the drop (one height); an opening splits it
    /// out again.
    private var merged = false
    /// While closing into the notch, how far the body steps out past the neck shrinks
    /// in proportion to its depth below the menu bar: the step and the depth when the
    /// close began. So the shape keeps its proportions on the way in, and the step is
    /// gone exactly when the body is: a short toast closes as cleanly as the panel.
    private var coupling: (step: Double, depth: Double)?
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
        springs[.shadow] = SpringValue(value: params.hasBody ? 1 : 0, response: Self.shadowResponse, damping: 1)
        // The lip leads (no overshoot), so the body shows below the menu bar within
        // a few frames and its widening is visible.
        springs[.lip]?.response = Self.lipResponse
        springs[.lip]?.damping = 1
        // The sides are critically damped: they never pass their target, so the
        // width changes in every frame until it settles. The drop keeps the bounce.
        for field in [Field.neck, .body, .fillet, .shoulder, .holdX] {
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
        set(.holdX, Double(params.floating?.x ?? 0))
        set(.holdY, Double(params.floating?.y ?? 0))
        syncGoals()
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
        // An opening that turns back a close still in motion continues from where the
        // shape is, without waiting for the widening stage.
        let reversing = growing && merged && isAnimating
        // A close lets the content fade for a moment before the shape moves.
        let fadingOut = (frame.contentOpacity > 0.05 && contentOpacity < frame.contentOpacity)
            || (frame.toastOpacity > 0.05 && toastOpacity < frame.toastOpacity)
        coupleSides(growing: growing, target: target)
        // Constants of the geometry follow the target at once.
        base = target
        if growing { splitHeight() } else { mergeHeight() }
        configureSprings(growing: growing)
        landing = []
        let height = (springs[.lip]?.value ?? 0) + (springs[.drop]?.value ?? 0)
        let extra = Double(max(target.height - target.stripHeight, 0))
        // Closing moves the whole height as one value: no lip waits at the end.
        let lip = growing ? min(extra, Double(Self.lip)) : 0
        let targets: [Field: Double] = [
            .neck: Double(target.neckWidth),
            .body: Double(target.bodyWidth),
            .lip: lip,
            .drop: extra - lip,
            .fillet: Double(target.fillet),
            .shoulder: Double(target.shoulder),
            .bottom: Double(target.bottom),
            .holdX: Double(target.floating?.x ?? 0),
            .holdY: Double(target.floating?.y ?? 0),
            .content: contentOpacity,
            .toast: toastOpacity,
            .wings: wingsOpacity,
            .shadow: target.hasBody ? 1 : 0
        ]
        let t = Self.duration
        for (field, value) in targets {
            guard let start = springs[field]?.value else { continue }
            let delay: Double
            if field == .shadow {
                // In with the drop, out at once: no shadow is left around the body at
                // the end of a close.
                delay = value > start ? Self.growDropDelay * t : 0
            } else if field.isFade {
                // Fades out start at once; fades in wait for the shape.
                delay = value > start ? Self.growContentDelay * t : 0
            } else if !growing {
                // Closing: the whole shape moves as one, once the content has mostly faded.
                delay = fadingOut ? Self.shrinkDelay * t : 0
                landing.insert(field)
            } else if field.isVertical {
                delay = reversing && height > Double(Self.lip) ? 0 : Self.growDropDelay * t
            } else {
                delay = 0
            }
            goals[field] = value
            floors[field] = nil
            ceilings[field] = nil
            if field == .neck {
                floors[field] = min(start, value)
                ceilings[field] = max(start, value)
            } else if !growing && !field.isFade && field != .shadow {
                if value < start { floors[field] = value } else if value > start { ceilings[field] = value }
            }
            if delay <= 0 {
                pending[field] = nil
                activate(field)
            } else {
                pending[field] = (value, now + delay)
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
        set(.shadow, target.hasBody ? 1 : 0)
        syncGoals()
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
                pending[field] = nil
                goals[field] = entry.target
                activate(field)
            }
        }
        time = max(time, now)
        rebuildFrame()
        return frame
    }

    /// Integrates up to `now` with no stall handling: for a motion that Core Animation
    /// played while nobody stepped this animator, so it reaches the frame on screen.
    /// A gap longer than any motion means it has ended: the springs rest at their
    /// targets.
    public mutating func catchUp(to now: Double) {
        guard now > time else { return }
        if now - time > 3 {
            pending.removeAll()
            landing.removeAll()
            for field in Field.allCases {
                guard var spring = springs[field] else { continue }
                // The goal, not the spring's target: a landing spring aims past it.
                let goal = goals[field] ?? spring.target
                spring.value = goal
                spring.target = goal
                spring.velocity = 0
                springs[field] = spring
            }
            time = now
            rebuildFrame()
            return
        }
        while time < now {
            step(to: min(time + Self.maxStep / 2, now))
        }
    }

    /// The motion from `now` until it settles, sampled every `interval` seconds on a
    /// copy (this animator is unchanged): the first frame is the frame at `now`, the
    /// last the resting one. `limit` caps a motion that never settles.
    public func trajectory(from now: Double, interval: Double, limit: Double = 3) -> SilhouetteTrajectory {
        var copy = self
        var rest = self
        rest.catchUp(to: now + 3600)
        let resting = rest.frame
        var frames = [copy.step(to: now)]
        var i = 0
        // The springs take a while to settle to a hundredth of a point; once every part
        // is within a quarter point (half a pixel at 2x) of where it rests, the last
        // frame is the resting one.
        while copy.isAnimating, Double(i) * interval < limit, !copy.frame.isClose(to: resting) {
            i += 1
            frames.append(copy.step(to: now + Double(i) * interval))
        }
        if frames.last != resting { frames.append(resting) }
        return SilhouetteTrajectory(start: now, interval: interval, frames: frames)
    }

    // MARK: - Private

    private mutating func set(_ field: Field, _ value: Double) {
        springs[field]?.value = value
        springs[field]?.target = value
        springs[field]?.velocity = 0
    }

    private mutating func syncGoals() {
        for field in Field.allCases { goals[field] = springs[field]?.target }
    }

    /// Points a field's spring at its goal; a landing field aims past it (and
    /// `advance` stops it on the goal).
    private mutating func activate(_ field: Field) {
        guard var spring = springs[field], let goal = goals[field] else { return }
        let travel = goal - spring.value
        if landing.contains(field), abs(travel) > 0.01 {
            spring.target = goal + Self.shrinkLanding * travel
        } else {
            landing.remove(field)
            spring.target = goal
        }
        springs[field] = spring
    }

    /// Opening staging (the lip leads, the drop follows) or one spring for the whole
    /// shape while closing.
    private mutating func configureSprings(growing: Bool) {
        for field in Field.geometry {
            let response: Double, damping: Double
            if !growing {
                let isHeight = field == .lip || field.isVertical
                (response, damping) = (isHeight ? Self.shrinkResponse : Self.shrinkWidthResponse, 1)
            } else if field == .lip {
                (response, damping) = (Self.lipResponse, 1)
            } else if field.isVertical {
                (response, damping) = (Self.geometryResponse, Self.geometryDamping)
            } else {
                (response, damping) = (Self.geometryResponse, Self.widthDamping)
            }
            springs[field]?.response = response
            springs[field]?.damping = damping
        }
    }

    /// Starts or ends the coupling of the body's step to its depth (see `coupling`).
    /// A close into a shape with no body couples them from the frame on screen; any
    /// other transition hands the drawn width, and its speed, back to the body spring.
    private mutating func coupleSides(growing: Bool, target: SilhouetteParams) {
        let now = frame.params
        let depth = Double(now.height - now.bodyTop)
        if let coupling {
            let heightSpeed = (springs[.lip]?.velocity ?? 0) + (springs[.drop]?.velocity ?? 0)
            let following = depth > 0 && depth < coupling.depth && coupling.depth > 0
            let stepSpeed = following ? coupling.step / coupling.depth * heightSpeed : 0
            let neckSpeed = springs[.neck]?.velocity ?? 0
            springs[.body]?.value = Double(now.bodyWidth)
            springs[.body]?.velocity = neckSpeed + 2 * stepSpeed
            self.coupling = nil
        }
        if !growing && !target.hasBody && now.hasBody && depth > 0.5 {
            coupling = (Double(max((now.bodyWidth - now.neckWidth) / 2, 0)), depth)
        }
    }

    /// Closing: the lip's value, speed and aim move into the drop, so the height is
    /// one value on one spring.
    private mutating func mergeHeight() {
        defer { merged = true }
        guard !merged, var lip = springs[.lip], var drop = springs[.drop] else { return }
        drop.value += lip.value
        drop.velocity += lip.velocity
        drop.target += lip.target
        lip.value = 0
        lip.velocity = 0
        lip.target = 0
        springs[.lip] = lip
        springs[.drop] = drop
    }

    /// Opening after a close: up to `lip` points of the height are the lip again. The
    /// height and its speed carry over; each part holds still until its stage starts.
    private mutating func splitHeight() {
        defer { merged = false }
        guard merged, var lip = springs[.lip], var drop = springs[.drop] else { return }
        let height = max(lip.value + drop.value, 0)
        let speed = lip.velocity + drop.velocity
        if height <= Double(Self.lip) {
            (lip.value, lip.velocity) = (height, speed)
            (drop.value, drop.velocity) = (0, 0)
        } else {
            (lip.value, lip.velocity) = (Double(Self.lip), 0)
            (drop.value, drop.velocity) = (height - Double(Self.lip), speed)
        }
        lip.target = lip.value
        drop.target = drop.value
        springs[.lip] = lip
        springs[.drop] = drop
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
            // A landing spring stops on its goal as it reaches it.
            if landing.contains(field), pending[field] == nil, let goal = goals[field],
               (spring.target - goal) * (spring.value - goal) >= 0 {
                spring.value = goal
                spring.velocity = 0
                spring.target = goal
                landing.remove(field)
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
        if let coupling {
            let depth = Double(params.height - params.bodyTop)
            let share = coupling.depth > 0 ? min(max(depth / coupling.depth, 0), 1) : 0
            params.bodyWidth = params.neckWidth + CGFloat(2 * coupling.step * share)
        }
        params.fillet = CGFloat(max(v(.fillet), 0))
        params.shoulder = CGFloat(max(v(.shoulder), 0))
        params.bottom = CGFloat(max(v(.bottom), 0))
        params.floating?.x = CGFloat(v(.holdX))
        params.floating?.y = CGFloat(v(.holdY))
        frame = SilhouetteFrame(
            params: params,
            contentOpacity: min(max(v(.content), 0), 1),
            toastOpacity: min(max(v(.toast), 0), 1),
            wingsOpacity: min(max(v(.wings), 0), 1),
            shadowOpacity: min(max(v(.shadow), 0), 1)
        )
    }
}
