import Foundation
import LCCCore
import XCTest
@testable import LocalhostControlCenter

/// The store runs bookmarks with Re-run's launcher and rule, and never loses the file.
/// Every test works in its own temporary folder.
@MainActor
final class BookmarksStoreTests: XCTestCase {
    private var root: URL!
    private var path: String { root.appendingPathComponent("support/bookmarks.json").path }
    private var project: URL { root.appendingPathComponent("shop") }
    private var launched: [(command: String, directory: String?)] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lcc-bookmarks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        launched = []
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func makeStore() -> BookmarksStore {
        BookmarksStore(path: path, home: root.path) { [unowned self] command, directory in
            launched.append((command, directory))
        }
    }

    func testRunsInTheSavedFolderAndKeepsChangesAcrossLaunches() throws {
        let store = makeStore()
        XCTAssertNil(store.add(command: "npm run dev", name: "shop", directory: "~/shop"))
        XCTAssertNil(store.add(command: "kubectl port-forward svc/api 8080:80", name: "", directory: ""))
        XCTAssertEqual(store.add(command: "npm run dev", name: "shop", directory: project.path), "Already in Bookmarks: shop")
        XCTAssertEqual(store.add(command: "", name: "x", directory: ""), "Type a command.")

        let shop = try XCTUnwrap(store.bookmarks.first { $0.name == "shop" })
        store.run(shop)
        XCTAssertEqual(launched.first?.command, "npm run dev")
        XCTAssertEqual(launched.first?.directory, project.path)
        XCTAssertNil(store.notice)

        store.move(shop.id, by: -1)
        XCTAssertNil(store.update(shop.id, command: "npm run dev -- --port 4000", name: "shop", directory: "~/shop"))
        let reloaded = makeStore()
        XCTAssertEqual(reloaded.bookmarks, store.bookmarks)
        XCTAssertEqual(reloaded.bookmarks.map(\.command), ["npm run dev -- --port 4000", "kubectl port-forward svc/api 8080:80"])
        XCTAssertNil(reloaded.fileNotice)

        reloaded.delete(shop.id)
        XCTAssertEqual(makeStore().bookmarks.count, 1)
    }

    func testACommandThatMayChangeAClusterIsNeverLaunched() throws {
        let store = makeStore()
        XCTAssertNil(store.add(command: "kubectl delete pod web-1", name: "", directory: ""))
        store.run(try XCTUnwrap(store.bookmarks.first))
        XCTAssertTrue(launched.isEmpty)
        XCTAssertEqual(store.notice?.text, "Copy this command and check the cluster in your terminal before running it.")
    }

    /// The hook expands aliases the app cannot see; its flag travels with the bookmark.
    func testBookmarkFromACommandRowKeepsTheHooksClusterFlag() throws {
        let store = makeStore()
        let alias = CommandEvent(command: "k delete pod web-1", exitCode: 0, durationSeconds: 12, cwd: project.path, clusterChange: true)
        let record = CommandRecord(event: alias)
        XCTAssertFalse(ShellCommand.containsClusterChange(alias.command))

        store.prepare(record)
        let draft = try XCTUnwrap(store.draft)
        XCTAssertEqual(draft.command, "k delete pod web-1")
        XCTAssertEqual(draft.directory, project.path)
        XCTAssertTrue(draft.clusterChange)
        XCTAssertNil(store.add(command: draft.command, name: "", directory: draft.directory ?? "", clusterChange: draft.clusterChange))

        let bookmark = try XCTUnwrap(store.bookmarks.first)
        XCTAssertTrue(bookmark.requiresTerminalReview)
        store.run(bookmark)
        XCTAssertTrue(launched.isEmpty)
        XCTAssertTrue(makeStore().bookmarks.first?.requiresTerminalReview == true, "the flag is saved")

        // Bookmarking the same command again points at the saved one.
        store.draft = nil
        store.prepare(record)
        XCTAssertNil(store.draft)
        XCTAssertEqual(store.notice, BookmarksStore.Notice(text: "Already in Bookmarks: k delete pod web-1", isProblem: false))
    }

    func testMissingFolderIsReportedAndNothingRuns() throws {
        let runDirectory = root.appendingPathComponent("run").path
        let store = BookmarksStore(path: path, home: root.path) { command, directory in
            try TerminalLauncher.run(command, in: directory, runDirectory: runDirectory) { _ in
                XCTFail("Opened Terminal for a missing folder")
                return false
            }
        }
        XCTAssertNil(store.add(command: "npm run dev", name: "", directory: "~/gone"))
        store.run(try XCTUnwrap(store.bookmarks.first))
        XCTAssertEqual(store.notice?.text, "Not run: the folder “~/gone” is unavailable. Edit the bookmark to change it.")
        XCTAssertEqual(store.notice?.isProblem, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: runDirectory))
    }

    func testCorruptFileIsKeptAsideWithANoticeAndTheListStartsEmpty() throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: URL(fileURLWithPath: path))

        let store = makeStore()
        XCTAssertTrue(store.bookmarks.isEmpty)
        let notice = try XCTUnwrap(store.fileNotice)
        XCTAssertTrue(notice.hasPrefix("Could not read bookmarks.json. It was kept as bookmarks.json.corrupt-"), notice)
        let folder = (path as NSString).deletingLastPathComponent
        let kept = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: folder).first { $0.hasPrefix("bookmarks.json.corrupt-") })

        XCTAssertNil(store.add(command: "npm test", name: "", directory: ""))
        XCTAssertEqual(makeStore().bookmarks.map(\.command), ["npm test"])
        XCTAssertEqual(try String(contentsOfFile: (folder as NSString).appendingPathComponent(kept), encoding: .utf8), "{ not json")
    }

    func testUnreadableFileIsNeverWrittenOver() throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let store = makeStore()
        XCTAssertEqual(store.fileNotice?.hasPrefix("Changes are not saved: could not read bookmarks.json."), true)
        XCTAssertNil(store.add(command: "npm test", name: "", directory: ""))
        XCTAssertEqual(store.bookmarks.count, 1, "kept in memory")
        var isFolder: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue)
    }

    func testExportIsPrivateAndImportMergesWithoutDuplicates() throws {
        let store = makeStore()
        XCTAssertNil(store.add(command: "npm run dev", name: "shop", directory: "~/shop"))
        XCTAssertNil(store.add(command: "curl -H 'Authorization: Bearer abc123' localhost:3000", name: "", directory: ""))
        let export = root.appendingPathComponent("exported bookmarks.json")
        store.exportBookmarks(to: export)
        XCTAssertEqual(store.notice, BookmarksStore.Notice(text: "Exported 2 bookmarks to exported bookmarks.json.", isProblem: false))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: export.path)[.posixPermissions] as? Int, 0o600)

        let other = BookmarksStore(path: root.appendingPathComponent("other/bookmarks.json").path, home: root.path) { _, _ in }
        XCTAssertNil(other.add(command: "make serve", name: "", directory: ""))
        XCTAssertNil(other.add(command: "npm run dev", name: "shop", directory: project.path))
        other.importBookmarks(from: export)
        XCTAssertEqual(other.notice, BookmarksStore.Notice(text: "Imported 1 bookmark. 1 was already saved.", isProblem: false))
        XCTAssertEqual(other.bookmarks.map(\.command), ["npm run dev", "make serve", "curl -H 'Authorization: Bearer abc123' localhost:3000"])

        let notBookmarks = root.appendingPathComponent("package.json")
        try Data(#"{"name": "shop"}"#.utf8).write(to: notBookmarks)
        other.importBookmarks(from: notBookmarks)
        XCTAssertEqual(other.notice?.text, "Could not import: package.json is not a bookmarks file.")
        XCTAssertEqual(other.bookmarks.count, 3)
    }
}
