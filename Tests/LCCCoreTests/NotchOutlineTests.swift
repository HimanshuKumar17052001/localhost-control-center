import CoreGraphics
import XCTest
@testable import LCCCore

final class NotchOutlineTests: XCTestCase {
    /// The expanded panel: 520x340 with 14pt ears and 28pt bottom corners.
    private let expandedRect = CGRect(x: 0, y: 0, width: 520, height: 340)

    private func expandedPath() -> CGPath {
        NotchOutline.path(in: expandedRect, topRadius: 14, bottomRadius: 28)
    }

    private func mirrored(_ point: CGPoint) -> CGPoint {
        CGPoint(x: expandedRect.width - point.x, y: point.y)
    }

    func testZeroRadiiGiveTheFullRectangle() {
        let rect = CGRect(x: 10, y: 20, width: 300, height: 32)
        let path = NotchOutline.path(in: rect, topRadius: 0, bottomRadius: 0)
        XCTAssertEqual(path.boundingBoxOfPath, rect)
        XCTAssertTrue(path.contains(CGPoint(x: rect.minX + 1, y: rect.minY + 1)))
        XCTAssertTrue(path.contains(CGPoint(x: rect.maxX - 1, y: rect.minY + 1)))
        XCTAssertTrue(path.contains(CGPoint(x: rect.minX + 1, y: rect.maxY - 1)))
        XCTAssertTrue(path.contains(CGPoint(x: rect.maxX - 1, y: rect.maxY - 1)))
    }

    func testTopIsFlushAcrossTheFullWidth() {
        let path = expandedPath()
        XCTAssertEqual(path.boundingBoxOfPath, expandedRect)
        XCTAssertTrue(path.contains(CGPoint(x: expandedRect.midX, y: expandedRect.midY)))
    }

    func testEarsAreFilledAlongTheTopEdgeAndCutOutBelow() {
        let path = expandedPath()
        let filledTopEdge = CGPoint(x: 13, y: 1)
        let earCutout = CGPoint(x: 1, y: 13)
        XCTAssertTrue(path.contains(filledTopEdge), "the ear flares into the menu bar along the top edge")
        XCTAssertFalse(path.contains(earCutout), "the ear curves away from the window edge")
        XCTAssertTrue(path.contains(mirrored(filledTopEdge)))
        XCTAssertFalse(path.contains(mirrored(earCutout)))
    }

    func testBodyIsInsetUnderTheEarsWithRoundedBottomCorners() {
        let path = expandedPath()
        let besideBodyMidHeight = CGPoint(x: 7, y: 170)
        let besideBody = CGPoint(x: 2, y: 338)
        let roundedCorner = CGPoint(x: 16, y: 338)
        let bottomEdge = CGPoint(x: 14 + 28, y: 338)
        XCTAssertFalse(path.contains(besideBodyMidHeight), "the body starts at minX + top radius")
        XCTAssertFalse(path.contains(besideBody), "the body starts at minX + top radius")
        XCTAssertFalse(path.contains(roundedCorner), "the bottom-left corner is rounded")
        XCTAssertTrue(path.contains(bottomEdge), "the bottom edge is straight past the corner")
        XCTAssertFalse(path.contains(mirrored(besideBodyMidHeight)))
        XCTAssertFalse(path.contains(mirrored(besideBody)))
        XCTAssertFalse(path.contains(mirrored(roundedCorner)))
        XCTAssertTrue(path.contains(mirrored(bottomEdge)))
    }

    func testClampKeepsRatioWhenRadiiExceedTheHeight() {
        let radii = NotchOutline.clampedRadii(top: 14, bottom: 28, in: CGSize(width: 100, height: 20))
        XCTAssertEqual(radii.top + radii.bottom, 20, accuracy: 0.001)
        XCTAssertEqual(radii.bottom, 2 * radii.top, accuracy: 0.001)
    }

    func testClampFitsTheWidth() {
        let radii = NotchOutline.clampedRadii(top: 40, bottom: 40, in: CGSize(width: 100, height: 200))
        XCTAssertEqual(radii.top + radii.bottom, 50, accuracy: 0.001)
        XCTAssertEqual(radii.top, radii.bottom, accuracy: 0.001)
    }

    func testClampTurnsNegativeRadiiIntoZero() {
        let radii = NotchOutline.clampedRadii(top: -5, bottom: -1, in: CGSize(width: 300, height: 32))
        XCTAssertEqual(radii, NotchOutline.Radii(top: 0, bottom: 0))
    }

    func testClampOfEmptySizeIsZero() {
        XCTAssertEqual(
            NotchOutline.clampedRadii(top: 14, bottom: 28, in: .zero),
            NotchOutline.Radii(top: 0, bottom: 0)
        )
        XCTAssertEqual(
            NotchOutline.clampedRadii(top: 14, bottom: 28, in: CGSize(width: -10, height: 40)),
            NotchOutline.Radii(top: 0, bottom: 0)
        )
    }

    func testClampLeavesFittingRadiiUnchanged() {
        let radii = NotchOutline.clampedRadii(top: 6, bottom: 12, in: CGSize(width: 302, height: 32))
        XCTAssertEqual(radii, NotchOutline.Radii(top: 6, bottom: 12))
    }

    func testOversizedRadiiStillDrawInsideASmallRect() {
        let rect = CGRect(x: 0, y: 0, width: 120, height: 24)
        let path = NotchOutline.path(in: rect, topRadius: 14, bottomRadius: 28)
        let box = path.boundingBoxOfPath
        XCTAssertFalse(path.isEmpty)
        XCTAssertFalse(box.isEmpty)
        XCTAssertGreaterThanOrEqual(box.minX, rect.minX - 0.001)
        XCTAssertGreaterThanOrEqual(box.minY, rect.minY - 0.001)
        XCTAssertLessThanOrEqual(box.maxX, rect.maxX + 0.001)
        XCTAssertLessThanOrEqual(box.maxY, rect.maxY + 0.001)
        XCTAssertTrue(path.contains(CGPoint(x: rect.midX, y: rect.midY)))
    }
}
