import XCTest
@testable import LCCCore

final class PortListingTests: XCTestCase {
    private func port(_ number: UInt16, _ name: String, _ command: String?, pid: Int32 = 1, addresses: [String] = ["127.0.0.1"]) -> ListeningPort {
        ListeningPort(pid: pid, processName: name, port: number, addresses: addresses, commandLine: command)
    }

    func testDisplayNameIsTheProgramNotTheVersion() {
        let claude = port(49657, "2.1.341", "claude --chrome")
        XCTAssertEqual(claude.displayName, "claude")
        XCTAssertEqual(claude.processNameDetail, "2.1.341")
        XCTAssertEqual(claude.arguments, "--chrome")
        let raycast = port(7265, "Raycast", "/Applications/Raycast.app/Contents/MacOS/Raycast")
        XCTAssertEqual(raycast.displayName, "Raycast")
        XCTAssertNil(raycast.processNameDetail)
        XCTAssertNil(raycast.arguments)
        XCTAssertEqual(port(80, "nginx", nil).displayName, "nginx")
    }

    func testAnAppWhosePathHasSpacesIsNamedInFull() {
        let wispr = port(61732, "Wispr\\x20Flow", "/Applications/Wispr Flow.app/Contents/MacOS/Wispr Flow")
        XCTAssertEqual(wispr.displayName, "Wispr Flow")
        XCTAssertNil(wispr.arguments)
        XCTAssertNil(wispr.rowDetail)
        let helper = port(9222, "Google", "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper --type=utility --lang=en")
        XCTAssertEqual(helper.displayName, "Google Chrome Helper")
        XCTAssertEqual(helper.arguments, "--type=utility --lang=en")
        XCTAssertEqual(helper.rowDetail, "--type=utility --lang=en")
    }

    func testTheDetailLineIsTheArgumentsNotThePath() {
        XCTAssertEqual(port(3000, "tsh", "/opt/homebrew/bin/tsh proxy kube --port 3000").rowDetail, "proxy kube --port 3000")
        XCTAssertEqual(port(49657, "2.1.341", "claude --chrome").rowDetail, "2.1.341 --chrome")
        XCTAssertNil(port(7265, "Raycast", "/Applications/Raycast.app/Contents/MacOS/Raycast").rowDetail)
        XCTAssertNil(port(6379, "redis-server", "/opt/homebrew/bin/redis-server").rowDetail)
        XCTAssertNil(port(80, "nginx", nil).rowDetail)
        // An app path in the arguments does not make the program an app.
        let node = port(8080, "node", "node server.js --root /Applications/X.app/Contents/Resources")
        XCTAssertEqual(node.displayName, "node")
        XCTAssertEqual(node.rowDetail, "server.js --root /Applications/X.app/Contents/Resources")
    }

    func testReadableTerminalNames() {
        XCTAssertEqual(TerminalName.display("Apple_Terminal"), "Terminal")
        XCTAssertEqual(TerminalName.display("iTerm.app"), "iTerm")
        XCTAssertEqual(TerminalName.display("vscode"), "VS Code")
        XCTAssertEqual(TerminalName.display("WarpTerminal"), "Warp")
        XCTAssertEqual(TerminalName.display("ghostty"), "Ghostty")
        XCTAssertEqual(TerminalName.display("Some_New.app"), "Some New")
        XCTAssertNil(TerminalName.display(""))
        XCTAssertNil(TerminalName.display(nil))
    }

    func testLowAndReachablePortsSortFirst() {
        let ports = [
            port(61815, "2.1.346", "claude", pid: 9),
            port(5476, "python3.12", "/usr/bin/python3.12 -m http.server 5476"),
            port(8080, "node", "node app.js", addresses: ["*"]),
            port(50000, "x", "x", addresses: ["*"])
        ]
        XCTAssertEqual(PortListing.sorted(ports).map(\.port), [8080, 5476, 50000, 61815])
        XCTAssertTrue(ports[0].isEphemeral)
        XCTAssertTrue(ports[1].isLoopbackOnly)
        XCTAssertFalse(ports[2].isLoopbackOnly)
        XCTAssertTrue(port(1, "a", nil, addresses: ["[::1]", "127.0.0.1"]).isLoopbackOnly)
    }

    func testRepeatsOfOneProgramBecomeAGroup() {
        var ports = (0..<11).map { i in port(49657 + UInt16(i) * 10, i < 3 ? "2.1.341" : "2.1.345", "claude", pid: Int32(100 + i)) }
        ports.append(port(5476, "python3.12", "/usr/bin/python3.12 -m http.server 5476"))
        ports.append(port(7265, "Raycast", "/Applications/Raycast.app/Contents/MacOS/Raycast"))
        let items = PortListing.items(ports)
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items[0], .single(ports[11]))
        XCTAssertEqual(items[1], .single(ports[12]))
        guard case .group(let name, let members) = items[2] else { return XCTFail("expected a group") }
        XCTAssertEqual(name, "claude")
        XCTAssertEqual(members.count, 11)
        XCTAssertEqual(members.map(\.port), members.map(\.port).sorted())
        XCTAssertEqual(items[2].id, "group:claude")
    }
}
