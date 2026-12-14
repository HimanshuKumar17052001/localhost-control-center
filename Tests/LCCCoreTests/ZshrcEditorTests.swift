import XCTest
@testable import LCCCore

final class ZshrcEditorTests: XCTestCase {
    private var home: String!
    private var zshrc: String { (home as NSString).appendingPathComponent(".zshrc") }
    private let fixedDate = Date(timeIntervalSince1970: 1_797_000_000)

    override func setUpWithError() throws {
        home = (NSTemporaryDirectory() as NSString).appendingPathComponent("lcc-zshrc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home { try? FileManager.default.removeItem(atPath: home) }
    }

    private func write(_ text: String, to path: String? = nil) throws {
        try Data(text.utf8).write(to: URL(fileURLWithPath: path ?? zshrc))
    }

    private func contents(_ path: String? = nil) throws -> String {
        try String(contentsOfFile: path ?? zshrc, encoding: .utf8)
    }

    private func permissions(_ path: String) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private var added: String { "\(ZshrcEditor.marker)\n\(HookSetup.zshrcLine)\n" }

    // MARK: - Adding

    func testAddingCreatesAMissingZshrc() throws {
        XCTAssertEqual(ZshrcEditor.state(of: zshrc), .missing)
        let backup = try ZshrcEditor.addHook(to: zshrc, now: fixedDate)

        XCTAssertNil(backup)
        XCTAssertEqual(try contents(), added)
        XCTAssertEqual(try permissions(zshrc), 0o644)
        XCTAssertEqual(ZshrcEditor.state(of: zshrc), .setUp)
    }

    func testAddingKeepsTheFileAndSavesAPrivateBackup() throws {
        let original = "export PATH=\"$HOME/bin:$PATH\"\nalias ll='ls -la'\n"
        try write(original)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: zshrc)

        let backup = try XCTUnwrap(try ZshrcEditor.addHook(to: zshrc, now: fixedDate))

        XCTAssertEqual(try contents(), original + "\n" + added)
        XCTAssertEqual(try contents(backup), original)
        XCTAssertTrue(backup.hasPrefix(zshrc + ".lcc-backup-"))
        XCTAssertEqual(try permissions(backup), 0o600)
        XCTAssertEqual(try permissions(zshrc), 0o600, "appending keeps the file's permissions")
    }

    func testAddingEndsAnUnfinishedLastLineFirst() throws {
        try write("export EDITOR=vim")
        try ZshrcEditor.addHook(to: zshrc, now: fixedDate)
        XCTAssertEqual(try contents(), "export EDITOR=vim\n\n" + added)
    }

    func testTheLineIsNeverAddedTwice() throws {
        try write("export A=1\n")
        try ZshrcEditor.addHook(to: zshrc, now: fixedDate)
        let once = try contents()

        XCTAssertThrowsError(try ZshrcEditor.addHook(to: zshrc, now: fixedDate)) {
            XCTAssertEqual($0 as? ZshrcEditor.EditError, .alreadySetUp)
        }
        XCTAssertEqual(try contents(), once)
    }

    func testALineAddedByHandCountsAsSetUp() throws {
        try write("export A=1\n  \(HookSetup.zshrcLine)  \n")
        XCTAssertEqual(ZshrcEditor.state(of: zshrc), .setUp)
    }

    // MARK: - Lines that only look like the hook's line

    func testCurlyQuotesFromAChatAppAreFoundAndLeftAlone() throws {
        let curly = HookSetup.zshrcLine.replacingOccurrences(of: "\"", with: "\u{201C}")
        let original = "export A=1\n\(curly)\n"
        try write(original)

        XCTAssertEqual(ZshrcEditor.state(of: zshrc), .otherLine([2]))
        XCTAssertThrowsError(try ZshrcEditor.addHook(to: zshrc, now: fixedDate)) {
            XCTAssertEqual($0 as? ZshrcEditor.EditError, .otherLine([2]))
        }
        XCTAssertEqual(try contents(), original, "nothing changes until the user agrees to replace the line")
    }

    func testReplacingTakesOutTheOtherLinesAndAddsTheRightOne() throws {
        let curly = HookSetup.zshrcLine.replacingOccurrences(of: "\"", with: "\u{201C}")
        try write("export A=1\n\(curly)\n# source ~/Library/Application Support/LocalhostControlCenter/lcc.zsh\nexport B=2\n")
        XCTAssertEqual(ZshrcEditor.state(of: zshrc), .otherLine([2, 3]))

        let backup = try XCTUnwrap(try ZshrcEditor.addHook(to: zshrc, replacingOtherLines: true, now: fixedDate))

        XCTAssertEqual(try contents(), "export A=1\nexport B=2\n\n" + added)
        XCTAssertTrue(try contents(backup).contains(curly))
        XCTAssertEqual(ZshrcEditor.state(of: zshrc), .setUp)
    }

    // MARK: - Files the app will not touch

    func testALineThatAppendsToZshrcItselfIsAProblem() throws {
        // The loop a pasted instruction once caused: each new terminal added more and ran it.
        for line in ["echo >> ~/.zshrc && pbpaste >> ~/.zshrc && echo >> ~/.zshrc",
                     "pbpaste >>\"$HOME/.zshrc\"",
                     "cat notes >> \(zshrc)"] {
            try write("export A=1\n\(line)\n")
            guard case .problem(let reason) = ZshrcEditor.state(of: zshrc) else {
                return XCTFail("\(line) should be a problem")
            }
            XCTAssertTrue(reason.contains("line 2"), reason)
            XCTAssertThrowsError(try ZshrcEditor.addHook(to: zshrc, now: fixedDate))
            XCTAssertEqual(try contents(), "export A=1\n\(line)\n")
        }
    }

    func testOtherFilesAndCommentsDoNotCountAsAppendingToItself() throws {
        try write("echo hi >> ~/.zshrc_history\n# pbpaste >> ~/.zshrc\nexport A=1\n")
        XCTAssertEqual(ZshrcEditor.state(of: zshrc), .notSetUp)
    }

    func testAnUnusuallyLargeFileIsLeftAlone() throws {
        try write(String(repeating: "# filler line\n", count: ZshrcEditor.sizeLimit / 14 + 10))
        guard case .problem(let reason) = ZshrcEditor.state(of: zshrc) else { return XCTFail("expected a problem") }
        XCTAssertTrue(reason.contains("far larger than usual"), reason)
        XCTAssertThrowsError(try ZshrcEditor.addHook(to: zshrc, now: fixedDate))
    }

    func testAFileThatIsNotTextIsLeftAlone() throws {
        try Data([0xFF, 0xFE, 0x00, 0xC3]).write(to: URL(fileURLWithPath: zshrc))
        guard case .problem = ZshrcEditor.state(of: zshrc) else { return XCTFail("expected a problem") }
        XCTAssertThrowsError(try ZshrcEditor.addHook(to: zshrc, now: fixedDate))
    }

    // MARK: - Removing

    func testRemovingRestoresTheFileAsItWas() throws {
        let original = "export A=1\nexport B=2\n"
        try write(original)
        let addBackup = try XCTUnwrap(try ZshrcEditor.addHook(to: zshrc, now: fixedDate))

        let backup = try ZshrcEditor.removeHook(from: zshrc, now: fixedDate)

        XCTAssertEqual(try contents(), original)
        XCTAssertEqual(try contents(backup), original + "\n" + added)
        XCTAssertEqual(backup, addBackup + "-2", "a second backup in the same second gets its own name")
        XCTAssertEqual(try contents(addBackup), original, "the first backup is kept")
        XCTAssertEqual(ZshrcEditor.state(of: zshrc), .notSetUp)
    }

    func testRemovingTakesOutEveryCopyOfTheLineAndNothingElse() throws {
        try write("export A=1\n\(HookSetup.zshrcLine)\nexport B=2\n\(HookSetup.zshrcLine)\n")
        try ZshrcEditor.removeHook(from: zshrc, now: fixedDate)
        XCTAssertEqual(try contents(), "export A=1\nexport B=2\n")
    }

    func testAnIndentedLineInsideABlockIsLeftForTheUser() throws {
        let original = "if [[ -o interactive ]]; then\n  \(HookSetup.zshrcLine)\nfi\n"
        try write(original)
        XCTAssertEqual(ZshrcEditor.state(of: zshrc), .setUp)

        XCTAssertThrowsError(try ZshrcEditor.removeHook(from: zshrc, now: fixedDate)) { error in
            guard case .problem(let reason) = error as? ZshrcEditor.EditError else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("line 2"), reason)
        }
        XCTAssertEqual(try contents(), original, "an emptied if block would not parse")
    }

    func testRemovingWithoutTheLineChangesNothing() throws {
        try write("export A=1\n")
        XCTAssertThrowsError(try ZshrcEditor.removeHook(from: zshrc, now: fixedDate)) {
            XCTAssertEqual($0 as? ZshrcEditor.EditError, .nothingToRemove)
        }
        let backups = try FileManager.default.contentsOfDirectory(atPath: home).filter { $0.contains("lcc-backup") }
        XCTAssertTrue(backups.isEmpty, "no backup when nothing changes")
    }

    // MARK: - Dotfiles repositories

    func testAZshrcLinkedIntoARepositoryStaysALink() throws {
        let repository = (home as NSString).appendingPathComponent("dotfiles")
        try FileManager.default.createDirectory(atPath: repository, withIntermediateDirectories: true)
        let target = (repository as NSString).appendingPathComponent("zshrc")
        try write("export A=1\n", to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target)
        try FileManager.default.createSymbolicLink(atPath: zshrc, withDestinationPath: target)

        let addBackup = try XCTUnwrap(try ZshrcEditor.addHook(to: zshrc, now: fixedDate))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: zshrc), target)
        XCTAssertEqual(try contents(target), "export A=1\n\n" + added)
        XCTAssertEqual((addBackup as NSString).deletingLastPathComponent, home, "the backup stays out of the repository")

        try ZshrcEditor.removeHook(from: zshrc, now: fixedDate)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: zshrc), target)
        XCTAssertEqual(try contents(target), "export A=1\n")
        XCTAssertEqual(try permissions(target), 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: repository), ["zshrc"])
    }

    func testABrokenLinkIsAProblem() throws {
        try FileManager.default.createSymbolicLink(atPath: zshrc, withDestinationPath: (home as NSString).appendingPathComponent("gone"))
        guard case .problem = ZshrcEditor.state(of: zshrc) else { return XCTFail("expected a problem") }
        XCTAssertThrowsError(try ZshrcEditor.addHook(to: zshrc, now: fixedDate))
    }

    func testZdotdirInZshenvIsNoticed() throws {
        XCTAssertFalse(ZshrcEditor.zdotdirIsSet(homeDirectory: home))
        try write("# export ZDOTDIR=~/.config/zsh\n", to: (home as NSString).appendingPathComponent(".zshenv"))
        XCTAssertFalse(ZshrcEditor.zdotdirIsSet(homeDirectory: home))
        try write("export ZDOTDIR=~/.config/zsh\n", to: (home as NSString).appendingPathComponent(".zshenv"))
        XCTAssertTrue(ZshrcEditor.zdotdirIsSet(homeDirectory: home))
    }

    // MARK: - The written line works

    func testAShellStartedWithTheEditedFileLoadsTheHook() throws {
        let hook = AppPaths(homeDirectory: home).installedHookPath
        try FileManager.default.createDirectory(atPath: (hook as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try write("print hook-loaded\n", to: hook)
        try write("export A=1\n")
        try ZshrcEditor.addHook(to: zshrc, now: fixedDate)

        let result = try TestSupport.runZsh(#"source "$HOME/.zshrc""#, environment: ["HOME": home])

        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(result.stdout, "hook-loaded\n")
        XCTAssertEqual(result.stderr, "")
    }
}
