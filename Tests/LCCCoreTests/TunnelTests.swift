import XCTest
@testable import LCCCore

final class TunnelTests: XCTestCase {
    func testKubectlPortForward() throws {
        let tunnel = try XCTUnwrap(TunnelDetector.classify(commandLine: "/opt/homebrew/bin/kubectl -n payments --context prod port-forward svc/api 8080:80 --address 127.0.0.1"))
        XCTAssertEqual(tunnel.kind, .kubectlPortForward)
        XCTAssertEqual(tunnel.target, "svc/api")
        XCTAssertEqual(tunnel.namespace, "payments")
        XCTAssertEqual(tunnel.context, "prod")

        let short = try XCTUnwrap(TunnelDetector.classify(commandLine: "kubectl port-forward --namespace=web pod/web-0 3000"))
        XCTAssertEqual(short.target, "pod/web-0")
        XCTAssertEqual(short.namespace, "web")
    }

    func testSSHLocalForward() throws {
        let plain = try XCTUnwrap(TunnelDetector.classify(commandLine: "ssh -N -L 5432:db.internal:5432 bastion"))
        XCTAssertEqual(plain.kind, .ssh)
        XCTAssertEqual(plain.target, "bastion")

        let bundled = try XCTUnwrap(TunnelDetector.classify(commandLine: "/usr/bin/ssh -fNL8080:localhost:80 -i /k/id me@host"))
        XCTAssertEqual(bundled.target, "me@host")
    }

    func testNotTunnels() {
        XCTAssertNil(TunnelDetector.classify(commandLine: "ssh bastion"))
        XCTAssertNil(TunnelDetector.classify(commandLine: "kubectl get pods"))
        XCTAssertNil(TunnelDetector.classify(commandLine: "node server.js"))
        XCTAssertNil(TunnelDetector.classify(commandLine: "ssh -F /Users/me/.lima/colima/ssh.config -L 8080:localhost:8080 lima-colima"))
    }

    func testGroupsListenersByProcess() {
        let ports = [
            ListeningPort(pid: 10, processName: "kubectl", port: 8443, addresses: ["127.0.0.1"], commandLine: "kubectl port-forward svc/api 8080:80 8443:443"),
            ListeningPort(pid: 10, processName: "kubectl", port: 8080, addresses: ["127.0.0.1"], commandLine: "kubectl port-forward svc/api 8080:80 8443:443"),
            ListeningPort(pid: 11, processName: "node", port: 3000, addresses: ["*"], commandLine: "node app.js")
        ]
        let tunnels = TunnelDetector.tunnels(in: ports)
        XCTAssertEqual(tunnels.count, 1)
        XCTAssertEqual(tunnels.first?.ports, [8080, 8443])
        XCTAssertEqual(tunnels.first?.portsLabel, ":8080 :8443")
    }
}
