import XCTest
@testable import LCCCore

final class PsParserTests: XCTestCase {
    func testParsesRightAlignedPidsAndFullCommandLines() {
        let output = """
          812 node /Users/me/app/node_modules/.bin/vite --port 3000
         4521 /opt/homebrew/opt/postgresql@16/bin/postgres -D /opt/homebrew/var/postgresql@16
        12345 /Applications/OrbStack.app/Contents/MacOS/OrbStack Helper vmgr

        """
        let result = PortScanner.parsePsCommandLines(output)
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result[812], "node /Users/me/app/node_modules/.bin/vite --port 3000")
        XCTAssertEqual(result[4521], "/opt/homebrew/opt/postgresql@16/bin/postgres -D /opt/homebrew/var/postgresql@16")
        XCTAssertEqual(result[12345], "/Applications/OrbStack.app/Contents/MacOS/OrbStack Helper vmgr")
    }

    func testSkipsMalformedLines() {
        let output = """
        99999
        abc def
           \t
        77\tpython3 -m http.server
        """
        let result = PortScanner.parsePsCommandLines(output)
        XCTAssertEqual(result, [77: "python3 -m http.server"])
    }

    func testEmptyOutput() {
        XCTAssertEqual(PortScanner.parsePsCommandLines(""), [:])
    }

    func testLsofArgumentsSelectListeningTCPInFieldMode() {
        XCTAssertEqual(PortScanner.lsofPath, "/usr/sbin/lsof")
        XCTAssertTrue(PortScanner.lsofArguments.contains("-sTCP:LISTEN"))
        XCTAssertTrue(PortScanner.lsofArguments.contains("-FpcLn"))
        XCTAssertTrue(PortScanner.lsofArguments.contains("-nP"))
    }

    func testLsofDiagnosticWithoutRowsCannotConfirmAFreePort() throws {
        let empty = ProcessRunner.Output(status: 1, stdout: "", stderr: "")
        XCTAssertEqual(try PortScanner.listeners(from: empty), [])
        let failed = ProcessRunner.Output(status: 1, stdout: "", stderr: "could not inspect process table")
        XCTAssertThrowsError(try PortScanner.listeners(from: failed))
        let partial = ProcessRunner.Output(status: 1, stdout: "p42\ncnode\nn127.0.0.1:3000\n", stderr: "partial output")
        XCTAssertEqual(try PortScanner.listeners(from: partial).map(\.port), [3000])
    }

    /// lsof returns nothing inside some sandboxes; the scan must still succeed or fail with a typed error.
    func testScanDoesNotCrashWhenLsofIsRestricted() {
        do {
            let ports = try PortScanner(timeout: 5).scan()
            XCTAssertEqual(ports, ports.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) })
        } catch let error as PortScanError {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }
}
