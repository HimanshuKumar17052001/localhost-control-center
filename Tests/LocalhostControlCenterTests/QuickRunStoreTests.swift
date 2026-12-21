import Foundation
import LCCCore
import XCTest
@testable import LocalhostControlCenter

/// The run box against a real shell: what it runs, what it hands to the terminal, and
/// what it only lets the user copy.
@MainActor
final class QuickRunStoreTests: XCTestCase {
    private static let shell = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("shell")
    private static let hook = shell.appendingPathComponent("lcc.zsh").path
    private static let guardFolder: String = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lcc-guard-\(getpid())").path
        try? ClusterGuard.install(script: shell.appendingPathComponent("lcc-guard.zsh"), hook: shell.appendingPathComponent("lcc.zsh"), into: folder)
        return folder
    }()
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

    override class func tearDown() {
        try? FileManager.default.removeItem(atPath: guardFolder)
        super.tearDown()
    }

    private var records: String { (folder as NSString).appendingPathComponent("runs.json") }

    private func makeStore() -> QuickRunStore {
        let store = QuickRunStore(hook: QuickRunStoreTests.hook, guardFolder: QuickRunStoreTests.guardFolder, terminal: { [unowned self] command, _ in inTerminal.append(command) }, records: records)
        store.onFinished = { [unowned self] in finished.append($0) }
        store.open(folder: folder)
        return store
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(condition())
    }

    /// The app ended without stopping a command (a force quit): the next launch finds it,
    /// with all it started, and can stop it or leave it be. Nothing else is touched.
    func testACommandLeftRunningIsFoundAndStopped() async throws {
        let before = makeStore()
        before.command = "sleep 120 & sleep 121; wait"
        before.start()
        try await waitUntil { LeftOverRuns.load(from: self.records).count == 1 }
        let record = try XCTUnwrap(LeftOverRuns.load(from: records).first)
        try await waitUntil { LeftOverRuns.members(of: record).count >= 3 }

        // The next launch, while the first one's process is still there.
        let after = makeStore()
        XCTAssertTrue(after.findLeftOver())
        XCTAssertEqual(after.leftOver.map(\.command), ["sleep 120 & sleep 121; wait"])
        let processes = LeftOverRuns.members(of: record)
        after.stopLeftOver(record.key)
        try await waitUntil { processes.allSatisfy { kill($0, 0) != 0 } && after.leftOver.isEmpty }
        XCTAssertFalse(FileManager.default.fileExists(atPath: records), "nothing left to find")
        try await waitUntil { before.runningCount == 0 }

        // Kept: it goes on, and is not found again.
        let again = makeStore()
        again.command = "sleep 122"
        again.start()
        try await waitUntil { LeftOverRuns.load(from: self.records).count == 1 }
        let kept = try XCTUnwrap(LeftOverRuns.load(from: records).first)
        let next = makeStore()
        XCTAssertTrue(next.findLeftOver())
        next.keepLeftOver(kept.key)
        XCTAssertTrue(next.leftOver.isEmpty)
        XCTAssertFalse(makeStore().findLeftOver(), "kept is off the list for good")
        XCTAssertFalse(LeftOverRuns.members(of: kept).isEmpty, "and still runs")
        again.shutDown()
        try await waitUntil { LeftOverRuns.members(of: kept).isEmpty }
    }

    func testRunsACommandAndListsIt() async throws {
        let store = makeStore()
        store.command = " print one; print two; (exit 2) "
        store.start()
        XCTAssertEqual(store.runningCount, 1)
        XCTAssertEqual(store.command, "", "the field is free for the next command")
        try await waitUntil { store.runningCount == 0 }
        let run = try XCTUnwrap(store.runs.first)
        guard case .finished(2, _) = run.state else { return XCTFail("\(run.state)") }
        XCTAssertEqual(run.output.text, "one\ntwo")
        XCTAssertEqual(store.expanded, run.id)
        XCTAssertEqual(finished.map(\.command), ["print one; print two; (exit 2)"])
        XCTAssertEqual(finished.first?.exitCode, 2)
        XCTAssertEqual(finished.first?.cwd, folder)

        store.runInTerminal(run.command, in: run.folder)
        XCTAssertEqual(inTerminal, ["print one; print two; (exit 2)"])
        XCTAssertFalse(store.isOpen)
    }

    /// A server keeps running while tests run beside it; each has its own output and Stop.
    func testSeveralCommandsRunAtOnce() async throws {
        let store = makeStore()
        store.command = "print server; sleep 30"
        store.start()
        let server = try XCTUnwrap(store.runs.first?.id)
        try await waitUntil { store.runs.first?.output.text == "server" }
        store.command = "print tests"
        store.start()
        XCTAssertEqual(store.runningCount, 2)
        XCTAssertEqual(store.runs.map(\.command), ["print tests", "print server; sleep 30"], "newest first")
        try await waitUntil { store.runningCount == 1 }
        XCTAssertEqual(store.runs.map(\.output.text), ["tests", "server"])
        XCTAssertTrue(store.runs[1].isRunning)
        store.remove(server)
        store.clearFinished()
        XCTAssertEqual(store.runs.map(\.id), [server], "one that runs is never taken off the list")
        store.stop(server)
        try await waitUntil { store.runningCount == 0 }
        XCTAssertEqual(store.runs.first?.state, .stopped)
        XCTAssertEqual(finished.last?.endedOnPurpose, true, "Stop is not a failure")
        XCTAssertEqual(finished.count, 2)

        store.runAgain(server)
        XCTAssertEqual(store.runs.map(\.command), ["print server; sleep 30"], "again takes its place")
        store.shutDown()
        try await waitUntil { store.runningCount == 0 }
    }

    /// A bookmark's Run: it starts here in its folder and the box goes there. Run again
    /// while it runs shows it rather than starting a second one. It goes on with the box
    /// closed until stopped, and Bookmarks hears what runs.
    func testABookmarkRunsHereOnceAndGoesOnUntilStopped() async throws {
        let store = makeStore()
        var running: [Set<RunningCommand>] = []
        store.onRunningChange = { running.append($0) }
        let shop = (folder as NSString).appendingPathComponent("shop")
        try FileManager.default.createDirectory(atPath: shop, withIntermediateDirectories: true)
        let command = "print up; sleep 30"
        let key = RunningCommand(command: command, folder: shop)

        store.close()
        store.run(command, in: shop)
        XCTAssertTrue(store.isOpen, "the box opens with its output")
        XCTAssertEqual(store.folder, shop)
        XCTAssertEqual(store.runningCount, 1)
        XCTAssertEqual(running.last, [key])
        let id = try XCTUnwrap(store.runs.first?.id)
        XCTAssertEqual(store.expanded, id)
        try await waitUntil { store.runs.first?.output.text == "up" }

        store.close()
        store.toggleOutput(id)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(store.runningCount, 1, "closing the box leaves it running")
        store.run(command, in: shop)
        XCTAssertEqual(store.runs.map(\.id), [id], "not started twice")
        XCTAssertEqual(store.expanded, id)
        XCTAssertTrue(store.isOpen)

        store.close()
        store.toggleOutput(id)
        store.showOutput(command, in: shop)
        XCTAssertEqual(store.expanded, id)
        XCTAssertTrue(store.isOpen)

        store.stop(command, in: folder)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(store.runningCount, 1, "the same command in another folder is another one")
        store.stop(command, in: shop)
        try await waitUntil { store.runningCount == 0 }
        XCTAssertEqual(store.runs.first?.state, .stopped)
        XCTAssertEqual(running.last, [])
        XCTAssertTrue(inTerminal.isEmpty, "never a terminal window")

        // One that needs a terminal is refused here, with the terminal offered.
        store.run("vim notes.txt", in: folder)
        XCTAssertEqual(store.refused?.message, "vim needs a real terminal window.")
        XCTAssertEqual(store.refused?.terminal, true)
        XCTAssertEqual(store.folder, shop, "the box stays where it was")
        XCTAssertEqual(store.runs.count, 1)

        // Ended, it starts again.
        store.run(command, in: shop)
        XCTAssertNil(store.refused)
        XCTAssertEqual(store.runningCount, 1)
        XCTAssertEqual(store.runs.count, 2)

        // A command half typed in the field keeps the folder it was meant for.
        let api = (shop as NSString).appendingPathComponent("api")
        try FileManager.default.createDirectory(atPath: api, withIntermediateDirectories: true)
        store.command = "rm -rf bui"
        store.run("sleep 31", in: api)
        XCTAssertEqual(store.runningCount, 2)
        XCTAssertEqual(store.folder, shop)
        XCTAssertEqual(store.command, "rm -rf bui")
        store.shutDown()
        try await waitUntil { store.runningCount == 0 }
    }

    /// A bookmark still running from before a force quit counts as running: Run doesn't
    /// start a second one, and the bookmark's Stop ends the one left over.
    func testABookmarkLeftRunningIsNotStartedTwice() async throws {
        let before = makeStore()
        let command = "sleep 124"
        before.run(command, in: folder)
        try await waitUntil { LeftOverRuns.load(from: self.records).count == 1 }
        let record = try XCTUnwrap(LeftOverRuns.load(from: records).first)
        try await waitUntil { LeftOverRuns.members(of: record).count >= 2 }

        // The next launch, while the first one's command still runs.
        let after = makeStore()
        var running: Set<RunningCommand> = []
        after.onRunningChange = { running = $0 }
        XCTAssertTrue(after.findLeftOver())
        XCTAssertEqual(running, [RunningCommand(command: command, folder: folder)])
        after.run(command, in: folder)
        XCTAssertTrue(after.runs.isEmpty, "not started a second time")
        XCTAssertTrue(after.isOpen)

        let processes = LeftOverRuns.members(of: record)
        after.stop(command, in: folder)
        try await waitUntil { processes.allSatisfy { kill($0, 0) != 0 } && after.leftOver.isEmpty }
        XCTAssertEqual(running, [])
        try await waitUntil { before.runningCount == 0 }
        XCTAssertTrue(inTerminal.isEmpty)
    }

    /// With the panel closed nobody reads the output, and drawing it costs.
    func testOutputWaitsWhileNobodySeesIt() async throws {
        let store = makeStore()
        var visible = false
        store.isVisible = { visible }
        store.command = "print one; sleep 30"
        store.start()
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(store.runs.first?.output.text, "")
        visible = true
        store.catchUp()
        XCTAssertEqual(store.runs.first?.output.text, "one")
        visible = false
        store.stop(store.runs[0].id)
        try await waitUntil { store.runningCount == 0 }
        XCTAssertEqual(store.runs.first?.output.text, "one")
    }

    func testTheListStaysShortAndTheNumberOfRunsIsLimited() async throws {
        let store = makeStore()
        for number in 1...10 {
            store.command = "print \(number)"
            store.start()
            try await waitUntil { store.runningCount == 0 }
        }
        XCTAssertEqual(store.runs.count, QuickRunStore.maxKept)
        XCTAssertEqual(store.runs.first?.command, "print 10")
        for _ in 1...QuickRunStore.maxRunning {
            store.command = "sleep 30"
            store.start()
        }
        store.command = "print more"
        store.start()
        XCTAssertEqual(store.runningCount, QuickRunStore.maxRunning)
        XCTAssertEqual(store.refused?.terminal, true)
        XCTAssertEqual(store.command, "print more", "still there")
        store.shutDown()
        try await waitUntil { store.runningCount == 0 }
    }

    func testAClusterChangeNeitherRunsNorReachesTheTerminal() {
        let store = makeStore()
        store.command = "kubectl delete pod web-1"
        store.start()
        XCTAssertEqual(store.refused?.terminal, false)
        XCTAssertEqual(store.refused?.command, "kubectl delete pod web-1")
        XCTAssertEqual(store.command, "kubectl delete pod web-1", "still there to copy or change")
        store.runInTerminal("kubectl delete pod web-1", in: folder)

        XCTAssertEqual(store.runs, [])
        XCTAssertEqual(inTerminal, [])
        XCTAssertEqual(finished, [])
    }

    func testAPickedSuggestionBringsItsFolderAndWaitsForRun() {
        let store = makeStore()
        store.bookmarks = { [CommandSuggestion(command: "npm run dev", name: "Shop", folder: "/shop", isBookmark: true)] }
        store.command = "npm"
        store.pick(store.suggestions[0])
        XCTAssertEqual(store.command, "npm run dev")
        XCTAssertEqual(store.folder, "/shop")
        XCTAssertEqual(store.runs, [])
        store.command = "npm\nrun"
        XCTAssertEqual(store.suggestions, [], "a block of lines is not completed")

        store.command = "ls"
        store.pick(CommandSuggestion(command: String(repeating: "a\n", count: 300), name: "Long", folder: "/usr", isBookmark: true))
        XCTAssertEqual([store.command, store.folder], ["ls", "/shop"], "too long: nor does its folder come alone")
        XCTAssertNotNil(store.refused)
    }

    // MARK: - Folders

    private func makeFolders(_ names: String...) throws {
        for name in names { try FileManager.default.createDirectory(atPath: folder + "/" + name, withIntermediateDirectories: true) }
    }

    func testStartsAtHomeAndFollowsCd() async throws {
        try makeFolders("api/src", "My Docs")
        let store = QuickRunStore(home: folder, hook: QuickRunStoreTests.hook, guardFolder: QuickRunStoreTests.guardFolder, terminal: { _, _ in }, records: records)
        XCTAssertEqual(store.folder, folder)
        for (command, expected) in [("cd api", "/api"), ("cd src/", "/api/src"), ("cd ../..", ""), ("cd My\\ Docs", "/My Docs"), ("cd", "")] {
            store.command = command
            store.start()
            XCTAssertEqual(store.folder, folder + expected, command)
            XCTAssertEqual(store.command, "")
        }
        XCTAssertEqual(store.runs, [], "no shell is needed for it")
        store.command = "cd nowhere"
        store.start()
        XCTAssertEqual(store.folder, folder)
        XCTAssertEqual(store.command, "cd nowhere")
        XCTAssertNotNil(store.refused)

        // Part of a longer command, or one only the shell knows: the box goes along.
        store.command = "cd api && print in"
        store.start()
        XCTAssertNil(store.refused)
        try await waitUntil { store.runningCount == 0 }
        XCTAssertTrue(store.folder.hasSuffix("/api"), store.folder)
        XCTAssertEqual(store.runs.first?.folder, folder, "Again runs it where it ran")

        // Not when the user has gone elsewhere meanwhile.
        store.command = "sleep 0.5; cd src"
        store.start()
        store.open(folder: "/usr")
        try await waitUntil { store.runningCount == 0 }
        XCTAssertEqual(store.folder, "/usr")
    }

    func testLookingThroughFolders() async throws {
        try makeFolders("api/src", "web", ".git")
        let store = QuickRunStore(home: folder, hook: QuickRunStoreTests.hook, guardFolder: QuickRunStoreTests.guardFolder, terminal: { _, _ in }, records: records)
        let home = folder
        store.places = { [.init(title: "Home", path: home, kind: .home), .init(title: "~/web", path: home + "/web", kind: .recent), .init(title: "feat · shop", path: "/trees/feat", kind: .worktree)] }
        store.browse()
        try await waitUntil { store.listing?.folder == home }
        XCTAssertEqual(store.entries.map(\.kind), [.up, .inside, .inside, .recent, .worktree], "home is where it is, so it is not offered")
        XCTAssertEqual(store.entries.dropFirst().map(\.title), ["api", "web", "~/web", "feat · shop"])
        store.go(to: store.entries[1])
        XCTAssertEqual(store.folder, home + "/api")
        XCTAssertTrue(store.isBrowsing, "open for the next step")
        try await waitUntil { store.listing?.folder == home + "/api" }
        XCTAssertEqual(store.entries.prefix(3).map(\.title), [(home as NSString).lastPathComponent, "src", "~/web"], "up is home here, so home is not listed twice")

        store.folderQuery = "feat"
        XCTAssertEqual(store.entries.map(\.title), ["feat · shop"])
        store.goToTyped()
        XCTAssertEqual(store.folder, "/trees/feat")
        XCTAssertFalse(store.isBrowsing, "a jump is where the user wanted to be")

        store.browse()
        store.folderQuery = "~/api/s"
        try await waitUntil { store.listing?.folder == home + "/api" }
        XCTAssertEqual(store.entries.map(\.path), [home + "/api/src"])
        store.goToTyped()
        XCTAssertEqual(store.folder, home + "/api/src")
        store.folderQuery = "zzz"
        store.goToTyped()
        XCTAssertNotNil(store.refused)
    }

    func testTypingCdCompletesFolders() async throws {
        try makeFolders("My Docs/in", "web")
        let store = QuickRunStore(home: folder, hook: QuickRunStoreTests.hook, guardFolder: QuickRunStoreTests.guardFolder, terminal: { _, _ in }, records: records)
        store.command = "cd m"
        try await waitUntil { store.listing != nil }
        XCTAssertEqual(store.completions.map(\.command), ["cd My\\ Docs/"])
        store.complete(with: store.completions[0].command)
        try await waitUntil { store.listing?.folder.hasSuffix("My Docs") == true }
        XCTAssertEqual(store.completions.map(\.command), ["cd My\\ Docs/in/"])
        store.command = "npm"
        XCTAssertTrue(store.completions.isEmpty)
    }

    // MARK: - Bookmarks

    func testACommandIsBookmarkedWithItsFolderInOneClick() async throws {
        let bookmarks = BookmarksStore(path: folder + "/bookmarks.json", home: folder, launch: { _, _ in })
        let store = makeStore()
        var shown = 0
        store.isBookmarked = { bookmarks.has($0, in: $1) }
        store.saveBookmark = { bookmarks.add(command: $0, name: "", directory: $1) }
        store.showBookmarks = { shown += 1 }
        store.command = "print x"
        store.start()
        let run = try XCTUnwrap(store.runs.first)
        XCTAssertFalse(store.isBookmarked(run.command, run.folder))
        store.bookmark(run)
        XCTAssertEqual(bookmarks.bookmarks.map(\.command), ["print x"])
        XCTAssertEqual(bookmarks.bookmarks.map(\.directory), [folder])
        XCTAssertTrue(store.isBookmarked(run.command, run.folder))
        store.bookmark(run)
        XCTAssertEqual(bookmarks.bookmarks.count, 1)
        XCTAssertEqual(shown, 1, "a saved one is shown, never removed by a second click")
        XCTAssertFalse(bookmarks.has("print x", in: "/elsewhere"))
        try await waitUntil { store.runningCount == 0 }
    }
}
