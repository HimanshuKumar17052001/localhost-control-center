import XCTest
@testable import LCCCore

final class DockerSocketLocatorTests: XCTestCase {
    private let home = "/Users/test"

    private func locator(existing: Set<String>, environment: [String: String] = [:]) -> DockerSocketLocator {
        DockerSocketLocator(homeDirectory: home, environment: environment, isSocket: { existing.contains($0) })
    }

    func testCandidateOrder() {
        let paths = locator(existing: [], environment: ["DOCKER_HOST": "unix:///custom/engine.sock"])
            .candidates(override: "/override/docker.sock")
        XCTAssertEqual(paths.map(\.path), [
            "/override/docker.sock",
            "/custom/engine.sock",
            "/Users/test/.orbstack/run/docker.sock",
            "/Users/test/.docker/run/docker.sock",
            "/Users/test/.colima/default/docker.sock",
            "/Users/test/.rd/docker.sock",
            "/var/run/docker.sock"
        ])
        XCTAssertEqual(paths.map(\.source), [.override, .dockerHost, .orbStack, .dockerDesktop, .colima, .rancherDesktop, .system])
    }

    func testOverrideWins() {
        let all: Set<String> = ["/override/docker.sock", "/Users/test/.orbstack/run/docker.sock", "/var/run/docker.sock"]
        XCTAssertEqual(locator(existing: all).locate(override: "/override/docker.sock")?.source, .override)
    }

    func testMissingOverrideFallsThrough() {
        let found = locator(existing: ["/Users/test/.orbstack/run/docker.sock"]).locate(override: "/nope.sock")
        XCTAssertEqual(found?.path, "/Users/test/.orbstack/run/docker.sock")
        XCTAssertEqual(found?.source, .orbStack)
    }

    func testOrbStackPreferredOverDockerDesktop() {
        let found = locator(existing: ["/Users/test/.docker/run/docker.sock", "/Users/test/.orbstack/run/docker.sock"]).locate()
        XCTAssertEqual(found?.source, .orbStack)
    }

    func testDockerDesktopBeforeSystemSocket() {
        let found = locator(existing: ["/var/run/docker.sock", "/Users/test/.docker/run/docker.sock"]).locate()
        XCTAssertEqual(found?.source, .dockerDesktop)
    }

    func testFallsBackToSystemSocket() {
        XCTAssertEqual(locator(existing: ["/var/run/docker.sock"]).locate()?.source, .system)
        XCTAssertEqual(locator(existing: ["/Users/test/.rd/docker.sock"]).locate()?.source, .rancherDesktop)
        XCTAssertEqual(locator(existing: ["/Users/test/.colima/default/docker.sock"]).locate()?.source, .colima)
    }

    func testNothingFound() {
        XCTAssertNil(locator(existing: []).locate())
        XCTAssertNil(locator(existing: ["/some/other.sock"]).locate(override: nil))
    }

    func testDockerHostUnixParsing() {
        XCTAssertEqual(DockerSocketLocator.socketPath(fromDockerHost: "unix:///var/run/docker.sock"), "/var/run/docker.sock")
        XCTAssertEqual(DockerSocketLocator.socketPath(fromDockerHost: " unix:///Users/me/.colima/work/docker.sock\n"), "/Users/me/.colima/work/docker.sock")
        XCTAssertEqual(DockerSocketLocator.socketPath(fromDockerHost: "UNIX:///x.sock"), "/x.sock")
        XCTAssertNil(DockerSocketLocator.socketPath(fromDockerHost: "tcp://127.0.0.1:2375"))
        XCTAssertNil(DockerSocketLocator.socketPath(fromDockerHost: "ssh://me@host"))
        XCTAssertNil(DockerSocketLocator.socketPath(fromDockerHost: "unix://"))
        XCTAssertNil(DockerSocketLocator.socketPath(fromDockerHost: "unix://relative.sock"))
    }

    func testNonUnixDockerHostIsIgnored() {
        let paths = locator(existing: [], environment: ["DOCKER_HOST": "tcp://10.0.0.5:2376"]).candidates()
        XCTAssertFalse(paths.contains { $0.source == .dockerHost })
        XCTAssertEqual(paths.first?.source, .orbStack)
    }

    func testDockerHostSelectedBeforeWellKnownPaths() {
        let env = ["DOCKER_HOST": "unix:///Users/test/.colima/default/docker.sock"]
        let existing: Set<String> = ["/Users/test/.colima/default/docker.sock", "/Users/test/.orbstack/run/docker.sock"]
        let found = locator(existing: existing, environment: env).locate()
        XCTAssertEqual(found?.path, "/Users/test/.colima/default/docker.sock")
        XCTAssertEqual(found?.source, .dockerHost)
        // Duplicate paths are listed once, under the earliest source.
        XCTAssertEqual(locator(existing: [], environment: env).candidates().filter { $0.path.hasSuffix(".colima/default/docker.sock") }.count, 1)
    }

    func testOverrideFormats() {
        let l = locator(existing: [])
        XCTAssertEqual(l.candidates(override: "~/sockets/docker.sock").first?.path, "/Users/test/sockets/docker.sock")
        XCTAssertEqual(l.candidates(override: "unix:///opt/docker.sock").first?.path, "/opt/docker.sock")
        XCTAssertEqual(l.candidates(override: "   ").first?.source, .orbStack)
        XCTAssertEqual(l.candidates(override: "").first?.source, .orbStack)
    }

    func testRealSocketCheckRejectsFilesAndMissingPaths() throws {
        XCTAssertFalse(DockerSocketLocator.isUnixSocket("/nonexistent/\(UUID().uuidString)"))
        let file = NSTemporaryDirectory() + "lcc-regular-\(UUID().uuidString)"
        try Data("x".utf8).write(to: URL(fileURLWithPath: file))
        defer { try? FileManager.default.removeItem(atPath: file) }
        XCTAssertFalse(DockerSocketLocator.isUnixSocket(file))
        XCTAssertFalse(DockerSocketLocator.isUnixSocket(NSTemporaryDirectory()))
    }

    func testSourceDescriptions() {
        XCTAssertEqual(DockerSocketCandidate(path: "/x", source: .orbStack).sourceDescription, "OrbStack")
        XCTAssertEqual(DockerSocketCandidate(path: "/x", source: .dockerDesktop).sourceDescription, "Docker Desktop")
    }
}
