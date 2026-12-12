import XCTest
@testable import LCCCore

final class PortContainerMatcherTests: XCTestCase {
    private let dbID = String(repeating: "d", count: 64)
    private let oldID = String(repeating: "e", count: 64)

    private var containers: [DockerContainer] {
        [
            DockerContainer(
                id: dbID,
                names: ["/shop-db-1"],
                image: "postgres:16",
                state: .running,
                status: "Up 2 hours (healthy)",
                ports: [
                    DockerPort(ip: "0.0.0.0", privatePort: 5432, publicPort: 5432),
                    DockerPort(ip: "::", privatePort: 5432, publicPort: 5432)
                ]
            ),
            DockerContainer(
                id: oldID,
                names: ["/old-web"],
                image: "nginx",
                state: .exited,
                status: "Exited (0) 3 days ago",
                ports: [DockerPort(privatePort: 80, publicPort: 8080)]
            )
        ]
    }

    func testPublishedPortOfRunningContainerOffersStopContainer() {
        let port = ListeningPort(pid: 812, processName: "com.docker.backend", port: 5432, addresses: ["*"])
        XCTAssertEqual(
            PortContainerMatcher.action(for: port, containers: containers, ownPID: 999),
            .stopContainer(id: dbID, name: "shop-db-1")
        )
        XCTAssertEqual(PortContainerMatcher.container(publishing: 5432, in: containers)?.id, dbID)
    }

    func testExitedContainersDoNotMatch() {
        XCTAssertNil(PortContainerMatcher.container(publishing: 8080, in: containers))
        let port = ListeningPort(pid: 4242, processName: "node", port: 8080, addresses: ["127.0.0.1"])
        XCTAssertEqual(PortContainerMatcher.action(for: port, containers: containers, ownPID: 999), .kill)
    }

    func testRuntimeForwarderWithoutContainerIsManaged() {
        let port = ListeningPort(pid: 812, processName: "com.docker.backend", port: 6443, addresses: ["127.0.0.1"])
        XCTAssertEqual(PortContainerMatcher.action(for: port, containers: containers, ownPID: 999), .managedByContainerRuntime)

        let orb = ListeningPort(
            pid: 900,
            processName: "OrbStack Helper",
            port: 3000,
            addresses: ["*"],
            commandLine: "/Applications/OrbStack.app/Contents/Frameworks/OrbStack Helper.app/Contents/MacOS/OrbStack Helper"
        )
        XCTAssertEqual(PortContainerMatcher.action(for: orb, containers: [], ownPID: 999), .managedByContainerRuntime)
    }

    func testLaunchdKernelAndOwnProcessAreProtected() {
        let launchd = ListeningPort(pid: 1, processName: "launchd", port: 22, addresses: ["*"])
        let kernel = ListeningPort(pid: 0, processName: "kernel_task", port: 1, addresses: ["*"])
        let ourselves = ListeningPort(pid: 999, processName: "LocalhostControlCenter", port: 7777, addresses: ["127.0.0.1"])
        XCTAssertEqual(PortContainerMatcher.action(for: launchd, containers: containers, ownPID: 999), .protected)
        XCTAssertEqual(PortContainerMatcher.action(for: kernel, containers: containers, ownPID: 999), .protected)
        XCTAssertEqual(PortContainerMatcher.action(for: ourselves, containers: containers, ownPID: 999), .protected)
    }

    func testDefaultOwnPIDIsThisProcess() {
        let ourselves = ListeningPort(pid: getpid(), processName: "xctest", port: 7777, addresses: ["127.0.0.1"])
        XCTAssertEqual(PortContainerMatcher.action(for: ourselves, containers: []), .protected)
    }

    func testOrdinaryProcessIsKillable() {
        let port = ListeningPort(pid: 4242, processName: "node", port: 3000, addresses: ["*"], commandLine: "node server.js")
        XCTAssertEqual(PortContainerMatcher.action(for: port, containers: containers, ownPID: 999), .kill)
    }

    /// Homebrew Postgres on 127.0.0.1:5432 next to a compose db forwarded on *:5432:
    /// lsof reports two :5432 rows. Only the forwarder row stands in for the container.
    func testNativeProcessSharingAContainerPortKeepsKill() {
        let native = ListeningPort(
            pid: 640,
            processName: "postgres",
            port: 5432,
            addresses: ["127.0.0.1", "[::1]"],
            commandLine: "/opt/homebrew/opt/postgresql@16/bin/postgres -D /opt/homebrew/var/postgresql@16"
        )
        let forwarder = ListeningPort(
            pid: 812,
            processName: "com.docker.backend",
            port: 5432,
            addresses: ["*"],
            commandLine: "/Applications/Docker.app/Contents/MacOS/com.docker.backend services"
        )
        XCTAssertEqual(PortContainerMatcher.action(for: native, containers: containers, ownPID: 999), .kill)
        XCTAssertEqual(
            PortContainerMatcher.action(for: forwarder, containers: containers, ownPID: 999),
            .stopContainer(id: dbID, name: "shop-db-1")
        )
    }

    func testUDPPublishDoesNotMatchTCPListener() {
        let statsd = DockerContainer(
            id: String(repeating: "f", count: 64),
            names: ["/statsd"],
            image: "statsd",
            state: .running,
            status: "Up 1 hour",
            ports: [DockerPort(ip: "0.0.0.0", privatePort: 8125, publicPort: 8125, type: "udp")]
        )
        XCTAssertNil(PortContainerMatcher.container(publishing: 8125, in: [statsd]))
        let forwarder = ListeningPort(pid: 812, processName: "com.docker.backend", port: 8125, addresses: ["*"])
        XCTAssertEqual(PortContainerMatcher.action(for: forwarder, containers: [statsd], ownPID: 999), .managedByContainerRuntime)
    }

    func testAirPlayReceiverIsASystemServiceWithHint() {
        let commandLine = "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter"
        for number: UInt16 in [5000, 7000] {
            let port = ListeningPort(pid: 571, processName: "ControlCenter", port: number, addresses: ["*"], commandLine: commandLine)
            guard case .systemService(let label, let hint) = PortContainerMatcher.action(for: port, containers: [], ownPID: 999) else {
                return XCTFail("ControlCenter on :\(number) must not be killable")
            }
            XCTAssertEqual(label, "AirPlay Receiver")
            XCTAssertTrue(hint.contains("AirDrop & Handoff"), hint)
        }

        let other = ListeningPort(pid: 571, processName: "ControlCenter", port: 49152, addresses: ["*"], commandLine: commandLine)
        guard case .systemService(let label, _) = PortContainerMatcher.action(for: other, containers: [], ownPID: 999) else {
            return XCTFail("ControlCenter is a system service on any port")
        }
        XCTAssertEqual(label, "System")
    }

    func testSystemServiceWinsOverPortNumberMatch() {
        // AirPlay Receiver on *:5000 while a container publishes 127.0.0.1:5000.
        let web = DockerContainer(
            id: String(repeating: "9", count: 64),
            names: ["/flask"],
            image: "python",
            state: .running,
            status: "Up 1 minute",
            ports: [DockerPort(ip: "127.0.0.1", privatePort: 5000, publicPort: 5000)]
        )
        let airplay = ListeningPort(
            pid: 571,
            processName: "ControlCenter",
            port: 5000,
            addresses: ["*"],
            commandLine: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter"
        )
        guard case .systemService = PortContainerMatcher.action(for: airplay, containers: [web], ownPID: 999) else {
            return XCTFail("ControlCenter must not be offered Stop Container")
        }
    }

    func testAmbiguousForwarderDefaultsToStoppingTheContainer() {
        let web = DockerContainer(
            id: String(repeating: "c", count: 64), names: ["/web"], image: "nginx", state: .running, status: "Up",
            ports: [DockerPort(privatePort: 80, publicPort: 8080, type: "tcp")]
        )
        // Older Colima/Lima forward with ssh.
        let limaSSH = ListeningPort(pid: 50, processName: "ssh", port: 8080, addresses: ["127.0.0.1"], commandLine: "ssh -F /Users/me/.lima/colima/ssh.config -L 8080:localhost:8080 lima-colima")
        XCTAssertEqual(PortContainerMatcher.action(for: limaSSH, containers: [web], ownPID: 1), .stopContainer(id: web.id, name: "web"))
        // No command line at all: cannot tell, so the safe action wins.
        let unknown = ListeningPort(pid: 51, processName: "ssh", port: 8080, addresses: ["*"], commandLine: nil)
        XCTAssertEqual(PortContainerMatcher.action(for: unknown, containers: [web], ownPID: 1), .stopContainer(id: web.id, name: "web"))
        // Without a container on the port, ssh keeps Kill.
        XCTAssertEqual(PortContainerMatcher.action(for: unknown, containers: [], ownPID: 1), .kill)
        // A known native process keeps Kill even when a container shares the port number.
        let node = ListeningPort(pid: 52, processName: "node", port: 8080, addresses: ["127.0.0.1"], commandLine: "node app.js")
        XCTAssertEqual(PortContainerMatcher.action(for: node, containers: [web], ownPID: 1), .kill)
    }
}
