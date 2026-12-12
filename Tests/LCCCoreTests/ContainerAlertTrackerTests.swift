import XCTest
@testable import LCCCore

final class ContainerAlertTrackerTests: XCTestCase {
    private let apiID = String(repeating: "a", count: 64)
    private let dbID = String(repeating: "b", count: 64)
    private let start = Date(timeIntervalSince1970: 1_733_900_000)

    private func container(_ id: String, _ name: String, _ state: ContainerState, _ status: String) -> DockerContainer {
        DockerContainer(id: id, names: ["/\(name)"], image: "img", state: state, status: status)
    }

    private var running: DockerContainer { container(apiID, "api", .running, "Up 5 minutes") }
    private var crashed: DockerContainer { container(apiID, "api", .exited, "Exited (1) 1 second ago") }

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    func testFirstPollOnlyRecordsABaseline() {
        var tracker = ContainerAlertTracker()
        XCTAssertNil(tracker.baseline)
        XCTAssertEqual(tracker.ingest([crashed, container(dbID, "db", .running, "Up (unhealthy)")], now: at(0)), [])
        XCTAssertEqual(tracker.baseline?.count, 2)
    }

    func testExitIsReportedOnePollLaterWhenTheContainerIsStillDown() {
        var tracker = ContainerAlertTracker()
        _ = tracker.ingest([running], now: at(0))
        XCTAssertEqual(tracker.ingest([crashed], now: at(3)), [], "held for one poll")
        XCTAssertEqual(tracker.ingest([crashed], now: at(6)), [.exited(id: apiID, name: "api", exitCode: 1)])
        XCTAssertEqual(tracker.ingest([crashed], now: at(9)), [], "reported once")
    }

    func testComposeDownRemovesTheContainerBeforeTheHeldExitIsReported() {
        var tracker = ContainerAlertTracker()
        _ = tracker.ingest([running, container(dbID, "db", .running, "Up 5 minutes")], now: at(0))
        // The poll lands between "stop" and "remove".
        let stopped = [container(apiID, "api", .exited, "Exited (143) now"), container(dbID, "db", .exited, "Exited (0) now")]
        XCTAssertEqual(tracker.ingest(stopped, now: at(3)), [])
        XCTAssertEqual(tracker.ingest([], now: at(6)), [])
    }

    func testExitIsDroppedWhenTheContainerIsUpAgain() {
        // `docker restart` from a terminal: stop, then start.
        var tracker = ContainerAlertTracker()
        _ = tracker.ingest([running], now: at(0))
        XCTAssertEqual(tracker.ingest([container(apiID, "api", .exited, "Exited (143) now")], now: at(3)), [])
        XCTAssertEqual(tracker.ingest([container(apiID, "api", .running, "Up 1 second")], now: at(6)), [])
    }

    func testSuppressedContainersRaiseNothingUntilTheWindowEnds() {
        var tracker = ContainerAlertTracker(suppressionWindow: 15)
        _ = tracker.ingest([running], now: at(0))
        tracker.suppress(id: apiID, now: at(1))
        XCTAssertTrue(tracker.isSuppressed(id: apiID, now: at(10)))
        XCTAssertEqual(tracker.ingest([crashed], now: at(3)), [])
        XCTAssertEqual(tracker.ingest([crashed], now: at(6)), [])

        XCTAssertFalse(tracker.isSuppressed(id: apiID, now: at(16)))
        XCTAssertEqual(tracker.ingest([running], now: at(17)), [])
        XCTAssertEqual(tracker.ingest([crashed], now: at(20)), [])
        XCTAssertEqual(tracker.ingest([crashed], now: at(23)), [.exited(id: apiID, name: "api", exitCode: 1)])
    }

    func testSuppressingWhileAnExitIsHeldDropsIt() {
        var tracker = ContainerAlertTracker()
        _ = tracker.ingest([running], now: at(0))
        XCTAssertEqual(tracker.ingest([crashed], now: at(3)), [])
        tracker.suppress(id: apiID, now: at(4))
        XCTAssertEqual(tracker.ingest([crashed], now: at(6)), [])
    }

    func testUnhealthyIsReportedRightAway() {
        var tracker = ContainerAlertTracker()
        _ = tracker.ingest([container(dbID, "db", .running, "Up 1 minute (healthy)")], now: at(0))
        XCTAssertEqual(
            tracker.ingest([container(dbID, "db", .running, "Up 1 minute (unhealthy)")], now: at(3)),
            [.unhealthy(id: dbID, name: "db")]
        )
    }

    func testCrashLoopAlertsOncePerCooldown() {
        var tracker = ContainerAlertTracker(backoff: [300, 900, 3600])
        let restarting = container(apiID, "api", .restarting, "Restarting (1) 1 second ago")
        _ = tracker.ingest([running], now: at(0))
        XCTAssertEqual(tracker.ingest([restarting], now: at(3)), [.restarting(id: apiID, name: "api", exitCode: 1)])

        // The loop goes on: running, restarting, running, restarting...
        var time: TimeInterval = 3
        for _ in 0..<20 {
            time += 6
            XCTAssertEqual(tracker.ingest([running], now: at(time)), [])
            time += 6
            XCTAssertEqual(tracker.ingest([restarting], now: at(time)), [])
        }
        XCTAssertLessThan(time, 303)

        XCTAssertEqual(tracker.ingest([running], now: at(305)), [])
        XCTAssertEqual(tracker.ingest([restarting], now: at(308)), [.restarting(id: apiID, name: "api", exitCode: 1)])
    }

    func testCrashLoopThatGivesUpStillReportsTheExit() {
        // restart: on-failure:3 stops retrying and leaves the container exited.
        var tracker = ContainerAlertTracker()
        _ = tracker.ingest([container(apiID, "api", .restarting, "Restarting (1) 1 second ago")], now: at(0))
        XCTAssertEqual(tracker.ingest([crashed], now: at(3)), [])
        XCTAssertEqual(tracker.ingest([crashed], now: at(6)), [.exited(id: apiID, name: "api", exitCode: 1)])
    }

    func testResetStartsOverWithoutAlerts() {
        var tracker = ContainerAlertTracker()
        _ = tracker.ingest([running], now: at(0))
        XCTAssertEqual(tracker.ingest([crashed], now: at(3)), [])
        tracker.reset()
        XCTAssertNil(tracker.baseline)
        // Reconnected: the held exit is gone and the first poll is a new baseline.
        XCTAssertEqual(tracker.ingest([crashed], now: at(30)), [])
        XCTAssertEqual(tracker.ingest([crashed], now: at(33)), [])
    }

    func testRepeatsBackOffExponentially() {
        var tracker = ContainerAlertTracker(backoff: [300, 900, 3600], recoveryPeriod: 600)
        let restarting = container(apiID, "api", .restarting, "Restarting (1) 1 second ago")
        _ = tracker.ingest([running], now: at(0))
        var alertTimes: [TimeInterval] = []
        var time: TimeInterval = 0
        // A crash loop for two hours: running and restarting every 30 seconds.
        while time < 7200 {
            time += 30
            _ = tracker.ingest([running], now: at(time))
            time += 30
            if !tracker.ingest([restarting], now: at(time)).isEmpty { alertTimes.append(time) }
        }
        XCTAssertEqual(alertTimes.first, 60)
        let gaps = zip(alertTimes.dropFirst(), alertTimes).map { $0 - $1 }
        XCTAssertEqual(gaps.count, 3, "alerts at about 0, +5m, +15m, +60m")
        XCTAssertGreaterThanOrEqual(gaps[0], 300)
        XCTAssertGreaterThanOrEqual(gaps[1], 900)
        XCTAssertGreaterThanOrEqual(gaps[2], 3600)
    }

    func testAcknowledgeSilencesUntilRecovered() {
        var tracker = ContainerAlertTracker(recoveryPeriod: 60)
        let unhealthy = container(dbID, "db", .running, "Up 1 minute (unhealthy)")
        let healthy = container(dbID, "db", .running, "Up 1 minute (healthy)")
        _ = tracker.ingest([healthy], now: at(0))
        XCTAssertEqual(tracker.ingest([unhealthy], now: at(3)), [.unhealthy(id: dbID, name: "db")])
        tracker.acknowledge(id: dbID)
        XCTAssertEqual(tracker.acknowledgedIDs, [dbID])
        // Flapping for an hour raises nothing.
        var time: TimeInterval = 3
        while time < 3600 {
            time += 20
            _ = tracker.ingest([healthy], now: at(time))
            time += 20
            XCTAssertEqual(tracker.ingest([unhealthy], now: at(time)), [])
        }
        // Healthy for longer than the recovery period: a new problem alerts again.
        time += 3
        _ = tracker.ingest([healthy], now: at(time))
        _ = tracker.ingest([healthy], now: at(time + 61))
        XCTAssertTrue(tracker.acknowledgedIDs.isEmpty)
        XCTAssertEqual(tracker.ingest([unhealthy], now: at(time + 64)), [.unhealthy(id: dbID, name: "db")])
    }

    func testTroubleIsHeldBetweenPolls() {
        var tracker = ContainerAlertTracker(troubleHold: 8)
        let restarting = container(apiID, "api", .restarting, "Restarting (1) 1 second ago")
        _ = tracker.ingest([running], now: at(0))
        _ = tracker.ingest([restarting], now: at(3))
        _ = tracker.ingest([running], now: at(6))
        XCTAssertEqual(tracker.troubledIDs(now: at(6)), [apiID], "a short running phase still counts")
        _ = tracker.ingest([running], now: at(12))
        XCTAssertEqual(tracker.troubledIDs(now: at(12)), [])

        XCTAssertTrue(ContainerOverview.needsAttention(containers: [running], alertedIDs: [], troubledIDs: [apiID]))
        XCTAssertFalse(ContainerOverview.needsAttention(containers: [restarting], alertedIDs: [], troubledIDs: [apiID], acknowledgedIDs: [apiID]))
    }
}
