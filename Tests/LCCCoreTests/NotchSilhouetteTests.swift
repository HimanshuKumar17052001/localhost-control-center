import CoreGraphics
import XCTest
@testable import LCCCore

final class NotchSilhouetteTests: XCTestCase {
    /// MacBook Pro 14": notch 179 x 32, menu bar 33pt, 52pt wings.
    private let style = NotchSilhouette.Style(
        stripWidth: 283, expandedWidth: 352, neckDepth: 41, flare: 6, fillet: 10, shoulder: 14,
        collapsedBottom: 12, expandedBottom: 16
    )

    func testOpenPanelOnlyCoversTheStripInsideTheMenuBar() {
        let rect = CGRect(x: 0, y: 0, width: 352, height: 300)
        let path = NotchSilhouette.path(in: rect, style: style)
        let stripLeft = (352 - 283) / 2.0
        XCTAssertTrue(path.contains(CGPoint(x: 176, y: 10)))
        XCTAssertTrue(path.contains(CGPoint(x: stripLeft + 7, y: 20)), "the neck is as wide as the strip")
        XCTAssertFalse(path.contains(CGPoint(x: stripLeft - 2, y: 20)), "menu bar beside the strip stays clear")
        XCTAssertFalse(path.contains(CGPoint(x: 4, y: 33)), "nothing at the menu bar's bottom edge")
        XCTAssertTrue(path.contains(CGPoint(x: 3, y: 150)), "the body spans the panel width")
        XCTAssertTrue(path.contains(CGPoint(x: 349, y: 150)))
        XCTAssertFalse(path.contains(CGPoint(x: 1, y: 299)), "rounded bottom corner")
    }

    func testOutlineIsCenteredAndTouchesTheTopEdge() {
        let rect = CGRect(x: 0, y: 0, width: 352, height: 300)
        let box = NotchSilhouette.path(in: rect, style: style).boundingBoxOfPath
        XCTAssertEqual(box.midX, rect.midX, accuracy: 0.01)
        XCTAssertEqual(box.minY, 0, accuracy: 0.01)
        XCTAssertEqual(box.width, 352, accuracy: 0.01)
    }

    func testAtStripWidthItIsTheCollapsedBlock() {
        let rect = CGRect(x: 0, y: 0, width: 283, height: 32)
        let metrics = NotchSilhouette.metrics(for: rect.size, style: style)
        XCTAssertEqual(metrics, NotchSilhouette.Metrics.block(width: 283, flare: 6, bottom: 12))
        let path = NotchSilhouette.path(in: rect, style: style)
        XCTAssertTrue(path.contains(CGPoint(x: 8, y: 16)))
        XCTAssertFalse(path.contains(CGPoint(x: 1, y: 10)), "flare at the screen edge")
        XCTAssertFalse(path.contains(CGPoint(x: 7, y: 31.5)), "rounded bottom corner")
    }

    func testMorphIsContinuous() {
        var previous = NotchSilhouette.metrics(for: CGSize(width: 283, height: 32), style: style)
        for step in 1...69 {
            let next = NotchSilhouette.metrics(for: CGSize(width: 283 + CGFloat(step), height: 32 + CGFloat(step) * 4), style: style)
            XCTAssertLessThan(abs(next.neckDepth - previous.neckDepth), 1)
            XCTAssertLessThan(abs(next.shoulder - previous.shoulder), 0.5)
            XCTAssertLessThan(abs(next.bodyInset - previous.bodyInset), 0.2)
            previous = next
        }
        XCTAssertEqual(previous.neckDepth, 41)
        XCTAssertEqual(previous.bodyInset, 0)
    }

    func testClampingKeepsEverythingInside() {
        let metrics = NotchSilhouette.metrics(for: CGSize(width: 352, height: 300), style: style)
        let tiny = NotchSilhouette.clamped(metrics, in: CGSize(width: 100, height: 20))
        XCTAssertLessThanOrEqual(tiny.neckWidth, 100)
        XCTAssertLessThanOrEqual(tiny.neckDepth, 20)
        XCTAssertLessThanOrEqual(tiny.shoulder + tiny.bottom, 20 - tiny.neckDepth + 0.001)
        XCTAssertEqual(NotchSilhouette.clamped(metrics, in: .zero).neckWidth, 0)
        let bad = NotchSilhouette.clamped(NotchSilhouette.Metrics(neckWidth: .nan, neckDepth: -4, flare: .infinity, bottom: 3), in: CGSize(width: 50, height: 50))
        XCTAssertEqual(bad.neckWidth, 0)
        XCTAssertEqual(bad.flare, 0)
    }

    func testHitRectsLeaveTheMenuBarBesideTheStrip() {
        let frame = CGRect(x: 559.5, y: 600, width: 352, height: 356)
        let rects = NotchSilhouette.hitRects(forWindowFrame: frame, style: style)
        XCTAssertEqual(rects.count, 2)
        XCTAssertEqual(rects[0].midX, frame.midX, accuracy: 0.01)
        XCTAssertEqual(rects[0].width, 283, accuracy: 0.01)
        XCTAssertEqual(rects[1].maxY, frame.maxY - 41, accuracy: 0.01)
        XCTAssertFalse(rects.contains { $0.contains(CGPoint(x: frame.minX + 10, y: frame.maxY - 10)) })
    }
}
