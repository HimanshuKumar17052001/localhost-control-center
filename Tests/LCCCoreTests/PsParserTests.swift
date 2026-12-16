import XCTest
@testable import LCCCore

final class PsParserTests: XCTestCase {
    func testParsesUsersAndFullCommandLines() {
        let output = """
          812   501 me               node /Users/me/app/node_modules/.bin/vite --port 3000
         4521     0 root             nginx: master process /opt/homebrew/opt/nginx/bin/nginx -g daemon off;
        12345   501 me               /Applications/OrbStack.app/Contents/MacOS/OrbStack Helper vmgr

        """
        let result = PortScanner.parseProcesses(output)
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result[812], .init(uid: 501, user: "me", command: "node /Users/me/app/node_modules/.bin/vite --port 3000"))
        XCTAssertEqual(result[4521], .init(uid: 0, user: "root", command: "nginx: master process /opt/homebrew/opt/nginx/bin/nginx -g daemon off;"))
        XCTAssertEqual(result[12345]?.command, "/Applications/OrbStack.app/Contents/MacOS/OrbStack Helper vmgr")
        XCTAssertEqual(PortScanner.parseProcesses("99999\nabc 0 root def\n   \t\n77\t501 me\tpython3 -m http.server\n"),
                       [77: .init(uid: 501, user: "me", command: "python3 -m http.server")], "malformed lines are skipped")
        XCTAssertEqual(PortScanner.parseProcesses(""), [:])
    }

    /// macOS 26 names the process ("process:pid"); earlier ones have a pid column.
    func testListenersOfEveryUserFromNetstat() {
        let new = """
        Active Internet connections (including servers)
        Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)          rxbytes      txbytes  rhiwat  shiwat          process:pid    state  options           gencnt    flags   flags1 usecnt rtncnt fltrs
        tcp4       0      0  192.168.5.120.64995    34.160.81.0.443        ESTABLISHED        11848         3267  131072  131600       Wispr Flow:44692  00102 00020000 0000000000593130 00180081 0c080800      2      0 000000
        tcp4       0      0  127.0.0.1.8443         *.*                    LISTEN                 0            0  131072  131072       My Server 2:4521  00100 00000006 00000000005928e1 00000000 00000800      1      0 000000
        tcp6       0      0  ::1.631                *.*                    LISTEN                 0            0  131072  131072              cupsd:88   00100 00000006 000000000058a9a2 00000001 00000800      1      0 000000
        tcp46      0      0  *.80                   *.*                    LISTEN                 0            0  131072  131072              nginx:812  00100 00000006 00000000000006cf 00000000 00080800      1      0 000000
        """
        let expected: [NetstatParser.Listener] = [
            .init(pid: 4521, port: 8443, address: "127.0.0.1"), .init(pid: 88, port: 631, address: "[::1]"), .init(pid: 812, port: 80, address: "*"),
        ]
        XCTAssertEqual(NetstatParser.parse(new), expected)
        let old = """
        Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)      rhiwat shiwat    pid   epid state options           gencnt    flags   flags1 usscnt rtncnt fltrs
        tcp4       0      0  *.80                   *.*                    LISTEN       131072 131072    812      0 00180 00000006 00000000000006cf 00000000 00000900      1      0 000001
        """
        XCTAssertEqual(NetstatParser.parse(old), [.init(pid: 812, port: 80, address: "*")])
        XCTAssertEqual(NetstatParser.parse("netstat: something else entirely"), [])
    }

    func testAServerStartedWithSudoIsListedButNotStoppable() throws {
        let own = [ListeningPort(pid: 10, processName: "node", user: "me", port: 3000, addresses: ["*"])]
        let all: [NetstatParser.Listener] = [
            .init(pid: 10, port: 3000, address: "*"), .init(pid: 812, port: 80, address: "*"), .init(pid: 812, port: 80, address: "[::]"),
            .init(pid: 495, port: 55281, address: "*"), .init(pid: 77, port: 4000, address: "*"),
        ]
        let ports = PortScanner.merge(own: own, all: all, processes: [
            10: .init(uid: 501, user: "me", command: "node server.js"), 812: .init(uid: 0, user: "root", command: "nginx: master process /opt/homebrew/bin/nginx -g x"),
            495: .init(uid: 24, user: "_networkd", command: "/usr/libexec/symptomsd"), 77: .init(uid: 501, user: "me", command: "python3"),
        ], uid: 501)
        XCTAssertEqual(ports.map(\.port), [80, 3000, 55281], "one of mine that lsof missed waits for the next scan")
        let nginx = try XCTUnwrap(ports.first)
        XCTAssertEqual(nginx.addresses, ["*", "[::]"])
        XCTAssertEqual(nginx.displayName, "nginx")
        XCTAssertEqual(PortContainerMatcher.action(for: nginx, containers: []), .otherUser("root"))
        XCTAssertEqual(PortContainerMatcher.action(for: ports[1], containers: []), .kill)
        guard case .systemService = PortContainerMatcher.action(for: ports[2], containers: []) else { return XCTFail("macOS's own") }
    }

    func testLsofArgumentsSelectListeningTCPInFieldMode() {
        XCTAssertEqual(PortScanner.lsofPath, "/usr/sbin/lsof")
        XCTAssertTrue(PortScanner.lsofArguments.contains("-sTCP:LISTEN"))
        XCTAssertTrue(PortScanner.lsofArguments.contains("-FpcLn"))
        XCTAssertTrue(PortScanner.lsofArguments.contains("-nP"))
    }

    func testLsofDiagnosticWithoutRowsCannotConfirmAFreePort() throws {
        let empty = ProcessRunner.Output(status: 1, stdout: "", stderr: "")
        XCTAssertEqual(try PortScanner.listeners(from: empty), [])
        let failed = ProcessRunner.Output(status: 1, stdout: "", stderr: "could not inspect process table")
        XCTAssertThrowsError(try PortScanner.listeners(from: failed))
        let partial = ProcessRunner.Output(status: 1, stdout: "p42\ncnode\nn127.0.0.1:3000\n", stderr: "partial output")
        XCTAssertEqual(try PortScanner.listeners(from: partial).map(\.port), [3000])
    }

    /// lsof returns nothing inside some sandboxes; the scan must still succeed or fail with a typed error.
    func testScanDoesNotCrashWhenLsofIsRestricted() {
        do {
            let ports = try PortScanner(timeout: 5).scan()
            XCTAssertEqual(ports, ports.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) })
        } catch let error as PortScanError {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }
}
