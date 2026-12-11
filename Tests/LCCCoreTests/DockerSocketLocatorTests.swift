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

    func testExistingCandidatesKeepPriorityOrder() {
        let existing: Set<String> = ["/var/run/docker.sock", "/Users/test/.docker/run/docker.sock", "/Users/test/.orbstack/run/docker.sock"]
        XCTAssertEqual(locator(existing: existing).existingCandidates().map(\.source), [.orbStack, .dockerDesktop, .system])
        XCTAssertEqual(locator(existing: []).existingCandidates(), [])
    }
}

final class DockerSocketSelectionTests: XCTestCase {
    private let orbStack = DockerSocketCandidate(path: "/Users/test/.orbstack/run/docker.sock", source: .orbStack)
    private let desktop = DockerSocketCandidate(path: "/Users/test/.docker/run/docker.sock", source: .dockerDesktop)
    private let system = DockerSocketCandidate(path: "/var/run/docker.sock", source: .system)

    /// Fake engines keyed by socket path. Paths not listed answer with their name.
    private func attempt(failing failures: [String: DockerClientError]) -> @Sendable (DockerSocketCandidate) async throws -> String {
        { candidate in
            if let error = failures[candidate.path] { throw error }
            return candidate.path
        }
    }

    func testStaleSocketFallsThroughToTheRunningRuntime() async throws {
        // OrbStack quit and left its socket behind; Docker Desktop is running.
        let outcome = await DockerSocketSelection.firstAnswering(
            [orbStack, desktop, system],
            attempt: attempt(failing: [orbStack.path: .transport(.connectionRefused(orbStack.path))])
        )
        XCTAssertEqual(outcome?.candidate, desktop)
        XCTAssertEqual(try outcome?.result.get(), desktop.path)
    }

    func testMissingAndInaccessibleSocketsAlsoFallThrough() async throws {
        let outcome = await DockerSocketSelection.firstAnswering(
            [orbStack, desktop, system],
            attempt: attempt(failing: [
                orbStack.path: .transport(.socketNotFound(orbStack.path)),
                desktop.path: .transport(.permissionDenied(desktop.path))
            ])
        )
        XCTAssertEqual(outcome?.candidate, system)
    }

    func testAnEngineThatAnswersBadlyIsReportedNotSkipped() async {
        for error: DockerClientError in [.transport(.timeout), .api(statusCode: 500, message: "boom"), .decoding("x")] {
            let outcome = await DockerSocketSelection.firstAnswering([orbStack, desktop], attempt: attempt(failing: [orbStack.path: error]))
            XCTAssertEqual(outcome?.candidate, orbStack, "\(error)")
            XCTAssertThrowsError(try outcome?.result.get()) { thrown in
                XCTAssertEqual(thrown as? DockerClientError, error)
            }
        }
    }

    func testWhenNothingAnswersTheFirstFailureIsReported() async {
        let outcome = await DockerSocketSelection.firstAnswering(
            [orbStack, desktop],
            attempt: attempt(failing: [
                orbStack.path: .transport(.connectionRefused(orbStack.path)),
                desktop.path: .transport(.connectionRefused(desktop.path))
            ])
        )
        XCTAssertEqual(outcome?.candidate, orbStack)
        XCTAssertThrowsError(try outcome?.result.get()) { thrown in
            XCTAssertEqual(thrown as? DockerClientError, .transport(.connectionRefused(self.orbStack.path)))
        }
    }

    func testNoCandidates() async {
        let outcome = await DockerSocketSelection.firstAnswering([], attempt: attempt(failing: [:]))
        XCTAssertNil(outcome)
    }

    func testSkippableErrors() {
        XCTAssertTrue(DockerSocketSelection.shouldTryNextCandidate(after: DockerClientError.transport(.connectionRefused("/x"))))
        XCTAssertTrue(DockerSocketSelection.shouldTryNextCandidate(after: UnixHTTPError.socketNotFound("/x")))
        XCTAssertFalse(DockerSocketSelection.shouldTryNextCandidate(after: DockerClientError.transport(.timeout)))
        XCTAssertFalse(DockerSocketSelection.shouldTryNextCandidate(after: DockerClientError.invalidContainerID("x")))
        XCTAssertFalse(DockerSocketSelection.shouldTryNextCandidate(after: CocoaError(.fileNoSuchFile)))
    }

    /// The real client against two paths with no listener: both fail with a skippable
    /// transport error and the first candidate's error is reported.
    func testRealClientFallsThroughMissingSockets() async {
        let first = DockerSocketCandidate(path: "/tmp/lcc-none-\(UUID().uuidString.prefix(8)).sock", source: .orbStack)
        let second = DockerSocketCandidate(path: "/tmp/lcc-none-\(UUID().uuidString.prefix(8)).sock", source: .dockerDesktop)
        let tried = AttemptLog()
        let outcome = await DockerSocketSelection.firstAnswering([first, second]) { candidate in
            tried.append(candidate.path)
            return try await DockerClient(socketPath: candidate.path, timeout: 1).listContainers(all: true)
        }
        XCTAssertEqual(tried.paths, [first.path, second.path])
        XCTAssertEqual(outcome?.candidate, first)
        guard case .failure(let error)? = outcome?.result else { return XCTFail("expected a failure") }
        XCTAssertTrue(DockerSocketSelection.shouldTryNextCandidate(after: error), "\(error)")
    }
}

private final class AttemptLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ path: String) {
        lock.lock()
        storage.append(path)
        lock.unlock()
    }

    var paths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
