import Foundation
import LCCCore
import XCTest
@testable import LocalhostControlCenter

final class ListenerStopTests: XCTestCase {
    @MainActor
    func testFailedScanRetainsLastKnownRowsUntilRecovery() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = directory.appendingPathComponent("lsof.txt")
        let store = PortsStore(containers: ContainersStore(), bookPath: directory.appendingPathComponent("ports.json").path) {
            LsofParser.parse(try String(contentsOf: fixture, encoding: .utf8))
        }
        try "p\(getpid())\ncfixture\nn127.0.0.1:3000\n".write(to: fixture, atomically: true, encoding: .utf8)
        await store.refresh()
        let original = store.ports
        XCTAssertEqual(original.map(\.port), [3000])
        try FileManager.default.removeItem(at: fixture)
        await store.refresh()
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(store.ports, original)
        try "".write(to: fixture, atomically: true, encoding: .utf8)
        await store.refresh()
        XCTAssertNil(store.lastError)
        XCTAssertTrue(store.ports.isEmpty)
    }

    @MainActor
    func testStopChecksTheSelectedListenerAndDeliversSIGTERM() async throws {
        try await withListener(ignoresTerm: false) { store, child, target in
            let stale = ListenerTarget(pid: target.pid, port: target.port, startedAt: target.startedAt.addingTimeInterval(-0.1))
            let refused = await store.stopHolder(stale)
            XCTAssertEqual(refused, .failed(ProcessControlError.listenerChanged.localizedDescription))
            XCTAssertTrue(child.isRunning)
            XCTAssertTrue(store.stubbornTargets.isEmpty)

            let stopped = await store.stopHolder(target)
            XCTAssertEqual(stopped, .stopped(stillHeldBy: nil))
            child.waitUntilExit()
            XCTAssertEqual(child.terminationStatus, SIGTERM)
        }
    }

    @MainActor
    func testOnlyTheListenerThatIgnoredSIGTERMCanBeForceKilled() async throws {
        try await withListener(ignoresTerm: true) { store, child, target in
            let premature = await store.stopHolder(target, force: true)
            guard case .failed = premature else { return XCTFail("Force Kill was available before Stop") }
            XCTAssertTrue(child.isRunning)

            let firstStop = await store.stopHolder(target)
            XCTAssertEqual(firstStop, .stillRunning)
            XCTAssertEqual(store.stubbornTargets, [target])

            let replacement = ListenerTarget(pid: target.pid, port: target.port, startedAt: target.startedAt.addingTimeInterval(0.1))
            let refused = await store.stopHolder(replacement, force: true)
            guard case .failed = refused else { return XCTFail("Force Kill followed a reused PID") }
            XCTAssertTrue(child.isRunning)
            let stopped = await store.stopHolder(target, force: true)
            XCTAssertEqual(stopped, .stopped(stillHeldBy: nil))
            child.waitUntilExit()
            XCTAssertEqual(child.terminationStatus, SIGKILL)
            XCTAssertTrue(store.stubbornTargets.isEmpty)
        }
    }

    /// End to end: a server started from a real shell is stopped here. That shell's
    /// report of its command ending (exit 143) is put down to the stop; a failure in
    /// another shell is not.
    @MainActor
    func testTheShellOfAServerStoppedHereIsToldApartFromOtherShells() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PortsStore(containers: ContainersStore(), bookPath: directory.appendingPathComponent("ports.json").path)
        let input = Pipe()
        let output = Pipe()
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // The print after python keeps zsh as the server's parent, as in a terminal tab.
        shell.arguments = ["-f", "-c", #"/usr/bin/python3 -I -S -c "$1"; print -r -- "status:$?""#, "zsh", """
            import signal, socket, sys
            signal.alarm(30)
            with socket.socket() as listener:
                listener.bind(("127.0.0.1", 0))
                listener.listen()
                print(listener.getsockname()[1], flush=True)
                sys.stdin.read(1)
            """]
        shell.standardInput = input
        shell.standardOutput = output
        try shell.run()
        defer {
            try? input.fileHandleForWriting.close()
            shell.waitUntilExit()
        }
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        let port = try XCTUnwrap(UInt16(line.trimmingCharacters(in: .whitespacesAndNewlines)))
        await store.refresh()
        let row = try XCTUnwrap(store.ports.first { $0.port == port })
        XCTAssertNotEqual(row.pid, shell.processIdentifier, "the server runs under the shell")

        let stopped = await store.stopHolder(try XCTUnwrap(row.stopTarget))
        XCTAssertEqual(stopped, .stopped(stillHeldBy: nil))
        let rest = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(rest.contains("status:143"), rest)

        let shellPID = Int(shell.processIdentifier)
        XCTAssertTrue(store.stopExplains(CommandEvent(command: "python3 server", exitCode: 143, durationSeconds: 3, shellPID: shellPID)))
        XCTAssertFalse(store.stopExplains(CommandEvent(command: "python3 server", exitCode: 1, durationSeconds: 0.2, shellPID: 999_999)))
        XCTAssertFalse(store.stopExplains(CommandEvent(command: "python3 server", exitCode: 143, durationSeconds: 3, shellPID: shellPID,
                                                       finishedAt: Date().addingTimeInterval(30))))
    }

    /// A child owned by this test binds a kernel-assigned loopback port. Closing
    /// stdin releases it even when the test fails and the child ignores SIGTERM.
    @MainActor
    private func withListener(
        ignoresTerm: Bool, body: (PortsStore, Process, ListenerTarget) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PortsStore(containers: ContainersStore(), bookPath: directory.appendingPathComponent("ports.json").path)
        let input = Pipe()
        let output = Pipe()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-I", "-S", "-c", """
            import signal, socket, sys
            signal.alarm(30)
            if sys.argv[1] == "ignore":
                signal.signal(signal.SIGTERM, signal.SIG_IGN)
            with socket.socket() as listener:
                listener.bind(("127.0.0.1", 0))
                listener.listen()
                print(listener.getsockname()[1], flush=True)
                sys.stdin.read(1)
            """, ignoresTerm ? "ignore" : "default"]
        child.standardInput = input
        child.standardOutput = output
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            child.waitUntilExit()
        }
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        let port = try XCTUnwrap(UInt16(line.trimmingCharacters(in: .whitespacesAndNewlines)))
        await store.refresh()
        let row = try XCTUnwrap(store.ports.first { $0.pid == child.processIdentifier && $0.port == port })
        try await body(store, child, XCTUnwrap(row.stopTarget))
    }
}
