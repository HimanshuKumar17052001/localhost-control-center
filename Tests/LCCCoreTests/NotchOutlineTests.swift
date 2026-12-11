import CoreGraphics
import XCTest
@testable import LCCCore

final class NotchOutlineTests: XCTestCase {
    /// A 520x340 panel with the ears at the screen edge: 14pt ears and 28pt bottom corners.
    private let edgeRect = CGRect(x: 0, y: 0, width: 520, height: 340)
    private let edgeMetrics = NotchOutline.Metrics(top: 14, bottom: 28)

    /// The expanded panel as the app draws it on a 32pt notch: 536x340 with a
    /// 32pt band, 8pt shoulders, 14pt ears and 28pt bottom corners.
    private let bandRect = CGRect(x: 0, y: 0, width: 536, height: 340)
    private let bandMetrics = NotchOutline.Metrics(top: 14, bottom: 28, band: 32, shoulder: 8)

    private func edgePath() -> CGPath {
        NotchOutline.path(in: edgeRect, metrics: edgeMetrics)
    }

    private func bandPath() -> CGPath {
        NotchOutline.path(in: bandRect, metrics: bandMetrics)
    }

    private func mirrored(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.width - point.x, y: point.y)
    }

    // MARK: - Path without a band

    func testZeroMetricsGiveTheFullRectangle() {
        let rect = CGRect(x: 10, y: 20, width: 300, height: 32)
        for metrics in [NotchOutline.Metrics(top: 0, bottom: 0), NotchOutline.Metrics(top: 0, bottom: 0, band: 12)] {
            let path = NotchOutline.path(in: rect, metrics: metrics)
            XCTAssertEqual(path.boundingBoxOfPath, rect)
            XCTAssertTrue(path.contains(CGPoint(x: rect.minX + 1, y: rect.minY + 1)))
            XCTAssertTrue(path.contains(CGPoint(x: rect.maxX - 1, y: rect.minY + 1)))
            XCTAssertTrue(path.contains(CGPoint(x: rect.minX + 1, y: rect.maxY - 1)))
            XCTAssertTrue(path.contains(CGPoint(x: rect.maxX - 1, y: rect.maxY - 1)))
        }
    }

    func testTopIsFlushAcrossTheFullWidth() {
        let path = edgePath()
        XCTAssertEqual(path.boundingBoxOfPath, edgeRect)
        XCTAssertTrue(path.contains(CGPoint(x: edgeRect.midX, y: edgeRect.midY)))
    }

    func testEarsAreFilledAlongTheTopEdgeAndCutOutBelow() {
        let path = edgePath()
        let filledTopEdge = CGPoint(x: 13, y: 1)
        let earCutout = CGPoint(x: 1, y: 13)
        XCTAssertTrue(path.contains(filledTopEdge), "the ear flares into the menu bar along the top edge")
        XCTAssertFalse(path.contains(earCutout), "the ear curves away from the window edge")
        XCTAssertTrue(path.contains(mirrored(filledTopEdge, in: edgeRect)))
        XCTAssertFalse(path.contains(mirrored(earCutout, in: edgeRect)))
    }

    func testBodyIsInsetUnderTheEarsWithRoundedBottomCorners() {
        let path = edgePath()
        let besideBodyMidHeight = CGPoint(x: 7, y: 170)
        let besideBody = CGPoint(x: 2, y: 338)
        let roundedCorner = CGPoint(x: 16, y: 338)
        let bottomEdge = CGPoint(x: 14 + 28, y: 338)
        XCTAssertFalse(path.contains(besideBodyMidHeight), "the body starts at minX + top radius")
        XCTAssertFalse(path.contains(besideBody), "the body starts at minX + top radius")
        XCTAssertFalse(path.contains(roundedCorner), "the bottom-left corner is rounded")
        XCTAssertTrue(path.contains(bottomEdge), "the bottom edge is straight past the corner")
        for point in [besideBodyMidHeight, besideBody, roundedCorner] {
            XCTAssertFalse(path.contains(mirrored(point, in: edgeRect)))
        }
        XCTAssertTrue(path.contains(mirrored(bottomEdge, in: edgeRect)))
    }

    // MARK: - Path with a band

    func testBandFillsTheFullWidthDownToTheShoulders() {
        let path = bandPath()
        XCTAssertEqual(path.boundingBoxOfPath, bandRect)
        // Right at the window edge, where ears at the screen edge would cut away.
        let bandCorner = CGPoint(x: 1, y: 1)
        let bandEnd = CGPoint(x: 1, y: 20)
        // The shoulder rounds the band's outer bottom corner (curve from (0, 24) to (8, 32)).
        let shoulderCutout = CGPoint(x: 1, y: 31)
        XCTAssertTrue(path.contains(bandCorner))
        XCTAssertTrue(path.contains(bandEnd), "the band spans the full width")
        XCTAssertFalse(path.contains(shoulderCutout), "the band's outer bottom corner is rounded")
        XCTAssertTrue(path.contains(mirrored(bandCorner, in: bandRect)))
        XCTAssertTrue(path.contains(mirrored(bandEnd, in: bandRect)))
        XCTAssertFalse(path.contains(mirrored(shoulderCutout, in: bandRect)))
    }

    func testEarsCurveOutOfTheBottomOfTheBand() {
        let path = bandPath()
        // Just below the band the ear still reaches toward the window edge
        // (the ear curve passes about y = 35 at x = 18)...
        let earFill = CGPoint(x: 18, y: 33.5)
        // ...and a little lower it has curved in to the body (about y = 37.4 at x = 20).
        let besideEar = CGPoint(x: 20, y: 40)
        let belowShoulder = CGPoint(x: 4, y: 33)
        XCTAssertTrue(path.contains(earFill), "the ear starts at the bottom of the band")
        XCTAssertFalse(path.contains(besideEar), "the ear curves into the body")
        XCTAssertFalse(path.contains(belowShoulder), "nothing below the band outside the ear")
        XCTAssertTrue(path.contains(mirrored(earFill, in: bandRect)))
        XCTAssertFalse(path.contains(mirrored(besideEar, in: bandRect)))
        XCTAssertFalse(path.contains(mirrored(belowShoulder, in: bandRect)))
    }

    func testBodyBelowTheBandIsInsetByShoulderAndEar() {
        let path = bandPath()
        let inset = bandMetrics.bodyInset
        XCTAssertEqual(inset, 22)
        let besideBody = CGPoint(x: inset - 1, y: 200)
        let insideBody = CGPoint(x: inset + 1, y: 200)
        let roundedCorner = CGPoint(x: inset + 2, y: 338)
        let bottomEdge = CGPoint(x: inset + 28, y: 338)
        XCTAssertFalse(path.contains(besideBody))
        XCTAssertTrue(path.contains(insideBody))
        XCTAssertFalse(path.contains(roundedCorner), "the bottom-left corner is rounded")
        XCTAssertTrue(path.contains(bottomEdge))
        XCTAssertFalse(path.contains(mirrored(besideBody, in: bandRect)))
        XCTAssertTrue(path.contains(mirrored(insideBody, in: bandRect)))
        XCTAssertFalse(path.contains(mirrored(roundedCorner, in: bandRect)))
        XCTAssertTrue(path.contains(mirrored(bottomEdge, in: bandRect)))
    }

    // MARK: - Clamping

    func testClampKeepsRatioWhenRadiiExceedTheHeight() {
        let metrics = NotchOutline.clamped(NotchOutline.Metrics(top: 14, bottom: 28), in: CGSize(width: 100, height: 20))
        XCTAssertEqual(metrics.top + metrics.bottom, 20, accuracy: 0.001)
        XCTAssertEqual(metrics.bottom, 2 * metrics.top, accuracy: 0.001)
    }

    func testClampFitsTheWidth() {
        let metrics = NotchOutline.clamped(NotchOutline.Metrics(top: 40, bottom: 40), in: CGSize(width: 100, height: 200))
        XCTAssertEqual(metrics.top + metrics.bottom, 50, accuracy: 0.001)
        XCTAssertEqual(metrics.top, metrics.bottom, accuracy: 0.001)
    }

    func testClampFitsTheRadiiBelowTheBand() {
        // A flash panel caught mid-animation: 18pt left below a 32pt band.
        let metrics = NotchOutline.clamped(
            NotchOutline.Metrics(top: 8, bottom: 18, band: 32, shoulder: 6),
            in: CGSize(width: 485, height: 50)
        )
        XCTAssertEqual(metrics.band, 32)
        XCTAssertEqual(metrics.shoulder, 6)
        XCTAssertEqual(metrics.top + metrics.bottom, 18, accuracy: 0.001)
        XCTAssertEqual(metrics.bottom / metrics.top, 18.0 / 8.0, accuracy: 0.001)
    }

    func testClampLimitsTheBandToTheHeightAndTheShoulderToTheBand() {
        let metrics = NotchOutline.clamped(
            NotchOutline.Metrics(top: 6, bottom: 12, band: 40, shoulder: 50),
            in: CGSize(width: 300, height: 32)
        )
        XCTAssertEqual(metrics, NotchOutline.Metrics(top: 0, bottom: 0, band: 32, shoulder: 32))
    }

    func testClampScalesTheShoulderWithTheRadiiToFitTheWidth() {
        let metrics = NotchOutline.clamped(
            NotchOutline.Metrics(top: 20, bottom: 20, band: 10, shoulder: 10),
            in: CGSize(width: 80, height: 200)
        )
        XCTAssertEqual(2 * (metrics.shoulder + metrics.top + metrics.bottom), 80, accuracy: 0.001)
        XCTAssertEqual(metrics.shoulder, 8, accuracy: 0.001)
        XCTAssertEqual(metrics.top, 16, accuracy: 0.001)
        XCTAssertEqual(metrics.bottom, 16, accuracy: 0.001)
        XCTAssertEqual(metrics.band, 10)
    }

    func testClampTurnsNegativeValuesIntoZero() {
        let metrics = NotchOutline.clamped(
            NotchOutline.Metrics(top: -5, bottom: -1, band: -3, shoulder: -2),
            in: CGSize(width: 300, height: 32)
        )
        XCTAssertEqual(metrics, NotchOutline.Metrics(top: 0, bottom: 0))
    }

    func testClampOfEmptySizeIsZero() {
        XCTAssertEqual(
            NotchOutline.clamped(bandMetrics, in: .zero),
            NotchOutline.Metrics(top: 0, bottom: 0)
        )
        XCTAssertEqual(
            NotchOutline.clamped(bandMetrics, in: CGSize(width: -10, height: 40)),
            NotchOutline.Metrics(top: 0, bottom: 0)
        )
    }

    func testClampLeavesFittingMetricsUnchanged() {
        let collapsed = NotchOutline.Metrics(top: 6, bottom: 12)
        let flash = NotchOutline.Metrics(top: 8, bottom: 18, band: 32, shoulder: 6)
        XCTAssertEqual(NotchOutline.clamped(collapsed, in: CGSize(width: 289, height: 32)), collapsed)
        XCTAssertEqual(NotchOutline.clamped(flash, in: CGSize(width: 485, height: 62)), flash)
        XCTAssertEqual(NotchOutline.clamped(bandMetrics, in: bandRect.size), bandMetrics)
    }

    func testOversizedMetricsStillDrawInsideASmallRect() {
        let rect = CGRect(x: 0, y: 0, width: 120, height: 24)
        for metrics in [edgeMetrics, bandMetrics] {
            let path = NotchOutline.path(in: rect, metrics: metrics)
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

    // MARK: - Hit rects

    func testHitRectsCoverTheBandAndTheInsetBody() {
        // AppKit coordinates: the panel hangs from the top of a 956pt tall screen.
        let frame = CGRect(x: 467, y: 616, width: 536, height: 340)
        let rects = NotchOutline.hitRects(forWindowFrame: frame, metrics: bandMetrics)
        XCTAssertEqual(rects, [
            CGRect(x: 467, y: 924, width: 536, height: 32),
            CGRect(x: 489, y: 616, width: 492, height: 308),
        ])
        let besideBody = CGPoint(x: frame.minX + 10, y: frame.midY)
        XCTAssertFalse(rects.contains { $0.contains(besideBody) }, "the transparent strip beside the body is not hovered")
        let inBand = CGPoint(x: frame.minX + 10, y: frame.maxY - 10)
        XCTAssertTrue(rects.contains { $0.contains(inBand) })
    }

    func testHitRectsWithoutABandInsetTheFrameByTheEars() {
        let frame = CGRect(x: 100, y: 924, width: 289, height: 32)
        let rects = NotchOutline.hitRects(forWindowFrame: frame, metrics: NotchOutline.Metrics(top: 6, bottom: 12))
        XCTAssertEqual(rects, [CGRect(x: 106, y: 924, width: 277, height: 32)])
    }

    func testHitRectsOfAnEmptyFrameAreEmpty() {
        XCTAssertEqual(NotchOutline.hitRects(forWindowFrame: .zero, metrics: bandMetrics), [])
    }
}
