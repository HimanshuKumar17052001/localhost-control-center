import Foundation
import XCTest
@testable import LCCCore

/// Parsing and rules, then the same against a real repository in a temporary folder.
final class WorktreeTests: XCTestCase {
    // MARK: - Parsing

    func testParsesTheListWithEveryKindOfWorktree() {
        let list = GitWorktree.parseList("""
        worktree /code/shop
        HEAD b34ba79ec629053d94eaa2cac01d1936d2c98360
        branch refs/heads/main

        worktree /code/shop feat
        HEAD b34ba79ec629053d94eaa2cac01d1936d2c98360
        branch refs/heads/feat/login

        worktree /code/look
        HEAD b34ba79ec629053d94eaa2cac01d1936d2c98360
        detached
        locked on usb

        worktree /code/old
        HEAD b34ba79ec629053d94eaa2cac01d1936d2c98360
        branch refs/heads/old
        locked
        prunable gitdir file points to non-existent location

        """)
        XCTAssertEqual(list.map(\.path), ["/code/shop", "/code/shop feat", "/code/look", "/code/old"])
        XCTAssertEqual(list.map(\.title), ["main", "feat/login", "look", "old"])
        XCTAssertEqual(list.map(\.isMain), [true, false, false, false])
        XCTAssertEqual(list.map(\.lockReason), [nil, nil, "on usb", ""])
        XCTAssertEqual(list.map(\.isGone), [false, false, false, true])
        XCTAssertEqual(GitWorktree.parseList(""), [])

        let bare = GitWorktree.parseList("worktree /code/shop.git\nbare\n\nworktree /code/shop-a\nHEAD b34ba79\nbranch refs/heads/a\n")
        XCTAssertTrue(bare[0].isBare)
        let repo = WorktreeRepo(commonDirectory: "/code/shop.git", worktrees: bare)
        XCTAssertEqual(repo.folders.map(\.path), ["/code/shop-a"])
        XCTAssertTrue(repo.hasLinked)
    }

    func testRepositoryNames() {
        XCTAssertEqual(WorktreeRepo.name(commonDirectory: "/code/shop/.git"), "shop")
        XCTAssertEqual(WorktreeRepo.name(commonDirectory: "/code/shop/.bare"), "shop")
        XCTAssertEqual(WorktreeRepo.name(commonDirectory: "/code/shop.git"), "shop")
    }

    func testParsesStatusAndSaysWhatNeedsDoing() {
        let status = WorktreeStatus.parse("""
        # branch.oid b34ba79ec629053d94eaa2cac01d1936d2c98360
        # branch.head feat/login
        # branch.upstream origin/feat/login
        # branch.ab +2 -1
        1 .M N... 100644 100644 100644 aaa bbb a.txt
        2 R. N... 100644 100644 100644 aaa bbb R100 c.txt\tb.txt
        u UU N... 100644 100644 100644 100644 aaa bbb ccc d.txt
        ? new file.txt
        ! .env
        ! node_modules/
        """)
        XCTAssertEqual(status, WorktreeStatus(changed: 3, untracked: 1, conflicts: 1, ahead: 2, behind: 1, ignored: [".env", "node_modules/"]))
        XCTAssertEqual(status.summary, "1 conflict, 3 uncommitted, 2 to push, 1 to pull")
        XCTAssertNil(WorktreeStatus.parse("# branch.oid (initial)\n# branch.head main\n").summary)
        XCTAssertNil(WorktreeStatus(ahead: 0, behind: 0).summary)
    }

    func testGitsWordsWithoutItsPrefixes() {
        XCTAssertEqual(GitTool.message("Preparing worktree (checking out 'a')\nfatal: 'a' is already used by worktree at '/code/a'\n"),
                       "'a' is already used by worktree at '/code/a'.")
        XCTAssertEqual(GitTool.message("error: no space left\nhint: free some\n"), "No space left.")
        XCTAssertNil(GitTool.message("\n"))
    }

    /// /usr/bin/git opens Apple's install dialog on a Mac without the developer tools.
    func testNeverRunsTheStandInGit() {
        XCTAssertFalse(GitTool.candidates.contains("/usr/bin/git"))
        XCTAssertNil(GitTool.find { $0 == "/usr/bin/git" })
        XCTAssertEqual(GitTool.find { $0.hasPrefix("/Library") }?.path, "/Library/Developer/CommandLineTools/usr/bin/git")
    }

    // MARK: - Rules

    func testAFolderBelongsToTheDeepestWorktree() {
        let paths = ["/code/shop", "/code/shop/.claude/worktrees/fix", "/code/shop-b"]
        XCTAssertEqual(WorktreeScanner.owner(of: "/code/shop/src", among: paths), "/code/shop")
        XCTAssertEqual(WorktreeScanner.owner(of: "/code/shop/.claude/worktrees/fix/src", among: paths), "/code/shop/.claude/worktrees/fix")
        XCTAssertEqual(WorktreeScanner.owner(of: "/code/shop-b", among: paths), "/code/shop-b")
        XCTAssertNil(WorktreeScanner.owner(of: "/code/shopping", among: paths))
    }

    func testRemovalIsRefusedWhileAnythingCouldBeLost() {
        let tree = GitWorktree(path: "/code/shop-feat", head: "b34ba79", branch: "feat")
        let clean = WorktreeRemoval(worktree: tree, status: WorktreeStatus())
        XCTAssertNil(clean.refusal)

        func refusal(_ change: (inout WorktreeRemoval) -> Void) -> String? {
            var removal = clean
            change(&removal)
            return removal.refusal
        }
        XCTAssertEqual(refusal { $0.status?.untracked = 1 }, "feat has 1 uncommitted file. Commit or stash it first.")
        XCTAssertEqual(refusal { $0.status?.changed = 3 }, "feat has 3 uncommitted files. Commit or stash them first.")
        XCTAssertEqual(refusal { $0.running = ["Claude Code"] }, "Claude Code is running in feat. Stop it first.")
        XCTAssertEqual(refusal { $0.running = ["Claude Code", "node on port 3000"] }, "Claude Code and node on port 3000 are running in feat. Stop them first.")
        XCTAssertEqual(refusal { $0.unfinished = "rebase" }, "feat has an unfinished rebase. Finish or abort it first.")
        XCTAssertEqual(refusal { $0.worktree.lockReason = "on usb" }, "feat is locked (on usb). Unlock it first, in its menu.")
        XCTAssertNotNil(refusal { $0.worktree.isMain = true })
        XCTAssertNotNil(refusal { $0.hasSubmodules = true })
        XCTAssertNotNil(refusal { $0.commitsOnNoBranch = true })
        // Not checked is not clean; a folder that is gone has nothing to check.
        XCTAssertNotNil(refusal { $0.status = nil })
        XCTAssertNil(refusal { $0.status = nil; $0.worktree.isGone = true })
    }

    func testTheConfirmationSaysWhatGitWouldNot() {
        var removal = WorktreeRemoval(worktree: GitWorktree(path: "/Users/me/shop-feat", branch: "feat"),
                                      status: WorktreeStatus(ignored: ["node_modules/", "web/dist/", ".env.local"]), notPushed: 2)
        XCTAssertEqual(removal.explanation(home: "/Users/me"), """
        Its folder, ~/shop-feat, moves to the Trash. The branch feat stays, with 2 commits that are not pushed.

        Files git ignores go with it: .env.local, node_modules and web/dist. They are in no commit, so take them out of the Trash if you still need them.
        """)
        removal.status?.ignored = []
        removal.notPushed = 0
        XCTAssertEqual(removal.explanation(home: "/Users/me"), "Its folder, ~/shop-feat, moves to the Trash. The branch feat stays.")
        removal.notPushed = 2
        removal.mergedInto = "main"
        XCTAssertEqual(removal.explanation(home: "/Users/me"), "Its folder, ~/shop-feat, moves to the Trash. The branch feat stays, unless you tick the box.")
        XCTAssertEqual(WorktreeRemoval.ignoredList(["a/", "b", "c", "d", "e", "node_modules/"]), "a, b, c, d and 2 more")
    }

    func testNewFoldersFollowTheOnesThatAreThere() {
        func repo(_ common: String, _ linked: [String]) -> WorktreeRepo {
            WorktreeRepo(commonDirectory: common, worktrees: [GitWorktree(path: "/code/shop", isMain: true)] + linked.map { GitWorktree(path: $0, branch: "x") })
        }
        XCTAssertEqual(NewWorktree.folder(for: "feat/login", in: repo("/code/shop/.git", [])), "/code/shop-feat-login")
        XCTAssertEqual(NewWorktree.folder(for: "feat/login", in: repo("/code/shop/.git", ["/trees/shop-old"])), "/trees/shop-feat-login")
        XCTAssertEqual(NewWorktree.folder(for: "feat/login", in: repo("/code/shop/.git", ["/trees/shop/old"])), "/trees/shop/feat-login")
        // An agent's own worktrees are not where the user's go.
        XCTAssertEqual(NewWorktree.folder(for: "fix", in: repo("/code/shop/.git", ["/code/shop/.claude/worktrees/a"])), "/code/shop-fix")
        // A neighbour with a name of its own: still "shop-fix", not a bare "fix" among other projects.
        XCTAssertEqual(NewWorktree.folder(for: "fix", in: repo("/code/shop/.git", ["/code/hotfix"])), "/code/shop-fix")
        XCTAssertEqual(NewWorktree.folder(for: "fix", in: repo("/code/shop.git", [])), "/code/shop-fix")
        XCTAssertEqual(NewWorktree.problem(branch: ""), "Type a branch name.")
        XCTAssertNotNil(NewWorktree.problem(branch: "--force"))
        XCTAssertNotNil(NewWorktree.problem(branch: "my branch"))
        XCTAssertNil(NewWorktree.problem(branch: "feat/login"))
    }
}

/// The same code against real repositories.
final class WorktreeRepositoryTests: XCTestCase {
    private var root = ""
    private var git: GitTool!
    private var trashed: [String] = []

    private var shop: String { root + "/shop" }
    private var common: String { shop + "/.git" }

    override func setUpWithError() throws {
        git = try XCTUnwrap(GitTool.find(), "git is needed to run these tests")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lcc-worktrees-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        root = try XCTUnwrap(WorktreeScanner.realPath(folder.path))
        try FileManager.default.createDirectory(atPath: shop + "/src", withIntermediateDirectories: true)
        try git.run(["init", "-q", "-b", "main"], in: shop)
        try write("node_modules\n.env\n", to: shop + "/.gitignore")
        try write("one\n", to: shop + "/src/a.txt")
        try commit("first", in: shop)
        trashed = []
    }

    override func tearDownWithError() throws {
        if !root.isEmpty { try FileManager.default.removeItem(atPath: root) }
    }

    private func write(_ text: String, to path: String) throws {
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    private func commit(_ message: String, in folder: String) throws {
        try git.run(["add", "-A"], in: folder)
        try git.run(["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", "commit", "-q", "-m", message], in: folder)
    }

    /// Stands in for the Trash: the folder moves aside, and the test can look at it.
    private func trash(_ path: String) throws {
        try FileManager.default.moveItem(atPath: path, toPath: root + "/trash-" + (path as NSString).lastPathComponent)
        trashed.append(path)
    }

    private func scan(_ folders: [String], remembered: [String] = []) -> WorktreeScanner.Result {
        WorktreeScanner.scan(folders: folders, remembered: remembered, git: git, home: root)
    }

    private func create(_ branch: String, start: String = "main", folder: String? = nil) throws -> String {
        let path = folder ?? root + "/shop-" + NewWorktree.slug(branch)
        try NewWorktree.create(branch: branch, folder: path, start: start, commonDirectory: common, git: git, home: root)
        return path
    }

    func testFindsRepositoriesFromTheFoldersInsideThem() throws {
        // One folder only: nothing to list, but a place to make the first worktree.
        XCTAssertEqual(scan([shop + "/src"]), WorktreeScanner.Result(repos: [], known: [common]))

        let feat = try create("feat/login")
        XCTAssertEqual(feat, root + "/shop-feat-login")
        for folder in [shop + "/src", feat + "/src", feat] {
            let found = scan([folder, root, "/nowhere"])
            XCTAssertEqual(found.known, [common])
            XCTAssertEqual(found.linked, [common])
            XCTAssertEqual(found.repos.map(\.name), ["shop"])
            XCTAssertEqual(found.repos.first.map { Set($0.folders.map(\.path)) }, [shop, feat])
        }
        // Listed from memory when nothing runs there.
        XCTAssertEqual(scan([], remembered: [common, root + "/gone/.git"]).repos.count, 1)
        // Without git there is nothing, not an error.
        XCTAssertEqual(WorktreeScanner.scan(folders: [shop], remembered: [], git: nil, home: root), WorktreeScanner.Result())
    }

    /// Looking there would make macOS ask the user for access.
    func testNeverLooksInFoldersMacOSGuards() throws {
        let guarded = root + "/Documents/shop"
        try FileManager.default.createDirectory(atPath: root + "/Documents", withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: shop, toPath: guarded)
        XCTAssertNil(WorktreeScanner.locate(guarded, home: root))
        XCTAssertEqual(scan([guarded], remembered: [guarded + "/.git"]), WorktreeScanner.Result())
        // Through a link from an allowed folder, too.
        try FileManager.default.createSymbolicLink(atPath: root + "/link", withDestinationPath: guarded)
        XCTAssertNil(WorktreeScanner.locate(root + "/link", home: root))
        try FileManager.default.createSymbolicLink(atPath: root + "/docs", withDestinationPath: root + "/Documents")
        for folder in ["/Documents/x", "/docs/x"] {
            XCTAssertThrowsError(try NewWorktree.create(branch: "x", folder: root + folder, start: "main", commonDirectory: guarded + "/.git", git: git, home: root)) {
                XCTAssertTrue($0.localizedDescription.hasPrefix("macOS guards"), $0.localizedDescription)
            }
        }
    }

    func testTheHomeFoldersOwnRepositoryIsNotEveryProjects() throws {
        try git.run(["init", "-q"], in: root)
        try FileManager.default.createDirectory(atPath: root + "/notes", withIntermediateDirectories: true)
        XCTAssertNil(WorktreeScanner.locate(root + "/notes", home: root))
        XCTAssertEqual(WorktreeScanner.locate(shop, home: root)?.commonDirectory, common)
    }

    func testStatusCountsNewFilesWhateverTheConfigSays() throws {
        let feat = try create("feat")
        try git.run(["config", "status.showUntrackedFiles", "no"], in: shop)
        try write("two\n", to: feat + "/src/a.txt")
        try write("new\n", to: feat + "/b.txt")
        let tree = try XCTUnwrap(scan([shop]).repos.first?.worktrees.last)
        let status = try WorktreeScanner.status(of: tree, git: git, home: root)
        XCTAssertEqual(status?.summary, "2 uncommitted")
    }

    /// A status check must never hold the lock a commit needs.
    func testReadsTakeNoLock() throws {
        let feat = try create("feat")
        let index = common + "/worktrees/shop-feat/index"
        // Same content, newer date: git would like to refresh the index.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: feat + "/src/a.txt")
        let before = try FileManager.default.attributesOfItem(atPath: index)[.modificationDate] as? Date
        let tree = try XCTUnwrap(scan([shop]).repos.first?.worktrees.last)
        XCTAssertNil(try WorktreeScanner.status(of: tree, git: git, home: root)?.summary)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: index)[.modificationDate] as? Date, before)
    }

    func testCreateUsesABranchThatIsThereAndReportsGitsReason() throws {
        try git.run(["branch", "ready"], in: shop)
        let ready = try create("ready", start: "does-not-matter")
        XCTAssertEqual(try git.run(["branch", "--show-current"], in: ready), "ready\n")
        XCTAssertEqual(NewWorktree.branches(commonDirectory: common, git: git).sorted(), ["main", "ready"])

        XCTAssertThrowsError(try create("ready", folder: root + "/again")) { error in
            XCTAssertTrue(error.localizedDescription.contains("already"), error.localizedDescription)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root + "/again"))
        XCTAssertThrowsError(try create("x", folder: shop)) { XCTAssertTrue($0.localizedDescription.contains("already exists")) }
        XCTAssertThrowsError(try create("a..b")) { XCTAssertEqual($0.localizedDescription, "Git does not allow the branch name a..b.") }
    }

    /// A branch only the remote has is checked out and tracked, not started over from main.
    func testCreateTracksARemotesBranch() throws {
        try git.run(["clone", "-q", shop, root + "/clone"], in: root)
        try git.run(["switch", "-q", "-c", "theirs"], in: root + "/clone")
        try write("theirs\n", to: root + "/clone/t.txt")
        try commit("theirs", in: root + "/clone")
        try git.run(["remote", "add", "origin", root + "/clone"], in: shop)
        try git.run(["fetch", "-q", "origin"], in: shop)
        let path = try create("theirs")
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/t.txt"))
        XCTAssertEqual(try git.run(["rev-parse", "--abbrev-ref", "@{upstream}"], in: path), "origin/theirs\n")
    }

    func testRemoveMovesTheFolderAndKeepsTheBranch() throws {
        let feat = try create("feat")
        try write("KEY=1\n", to: feat + "/.env")
        let check = try WorktreeRemoval.check(feat, commonDirectory: common, running: [], git: git)
        XCTAssertNil(check.refusal)
        XCTAssertEqual(check.status?.ignored, [".env"])

        try WorktreeRemoval.remove(feat, commonDirectory: common, running: [], git: git, trash: trash)
        XCTAssertEqual(trashed, [feat])
        XCTAssertTrue(FileManager.default.fileExists(atPath: root + "/trash-shop-feat/.env"), "recoverable, not deleted")
        XCTAssertTrue(scan([shop]).repos.isEmpty)
        XCTAssertEqual(try git.run(["branch", "--list", "feat"], in: shop).trimmingCharacters(in: .whitespacesAndNewlines), "feat")
    }

    func testNothingMovesWhenARuleSaysNo() throws {
        func assertStays(_ path: String, running: [String] = [], _ words: String, line: UInt = #line) {
            XCTAssertThrowsError(try WorktreeRemoval.remove(path, commonDirectory: common, running: running, git: git, trash: trash), line: line) {
                XCTAssertTrue($0.localizedDescription.contains(words), $0.localizedDescription, line: line)
            }
            XCTAssertEqual(trashed, [], line: line)
            XCTAssertTrue(FileManager.default.fileExists(atPath: path), line: line)
        }
        assertStays(shop, "repository's own folder")

        let dirty = try create("dirty")
        try write("new\n", to: dirty + "/new.txt")
        assertStays(dirty, "1 uncommitted file")
        assertStays(dirty, running: ["Claude Code"], "Claude Code is running")

        // Plain `git worktree remove` would drop this commit.
        let loose = try create("loose")
        try git.run(["switch", "-q", "--detach"], in: loose)
        try write("only here\n", to: loose + "/only.txt")
        try commit("only here", in: loose)
        assertStays(loose, "on no branch")

        let locked = try create("locked")
        try git.run(["worktree", "lock", "--reason", "on usb", locked], in: shop)
        assertStays(locked, "locked (on usb)")

        let merging = try create("merging")
        let admin = try XCTUnwrap(WorktreeScanner.adminDirectories(commonDirectory: common)[merging])
        try write("b34ba79\n", to: admin + "/MERGE_HEAD")
        assertStays(merging, "unfinished merge")
    }

    func testAWorktreeWhoseFolderIsGoneIsForgotten() throws {
        let feat = try create("feat")
        try FileManager.default.removeItem(atPath: feat)
        let check = try WorktreeRemoval.check(feat, commonDirectory: common, running: [], git: git)
        XCTAssertTrue(check.worktree.isGone)
        XCTAssertNil(check.refusal)
        try WorktreeRemoval.remove(feat, commonDirectory: common, running: [], git: git, trash: trash)
        XCTAssertEqual(trashed, [])
        XCTAssertTrue(scan([shop]).repos.isEmpty)
    }

    func testTheLastUsedComesFirst() throws {
        let old = try create("old")
        let new = try create("new")
        let admin = WorktreeScanner.adminDirectories(commonDirectory: common)
        func age(_ folder: String, _ seconds: TimeInterval) throws {
            for file in ["index", "HEAD", "logs/HEAD"] {
                try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-seconds)], ofItemAtPath: folder + "/" + file)
            }
        }
        try age(common, 60)
        try age(try XCTUnwrap(admin[old]), 90_000)
        try age(try XCTUnwrap(admin[new]), 10)
        let repo = try XCTUnwrap(scan([shop]).repos.first)
        XCTAssertEqual(repo.folders.map(\.title), ["new", "main", "old"])
        XCTAssertEqual(try XCTUnwrap(repo.folders.last?.lastUsed).timeIntervalSinceNow, -90_000, accuracy: 60)
    }

    /// Clean Up: what is only a leftover goes, and a commit that nothing else has stays.
    func testForgetsFoldersThatAreGoneButNoCommits() throws {
        let plain = try create("plain")
        let same = try create("same")
        try git.run(["switch", "-q", "--detach"], in: same)
        let loose = try create("loose")
        try git.run(["switch", "-q", "--detach"], in: loose)
        try write("only here\n", to: loose + "/only.txt")
        try commit("only here", in: loose)
        let there = try create("there")
        for path in [plain, same, loose] { try FileManager.default.removeItem(atPath: path) }

        XCTAssertEqual(scan([shop]).repos.first?.gone.count, 3)
        let result = try WorktreeRemoval.forgetGone(commonDirectory: common, git: git, home: root)
        XCTAssertEqual(result.forgotten, 2)
        XCTAssertEqual(result.kept, 1)
        let repo = try XCTUnwrap(scan([shop]).repos.first)
        XCTAssertEqual(repo.gone.map(\.path), [loose])
        XCTAssertEqual(Set(repo.folders.map(\.path)), [shop, there])
    }

    /// An agent the app knows nothing about, or a tool without a port.
    func testAnyProgramWorkingThereKeepsIt() throws {
        let feat = try create("feat")
        let program = Process()
        program.executableURL = URL(fileURLWithPath: "/bin/sleep")
        program.arguments = ["30"]
        program.currentDirectoryURL = URL(fileURLWithPath: feat + "/src")
        try program.run()
        XCTAssertEqual(try WorktreeRemoval.check(feat, commonDirectory: common, running: [], git: git).refusal, "sleep is running in feat. Stop it first.")
        program.terminate()
        program.waitUntilExit()
        XCTAssertNil(try WorktreeRemoval.check(feat, commonDirectory: common, running: [], git: git).refusal)
    }

    // MARK: - Merged

    /// A merge commit, a squash (as GitHub does) with more work on main since, and not merged.
    func testKnowsWhatIsMergedEvenWhenSquashed() throws {
        let identity = ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"]
        let lines = (1...30).map { "line \($0)" }
        try write(lines.joined(separator: "\n"), to: shop + "/long.txt")
        try commit("long", in: shop)
        var paths: [String: String] = [:]
        for name in ["plain", "squashed", "open"] {
            let path = try create(name)
            for step in 1...2 {
                try write("\(name) \(step)\n", to: path + "/\(name).txt")
                try commit("\(name) \(step)", in: path)
            }
            paths[name] = path
        }
        let squashedPath = try XCTUnwrap(paths["squashed"])
        try write((["first"] + lines.dropFirst()).joined(separator: "\n"), to: squashedPath + "/long.txt")
        try commit("squashed 3", in: squashedPath)
        paths["fresh"] = try create("fresh")
        try git.run(identity + ["merge", "-q", "--no-ff", "-m", "merge", "plain"], in: shop)
        try git.run(["merge", "-q", "--squash", "squashed"], in: shop)
        try commit("squashed (#2)", in: shop)
        try write("more\n", to: shop + "/more.txt")
        try commit("more", in: shop)

        let check = WorktreeMergeCheck(commonDirectory: common, git: git)
        XCTAssertEqual(check.targets.map(\.name), ["main"])
        func tip(_ branch: String) throws -> String { try git.run(["rev-parse", branch], in: shop).trimmingCharacters(in: .whitespacesAndNewlines) }
        for thorough in [false, true] {
            XCTAssertEqual(check.merged(try tip("plain"), thorough: thorough)?.name, "main")
            XCTAssertEqual(check.merged(try tip("squashed"), thorough: thorough)?.name, "main")
            XCTAssertNil(check.merged(try tip("open"), thorough: thorough))
        }
        // Main went on in the same file: only doing the merge can tell.
        try write((["first"] + lines.dropFirst().dropLast() + ["last"]).joined(separator: "\n"), to: shop + "/long.txt")
        try commit("same file", in: shop)
        let later = WorktreeMergeCheck(commonDirectory: common, git: git)
        let objects = try git.run(["count-objects"], in: shop)
        XCTAssertNil(later.merged(try tip("squashed"), thorough: false))
        XCTAssertEqual(later.merged(try tip("squashed"), thorough: true)?.name, "main")
        XCTAssertEqual(try git.run(["count-objects"], in: shop), objects, "looking leaves nothing in the repository")
        XCTAssertTrue(check.isMain("main"))
        XCTAssertTrue(check.isUntouched("fresh", at: try tip("fresh")))
        XCTAssertFalse(check.isUntouched("plain", at: try tip("plain")))

        // The branch goes only when asked, and only when it is merged.
        let squashed = try tip("squashed")
        XCTAssertEqual(try WorktreeRemoval.remove(try XCTUnwrap(paths["squashed"]), commonDirectory: common, running: [], deletingBranch: true, git: git, trash: trash), squashed)
        XCTAssertNil(try WorktreeRemoval.remove(try XCTUnwrap(paths["open"]), commonDirectory: common, running: [], deletingBranch: true, git: git, trash: trash))
        XCTAssertNil(try WorktreeRemoval.remove(try XCTUnwrap(paths["plain"]), commonDirectory: common, running: [], git: git, trash: trash))
        XCTAssertEqual(Set(NewWorktree.branches(commonDirectory: common, git: git)), ["main", "plain", "open", "fresh"])
        XCTAssertNoThrow(try git.run(["branch", "squashed", squashed], in: shop), "and can be made again")
    }

    func testLockKeepsAWorktree() throws {
        let feat = try create("feat")
        try WorktreeRemoval.setLocked(true, feat, commonDirectory: common, git: git)
        XCTAssertThrowsError(try WorktreeRemoval.remove(feat, commonDirectory: common, running: [], git: git, trash: trash))
        try WorktreeRemoval.setLocked(false, feat, commonDirectory: common, git: git)
        XCTAssertNoThrow(try WorktreeRemoval.remove(feat, commonDirectory: common, running: [], git: git, trash: trash))
    }

    // MARK: - Files a new worktree needs

    func testCarriesOverIgnoredEnvFilesOnly() throws {
        try FileManager.default.createDirectory(atPath: shop + "/web/node_modules/x", withIntermediateDirectories: true)
        try write("node_modules\n.env\n.env.local\n", to: shop + "/.gitignore")
        try write("A=1\n", to: shop + "/.env")
        try write("B=1\n", to: shop + "/web/.env.local")
        try write("example\n", to: shop + "/web/.env.example")
        try write("not ours\n", to: shop + "/web/node_modules/x/.env")
        try commit("env", in: shop)
        XCTAssertEqual(WorktreeFiles.toCopy(from: shop, git: git), [".env", "web/.env.local"])

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: shop + "/.env")
        let feat = try create("feat")
        try write("mine\n", to: feat + "/web/.env.local")
        XCTAssertEqual(WorktreeFiles.copy([".env", "web/.env.local", "gone", "../out"], from: shop, to: feat), ["gone", "../out"])
        XCTAssertEqual(try String(contentsOfFile: feat + "/.env", encoding: .utf8), "A=1\n")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: feat + "/.env")[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try String(contentsOfFile: feat + "/web/.env.local", encoding: .utf8), "mine\n", "never over a file that is there")
        XCTAssertNil(try WorktreeRemoval.check(feat, commonDirectory: common, running: [], git: git).refusal, "copied files are ignored ones")
    }

    /// The project's own list wins, and can name folders; a tracked file is never copied.
    func testReadsWorktreeinclude() throws {
        try write("secrets/\n.env\n*.key\n", to: shop + "/.gitignore")
        try write("# for new worktrees\nsecrets/\n*.key\nsrc/a.txt\nloose.txt\n", to: shop + "/.worktreeinclude")
        try FileManager.default.createDirectory(atPath: shop + "/secrets", withIntermediateDirectories: true)
        try write("1", to: shop + "/secrets/a")
        try write("2", to: shop + "/dev.key")
        try write("3", to: shop + "/.env")
        try write("not ignored", to: shop + "/loose.txt")
        XCTAssertEqual(Set(WorktreeFiles.toCopy(from: shop, git: git)), ["secrets", "dev.key"])
        let feat = try create("feat")
        XCTAssertEqual(WorktreeFiles.copy(["secrets", "dev.key"], from: shop, to: feat), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: feat + "/secrets/a"))
    }
}
