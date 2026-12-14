import LCCCore
import XCTest
@testable import LocalhostControlCenter

final class CommandsStoreTests: XCTestCase {
    @MainActor
    func testClusterReviewAppliesEvenWithoutAPreviouslyMarkedProductionContext() {
        let store = CommandsStore()
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        for (command, context) in [("kubectl scale deployment fixture", nil), ("deploy-alias", "prod")] {
            let event = CommandEvent(command: command, exitCode: 0, durationSeconds: 12, cwd: missing, prodContext: context)
            store.record(event)
            guard let record = store.records.first else { return XCTFail("Missing command") }
            XCTAssertTrue(record.requiresTerminalReview)
            store.rerun(record)
            XCTAssertEqual(store.actionMessage, "Copy this command and check the cluster in your terminal before running it.")
            store.actionMessage = nil
        }
        let read = CommandEvent(command: "kubectl get deployments", exitCode: 0, durationSeconds: 12)
        XCTAssertFalse(CommandRecord(event: read).requiresTerminalReview)
        // An alias the hook expanded: only its flag shows that this changes a cluster.
        let alias = CommandEvent(command: "k delete pod fixture", exitCode: 0, durationSeconds: 12, clusterChange: true)
        XCTAssertTrue(CommandRecord(event: alias).requiresTerminalReview)
    }

    /// A shell's first prompt is enough to show the hook works; a later launch says the
    /// hook reported before until a shell reports again.
    @MainActor
    func testAnyHookReportConfirmsSetupAndALaterLaunchSaysSo() throws {
        let suite = "lcc-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = CommandsStore(socketPath: "/nonexistent", defaults: defaults)
        XCTAssertEqual(first.hookStatus, .notSetUp)
        XCTAssertFalse(first.hookWorks)
        first.receive(ShellEnvEvent(awsProfile: nil, kubeconfig: nil, shellPID: 42))
        guard case .connected = first.hookStatus else { return XCTFail("Expected connected, got \(first.hookStatus)") }
        XCTAssertTrue(first.records.isEmpty, "an environment report lists no command")

        let next = CommandsStore(socketPath: "/nonexistent", defaults: defaults)
        XCTAssertEqual(next.hookStatus, .reportedBefore)
        XCTAssertTrue(next.hookWorks)
        XCTAssertEqual(next.statusLine, "Shell events: not listening")
        // A quick failure is not listed, but it still shows a shell is connected.
        next.receive(CommandEvent(command: "npm run dev", exitCode: 1, durationSeconds: 0.4, quick: true))
        guard case .connected = next.hookStatus else { return XCTFail("Expected connected, got \(next.hookStatus)") }
        XCTAssertTrue(next.records.isEmpty)

        let other = CommandsStore(socketPath: "/nonexistent", defaults: try XCTUnwrap(UserDefaults(suiteName: suite + "-fresh")))
        defer { UserDefaults().removePersistentDomain(forName: suite + "-fresh") }
        XCTAssertEqual(other.hookStatus, .notSetUp, "a fresh install still offers setup")
    }

    /// End to end: the real hook's first prompt, over the real socket, clears setup.
    @MainActor
    func testFirstPromptOfAConfiguredShellReachesTheStore() async throws {
        let suite = "lcc-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lcc-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("e.sock").path

        let store = CommandsStore(socketPath: socket, defaults: defaults)
        store.start()
        defer { store.stop() }
        guard store.isListening else { throw XCTSkip("Could not open a Unix socket here: \(store.serverError ?? "unknown")") }
        XCTAssertEqual(store.statusLine, "Shell events: listening, hook not set up")

        let hook = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("shell/lcc.zsh").path
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.arguments = ["-f", "-c", #"source "$1" && _lcc_precmd && sleep 0.3"#, "zsh", hook]
        shell.environment = ["LCC_FORCE": "1", "LCC_SOCKET": socket, "HOME": directory.path, "PATH": "/usr/bin:/bin"]
        try shell.run()
        shell.waitUntilExit()
        XCTAssertEqual(shell.terminationStatus, 0)

        for _ in 0..<100 {
            if case .connected = store.hookStatus { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard case .connected = store.hookStatus else { return XCTFail("The first prompt did not reach the store") }
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertTrue(store.statusLine.hasPrefix("Shell events: listening, hook reported at "), store.statusLine)
        XCTAssertTrue(defaults.bool(forKey: CommandsStore.hookWorksKey))
    }

    /// A command whose process the app stopped is listed in gray, without a toast; a
    /// failure in another shell (the one that found the port taken) stays a failure.
    @MainActor
    func testACommandTheAppStoppedIsListedAsStoppedWithoutAToast() throws {
        let suite = "lcc-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CommandsStore(socketPath: "/nonexistent", defaults: defaults)
        var forwarded: [CommandEvent] = []
        store.onEvent = { forwarded.append($0) }
        store.attributesStop = { $0.shellPID == 4242 }

        store.receive(CommandEvent(command: "python3 -m http.server 8765", exitCode: 143, durationSeconds: 70, shellPID: 4242))
        store.receive(CommandEvent(command: "python3 -m http.server 8765", exitCode: 1, durationSeconds: 2, shellPID: 5151))
        store.receive(CommandEvent(command: "npm test", exitCode: 0, durationSeconds: 12, shellPID: 4242))

        XCTAssertEqual(forwarded.map(\.stoppedByApp), [true, false, false])
        let stopped = try XCTUnwrap(store.records.last?.event)
        XCTAssertTrue(stopped.endedOnPurpose)
        XCTAssertNil(FlashAlertFactory.alert(for: stopped))
        XCTAssertNotNil(FlashAlertFactory.alert(for: store.records[1].event), "a real failure still alerts")
    }
}
