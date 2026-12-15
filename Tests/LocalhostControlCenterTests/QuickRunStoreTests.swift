import Foundation
import LCCCore
import XCTest
@testable import LocalhostControlCenter

/// The run box against a real shell: what it runs, what it hands to the terminal, and
/// what it only lets the user copy.
@MainActor
final class QuickRunStoreTests: XCTestCase {
    private static let hook = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("shell/lcc.zsh").path
    private var folder = ""
    private var inTerminal: [String] = []
    private var finished: [CommandEvent] = []

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lcc-quickrun-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        inTerminal = []
        finished = []
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(atPath: folder) }

    private func makeStore() -> QuickRunStore {
        let store = QuickRunStore(hook: QuickRunStoreTests.hook, terminal: { [unowned self] command, _ in inTerminal.append(command) })
        store.onFinished = { [unowned self] in finished.append($0) }
        store.open(folder: folder)
        return store
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(condition())
    }

    func testRunsACommandAndListsIt() async throws {
        let store = makeStore()
        store.command = " print one; print two; (exit 2) "
        store.start()
        XCTAssertTrue(store.isRunning)
        XCTAssertEqual(store.command, "", "the field is free for the next command")
        try await waitUntil { !store.isRunning }
        guard case .finished(2, _) = store.phase else { return XCTFail("\(store.phase)") }
        XCTAssertEqual(store.output.text, "one\ntwo")
        XCTAssertEqual(finished.map(\.command), ["print one; print two; (exit 2)"])
        XCTAssertEqual(finished.first?.exitCode, 2)
        XCTAssertEqual(finished.first?.cwd, folder)

        store.runInTerminal()
        XCTAssertEqual(inTerminal, ["print one; print two; (exit 2)"])
    }

    func testAClusterChangeNeitherRunsNorReachesTheTerminal() {
        let store = makeStore()
        store.command = "kubectl delete pod web-1"
        store.start()
        guard case .refused(_, terminal: false, copy: true) = store.phase else { return XCTFail("\(store.phase)") }
        XCTAssertEqual(store.command, "kubectl delete pod web-1", "still there to copy or change")
        store.runInTerminal()
        XCTAssertEqual(inTerminal, [])
        XCTAssertEqual(finished, [])
    }

    func testStopIsNotAFailure() async throws {
        let store = makeStore()
        store.command = "print up; sleep 30"
        store.start()
        try await waitUntil { store.output.text == "up" }
        store.stop()
        try await waitUntil { store.phase == .stopped }
        XCTAssertEqual(finished.first?.endedOnPurpose, true)
        store.clearResult()
        XCTAssertEqual(store.phase, .idle)
    }

    func testAPickedSuggestionBringsItsFolderAndWaitsForRun() {
        let store = makeStore()
        store.bookmarks = { [CommandSuggestion(command: "npm run dev", name: "Shop", folder: "/shop", isBookmark: true)] }
        store.command = "npm"
        store.pick(store.suggestions[0])
        XCTAssertEqual(store.command, "npm run dev")
        XCTAssertEqual(store.folder, "/shop")
        XCTAssertEqual(store.phase, .idle)
    }
}
