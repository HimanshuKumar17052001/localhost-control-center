import Foundation
import XCTest
@testable import LCCCore

final class BookmarkBookTests: XCTestCase {
    private let home = "/Users/me"
    private let start = Date(timeIntervalSince1970: 1_765_800_000.75)

    func testAddCleansInputAndPutsTheNewBookmarkFirst() throws {
        var book = BookmarkBook()
        let first = try book.add(command: "  npm run dev \n", name: "  ", directory: "~/code/shop/", now: start, home: home)
        XCTAssertEqual(first.command, "npm run dev")
        XCTAssertNil(first.name, "an empty name falls back to the command")
        XCTAssertEqual(first.directory, "/Users/me/code/shop")
        XCTAssertEqual(first.displayTitle, "npm run dev")
        XCTAssertEqual(first.createdAt, Date(timeIntervalSince1970: 1_765_800_000), "whole seconds, as the file keeps them")

        let second = try book.add(command: "kubectl port-forward svc/api 8080:80", name: "api tunnel", directory: "~", home: home)
        XCTAssertEqual(second.directory, "/Users/me")
        XCTAssertEqual(second.displayTitle, "api tunnel")
        XCTAssertEqual(book.bookmarks.map(\.id), [second.id, first.id])
        XCTAssertNil(try book.add(command: "make serve", directory: "", home: home).directory, "no folder runs in the home folder")
    }

    func testAddRefusesAnEmptyCommandARelativeFolderAndAnExactDuplicate() throws {
        var book = BookmarkBook()
        XCTAssertThrowsError(try book.add(command: " \n ", home: home)) { XCTAssertEqual($0 as? BookmarkBook.Problem, .emptyCommand) }
        for folder in ["code/shop", "./shop", "~other/shop", "/tmp/a\0b"] {
            XCTAssertThrowsError(try book.add(command: "npm test", directory: folder, home: home), folder) {
                XCTAssertEqual($0 as? BookmarkBook.Problem, .relativeFolder)
            }
        }
        try book.add(command: "npm test", directory: "/Users/me/shop", home: home)
        XCTAssertThrowsError(try book.add(command: "npm test ", directory: "~/shop", home: home)) {
            XCTAssertEqual($0 as? BookmarkBook.Problem, .duplicate("npm test"))
        }
        // Another name or folder is a different bookmark.
        XCTAssertNoThrow(try book.add(command: "npm test", name: "shop tests", directory: "~/shop", home: home))
        XCTAssertNoThrow(try book.add(command: "npm test", directory: "~/other", home: home))
        XCTAssertEqual(book.bookmarks.count, 3)
    }

    func testUpdateKeepsIdentityAndRefusesToBecomeADuplicate() throws {
        var book = BookmarkBook()
        let dev = try book.add(command: "npm run dev", directory: "~/shop", clusterChange: true, now: start, home: home)
        let test = try book.add(command: "npm test", directory: "~/shop", home: home)

        try book.update(id: dev.id, command: "npm run dev -- --port 4000", name: "shop", directory: "/Users/me/shop", home: home)
        let updated = try XCTUnwrap(book.bookmarks.first { $0.id == dev.id })
        XCTAssertEqual(updated.command, "npm run dev -- --port 4000")
        XCTAssertEqual(updated.name, "shop")
        XCTAssertEqual(updated.createdAt, dev.createdAt)
        XCTAssertTrue(updated.clusterChange, "the hook's word stays when the command is edited")

        XCTAssertThrowsError(try book.update(id: test.id, command: "npm run dev -- --port 4000", name: "shop", directory: "~/shop", home: home)) {
            XCTAssertEqual($0 as? BookmarkBook.Problem, .duplicate("shop"))
        }
        XCTAssertThrowsError(try book.update(id: UUID(), command: "ls", name: nil, directory: nil, home: home)) {
            XCTAssertEqual($0 as? BookmarkBook.Problem, .notFound)
        }
        XCTAssertNoThrow(try book.update(id: test.id, command: "npm test", name: nil, directory: "~/shop", home: home), "saving unchanged is fine")
    }

    func testDeleteAndMoveKeepTheUsersOrder() throws {
        var book = BookmarkBook()
        let c = try book.add(command: "c", home: home)
        let b = try book.add(command: "b", home: home)
        let a = try book.add(command: "a", home: home)
        XCTAssertEqual(book.bookmarks.map(\.command), ["a", "b", "c"])

        XCTAssertTrue(book.move(id: c.id, by: -1))
        XCTAssertEqual(book.bookmarks.map(\.command), ["a", "c", "b"])
        XCTAssertTrue(book.move(id: a.id, by: 1))
        XCTAssertEqual(book.bookmarks.map(\.command), ["c", "a", "b"])
        XCTAssertFalse(book.move(id: c.id, by: -1), "already first")
        XCTAssertFalse(book.move(id: b.id, by: 1), "already last")
        XCTAssertFalse(book.move(id: UUID(), by: 1))

        XCTAssertTrue(book.delete(id: a.id))
        XCTAssertFalse(book.delete(id: a.id))
        XCTAssertEqual(book.bookmarks.map(\.command), ["c", "b"])
    }

    /// The same rule as Re-run in Commands: a line that may change a cluster is copied.
    func testCommandsThatMayChangeAClusterAreCopyOnly() {
        for command in ["kubectl delete pod web-1", "helm upgrade api ./chart", "cd infra && kubectl apply -f .",
                        "tsh kubectl scale deploy/api --replicas=0", "kubectl rollout undo deploy/api"] {
            XCTAssertTrue(Bookmark(command: command).requiresTerminalReview, command)
        }
        for command in ["kubectl port-forward svc/api 8080:80", "kubectl get pods -w", "npm run dev",
                        "ssh -L 5432:db:5432 bastion", "helm list -A"] {
            XCTAssertFalse(Bookmark(command: command).requiresTerminalReview, command)
        }
        // An alias the hook expanded; only its flag shows the change.
        XCTAssertTrue(Bookmark(command: "k delete pod web-1", clusterChange: true).requiresTerminalReview)
    }

    func testShownTextHidesSecretsButTheCommandIsKeptAsTyped() {
        let bookmark = Bookmark(command: "curl -H 'Authorization: Bearer abc123' --token s3cret https://api.test")
        XCTAssertFalse(bookmark.displayTitle.contains("s3cret"))
        XCTAssertFalse(bookmark.displayCommand.contains("abc123"))
        XCTAssertTrue(bookmark.command.contains("s3cret"))
        XCTAssertEqual(Bookmark(name: "deploy DB_PASSWORD=hunter2", command: "x").displayTitle, "deploy DB_PASSWORD=•••")
    }

    func testFindsASavedCommandWhateverItsName() throws {
        var book = BookmarkBook()
        try book.add(command: "npm run dev", name: "shop", directory: "/Users/me/shop", home: home)
        XCTAssertEqual(book.bookmark(running: "npm run dev ", in: "/Users/me/shop/", home: home)?.name, "shop")
        XCTAssertNil(book.bookmark(running: "npm run dev", in: "/Users/me/other", home: home))
        XCTAssertNil(book.bookmark(running: "npm run dev", in: nil, home: home))
    }

    func testMergeSkipsExactDuplicatesAndInvalidOnesAndKeepsIdsUnique() throws {
        var book = BookmarkBook()
        let mine = try book.add(command: "npm run dev", directory: "~/shop", home: home)
        let imported = [
            Bookmark(id: mine.id, command: "npm test", directory: "/Users/me/shop"),
            Bookmark(command: " npm run dev ", directory: "/Users/me/shop/", clusterChange: true),
            Bookmark(name: "named", command: "npm run dev", directory: "/Users/me/shop"),
            Bookmark(command: "  "),
            Bookmark(command: "make", directory: "relative/path"),
            Bookmark(command: "npm test", directory: "/Users/me/shop"),
        ]
        let result = book.merge(imported, home: home)

        XCTAssertEqual(result, BookmarkBook.MergeResult(added: 2, duplicates: 2, invalid: 2))
        XCTAssertEqual(book.bookmarks.map(\.command), ["npm run dev", "npm test", "npm run dev"])
        XCTAssertEqual(book.bookmarks.last?.name, "named")
        XCTAssertEqual(Set(book.bookmarks.map(\.id)).count, 3, "an imported id that clashes gets a new one")
        XCTAssertTrue(book.bookmarks[0].clusterChange, "a duplicate still passes on the hook's cluster flag")
        XCTAssertEqual(result.summary, "Imported 2 bookmarks. 2 were already saved. Skipped 2 without a command or a full folder path.")
        XCTAssertEqual(BookmarkBook.MergeResult(added: 1).summary, "Imported 1 bookmark.")
        XCTAssertEqual(BookmarkBook.MergeResult(duplicates: 1).summary, "No new bookmarks. 1 was already saved.")
    }

    func testRoundTripsThroughJSONAndReadsAHandWrittenList() throws {
        var book = BookmarkBook()
        try book.add(command: "kubectl port-forward svc/api 8080:80", name: "api", directory: "/Users/me/infra", now: start, home: home)
        try book.add(command: "k delete pod x", clusterChange: true, now: start, home: home)
        let data = try book.encoded()
        XCTAssertEqual(try BookmarkBook.decode(data), book)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("\"version\" : 1"))
        XCTAssertTrue(text.contains("\"directory\" : \"/Users/me/infra\""), "slashes are not escaped")

        let handWritten = Data(#"[{"command": "make serve"}, {"command": "npm start", "name": "web", "directory": "/srv/web"}]"#.utf8)
        let list = try BookmarkBook.decode(handWritten)
        XCTAssertEqual(list.bookmarks.map(\.command), ["make serve", "npm start"])
        XCTAssertEqual(list.bookmarks.last?.directory, "/srv/web")
        XCTAssertFalse(list.bookmarks[0].clusterChange)

        XCTAssertThrowsError(try BookmarkBook.decode(Data(#"{"bookmarks": [{"name": "no command"}]}"#.utf8)))
        XCTAssertThrowsError(try BookmarkBook.decode(Data("not json".utf8)))
    }
}

final class BookmarkFileTests: XCTestCase {
    private var root: URL!
    private var folder: URL { root.appendingPathComponent("Application Support/LocalhostControlCenter") }
    private var path: String { folder.appendingPathComponent("bookmarks.json").path }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lcc-bookmarks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func mode(_ path: String) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int)
    }

    func testMissingFileLoadsAnEmptyList() {
        XCTAssertEqual(BookmarkFile.load(from: path), .loaded(BookmarkBook()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "loading creates nothing")
    }

    func testSavedFileIsPrivateAndReplacedWhole() throws {
        var book = BookmarkBook()
        try book.add(command: "psql postgres://app:secret@localhost/app")
        try BookmarkFile.save(book, to: path)
        XCTAssertEqual(try mode(path), 0o600)
        XCTAssertEqual(try mode(folder.path), 0o700)
        XCTAssertEqual(BookmarkFile.load(from: path), .loaded(book))
        XCTAssertTrue(try String(contentsOfFile: path, encoding: .utf8).contains("app:secret@"), "the file keeps the command as typed")

        // A wider file and folder, as a copy by hand or an older build may leave them.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try book.add(command: "npm run dev")
        try BookmarkFile.save(book, to: path)
        XCTAssertEqual(try mode(path), 0o600)
        XCTAssertEqual(try mode(folder.path), 0o700)
        XCTAssertEqual(BookmarkFile.load(from: path), .loaded(book))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["bookmarks.json"], "no temporary file is left")
    }

    func testWriteFailureLeavesTheOldFileAndNoTemporaryFile() throws {
        var book = BookmarkBook()
        try book.add(command: "npm test")
        try BookmarkFile.save(book, to: path)
        let before = try Data(contentsOf: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }

        try book.add(command: "npm run dev")
        XCTAssertThrowsError(try BookmarkFile.writePrivately(try book.encoded(), to: path))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["bookmarks.json"])
    }

    func testCorruptFileIsKeptAsideAndNotOverwritten() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let garbage = Data("{\"bookmarks\": [ {\"command\": \"npm run".utf8)
        try garbage.write(to: URL(fileURLWithPath: path))
        let now = Date()

        guard case .setAside(let keptAs) = BookmarkFile.load(from: path, now: now) else {
            return XCTFail("Expected the corrupt file to be set aside")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: keptAs)), garbage)
        let name = (keptAs as NSString).lastPathComponent
        XCTAssertNotNil(name.range(of: #"^bookmarks\.json\.corrupt-\d{8}-\d{6}$"#, options: .regularExpression), name)

        // Saving now starts a new file next to the kept copy.
        var book = BookmarkBook()
        try book.add(command: "npm test")
        try BookmarkFile.save(book, to: path)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: keptAs)), garbage)

        // A second bad file in the same second does not replace the first copy.
        try Data("[".utf8).write(to: URL(fileURLWithPath: path))
        guard case .setAside(let second) = BookmarkFile.load(from: path, now: now) else {
            return XCTFail("Expected the second corrupt file to be set aside")
        }
        XCTAssertEqual(second, keptAs + "-2")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: keptAs)), garbage)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: second)), Data("[".utf8))
    }

    func testUnreadableFileIsLeftInPlace() throws {
        // A folder where the file should be cannot be read as a file.
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        guard case .unreadable = BookmarkFile.load(from: path) else {
            return XCTFail("Expected an unreadable file")
        }
        var isFolder: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue)
    }
}
