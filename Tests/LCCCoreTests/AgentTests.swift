import Darwin
import XCTest
@testable import LCCCore

/// Agents' hook events, as the helper passes them on, and what the notch makes of them.
final class AgentEventTests: XCTestCase {
    private func envelope(_ agent: String, _ event: String, wait: Int = 0, _ payload: String) -> AgentEnvelope? {
        AgentEnvelope.decode(line: #"{"v":1,"agent":"\#(agent)","event":"\#(event)","wait":\#(wait),"payload":\#(payload)}"#)
    }

    func testClaudeCodeSessionEvents() throws {
        let start = try XCTUnwrap(envelope("claude", "SessionStart", #"{"session_id":"s1","cwd":"/Users/a/shop","source":"startup"}"#)?.event)
        XCTAssertEqual(start.kind, .sessionStarted)
        XCTAssertEqual(start.sessionID, "s1")
        XCTAssertEqual(start.cwd, "/Users/a/shop")

        XCTAssertEqual(envelope("claude", "UserPromptSubmit", #"{"session_id":"s1","prompt":"fix it"}"#)?.event?.kind, .working)
        XCTAssertEqual(envelope("claude", "Notification", #"{"session_id":"s1","notification_type":"idle_prompt","message":"Claude is waiting for your input"}"#)?.event?.kind,
                       .waitingForInput("Claude is waiting for your input"))
        XCTAssertEqual(envelope("claude", "Notification", #"{"session_id":"s1","notification_type":"permission_prompt","message":"Claude needs your permission to use Bash"}"#)?.event?.kind,
                       .needsPermissionNotice("Claude needs your permission to use Bash"))
        XCTAssertEqual(envelope("claude", "Stop", #"{"session_id":"s1","last_assistant_message":"All tests pass.\nDetails follow."}"#)?.event?.kind,
                       .finished("All tests pass."))
        XCTAssertEqual(envelope("claude", "StopFailure", #"{"session_id":"s1","error":"rate_limit","error_details":"Try again in 4 minutes"}"#)?.event?.kind,
                       .failed("Rate limited: Try again in 4 minutes"))
        XCTAssertEqual(envelope("claude", "Interrupt", #"{"session_id":"s1","source":"user"}"#)?.event?.kind, .interrupted)
        XCTAssertEqual(envelope("claude", "SessionEnd", #"{"session_id":"s1","reason":"prompt_input_exit"}"#)?.event?.kind, .sessionEnded("prompt_input_exit"))
    }

    func testAPermissionRequestKeepsOnlySessionSuggestions() throws {
        let event = try XCTUnwrap(envelope("claude", "PermissionRequest", wait: 60, #"""
        {"session_id":"s1","tool_name":"Bash","tool_input":{"command":"npm test","description":"Run tests"},
         "permission_suggestions":[
           {"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"npm test"}],"behavior":"allow","destination":"localSettings"},
           {"type":"setMode","mode":"acceptEdits","destination":"session"}]}
        """#)?.event)
        guard case .permissionRequested(let request) = event.kind else { return XCTFail("\(event.kind)") }
        XCTAssertEqual(request.toolName, "Bash")
        XCTAssertEqual(request.summary, "npm test")
        XCTAssertEqual(request.sessionSuggestions.count, 1, "a rule saved to settings stays a terminal choice")
    }

    func testCodexAndKiroRequestsAndOtherAgents() throws {
        guard case .permissionRequested(let codex)? = envelope("codex", "PermissionRequest", wait: 60,
            #"{"session_id":"c1","tool_name":"shell","tool_input":{"command":["bash","-lc","cargo test"]}}"#)?.event?.kind
        else { return XCTFail("codex") }
        XCTAssertEqual(codex.summary, "bash -lc cargo test")

        guard case .permissionRequested(let kiro)? = envelope("kiro", "PermissionRequest", wait: 60,
            #"{"tool_name":"fs_write","tool_input":{"path":"/Users/a/app/main.py"},"permission":"ask"}"#)?.event?.kind
        else { return XCTFail("kiro") }
        XCTAssertEqual(kiro.summary, "/Users/a/app/main.py")

        XCTAssertEqual(envelope("gemini", "Notification", #"{"session_id":"g1","notification_type":"ToolPermission","message":"Allow run_shell_command?"}"#)?.event?.kind,
                       .needsPermissionNotice("Allow run_shell_command?"))
        XCTAssertEqual(envelope("cursor", "stop", #"{"conversation_id":"k1","status":"error","error":"model unavailable"}"#)?.event?.kind,
                       .failed("model unavailable"))
        XCTAssertEqual(envelope("cursor", "stop", #"{"conversation_id":"k1","status":"aborted"}"#)?.event?.sessionID, "k1")
    }

    func testMalformedLinesAreRefused() {
        XCTAssertNil(AgentEnvelope.decode(line: "not json"))
        XCTAssertNil(AgentEnvelope.decode(line: #"{"v":2,"agent":"claude","event":"Stop","payload":{}}"#), "unknown version")
        XCTAssertNil(AgentEnvelope.decode(line: #"{"v":1,"agent":"someone","event":"Stop","payload":{}}"#), "unknown agent")
        XCTAssertNil(AgentEnvelope.decode(line: #"{"v":1,"agent":"claude","event":"","payload":{}}"#))
        XCTAssertNil(envelope("claude", "PreCompact", "{}")?.event, "events the app does not use")
        XCTAssertEqual(AgentEnvelope.decode(line: #"{"v":1,"agent":"claude","event":"PermissionRequest","wait":99999,"payload":{}}"#)?.wait, 3600)
    }

    // MARK: - Decisions

    private let request = AgentApprovalRequest(toolName: "Bash", summary: "npm test",
                                               sessionSuggestions: [.object(["type": .string("setMode"), "mode": .string("acceptEdits"), "destination": .string("session")])])

    func testDecisionsInEachAgentsFormat() {
        XCTAssertEqual(AgentDecision.allowOnce.hookOutput(for: .claude, request: request),
                       #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#)
        XCTAssertEqual(AgentDecision.deny.hookOutput(for: .codex, request: request),
                       #"{"hookSpecificOutput":{"decision":{"behavior":"deny","message":"The user denied this from Localhost Control Center."},"hookEventName":"PermissionRequest"}}"#)
        XCTAssertEqual(AgentDecision.allowOnce.hookOutput(for: .kiro, request: request),
                       #"{"hookSpecificOutput":{"decision":{"behavior":"allow"}}}"#)
        XCTAssertEqual(AgentDecision.allowForSession.hookOutput(for: .claude, request: request),
                       #"{"hookSpecificOutput":{"decision":{"behavior":"allow","updatedPermissions":[{"destination":"session","mode":"acceptEdits","type":"setMode"}]},"hookEventName":"PermissionRequest"}}"#)
    }

    func testNoDecisionMeansTheTerminalAsks() {
        XCTAssertNil(AgentDecision.answerInTerminal.hookOutput(for: .claude, request: request))
        XCTAssertNil(AgentDecision.allowOnce.hookOutput(for: .gemini, request: request), "Gemini CLI hooks cannot allow")
        XCTAssertNil(AgentDecision.allowOnce.hookOutput(for: .cursor, request: request))
    }
}

final class AgentSessionsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ kind: AgentEventKind, session: String? = "s1") -> AgentEvent {
        AgentEvent(agent: .claude, hookEvent: "x", sessionID: session, cwd: "/Users/a/shop", kind: kind)
    }

    func testATurnWithAnApproval() throws {
        var sessions = AgentSessions()
        XCTAssertEqual(sessions.apply(event(.sessionStarted), pid: 42, now: t0)?.session.state, .started)
        XCTAssertEqual(sessions.apply(event(.working), pid: 42, now: t0)?.session.state, .working)

        let approval = UUID()
        let asked = try XCTUnwrap(sessions.apply(event(.permissionRequested(AgentApprovalRequest(toolName: "Bash", summary: "rm -rf build"))),
                                                pid: 42, approvalID: approval, now: t0))
        XCTAssertEqual(asked.session.state, .needsApproval)
        XCTAssertEqual(asked.session.detail, "Bash: rm -rf build")
        XCTAssertEqual(asked.session.projectName, "shop")

        // The agent's own notification about the same prompt changes nothing.
        XCTAssertNil(sessions.apply(event(.needsPermissionNotice("needs permission")), pid: 42, now: t0))
        XCTAssertEqual(sessions.resolveApproval(approval, now: t0)?.session.state, .working)
        XCTAssertEqual(sessions.apply(event(.finished("Done")), pid: 42, now: t0)?.session.state, .finished)
        XCTAssertEqual(sessions.apply(event(.waitingForInput(nil)), pid: 42, now: t0)?.session.state, .waitingForInput)
    }

    func testFailuresInterruptionsAndEnds() {
        var sessions = AgentSessions()
        sessions.apply(event(.working), pid: 7, now: t0)
        XCTAssertEqual(sessions.apply(event(.failed("Rate limited")), pid: 7, now: t0)?.session.state, .failed("Rate limited"))
        XCTAssertEqual(sessions.apply(event(.interrupted), pid: 7, now: t0)?.session.state, .interrupted)
        XCTAssertEqual(sessions.apply(event(.sessionEnded("clear")), pid: 7, now: t0)?.session.state, .ended)
        XCTAssertTrue(sessions.processEnded(pid: 7, now: t0).isEmpty, "a session that ended properly did not end abruptly")
    }

    func testAProcessThatVanishesOrStops() {
        var sessions = AgentSessions()
        sessions.apply(event(.working), pid: 9, now: t0)
        XCTAssertEqual(sessions.processPaused(pid: 9, true, now: t0).first?.session.state, .paused)
        XCTAssertEqual(sessions.processPaused(pid: 9, false, now: t0).first?.session.state, .working)
        let gone = sessions.processEnded(pid: 9, now: t0)
        XCTAssertEqual(gone.first?.session.state, .endedAbruptly)
        XCTAssertTrue(gone.first?.session.state.needsAttention ?? false)
    }

    func testAgentsWithoutHooksStillAppear() {
        var sessions = AgentSessions()
        XCTAssertEqual(sessions.processStarted(agent: .gemini, pid: 55, cwd: "/Users/a/api", now: t0)?.session.state, .started)
        XCTAssertNil(sessions.processStarted(agent: .gemini, pid: 55, cwd: "/Users/a/api", now: t0), "listed once")
    }

    func testOrderPutsSessionsThatNeedTheUserFirstAndPrunesOldOnes() {
        var sessions = AgentSessions()
        sessions.apply(event(.working, session: "busy"), pid: 1, now: t0)
        sessions.apply(event(.sessionEnded(nil), session: "done"), pid: 2, now: t0)
        sessions.apply(event(.waitingForInput(nil), session: "asks"), pid: 3, now: t0.addingTimeInterval(-60))
        XCTAssertEqual(sessions.ordered.map(\.sessionID), ["asks", "busy", "done"])

        sessions.prune(now: t0.addingTimeInterval(AgentSessions.endedKeep + 1), livePIDs: [1, 3])
        XCTAssertEqual(Set(sessions.sessions.values.compactMap(\.sessionID)), ["busy", "asks"])
    }
}

/// The real helper script talking to the real server over a socket.
final class AgentHelperTests: XCTestCase {
    private var directory: String!
    private var helper: String { TestSupport.repositoryRoot.appendingPathComponent("shell/lcc-agent.zsh").path }

    override func setUpWithError() throws {
        directory = try TestSupport.makeShortTempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(atPath: directory) }
    }

    private func startServer(_ server: AgentSocketServer) throws {
        do {
            try server.start()
        } catch EventSocketServerError.bindFailed(let code) where code == EPERM || code == EACCES {
            throw XCTSkip("Unix socket bind is blocked in this environment (errno \(code)).")
        }
    }

    /// Runs the helper with `payload` on stdin.
    private func runHelper(_ agent: String, _ event: String, payload: String, socket: String, wait: String? = nil,
                           environment extra: [String: String] = [:]) throws -> (status: Int32, stdout: String) {
        var environment = ["LCC_AGENT_SOCKET": socket]
        if let wait { environment["LCC_AGENT_WAIT"] = wait }
        environment.merge(extra) { _, new in new }
        let result = try TestSupport.runZsh(#"print -r -- "$1" | /bin/zsh -f "$2" "$3" "$4""#,
                                            arguments: [payload, helper, agent, event], environment: environment)
        return (result.status, result.stdout)
    }

    func testTheHelperParsesInZsh() throws {
        let result = try TestSupport.runZsh(#"zsh -n "$1""#, arguments: [helper])
        XCTAssertEqual(result.status, 0, result.stderr)
    }

    func testAnEventReachesTheApp() throws {
        let socket = (directory as NSString).appendingPathComponent("a.sock")
        let received = expectation(description: "event")
        var request: AgentSocketServer.Request?
        let server = AgentSocketServer(socketPath: socket, handlerQueue: DispatchQueue(label: "test")) {
            request = $0
            received.fulfill()
        }
        try startServer(server)
        defer { server.stop() }

        let result = try runHelper("claude", "Stop", payload: "{\n  \"session_id\": \"s1\",\n  \"last_assistant_message\": \"done\"\n}", socket: socket)
        wait(for: [received], timeout: 5)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "", "status events print nothing")
        XCTAssertEqual(request?.envelope.event?.kind, .finished("done"))
        XCTAssertFalse(request?.awaitsDecision ?? true)
        // The socket's peer may be gone before the app accepts the connection (a slow
        // machine), so the helper names its parent and grandparent, which outlive it.
        XCTAssertEqual(request?.envelope.parentPIDs.count, 2, "the helper names its parent and grandparent")
    }

    func testTheHelperNamesTheAppTheAgentRunsInAndNothingOdd() throws {
        let socket = (directory as NSString).appendingPathComponent("f.sock")
        var hints: [AgentHostHint] = []
        let lock = NSLock()
        let server = AgentSocketServer(socketPath: socket, handlerQueue: DispatchQueue(label: "test")) { request in
            lock.lock(); hints.append(request.envelope.hostHint); lock.unlock()
        }
        try startServer(server)
        defer { server.stop() }

        _ = try runHelper("claude", "Stop", payload: "{}", socket: socket,
                          environment: ["__CFBundleIdentifier": "com.googlecode.iterm2", "TERM_PROGRAM": "iTerm.app"])
        _ = try runHelper("claude", "Stop", payload: "{}", socket: socket,
                          environment: ["__CFBundleIdentifier": #"x","wait":9,"y":""#, "TERM_PROGRAM": "a b"])
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            lock.lock(); let count = hints.count; lock.unlock()
            if count == 2 { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        lock.lock(); defer { lock.unlock() }
        XCTAssertEqual(hints.count, 2)
        XCTAssertTrue(hints.contains(AgentHostHint(bundleIdentifier: "com.googlecode.iterm2", termProgram: "iTerm.app")))
        XCTAssertTrue(hints.contains(AgentHostHint()), "values that are not plain names are left out, and the line still parses")
    }

    func testTheHelperNamesTheAgentsPane() throws {
        let socket = (directory as NSString).appendingPathComponent("p.sock")
        var panes: [AgentPane?] = []
        let lock = NSLock()
        let server = AgentSocketServer(socketPath: socket, handlerQueue: DispatchQueue(label: "test")) { request in
            lock.lock(); panes.append(request.envelope.hostHint.pane); lock.unlock()
        }
        try startServer(server)
        defer { server.stop() }

        let environments = [
            ["TMUX": "/private/tmp/tmux-501/default,4242,0", "TMUX_PANE": "%7"], ["WEZTERM_PANE": "12"],
            ["TMUX": #"/tmp/x","wait":9,0"#, "TMUX_PANE": "%7"], ["TMUX_PANE": "%7"], ["WEZTERM_PANE": "1 2"],
        ]
        for environment in environments { _ = try runHelper("claude", "Stop", payload: "{}", socket: socket, environment: environment) }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            lock.lock(); let count = panes.count; lock.unlock()
            if count == environments.count { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        lock.lock(); defer { lock.unlock() }
        XCTAssertEqual(panes.count, environments.count, "every line still parses")
        XCTAssertEqual(panes.compactMap { $0 }.count, 2)
        XCTAssertTrue(panes.contains(.tmux(socket: "/private/tmp/tmux-501/default", pane: "%7")))
        XCTAssertTrue(panes.contains(.wezterm(pane: "12")))
    }

    func testADecisionClickedInTheNotchReachesTheAgent() throws {
        let socket = (directory as NSString).appendingPathComponent("b.sock")
        var server: AgentSocketServer!
        server = AgentSocketServer(socketPath: socket, handlerQueue: DispatchQueue(label: "test")) { request in
            guard case .permissionRequested(let ask)? = request.envelope.event?.kind else { return }
            server.respond(to: request.id, output: AgentDecision.allowOnce.hookOutput(for: .claude, request: ask))
        }
        try startServer(server)
        defer { server.stop() }

        let result = try runHelper("claude", "PermissionRequest",
                                   payload: #"{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"npm test"}}"#, socket: socket)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"# + "\n")
    }

    func testWithoutADecisionTheHelperPrintsNothingAndTheAppHearsItLeft() throws {
        let socket = (directory as NSString).appendingPathComponent("c.sock")
        let gone = expectation(description: "gone")
        let server = AgentSocketServer(socketPath: socket, handlerQueue: DispatchQueue(label: "test"), onGone: { _ in gone.fulfill() }) { _ in }
        try startServer(server)
        defer { server.stop() }

        let started = Date()
        let result = try runHelper("claude", "PermissionRequest", payload: #"{"tool_name":"Bash"}"#, socket: socket, wait: "1")
        XCTAssertEqual(result.stdout, "", "no decision: the agent asks in the terminal")
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        wait(for: [gone], timeout: 5)
        XCTAssertEqual(server.waitingCount, 0)
    }

    func testAnswerInTerminalSendsNoDecision() throws {
        let socket = (directory as NSString).appendingPathComponent("d.sock")
        var server: AgentSocketServer!
        server = AgentSocketServer(socketPath: socket, handlerQueue: DispatchQueue(label: "test")) { request in
            server.respond(to: request.id, output: AgentDecision.answerInTerminal.hookOutput(for: .claude, request: AgentApprovalRequest(toolName: "Bash", summary: "")))
        }
        try startServer(server)
        defer { server.stop() }
        let result = try runHelper("claude", "PermissionRequest", payload: #"{"tool_name":"Bash"}"#, socket: socket)
        XCTAssertEqual(result.stdout, "")
    }

    func testWithoutTheAppTheHelperIsQuietAndQuick() throws {
        let started = Date()
        let result = try runHelper("claude", "PermissionRequest", payload: #"{"tool_name":"Bash"}"#,
                                   socket: (directory as NSString).appendingPathComponent("none.sock"))
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    func testUnknownAgentsAndEventNamesAreNotSent() throws {
        let socket = (directory as NSString).appendingPathComponent("e.sock")
        var count = 0
        let server = AgentSocketServer(socketPath: socket, handlerQueue: DispatchQueue(label: "test")) { _ in count += 1 }
        try startServer(server)
        defer { server.stop() }
        _ = try runHelper("someone", "Stop", payload: "{}", socket: socket)
        _ = try runHelper("claude", "Stop\",\"wait\":9,\"x", payload: "{}", socket: socket)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(count, 0)
    }
}

final class AgentAlertTests: XCTestCase {
    private func transition(_ state: AgentState, detail: String? = "Bash: npm test") -> AgentTransition {
        AgentTransition(session: AgentSession(id: "claude:s1", agent: .claude, sessionID: "s1", cwd: "/Users/a/shop", pid: 4,
                                              state: state, since: Date(), detail: detail, lastEvent: Date(), pendingApprovals: []),
                        previous: .working)
    }

    func testToastsSayWhatTheAgentNeedsAndHideDetailsByDefault() throws {
        let approval = try XCTUnwrap(FlashAlertFactory.agentAlert(for: transition(.needsApproval)))
        XCTAssertEqual(approval.title, "Claude Code needs approval")
        XCTAssertEqual(approval.subtitle, "shop · Bash: npm test")
        XCTAssertEqual(approval.severity, .warning)
        XCTAssertEqual(approval.targetTab, .agents)
        let hidden = approval.toastText(.hide)
        XCTAssertEqual(hidden.title, "Claude Code needs approval")
        XCTAssertNil(hidden.subtitle, "no folder or command on a shared screen")

        let failed = try XCTUnwrap(FlashAlertFactory.agentAlert(for: transition(.failed("Rate limited"), detail: "Rate limited")))
        XCTAssertEqual(failed.severity, .error)
        XCTAssertEqual(failed.toastText(.hide).title, "Claude Code failed")
        XCTAssertEqual(FlashAlertFactory.agentAlert(for: transition(.endedAbruptly))?.title, "Claude Code ended abruptly")
        XCTAssertNil(FlashAlertFactory.agentAlert(for: transition(.working)), "working is not news")
        XCTAssertNil(FlashAlertFactory.agentAlert(for: transition(.paused)))
    }
}

final class ApprovalToastTests: XCTestCase {
    private let id = UUID()

    func testTheToastSaysWhatTheAgentWantsWithDenyAndAllow() throws {
        let request = AgentApprovalRequest(toolName: "Bash", summary: "npm test -- --watch=false")
        let alert = FlashAlertFactory.approvalAlert(id: id, agent: .claude, project: "shop", request: request)
        XCTAssertEqual(alert.title, "Claude Code wants to run a command")
        XCTAssertEqual(alert.subtitle, "npm test -- --watch=false")
        XCTAssertNil(alert.trailing, "the title stays whole")
        XCTAssertEqual(alert.note, "shop")
        XCTAssertEqual(alert.targetTab, .agents)
        XCTAssertEqual(alert.approvalID, id)
        XCTAssertEqual(alert.action?.kind, .answerApproval(id: id, decision: .allowOnce))
        XCTAssertEqual(alert.secondaryAction?.kind, .answerApproval(id: id, decision: .deny))
        XCTAssertTrue(alert.action?.isAllow ?? false)
        XCTAssertTrue(alert.secondaryAction?.isStop ?? false)

        let hidden = alert.toastText(.hide)
        XCTAssertEqual(hidden.title, "Claude Code wants to run a command")
        XCTAssertEqual(hidden.subtitle, "npm …", "only the program with details hidden")
    }

    func testVerbsAndHiddenTargets() {
        XCTAssertEqual(FlashAlertFactory.approvalVerb(tool: "Edit"), "change a file")
        XCTAssertEqual(FlashAlertFactory.approvalVerb(tool: "shell"), "run a command")
        XCTAssertEqual(FlashAlertFactory.approvalVerb(tool: "WebFetch"), "use the web")
        XCTAssertEqual(FlashAlertFactory.approvalVerb(tool: "mcp__github__create_issue"), "use mcp__github__create_issue")
        XCTAssertEqual(FlashAlertFactory.briefTarget(AgentApprovalRequest(toolName: "Edit", summary: "/Users/a/shop/src/app.ts")), "app.ts")
        XCTAssertEqual(FlashAlertFactory.briefTarget(AgentApprovalRequest(toolName: "Bash", summary: "/usr/bin/make")), "make")
    }

    func testSecretsInTheCommandAreHidden() {
        let request = AgentApprovalRequest(toolName: "Bash", summary: "curl -H 'Authorization: Bearer abcdefghijklmnopqrstuvwxyz0123456789' https://api.example.com")
        let alert = FlashAlertFactory.approvalAlert(id: id, agent: .codex, project: nil, request: request)
        XCTAssertFalse(alert.subtitle?.contains("abcdefghijklmnopqrstuvwxyz0123456789") ?? true, alert.subtitle ?? "")
    }

    func testResultsOfAnsweringFromTheToast() {
        let allow = FlashAction(kind: .answerApproval(id: id, decision: .allowOnce), label: "Allow", symbol: "checkmark")
        XCTAssertEqual(FlashAlertFactory.alert(forActionResult: allow, succeeded: true).title, "Allowed")
        let deny = FlashAction(kind: .answerApproval(id: id, decision: .deny), label: "Deny", symbol: "xmark")
        XCTAssertEqual(FlashAlertFactory.alert(forActionResult: deny, succeeded: true).title, "Denied")
        XCTAssertEqual(FlashAlertFactory.alert(forActionResult: allow, succeeded: false, message: "Codex stopped waiting; answer in its terminal.").subtitle,
                       "Codex stopped waiting; answer in its terminal.")
    }

    func testAPromptAndTheToolThatRanAfterItMatch() throws {
        func envelope(_ event: String, _ payload: String) throws -> AgentEnvelope {
            try XCTUnwrap(AgentEnvelope.decode(line: #"{"v":1,"agent":"claude","event":"\#(event)","wait":0,"payload":\#(payload)}"#))
        }
        let asked = try envelope("PermissionRequest", #"{"session_id":"s1","tool_name":"Bash","tool_input":{"description":"Run tests","command":"npm test"}}"#)
        let ran = try envelope("PostToolUse", #"{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"npm test","description":"Run tests"},"tool_response":{"stdout":"ok"}}"#)
        let other = try envelope("PostToolUse", #"{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"ls"}}"#)
        XCTAssertNotNil(asked.toolFingerprint)
        XCTAssertEqual(asked.toolFingerprint, ran.toolFingerprint, "key order does not matter")
        XCTAssertNotEqual(asked.toolFingerprint, other.toolFingerprint)
        XCTAssertTrue(ran.isAfterTool)
        XCTAssertFalse(asked.isAfterTool)
        XCTAssertTrue(try envelope("UserPromptSubmit", #"{"session_id":"s1"}"#).isNewPrompt)
    }
}
