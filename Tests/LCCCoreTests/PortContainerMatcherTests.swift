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
}
