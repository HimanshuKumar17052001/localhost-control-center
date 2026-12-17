import CoreGraphics
import XCTest
@testable import LCCCore

final class NotchGeometryTests: XCTestCase {
    /// 14" MacBook Pro at the default "looks like 1512x982" resolution.
    private func macBookPro14() -> NotchGeometry {
        NotchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            safeAreaTop: 32,
            auxiliaryTopLeftWidth: 657,
            auxiliaryTopRightWidth: 657,
            menuBarHeight: 32
        )
    }

    func testNotchedMacBookPro() {
        let geometry = macBookPro14()
        XCTAssertTrue(geometry.hasNotch)
        XCTAssertEqual(geometry.notchWidth, 198)
        XCTAssertEqual(geometry.notchHeight, 32)
        XCTAssertEqual(geometry.notchRect, CGRect(x: 657, y: 950, width: 198, height: 32))
        XCTAssertEqual(geometry.notchRect.midX, 756, "notch is centered on the screen")
        XCTAssertEqual(geometry.notchRect.maxY, 982, "notch touches the top edge")
    }

    func testCollapsedFrameAddsWings() {
        let frame = macBookPro14().collapsedFrame(sideWidth: 70)
        XCTAssertEqual(frame, CGRect(x: 587, y: 950, width: 338, height: 32))
    }

    func testExpandedFrameHangsFromTopCenter() {
        let frame = macBookPro14().expandedFrame(size: CGSize(width: 520, height: 340))
        XCTAssertEqual(frame, CGRect(x: 496, y: 642, width: 520, height: 340))
    }

    func testFlashFrameIsWiderAndExtendsBelowTheNotch() {
        let frame = macBookPro14().flashFrame(sideWidth: 150, extraHeight: 30)
        XCTAssertEqual(frame, CGRect(x: 507, y: 920, width: 498, height: 62))
        XCTAssertEqual(frame.maxY, 982, "flash frame stays flush with the top edge")
        XCTAssertEqual(frame.midX, 756)
    }

    func testFlashFrameIgnoresNegativeExtraHeight() {
        let geometry = macBookPro14()
        XCTAssertEqual(geometry.flashFrame(sideWidth: 70, extraHeight: -10), geometry.collapsedFrame(sideWidth: 70))
    }

    /// What it shows is laid out from its top for its full size: a window cut to the screen
    /// lost its top, and with it the notch.
    func testTheWindowKeepsItsSizeOnAShortScreen() {
        let geometry = NotchGeometry(screenFrame: CGRect(x: 1512, y: 100, width: 960, height: 540), safeAreaTop: 0, auxiliaryTopLeftWidth: nil, auxiliaryTopRightWidth: nil, menuBarHeight: 24)
        let window = geometry.expandedFrame(size: CGSize(width: 408, height: 660))
        XCTAssertEqual(window.size, CGSize(width: 408, height: 660))
        XCTAssertEqual(window.maxY, 640)
        XCTAssertEqual(window.midX, 1992)
        XCTAssertLessThan(geometry.lowestPanelEdge(tallest: 600), 540, "the panel ends on the screen")
        XCTAssertEqual(macBookPro14().lowestPanelEdge(tallest: 600), 600)
    }

    func testExternalDisplayWithoutNotchGetsCenteredFakeNotch() {
        // A 2560x1440 display arranged to the right of the built-in screen.
        let geometry = NotchGeometry(
            screenFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            safeAreaTop: 0,
            auxiliaryTopLeftWidth: nil,
            auxiliaryTopRightWidth: nil,
            menuBarHeight: 25
        )
        XCTAssertFalse(geometry.hasNotch)
        XCTAssertEqual(geometry.notchWidth, NotchGeometry.fakeNotchWidth)
        XCTAssertEqual(geometry.notchHeight, 25)
        XCTAssertEqual(geometry.notchRect.midX, 1512 + 1280)
        XCTAssertEqual(geometry.notchRect.maxY, 1440)

        let expanded = geometry.expandedFrame(size: CGSize(width: 520, height: 340))
        XCTAssertEqual(expanded.midX, 1512 + 1280)
        XCTAssertEqual(expanded.maxY, 1440)
    }

    func testFakeNotchMinimumHeightWhenMenuBarHidden() {
        let geometry = NotchGeometry(
            screenFrame: CGRect(x: 0, y: 1117, width: 1920, height: 1080),
            safeAreaTop: 0,
            auxiliaryTopLeftWidth: nil,
            auxiliaryTopRightWidth: nil,
            menuBarHeight: 0
        )
        XCTAssertEqual(geometry.notchHeight, NotchGeometry.minimumFakeNotchHeight)
        XCTAssertEqual(geometry.notchRect.maxY, 1117 + 1080)
        XCTAssertEqual(geometry.notchRect.midX, 960)
    }

    func testSafeAreaWithoutAuxiliaryAreasFallsBackToFakeNotch() {
        let geometry = NotchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            safeAreaTop: 32,
            auxiliaryTopLeftWidth: nil,
            auxiliaryTopRightWidth: 657,
            menuBarHeight: 32
        )
        XCTAssertFalse(geometry.hasNotch)
        XCTAssertEqual(geometry.notchWidth, NotchGeometry.fakeNotchWidth)
        XCTAssertEqual(geometry.notchHeight, 32)
    }

    func testCollapsedFrameNeverLeavesScreen() {
        let geometry = NotchGeometry(
            screenFrame: CGRect(x: 0, y: 0, width: 300, height: 200),
            safeAreaTop: 0,
            auxiliaryTopLeftWidth: nil,
            auxiliaryTopRightWidth: nil,
            menuBarHeight: 24
        )
        let frame = geometry.collapsedFrame(sideWidth: 200)
        XCTAssertGreaterThanOrEqual(frame.minX, 0)
        XCTAssertLessThanOrEqual(frame.maxX, 300)
        XCTAssertEqual(frame.maxY, 200)
    }
}
