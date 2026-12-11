import XCTest
@testable import LCCCore

/// Exercises shell/lcc.zsh without any sockets.
final class ZshHookTests: XCTestCase {
    private var hook: String { TestSupport.hookScriptPath }

    func testSyntaxIsValid() throws {
        let output = try ProcessRunner.run(executable: "/bin/zsh", arguments: ["-n", hook], timeout: 10)
        XCTAssertEqual(output.status, 0, output.stderr)
    }

    func testReturnsEarlyInNonInteractiveShells() throws {
        let result = try TestSupport.runZsh(
            #"source "$1"; print -r -- "status=$? hooks=${#precmd_functions}"; whence _lcc_precmd >/dev/null && print defined || print undefined"#,
            arguments: [hook]
        )
        XCTAssertEqual(result.status, 0, result.stderr)
        XCTAssertEqual(result.stdout, "status=0 hooks=0\nundefined\n")
    }

    func testSourcingTwiceRegistersHooksOnce() throws {
        let result = try TestSupport.runZsh(
            #"source "$1"; source "$1"; print -r -- "${#preexec_functions} ${#precmd_functions} ${preexec_functions[1]} ${precmd_functions[1]}""#,
            arguments: [hook],
            environment: ["LCC_FORCE": "1"]
        )
        XCTAssertEqual(result.stdout, "1 1 _lcc_preexec _lcc_precmd\n", result.stderr)
    }

    func testDefaultsAndOverrides() throws {
        let defaults = try TestSupport.runZsh(
            #"source "$1"; print -r -- "$LCC_MIN_SECONDS|$LCC_SOCKET|${LCC_IGNORE[(Ie)nvim]}""#,
            arguments: [hook],
            environment: ["LCC_FORCE": "1", "HOME": "/Users/example"]
        )
        XCTAssertEqual(defaults.stdout, "10|/Users/example/Library/Application Support/LocalhostControlCenter/events.sock|2\n", defaults.stderr)

        let overridden = try TestSupport.runZsh(
            #"LCC_IGNORE=(k9s); source "$1"; print -r -- "$LCC_MIN_SECONDS|$LCC_SOCKET|${#LCC_IGNORE}""#,
            arguments: [hook],
            environment: ["LCC_FORCE": "1", "LCC_MIN_SECONDS": "30", "LCC_SOCKET": "/tmp/x.sock"]
        )
        XCTAssertEqual(overridden.stdout, "30|/tmp/x.sock|1\n", overridden.stderr)
    }

    func testPrecmdPreservesExitStatus() throws {
        // No socket exists at LCC_SOCKET, so every path returns before sending.
        let script = #"""
        source "$1"
        false; _lcc_precmd; print -r -- "no-command=$?"
        _lcc_preexec "make build"; (exit 42); _lcc_precmd; print -r -- "no-socket=$?"
        _lcc_preexec "vim notes"; (exit 3); _lcc_precmd; print -r -- "ignored=$?"
        LCC_MIN_SECONDS=1000
        _lcc_preexec "make test"; (exit 7); _lcc_precmd; print -r -- "too-short=$?"
        LCC_MIN_SECONDS=abc
        _lcc_preexec "make lint"; true; _lcc_precmd; print -r -- "bad-threshold=$?"
        print -r -- "state=[$_lcc_cmd][$_lcc_start]"
        """#
        let result = try TestSupport.runZsh(
            script,
            arguments: [hook],
            environment: ["LCC_FORCE": "1", "LCC_MIN_SECONDS": "0", "LCC_SOCKET": "/nonexistent/lcc.sock"]
        )
        XCTAssertEqual(result.stdout, "no-command=1\nno-socket=42\nignored=3\ntoo-short=7\nbad-threshold=0\nstate=[][]\n")
        XCTAssertEqual(result.stderr, "")
    }

    func testIgnoreListMatchesFirstWord() throws {
        let script = #"""
        source "$1"
        for c in "vim a.txt" "FOO=1 BAR=2 nvim" "/usr/bin/less log" "make vim" "npm run dev" "sshfs host:/ mnt"; do
          _lcc_is_ignored "$c" && print -r -- "ignored:$c" || print -r -- "reported:$c"
        done
        """#
        let result = try TestSupport.runZsh(script, arguments: [hook], environment: ["LCC_FORCE": "1"])
        XCTAssertEqual(result.stdout, """
        ignored:vim a.txt
        ignored:FOO=1 BAR=2 nvim
        ignored:/usr/bin/less log
        reported:make vim
        reported:npm run dev
        reported:sshfs host:/ mnt

        """, result.stderr)
    }

    func testEventJSONDecodesWithExactCommandAndCwd() throws {
        let command = "echo \"quoted\" and\\nnewline\nsecond line\twith tab, back\\slash, ✓ café 日本"
        let directory = try TestSupport.makeShortTempDirectory()
        let cwd = (directory as NSString).appendingPathComponent("dir \"with\" quotes")
        try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }

        let result = try TestSupport.runZsh(
            #"source "$1"; cd "$3" || exit 9; _lcc_event_json "$2" 1 12.500; print -r -- "$REPLY""#,
            arguments: [hook, command, cwd],
            environment: ["LCC_FORCE": "1", "TERM_PROGRAM": "Test\"Term"]
        )
        XCTAssertEqual(result.status, 0, result.stderr)
        let event = try XCTUnwrap(CommandEventDecoder.decode(line: result.stdout), result.stdout)
        XCTAssertEqual(event.command, command)
        XCTAssertEqual(event.exitCode, 1)
        XCTAssertEqual(event.durationSeconds, 12.5)
        XCTAssertEqual(event.termProgram, "Test\"Term")
        XCTAssertNotNil(event.shellPID)
        XCTAssertEqual(event.finishedAt.timeIntervalSinceNow, 0, accuracy: 60)
        // zsh reports the physical path; compare after resolving /var -> /private/var.
        XCTAssertEqual(
            URL(fileURLWithPath: try XCTUnwrap(event.cwd)).resolvingSymlinksInPath().path,
            URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path
        )
    }

    /// Runs the real send path of `_lcc_precmd` (disowned background subshell, zsocket,
    /// print -u) with `zsocket` stubbed by a shell function that appends to a file, so it
    /// also works where bind() is blocked. LCC_SOCKET points at an existing system socket
    /// only to satisfy the hook's `[[ -S ]]` check; nothing connects to it.
    func testPrecmdSendsOneLineThroughZsocket() throws {
        let systemSockets = ["/var/run/mDNSResponder", "/var/run/syslog", "/private/var/run/mDNSResponder"]
        guard let anySocket = systemSockets.first(where: DockerSocketLocator.isUnixSocket) else {
            throw XCTSkip("No system Unix socket found to satisfy the hook's -S check")
        }
        let directory = try TestSupport.makeShortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let outFile = directory + "/sent.jsonl"
        let command = "terraform apply -auto-approve \"prod\""

        let script = #"""
        source "$1"
        zsocket() { [[ $1 == "$LCC_SOCKET" ]] || return 1; exec {REPLY}>>"$LCC_TEST_OUT" }
        _lcc_preexec "$2"
        (exit 2)
        _lcc_precmd
        print -r -- "rc=$?"
        for i in {1..50}; do [[ -s $LCC_TEST_OUT ]] && break; sleep 0.1; done
        """#
        let result = try TestSupport.runZsh(
            script,
            arguments: [hook, command],
            environment: ["LCC_FORCE": "1", "LCC_MIN_SECONDS": "0", "LCC_SOCKET": anySocket, "LCC_TEST_OUT": outFile]
        )
        XCTAssertEqual(result.stdout, "rc=2\n", result.stderr)

        let sent = try String(contentsOfFile: outFile, encoding: .utf8)
        let lines = sent.split(separator: "\n", omittingEmptySubsequences: true)
        XCTAssertEqual(lines.count, 1, sent)
        XCTAssertTrue(sent.hasSuffix("\n"), "each event is newline terminated")
        let event = try XCTUnwrap(CommandEventDecoder.decode(line: String(lines[0])), sent)
        XCTAssertEqual(event.command, command)
        XCTAssertEqual(event.exitCode, 2)
    }

    func testEventJSONStripsOtherControlCharactersAndUsesNullTerm() throws {
        let result = try TestSupport.runZsh(
            #"source "$1"; unset TERM_PROGRAM; _lcc_event_json $'a\x01b\x1bc\x7fd\re' 0 1.000; print -r -- "$REPLY""#,
            arguments: [hook],
            environment: ["LCC_FORCE": "1"]
        )
        let event = try XCTUnwrap(CommandEventDecoder.decode(line: result.stdout), result.stdout + result.stderr)
        XCTAssertEqual(event.command, "abcd\re")
        XCTAssertNil(event.termProgram)
        XCTAssertTrue(result.stdout.contains(#""term_program":null"#))
    }
}
