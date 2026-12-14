import XCTest
@testable import LCCCore

final class KillPolicyTests: XCTestCase {
    func testContainerRuntimeForwardersAreNotKillable() {
        let managed = [
            "com.docker.backend",
            "com.docker.backe",      // truncated by the kernel's 16 byte name limit
            "com.docker.vpnkit",
            "vpnkit-bridge",
            "docker-proxy",
            "OrbStack Helper",
            "OrbStack",
            "limactl",
            "gvproxy",
            "podman",
            "colima"
        ]
        for name in managed {
            XCTAssertEqual(KillPolicy.classify(processName: name, commandLine: nil), .managedByContainerRuntime, name)
        }
    }

    func testKnownDaemonsWithoutCommandLineAreSystemServices() {
        XCTAssertEqual(KillPolicy.classify(processName: "ControlCenter", commandLine: nil), .systemService)
        XCTAssertEqual(KillPolicy.classify(processName: "rapportd", commandLine: ""), .systemService)
        XCTAssertEqual(KillPolicy.classify(processName: "node", commandLine: nil), .killable)
    }

    func testDeveloperProcessesAreKillable() {
        for name in ["node", "postgres", "Python", "ruby", "java", "redis-server", "Code Helper", "rails"] {
            XCTAssertEqual(KillPolicy.classify(processName: name, commandLine: nil), .killable, name)
        }
    }

    func testCommandLineIdentifiesRuntimeBundles() {
        XCTAssertEqual(
            KillPolicy.classify(
                processName: "backend",
                commandLine: "/Applications/Docker.app/Contents/MacOS/com.docker.backend services"
            ),
            .managedByContainerRuntime
        )
        XCTAssertEqual(
            KillPolicy.classify(
                processName: "Helper",
                commandLine: "/Applications/OrbStack.app/Contents/MacOS/OrbStack Helper vmgr -build-id 1"
            ),
            .managedByContainerRuntime
        )
        XCTAssertEqual(
            KillPolicy.classify(processName: "ssh", commandLine: "/opt/homebrew/bin/limactl hostagent --pidfile x colima"),
            .managedByContainerRuntime
        )
    }

    func testArgumentsMentioningRuntimesDoNotMatch() {
        XCTAssertEqual(
            KillPolicy.classify(processName: "node", commandLine: "node server.js --label podman --docker"),
            .killable
        )
    }

    func testMacOSSystemExecutablesAreSystemServices() {
        XCTAssertEqual(
            KillPolicy.classify(
                processName: "ControlCenter",
                commandLine: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter"
            ),
            .systemService
        )
        XCTAssertEqual(KillPolicy.classify(processName: "rapportd", commandLine: "/usr/libexec/rapportd"), .systemService)
    }

    func testUserExecutablesOutsideTheSystemVolumeAreKillable() {
        let commandLines = [
            "/System/Volumes/Data/Users/me/bin/devserver --port 5000",
            "/usr/bin/python3 -m http.server 8000",
            "/opt/homebrew/bin/redis-server *:6379",
            "/Applications/Xcode.app/Contents/Developer/usr/bin/python3 app.py",
            "python3 -m http.server"
        ]
        for commandLine in commandLines {
            XCTAssertEqual(KillPolicy.classify(processName: "server", commandLine: commandLine), .killable, commandLine)
        }
        // Without a command line only known macOS daemon names count as system services.
        XCTAssertEqual(KillPolicy.classify(processName: "server", commandLine: nil), .killable)
    }
}

final class KillFollowUpTests: XCTestCase {
    func testOffersForceKillOnlyWhenAliveAndStillListening() {
        XCTAssertEqual(KillFollowUp.evaluate(pid: 42, force: false, listeningPIDs: [42, 7], isAlive: { _ in true }), .offerForceKill)
        XCTAssertEqual(KillFollowUp.evaluate(pid: 42, force: true, listeningPIDs: [42], isAlive: { _ in true }), .stillRunningAfterForceKill)
    }

    func testGoneOrNotListeningIsDone() {
        // Exited, but the last scan still lists it (e.g. the refresh failed).
        XCTAssertEqual(KillFollowUp.evaluate(pid: 42, force: false, listeningPIDs: [42], isAlive: { _ in false }), .done)
        // A zombie or a process that closed its socket and is shutting down.
        XCTAssertEqual(KillFollowUp.evaluate(pid: 42, force: false, listeningPIDs: [7], isAlive: { _ in true }), .done)
        XCTAssertEqual(KillFollowUp.evaluate(pid: 42, force: true, listeningPIDs: [], isAlive: { _ in true }), .done)
    }

    func testDefaultLivenessCheckUsesTheRealProcessTable() {
        XCTAssertEqual(KillFollowUp.evaluate(pid: getpid(), force: false, listeningPIDs: [getpid()]), .offerForceKill)
        XCTAssertEqual(KillFollowUp.evaluate(pid: 0, force: false, listeningPIDs: [0]), .done)
    }
}

final class ProcessControlTests: XCTestCase {
    func testStopRechecksOwnerPortAndPolicy() {
        let start = Date()
        let target = ListenerTarget(pid: 42001, port: 5432, startedAt: start)
        var row = ListeningPort(pid: target.pid, processName: "ssh", port: target.port, addresses: ["*"], commandLine: "/usr/bin/ssh -L 5432:localhost:5432 host")
        var process: ProcessBSDInfo? = ProcessBSDInfo(ppid: 1, uid: 501, startedAt: start, hasTerminal: true)
        func refusal(containers: [DockerContainer] = []) -> ProcessControlError? {
            ProcessControl.refusal(toStop: target, listeners: [row], containers: containers, info: { _ in process }, ownUID: 501)
        }

        XCTAssertNil(refusal())
        let db = DockerContainer(id: "db", names: ["/db"], image: "postgres", state: .running, status: "Up",
                                 ports: [DockerPort(privatePort: 5432, publicPort: 5432)])
        XCTAssertEqual(refusal(containers: [db]), .notPermitted)
        process?.uid = 502
        XCTAssertEqual(refusal(), .notPermitted)
        process?.uid = 501
        row.port = 5433
        XCTAssertEqual(refusal(), .listenerChanged)
        row.port = target.port
        row.commandLine = "/System/Library/CoreServices/ControlCenter"
        XCTAssertEqual(refusal(), .notPermitted)
        row.commandLine = nil
        XCTAssertEqual(refusal(), .cannotVerify)
        row.commandLine = "/usr/bin/ssh"
        process = nil
        XCTAssertEqual(refusal(), .cannotVerify)
    }

    func testRefusesProtectedAndOwnPids() {
        XCTAssertEqual(ProcessControl.terminate(pid: 0).failure, .protectedPID(0))
        XCTAssertEqual(ProcessControl.terminate(pid: 1, force: true).failure, .protectedPID(1))
        XCTAssertEqual(ProcessControl.terminate(pid: -1).failure, .protectedPID(-1))
        XCTAssertEqual(ProcessControl.terminate(pid: getpid()).failure, .ownProcess)
    }

    func testIsAlive() {
        XCTAssertTrue(ProcessControl.isAlive(pid: getpid()))
        XCTAssertFalse(ProcessControl.isAlive(pid: 0))
        XCTAssertFalse(ProcessControl.isAlive(pid: -42))
    }

    func testErrnoMapping() {
        XCTAssertEqual(ProcessControl.mapErrno(ESRCH), .alreadyGone)
        XCTAssertEqual(ProcessControl.mapErrno(EPERM), .notPermitted)
        XCTAssertEqual(ProcessControl.mapErrno(EINVAL), .unexpected(errno: EINVAL))
        XCTAssertFalse(ProcessControlError.notPermitted.localizedDescription.isEmpty)
    }

    func testTerminatesChildProcessThenReportsAlreadyGone() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        let pid = child.processIdentifier
        XCTAssertTrue(ProcessControl.isAlive(pid: pid))

        XCTAssertNil(ProcessControl.terminate(pid: pid).failure)
        child.waitUntilExit()
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        XCTAssertEqual(child.terminationStatus, SIGTERM)

        XCTAssertFalse(ProcessControl.isAlive(pid: pid))
        XCTAssertEqual(ProcessControl.terminate(pid: pid).failure, .alreadyGone)
    }
}

extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
