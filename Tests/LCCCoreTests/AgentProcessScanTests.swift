import Darwin
import Foundation
import XCTest
@testable import LCCCore

/// Agents found in the process list, for the ones no hook told the app about.
final class AgentProcessScanTests: XCTestCase {
    private struct Process {
        var name: String
        var ppid: Int32 = 1
        var uid: uid_t = getuid()
        var terminal = true
        var arguments: [String] = []
    }

    private func scan(_ processes: [Int32: Process]) -> [AgentProcessScan.Found] {
        AgentProcessScan.agents(
            pids: Array(processes.keys),
            info: { pid in processes[pid].map { ProcessBSDInfo(ppid: $0.ppid, uid: $0.uid, startedAt: Date(), hasTerminal: $0.terminal, name: $0.name) } },
            arguments: { processes[$0]?.arguments },
            cwd: { "/Users/me/p\($0)" }
        )
    }

    func testAgentsInATerminalAreFound() {
        let found = scan([
            10: Process(name: "claude"),
            11: Process(name: "codex"),
            12: Process(name: "node", arguments: ["node", "/opt/homebrew/lib/node_modules/@google/gemini-cli/dist/index.js"]),
            13: Process(name: "kiro-cli-chat"),
            14: Process(name: "node", arguments: ["node", "/Users/me/.npm-global/lib/node_modules/@anthropic-ai/claude-code/cli.js", "--resume"]),
        ])
        XCTAssertEqual(found.map(\.agent), [.claude, .codex, .gemini, .kiro, .claude])
        XCTAssertEqual(found.first?.cwd, "/Users/me/p10")
    }

    func testOtherProgramsAndOtherPeoplesAreLeftAlone() {
        let found = scan([
            20: Process(name: "claude", terminal: false),
            21: Process(name: "claude", uid: getuid() + 1),
            22: Process(name: "node", arguments: ["node", "server.js", "--name", "/@anthropic-ai/claude-code/x", "a", "b"]),
            23: Process(name: "node", arguments: ["node", "/Users/me/web/node_modules/.bin/next", "dev"]),
            24: Process(name: "Claude"),
            25: Process(name: "q"),
        ])
        XCTAssertEqual(found.map(\.pid), [24], "without a terminal, another user's, another program, and the package named past its place: never; the Claude app's name is lowercased like the rest")
    }

    /// npm's codex is node starting the real one: the inner one is the agent its hooks name.
    func testOnlyTheInnermostOfALauncherAndItsAgent() {
        let found = scan([
            30: Process(name: "node", ppid: 29, arguments: ["node", "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js"]),
            31: Process(name: "codex", ppid: 30),
            29: Process(name: "zsh"),
            40: Process(name: "claude", ppid: 39),
            41: Process(name: "zsh", ppid: 40),
            42: Process(name: "codex", ppid: 41),
        ])
        XCTAssertEqual(found.map(\.pid), [31, 40, 42], "an agent started from another kind's shell counts on its own")
    }

    func testTheCommandLineIsReadFromTheKernelsList() throws {
        var bytes: [UInt8] = []
        withUnsafeBytes(of: Int32(3)) { bytes += $0 }
        bytes += Array("/usr/local/bin/node".utf8) + [0, 0, 0, 0]
        for word in ["node", "/x/@openai/codex/bin/codex.js", "--yolo", "HOME=/Users/me"] { bytes += Array(word.utf8) + [0] }
        XCTAssertEqual(AgentProcessScan.parseArguments(bytes), ["node", "/x/@openai/codex/bin/codex.js", "--yolo"])
        XCTAssertNil(AgentProcessScan.parseArguments(Array(bytes.prefix(30))), "cut short")
        XCTAssertNil(AgentProcessScan.parseArguments([255, 255, 255, 127, 0]), "a count that can't be")

        let child = Foundation.Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["7"]
        try child.run()
        defer { child.terminate() }
        XCTAssertEqual(AgentProcessScan.arguments(of: child.processIdentifier), ["/bin/sleep", "7"])
        XCTAssertTrue(AgentProcessScan.allPIDs().contains(child.processIdentifier))
    }

    /// The row of an agent found running becomes its session's row when its hooks speak.
    func testAHookTakesOverTheRowOfAnAgentFoundRunning() throws {
        var sessions = AgentSessions()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let found = try XCTUnwrap(sessions.processStarted(agent: .claude, pid: 77, cwd: "/Users/me/shop", detail: "Connect Claude Code in the menu to see what it does", now: t0))
        XCTAssertEqual(found.session.state, .started)
        XCTAssertNil(sessions.processStarted(agent: .claude, pid: 77, cwd: nil, now: t0), "listed once")

        let start = AgentEvent(agent: .claude, hookEvent: "SessionStart", sessionID: "s1", cwd: "/Users/me/shop", kind: .sessionStarted)
        XCTAssertTrue(sessions.endOthers(agent: .claude, pid: 77, except: "claude:s1", now: t0).isEmpty, "found running is not another conversation")
        sessions.apply(start, pid: 77, now: t0.addingTimeInterval(5))
        let working = AgentEvent(agent: .claude, hookEvent: "UserPromptSubmit", sessionID: "s1", cwd: "/Users/me/shop", kind: .working)
        XCTAssertEqual(sessions.apply(working, pid: 77, now: t0.addingTimeInterval(6))?.session.state, .working)
        XCTAssertEqual(sessions.sessions.count, 1, "one row")
        let session = try XCTUnwrap(sessions.sessions["claude:s1"])
        XCTAssertNil(session.detail)
        XCTAssertEqual(session.pid, 77)
    }
}
