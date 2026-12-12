import XCTest
@testable import LCCCore

final class FlashAlertTests: XCTestCase {
    private let apiID = String(repeating: "a", count: 64)
    private let dbID = String(repeating: "b", count: 64)
    private let jobID = String(repeating: "c", count: 64)

    func testSuccessfulCommand() throws {
        let event = CommandEvent(command: "npm test", exitCode: 0, durationSeconds: 134.2, cwd: "/Users/me/app")
        let alert = try XCTUnwrap(FlashAlertFactory.alert(for: event, home: "/Users/me"))
        XCTAssertEqual(alert.title, "npm test")
        XCTAssertEqual(alert.trailing, "2m 14s")
        XCTAssertEqual(alert.subtitle, "~/app")
        XCTAssertEqual(alert.detail, "Finished in 2m 14s · ~/app")
        XCTAssertEqual(alert.severity, .success)
        XCTAssertEqual(alert.kind, .command)
        XCTAssertEqual(alert.targetTab, .commands)
        XCTAssertEqual(alert.symbolName, "checkmark.circle.fill")
        XCTAssertEqual(alert.soundName, "Glass")
        XCTAssertEqual(alert.createdAt, event.finishedAt)
    }

    func testFailedCommand() throws {
        let event = CommandEvent(command: "terraform apply", exitCode: 1, durationSeconds: 42)
        let alert = try XCTUnwrap(FlashAlertFactory.alert(for: event))
        XCTAssertEqual(alert.title, "terraform apply")
        XCTAssertEqual(alert.trailing, "exit 1")
        XCTAssertEqual(alert.subtitle, "42s")
        XCTAssertEqual(alert.detail, "Failed after 42s")
        XCTAssertEqual(alert.severity, .error)
        XCTAssertEqual(alert.symbolName, "xmark.octagon.fill")
        XCTAssertEqual(alert.soundName, "Basso")
    }

    /// Details hidden (the default): the program name, the exit code and the duration;
    /// no arguments, folder or tooltip.
    func testHiddenDetailsKeepOnlyTheProgram() throws {
        let failed = try XCTUnwrap(FlashAlertFactory.alert(
            for: CommandEvent(command: "cd ~/web && PORT=3000 npm run build --token abc123", exitCode: 1, durationSeconds: 43, cwd: "/Users/me/web"),
            home: "/Users/me"
        ))
        let hidden = failed.toastText(.hide)
        XCTAssertEqual(hidden.title, "npm failed")
        XCTAssertEqual(hidden.trailing, "exit 1")
        XCTAssertEqual(hidden.subtitle, "after 43s")
        XCTAssertNil(hidden.detail)
        for text in [hidden.title, hidden.subtitle ?? ""] {
            XCTAssertFalse(text.contains("web") || text.contains("abc123") || text.contains("build"), text)
        }
        // Show: everything, as before.
        let shown = failed.toastText(.show)
        XCTAssertTrue(shown.title.hasPrefix("cd ~/web && PORT=3000 npm run build"))
        XCTAssertEqual(shown.subtitle, "~/web · 43s")

        let done = try XCTUnwrap(FlashAlertFactory.alert(for: CommandEvent(command: "./bin/rails test", exitCode: 0, durationSeconds: 12)))
        XCTAssertEqual(done.toastText(.hide).title, "rails finished")
        XCTAssertEqual(done.toastText(.hide).trailing, "12s")
        XCTAssertNil(done.toastText(.hide).subtitle)
    }

    func testHiddenDetailsDropTheAWSProfileAndTunnelCommand() {
        let status = AWSSessionStatus(profile: "prod-admin", kind: .sso, expiresAt: Date(timeIntervalSince1970: 1_000 + 300))
        let alert = FlashAlertFactory.alert(forAWS: status, now: Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(alert.toastText(.show).title, "AWS prod-admin: 5m left")
        XCTAssertEqual(alert.toastText(.hide).title, "AWS session: 5m left")
        XCTAssertNil(alert.toastText(.hide).detail)
        let expired = FlashAlertFactory.alert(forAWS: status, now: Date(timeIntervalSince1970: 2_000))
        XCTAssertEqual(expired.toastText(.hide).title, "AWS session expired")
    }

    func testCtrlCDoesNotFlash() throws {
        let interrupted = CommandEvent(command: "npm run dev", exitCode: 130, durationSeconds: 3600)
        XCTAssertTrue(interrupted.wasInterrupted)
        XCTAssertFalse(interrupted.succeeded)
        XCTAssertNil(FlashAlertFactory.alert(for: interrupted))

        // Other signals still count as failures: 143 is SIGTERM, 137 SIGKILL.
        for code in [1, 2, 137, 143] {
            let event = CommandEvent(command: "make", exitCode: code, durationSeconds: 20)
            XCTAssertFalse(event.wasInterrupted)
            XCTAssertEqual(try XCTUnwrap(FlashAlertFactory.alert(for: event)).severity, .error, "exit \(code)")
        }
    }

    func testLongAndMultilineCommandsAreShortened() throws {
        let long = "docker build --platform linux/amd64 -t registry.example.com/team/service:latest ."
        let alert = try XCTUnwrap(FlashAlertFactory.alert(for: CommandEvent(command: long, exitCode: 0, durationSeconds: 61)))
        XCTAssertEqual(alert.title, "docker build --platform linux/amd64 -t registry…")
        XCTAssertEqual(alert.trailing, "1m 01s")

        XCTAssertEqual(FlashAlertFactory.displayCommand("make\n  deploy", maxLength: 48), "make …")
        XCTAssertEqual(FlashAlertFactory.displayCommand("\n\n  cargo build  \n", maxLength: 48), "cargo build")
        XCTAssertEqual(FlashAlertFactory.displayCommand("abcdef", maxLength: 6), "abcdef")
        XCTAssertEqual(FlashAlertFactory.displayCommand("abcdefg", maxLength: 6), "abcde…")
        XCTAssertEqual(FlashAlertFactory.displayCommand("abcde\nx", maxLength: 6), "abcde…")
        XCTAssertEqual(FlashAlertFactory.displayCommand("   ", maxLength: 6), "")
        XCTAssertEqual(FlashAlertFactory.displayCommand("abc", maxLength: 0), "")
        for length in 1...12 {
            XCTAssertLessThanOrEqual(FlashAlertFactory.displayCommand("make all\nmake install", maxLength: length).count, length)
        }
    }

    func testContainerAlertsMapOneToOne() {
        let alerts = FlashAlertFactory.alerts(for: [
            .exited(id: apiID, name: "api", exitCode: 137),
            .exited(id: jobID, name: "migrate", exitCode: 0)
        ])
        XCTAssertEqual(alerts.map(\.title), ["api stopped", "migrate stopped"])
        XCTAssertEqual(alerts.map(\.trailing), ["137", "0"])
        // Docker did not answer in time: the bare code, never a guess.
        XCTAssertEqual(alerts.map(\.subtitle), ["Exited with code 137", "Exited with code 0"])
        XCTAssertEqual(alerts.map(\.severity), [.error, .info])
        XCTAssertEqual(alerts.map(\.targetTab), [.containers, .containers])
        XCTAssertEqual(alerts.map(\.symbolName), ["exclamationmark.triangle.fill", "shippingbox.fill"])
        XCTAssertEqual(alerts.map(\.soundName), ["Basso", "Glass"])
        // Container names are not hidden: the toast is the same with details hidden.
        XCTAssertNil(alerts[0].brief)
        XCTAssertEqual(alerts[0].toastText(.hide).subtitle, "Exited with code 137")
    }

    func testContainerToastSaysWhyItStopped() {
        let oom = FlashAlertFactory.alerts(
            for: [.exited(id: apiID, name: "api", exitCode: 137)],
            exits: [apiID: ContainerExit(oomKilled: true, exitCode: 137)]
        )
        XCTAssertEqual(oom.first?.title, "api stopped")
        XCTAssertEqual(oom.first?.trailing, "137")
        XCTAssertEqual(oom.first?.subtitle, "Out of memory (reported by Docker)")

        // 137 without Docker's out-of-memory flag is a kill, not a guess at memory.
        let killed = FlashAlertFactory.alerts(
            for: [.exited(id: apiID, name: "api", exitCode: 137)],
            exits: [apiID: ContainerExit(oomKilled: false, exitCode: 137)]
        )
        XCTAssertEqual(killed.first?.subtitle, "137: stopped by a kill signal")

        let crashed = FlashAlertFactory.alerts(
            for: [.exited(id: apiID, name: "api", exitCode: 1)],
            exits: [apiID: ContainerExit(exitCode: 1)]
        )
        XCTAssertEqual(crashed.first?.subtitle, "Exit 1: the app crashed")
    }

    func testRestartLoopReadsAsOneProblem() {
        let first = FlashAlertFactory.alerts(
            for: [.restarting(id: apiID, name: "api", exitCode: 137)],
            exits: [apiID: ContainerExit(exitCode: 137, restartCount: 1)]
        )
        XCTAssertEqual(first.first?.title, "api is restarting")
        XCTAssertEqual(first.first?.subtitle, "Last exit 137: stopped by a kill signal")

        let loop = FlashAlertFactory.alerts(
            for: [.restarting(id: apiID, name: "api", exitCode: 137)],
            exits: [apiID: ContainerExit(oomKilled: true, exitCode: 137, restartCount: 4)]
        )
        XCTAssertEqual(loop.first?.title, "api restarted 4 times")
        XCTAssertEqual(loop.first?.subtitle, "Last exit 137: out of memory (reported by Docker)")
    }

    func testStopFromTheCLIAndCrashLoopFlashes() {
        let alerts = FlashAlertFactory.alerts(for: [
            .exited(id: apiID, name: "api", exitCode: 143),
            .restarting(id: dbID, name: "worker", exitCode: 1)
        ])
        XCTAssertEqual(alerts.map(\.title), ["api stopped", "worker is restarting"])
        XCTAssertEqual(alerts.map(\.subtitle), ["Exited with code 143", "Last exit 1: the app crashed"])
        XCTAssertEqual(alerts.map(\.severity), [.info, .error])
        XCTAssertEqual(alerts.map(\.soundName), ["Glass", "Basso"])

        let loops = FlashAlertFactory.alerts(for: [
            .restarting(id: apiID, name: "api", exitCode: 1),
            .restarting(id: dbID, name: "db", exitCode: 1),
            .restarting(id: jobID, name: "worker", exitCode: 2)
        ])
        XCTAssertEqual(loops.map(\.title), ["3 containers restarting"])
        XCTAssertEqual(loops.first?.severity, .error)
    }

    func testManyContainerAlertsAreCombined() {
        let stopped = FlashAlertFactory.alerts(for: [
            .exited(id: apiID, name: "api", exitCode: 0),
            .exited(id: dbID, name: "db", exitCode: 0),
            .exited(id: jobID, name: "worker", exitCode: 0)
        ])
        XCTAssertEqual(stopped.count, 1)
        XCTAssertEqual(stopped.first?.title, "3 containers stopped")
        XCTAssertEqual(stopped.first?.detail, "api exited (0), db exited (0), worker exited (0)")
        XCTAssertEqual(stopped.first?.severity, .info)

        let unhealthy = FlashAlertFactory.alerts(for: [
            .unhealthy(id: apiID, name: "api"),
            .unhealthy(id: dbID, name: "db"),
            .unhealthy(id: jobID, name: "worker")
        ])
        XCTAssertEqual(unhealthy.first?.title, "3 containers are unhealthy")
        XCTAssertEqual(unhealthy.first?.severity, .error)

        let mixed = FlashAlertFactory.alerts(for: [
            .unhealthy(id: apiID, name: "api"),
            .exited(id: dbID, name: "db", exitCode: 0),
            .exited(id: jobID, name: "worker", exitCode: 0)
        ])
        XCTAssertEqual(mixed.first?.title, "3 container problems")
        XCTAssertEqual(mixed.first?.severity, .error)
    }

    func testNoContainerAlerts() {
        XCTAssertEqual(FlashAlertFactory.alerts(for: []), [])
    }

    func testPanelTabTitles() {
        XCTAssertEqual(PanelTab.allCases.map(\.title), ["Context", "Ports", "Containers", "Commands"])
    }
}

final class FormattingRowTests: XCTestCase {
    func testFormatPercent() {
        XCTAssertEqual(Formatting.formatPercent(nil), "–")
        XCTAssertEqual(Formatting.formatPercent(.nan), "–")
        XCTAssertEqual(Formatting.formatPercent(0), "0.0%")
        XCTAssertEqual(Formatting.formatPercent(0.44), "0.4%")
        XCTAssertEqual(Formatting.formatPercent(9.96), "10.0%")
        XCTAssertEqual(Formatting.formatPercent(12.4), "12%")
        XCTAssertEqual(Formatting.formatPercent(250.2), "250%")
        XCTAssertEqual(Formatting.formatPercent(-1), "0.0%")
    }

    func testFormatMemory() {
        let mib: UInt64 = 1024 * 1024
        XCTAssertEqual(Formatting.formatMemory(used: nil, limit: 1024 * mib), "–")
        XCTAssertEqual(Formatting.formatMemory(used: 47_500_000, limit: nil), "45.3 MiB")
        XCTAssertEqual(Formatting.formatMemory(used: 47_500_000, limit: 0), "45.3 MiB")
        XCTAssertEqual(Formatting.formatMemory(used: 47_500_000, limit: 1536 * mib), "45.3 MiB / 1.5 GiB")
    }

    func testFormatRelativeTime() {
        let now = Date(timeIntervalSince1970: 1_733_900_000)
        XCTAssertEqual(Formatting.formatRelativeTime(now, now: now), "just now")
        XCTAssertEqual(Formatting.formatRelativeTime(now.addingTimeInterval(5), now: now), "just now")
        XCTAssertEqual(Formatting.formatRelativeTime(now.addingTimeInterval(-9.9), now: now), "just now")
        XCTAssertEqual(Formatting.formatRelativeTime(now.addingTimeInterval(-45), now: now), "45s ago")
        XCTAssertEqual(Formatting.formatRelativeTime(now.addingTimeInterval(-12 * 60 - 5), now: now), "12m ago")
        XCTAssertEqual(Formatting.formatRelativeTime(now.addingTimeInterval(-3 * 3600), now: now), "3h ago")
        XCTAssertEqual(Formatting.formatRelativeTime(now.addingTimeInterval(-2 * 86_400 - 60), now: now), "2d ago")
    }
}
