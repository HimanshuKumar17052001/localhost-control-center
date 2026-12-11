import XCTest
@testable import LCCCore

final class ContainerStatusTests: XCTestCase {
    private func container(
        _ id: Character,
        _ name: String,
        _ state: ContainerState,
        _ status: String,
        project: String? = nil,
        service: String? = nil
    ) -> DockerContainer {
        var labels: [String: String] = [:]
        labels[DockerContainer.composeProjectLabel] = project
        labels[DockerContainer.composeServiceLabel] = service
        return DockerContainer(
            id: String(repeating: id, count: 64),
            names: ["/\(name)"],
            image: "img",
            state: state,
            status: status,
            labels: labels
        )
    }

    func testStatusLevel() {
        XCTAssertEqual(container("a", "a", .running, "Up 5 minutes").statusLevel, .running)
        XCTAssertEqual(container("a", "a", .running, "Up 5 minutes (healthy)").statusLevel, .running)
        XCTAssertEqual(container("a", "a", .running, "Up 5 seconds (health: starting)").statusLevel, .transitioning)
        XCTAssertEqual(container("a", "a", .running, "Up 5 minutes (unhealthy)").statusLevel, .failing)
        XCTAssertEqual(container("a", "a", .restarting, "Restarting (1) 2 seconds ago").statusLevel, .transitioning)
        XCTAssertEqual(container("a", "a", .created, "Created").statusLevel, .transitioning)
        XCTAssertEqual(container("a", "a", .paused, "Up 1 hour (Paused)").statusLevel, .transitioning)
        XCTAssertEqual(container("a", "a", .exited, "Exited (0) 1 hour ago").statusLevel, .failing)
        XCTAssertEqual(container("a", "a", .dead, "Dead").statusLevel, .failing)
    }

    func testIsUpAndCanStart() {
        XCTAssertTrue(container("a", "a", .running, "Up").isUp)
        XCTAssertTrue(container("a", "a", .restarting, "Restarting").isUp)
        XCTAssertTrue(container("a", "a", .paused, "Paused").isUp)
        XCTAssertFalse(container("a", "a", .exited, "Exited (0)").isUp)
        XCTAssertTrue(container("a", "a", .exited, "Exited (0)").canStart)
        XCTAssertTrue(container("a", "a", .created, "Created").canStart)
        XCTAssertFalse(container("a", "a", .running, "Up").canStart)
        XCTAssertFalse(container("a", "a", .dead, "Dead").canStart)
    }

    func testComposeLabel() {
        XCTAssertEqual(container("a", "a", .running, "Up", project: "shop", service: "db").composeLabel, "shop/db")
        XCTAssertEqual(container("a", "a", .running, "Up", project: "shop").composeLabel, "shop")
        XCTAssertNil(container("a", "a", .running, "Up").composeLabel)
    }

    func testNeedsAttentionIgnoresOldExitedContainers() {
        let leftovers = [container("a", "old", .exited, "Exited (1) 3 days ago"), container("b", "web", .running, "Up")]
        XCTAssertFalse(ContainerOverview.needsAttention(containers: leftovers, alertedIDs: []))
    }

    func testNeedsAttentionForAlertedExitAndUnhealthy() {
        let crashed = container("a", "api", .exited, "Exited (137) 1 second ago")
        XCTAssertTrue(ContainerOverview.needsAttention(containers: [crashed], alertedIDs: [crashed.id]))

        let unhealthy = container("b", "db", .running, "Up 3 minutes (unhealthy)")
        XCTAssertTrue(ContainerOverview.needsAttention(containers: [unhealthy], alertedIDs: []))

        let recovered = container("a", "api", .running, "Up 2 seconds")
        XCTAssertFalse(ContainerOverview.needsAttention(containers: [recovered], alertedIDs: [recovered.id]))
    }

    func testPruneAlertedIDs() {
        let down = container("a", "api", .exited, "Exited (1)")
        let back = container("b", "db", .running, "Up 1 second")
        let looping = container("c", "worker", .restarting, "Restarting (1) 3 seconds ago")
        let pruned = ContainerOverview.pruneAlertedIDs(
            [down.id, back.id, looping.id, String(repeating: "f", count: 64)],
            containers: [down, back, looping]
        )
        XCTAssertEqual(pruned, [down.id, looping.id])
    }

    func testRestartLoopNeedsAttentionWithoutAnAlert() {
        let looping = container("c", "worker", .restarting, "Restarting (1) 3 seconds ago")
        XCTAssertTrue(ContainerOverview.needsAttention(containers: [looping], alertedIDs: []))
    }

    func testSortedPutsRunningFirstThenProjectAndName() {
        let list = [
            container("a", "zeta", .exited, "Exited (0)"),
            container("b", "web-10", .running, "Up", project: "shop"),
            container("c", "web-2", .running, "Up", project: "shop"),
            container("d", "alpha", .running, "Up"),
            container("e", "blog", .running, "Up", project: "blog")
        ]
        XCTAssertEqual(
            ContainerOverview.sorted(list).map(\.displayName),
            ["alpha", "blog", "web-2", "web-10", "zeta"]
        )
    }
}
