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

    // MARK: - Port taken

    private let clashEvent = CommandEvent(
        command: "npm run dev -- --port 3000", exitCode: 1, durationSeconds: 0.8, cwd: "/Users/me/shop",
        finishedAt: Date(timeIntervalSince1970: 1_750_000_000), quick: true
    )

    private func clash(
        port: UInt16 = 3000,
        source: PortHint.Source = .named,
        holder: ListeningPort? = nil,
        cwd: String? = "/Users/me/web",
        runningFor seconds: TimeInterval? = 2 * 86_400 + 600,
        mine: Bool = true,
        action: PortAction = .kill
    ) -> PortClash {
        PortClash(
            hint: PortHint(port: port, source: source),
            holder: holder ?? ListeningPort(pid: 4121, processName: "node", port: port, addresses: ["*"], commandLine: "next-server"),
            holderCwd: cwd,
            holderStartedAt: seconds.map { clashEvent.finishedAt.addingTimeInterval(-$0) },
            holderIsMine: mine,
            holderAction: action
        )
    }

    func testPortTakenNamesTheHolderAndOffersStop() throws {
        let alert = FlashAlertFactory.alert(forPortClash: clash(), event: clashEvent, now: clashEvent.finishedAt, home: "/Users/me")
        XCTAssertEqual(alert.kind, .port)
        XCTAssertEqual(alert.severity, .error)
        XCTAssertEqual(alert.targetTab, .ports)
        XCTAssertEqual(alert.trailing, "exit 1")
        XCTAssertEqual(alert.symbolName, "xmark.octagon.fill")

        let shown = alert.toastText(.show)
        XCTAssertEqual(shown.title, "Port 3000 is in use")
        XCTAssertEqual(shown.subtitle, "next-server in ~/web, running 2 days")
        // Hidden: the folder goes, the process name and its age stay.
        let hidden = alert.toastText(.hide)
        XCTAssertEqual(hidden.title, "Port 3000 is in use")
        XCTAssertEqual(hidden.subtitle, "next-server, running 2 days")
        XCTAssertNil(hidden.detail)
        XCTAssertFalse(hidden.title.contains("npm") || hidden.title.contains("shop"))

        let action = try XCTUnwrap(alert.action)
        XCTAssertEqual(action.label, "Stop next-server")
        XCTAssertEqual(action.accessibilityLabel, "Stop next-server, process 4121")
        XCTAssertTrue(action.isStop)
        XCTAssertEqual(action.kind, .stopProcess(pid: 4121, startedAt: clash().holderStartedAt, port: 3000, name: "next-server"))
    }

    func testPortTakenByAFrameworkDefaultSaysMayBe() throws {
        let holder = ListeningPort(pid: 900, processName: "node", port: 5000, addresses: ["*"], commandLine: "node api.js")
        let alert = FlashAlertFactory.alert(
            forPortClash: clash(port: 5000, source: .frameworkDefault("Flask"), holder: holder, cwd: nil, runningFor: 3 * 3600 + 10),
            event: clashEvent, now: clashEvent.finishedAt
        )
        XCTAssertEqual(alert.toastText(.hide).title, "Port 5000 may be why this failed")
        XCTAssertEqual(alert.toastText(.hide).subtitle, "Held by node, running 3 hours")
        XCTAssertEqual(alert.toastText(.show).subtitle, "Held by node, running 3 hours")
        XCTAssertEqual(alert.action?.label, "Stop node")
    }

    func testPortTakenByAnotherUserHasNoButton() {
        let alert = FlashAlertFactory.alert(forPortClash: clash(cwd: nil, mine: false), event: clashEvent, now: clashEvent.finishedAt)
        XCTAssertEqual(alert.toastText(.show).subtitle, "next-server, running 2 days. Another user owns it.")
        XCTAssertNil(alert.action)
    }

    func testPortClashWithoutAProcessStartTimeHasNoStopButton() {
        let alert = FlashAlertFactory.alert(forPortClash: clash(runningFor: nil), event: clashEvent)
        XCTAssertNil(alert.action)
    }

    func testAirPlayReceiverIsExplainedWithoutStop() throws {
        let controlCenter = ListeningPort(pid: 647, processName: "ControlCenter", port: 5000, addresses: ["*"])
        let alert = FlashAlertFactory.alert(
            forPortClash: clash(port: 5000, source: .frameworkDefault("Flask"), holder: controlCenter,
                                action: PortContainerMatcher.systemServiceAction(processName: "ControlCenter", port: 5000)),
            event: clashEvent, now: clashEvent.finishedAt
        )
        XCTAssertEqual(alert.toastText(.hide).title, "Port 5000 is AirPlay Receiver")
        XCTAssertEqual(alert.toastText(.hide).subtitle, "Not your app. Turn it off in System Settings.")
        let action = try XCTUnwrap(alert.action)
        XCTAssertEqual(action.kind, .openAirPlaySettings)
        XCTAssertEqual(action.label, "Open System Settings")
        XCTAssertFalse(action.isStop)
    }

    func testPortTakenByAContainerOrTheSystem() throws {
        let forwarder = ListeningPort(pid: 700, processName: "com.docker.backend", port: 5432, addresses: ["*"])
        let container = FlashAlertFactory.alert(
            forPortClash: clash(port: 5432, holder: forwarder, action: .stopContainer(id: "abc", name: "db")),
            event: clashEvent, now: clashEvent.finishedAt
        )
        XCTAssertEqual(container.toastText(.hide).title, "Port 5432 is in use")
        XCTAssertEqual(container.toastText(.hide).subtitle, "Docker container db")
        XCTAssertEqual(container.action?.kind, .stopContainer(id: "abc", name: "db", port: 5432))
        XCTAssertEqual(container.action?.label, "Stop db")

        let system = FlashAlertFactory.alert(
            forPortClash: clash(port: 7000, holder: ListeningPort(pid: 300, processName: "rapportd", port: 7000, addresses: ["*"]),
                                action: .systemService(label: "System", hint: "")),
            event: clashEvent, now: clashEvent.finishedAt
        )
        XCTAssertEqual(system.toastText(.hide).title, "Port 7000 is used by macOS")
        XCTAssertNil(system.action)
    }

    func testButtonResults() {
        let stop = FlashAction(kind: .stopProcess(pid: 4121, startedAt: nil, port: 3000, name: "next-server"), label: "Stop next-server", symbol: "stop.fill")
        let stopped = FlashAlertFactory.alert(forActionResult: stop, succeeded: true)
        XCTAssertEqual(stopped.title, "Stopped next-server")
        XCTAssertEqual(stopped.subtitle, "Port 3000 is free. Run your command again.")
        XCTAssertEqual(stopped.severity, .success)
        XCTAssertNil(stopped.action)

        let failed = FlashAlertFactory.alert(forActionResult: stop, succeeded: false)
        XCTAssertEqual(failed.title, "Could not stop next-server")
        XCTAssertEqual(failed.subtitle, "It did not exit. Open the panel and use Force kill.")
        XCTAssertEqual(failed.severity, .error)

        let settings = FlashAction(kind: .openAirPlaySettings, label: "Open System Settings", symbol: "gearshape")
        XCTAssertEqual(FlashAlertFactory.alert(forActionResult: settings, succeeded: true).title, "Opened System Settings")
        XCTAssertEqual(FlashAlertFactory.alert(forActionResult: settings, succeeded: false).title, "Could not open System Settings")
    }

    func testContainerStopReportsDockerAndHostPortIndependently() {
        let action = FlashAction(kind: .stopContainer(id: "db", name: "db", port: 5432), label: "Stop db", symbol: "stop.fill")
        let remaining = ListeningPort(pid: 12, processName: "postgres", port: 5432, addresses: ["127.0.0.1"])
        let elsewhere = ListeningPort(pid: 13, processName: "node", port: 3000, addresses: ["*"])
        let cases: [([ListeningPort]?, String)] = [
            ([elsewhere], "Port 5432 is free. Run your command again."),
            ([elsewhere, remaining], "postgres still holds port 5432."),
            (nil, "Could not check port 5432.")
        ]
        for (listeners, expected) in cases {
            let message = FlashAlertFactory.portStatusAfterStop(port: 5432, listeners: listeners)
            let result = FlashAlertFactory.alert(forActionResult: action, succeeded: true, message: message)
            XCTAssertEqual(result.title, "Stopped db")
            XCTAssertEqual(result.toastText(.hide).subtitle, expected)
        }
        XCTAssertEqual(FlashAlertFactory.alert(forActionResult: action, succeeded: true).subtitle, "Could not check port 5432.")
        let failed = FlashAlertFactory.alert(forActionResult: action, succeeded: false, message: "Docker is not connected.")
        XCTAssertEqual(failed.severity, .error)
        XCTAssertEqual(failed.title, "Could not stop db")
        XCTAssertEqual(failed.subtitle, "Docker is not connected.")
    }

    func testPanelTabTitles() {
        XCTAssertEqual(PanelTab.allCases.map(\.title), ["Agents", "Context", "Worktrees", "Ports", "Containers", "Commands", "Bookmarks", "Disk"])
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

    func testFormatAge() {
        XCTAssertEqual(Formatting.formatAge(0), "0 s")
        XCTAssertEqual(Formatting.formatAge(-5), "0 s")
        XCTAssertEqual(Formatting.formatAge(.nan), "0 s")
        XCTAssertEqual(Formatting.formatAge(40.7), "40 s")
        XCTAssertEqual(Formatting.formatAge(5 * 60 + 59), "5 min")
        XCTAssertEqual(Formatting.formatAge(3600), "1 hour")
        XCTAssertEqual(Formatting.formatAge(3 * 3600 + 1800), "3 hours")
        XCTAssertEqual(Formatting.formatAge(86_400), "1 day")
        XCTAssertEqual(Formatting.formatAge(2 * 86_400 + 600), "2 days")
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
