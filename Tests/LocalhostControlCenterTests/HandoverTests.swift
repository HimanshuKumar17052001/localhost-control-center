import LCCCore
import XCTest
@testable import LocalhostControlCenter

/// What a new version goes on with after an update.
@MainActor
final class HandoverTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testListsGoOnAndNothingStaysOnDisk() throws {
        let since = Date(timeIntervalSince1970: 1_800_000_000)
        var sessions = AgentSessions()
        sessions.apply(AgentEvent(agent: .codex, hookEvent: "Stop", sessionID: "1", cwd: "/code/shop", kind: .failed("out of tokens")), pid: 42,
                       host: AgentHost(name: "iTerm", bundleIdentifier: "com.googlecode.iterm2", pid: 7, tty: "/dev/ttys009"), now: since)
        let working = try XCTUnwrap(sessions.ordered.first)
        let events = [CommandEvent(command: "npm test", exitCode: 1, durationSeconds: 3, finishedAt: since), CommandEvent(command: "sleep 9", exitCode: 0, durationSeconds: 9, finishedAt: since)]
        Handover(commands: events.map { Handover.Command(event: $0, stoppedByApp: $0.exitCode == 1) }, env: ShellEnvEvent(awsProfile: "dev", kubeconfig: "/k"),
                 agents: [working], folder: "/code", opensAtLogin: true).write(beside: folder.appendingPathComponent("New.app"))
        let file = folder.appendingPathComponent("handover.json").path
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int, 0o600, "commands are nobody else's to read")

        let known = try XCTUnwrap(Handover.take(from: folder))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        XCTAssertNil(Handover.take(from: folder))
        XCTAssertEqual(known.agents, [working])
        XCTAssertEqual(known.commands.map(\.stoppedByApp), [true, false])
        XCTAssertEqual(known.env, ShellEnvEvent(awsProfile: "dev", kubeconfig: "/k"))
        XCTAssertEqual(known.folder, "/code")
        XCTAssertTrue(known.opensAtLogin)

        let commands = CommandsStore(socketPath: folder.path + "/none.sock", defaults: try XCTUnwrap(UserDefaults(suiteName: "handover-test")))
        var toasts = 0
        commands.onEvent = { _ in toasts += 1 }
        commands.restore(known.commands.map(\.event), env: known.env)
        XCTAssertEqual(commands.records.map(\.event.command), ["npm test", "sleep 9"], "newest first, as before")
        XCTAssertEqual(commands.records.first?.event.finishedAt, since)
        XCTAssertEqual(toasts, 0)
        let agents = AgentsStore()
        agents.restore(known.agents)
        XCTAssertEqual(agents.sessions, [working])
    }

    func testAnotherFormIsLeftAlone() throws {
        try Data("{\"commands\": 3}".utf8).write(to: folder.appendingPathComponent("handover.json"))
        XCTAssertNil(Handover.take(from: folder))
    }
}
