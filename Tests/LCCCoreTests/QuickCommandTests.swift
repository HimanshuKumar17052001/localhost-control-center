import Foundation
import XCTest
@testable import LCCCore

final class TerminalTextTests: XCTestCase {
    private func text(_ parts: String...) -> String {
        var text = TerminalText()
        for part in parts { text.append(Data(part.utf8)) }
        return text.text
    }

    func testDropsColorsAndKeepsTheLastStateOfARewrittenLine() {
        XCTAssertEqual(text("\u{1B}[1;32mok\u{1B}[0m done\n"), "ok done")
        XCTAssertEqual(text("\u{1B}]0;title\u{07}a\n\u{1B}]8;;http://x\u{1B}\\link\n"), "a\nlink")
        XCTAssertEqual(text("10%\r50%\r100%\nnext"), "100%\nnext")
        XCTAssertEqual(text("windows\r\nlines\r\n"), "windows\nlines")
        XCTAssertEqual(text("abé\u{8}c"), "abc")
        XCTAssertEqual(text("\u{1B}(Bplain\u{7}"), "plain")
    }

    /// Reads end anywhere: in the middle of a color code or of a character.
    func testAReadThatEndsInTheMiddleChangesNothing() {
        let bytes = Array("\u{1B}[31mé–✓\u{1B}[0m\r\n".utf8)
        for cut in 0...bytes.count {
            var split = TerminalText()
            split.append(Data(bytes[..<cut]))
            split.append(Data(bytes[cut...]))
            XCTAssertEqual(split.text, "é–✓", "cut at \(cut)")
        }
    }

    func testKeepsTheEndOfALongOutput() {
        var text = TerminalText()
        text.append(Data((1...1_000).map { "line \($0)\n" }.joined().utf8))
        XCTAssertEqual(text.lines.count, TerminalText.maxLines)
        XCTAssertEqual(text.lines.last, "line 1000")
        XCTAssertEqual(text.dropped, 600)
        text.append(Data(repeating: 0x61, count: 100_000))
        XCTAssertLessThan(text.text.count, 10_000)
    }
}

final class QuickCommandTests: XCTestCase {
    func testWhatIsNotRunInTheNotch() {
        func refusal(_ command: String, folder: String = "/Users/me/shop") -> QuickCommand.Refusal? {
            QuickCommand.refusal(command, folder: folder, home: "/Users/me")
        }
        for command in ["npm test", "git status && npm run build", "docker ps", "python3 manage.py migrate", "kubectl get pods", "tail -f log", "claude -p hi"] {
            XCTAssertNil(refusal(command), command)
        }
        for command in ["kubectl delete pod web-1", "cd x && helm upgrade api .", "tsh kubectl apply -f a.yaml"] {
            XCTAssertEqual(refusal(command), .cluster, command)
        }
        XCTAssertEqual(refusal("vim a.txt"), .needsTerminal("vim"))
        XCTAssertEqual(refusal("git log | less"), .needsTerminal("less"))
        XCTAssertEqual(refusal("sudo rm x"), .needsTerminal("sudo"))
        XCTAssertEqual(refusal("python3"), .needsTerminal("python3"))
        XCTAssertEqual(refusal("docker exec -it db bash"), .needsTerminal("An interactive docker"))
        XCTAssertEqual(refusal("  "), .empty)
        XCTAssertEqual(refusal("ls", folder: "/Users/me/Documents/x"), .guardedFolder)
    }

    func testSuggestionsLeaveOutWhatCannotRunAndSecrets() {
        let bookmarks = [
            CommandSuggestion(command: "npm run dev", name: "Shop", folder: "/shop", isBookmark: true),
            CommandSuggestion(command: "kubectl delete pod a", isBookmark: true),
        ]
        let recent = [
            CommandSuggestion(command: "npm test", folder: "/shop"), CommandSuggestion(command: "npm run dev", folder: "/shop"),
            CommandSuggestion(command: "npm test", folder: "/api"), CommandSuggestion(command: "vim a"),
            CommandSuggestion(command: "curl -H 'Authorization: Bearer abcdefghijklmnop123456' https://x.test"),
            CommandSuggestion(command: "swift test"),
        ]
        func match(_ query: String) -> [String] { CommandSuggestion.matching(query, bookmarks: bookmarks, recent: recent).map(\.command) }
        XCTAssertEqual(match(""), ["npm run dev", "npm test", "npm test", "swift test"])
        XCTAssertEqual(match("test"), ["npm test", "npm test", "swift test"])
        XCTAssertEqual(match("sw"), ["swift test"])
        XCTAssertEqual(match("shop"), ["npm run dev"])
        XCTAssertEqual(match("swift test"), [], "already typed")
    }
}

final class QuickCommandTextTests: XCTestCase {
    func testWhatAPastedBlockBecomes() {
        XCTAssertEqual(QuickCommand.clean("  npm test \n"), "npm test")
        XCTAssertEqual(QuickCommand.clean("$ cd shop\r\n$ npm i\r\n"), "cd shop\nnpm i")
        XCTAssertEqual(QuickCommand.clean("# install\nnpm i  \n\n  # don't\nnpm test"), "npm i\nnpm test")
        XCTAssertEqual(QuickCommand.clean("# install\n$ npm i\n$ npm test"), "npm i\nnpm test")
        XCTAssertEqual(QuickCommand.clean("# a\n# b"), "")
        XCTAssertEqual(QuickCommand.clean("echo '$ x'"), "echo '$ x'")
        XCTAssertEqual(QuickCommand.clean("cat <<EOF\n# kept\n\nEOF"), "cat <<EOF\n# kept\n\nEOF")
    }

    /// Reads end anywhere, the middle of the last mark included.
    func testTheLastMarkNeverShows() {
        let sample = QuickCommand.Output()
        let bytes = QuickCommand.Mark.start.bytes(key: sample.key) + Data("a\u{1}b".utf8) + QuickCommand.Mark.end(key: sample.key) + Data("/tmp/x".utf8) + QuickCommand.Mark.close
        for cut in 0...bytes.count {
            // The key is the output's own, so the same bytes with another key.
            let output = QuickCommand.Output()
            let mine = Data(String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: sample.key, with: output.key).utf8)
            _ = output.take(Data(mine[..<cut]))
            _ = output.take(Data(mine[cut...]))
            XCTAssertFalse(output.flush())
            XCTAssertEqual(output.text.text, "ab", "cut at \(cut)")
            XCTAssertEqual(output.folder, "/tmp/x", "cut at \(cut)")
        }
    }
}

/// Real runs in a real zsh, with a home folder of its own.
final class QuickCommandRunTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("lcc-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("my project"), withIntermediateDirectories: true)
        try Data("print 'welcome banner'\nalias k='tsh kubectl'\nalias hi='print hello'\ncd /\n".utf8).write(to: home.appendingPathComponent(".zshrc"))
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    private static let hook = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("shell/lcc.zsh").path

    private final class Box: @unchecked Sendable {
        var text = TerminalText()
        var end: QuickCommand.End?
        var folder: String?
    }

    private func start(_ command: String, hook: String = QuickCommandRunTests.hook, folder: String = "my project", box: Box, done: XCTestExpectation) throws -> CommandRun {
        let output = QuickCommand.Output()
        var environment = QuickCommand.environment(command: command, folder: home.appendingPathComponent(folder).path, hook: hook, key: output.key, inherited: [:])
        environment["HOME"] = home.path
        return try CommandRun(executable: "/bin/zsh", arguments: ["-lic", QuickCommand.script], environment: environment, folder: "/", onOutput: {
            if output.take($0) { box.text = output.text }
        }, onEnd: {
            box.end = output.end($0)
            if output.flush() { box.text = output.text }
            box.folder = output.folder
            done.fulfill()
        })
    }

    private func run(_ command: String, hook: String = QuickCommandRunTests.hook, folder: String = "my project") throws -> (text: String, end: QuickCommand.End?, folder: String?) {
        let (box, done) = (Box(), expectation(description: command))
        let run = try start(command, hook: hook, folder: folder, box: box, done: done)
        wait(for: [done], timeout: 20)
        withExtendedLifetime(run) {}
        return (box.text.text, box.end, box.folder)
    }

    func testRunsInTheFolderWithAliasesAndWithoutTheStartupNoise() throws {
        let result = try run("hi; pwd; [[ -t 1 ]] && print tty; (exit 3)")
        XCTAssertEqual(result.text.split(separator: "\n").map(String.init).map { $0.hasSuffix("/my project") ? "folder" : $0 }, ["hello", "folder", "tty"])
        XCTAssertEqual(result.end, .exited(3))
        // Quotes and dollars reach the shell as typed.
        XCTAssertEqual(try run("x='a  b'; print -r -- \"$x\" '$x'").text, "a  b $x")
    }

    func testSeveralLinesRunInOrderAndStopAtTheFirstFailure() throws {
        var result = try run("print one\nprint two")
        XCTAssertEqual(result.text, "$ print one\none\n$ print two\ntwo")
        XCTAssertEqual(result.end, .exited(0))

        let marker = home.appendingPathComponent("ran").path
        result = try run("cd nowhere\ntouch '\(marker)'")
        XCTAssertEqual(result.end, .exited(1))
        XCTAssertTrue(result.text.hasPrefix("$ cd nowhere\n"), result.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "what follows a failed cd does not run")

        result = try run("cd nowhere\ncat > '\(marker)' <<EOF\nx\nEOF")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "with a here-document too")

        // One shell runs them all: folders, variables and aliases carry over.
        result = try run("mkdir -p sub\ncd sub\nname=x\nhi\nprint $name ${PWD:t}")
        XCTAssertEqual(result.text.components(separatedBy: "\n").suffix(4), ["$ hi", "hello", "$ print $name ${PWD:t}", "x sub"])
    }

    /// Loops, functions, lists and quotes that go on over several lines stay whole.
    func testACommandMaySpanLines() throws {
        func output(_ command: String) throws -> String {
            try run(QuickCommand.clean(command)).text.components(separatedBy: "\n").filter { $0.hasPrefix("= ") }.joined(separator: "|")
        }
        XCTAssertEqual(try output("for i in 1 2\ndo\n  print \"= $i\"\ndone\nprint = end"), "= 1|= 2|= end")
        XCTAssertEqual(try output("print 'a\nb' | while read x\ndo\n  print \"= $x\"\ndone"), "= a|= b")
        XCTAssertEqual(try output("true &&\n  print = and\nfalse ||\n  print = or"), "= and|= or")
        XCTAssertEqual(try output("print = long \\\n  line\nprint = next"), "= long line|= next")
        XCTAssertEqual(try output("f() {\n  false\n  print = in\n}\nf"), "= in", "only a whole command's failure stops the run")
        XCTAssertEqual(try output("cat <<EOF\n= one\n# = two\nEOF\nprint = after"), "= one|= after")
        XCTAssertEqual(try output("# don't stop here\nprint = x # it's fine\nprint = y"), "= x|= y")
        // An open quote: zsh says so, and nothing ran.
        XCTAssertEqual(try output("print = x\nprint \"= y"), "")
    }

    func testAnAliasInALaterLineDoesNotHideAClusterChange() throws {
        XCTAssertEqual(try run("print one\nk delete pod web-1").end, .refused(.cluster), "found before anything runs")
        // Set up by the lines themselves, so only the line's own turn can tell.
        let result = try run("alias z=kubectl\nz delete pod web-1")
        XCTAssertEqual(result.end, .exited(1))
        XCTAssertTrue(result.text.hasSuffix("where you can check the context first."), result.text)
    }

    func testTheShellSaysWhereItEnded() throws {
        func ended(_ command: String) throws -> String? { try run(command).folder.map { ($0 as NSString).lastPathComponent } }
        XCTAssertEqual(try ended("print x"), "my project")
        XCTAssertEqual(try ended("mkdir -p a/b; cd a/b"), "b")
        XCTAssertEqual(try ended("cd a\nfalse"), "a", "also after a failure, as in a terminal")
        XCTAssertNil(try run("exit 4").folder)
        // Text without a line end before the mark, and text that looks like a mark.
        let result = try run("printf 'no end'; cd /")
        XCTAssertEqual(result.text, "no end")
        XCTAssertEqual(result.folder, "/")
        let fake = try run("printf '\\001lcc-run:x:end:/etc\\001\\n'")
        XCTAssertEqual(fake.folder.map { ($0 as NSString).lastPathComponent }, "my project", "a command cannot move the box")
    }

    func testAllOutputArrivesBeforeTheEnd() throws {
        XCTAssertEqual(try run("for i in {1..300}; do print $i; done").text.split(separator: "\n").count, 300)
    }

    /// k is tsh kubectl in this .zshrc: only the shell can know.
    func testAnAliasDoesNotHideAClusterChange() throws {
        let marker = home.appendingPathComponent("ran").path
        for command in ["touch '\(marker)'; k delete pod web-1", "k apply -f x.yaml || touch '\(marker)'"] {
            let result = try run(command)
            XCTAssertEqual(result.end, .refused(.cluster), command)
            XCTAssertEqual(result.text, "")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "no part of the line ran")
        // Without the check, nothing runs.
        XCTAssertEqual(try run("print x", hook: "/nowhere").end, .notRun("The shell could not check the command, so it was not run."))
        XCTAssertEqual(try run("print x", folder: "gone").end, .notRun("The folder is gone or can't be opened."))
    }

    func testACommandThatAsksForInputFailsInsteadOfWaiting() throws {
        XCTAssertEqual(try run("read -r answer || print no-input").text, "no-input")
        XCTAssertEqual(try run("cat; print done").text, "done")
    }

    func testStopEndsTheWholeLineAndItsChildren() throws {
        let (box, done) = (Box(), expectation(description: "stopped"))
        let marker = home.appendingPathComponent("later").path
        let run = try start("print -r -- $$; /bin/sh -c 'echo child $$; sleep 30; true'; touch '\(marker)'", box: box, done: done)
        let deadline = Date().addingTimeInterval(10)
        while !box.text.text.contains("child"), Date() < deadline { usleep(20_000) }
        let child = try XCTUnwrap(box.text.text.split(separator: " ").last.flatMap { Int32($0) })
        XCTAssertEqual(Darwin.kill(child, 0), 0)
        run.stop()
        wait(for: [done], timeout: 10)
        XCTAssertEqual(box.end, .exited(143))
        usleep(200_000)
        XCTAssertEqual(Darwin.kill(child, 0), -1, "the child is gone too")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "the rest of the line did not run")
    }

    func testStopEndsACommandThatIgnoresIt() throws {
        let (box, done) = (Box(), expectation(description: "killed"))
        let run = try start("trap '' TERM; print up; while true; do sleep 0.2; done", box: box, done: done)
        let deadline = Date().addingTimeInterval(10)
        while !box.text.text.contains("up"), Date() < deadline { usleep(20_000) }
        run.stop()
        wait(for: [done], timeout: CommandRun.grace + 5)
        XCTAssertEqual(box.end, .exited(137))
    }
}
