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
        XCTAssertEqual(text.tail(2).lines, ["line 999", "line 1000"])
        XCTAssertEqual(text.tail(2).dropped, 998)
        XCTAssertEqual(text.tail(1_000), text)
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
        XCTAssertEqual(QuickCommand.clean("# install\n\nnpm i\n\n  # don't\nnpm test"), "npm i\n\n  # don't\nnpm test", "only before the first command")
        XCTAssertEqual(QuickCommand.lineCount("# install\n\nnpm i\n\n  # don't\nnpm test"), 2)
        XCTAssertEqual(QuickCommand.lineCount("  \n"), 0)
        let message = "git commit -m \"Add login\n\n#42 fix the redirect\n- keeps the query\""
        XCTAssertEqual(QuickCommand.clean(message), message, "a quoted text keeps its blank lines and its #")
        XCTAssertEqual(QuickCommand.clean("# install\n$ npm i\n$ npm test"), "npm i\nnpm test")
        XCTAssertEqual(QuickCommand.clean("# a\n# b"), "# a\n# b")
        XCTAssertEqual(QuickCommand.lineCount("# a\n# b"), 0)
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
        let shell = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("shell")
        hook = shell.appendingPathComponent("lcc.zsh").path
        standIns = home.appendingPathComponent("guard").path
        try ClusterGuard.install(script: shell.appendingPathComponent("lcc-guard.zsh"), hook: shell.appendingPathComponent("lcc.zsh"), into: standIns)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: home) }

    private var hook = "", standIns = ""

    private final class Box: @unchecked Sendable {
        var text = TerminalText()
        var end: QuickCommand.End?
        var folder: String?
    }

    private func start(_ command: String, hook: String? = nil, folder: String = "my project", box: Box, done: XCTestExpectation) throws -> CommandRun {
        let output = QuickCommand.Output()
        var environment = QuickCommand.environment(command: command, folder: home.appendingPathComponent(folder).path, hook: hook ?? self.hook, guardFolder: standIns, key: output.key, inherited: [:])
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

    private func run(_ command: String, hook: String? = nil, folder: String = "my project") throws -> (text: String, end: QuickCommand.End?, folder: String?) {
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
        XCTAssertTrue(try run("print \"a\n\n#42 b\"\nprint c").text.hasSuffix("\"\na\n\n#42 b\n$ print c\nc"), "quoted lines stay whole")
        for pause in [" # keep it", "\n  # first time only", "\n"] {
            XCTAssertEqual(try output("true ||\(pause)\n  print = never\nprint = next"), "= next", "nothing after || ends it but its command")
        }
        // An open quote: zsh says so, and nothing ran.
        XCTAssertEqual(try output("print = x\nprint \"= y"), "")
    }

    /// Every way to hide a change from the check, against a stand-in kubectl: it must never
    /// be called with one.
    func testNoChangeReachesTheClusterHoweverItIsWritten() throws {
        let bin = home.appendingPathComponent("bin"), calls = home.appendingPathComponent("calls").path
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for tool in ["kubectl", "helm", "tsh"] {
            let url = bin.appendingPathComponent(tool)
            try Data("#!/bin/sh\necho \"\(tool) $*\" >> '\(calls)'\necho \"\(tool) ran: $*\"\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        // Aliases, wrappers and a lazy completion, as people write them.
        let rc = """
        path=('\(bin.path)' $path)
        alias k=kubectl
        alias t='tsh kubectl'
        mine() { kubectl "$@" }
        direct() { command kubectl "$@" }
        staging() { KUBECONFIG=/dev/null env X=1 kubectl "$@" }
        helm() { unfunction "$0"; source <(helm completion zsh | grep nothing); $0 "$@" }

        """
        try Data(rc.utf8).write(to: home.appendingPathComponent(".zshrc"))
        try Data("#!/bin/sh\nkubectl delete pod x\n".utf8).write(to: home.appendingPathComponent("my project/deploy.sh"))
        let real = bin.appendingPathComponent("kubectl").path
        let commands = [
            "# Don't run this twice\nkubectl apply -f - <<EOF\nx\nEOF",
            "cat > pod.yaml <<EOF\n# don't edit\nEOF\nkubectl apply -f pod.yaml",
            "for p in a b; do # it's ok\n  kubectl delete pod $p\ndone",
            "print hi # it's fine\nkubectl delete pod x", "print hi # it's fine\nk delete pod x", "print hi # it's fine\nt delete pod x",
            "alias z=kubectl\nz delete pod web-1", "alias kp='env FOO=prod kubectl'\nkp delete pod x",
            "mine delete pod x", "direct delete pod x", "staging delete pod x", "x=$(kubectl delete pod x) && print $x",
            "f() { kubectl delete pod x }; f", "f() { command kubectl delete pod x }; f", "=kubectl delete pod x", "$commands[kubectl] delete pod x",
            "K='\(real)'\n$K delete pod x", "f() { '\(real)' delete pod x }; f", "K=$(which kubectl)\n$K delete pod x",
            "case a in\n  a) kubectl delete pod x ;;\nesac", "for p (a b) kubectl delete pod $p", "for p (a b) env FOO=1 kubectl delete pod $p",
            "K=kubectl\n$K delete pod x", ">/dev/stdout kubectl delete pod x", "print x | xargs kubectl delete pod", "bash -c 'kubectl delete pod x'", "sh deploy.sh",
            "helm upgrade api .", "H=helm; $H upgrade api .", "helm list\nH=helm\n$H upgrade api .", "K=tsh; $K kubectl delete pod x",
            "kubectl get pods | while read p; do k delete pod $p; done", "print \"it's\"; print 'a\n'; kubectl scale deploy/x --replicas=0",
        ]
        for command in commands {
            let result = try run(QuickCommand.clean(command))
            let made = (try? String(contentsOfFile: calls, encoding: .utf8)) ?? ""
            for verb in ["delete", "apply", "upgrade", "scale"] { XCTAssertFalse(made.contains(verb), "\(command)\n\(made)") }
            XCTAssertNotEqual(result.end, .exited(0), command)
            try? FileManager.default.removeItem(atPath: calls)
        }
        // Reading still works, through the user's own wrappers too, with every argument as
        // it was given.
        XCTAssertEqual(try run("kubectl get pods -n 'a  b' \"it's\" '*' ''").text, "kubectl ran: get pods -n a  b it's * ")
        XCTAssertEqual(try run("t get pods; mine logs x; direct get x; staging top").text, "tsh ran: kubectl get pods\nkubectl ran: logs x\nkubectl ran: get x\nkubectl ran: top")
        XCTAssertEqual(try run("helm list; helm list").text, "helm ran: list\nhelm ran: list")
        XCTAssertEqual(try run("K=$(which kubectl)\n$K get pods | tr a-z A-Z").text.components(separatedBy: "\n").last, "KUBECTL RAN: GET PODS")
        XCTAssertEqual(try run("tsh login --proxy x; kubectl").text, "tsh ran: login --proxy x\nkubectl ran: ")
        XCTAssertEqual(try run("microk8s status").end, .exited(127), "a tool that is not installed still isn't")
        XCTAssertEqual(try run("bash -c 'command -v microk8s || echo none'; which microk8s >/dev/null || print none").text, "none\nnone", "and does not look it")
        XCTAssertEqual(try run("bash -c 'K=$(which kubectl); $K get x'").text, "kubectl ran: get x", "its path has no space to trip over")

        // A second copy, called by its path, is the one that runs.
        let second = home.appendingPathComponent("second/kubectl")
        try FileManager.default.createDirectory(at: second.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho \"second ran: $*\"; echo \"$*\" >> '\(calls)'\n".utf8).write(to: second)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: second.path)
        try Data((rc + "path+=('\(second.deletingLastPathComponent().path)')\n").utf8).write(to: home.appendingPathComponent(".zshrc"))
        XCTAssertEqual(try run("'\(second.path)' version; kubectl version").text, "second ran: version\nkubectl ran: version")

        // mise and direnv change the PATH in every folder, also to a tool only found there.
        try Data("""
        path=(/usr/bin /bin)
        chpwd() { path=('\(second.deletingLastPathComponent().path)' $path) }
        mine() { kubectl "$@" }

        """.utf8).write(to: home.appendingPathComponent(".zshrc"))
        try? FileManager.default.removeItem(atPath: calls)
        for command in ["cd /\nmine delete pod x", "cd /tmp && mine delete pod x", "cd '\(home.path)' && sh 'my project/deploy.sh'"] {
            XCTAssertNotEqual(try run(command).end, .exited(0), command)
            XCTAssertFalse(FileManager.default.fileExists(atPath: calls), command)
        }
        XCTAssertEqual(try run("cd / && mine get pods").text, "second ran: get pods")
    }

    /// Stop reaches the real tool: the stand-in has become it.
    func testStopEndsAGuardedTool() throws {
        let tool = home.appendingPathComponent("bin/kubectl")
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho pid $$\nexec sleep 30\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        try Data("path=('\(tool.deletingLastPathComponent().path)' $path)\n".utf8).write(to: home.appendingPathComponent(".zshrc"))
        let (box, done) = (Box(), expectation(description: "stopped"))
        let run = try start("kubectl port-forward svc/api 8080:80", box: box, done: done)
        let deadline = Date().addingTimeInterval(10)
        while !box.text.text.contains("pid"), Date() < deadline { usleep(20_000) }
        let child = try XCTUnwrap(box.text.text.split(whereSeparator: { " \n".contains($0) }).last.flatMap { Int32($0) })
        run.stop()
        wait(for: [done], timeout: 10)
        usleep(200_000)
        XCTAssertEqual(Darwin.kill(child, 0), -1)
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
        XCTAssertEqual(try run("print x", hook: "/nowhere").end, .refused(.unchecked))
        try FileManager.default.removeItem(atPath: standIns + "/helm/helm")
        XCTAssertEqual(try run("print x").end, .refused(.unchecked), "a stand-in is missing")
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

    func testTextTooLongForTheBox() {
        func lines(_ count: Int, _ line: String) -> String { Array(repeating: line, count: count).joined(separator: "\n") }
        for text in ["", lines(200, "echo a"), lines(200, "echo a") + "\n", lines(200, "echo a\r") + "\n", String(repeating: "é", count: 16_000),
                     lines(200, "echo → … ─ ж"), lines(70, "echo 🚀"), lines(20, "# यह एक टिप्पणी है")] {
            XCTAssertNil(QuickCommand.tooLong(text), "\(text.prefix(20))")
        }
        XCTAssertEqual(QuickCommand.tooLong(lines(201, "a")), "That would be 201 lines, and this box takes up to 200. Save it as a file and run that instead.")
        XCTAssertEqual(QuickCommand.tooLong(String(repeating: "é", count: 16_001)), "That would be \(16_001.formatted()) characters, and this box takes up to \(16_000.formatted()). Save it as a file and run that instead.")
        for text in [lines(150, "echo 🚀"), lines(50, "# यह एक टिप्पणी है"), lines(100, "echo 完成")] {
            XCTAssertTrue(QuickCommand.tooLong(text)?.contains("emoji or non-Latin letters") == true, "\(text.prefix(20))")
        }
    }
}
