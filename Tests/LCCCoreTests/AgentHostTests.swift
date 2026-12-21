import Darwin
import XCTest
@testable import LCCCore

/// Finding the terminal or editor an agent runs in, and the toast that takes the user there.
final class AgentHostTests: XCTestCase {
    private typealias Step = AgentHostFinder.Step

    // MARK: - The helper's hint

    func testTheEnvelopeCarriesTheAppsNamesAndRefusesAnythingElse() throws {
        let line = #"{"v":1,"agent":"claude","event":"Stop","wait":0,"app":"com.googlecode.iterm2","term":"iTerm.app","payload":{}}"#
        let envelope = try XCTUnwrap(AgentEnvelope.decode(line: line))
        XCTAssertEqual(envelope.hostHint, AgentHostHint(bundleIdentifier: "com.googlecode.iterm2", termProgram: "iTerm.app"))

        let odd = #"{"v":1,"agent":"claude","event":"Stop","wait":0,"app":"x\" y","term":"a/b","payload":{}}"#
        XCTAssertEqual(try XCTUnwrap(AgentEnvelope.decode(line: odd)).hostHint, AgentHostHint(), "only plain names")
        let older = #"{"v":1,"agent":"claude","event":"Stop","wait":0,"payload":{}}"#
        XCTAssertEqual(try XCTUnwrap(AgentEnvelope.decode(line: older)).hostHint, AgentHostHint(), "an older helper sends neither")
        XCTAssertNil(AgentHostHint(bundleIdentifier: String(repeating: "a", count: 129)).bundleIdentifier)
        XCTAssertNil(AgentHostHint(bundleIdentifier: "").bundleIdentifier)
    }

    /// Under tmux or WezTerm the helper names the agent's pane; anything that isn't plainly
    /// one is left out.
    func testTheEnvelopeCarriesThePane() throws {
        func pane(_ fields: String) throws -> AgentPane? {
            let line = #"{"v":1,"agent":"claude","event":"Stop","wait":0,"# + fields + #","payload":{}}"#
            return try XCTUnwrap(AgentEnvelope.decode(line: line)).hostHint.pane
        }
        XCTAssertEqual(try pane(#""tmuxPane":"%12","tmuxSocket":"/private/tmp/tmux-501/default""#), .tmux(socket: "/private/tmp/tmux-501/default", pane: "%12"))
        XCTAssertEqual(try pane(#""weztermPane":"3""#), .wezterm(pane: "3"))
        XCTAssertEqual(try pane(#""tmuxPane":"%1","tmuxSocket":"/tmp/t","weztermPane":"3""#), .tmux(socket: "/tmp/t", pane: "%1"), "tmux inside WezTerm: the pane is tmux's")
        let odd = [
            #""tmuxPane":"%12""#, #""tmuxPane":"12","tmuxSocket":"/tmp/t""#, #""tmuxPane":"%1;kill","tmuxSocket":"/tmp/t""#,
            #""tmuxPane":"%1","tmuxSocket":"tmp/t""#, #""tmuxPane":"%1","tmuxSocket":"/tmp/../etc/x""#, #""tmuxPane":"%1","tmuxSocket":"/tmp/a b""#,
            #""weztermPane":"-1""#, #""weztermPane":"1234567890""#, #""tmuxPane":"","tmuxSocket":"","weztermPane":"""#,
        ]
        for fields in odd { XCTAssertNil(try pane(fields), fields) }
    }

    func testTheHintNamesTheMostSpecificAppFirst() {
        XCTAssertEqual(AgentHostHint(bundleIdentifier: "com.apple.Terminal", termProgram: "tmux").candidates, ["com.apple.Terminal"])
        XCTAssertEqual(AgentHostHint(termProgram: "Apple_Terminal").candidates, ["com.apple.Terminal"])
        XCTAssertEqual(AgentHostHint(bundleIdentifier: "com.googlecode.iterm2", termProgram: "iTerm.app").candidates, ["com.googlecode.iterm2"])
        XCTAssertEqual(AgentHostHint(bundleIdentifier: "com.mitchellh.ghostty", termProgram: "WezTerm").candidates,
                       ["com.mitchellh.ghostty", "com.github.wez.wezterm"])
        XCTAssertEqual(AgentHostHint(termProgram: "vscode").candidates, [], "VS Code, Cursor and Windsurf all say vscode")
    }

    // MARK: - Finding the app

    func testTheFirstAppAboveTheAgentIsItsHost() throws {
        // claude <- zsh <- login <- iTermServer <- iTerm2
        let steps = [Step(pid: 50, appBundleIdentifier: nil), Step(pid: 40, appBundleIdentifier: nil), Step(pid: 30, appBundleIdentifier: nil),
                     Step(pid: 20, appBundleIdentifier: nil), Step(pid: 10, appBundleIdentifier: "com.googlecode.iterm2")]
        let found = try XCTUnwrap(AgentHostFinder.find(steps: steps, hint: AgentHostHint(bundleIdentifier: "com.apple.Terminal"),
                                                       excluding: "dev.localhostcontrolcenter.app") { _ in 99 })
        XCTAssertEqual(found.bundleIdentifier, "com.googlecode.iterm2", "the process tree wins over the environment")
        XCTAssertEqual(found.pid, 10)
    }

    func testWithoutAnAppAboveItTheEnvironmentNamesOneThatRuns() throws {
        // Under tmux: claude <- zsh <- tmux server <- launchd.
        let steps = [Step(pid: 50, appBundleIdentifier: nil), Step(pid: 40, appBundleIdentifier: nil), Step(pid: 30, appBundleIdentifier: nil)]
        let hint = AgentHostHint(bundleIdentifier: "com.apple.Terminal", termProgram: "tmux")
        let found = try XCTUnwrap(AgentHostFinder.find(steps: steps, hint: hint, excluding: nil) { $0 == "com.apple.Terminal" ? 7 : nil })
        XCTAssertEqual(found.bundleIdentifier, "com.apple.Terminal")
        XCTAssertEqual(found.pid, 7)
        XCTAssertNil(AgentHostFinder.find(steps: steps, hint: hint, excluding: nil) { _ in nil }, "an app that is not running is never started")
        XCTAssertNil(AgentHostFinder.find(steps: [], hint: AgentHostHint(), excluding: nil) { _ in 1 })
    }

    func testThisAppIsNeverTheHost() {
        let own = "dev.localhostcontrolcenter.app"
        XCTAssertNil(AgentHostFinder.find(steps: [Step(pid: 5, appBundleIdentifier: own)], hint: AgentHostHint(bundleIdentifier: own), excluding: own) { _ in 5 })
    }

    func testButtonsUseTheAppsShortName() {
        XCTAssertEqual(AgentHostFinder.displayName(bundleIdentifier: "com.googlecode.iterm2", localizedName: "iTerm2"), "iTerm")
        XCTAssertEqual(AgentHostFinder.displayName(bundleIdentifier: "com.microsoft.VSCode", localizedName: "Code"), "VS Code")
        XCTAssertEqual(AgentHostFinder.displayName(bundleIdentifier: "com.todesktop.230313mzl4w4u92", localizedName: "Cursor"), "Cursor")
        XCTAssertEqual(AgentHostFinder.displayName(bundleIdentifier: "com.jetbrains.intellij", localizedName: "IntelliJ IDEA"), "IntelliJ IDEA")
        XCTAssertEqual(AgentHostFinder.displayName(bundleIdentifier: "org.example.Term", localizedName: nil), "Term")
    }

    // MARK: - The agent's tab

    func testOnlyTerminalAndITermSelectATabAndOnlyByAValidDevice() {
        XCTAssertNotNil(AgentHost(name: "iTerm", bundleIdentifier: "com.googlecode.iterm2", pid: 1, tty: "/dev/ttys009").tabScript)
        XCTAssertNotNil(AgentHost(name: "Terminal", bundleIdentifier: "com.apple.Terminal", pid: 1, tty: "/dev/ttys000").tabScript)
        XCTAssertNil(AgentHost(name: "VS Code", bundleIdentifier: "com.microsoft.VSCode", pid: 1, tty: "/dev/ttys001").tabScript, "brought forward only")
        XCTAssertNil(AgentHost(name: "iTerm", bundleIdentifier: "com.googlecode.iterm2", pid: 1, tty: nil).tabScript, "no device, no tab to find")
        for bad in ["/dev/ttys009 x", "/dev/tty", "/etc/passwd", "/dev/ttys0\"; do", "/dev/ttys/../x"] {
            XCTAssertNil(AgentHost(name: "iTerm", bundleIdentifier: "com.googlecode.iterm2", pid: 1, tty: bad).tty, bad)
        }
    }

    func testTheTabScriptsOnlyLookAndSelect() throws {
        for (app, lines) in AgentHost.tabScripts {
            let script = lines.joined(separator: "\n")
            XCTAssertTrue(script.contains("tell application id \"\(app)\""), app)
            XCTAssertTrue(script.contains("item 1 of argv"), "the device comes as an argument, never inside the script")
            for word in ["write text", "do script", "keystroke", "close", "delete", "quit", "launch", "activate"] {
                XCTAssertFalse(script.contains(word), "\(app): \(word)")
            }
        }
    }

    /// Terminal ships with every Mac and compiling a script for it does not start it.
    func testTheTerminalScriptCompiles() throws {
        let lines = try XCTUnwrap(AgentHost.tabScripts["com.apple.Terminal"])
        let directory = try TestSupport.makeShortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let output = (directory as NSString).appendingPathComponent("t.scpt")
        let result = try ProcessRunner.run(executable: "/usr/bin/osacompile",
                                           arguments: ["-o", output] + lines.flatMap { ["-e", $0] }, timeout: 20)
        XCTAssertEqual(result.status, 0, result.stderr)
    }

    func testTheTerminalOfAProcess() {
        XCTAssertNil(ProcessInfoReader.terminalPath(of: 0))
        if let path = ProcessInfoReader.terminalPath(of: getpid()) {
            XCTAssertTrue(path.hasPrefix("/dev/tty"), path)
        }
    }

    // MARK: - The toast

    private func transition(_ state: AgentState, host: AgentHost?) -> AgentTransition {
        var session = AgentSession(id: "claude:s1", agent: .claude, sessionID: "s1", cwd: "/Users/a/shop", pid: 4,
                                   state: state, since: Date(), detail: "All tests pass", lastEvent: Date(), pendingApprovals: [])
        session.host = host
        return AgentTransition(session: session, previous: .working)
    }

    func testAFinishedToastOffersShowInTheAgentsApp() throws {
        let iTerm = AgentHost(name: "iTerm", bundleIdentifier: "com.googlecode.iterm2", pid: 10, tty: "/dev/ttys009")
        let finished = try XCTUnwrap(FlashAlertFactory.agentAlert(for: transition(.finished, host: iTerm)))
        XCTAssertEqual(finished.action?.kind, .showAgent(sessionID: "claude:s1"))
        XCTAssertEqual(finished.action?.label, "Show in iTerm")
        XCTAssertEqual(finished.action?.accessibilityLabel, "Show Claude Code in iTerm")
        XCTAssertFalse(finished.action?.isStop ?? true)
        XCTAssertEqual(finished.toastText(.hide).title, "Claude Code finished", "the app's name is not a detail to hide")

        XCTAssertEqual(FlashAlertFactory.agentAlert(for: transition(.waitingForInput, host: iTerm))?.action?.label, "Show in iTerm")
        XCTAssertEqual(FlashAlertFactory.agentAlert(for: transition(.failed("Rate limited"), host: iTerm))?.action?.label, "Show in iTerm")
        XCTAssertNil(FlashAlertFactory.agentAlert(for: transition(.endedAbruptly, host: iTerm))?.action, "its tab is often what closed")
        XCTAssertNil(FlashAlertFactory.agentAlert(for: transition(.finished, host: nil))?.action, "no app known: the toast opens the panel")
    }

    // MARK: - Stale sessions

    func testANewConversationInTheSameAgentProcessEndsTheOldOne() throws {
        var sessions = AgentSessions()
        let old = AgentEvent(agent: .claude, hookEvent: "Stop", sessionID: "a", cwd: "/p", kind: .finished(nil))
        sessions.apply(old, pid: 42)
        let elsewhere = AgentEvent(agent: .claude, hookEvent: "Stop", sessionID: "b", cwd: "/q", kind: .finished(nil))
        sessions.apply(elsewhere, pid: 43)
        let codex = AgentEvent(agent: .codex, hookEvent: "Stop", sessionID: "c", cwd: "/p", kind: .finished(nil))
        sessions.apply(codex, pid: 42)

        let changes = sessions.endOthers(agent: .claude, pid: 42, except: "claude:new")
        XCTAssertEqual(changes.map(\.session.id), ["claude:a"])
        XCTAssertEqual(sessions.sessions["claude:a"]?.state, .ended)
        XCTAssertEqual(sessions.sessions["claude:b"]?.state, .finished, "another process keeps its session")
        XCTAssertEqual(sessions.sessions["codex:c"]?.state, .finished, "another agent keeps its session")
        XCTAssertEqual(AgentKind.claude.programName, "claude")
        XCTAssertEqual(AgentKind.kiro.programName, "kiro-cli")
    }

    func testClearKeepsOnlyTheSessionsNamed() {
        var sessions = AgentSessions()
        for id in ["a", "b", "c"] {
            sessions.apply(AgentEvent(agent: .claude, hookEvent: "Stop", sessionID: id, cwd: "/p", kind: .finished(nil)), pid: 7)
        }
        sessions.removeAll(except: ["claude:b"])
        XCTAssertEqual(Array(sessions.sessions.keys), ["claude:b"])
    }

    func testTheSessionKeepsItsAppAcrossEvents() throws {
        var sessions = AgentSessions()
        let host = AgentHost(name: "Terminal", bundleIdentifier: "com.apple.Terminal", pid: 3, tty: "/dev/ttys002")
        let start = AgentEvent(agent: .claude, hookEvent: "SessionStart", sessionID: "s1", cwd: "/a", kind: .sessionStarted)
        sessions.apply(start, pid: 9, host: host)
        let stop = AgentEvent(agent: .claude, hookEvent: "Stop", sessionID: "s1", cwd: "/a", kind: .finished(nil))
        let change = try XCTUnwrap(sessions.apply(stop, pid: 9))
        XCTAssertEqual(change.session.host, host, "looked up once, kept for the session")
    }
}
