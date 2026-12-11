import XCTest
@testable import LCCCore

final class ContainerAlertDetectorTests: XCTestCase {
    private let apiID = String(repeating: "a", count: 64)
    private let dbID = String(repeating: "b", count: 64)
    private let jobID = String(repeating: "c", count: 64)

    private func container(_ id: String, _ name: String, _ state: ContainerState, _ status: String) -> DockerContainer {
        DockerContainer(id: id, names: ["/\(name)"], image: "img", state: state, status: status)
    }

    func testRunningToExitedRaisesErrorWithExitCode() {
        let alerts = ContainerAlertDetector.diff(
            previous: [container(apiID, "api", .running, "Up 5 minutes")],
            current: [container(apiID, "api", .exited, "Exited (137) 1 second ago")]
        )
        XCTAssertEqual(alerts, [.exited(id: apiID, name: "api", exitCode: 137)])
        XCTAssertEqual(alerts.first?.severity, .error)
        XCTAssertEqual(alerts.first?.message, "api exited (137)")
        XCTAssertEqual(alerts.first?.containerID, apiID)
        XCTAssertEqual(alerts.first?.name, "api")
    }

    func testCleanExitIsInfo() {
        let alerts = ContainerAlertDetector.diff(
            previous: [container(jobID, "migrate", .running, "Up 4 seconds")],
            current: [container(jobID, "migrate", .exited, "Exited (0) Less than a second ago")]
        )
        XCTAssertEqual(alerts, [.exited(id: jobID, name: "migrate", exitCode: 0)])
        XCTAssertEqual(alerts.first?.severity, .info)
    }

    func testDeadContainerAndRestartingToExited() {
        let alerts = ContainerAlertDetector.diff(
            previous: [
                container(apiID, "api", .running, "Up 1 hour"),
                container(dbID, "db", .restarting, "Restarting (1) 2 seconds ago")
            ],
            current: [
                container(apiID, "api", .dead, "Dead"),
                container(dbID, "db", .exited, "Exited (1) 1 second ago")
            ]
        )
        XCTAssertEqual(alerts, [
            .exited(id: apiID, name: "api", exitCode: nil),
            .exited(id: dbID, name: "db", exitCode: 1)
        ])
        XCTAssertEqual(alerts.map(\.severity), [.error, .error])
        XCTAssertEqual(alerts.first?.message, "api stopped")
    }

    func testHealthyToUnhealthy() {
        let alerts = ContainerAlertDetector.diff(
            previous: [container(dbID, "db", .running, "Up 10 minutes (healthy)")],
            current: [container(dbID, "db", .running, "Up 11 minutes (unhealthy)")]
        )
        XCTAssertEqual(alerts, [.unhealthy(id: dbID, name: "db")])
        XCTAssertEqual(alerts.first?.severity, .error)
        XCTAssertEqual(alerts.first?.message, "db is unhealthy")
    }

    func testStartingToUnhealthyAlertsButStayingUnhealthyDoesNot() {
        XCTAssertEqual(
            ContainerAlertDetector.diff(
                previous: [container(dbID, "db", .running, "Up 5 seconds (health: starting)")],
                current: [container(dbID, "db", .running, "Up 40 seconds (unhealthy)")]
            ),
            [.unhealthy(id: dbID, name: "db")]
        )
        XCTAssertEqual(
            ContainerAlertDetector.diff(
                previous: [container(dbID, "db", .running, "Up 1 minute (unhealthy)")],
                current: [container(dbID, "db", .running, "Up 2 minutes (unhealthy)")]
            ),
            []
        )
    }

    func testSuppressedIDsProduceNoAlerts() {
        let alerts = ContainerAlertDetector.diff(
            previous: [container(apiID, "api", .running, "Up 5 minutes"), container(dbID, "db", .running, "Up (healthy)")],
            current: [container(apiID, "api", .exited, "Exited (143) now"), container(dbID, "db", .running, "Up (unhealthy)")],
            suppressedIDs: [apiID, dbID]
        )
        XCTAssertEqual(alerts, [])
    }

    func testFirstPollProducesNoAlerts() {
        let alerts = ContainerAlertDetector.diff(
            previous: [],
            current: [container(apiID, "api", .exited, "Exited (1) 3 hours ago"), container(dbID, "db", .running, "Up (unhealthy)")]
        )
        XCTAssertEqual(alerts, [])
    }

    func testRemovalAndNewContainersProduceNoAlerts() {
        let alerts = ContainerAlertDetector.diff(
            previous: [container(apiID, "api", .running, "Up 5 minutes")],
            current: [container(jobID, "job", .exited, "Exited (1) now")]
        )
        XCTAssertEqual(alerts, [])
    }

    func testOtherTransitionsAreQuiet() {
        let alerts = ContainerAlertDetector.diff(
            previous: [
                container(apiID, "api", .exited, "Exited (0) 1 hour ago"),
                container(dbID, "db", .created, "Created"),
                container(jobID, "job", .paused, "Up 1 hour (Paused)")
            ],
            current: [
                container(apiID, "api", .running, "Up 1 second"),
                container(dbID, "db", .exited, "Exited (0) now"),
                container(jobID, "job", .exited, "Exited (0) now")
            ]
        )
        XCTAssertEqual(alerts, [])
    }

    func testRunningToRestartingIsACrashLoopAlert() {
        let alerts = ContainerAlertDetector.diff(
            previous: [container(apiID, "api", .running, "Up 3 seconds")],
            current: [container(apiID, "api", .restarting, "Restarting (1) 1 second ago")]
        )
        XCTAssertEqual(alerts, [.restarting(id: apiID, name: "api", exitCode: 1)])
        XCTAssertEqual(alerts.first?.severity, .error)
        XCTAssertEqual(alerts.first?.message, "api restarting (exit 1)")
        XCTAssertEqual(alerts.first?.containerID, apiID)

        let clean = ContainerAlert.restarting(id: jobID, name: "job", exitCode: 0)
        XCTAssertEqual(clean.severity, .info)
        XCTAssertEqual(ContainerAlert.restarting(id: jobID, name: "job", exitCode: nil).message, "job is restarting")
    }

    func testStayingInTheRestartLoopOrRecoveringIsQuiet() {
        XCTAssertEqual(
            ContainerAlertDetector.diff(
                previous: [container(apiID, "api", .restarting, "Restarting (1) 5 seconds ago")],
                current: [container(apiID, "api", .restarting, "Restarting (1) 8 seconds ago")]
            ),
            []
        )
        XCTAssertEqual(
            ContainerAlertDetector.diff(
                previous: [container(apiID, "api", .restarting, "Restarting (1) 5 seconds ago")],
                current: [container(apiID, "api", .running, "Up Less than a second")]
            ),
            []
        )
    }

    func testRequestedStopExitCodesAreInfo() {
        // docker stop / compose stop: SIGTERM honoured (143) or a clean shutdown (0).
        XCTAssertEqual(ContainerAlert.exited(id: apiID, name: "api", exitCode: 143).severity, .info)
        XCTAssertEqual(ContainerAlert.exited(id: apiID, name: "api", exitCode: 0).severity, .info)
        // SIGKILL (stop timeout or the OOM killer), crashes and unknown codes stay errors.
        XCTAssertEqual(ContainerAlert.exited(id: apiID, name: "api", exitCode: 137).severity, .error)
        XCTAssertEqual(ContainerAlert.exited(id: apiID, name: "api", exitCode: 1).severity, .error)
        XCTAssertEqual(ContainerAlert.exited(id: apiID, name: "api", exitCode: nil).severity, .error)
    }
}
