import XCTest
@testable import LCCCore

final class FormattingTests: XCTestCase {
    func testFormatDuration() {
        XCTAssertEqual(Formatting.formatDuration(9), "9s")
        XCTAssertEqual(Formatting.formatDuration(9.4), "9s")
        XCTAssertEqual(Formatting.formatDuration(134), "2m 14s")
        XCTAssertEqual(Formatting.formatDuration(125), "2m 05s")
        XCTAssertEqual(Formatting.formatDuration(60), "1m 00s")
        XCTAssertEqual(Formatting.formatDuration(59.6), "1m 00s")
        XCTAssertEqual(Formatting.formatDuration(3780), "1h 03m")
        XCTAssertEqual(Formatting.formatDuration(3600 * 26 + 59 * 60), "26h 59m")
        XCTAssertEqual(Formatting.formatDuration(0), "0s")
        XCTAssertEqual(Formatting.formatDuration(-5), "0s")
        XCTAssertEqual(Formatting.formatDuration(.nan), "0s")
        XCTAssertEqual(Formatting.formatDuration(.infinity), "0s")
    }

    func testFormatBytes() {
        let mib: UInt64 = 1024 * 1024
        XCTAssertEqual(Formatting.formatBytes(0), "0.0 MiB")
        XCTAssertEqual(Formatting.formatBytes(mib / 2), "0.5 MiB")
        XCTAssertEqual(Formatting.formatBytes(47_500_000), "45.3 MiB")
        XCTAssertEqual(Formatting.formatBytes(512 * mib), "512 MiB")
        XCTAssertEqual(Formatting.formatBytes(1024 * mib), "1.0 GiB")
        XCTAssertEqual(Formatting.formatBytes(1536 * mib), "1.5 GiB")
        XCTAssertEqual(Formatting.formatBytes(8_323_002_368), "7.8 GiB")
    }

    func testShortenPath() {
        XCTAssertEqual(Formatting.shortenPath("/Users/me/dev/app", home: "/Users/me"), "~/dev/app")
        XCTAssertEqual(Formatting.shortenPath("/Users/me", home: "/Users/me"), "~")
        XCTAssertEqual(Formatting.shortenPath("/Users/me/dev", home: "/Users/me/"), "~/dev")
        XCTAssertEqual(Formatting.shortenPath("/Users/meow/dev", home: "/Users/me"), "/Users/meow/dev")
        XCTAssertEqual(Formatting.shortenPath("/opt/homebrew", home: "/Users/me"), "/opt/homebrew")
        XCTAssertEqual(Formatting.shortenPath("/etc", home: "/"), "/etc")
    }

    func testTruncateMiddle() {
        XCTAssertEqual(Formatting.truncateMiddle("abcdefghij", maxLength: 5), "ab…ij")
        XCTAssertEqual(Formatting.truncateMiddle("abcdefghij", maxLength: 6), "abc…ij")
        XCTAssertEqual(Formatting.truncateMiddle("short", maxLength: 10), "short")
        XCTAssertEqual(Formatting.truncateMiddle("exact", maxLength: 5), "exact")
        XCTAssertEqual(Formatting.truncateMiddle("abc", maxLength: 1), "…")
        XCTAssertEqual(Formatting.truncateMiddle("abc", maxLength: 0), "")
        XCTAssertEqual(Formatting.truncateMiddle("日本語のテキスト", maxLength: 5), "日本…スト")
        XCTAssertEqual(Formatting.truncateMiddle("abcdefghij", maxLength: 5).count, 5)
    }
}

final class AppPathsTests: XCTestCase {
    func testPathsUnderApplicationSupport() {
        let paths = AppPaths(homeDirectory: "/Users/me")
        XCTAssertEqual(paths.appSupportDirectory, "/Users/me/Library/Application Support/LocalhostControlCenter")
        XCTAssertEqual(paths.eventSocketPath, "/Users/me/Library/Application Support/LocalhostControlCenter/events.sock")
        XCTAssertEqual(paths.installedHookPath, "/Users/me/Library/Application Support/LocalhostControlCenter/lcc.zsh")
        XCTAssertEqual(paths.bookmarksPath, "/Users/me/Library/Application Support/LocalhostControlCenter/bookmarks.json")
    }

    func testDefaultSocketPathFitsSunPath() {
        XCTAssertLessThanOrEqual(AppPaths.eventSocketPath.utf8.count, UnixSocket.maxPathBytes)
        XCTAssertEqual(UnixSocket.maxPathBytes, 103)
    }

    func testZshHookDefaultMatchesAppSocketPath() throws {
        let script = try String(contentsOfFile: TestSupport.hookScriptPath, encoding: .utf8)
        XCTAssertTrue(
            script.contains(#"LCC_SOCKET:="$HOME/Library/Application Support/LocalhostControlCenter/events.sock""#),
            "shell/lcc.zsh default socket path must match AppPaths.eventSocketPath"
        )
    }
}
