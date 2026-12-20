import Foundation
import XCTest
@testable import LCCCore

final class LeftOverRunsTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var record: RunRecord { RunRecord(key: "K1", pid: 500, startedAt: start, command: "npm run dev", folder: "/Users/me/web") }

    private func info(_ uid: uid_t = getuid(), after seconds: TimeInterval = 0) -> ProcessBSDInfo {
        ProcessBSDInfo(ppid: 1, uid: uid, startedAt: start.addingTimeInterval(seconds), hasTerminal: false, name: "node")
    }

    /// Its shell and the user's processes in its group, nothing older than the command.
    func testOnlyItsOwnProcessesAreFound() {
        let infos: [Int32: ProcessBSDInfo] = [500: info(after: 0.3), 501: info(after: 2), 503: info(0, after: 3), 504: info(after: -60)]
        let found = LeftOverRuns.members(of: record, group: { _ in [501, 500, 503, 504, 999] }, info: { infos[$0] }, ownUID: getuid())
        XCTAssertEqual(found, [500, 501], "another user's, older than the command, gone: never")
    }

    /// The shell ended, and its number came back for another program, or nothing is left of
    /// it but processes that can't be told from others: not found, never signalled.
    func testWithoutItsShellNothingIsFound() {
        XCTAssertEqual(LeftOverRuns.members(of: record, group: { _ in [500, 501] }, info: { $0 == 500 ? self.info(after: 3600) : self.info(after: 3601) }), [])
        XCTAssertEqual(LeftOverRuns.members(of: record, group: { _ in [501] }, info: { $0 == 501 ? self.info(after: 2) : nil }), [])
        XCTAssertEqual(LeftOverRuns.members(of: record, group: { _ in [500] }, info: { _ in self.info(0) }, ownUID: 501), [], "another user's")
        var none = record
        none.pid = 1
        XCTAssertEqual(LeftOverRuns.members(of: none, group: { _ in [1] }, info: { _ in self.info() }), [], "never launchd")
    }

    func testTheRecordsAreTheUsersAlone() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("lcc-runs-\(UUID().uuidString)/runs.json").path
        defer { try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent) }
        LeftOverRuns.save([record], to: path)
        XCTAssertEqual(LeftOverRuns.load(from: path), [record])
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
        XCTAssertEqual(mode, 0o600)
        LeftOverRuns.save([], to: path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        try Data("not json".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(LeftOverRuns.load(from: path), [])
    }

    func testTheToastSaysWhatIsLeft() {
        let one = FlashAlertFactory.alert(forLeftOver: ["npm run dev"])
        XCTAssertEqual(one.title, "npm run dev still runs")
        XCTAssertEqual(one.toastText(.hide).title, "A command from the run box still runs", "the command is hidden with details hidden")
        XCTAssertEqual(FlashAlertFactory.alert(forLeftOver: ["a", "b"]).title, "2 commands still run")
        XCTAssertEqual(one.symbolName, "exclamationmark.circle.fill", "a warning, not a checkmark")
    }
}
