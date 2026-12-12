import CoreGraphics
import XCTest
@testable import LCCCore

final class SilhouetteParamsTests: XCTestCase {
    /// MacBook Air 13"/Pro 14": notch 179 x 32, menu bar 33pt, 52pt wings, 6pt flares.
    private let g = SilhouetteTargets.Geometry(notchWidth: 179, notchHeight: 32, menuBarHeight: 33, wing: 52, flare: 6)
    private let window: CGFloat = 408

    func testCollapsedIsTheStripWithRoundBottomCorners() {
        let p = SilhouetteTargets.collapsed(g)
        XCTAssertEqual(p.stripWidth, 283)
        XCTAssertFalse(p.hasBody)
        let path = p.path(windowWidth: window)
        let box = path.boundingBoxOfPath
        XCTAssertEqual(box.width, 283, accuracy: 0.01)
        XCTAssertEqual(box.midX, window / 2, accuracy: 0.01)
        XCTAssertEqual(box.height, 32, accuracy: 0.01)
        let left = (window - 283) / 2
        XCTAssertTrue(path.contains(CGPoint(x: left + 8, y: 16)))
        XCTAssertFalse(path.contains(CGPoint(x: left + 7, y: 31.5)), "round bottom corner")
    }

    func testExpandedBodyStaysBelowTheMenuBar() {
        let p = SilhouetteTargets.expanded(g, width: 352, contentHeight: 480)
        XCTAssertTrue(p.hasBody)
        let path = p.path(windowWidth: window)
        let bodyLeft = (window - 352) / 2
        let stripLeft = (window - 283) / 2
        XCTAssertFalse(path.contains(CGPoint(x: stripLeft - 1, y: 20)), "menu bar beside the strip stays clear")
        XCTAssertFalse(path.contains(CGPoint(x: bodyLeft + 3, y: 33)), "nothing at the menu bar's bottom edge")
        XCTAssertTrue(path.contains(CGPoint(x: bodyLeft + 3, y: 200)))
        XCTAssertEqual(path.boundingBoxOfPath.height, 41 + 480, accuracy: 0.01)
    }

    func testToastNeckIsJustWiderThanTheNotch() {
        let p = SilhouetteTargets.toast(g, contentSize: CGSize(width: 260, height: 44))
        XCTAssertEqual(p.neckWidth, 183)
        XCTAssertEqual(p.bodyWidth, 260)
        let path = p.path(windowWidth: window)
        let notchLeft = (window - 179) / 2
        XCTAssertFalse(path.contains(CGPoint(x: notchLeft - 10, y: 20)), "no wings beside the notch during a toast")
        XCTAssertTrue(path.contains(CGPoint(x: window / 2 - 120, y: 60)))
        // A tiny message still gets a body wide enough for its curves.
        XCTAssertEqual(SilhouetteTargets.toast(g, contentSize: CGSize(width: 50, height: 30)).bodyWidth, 183 + 44)
    }

    /// Every step between two shapes must change the outline only a little:
    /// sample the area at many intermediate frames and require small steps.
    func testOutlineChangesContinuouslyThroughTheBodyThreshold() {
        let from = SilhouetteTargets.collapsed(g)
        let to = SilhouetteTargets.expanded(g, width: 352, contentHeight: 480)
        var previous = area(from)
        for step in 1...200 {
            let t = CGFloat(step) / 200
            var p = from
            p.bodyWidth = from.bodyWidth + (to.bodyWidth - from.bodyWidth) * min(t * 3, 1)
            p.height = from.height + (to.height - from.height) * t
            p.fillet = to.fillet * min(t * 3, 1)
            p.shoulder = to.shoulder * min(t * 3, 1)
            let current = area(p)
            // Height moves 2.4pt and width 1pt per step; with grid noise a step stays
            // under an 8pt band of the body. A pop (say 20pt at full width) would not.
            XCTAssertLessThan(abs(current - previous), 352 * 8, "step \(step)")
            previous = current
        }
    }

    /// Opening: a body with shoulders is about to grow out of the strip, so the strip's
    /// corners square off by the time it reaches the body's top.
    func testStripCornersSquareOffWhereABodyWithShouldersAppears() {
        var p = SilhouetteTargets.collapsed(g)
        XCTAssertEqual(p.layout(windowWidth: window).metrics.bottom, 12, accuracy: 0.001)
        p.bodyWidth = 300
        p.height = (32 + 41) / 2
        XCTAssertEqual(p.layout(windowWidth: window).metrics.bottom, 6, accuracy: 0.001)
        p.height = 41
        XCTAssertEqual(p.layout(windowWidth: window).metrics.bottom, 0, accuracy: 0.001)
    }

    /// Closing: the body is already as narrow as the neck, so the strip keeps its round
    /// corners all the way back into the notch (no square bar under the menu bar).
    func testStripWithNoBodyToMeetKeepsRoundCorners() {
        var p = SilhouetteTargets.collapsed(g)
        XCTAssertEqual(p.bodyWidth, p.neckWidth, "the resting body is the neck")
        for height in stride(from: CGFloat(32), through: 60, by: 1) {
            p.height = height
            let (rect, metrics) = p.layout(windowWidth: window)
            let corner = NotchSilhouette.clamped(metrics, in: rect.size).bottom
            XCTAssertEqual(corner, 12, accuracy: 0.001, "round corners at height \(height)")
        }
    }

    /// A body barely wider than the neck and shallower than its corners lets the
    /// corners start above its top; a step of half a point or more stays below the
    /// menu bar (33pt).
    func testShallowNarrowBodyKeepsRoundCornersAndItsStepBelowTheMenuBar() {
        var p = SilhouetteTargets.collapsed(g)
        p.height = 45
        p.bodyWidth = p.neckWidth + 0.2
        var (rect, metrics) = p.layout(windowWidth: window)
        var clamped = NotchSilhouette.clamped(metrics, in: rect.size)
        XCTAssertGreaterThan(clamped.bottom, 11, "round, not limited to the 4pt depth")
        p.bodyWidth = p.neckWidth + 2
        (rect, metrics) = p.layout(windowWidth: window)
        clamped = NotchSilhouette.clamped(metrics, in: rect.size)
        XCTAssertGreaterThanOrEqual(clamped.neckDepth, 33, "a visible step stays below the menu bar")
        XCTAssertGreaterThan(clamped.bottom, 8)
        // A body with full shoulders is drawn as before: the step at the body's top.
        p.bodyWidth = 352
        XCTAssertEqual(p.layout(windowWidth: window).metrics.neckDepth, 41, accuracy: 0.001)
    }

    func testHitRectsUseScreenCoordinates() {
        let frame = CGRect(x: 531.5, y: 376, width: window, height: 580)
        let rects = SilhouetteTargets.expanded(g, width: 352, contentHeight: 480).hitRects(windowFrame: frame)
        XCTAssertEqual(rects.count, 2)
        XCTAssertEqual(rects[0].midX, frame.midX, accuracy: 0.01)
        XCTAssertEqual(rects[0].maxY, frame.maxY, accuracy: 0.01)
        XCTAssertEqual(rects[1].width, 352, accuracy: 0.01)
        XCTAssertEqual(rects[1].minY, frame.maxY - 521, accuracy: 0.01)
    }

    /// Filled area by sampling a 2pt grid.
    private func area(_ p: SilhouetteParams) -> CGFloat {
        let path = p.path(windowWidth: window)
        let box = path.boundingBoxOfPath
        var count = 0
        var y = box.minY + 1
        while y < box.maxY {
            var x = box.minX + 1
            while x < box.maxX {
                if path.contains(CGPoint(x: x, y: y)) { count += 1 }
                x += 2
            }
            y += 2
        }
        return CGFloat(count) * 4
    }
}
