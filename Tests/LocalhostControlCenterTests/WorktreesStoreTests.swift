import Foundation
import LCCCore
import XCTest
@testable import LocalhostControlCenter

/// The store against a real repository in a temporary home: it finds worktrees, keeps
/// them across launches, and removes one only after the dialog's yes.
@MainActor
final class WorktreesStoreTests: XCTestCase {
    private var root = ""
    private var git: GitTool!
    private var trashed: [String] = []
    private var shop: String { root + "/shop" }
    private var file: String { root + "/support/worktrees.json" }

    override func setUpWithError() throws {
        git = try XCTUnwrap(GitTool.find(), "git is needed to run these tests")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lcc-worktrees-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("shop"), withIntermediateDirectories: true)
        root = try XCTUnwrap(WorktreeScanner.realPath(folder.path))
        try git.run(["init", "-q", "-b", "main"], in: shop)
        try git.run(["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "first"], in: shop)
        trashed = []
    }

    override func tearDownWithError() throws {
        if !root.isEmpty { try FileManager.default.removeItem(atPath: root) }
    }

    private func makeStore(folders: [String]) -> WorktreesStore {
        let root = root
        let store = WorktreesStore(git: git, path: file, home: root, trash: { path in
            try FileManager.default.moveItem(atPath: path, toPath: root + "/trash")
        })
        store.folders = { folders }
        return store
    }

    func testMakesFindsAndRemembersAWorktree() async throws {
        let store = makeStore(folders: [shop])
        await store.refresh(statuses: true)
        XCTAssertFalse(store.isShown, "one folder is not a worktree")
        XCTAssertEqual(store.known, [shop + "/.git"])

        let repo = try XCTUnwrap(WorktreeScanner.list(commonDirectory: shop + "/.git", git: git))
        let noName = await store.create(branch: " ", folder: "", start: "main", in: repo)
        XCTAssertEqual(noName, "Type a branch name.")
        let taken = await store.create(branch: "feat", folder: "~/shop", start: "main", in: repo)
        XCTAssertEqual(taken, "~/shop already exists. Pick another folder.")
        let made = await store.create(branch: "feat", folder: "~/shop-feat/", start: "main", in: repo)
        XCTAssertNil(made)
        XCTAssertEqual(store.repos.first?.worktrees.map(\.title), ["main", "feat"])
        XCTAssertEqual(store.notice, WorktreesStore.Notice(text: "Created feat in ~/shop-feat.", isProblem: false))
        XCTAssertNil(store.busy)
        XCTAssertEqual(store.owner(of: shop + "-feat/src"), shop + "-feat")

        // The next launch lists it with nothing running there.
        let later = makeStore(folders: [])
        await later.refresh(statuses: true)
        XCTAssertEqual(later.repos, store.repos)
        XCTAssertEqual(later.statuses, [:], "no row shows them yet")
        later.rowAppeared(shop)
        await later.refresh(statuses: true)
        XCTAssertEqual(Array(later.statuses.keys), [shop], "only the rows in the list are checked")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int, 0o600)
    }

    func testRemovesOnlyAfterAYesAndNeverWhileInUse() async throws {
        let feat = shop + "-feat"
        try git.run(["worktree", "add", "-q", "-b", "feat", feat], in: shop)
        let store = makeStore(folders: [shop])
        await store.refresh(statuses: false)
        let repo = try XCTUnwrap(store.repos.first)
        let tree = try XCTUnwrap(repo.worktrees.last)
        var asked = 0

        store.running = { [feat: ["Claude Code"]] }
        await store.removeNow(tree, in: repo) { _ in asked += 1; return .remove }
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(store.notice?.text, "Claude Code is running in feat. Stop it first.")

        store.running = { [:] }
        await store.removeNow(tree, in: repo) { _ in asked += 1; return .cancel }
        XCTAssertEqual(asked, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: feat))

        // An agent that starts while the dialog is open still keeps it.
        await store.removeNow(tree, in: repo) { _ in store.running = { [feat: ["Codex"]] }; return .remove }
        XCTAssertEqual(store.notice?.text, "Not removed: Codex is running in feat. Stop it first.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: feat))

        store.running = { [:] }
        await store.removeNow(tree, in: repo) { _ in .remove }
        XCTAssertEqual(store.notice?.text, "Moved feat to the Trash. The branch is still there.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: feat))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root + "/trash/.git"))
        XCTAssertTrue(store.repos.isEmpty)
    }

    func testCarriesEnvFilesOverAndDeletesAMergedBranchWhenAsked() async throws {
        try Data(".env\n".utf8).write(to: URL(fileURLWithPath: shop + "/.git/info/exclude"))
        try Data("A=1\n".utf8).write(to: URL(fileURLWithPath: shop + "/.env"))
        let store = makeStore(folders: [shop])
        let repo = try XCTUnwrap(WorktreeScanner.list(commonDirectory: shop + "/.git", git: git))
        let files = await store.filesToCopy(in: repo)
        XCTAssertEqual(files, [".env"])
        let problem = await store.create(branch: "feat", folder: shop + "-feat", start: "main", files: files, in: repo)
        XCTAssertNil(problem)
        XCTAssertTrue(FileManager.default.fileExists(atPath: shop + "-feat/.env"))

        let feat = try XCTUnwrap(store.repos.first?.worktrees.last)
        store.rowAppeared(feat.path)
        await store.refresh(statuses: true)
        XCTAssertEqual(store.merged, [:], "made a minute ago is not merged")
        await store.setLocked(true, feat, in: repo)
        XCTAssertNotNil(store.repos.first?.worktrees.last?.lockReason)
        await store.setLocked(false, feat, in: repo)

        for (folder, branch) in [(shop + "-feat", "feat")] {
            try git.run(["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "more"], in: folder)
            try git.run(["merge", "-q", "--ff-only", branch], in: shop)
        }
        store.refreshNow()
        await store.refresh(statuses: true)
        for _ in 0..<50 where store.merged.isEmpty { try await Task.sleep(nanoseconds: 50_000_000); await store.refresh(statuses: true) }
        XCTAssertEqual(store.merged, [feat.path: "main"])
        await store.removeNow(feat, in: repo) { removal in
            XCTAssertEqual(removal.mergedInto, "main")
            XCTAssertEqual(removal.status?.ignored, [".env"])
            return .removeWithBranch
        }
        XCTAssertTrue(try XCTUnwrap(store.notice?.text).hasPrefix("Moved feat to the Trash. Deleted its branch too (it was at "), store.notice?.text ?? "")
        XCTAssertEqual(NewWorktree.branches(commonDirectory: shop + "/.git", git: git), ["main"])
    }

    func testCleanUpAsksFirstAndSaysWhatItDid() async throws {
        for name in ["a", "b"] {
            try git.run(["worktree", "add", "-q", "-b", name, shop + "-" + name], in: shop)
            try FileManager.default.removeItem(atPath: shop + "-" + name)
        }
        let store = makeStore(folders: [shop])
        await store.refresh(statuses: false)
        XCTAssertEqual(store.repos.first?.gone.count, 2)
        await store.forgetGone(in: store.repos) { XCTAssertEqual($0, 2); return false }
        XCTAssertEqual(store.repos.first?.gone.count, 2)
        await store.forgetGone(in: store.repos) { _ in true }
        XCTAssertEqual(store.notice?.text, "Git forgot 2 worktrees.")
        XCTAssertTrue(store.repos.isEmpty)
    }

    func testRemembersTheLastAppAFolderWasOpenedIn() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "lcc-folder-opener-tests"))
        defer { defaults.removePersistentDomain(forName: "lcc-folder-opener-tests") }
        let apps = ["a.editor", "a.terminal"].map { FolderApp(bundleIdentifier: $0, name: $0, url: URL(fileURLWithPath: "/")) }
        XCTAssertEqual(FolderOpener.preferred(apps, defaults: defaults)?.id, "a.editor")
        FolderOpener.remember(apps[1], defaults: defaults)
        XCTAssertEqual(FolderOpener.preferred(apps, defaults: defaults)?.id, "a.terminal")
        XCTAssertEqual(FolderOpener.preferred([apps[0]], defaults: defaults)?.id, "a.editor", "an app that is gone is not offered")
        XCTAssertNil(FolderOpener.preferred([], defaults: defaults))
    }
}
