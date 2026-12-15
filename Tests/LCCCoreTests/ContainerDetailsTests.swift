import XCTest
@testable import LCCCore

final class ContainerDetailsTests: XCTestCase {
    private func date(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)!
    }

    // MARK: - Inspect

    func testARunningContainersDetails() throws {
        let json = """
        {"Id":"4f1c2b3a9d8e","Name":"/shop-db-1","Created":"2026-12-10T08:00:00.123456789Z",
         "Path":"docker-entrypoint.sh","Args":["postgres","-c","max_connections=200"],
         "State":{"Status":"running","Running":true,"StartedAt":"2026-12-14T09:30:15.987654321Z",
                  "FinishedAt":"2026-12-13T22:00:00.5Z","ExitCode":0,"OOMKilled":false,
                  "Health":{"Status":"healthy","FailingStreak":0}},
         "RestartCount":2,"Config":{"Image":"postgres:16"},
         "HostConfig":{"RestartPolicy":{"Name":"unless-stopped","MaximumRetryCount":0}}}
        """
        let details = try ContainerDetails.decode(Data(json.utf8))

        XCTAssertEqual(details.name, "shop-db-1")
        XCTAssertEqual(details.image, "postgres:16")
        XCTAssertEqual(details.command, "docker-entrypoint.sh postgres -c max_connections=200")
        XCTAssertEqual(details.created, date("2026-12-10T08:00:00Z"))
        XCTAssertEqual(details.startedAt, date("2026-12-14T09:30:15Z"))
        XCTAssertNil(details.finishedAt, "the last stop before a restart does not count while it runs")
        XCTAssertEqual(details.state, "running")
        XCTAssertEqual(details.health, "healthy")
        XCTAssertEqual(details.restartCount, 2)
        XCTAssertEqual(details.restartPolicy, "unless-stopped")
    }

    func testAStoppedContainerAndOneThatNeverStarted() throws {
        let exited = try ContainerDetails.decode(Data("""
        {"Id":"a1","Name":"/worker","State":{"Status":"exited","Running":false,"StartedAt":"2026-12-14T09:00:00Z",
         "FinishedAt":"2026-12-14T09:05:00Z","ExitCode":137,"OOMKilled":true},"Config":{"Image":"worker"},
         "HostConfig":{"RestartPolicy":{"Name":""}}}
        """.utf8))
        XCTAssertEqual(exited.finishedAt, date("2026-12-14T09:05:00Z"))
        XCTAssertEqual(exited.exitCode, 137)
        XCTAssertTrue(exited.oomKilled)
        XCTAssertNil(exited.restartPolicy, "an empty policy name means none")
        XCTAssertNil(exited.health)

        let created = try ContainerDetails.decode(Data("""
        {"Id":"b2","Name":"/new","State":{"Status":"created","Running":false,
         "StartedAt":"0001-01-01T00:00:00Z","FinishedAt":"0001-01-01T00:00:00Z"}}
        """.utf8))
        XCTAssertNil(created.startedAt)
        XCTAssertNil(created.finishedAt)
        XCTAssertNil(created.command)
    }

    func testDockerDates() {
        XCTAssertEqual(DockerDate.parse("2026-12-14T10:00:00.123456789Z"), date("2026-12-14T10:00:00Z"))
        XCTAssertEqual(DockerDate.parse("2026-12-14T15:30:00.5+05:30"), date("2026-12-14T10:00:00Z"))
        XCTAssertEqual(DockerDate.parse("2026-12-14T10:00:00Z"), date("2026-12-14T10:00:00Z"))
        XCTAssertNil(DockerDate.parse("0001-01-01T00:00:00Z"))
        XCTAssertNil(DockerDate.parse(""))
        XCTAssertNil(DockerDate.parse("yesterday"))
        XCTAssertNil(DockerDate.parse(nil))
    }

    // MARK: - Stats

    private func sample(_ json: String) throws -> DockerStatsSample {
        try JSONDecoder().decode(DockerStatsSample.self, from: Data(json.utf8))
    }

    func testNetworkDiskAndProcessFiguresLikeDockerStats() throws {
        let stats = try sample("""
        {"networks":{"eth0":{"rx_bytes":1000,"tx_bytes":200},"eth1":{"rx_bytes":24,"tx_bytes":6}},
         "blkio_stats":{"io_service_bytes_recursive":[
            {"major":8,"minor":0,"op":"read","value":4096},{"major":8,"minor":0,"op":"write","value":8192},
            {"major":8,"minor":16,"op":"read","value":4}]},
         "pids_stats":{"current":12}}
        """)
        let network = try XCTUnwrap(ContainerStats.networkBytes(stats))
        XCTAssertEqual(network.received, 1024)
        XCTAssertEqual(network.sent, 206)
        let disk = try XCTUnwrap(ContainerStats.blockBytes(stats))
        XCTAssertEqual(disk.read, 4100)
        XCTAssertEqual(disk.written, 8192)
        XCTAssertEqual(ContainerStats.processCount(stats), 12)
    }

    func testCgroupV1DiskOperationsAndMissingFigures() throws {
        let v1 = try sample("""
        {"blkio_stats":{"io_service_bytes_recursive":[{"op":"Read","value":10},{"op":"Write","value":20},{"op":"Total","value":30}]}}
        """)
        let disk = try XCTUnwrap(ContainerStats.blockBytes(v1))
        XCTAssertEqual(disk.read, 10)
        XCTAssertEqual(disk.written, 20)

        let none = try sample(#"{"blkio_stats":{"io_service_bytes_recursive":null},"networks":{}}"#)
        XCTAssertNil(ContainerStats.blockBytes(none))
        XCTAssertNil(ContainerStats.networkBytes(none), "no interfaces (network mode none)")
        XCTAssertNil(ContainerStats.processCount(none))
    }

    // MARK: - The app behind the socket

    func testTheAppBehindEachSocket() {
        XCTAssertEqual(DockerApp.behind(source: .dockerDesktop, path: "/Users/a/.docker/run/docker.sock"), .dockerDesktop)
        XCTAssertEqual(DockerApp.behind(source: .orbStack, path: "/Users/a/.orbstack/run/docker.sock"), .orbStack)
        XCTAssertEqual(DockerApp.behind(source: .rancherDesktop, path: "/Users/a/.rd/docker.sock"), .rancherDesktop)
        XCTAssertNil(DockerApp.behind(source: .colima, path: "/Users/a/.colima/default/docker.sock"), "Colima has no app")

        // /var/run/docker.sock leads to whichever runtime installed it.
        XCTAssertEqual(DockerApp.behind(source: .system, path: "/var/run/docker.sock", resolvedPath: "/Users/a/.orbstack/run/docker.sock"), .orbStack)
        XCTAssertEqual(DockerApp.behind(source: .system, path: "/var/run/docker.sock", resolvedPath: "/Users/a/.docker/run/docker.sock"), .dockerDesktop)
        XCTAssertNil(DockerApp.behind(source: .system, path: "/var/run/docker.sock", resolvedPath: "/Users/a/.colima/default/docker.sock"))
        XCTAssertNil(DockerApp.behind(source: .dockerHost, path: "/tmp/custom.sock"))
    }

    /// Docker.app runs in the background; its Dashboard is the app inside it.
    func testDockerDesktopsWindowIsItsInnerApp() {
        XCTAssertEqual(DockerApp.dockerDesktop.windowBundleIdentifier, "com.electron.dockerdesktop")
        XCTAssertNil(DockerApp.orbStack.windowBundleIdentifier, "OrbStack's window is its own")
        XCTAssertNil(DockerApp.rancherDesktop.windowBundleIdentifier)
    }
}
