import CoreGraphics
import XCTest
@testable import LCCCore

final class SilhouetteAnimatorTests: XCTestCase {
    private let g = SilhouetteTargets.Geometry(notchWidth: 179, notchHeight: 32, menuBarHeight: 33, wing: 52, flare: 6)
    private var collapsed: SilhouetteParams { SilhouetteTargets.collapsed(g) }
    private var expanded: SilhouetteParams { SilhouetteTargets.expanded(g, width: 352, contentHeight: 480) }

    /// Frames at 60fps from `start` for `count` frames.
    private func frames(_ animator: inout SilhouetteAnimator, from start: Double, count: Int) -> [SilhouetteFrame] {
        (1...count).map { animator.step(to: start + Double($0) / 60) }
    }

    private func open(_ animator: inout SilhouetteAnimator, at now: Double) {
        animator.transition(to: expanded, contentOpacity: 1, toastOpacity: 0, wingsOpacity: 1, growing: true, now: now)
    }

    func testOpeningIsStagedAndVisiblyGrows() {
        var animator = SilhouetteAnimator(resting: collapsed)
        open(&animator, at: 0)
        let frames = frames(&animator, from: 0, count: 60)

        // Visible width: the body once it shows below the strip, else the strip.
        func visibleWidth(_ f: SilhouetteFrame) -> CGFloat { f.params.hasBody ? f.params.bodyWidth : f.params.stripWidth }
        let intermediateWidths = frames.filter { abs(visibleWidth($0) - 352) > 0.5 && abs(visibleWidth($0) - 283) > 0.5 }
        XCTAssertGreaterThanOrEqual(intermediateWidths.count, 15, "width moves for at least 15 frames")
        let intermediateHeights = frames.filter { abs($0.params.height - 521) > 0.5 && abs($0.params.height - 32) > 0.5 }
        XCTAssertGreaterThanOrEqual(intermediateHeights.count, 10, "height moves for at least 10 frames")

        // The body shows (below the menu bar) by the third frame, so the widening is visible,
        // and it starts close to the strip's width.
        XCTAssertTrue(frames[2].params.hasBody)
        XCTAssertLessThan(frames[2].params.bodyWidth, 283 + 20)
        // Width leads: at 40% of the duration it is two thirds done; the drop has barely started.
        let at40 = frames[Int(0.4 * 0.4 * 60) - 1]
        XCTAssertGreaterThan((at40.params.bodyWidth - 283) / (352 - 283), 0.65)
        // The sides never pass their target: the width only grows.
        let widths = frames.map(\.params.bodyWidth)
        XCTAssertEqual(zip(widths, widths.dropFirst()).filter { $1 < $0 - 0.001 }.count, 0)
        XCTAssertLessThanOrEqual(widths.max() ?? 0, 352.001)
        XCTAssertLessThan((at40.params.height - 32) / (521 - 32), 0.5)
        // Content waits until 60% of the duration.
        XCTAssertEqual(frames[Int(0.6 * 0.4 * 60) - 2].contentOpacity, 0, accuracy: 0.001)
        XCTAssertGreaterThan(frames[Int(0.4 * 60) + 6].contentOpacity, 0.95)
        // It is a spring: the drop overshoots a little before settling.
        XCTAssertGreaterThan(frames.map(\.params.height).max() ?? 0, 521.5)
        XCTAssertEqual(frames.last?.params.height ?? 0, 521, accuracy: 0.5)
    }

    func testNoFrameShowsFinalGeometryAtPartialOpacity() {
        var animator = SilhouetteAnimator(resting: collapsed)
        open(&animator, at: 0)
        for frame in frames(&animator, from: 0, count: 90) {
            let geometryFinal = abs(frame.params.height - 521) < 0.5 && abs(frame.params.bodyWidth - 352) < 0.5
            if geometryFinal {
                XCTAssertGreaterThan(frame.contentOpacity, 0.99)
            }
        }
    }

    func testClosingRunsInReverseAndNeverShrinksBelowTheStrip() {
        var animator = SilhouetteAnimator(resting: collapsed)
        open(&animator, at: 0)
        _ = frames(&animator, from: 0, count: 90)
        animator.transition(to: collapsed, contentOpacity: 0, toastOpacity: 0, wingsOpacity: 1, growing: false, now: 1.5)
        let closing = frames(&animator, from: 1.5, count: 60)
        // Content fades first, the drop follows, and the width starts last.
        XCTAssertLessThan(closing[9].contentOpacity, 0.05)
        XCTAssertEqual(closing[0].params.height, 521, accuracy: 0.5)
        XCTAssertLessThan(closing[3].params.height, 515, "the drop starts within a few frames")
        XCTAssertEqual(closing[3].params.bodyWidth, 352, accuracy: 0.5, "width waits for the drop")
        // The width finishes last: when the drop is down to the lip the body is still
        // narrowing, and the narrowing shows below the menu bar for at least 15 frames.
        let lipReached = closing.firstIndex { $0.params.height <= 32 + SilhouetteAnimator.lip + 0.5 } ?? 0
        XCTAssertGreaterThan(closing[lipReached].params.bodyWidth - closing[lipReached].params.stripWidth, 5)
        func visibleWidth(_ f: SilhouetteFrame) -> CGFloat {
            f.params.height - f.params.bodyTop >= 1 ? max(f.params.bodyWidth, f.params.stripWidth) : f.params.stripWidth
        }
        let narrowing = closing.filter { abs(visibleWidth($0) - 352) > 0.5 && abs(visibleWidth($0) - 283) > 0.5 }
        XCTAssertGreaterThanOrEqual(narrowing.count, 15, "width moves for at least 15 frames")
        let shortening = closing.filter { abs($0.params.height - 521) > 0.5 && abs($0.params.height - 32) > 0.5 }
        XCTAssertGreaterThanOrEqual(shortening.count, 10, "height moves for at least 10 frames")
        // Within 2% of the way back (visible outline and content) by 420ms.
        for frame in closing.dropFirst(Int(0.42 * 60)) {
            XCTAssertLessThan(frame.params.height - 32, 0.02 * (521 - 32))
            XCTAssertLessThan(visibleWidth(frame) - 283, 0.02 * (352 - 283))
            XCTAssertLessThan(frame.contentOpacity, 0.02)
        }
        for frame in closing {
            XCTAssertGreaterThanOrEqual(frame.params.height, 32 - 0.001)
            XCTAssertGreaterThanOrEqual(frame.params.stripWidth, 283 - 0.001)
            XCTAssertEqual(frame.wingsOpacity, 1, "counters stay readable in every frame")
        }
        XCTAssertEqual(closing.last?.params, collapsed)
        XCTAssertFalse(animator.isAnimating)
        // No thin, wide sliver: a body less than 4pt tall is at most 12pt wider than the strip.
        for frame in closing where frame.params.hasBody && frame.params.height - frame.params.bodyTop < 4 {
            XCTAssertLessThan(frame.params.bodyWidth - frame.params.stripWidth, 12, "sliver at height \(frame.params.height)")
        }
    }

    func testToastRetractsTheWingsAndComesBack() {
        var animator = SilhouetteAnimator(resting: collapsed)
        let toast = SilhouetteTargets.toast(g, contentSize: CGSize(width: 260, height: 40))
        animator.transition(to: toast, contentOpacity: 0, toastOpacity: 1, wingsOpacity: 0, growing: true, now: 0)
        let showing = frames(&animator, from: 0, count: 60)
        XCTAssertLessThan(showing[8].wingsOpacity, 0.1, "counters fade out before the neck narrows past them")
        XCTAssertEqual(showing.last?.params.neckWidth ?? 0, 183, accuracy: 0.5)
        XCTAssertEqual(showing.last?.toastOpacity ?? 0, 1, accuracy: 0.01)
        for frame in showing {
            XCTAssertLessThanOrEqual(frame.params.neckWidth, 271 + 0.001, "the neck never widens into the menu bar")
        }
        animator.transition(to: collapsed, contentOpacity: 0, toastOpacity: 0, wingsOpacity: 1, growing: false, now: 2)
        let hiding = frames(&animator, from: 2, count: 60)
        XCTAssertEqual(hiding.last?.params, collapsed)
        XCTAssertEqual(hiding.last?.wingsOpacity ?? 0, 1, accuracy: 0.01)
    }

    func testInterruptingKeepsMotionContinuous() {
        var animator = SilhouetteAnimator(resting: collapsed)
        open(&animator, at: 0)
        let before = frames(&animator, from: 0, count: 12)
        animator.transition(to: collapsed, contentOpacity: 0, toastOpacity: 0, wingsOpacity: 1, growing: false, now: 12.0 / 60)
        let after = animator.step(to: 13.0 / 60)
        // The step after the change continues the motion before it (no jump, no reversal).
        let stepBefore = before[11].params.height - before[10].params.height
        let stepAfter = after.params.height - before[11].params.height
        XCTAssertLessThan(abs(stepAfter - stepBefore), 30, "no jump when the pointer leaves mid-open")
        XCTAssertGreaterThan(stepAfter, 0)
    }

    /// Real clocks start far from zero (CACurrentMediaTime is seconds since boot).
    /// The first transition must start at once, not integrate from time 0.
    func testFirstTransitionOnARealClockIsImmediate() {
        var animator = SilhouetteAnimator(resting: collapsed)
        let boot = 34_922.588
        let started = Date()
        open(&animator, at: boot)
        let first = animator.step(to: boot + 1.0 / 60)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.05)
        XCTAssertLessThan(first.params.height, 60, "the first frame is the start of the motion")
        let frames = frames(&animator, from: boot, count: 60)
        XCTAssertEqual(frames.last?.params.height ?? 0, 521, accuracy: 0.5)
    }

    func testStallSkipsAheadInsteadOfIntegratingTheGap() {
        var animator = SilhouetteAnimator(resting: collapsed)
        open(&animator, at: 100)
        _ = animator.step(to: 100.05)
        let started = Date()
        let after = animator.step(to: 5_000)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.05)
        XCTAssertGreaterThan(after.params.height, 32)
    }

    // MARK: - Trajectories (played by Core Animation)

    func testTrajectoryIsTheSameMotionAsSteppingFrameByFrame() {
        var animator = SilhouetteAnimator(resting: collapsed)
        open(&animator, at: 0)
        let trajectory = animator.trajectory(from: 0, interval: 1.0 / 60)
        var stepped = animator
        for (i, frame) in trajectory.frames.dropLast().enumerated() {
            XCTAssertEqual(frame, stepped.step(to: Double(i) / 60), "frame \(i)")
        }
        XCTAssertEqual(trajectory.frames.first?.params.height ?? 0, 32, accuracy: 0.001, "starts where the notch is")
        XCTAssertEqual(trajectory.frames.last?.params, expanded, "ends exactly at rest")
        XCTAssertEqual(trajectory.frames.last?.contentOpacity ?? 0, 1, accuracy: 0.001)
        XCTAssertEqual(trajectory.duration, Double(trajectory.frames.count - 1) / 60, accuracy: 1e-9)
        // The sub-pixel tail of the springs is left out: the frame before the last is
        // already within a quarter point of rest, and the motion is done in well under
        // the second the springs take to settle to a hundredth of a point.
        let beforeLast = trajectory.frames[trajectory.frames.count - 2]
        XCTAssertEqual(beforeLast.params.height, expanded.height, accuracy: 0.25)
        XCTAssertLessThan(trajectory.duration, 0.75)
        XCTAssertGreaterThan(trajectory.duration, 0.4, "the bounce is kept")
        // Sampling works on a copy.
        XCTAssertTrue(animator.isAnimating)
        XCTAssertEqual(animator.frame.params.height, 32, accuracy: 0.001)
    }

    func testTrajectoryAfterAnInterruptionStartsWhereTheMotionIs() {
        var animator = SilhouetteAnimator(resting: collapsed)
        open(&animator, at: 0)
        let opening = animator.trajectory(from: 0, interval: 1.0 / 60)
        // The pointer leaves 12 frames in: the close starts from the frame on screen.
        // Nobody stepped the animator while Core Animation played the opening, so it
        // catches up first.
        animator.catchUp(to: 12.0 / 60)
        animator.transition(to: collapsed, contentOpacity: 0, toastOpacity: 0, wingsOpacity: 1, growing: false, now: 12.0 / 60)
        let closing = animator.trajectory(from: 12.0 / 60, interval: 1.0 / 60)
        XCTAssertEqual(closing.frames[0].params.height, opening.frames[12].params.height, accuracy: 0.01)
        XCTAssertEqual(closing.frames[0].params.bodyWidth, opening.frames[12].params.bodyWidth, accuracy: 0.01)
        XCTAssertEqual(closing.frames.last?.params, collapsed)
    }

    func testCatchingUpAfterTheMotionEndedRestsAtTheTarget() {
        var animator = SilhouetteAnimator(resting: collapsed)
        open(&animator, at: 0)
        let started = Date()
        animator.catchUp(to: 3_600)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.05, "an hour-long gap is not integrated")
        XCTAssertFalse(animator.isAnimating)
        XCTAssertEqual(animator.frame.params, expanded)
        XCTAssertEqual(animator.frame.contentOpacity, 1, accuracy: 0.001)
    }

    /// Depth of the body below the menu bar, in points.
    private func depth(_ frame: SilhouetteFrame) -> CGFloat {
        max(frame.params.height - frame.params.bodyTop, 0)
    }

    /// The end of a close used to leave a sliver of body a few points deep, at full
    /// contrast and with its shadow, as a hard line under the menu bar for several
    /// frames. Now the shadow is gone before the body is shallow, and the body fades
    /// over its last points of depth.
    func testClosingEndsWithoutAHardLineUnderTheMenuBar() {
        var animator = SilhouetteAnimator(resting: expanded)
        animator.reset(to: expanded, contentOpacity: 1, toastOpacity: 0, wingsOpacity: 1)
        animator.transition(to: collapsed, contentOpacity: 0, toastOpacity: 0, wingsOpacity: 1, growing: false, now: 0)
        let closing = animator.trajectory(from: 0, interval: 1.0 / 60).frames
        let lipped = closing.filter { depth($0) > 0 && depth($0) <= SilhouetteAnimator.lip + 0.5 }
        XCTAssertGreaterThan(lipped.count, 4, "the lip trails, so the body is shallow for a while")
        for frame in lipped {
            XCTAssertLessThan(frame.shadowStrength, 0.02, "no shadow around the lip (depth \(depth(frame)))")
            XCTAssertLessThanOrEqual(frame.bodyOpacity, 0.51, "the lip is at most half opaque")
        }
        for frame in closing where depth(frame) > 0 && depth(frame) <= 5 {
            XCTAssertLessThan(frame.bodyOpacity, 0.05, "a sliver \(depth(frame))pt deep is nearly transparent")
        }
        XCTAssertEqual(closing.last?.bodyOpacity ?? 1, 0, accuracy: 0.001)
        XCTAssertEqual(closing.last?.shadowStrength ?? 1, 0, accuracy: 0.001)
    }

    /// The shadow changes a little in every frame, never all at once, in both directions.
    func testShadowFadesWithoutJumps() {
        var animator = SilhouetteAnimator(resting: collapsed)
        open(&animator, at: 0)
        let opening = animator.trajectory(from: 0, interval: 1.0 / 60).frames
        animator.catchUp(to: 2)
        animator.transition(to: collapsed, contentOpacity: 0, toastOpacity: 0, wingsOpacity: 1, growing: false, now: 2)
        let closing = animator.trajectory(from: 2, interval: 1.0 / 60).frames
        for (name, frames) in [("open", opening), ("close", closing)] {
            let shadow = frames.map(\.shadowStrength)
            let steps = zip(shadow, shadow.dropFirst()).map { abs($1 - $0) }
            XCTAssertLessThan(steps.max() ?? 1, 0.2, "\(name): largest change in one frame")
            XCTAssertGreaterThanOrEqual(shadow.filter { $0 > 0.05 && $0 < 0.95 }.count, 5, "\(name): fades over several frames")
        }
        let opened = opening.map(\.shadowStrength), closed = closing.map(\.shadowStrength)
        XCTAssertEqual(zip(opened, opened.dropFirst()).filter { $1 < $0 - 0.001 }.count, 0, "only grows while opening")
        XCTAssertEqual(zip(closed, closed.dropFirst()).filter { $1 > $0 + 0.001 }.count, 0, "only fades while closing")
        XCTAssertEqual(opened.last ?? 0, 1, accuracy: 0.001)
    }

    /// The reverse at the start of an opening: the body fades in as it drops out of the
    /// menu bar, and is opaque once it is deeper than the fade depth.
    func testOpeningFadesTheBodyInAsItAppears() {
        var animator = SilhouetteAnimator(resting: collapsed)
        open(&animator, at: 0)
        let opening = animator.trajectory(from: 0, interval: 1.0 / 60).frames
        for frame in opening where depth(frame) > 0 && depth(frame) <= 5 {
            XCTAssertLessThan(frame.bodyOpacity, 0.05)
        }
        for frame in opening where depth(frame) >= SilhouetteAnimator.bodyFadeDepth {
            XCTAssertEqual(frame.bodyOpacity, 1, accuracy: 0.001)
        }
        let bodies = opening.map(\.bodyOpacity)
        XCTAssertEqual(zip(bodies, bodies.dropFirst()).filter { $1 < $0 - 0.001 }.count, 0, "never fades back while opening")
    }

    func testTrajectoryFrameAtATimeRestsOnItsLastFrame() {
        var animator = SilhouetteAnimator(resting: collapsed)
        open(&animator, at: 10)
        let opening = animator.trajectory(from: 10, interval: 1.0 / 60)
        XCTAssertEqual(opening.frame(at: 9)?.params, opening.frames[0].params, "before the start: the first frame")
        XCTAssertEqual(opening.frame(at: 10 + 6.5 / 60)?.params, opening.frames[6].params)
        XCTAssertEqual(opening.frame(at: opening.end + 30)?.params, expanded, "after the end: the shape rests on the last frame")
        XCTAssertNil(SilhouetteTrajectory(start: 0, interval: 1.0 / 60, frames: []).frame(at: 1))
    }

    /// Reduce Motion turned on after a spring motion ended: the fade starts from the
    /// shape on screen (the spring's last frame), not from where the animator was left
    /// when the spring was sampled. Before this was fixed the panel opened in one frame.
    func testReduceMotionAfterASpringMotionFadesFromTheShapeOnScreen() {
        var animator = SilhouetteAnimator(resting: collapsed)
        open(&animator, at: 0)
        _ = animator.trajectory(from: 0, interval: 1.0 / 60)
        animator.catchUp(to: 2)
        animator.transition(to: collapsed, contentOpacity: 0, toastOpacity: 0, wingsOpacity: 1, growing: false, now: 2)
        let closing = animator.trajectory(from: 2, interval: 1.0 / 60)
        // Nobody steps the animator while the close plays; 3 s later Reduce Motion opens.
        let onScreen = closing.frame(at: 5) ?? animator.frame
        XCTAssertEqual(onScreen.params, collapsed)
        let fade = SilhouetteTrajectory.crossfade(from: onScreen, to: SilhouetteFrame(params: expanded, contentOpacity: 1), start: 5, interval: 1.0 / 60)
        XCTAssertGreaterThanOrEqual(fade.frames.count, 8, "a fade, not a jump")
        XCTAssertEqual(fade.frames.dropFirst().first?.bodyOpacity ?? 1, 0, accuracy: 0.001)
    }

    func testReduceMotionOpensInPlaceAndFadesIn() {
        let from = SilhouetteFrame(params: collapsed)
        let to = SilhouetteFrame(params: expanded, contentOpacity: 1)
        let fade = SilhouetteTrajectory.crossfade(from: from, to: to, start: 0, interval: 1.0 / 60)
        XCTAssertLessThanOrEqual(fade.duration, 0.15 + 1.0 / 60)
        for frame in fade.frames.dropFirst() {
            XCTAssertEqual(frame.params, expanded, "the shape does not move: it is shown at once")
        }
        let bodies = fade.frames.dropFirst().map(\.bodyOpacity)
        XCTAssertEqual(bodies.first ?? 1, 0, accuracy: 0.001)
        XCTAssertEqual(bodies.last ?? 0, 1, accuracy: 0.001)
        XCTAssertEqual(zip(bodies, bodies.dropFirst()).filter { $1 < $0 }.count, 0, "fades in steadily")
        XCTAssertEqual(fade.frames.last?.contentOpacity ?? 0, 1, accuracy: 0.001)
    }

    func testReduceMotionClosesByFadingOutBeforeTheShapeChanges() {
        let from = SilhouetteFrame(params: expanded, contentOpacity: 1)
        let to = SilhouetteFrame(params: collapsed)
        let fade = SilhouetteTrajectory.crossfade(from: from, to: to, start: 0, interval: 1.0 / 60)
        XCTAssertLessThanOrEqual(fade.duration, 0.15 + 1.0 / 60)
        let switchAt = fade.frames.firstIndex { $0.params == collapsed } ?? 0
        XCTAssertGreaterThan(switchAt, 1)
        for frame in fade.frames[..<switchAt] {
            XCTAssertEqual(frame.params, expanded)
        }
        XCTAssertEqual(fade.frames[switchAt - 1].contentOpacity, 0, accuracy: 0.001, "content is gone before the shape changes")
        XCTAssertEqual(fade.frames[switchAt - 1].bodyOpacity, 0, accuracy: 0.001, "and so is the body")
        for frame in fade.frames { XCTAssertEqual(frame.wingsOpacity, 1, "counters stay readable") }
        XCTAssertEqual(fade.frames.last, SilhouetteFrame(params: collapsed))
    }

    func testReduceMotionToastFadesTheCountersBeforeTheNeckNarrows() {
        let toast = SilhouetteTargets.toast(g, contentSize: CGSize(width: 260, height: 40))
        let fade = SilhouetteTrajectory.crossfade(
            from: SilhouetteFrame(params: collapsed),
            to: SilhouetteFrame(params: toast, toastOpacity: 1, wingsOpacity: 0),
            start: 0, interval: 1.0 / 60
        )
        let switchAt = fade.frames.firstIndex { $0.params == toast } ?? 0
        XCTAssertEqual(fade.frames[switchAt - 1].wingsOpacity, 0, accuracy: 0.001)
        XCTAssertEqual(fade.frames.last?.toastOpacity ?? 0, 1, accuracy: 0.001)
        XCTAssertLessThanOrEqual(fade.duration, 0.15 + 1.0 / 60)
    }

    func testSpringMatchesSwiftUIParameters() {
        var spring = SpringValue(value: 0, response: 0.38, damping: 0.75)
        spring.target = 1
        spring.step(0.16)
        // Closed form for the step response at 160ms.
        let omega = 2 * Double.pi / 0.38, zeta = 0.75
        let wd = omega * sqrt(1 - zeta * zeta)
        let expected = 1 - exp(-zeta * omega * 0.16) * (cos(wd * 0.16) + zeta / sqrt(1 - zeta * zeta) * sin(wd * 0.16))
        XCTAssertEqual(spring.value, expected, accuracy: 0.01)
    }
}
