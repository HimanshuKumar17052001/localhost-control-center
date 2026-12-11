import XCTest
@testable import LCCCore

final class DockerModelsTests: XCTestCase {
    static let apiID = String(repeating: "a1", count: 32)
    static let dbID = String(repeating: "b2", count: 32)
    static let workerID = String(repeating: "c3", count: 32)
    static let flakyID = String(repeating: "d4", count: 32)
    static let newerID = String(repeating: "e5", count: 32)

    /// Trimmed but realistic `GET /containers/json?all=true` response (Docker Desktop 4.x / OrbStack).
    static let containersFixture = """
    [
      {
        "Id": "\(apiID)",
        "Names": ["/myapp-api-1"],
        "Image": "myapp-api",
        "ImageID": "sha256:0f1e2d3c",
        "Command": "docker-entrypoint.sh node server.js",
        "Created": 1733900000,
        "Ports": [
          {"IP": "0.0.0.0", "PrivatePort": 3000, "PublicPort": 3000, "Type": "tcp"},
          {"IP": "::", "PrivatePort": 3000, "PublicPort": 3000, "Type": "tcp"},
          {"PrivatePort": 9229, "Type": "tcp"}
        ],
        "Labels": {
          "com.docker.compose.project": "myapp",
          "com.docker.compose.service": "api",
          "com.docker.compose.version": "2.29.1"
        },
        "State": "running",
        "Status": "Up 3 minutes (healthy)",
        "HostConfig": {"NetworkMode": "myapp_default"},
        "NetworkSettings": {"Networks": {"myapp_default": {"IPAddress": "172.18.0.3"}}},
        "Mounts": []
      },
      {
        "Id": "\(dbID)",
        "Names": ["/myapp-db-1"],
        "Image": "postgres:16",
        "State": "running",
        "Status": "Up 10 seconds (health: starting)",
        "Ports": [{"IP": "127.0.0.1", "PrivatePort": 5432, "PublicPort": 5433, "Type": "tcp"}],
        "Labels": {"com.docker.compose.project": "myapp", "com.docker.compose.service": "db"}
      },
      {
        "Id": "\(workerID)",
        "Names": ["/worker"],
        "Image": "busybox",
        "State": "exited",
        "Status": "Exited (137) 5 seconds ago",
        "Ports": [],
        "Labels": {}
      },
      {
        "Id": "\(flakyID)",
        "Names": ["/flaky"],
        "Image": "nginx:alpine",
        "State": "running",
        "Status": "Up 2 hours (unhealthy)",
        "Ports": null,
        "Labels": null
      },
      {
        "Id": "\(newerID)",
        "Names": ["/newer"],
        "Image": "redis:7",
        "State": "Running",
        "Status": "Up 1 minute",
        "Health": {"Status": "unhealthy", "FailingStreak": 3},
        "Ports": [{"IP": "0.0.0.0", "PrivatePort": 6379, "PublicPort": 6379, "Type": "tcp"}, {"IP": "0.0.0.0", "PrivatePort": 6380, "PublicPort": 16380, "Type": "tcp"}]
      }
    ]
    """

    private func decodeFixture() throws -> [DockerContainer] {
        try JSONDecoder().decode([DockerContainer].self, from: Data(Self.containersFixture.utf8))
    }

    func testDecodesRealisticContainerList() throws {
        let containers = try decodeFixture()
        XCTAssertEqual(containers.count, 5)

        let api = containers[0]
        XCTAssertEqual(api.id, Self.apiID)
        XCTAssertEqual(api.shortID, String(Self.apiID.prefix(12)))
        XCTAssertEqual(api.names, ["myapp-api-1"])
        XCTAssertEqual(api.displayName, "myapp-api-1")
        XCTAssertEqual(api.image, "myapp-api")
        XCTAssertEqual(api.state, .running)
        XCTAssertEqual(api.composeProject, "myapp")
        XCTAssertEqual(api.composeService, "api")
        XCTAssertEqual(api.health, .healthy)
        XCTAssertNil(api.exitCode)
        XCTAssertEqual(api.ports.count, 3)
        XCTAssertNil(api.ports[2].publicPort)
    }

    func testHealthParsing() throws {
        let containers = try decodeFixture()
        XCTAssertEqual(containers.map(\.health), [.healthy, .starting, .none, .unhealthy, .unhealthy])

        XCTAssertEqual(DockerContainer.parseHealth(status: "Up 3 minutes (healthy)"), .healthy)
        XCTAssertEqual(DockerContainer.parseHealth(status: "Up 2 hours (unhealthy)"), .unhealthy)
        XCTAssertEqual(DockerContainer.parseHealth(status: "Up 5 seconds (health: starting)"), .starting)
        XCTAssertEqual(DockerContainer.parseHealth(status: "Up 5 seconds (Paused)"), .none)
        XCTAssertEqual(DockerContainer.parseHealth(status: "Created"), .none)
    }

    func testExitCodeParsing() throws {
        let containers = try decodeFixture()
        XCTAssertEqual(containers[2].state, .exited)
        XCTAssertEqual(containers[2].exitCode, 137)

        XCTAssertEqual(DockerContainer.parseExitCode(status: "Exited (0) 2 hours ago"), 0)
        XCTAssertEqual(DockerContainer.parseExitCode(status: "Exited (1) About a minute ago"), 1)
        XCTAssertEqual(DockerContainer.parseExitCode(status: "Exited (255) 3 days ago"), 255)
        XCTAssertNil(DockerContainer.parseExitCode(status: "Up 3 minutes"))
        XCTAssertNil(DockerContainer.parseExitCode(status: "Exited (abc)"))
        XCTAssertNil(DockerContainer.parseExitCode(status: "Dead"))
    }

    func testRestartingStatusCarriesTheExitCode() {
        XCTAssertEqual(DockerContainer.parseExitCode(status: "Restarting (1) 2 seconds ago"), 1)
        XCTAssertEqual(DockerContainer.parseExitCode(status: "Restarting (137) Less than a second ago"), 137)
        XCTAssertNil(DockerContainer.parseExitCode(status: "Restarting"))
        let looping = DockerContainer(id: Self.apiID, names: ["/api"], image: "api", state: .restarting, status: "Restarting (3) 4 seconds ago")
        XCTAssertEqual(looping.exitCode, 3)
    }

    func testPublishedPortsAreDedupedAndSorted() throws {
        let containers = try decodeFixture()
        XCTAssertEqual(containers[0].publishedPorts, [3000])
        XCTAssertEqual(containers[1].publishedPorts, [5433])
        XCTAssertEqual(containers[2].publishedPorts, [])
        XCTAssertEqual(containers[4].publishedPorts, [6379, 16380])
    }

    func testPublishedPortsAreSplitByProtocol() throws {
        let json = #"""
        {"Id":"x","Ports":[
          {"IP":"0.0.0.0","PrivatePort":53,"PublicPort":53,"Type":"udp"},
          {"IP":"0.0.0.0","PrivatePort":53,"PublicPort":53,"Type":"tcp"},
          {"IP":"::","PrivatePort":8125,"PublicPort":8125,"Type":"udp"},
          {"IP":"0.0.0.0","PrivatePort":8125,"PublicPort":8125,"Type":"UDP"},
          {"IP":"0.0.0.0","PrivatePort":9000,"PublicPort":9000,"Type":"sctp"}
        ]}
        """#
        let container = try JSONDecoder().decode(DockerContainer.self, from: Data(json.utf8))
        XCTAssertEqual(container.publishedPorts, [53])
        XCTAssertEqual(container.publishedUDPPorts, [53, 8125])
        XCTAssertEqual(container.publishedPortsLabel, ":53 :53/udp :8125/udp")

        let none = DockerContainer(id: Self.apiID, names: ["/job"], image: "job", state: .exited, status: "Exited (0)")
        XCTAssertNil(none.publishedPortsLabel)
    }

    func testNullListsAndUnknownStates() throws {
        let containers = try decodeFixture()
        XCTAssertEqual(containers[3].ports, [])
        XCTAssertEqual(containers[3].labels, [:])
        XCTAssertNil(containers[3].composeProject)
        XCTAssertEqual(containers[4].state, .running, "state is matched case-insensitively")

        let odd = try JSONDecoder().decode(DockerContainer.self, from: Data(#"{"Id":"x","State":"hibernating"}"#.utf8))
        XCTAssertEqual(odd.state, .unknown)
        XCTAssertEqual(odd.displayName, "x")
        XCTAssertEqual(odd.names, [])
    }

    func testMemberwiseInitStripsSlash() {
        let container = DockerContainer(id: Self.apiID, names: ["/web"], image: "nginx", state: .running, status: "Up")
        XCTAssertEqual(container.displayName, "web")
    }

    /// cgroup v2 sample as returned by Docker Desktop with `one-shot=true`.
    static let statsFixture = """
    {
      "read": "2024-12-11T10:00:00.123456789Z",
      "preread": "0001-01-01T00:00:00Z",
      "pids_stats": {"current": 12, "limit": 18446744073709551615},
      "cpu_stats": {
        "cpu_usage": {"total_usage": 1000000000, "usage_in_kernelmode": 200000000, "usage_in_usermode": 800000000},
        "system_cpu_usage": 50000000000,
        "online_cpus": 4,
        "throttling_data": {"periods": 0, "throttled_periods": 0, "throttled_time": 0}
      },
      "precpu_stats": {"cpu_usage": {"total_usage": 0, "usage_in_kernelmode": 0, "usage_in_usermode": 0}, "throttling_data": {"periods": 0, "throttled_periods": 0, "throttled_time": 0}},
      "memory_stats": {
        "usage": 104857600,
        "stats": {"active_anon": 1024, "inactive_file": 20971520, "file": 31457280, "anon": 73400320},
        "limit": 8323002368
      },
      "name": "/myapp-api-1",
      "id": "\(apiID)",
      "networks": {"eth0": {"rx_bytes": 1, "tx_bytes": 2}}
    }
    """

    func testDecodesStatsSample() throws {
        let sample = try JSONDecoder().decode(DockerStatsSample.self, from: Data(Self.statsFixture.utf8))
        XCTAssertEqual(sample.cpuStats?.cpuUsage?.totalUsage, 1_000_000_000)
        XCTAssertEqual(sample.cpuStats?.systemCPUUsage, 50_000_000_000)
        XCTAssertEqual(sample.cpuStats?.onlineCPUs, 4)
        XCTAssertEqual(sample.memoryStats?.usage, 104_857_600)
        XCTAssertEqual(sample.memoryStats?.limit, 8_323_002_368)
        XCTAssertEqual(sample.memoryStats?.stats?.inactiveFile, 20_971_520)
        XCTAssertEqual(ContainerStats.memoryUsed(sample), 83_886_080)
    }

    func testDecodesStoppedContainerStats() throws {
        let json = #"{"read":"0001-01-01T00:00:00Z","cpu_stats":{"cpu_usage":{"total_usage":0},"throttling_data":{}},"memory_stats":{}}"#
        let sample = try JSONDecoder().decode(DockerStatsSample.self, from: Data(json.utf8))
        XCTAssertNil(sample.cpuStats?.systemCPUUsage)
        XCTAssertNil(ContainerStats.memoryUsed(sample))
        XCTAssertNil(ContainerStats.cpuPercent(previous: sample, current: sample))
    }

    func testContainerIDValidation() {
        XCTAssertTrue(DockerClient.isValidContainerID(Self.apiID))
        XCTAssertTrue(DockerClient.isValidContainerID("0123456789ab"))
        XCTAssertFalse(DockerClient.isValidContainerID("0123456789a"))
        XCTAssertFalse(DockerClient.isValidContainerID(String(repeating: "a", count: 65)))
        XCTAssertFalse(DockerClient.isValidContainerID("0123456789AB"))
        XCTAssertFalse(DockerClient.isValidContainerID("../../../../etc/passwd"))
        XCTAssertFalse(DockerClient.isValidContainerID("0123456789ab/../x"))
        XCTAssertFalse(DockerClient.isValidContainerID("myapp-api-1"))
        XCTAssertFalse(DockerClient.isValidContainerID(""))
    }

    func testClientRejectsInvalidIDsBeforeConnecting() async {
        let client = DockerClient(socketPath: "/nonexistent/docker.sock", timeout: 1)
        for call in ["stats", "restart", "stop", "start"] {
            do {
                switch call {
                case "stats": _ = try await client.stats(id: "../evil")
                case "restart": try await client.restart(id: "../evil")
                case "stop": try await client.stop(id: "../evil")
                default: try await client.start(id: "../evil")
                }
                XCTFail("\(call) should throw")
            } catch {
                XCTAssertEqual(error as? DockerClientError, .invalidContainerID("../evil"), call)
            }
        }
    }

    func testClientReportsTransportErrorWhenSocketMissing() async {
        let client = DockerClient(socketPath: "/tmp/lcc-no-docker-\(UUID().uuidString.prefix(8)).sock", timeout: 1)
        do {
            _ = try await client.listContainers()
            XCTFail("expected an error")
        } catch let error as DockerClientError {
            guard case .transport = error else { return XCTFail("unexpected \(error)") }
            XCTAssertNotNil(error.errorDescription)
        } catch {
            XCTFail("unexpected \(error)")
        }
    }
}
