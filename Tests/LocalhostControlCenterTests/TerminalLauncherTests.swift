import Foundation
import XCTest
@testable import LocalhostControlCenter

final class TerminalLauncherTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var project: URL { root.appendingPathComponent("developer's project") }
    private var run: URL { root.appendingPathComponent("run") }
    private var result: URL { root.appendingPathComponent("result") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testMissingFolderOrFileIsReportedBeforeOpeningTerminal() throws {
        try FileManager.default.removeItem(at: project)
        try Data().write(to: root.appendingPathComponent("file"))
        for folder in [project, root.appendingPathComponent("file")] {
            XCTAssertThrowsError(try TerminalLauncher.run("pwd", in: folder.path, runDirectory: run.path) { _ in
                XCTFail("Opened Terminal for an unavailable folder")
                return false
            }) { error in
                guard case TerminalLauncher.LaunchError.unavailableDirectory(let path) = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
                XCTAssertEqual(path, folder.path)
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: run.path))
    }

    func testFolderMovedBeforeTerminalStartsLeavesCommandUnexecuted() throws {
        let launcher = try prepareLauncher()
        try FileManager.default.moveItem(at: project, to: root.appendingPathComponent("renamed"))
        let execution = try execute(launcher)
        XCTAssertNotEqual(execution.status, 0)
        XCTAssertTrue(execution.stderr.contains("Command stopped."))
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.path))
    }

    func testCommandRunsInOriginalFolderAfterShellStartupChangesDirectory() throws {
        try "builtin cd /\n".write(to: root.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        let launcher = try prepareLauncher()
        let execution = try execute(launcher)
        XCTAssertEqual(execution.status, 0, execution.stderr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: launcher.path))
        let directory = try String(contentsOf: result, encoding: .utf8).trimmingCharacters(in: .newlines)
        XCTAssertEqual(directory, project.path)
    }

    func testRejectedOpenRemovesThePrivateLauncher() throws {
        XCTAssertThrowsError(try TerminalLauncher.run("pwd", in: project.path, runDirectory: run.path) { url in
            let mode = try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o700)
            return false
        }) { error in
            guard case TerminalLauncher.LaunchError.couldNotOpen = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: run.path).isEmpty)
    }

    func testRecoveryRemovesOnlyExpiredLaunchersAndLeavesPendingFilesAlone() throws {
        let fm = FileManager.default
        let pending = try prepareLauncher()
        let abandoned = try prepareLauncher()
        let legacy = run.appendingPathComponent("lcc-ABCD1234.command")
        let other = run.appendingPathComponent("lcc-0000ABCD.command")
        let symlink = run.appendingPathComponent("lcc-1111ABCD.command")
        try fm.copyItem(at: pending, to: legacy)
        try Data("unrelated".utf8).write(to: other)
        try fm.createSymbolicLink(at: symlink, withDestinationURL: pending)
        for url in [abandoned, legacy, other] {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -TerminalLauncher.pendingLifetime - 10)], ofItemAtPath: url.path)
        }
        TerminalLauncher.recoverLaunchers(in: run.path)
        TerminalLauncher.recoverLaunchers(in: run.path)
        let remaining = try fm.contentsOfDirectory(atPath: run.path)
        XCTAssertEqual(Set(remaining), Set([pending, other, symlink].map(\.lastPathComponent)))
    }

    /// Read with the shell's aliases, which the app cannot see.
    func testAClusterChangeBehindAnAliasIsNotRunInTheTerminalEither() throws {
        let hook = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("shell/lcc.zsh")
        try "alias k=kubectl\nkubectl() { print -r -- \"$@\" >> \"$LCC_TEST_RESULT\" }\nsource '\(hook.path)'\n".write(to: root.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        for command in ["k delete pod web-1 | less", "print hi # it's fine\nk delete pod x", "x=kubectl; $x delete pod a"] {
            let execution = try execute(try prepareLauncher(command))
            XCTAssertTrue(execution.stderr.contains("Not run: this may change a cluster."), execution.stderr)
            XCTAssertFalse(FileManager.default.fileExists(atPath: result.path), command)
        }
        _ = try execute(try prepareLauncher("k get pods"))
        XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), "get pods\n")
    }

    func testSeveralLinesStopAtTheFirstFailureInTheTerminalToo() throws {
        let execution = try execute(try prepareLauncher("# it's a block\ncd nowhere\nprint -r -- ran > \"$LCC_TEST_RESULT\""))
        XCTAssertTrue(execution.stderr.contains("nowhere"), execution.stderr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.path))
        _ = try execute(try prepareLauncher("cd /\nprint -r -- $PWD > \"$LCC_TEST_RESULT\""))
        XCTAssertEqual(try String(contentsOf: result, encoding: .utf8), "/\n")
    }

    private func prepareLauncher(_ command: String = #"print -r -- "$PWD" > "$LCC_TEST_RESULT""#) throws -> URL {
        var launcher: URL?
        try TerminalLauncher.run(command, in: project.path, runDirectory: run.path) {
            launcher = $0
            return true
        }
        return try XCTUnwrap(launcher)
    }

    private func execute(_ launcher: URL) throws -> (status: Int32, stderr: String) {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/zsh")
        child.arguments = [launcher.path]
        child.environment = ["ZDOTDIR": root.path, "LCC_TEST_RESULT": result.path, "PATH": "/usr/bin:/bin"]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        child.standardError = errors
        try child.run()
        let stderr = errors.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        return (child.terminationStatus, String(decoding: stderr, as: UTF8.self))
    }
}
