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
}

final class ProcessControlTests: XCTestCase {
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
