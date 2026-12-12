import XCTest
@testable import LCCCore

final class LeftRunningTests: XCTestCase {
    private let started = Date(timeIntervalSince1970: 1_750_000_000)

    private struct Proc {
        var ppid: Int32
        var tty = false
        var name: String
        var cwd: String?
    }

    private func server(_ port: ListeningPort, _ procs: [Int32: Proc], killable: Bool = true) -> LeftRunningServer? {
        LeftRunning.server(
            for: port, isKillable: killable,
            info: { pid in procs[pid].map { ProcessBSDInfo(ppid: $0.ppid, uid: 501, startedAt: self.started, hasTerminal: $0.tty, name: $0.name) } },
            cwd: { procs[$0]?.cwd },
            ownUID: 501
        )
    }

    private let next = ListeningPort(pid: 4121, processName: "node", port: 3000, addresses: ["*"],
                                     commandLine: "/opt/homebrew/bin/node /Users/me/web/node_modules/.bin/next dev")

    /// `nohup npm run dev &`, then the tab closed: npm is reparented to launchd and
    /// nothing in the chain has a terminal.
    func testServerWhoseTerminalWentAway() throws {
        let found = try XCTUnwrap(server(next, [
            4121: Proc(ppid: 4100, name: "node", cwd: "/Users/me/web"),
            4100: Proc(ppid: 1, name: "npm", cwd: "/Users/me/web")
        ]))
        XCTAssertEqual(found.projectName, "web")
        XCTAssertEqual(found.shortCommand, "next dev")
        XCTAssertEqual(found.keepKey, "4121:1750000000")
        // The server itself reparented.
        XCTAssertNotNil(server(next, [4121: Proc(ppid: 1, name: "node", cwd: "/Users/me/web")]))
    }

    func testAServerInAnOpenTerminalIsNotListed() {
        XCTAssertNil(server(next, [4121: Proc(ppid: 4100, tty: true, name: "node", cwd: "/Users/me/web"), 4100: Proc(ppid: 1, name: "npm", cwd: "/Users/me/web")]))
        XCTAssertNil(server(next, [
            4121: Proc(ppid: 4100, name: "node", cwd: "/Users/me/web"),
            4100: Proc(ppid: 900, tty: true, name: "zsh", cwd: "/Users/me/web"),
            900: Proc(ppid: 1, name: "iTerm2", cwd: "/")
        ]), "a parent shell still has the terminal")
    }

    func testServicesAppsAndEditorsAreNotListed() {
        // Started by launchd (brew services): it works in /.
        XCTAssertNil(server(next, [4121: Proc(ppid: 1, name: "node", cwd: "/")]))
        // A language server under an editor: the chain starts with the app.
        XCTAssertNil(server(next, [
            4121: Proc(ppid: 800, name: "node", cwd: "/Users/me/web"),
            800: Proc(ppid: 1, name: "Code Helper (Plugin)", cwd: "/")
        ]))
        // Not a dev runtime (Postgres.app, a Homebrew database).
        let postgres = ListeningPort(pid: 300, processName: "postgres", port: 5432, addresses: ["127.0.0.1"],
                                     commandLine: "/Applications/Postgres.app/Contents/Versions/16/bin/postgres -D /x")
        XCTAssertNil(server(postgres, [300: Proc(ppid: 1, name: "postgres", cwd: "/Users/me/data")]))
        // Container forwarders and system services are never killable here.
        XCTAssertNil(server(next, [4121: Proc(ppid: 1, name: "node", cwd: "/Users/me/web")], killable: false))
        // A parent that cannot be read (another user's) or a chain that never ends.
        XCTAssertNil(server(next, [4121: Proc(ppid: 4100, name: "node", cwd: "/Users/me/web")]))
        var loop: [Int32: Proc] = [4121: Proc(ppid: 2, name: "node", cwd: "/Users/me/web")]
        for pid in Int32(2)...Int32(20) { loop[pid] = Proc(ppid: pid + 1, name: "sh", cwd: "/x") }
        XCTAssertNil(server(next, loop))
    }

    func testOtherRuntimes() {
        let python = ListeningPort(pid: 50, processName: "Python", port: 8000, addresses: ["*"],
                                   commandLine: "/opt/homebrew/Cellar/python@3.12/3.12.4/Frameworks/Python.framework/Versions/3.12/Resources/Python.app/Contents/MacOS/Python -m http.server 8000")
        XCTAssertEqual(server(python, [50: Proc(ppid: 1, name: "Python", cwd: "/Users/me/site")])?.shortCommand, "python -m http.server")
        let goRun = ListeningPort(pid: 60, processName: "api", port: 8080, addresses: ["*"],
                                  commandLine: "/var/folders/x/T/go-build1234/b001/exe/api --port 8080")
        XCTAssertNotNil(server(goRun, [60: Proc(ppid: 59, name: "api", cwd: "/Users/me/api"), 59: Proc(ppid: 1, name: "go", cwd: "/Users/me/api")]))
        let claude = ListeningPort(pid: 70, processName: "2.1.341", port: 49657, addresses: ["127.0.0.1"], commandLine: "claude")
        XCTAssertNil(server(claude, [70: Proc(ppid: 1, name: "2.1.341", cwd: "/Users/me/web")]), "not a dev runtime")
    }

    func testShortCommand() {
        XCTAssertEqual(LeftRunning.shortCommand("node server.js"), "node server.js")
        XCTAssertEqual(LeftRunning.shortCommand("/usr/local/bin/node /Users/me/api/dist/main.js --watch extra"), "node main.js --watch")
        XCTAssertEqual(LeftRunning.shortCommand("next-server (v14.2.3)"), "next-server (v14.2.3)")
        XCTAssertEqual(LeftRunning.shortCommand("/opt/homebrew/bin/bun run --hot src/index.ts"), "bun run --hot")
    }
}
