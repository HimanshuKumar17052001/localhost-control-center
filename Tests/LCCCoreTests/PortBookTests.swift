import XCTest
@testable import LCCCore

final class PortBookTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_733_900_000)

    func testLabels() {
        var book = PortBook()
        XCTAssertTrue(book.setLabel("  shop frontend ", for: 3000))
        XCTAssertEqual(book.label(for: 3000), "shop frontend")
        XCTAssertFalse(book.setLabel("shop frontend", for: 3000))
        XCTAssertTrue(book.setLabel("", for: 3000))
        XCTAssertNil(book.label(for: 3000))
    }

    func testRecordsHoldersAndRecentlyFreed() {
        var book = PortBook()
        let node = ListeningPort(pid: 7, processName: "node", port: 3000, addresses: ["*"], commandLine: "node server.js --token abc")
        XCTAssertTrue(book.record([node], cwds: [7: "/Users/me/shop"], now: start))
        XCTAssertFalse(book.record([node], cwds: [7: "/Users/me/shop"], now: start.addingTimeInterval(10)), "only the timestamp moved")
        XCTAssertEqual(book.holders[3000]?.commandLine, "node server.js --token •••")
        XCTAssertEqual(book.holders[3000]?.projectName, "shop")

        XCTAssertTrue(book.recentlyFreed(listening: [3000], now: start).isEmpty)
        let freed = book.recentlyFreed(listening: [], now: start.addingTimeInterval(60))
        XCTAssertEqual(freed.map(\.port), [3000])
        XCTAssertTrue(book.recentlyFreed(listening: [], now: start.addingTimeInterval(2 * 86_400)).isEmpty)
    }

    func testRoundTripsThroughJSON() throws {
        var book = PortBook()
        book.setLabel("api", for: 8080)
        book.record([ListeningPort(pid: 1, processName: "x", port: 9000, addresses: [])], cwds: [:], now: start)
        let data = try JSONEncoder().encode(book)
        XCTAssertEqual(try JSONDecoder().decode(PortBook.self, from: data), book)
    }

    func testReadsOwnWorkingDirectory() {
        XCTAssertEqual(ProcessInfoReader.cwd(of: getpid()).map { URL(fileURLWithPath: $0).standardizedFileURL.path },
                       URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL.path)
        XCTAssertNil(ProcessInfoReader.cwd(of: 0))
    }
}
