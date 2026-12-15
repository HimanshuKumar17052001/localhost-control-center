import XCTest
@testable import LCCCore

final class UpdateCheckTests: XCTestCase {
    func testVersionsReadLikeTagsAndCompareByNumber() {
        XCTAssertEqual(AppVersion("v0.3.1"), AppVersion(0, 3, 1))
        XCTAssertEqual(AppVersion("0.10.0")?.description, "0.10.0")
        XCTAssertTrue(AppVersion("0.2.10")! > AppVersion("0.2.9")!, "numbers, not text")
        XCTAssertTrue(AppVersion("1.0.0")! > AppVersion("0.99.99")!)
        XCTAssertNil(AppVersion("0.4.0-beta.1"), "pre-releases are not offered")
        XCTAssertNil(AppVersion("0.4"))
        XCTAssertNil(AppVersion("latest"))
    }

    func testTheLatestReleaseFromGitHub() throws {
        let json = #"""
        {"tag_name":"v0.3.1","html_url":"https://github.com/HimanshuKumar17052001/localhost-control-center/releases/tag/v0.3.1",
         "draft":false,"prerelease":false,"published_at":"2026-12-20T10:00:00Z",
         "body":"Fixes the agents panel when a session ends.\n\n### Fixed\n\n- Something"}
        """#
        let release = try UpdateCheck.parseLatest(Data(json.utf8))
        XCTAssertEqual(release.version, AppVersion(0, 3, 1))
        XCTAssertEqual(release.tag, "v0.3.1")
        XCTAssertEqual(release.summary, "Fixes the agents panel when a session ends.")
        XCTAssertEqual(release.pageURL.host, "github.com")
        XCTAssertNotNil(release.publishedAt)
    }

    func testOnlyPublishedVersionsCountAndPagesStayOnGitHub() throws {
        XCTAssertThrowsError(try UpdateCheck.parseLatest(Data(#"{"tag_name":"v0.4.0","draft":true}"#.utf8)))
        XCTAssertThrowsError(try UpdateCheck.parseLatest(Data(#"{"tag_name":"v0.4.0","prerelease":true}"#.utf8)))
        XCTAssertThrowsError(try UpdateCheck.parseLatest(Data(#"{"tag_name":"nightly"}"#.utf8)))
        XCTAssertThrowsError(try UpdateCheck.parseLatest(Data("not json".utf8)))
        let elsewhere = try UpdateCheck.parseLatest(Data(#"{"tag_name":"v0.4.0","html_url":"https://example.com/download"}"#.utf8))
        XCTAssertEqual(elsewhere.pageURL, UpdateCheck.releasesPage, "Update never opens a page off GitHub")
    }

    func testTheSummaryIsTheFirstLineOfProse() {
        XCTAssertEqual(UpdateCheck.summary(of: "## Install\n\n- one\n```sh\nbrew\n```\nThe real line."), "The real line.")
        XCTAssertNil(UpdateCheck.summary(of: "### Added\n\n- only a list"))
        XCTAssertNil(UpdateCheck.summary(of: nil))
    }

    func testATestFeedMustBeALocalFile() {
        XCTAssertNotNil(UpdateCheck.testFeed(URL(fileURLWithPath: "/tmp/latest.json")))
        XCTAssertNil(UpdateCheck.testFeed(URL(string: "https://example.com/latest.json")!))
    }

    func testHomebrewInstallsUpgradeThroughBrew() {
        let brewInstall: Set<String> = ["/opt/homebrew/Caskroom/localhost-control-center", "/opt/homebrew/bin/brew"]
        XCTAssertEqual(InstallChannel.detect { brewInstall.contains($0) }, .homebrew(brew: "/opt/homebrew/bin/brew"))
        let intel: Set<String> = ["/usr/local/Caskroom/localhost-control-center", "/usr/local/bin/brew"]
        XCTAssertEqual(InstallChannel.detect { intel.contains($0) }, .homebrew(brew: "/usr/local/bin/brew"))
        XCTAssertEqual(InstallChannel.detect { $0 == "/opt/homebrew/bin/brew" }, .manual, "brew alone, the app from the DMG")
        XCTAssertEqual(InstallChannel.upgradeCommand(brew: "/opt/homebrew/bin/brew"),
                       "/opt/homebrew/bin/brew update --quiet; /opt/homebrew/bin/brew upgrade --cask localhost-control-center && pkill -x LocalhostControlCenter; sleep 1; open -a LocalhostControlCenter",
                       "the taps are refreshed first: brew upgrade alone looks only once a day")
    }

    func testTheToastOffersUpdate() {
        let release = ReleaseInfo(version: AppVersion(0, 3, 1), tag: "v0.3.1", pageURL: UpdateCheck.releasesPage, summary: "Fixes.")
        let alert = FlashAlertFactory.updateAlert(for: release)
        XCTAssertEqual(alert.title, "Localhost Control Center 0.3.1 is available")
        XCTAssertEqual(alert.subtitle, "Fixes.")
        XCTAssertEqual(alert.action?.kind, .installUpdate(version: "0.3.1"))
        XCTAssertEqual(alert.action?.label, "Update")
        XCTAssertFalse(alert.action?.isStop ?? true)
    }
}
