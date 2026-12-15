import Foundation
import LCCCore
import XCTest
@testable import LocalhostControlCenter

/// Sections start expanded, and a section the user collapses stays collapsed, across
/// launches too, until they expand it.
@MainActor
final class SectionFoldsTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "SectionFoldsTests"

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suite)
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testEverySectionStartsExpanded() {
        let folds = SectionFolds(defaults: defaults)
        XCTAssertTrue(PanelTab.allCases.allSatisfy { !folds.isCollapsed($0) })
        XCTAssertNil(defaults.object(forKey: SectionFolds.defaultsKey), "nothing is saved until the user collapses something")
    }

    func testACollapsedSectionStaysCollapsedAfterARelaunch() {
        let folds = SectionFolds(defaults: defaults)
        folds.toggle(.ports)
        folds.toggle(.commands)
        XCTAssertTrue(folds.isCollapsed(.ports))

        let relaunched = SectionFolds(defaults: defaults)
        XCTAssertEqual(relaunched.collapsed, [.ports, .commands])
        relaunched.toggle(.ports)
        XCTAssertEqual(SectionFolds(defaults: defaults).collapsed, [.commands], "expanding is kept too")
    }

    func testShowOnlyAndAll() {
        let folds = SectionFolds(defaults: defaults)
        folds.showOnly(.agents)
        XCTAssertEqual(folds.collapsed, Set(PanelTab.allCases).subtracting([.agents]))
        folds.setAll(collapsed: true)
        XCTAssertEqual(folds.collapsed, Set(PanelTab.allCases))
        folds.expand(.disk)
        XCTAssertFalse(folds.isCollapsed(.disk))
        folds.setAll(collapsed: false)
        XCTAssertTrue(folds.collapsed.isEmpty)
        XCTAssertNil(defaults.object(forKey: SectionFolds.defaultsKey), "all expanded is the default again")
    }

    func testUnknownSavedNamesAreIgnored() {
        defaults.set(["ports", "somethingOld"], forKey: SectionFolds.defaultsKey)
        XCTAssertEqual(SectionFolds(defaults: defaults).collapsed, [.ports])
    }
}
