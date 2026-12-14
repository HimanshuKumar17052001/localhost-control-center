import XCTest
@testable import LCCCore

final class StopAttributionTests: XCTestCase {
    private let stoppedAt = Date(timeIntervalSince1970: 1_800_000_000)

    func testLineageWalksUpToLaunchdAndStopsOnALoop() {
        let parents: [Int32: Int32] = [500: 400, 400: 300, 300: 1, 700: 701, 701: 700]
        let info = { (pid: Int32) -> ProcessBSDInfo? in
            parents[pid].map { ProcessBSDInfo(ppid: $0, uid: 501, startedAt: Date(), hasTerminal: true) }
        }
        XCTAssertEqual(StopRecord.lineage(of: 500, info: info), [500, 400, 300])
        XCTAssertEqual(StopRecord.lineage(of: 700, info: info), [700, 701])
        XCTAssertEqual(StopRecord.lineage(of: 42, info: info), [42], "a process already gone")
    }

    func testOnlyTheShellOfAStoppedProcessIsExplainedSoonAfterTheStop() {
        let stops = [StopRecord(pid: 500, lineage: [500, 400, 300], at: stoppedAt)]
        func event(exit: Int, shell: Int?, after seconds: TimeInterval) -> CommandEvent {
            CommandEvent(command: "python3 -m http.server 8765", exitCode: exit, durationSeconds: 70,
                         shellPID: shell, finishedAt: stoppedAt.addingTimeInterval(seconds))
        }
        XCTAssertTrue(StopAttribution.explains(event(exit: 143, shell: 400, after: 0.3), stops: stops), "SIGTERM")
        XCTAssertTrue(StopAttribution.explains(event(exit: 137, shell: 400, after: 2), stops: stops), "SIGKILL")
        XCTAssertTrue(StopAttribution.explains(event(exit: 1, shell: 300, after: 5), stops: stops), "a tool that exits 1 when its child stops")

        XCTAssertFalse(StopAttribution.explains(event(exit: 1, shell: 999, after: 1), stops: stops), "another shell's failure")
        XCTAssertFalse(StopAttribution.explains(event(exit: 0, shell: 400, after: 1), stops: stops), "success")
        XCTAssertFalse(StopAttribution.explains(event(exit: 130, shell: 400, after: 1), stops: stops), "Ctrl-C is its own case")
        XCTAssertFalse(StopAttribution.explains(event(exit: 143, shell: 400, after: 16), stops: stops), "too long after")
        XCTAssertFalse(StopAttribution.explains(event(exit: 143, shell: 400, after: -5), stops: stops), "ended before the stop")
        XCTAssertFalse(StopAttribution.explains(event(exit: 143, shell: nil, after: 1), stops: stops), "no shell pid")
        XCTAssertFalse(StopAttribution.explains(event(exit: 143, shell: 500, after: 1), stops: stops), "the stopped process itself")
        XCTAssertFalse(StopAttribution.explains(event(exit: 143, shell: 400, after: 1), stops: []))
    }

    func testAStoppedCommandRaisesNoToastAndIsNeverSentOrDecoded() throws {
        var event = CommandEvent(command: "python3 -m http.server 8765", exitCode: 143, durationSeconds: 70, shellPID: 400)
        XCTAssertNotNil(FlashAlertFactory.alert(for: event))
        event.stoppedByApp = true
        XCTAssertTrue(event.endedOnPurpose)
        XCTAssertNil(FlashAlertFactory.alert(for: event))
        let json = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
        XCTAssertFalse(json.contains("stopped"), json)
        let decoded = try XCTUnwrap(CommandEventDecoder.decode(line: #"{"type":"command_finished","command":"x","exit_code":143,"duration":1,"stopped_by_app":true}"#))
        XCTAssertFalse(decoded.stoppedByApp, "only the app sets it")
    }
}
