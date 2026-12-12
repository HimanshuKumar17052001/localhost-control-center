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
