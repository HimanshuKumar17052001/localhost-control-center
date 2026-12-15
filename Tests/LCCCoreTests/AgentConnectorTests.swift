import XCTest
@testable import LCCCore

final class AgentConnectorTests: XCTestCase {
    private var home: String!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        home = (NSTemporaryDirectory() as NSString).appendingPathComponent("lcc-agents-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home { try? FileManager.default.removeItem(atPath: home) }
    }

    private func install(_ agent: AgentKind) throws {
        try FileManager.default.createDirectory(atPath: AgentConnector.configDirectory(for: agent, home: home), withIntermediateDirectories: true)
    }

    private func json(_ path: String) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any])
    }

    private func ourCommands(_ settings: [String: Any]) -> [String] {
        let hooks = settings["hooks"] as? [String: Any] ?? [:]
        return hooks.values.flatMap { ($0 as? [[String: Any]]) ?? [] }
            .flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
            .compactMap { $0["command"] as? String }
            .filter { $0.contains(AgentConnector.marker) }
    }

    func testClaudeCodeKeepsEverythingElseAndConnectsOnce() throws {
        try install(.claude)
        let path = AgentConnector.configPath(for: .claude, home: home)
        let original = """
        {"model":"opus","permissions":{"allow":["Bash(npm test)"]},
         "hooks":{"Stop":[{"hooks":[{"type":"command","command":"afplay /System/Library/Sounds/Glass.aiff"}]}]}}
        """
        try Data(original.utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(AgentConnector.state(of: .claude, home: home), .notConnected)

        let backup = try XCTUnwrap(try AgentConnector.connect(.claude, home: home, newerClaude: true, now: now))
        XCTAssertEqual(String(decoding: try Data(contentsOf: URL(fileURLWithPath: backup)), as: UTF8.self), original)
        XCTAssertEqual(AgentConnector.state(of: .claude, home: home), .connected)

        var settings = try json(path)
        XCTAssertEqual(settings["model"] as? String, "opus")
        XCTAssertEqual((settings["permissions"] as? [String: Any])?["allow"] as? [String], ["Bash(npm test)"])
        let hooks = try XCTUnwrap(settings["hooks"] as? [String: Any])
        XCTAssertEqual((hooks["Stop"] as? [Any])?.count, 2, "the user's own Stop hook stays")
        XCTAssertEqual(Set(hooks.keys), ["SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Notification", "Stop", "StopFailure", "Interrupt", "SessionEnd"])
        let permission = try XCTUnwrap((hooks["PermissionRequest"] as? [[String: Any]])?.first)
        XCTAssertEqual(permission["matcher"] as? String, "*")
        XCTAssertEqual(((permission["hooks"] as? [[String: Any]])?.first?["timeout"]) as? Int, AgentConnector.approvalWait + 30)

        try AgentConnector.connect(.claude, home: home, newerClaude: true, now: now)
        settings = try json(path)
        XCTAssertEqual(ourCommands(settings).count, 9, "connecting again replaces, never adds twice")

        try XCTUnwrap(try AgentConnector.disconnect(.claude, home: home, now: now))
        settings = try json(path)
        XCTAssertTrue(ourCommands(settings).isEmpty)
        XCTAssertEqual((((settings["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String,
                       "afplay /System/Library/Sounds/Glass.aiff")
        XCTAssertEqual(Set((settings["hooks"] as? [String: Any])?.keys ?? [:].keys), ["Stop"])
        XCTAssertEqual(AgentConnector.state(of: .claude, home: home), .notConnected)
    }

    func testHooksFromAnEarlierVersionAreOutdatedUntilConnectedAgain() throws {
        try install(.claude)
        let path = AgentConnector.configPath(for: .claude, home: home)
        // What 0.3.0 wrote: no PostToolUse.
        let old = AgentConnector.command(agent: .claude, event: "PermissionRequest")
        let written = try JSONSerialization.data(withJSONObject: ["hooks": ["PermissionRequest": [["matcher": "*", "hooks": [["type": "command", "command": old]]]]]])
        try written.write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(AgentConnector.state(of: .claude, home: home), .outdated)

        try AgentConnector.connect(.claude, home: home, now: now)
        XCTAssertEqual(AgentConnector.state(of: .claude, home: home), .connected)
        XCTAssertEqual(ourCommands(try json(path)).filter { $0.hasSuffix("PermissionRequest") }.count, 1, "updating replaces, never doubles")
    }

    func testOlderClaudeCodeGetsOnlyTheEventsItKnows() {
        XCTAssertFalse(AgentConnector.entries(for: .claude).map(\.event).contains("Interrupt"))
        XCTAssertTrue(AgentConnector.isNewerClaude(versionOutput: "2.1.346 (Claude Code)"))
        XCTAssertTrue(AgentConnector.isNewerClaude(versionOutput: "2.2.0 (Claude Code)"))
        XCTAssertFalse(AgentConnector.isNewerClaude(versionOutput: "2.1.120 (Claude Code)"))
        XCTAssertFalse(AgentConnector.isNewerClaude(versionOutput: nil))
        XCTAssertFalse(AgentConnector.isNewerClaude(versionOutput: "garbage"))
    }

    func testAConfigThatIsNotJSONIsNeverOverwritten() throws {
        try install(.claude)
        let path = AgentConnector.configPath(for: .claude, home: home)
        try Data("{ \"model\": \"opus\", // a comment\n}".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try AgentConnector.connect(.claude, home: home, now: now))
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "{ \"model\": \"opus\", // a comment\n}")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: (path as NSString).deletingLastPathComponent), ["settings.json"])
    }

    func testAnAgentThatWasNeverRunIsNotInstalled() {
        XCTAssertEqual(AgentConnector.state(of: .codex, home: home), .notInstalled)
        XCTAssertThrowsError(try AgentConnector.connect(.codex, home: home, now: now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: AgentConnector.configDirectory(for: .codex, home: home)), "nothing is created")
    }

    func testCodexGetsItsOwnHooksFileWithItsLimits() throws {
        try install(.codex)
        XCTAssertNil(try AgentConnector.connect(.codex, home: home, now: now), "no file before: nothing to back up")
        let settings = try json(AgentConnector.configPath(for: .codex, home: home))
        let hooks = try XCTUnwrap(settings["hooks"] as? [String: Any])
        XCTAssertEqual(Set(hooks.keys), ["SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop", "Interrupt", "SessionEnd"])
        let end = try XCTUnwrap(((hooks["SessionEnd"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(end["timeout"] as? Int, 3, "Codex caps SessionEnd at 3 seconds")
        try AgentConnector.disconnect(.codex, home: home, now: now)
        XCTAssertEqual(AgentConnector.state(of: .codex, home: home), .notConnected)
    }

    func testKiroGetsAFileOfItsOwn() throws {
        try install(.kiro)
        try AgentConnector.connect(.kiro, home: home, now: now)
        let path = AgentConnector.configPath(for: .kiro, home: home)
        let file = try json(path)
        XCTAssertEqual(file["version"] as? String, "v1")
        let hooks = try XCTUnwrap(file["hooks"] as? [[String: Any]])
        XCTAssertEqual(hooks.compactMap { $0["trigger"] as? String }, ["SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop", "SessionEnd"])
        XCTAssertEqual((hooks[2]["action"] as? [String: Any])?["command"] as? String, AgentConnector.command(agent: .kiro, event: "PermissionRequest"))
        try AgentConnector.disconnect(.kiro, home: home, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testGeminiTimeoutsAreInMilliseconds() throws {
        try install(.gemini)
        try AgentConnector.connect(.gemini, home: home, now: now)
        let hooks = try XCTUnwrap(try json(AgentConnector.configPath(for: .gemini, home: home))["hooks"] as? [String: Any])
        let handler = try XCTUnwrap(((hooks["AfterAgent"] as? [[String: Any]])?.first?["hooks"] as? [[String: Any]])?.first)
        XCTAssertEqual(handler["timeout"] as? Int, 10_000)
        XCTAssertEqual(handler["name"] as? String, "localhost-control-center-AfterAgent")
    }

    func testALinkedConfigStaysALink() throws {
        try install(.claude)
        let repository = (home as NSString).appendingPathComponent("dotfiles")
        try FileManager.default.createDirectory(atPath: repository, withIntermediateDirectories: true)
        let target = (repository as NSString).appendingPathComponent("claude-settings.json")
        try Data(#"{"model":"opus"}"#.utf8).write(to: URL(fileURLWithPath: target))
        let path = AgentConnector.configPath(for: .claude, home: home)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
        try AgentConnector.connect(.claude, home: home, now: now)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: path), target)
        XCTAssertFalse(ourCommands(try json(target)).isEmpty)
    }

    /// The command written into a config, run the way agents run it (through sh), finds
    /// the helper despite the space in "Application Support".
    func testTheWrittenCommandReachesTheApp() throws {
        let base = "/tmp/lcc-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: base) }
        let fakeHome = (base as NSString).appendingPathComponent("h")
        let helper = AppPaths(homeDirectory: fakeHome).installedAgentHelperPath
        try FileManager.default.createDirectory(atPath: (helper as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: TestSupport.repositoryRoot.appendingPathComponent("shell/lcc-agent.zsh").path, toPath: helper)

        let socket = (base as NSString).appendingPathComponent("a.sock")
        let received = expectation(description: "event")
        var event: AgentEvent?
        let server = AgentSocketServer(socketPath: socket, handlerQueue: DispatchQueue(label: "test")) {
            event = $0.envelope.event
            received.fulfill()
        }
        do { try server.start() } catch EventSocketServerError.bindFailed(let code) where code == EPERM || code == EACCES {
            throw XCTSkip("Unix socket bind is blocked here")
        }
        defer { server.stop() }

        let command = AgentConnector.command(agent: .claude, event: "Stop")
        let result = try TestSupport.runZsh(#"print -r -- '{"session_id":"s9"}' | /bin/sh -c "$1""#, arguments: [command],
                                            environment: ["HOME": fakeHome, "LCC_AGENT_SOCKET": socket])
        XCTAssertEqual(result.status, 0, result.stderr)
        wait(for: [received], timeout: 5)
        XCTAssertEqual(event?.sessionID, "s9")
        XCTAssertEqual(event?.kind, .finished(nil))
    }
}
