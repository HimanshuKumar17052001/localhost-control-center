import XCTest
@testable import LCCCore

final class ProdCheckTests: XCTestCase {
    func testProdCheckFileIsWrittenOnlyWhileOn() throws {
        XCTAssertEqual(ProdCheckFile.contents(contexts: ["prod-eks", "arn:aws:eks:x:1:cluster/a", ""]), "on\narn:aws:eks:x:1:cluster/a\nprod-eks\n")
        XCTAssertEqual(ProdCheckFile.contents(contexts: []), "on\n")
        let directory = try TestSupport.makeShortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = directory + "/sub/prod-check"
        XCTAssertNil(ProdCheckFile.sync(enabled: true, contexts: ["prod-eks"], path: path))
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "on\nprod-eks\n")
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue, 0o600)
        XCTAssertNil(ProdCheckFile.sync(enabled: false, contexts: ["prod-eks"], path: path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertNil(ProdCheckFile.sync(enabled: false, contexts: [], path: path), "removing a missing file is fine")
    }

    func testTheHookReadsTheFileTheAppWrites() {
        XCTAssertEqual(AppPaths(homeDirectory: "/Users/me").prodCheckPath, "/Users/me/Library/Application Support/LocalhostControlCenter/prod-check")
    }
}
