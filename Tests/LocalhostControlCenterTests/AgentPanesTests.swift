import Foundation
import LCCCore
import XCTest
@testable import LocalhostControlCenter

/// Going to an agent's tmux pane, on a tmux server of the test's own (never the user's).
final class AgentPanesTests: XCTestCase {
    func testItGoesToThePaneOfItsOwnServer() throws {
        guard let tmux = AgentPanes.tmuxPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { throw XCTSkip("tmux is not installed") }
        let socket = try TestSupportPaths.shortTemporaryFolder() + "/s"
        defer { _ = AgentPanes.run(tmux, ["-S", socket, "kill-server"]); try? FileManager.default.removeItem(atPath: (socket as NSString).deletingLastPathComponent) }
        let tmuxEnv = ["-S", socket, "-f", "/dev/null"]
        XCTAssertNotNil(AgentPanes.run(tmux, tmuxEnv + ["new-session", "-d", "-s", "work", "-x", "80", "-y", "20"]))
        let agent = try XCTUnwrap(AgentPanes.run(tmux, tmuxEnv + ["new-window", "-d", "-P", "-F", "#{pane_id}", "-t", "work"])?.trimmingCharacters(in: .whitespacesAndNewlines))
        let active = { AgentPanes.run(tmux, ["-S", socket, "display-message", "-p", "-t", "work", "#{pane_id}"])?.trimmingCharacters(in: .whitespacesAndNewlines) }
        XCTAssertNotEqual(active(), agent)

        XCTAssertTrue(AgentPanes.isOwnSocket(socket))
        XCTAssertNil(AgentPanes.select(.tmux(socket: socket, pane: agent)), "no terminal shows the session")
        XCTAssertEqual(active(), agent)

        XCTAssertNil(AgentPanes.select(.tmux(socket: socket, pane: "%999")), "a pane that is gone")
        XCTAssertEqual(active(), agent)
        XCTAssertFalse(AgentPanes.isOwnSocket("/etc/hosts"), "only a socket")
        XCTAssertFalse(AgentPanes.isOwnSocket(socket + "-missing"))
    }
}

private enum TestSupportPaths {
    /// tmux sockets have the same short path limit as any Unix socket.
    static func shortTemporaryFolder() throws -> String {
        for base in [NSTemporaryDirectory(), "/tmp/"] {
            let path = (base as NSString).appendingPathComponent("lcc-\(UUID().uuidString.prefix(8))")
            guard path.utf8.count + 3 < 104 else { continue }
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return path
        }
        throw XCTSkip("no short temporary folder")
    }
}
