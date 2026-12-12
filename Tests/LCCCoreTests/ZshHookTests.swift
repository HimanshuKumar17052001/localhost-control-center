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

    func testIgnoreListLooksPastPrecommandWords() throws {
        let script = #"""
        source "$1"
        for c in "sudo vim /etc/hosts" "time htop" "nohup tail -f app.log" "env FOO=1 vim" "env -i nvim" \
                 "sudo -E nvim x" "command less x" "builtin vi" "noglob man ls" "exec ssh host" \
                 "sudo make install" "time make test" "nohup ./server" "sudo"; do
          _lcc_is_ignored "$c" && print -r -- "ignored:$c" || print -r -- "reported:$c"
        done
        """#
        let result = try TestSupport.runZsh(script, arguments: [hook], environment: ["LCC_FORCE": "1"])
        XCTAssertEqual(result.stdout, """
        ignored:sudo vim /etc/hosts
        ignored:time htop
        ignored:nohup tail -f app.log
        ignored:env FOO=1 vim
        ignored:env -i nvim
        ignored:sudo -E nvim x
        ignored:command less x
        ignored:builtin vi
        ignored:noglob man ls
        ignored:exec ssh host
        reported:sudo make install
        reported:time make test
        reported:nohup ./server
        reported:sudo

        """, result.stderr)
    }

    func testLeadingSpaceCommandIsNotRecorded() throws {
        let script = #"""
        source "$1"
        _lcc_preexec " curl -u me:token https://example.com" " curl -u me:token https://example.com" "curl"
        print -r -- "space=[$_lcc_cmd][$_lcc_start]"
        _lcc_preexec "curl https://example.com"
        print -r -- "plain=[$_lcc_cmd][${+_lcc_start}]"
        """#
        let result = try TestSupport.runZsh(script, arguments: [hook], environment: ["LCC_FORCE": "1"])
        XCTAssertEqual(result.stdout, "space=[][]\nplain=[curl https://example.com][1]\n", result.stderr)
    }

    /// Runs a real interactive zsh reading typed lines from a file, so zsh itself calls
    /// preexec. Its first argument keeps the leading space even with histignorespace.
    func testInteractiveShellSkipsLinesTypedWithALeadingSpace() throws {
        let directory = try TestSupport.makeShortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let input = directory + "/typed.zsh"
        let lines = [
            "setopt histignorespace",
            #"source "$LCC_TEST_HOOK""#,
            #"_lcc_test_probe() { print -r -- "recorded=[$_lcc_cmd]" }"#,
            "add-zsh-hook preexec _lcc_test_probe",
            " echo private",
            "echo public",
            ""
        ]
        try lines.joined(separator: "\n").write(toFile: input, atomically: true, encoding: .utf8)

        let result = try TestSupport.runZsh(
            #"exec /bin/zsh -f -i < "$1" 2>/dev/null"#,
            arguments: [input],
            environment: ["LCC_SOCKET": "/nonexistent/lcc.sock", "LCC_TEST_HOOK": hook]
        )
        XCTAssertEqual(result.stdout, "recorded=[]\nprivate\nrecorded=[echo public]\npublic\n", result.stderr)
    }

    /// Ctrl-Z (146) and leading-space commands are never sent; Ctrl-C (130) is sent and
    /// the app decides not to flash it. `_lcc_event_json` is stubbed to record what
    /// would be sent and `zsocket` to fail, so nothing connects anywhere.
    func testSuspendedAndPrivateCommandsAreNotSent() throws {
        let systemSockets = ["/var/run/mDNSResponder", "/var/run/syslog", "/private/var/run/mDNSResponder"]
        guard let anySocket = systemSockets.first(where: DockerSocketLocator.isUnixSocket) else {
            throw XCTSkip("No system Unix socket found to satisfy the hook's -S check")
        }
        let script = #"""
        source "$1"
        zsocket() { return 1 }
        _lcc_event_json() { print -r -- "send:$1:$2"; REPLY='{}' }
        _lcc_preexec "npm run dev"; (exit 146); _lcc_precmd; print -r -- "suspended=$?"
        _lcc_preexec "npm run dev"; (exit 130); _lcc_precmd; print -r -- "interrupted=$?"
        _lcc_preexec " PGPASSWORD=x psql -c 'select 1'"; (exit 0); _lcc_precmd; print -r -- "private=$?"
        _lcc_preexec "sudo vim /etc/hosts"; (exit 0); _lcc_precmd; print -r -- "sudo-vim=$?"
        _lcc_preexec "make build"; (exit 2); _lcc_precmd; print -r -- "failed=$?"
        """#
        let result = try TestSupport.runZsh(
            script,
            arguments: [hook],
            environment: ["LCC_FORCE": "1", "LCC_MIN_SECONDS": "0", "LCC_SOCKET": anySocket]
        )
        XCTAssertEqual(result.stdout, """
        suspended=146
        send:npm run dev:130
        interrupted=130
        private=0
        sudo-vim=0
        send:make build:2
        failed=2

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
        for i in {1..50}; do [[ -s $LCC_TEST_OUT && $(wc -l < $LCC_TEST_OUT) -ge 2 ]] && break; sleep 0.1; done
        """#
        let result = try TestSupport.runZsh(
            script,
            arguments: [hook, command],
            environment: ["LCC_FORCE": "1", "LCC_MIN_SECONDS": "0", "LCC_SOCKET": anySocket, "LCC_TEST_OUT": outFile]
        )
        XCTAssertEqual(result.stdout, "rc=2\n", result.stderr)

        let sent = try String(contentsOfFile: outFile, encoding: .utf8)
        let lines = sent.split(separator: "\n", omittingEmptySubsequences: true)
        // The first prompt also reports the shell's AWS profile and kubeconfig.
        XCTAssertEqual(lines.count, 2, sent)
        XCTAssertTrue(sent.hasSuffix("\n"), "each event is newline terminated")
        XCTAssertEqual(lines.compactMap { ShellEnvEvent.decode(line: String($0)) }.count, 1, sent)
        let event = try XCTUnwrap(lines.lazy.compactMap { CommandEventDecoder.decode(line: String($0)) }.first, sent)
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

    /// Failures are reported after LCC_MIN_FAIL_SECONDS, successes and Ctrl-C only after
    /// LCC_MIN_SECONDS. shell_env is sent on the first prompt and when AWS_PROFILE or
    /// KUBECONFIG change, not on every prompt.
    func testFailuresUseTheShortThresholdAndEnvIsSentOnChange() throws {
        let systemSockets = ["/var/run/mDNSResponder", "/var/run/syslog", "/private/var/run/mDNSResponder"]
        guard let anySocket = systemSockets.first(where: DockerSocketLocator.isUnixSocket) else {
            throw XCTSkip("No system Unix socket found to satisfy the hook's -S check")
        }
        let script = #"""
        source "$1"
        _lcc_send() { [[ $1 == *shell_env* ]] && print -r -- "env:${${1#*aws_profile\":\"}%%\"*}" || print -r -- "cmd:${${1#*exit_code\":}%%,*}" }
        unset AWS_PROFILE AWS_DEFAULT_PROFILE KUBECONFIG
        _lcc_preexec "make lint"; (exit 1); _lcc_precmd
        _lcc_preexec "make ok"; true; _lcc_precmd
        _lcc_precmd
        AWS_PROFILE=dev _lcc_precmd
        _lcc_preexec "kubectl port-forward svc/a 80"; (exit 130); _lcc_precmd
        print -r -- done
        """#
        let result = try TestSupport.runZsh(
            script,
            arguments: [hook],
            environment: ["LCC_FORCE": "1", "LCC_MIN_SECONDS": "10", "LCC_MIN_FAIL_SECONDS": "0", "LCC_SOCKET": anySocket]
        )
        XCTAssertEqual(result.stdout, "env:\ncmd:1\nenv:dev\nenv:\ndone\n", result.stderr)
    }

    /// A port clash usually fails in under a second, below the 2 s failure threshold.
    /// Such a quick failure is sent (marked quick) only when the command names a port
    /// or starts a dev server; a typo or a quick `make` failure still never is.
    func testQuickFailuresAreSentOnlyWhenTheyMayBeAPortClash() throws {
        let systemSockets = ["/var/run/mDNSResponder", "/var/run/syslog", "/private/var/run/mDNSResponder"]
        guard let anySocket = systemSockets.first(where: DockerSocketLocator.isUnixSocket) else {
            throw XCTSkip("No system Unix socket found to satisfy the hook's -S check")
        }
        let script = #"""
        source "$1"
        _lcc_send() { [[ $1 == *shell_env* ]] && return; print -r -- "sent:${${1#*command\":\"}%%\"*}:${${1#*exit_code\":}%%,*}:${${(M)1%,\"quick\":true\}}:+quick}" }
        for c in "npm run dev -- --port 3000" "PORT=4000 node server.js" "flask run" "docker run -p 8080:80 nginx" \
                 "python3 -m http.server 4917" "kubectl port-forward svc/api 8080:80" "yarn dev" "curl localhost:3000" \
                 "make lint" "gti status" "npm install" "ls -la"; do
          _lcc_preexec "$c"; (exit 1); _lcc_precmd
        done
        _lcc_preexec "npm run dev -- --port 3000"; (exit 130); _lcc_precmd
        _lcc_preexec "npm run dev -- --port 3000"; true; _lcc_precmd
        LCC_MIN_FAIL_SECONDS=0
        _lcc_preexec "make lint"; (exit 2); _lcc_precmd
        print -r -- done
        """#
        let result = try TestSupport.runZsh(
            script,
            arguments: [hook],
            environment: ["LCC_FORCE": "1", "LCC_MIN_SECONDS": "10", "LCC_MIN_FAIL_SECONDS": "5", "LCC_SOCKET": anySocket]
        )
        XCTAssertEqual(result.stdout, """
        sent:npm run dev -- --port 3000:1:quick
        sent:PORT=4000 node server.js:1:quick
        sent:flask run:1:quick
        sent:docker run -p 8080:80 nginx:1:quick
        sent:python3 -m http.server 4917:1:quick
        sent:kubectl port-forward svc/api 8080:80:1:quick
        sent:yarn dev:1:quick
        sent:curl localhost:3000:1:quick
        sent:make lint:2:
        done

        """, result.stderr)
    }

    func testEventJSONMarksQuickFailures() throws {
        let quick = try TestSupport.runZsh(
            #"source "$1"; _lcc_event_json "flask run" 1 0.250 1; print -r -- "$REPLY""#,
            arguments: [hook],
            environment: ["LCC_FORCE": "1"]
        )
        XCTAssertEqual(try XCTUnwrap(CommandEventDecoder.decode(line: quick.stdout), quick.stdout + quick.stderr).quick, true)

        let normal = try TestSupport.runZsh(
            #"source "$1"; _lcc_event_json "flask run" 1 3.000; print -r -- "$REPLY""#,
            arguments: [hook],
            environment: ["LCC_FORCE": "1"]
        )
        XCTAssertFalse(normal.stdout.contains("quick"), normal.stdout)
        XCTAssertEqual(CommandEventDecoder.decode(line: normal.stdout)?.quick, false)
    }

    func testEnvJSONDecodes() throws {
        let result = try TestSupport.runZsh(
            #"source "$1"; AWS_PROFILE='a"b' KUBECONFIG=/k1:/k2 _lcc_env_json; print -r -- "$REPLY""#,
            arguments: [hook],
            environment: ["LCC_FORCE": "1"]
        )
        let event = try XCTUnwrap(ShellEnvEvent.decode(line: result.stdout), result.stdout + result.stderr)
        XCTAssertEqual(event.awsProfile, "a\"b")
        XCTAssertEqual(event.kubeconfig, "/k1:/k2")
        XCTAssertNotNil(event.shellPID)
    }
}
