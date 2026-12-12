import Darwin
import Foundation

public enum ProcessControlError: Error, Equatable, LocalizedError {
    /// pid 0, 1 (launchd) or negative values (process groups) are never signalled.
    case protectedPID(Int32)
    /// Refusing to signal this app's own process.
    case ownProcess
    /// ESRCH: the process has already exited.
    case alreadyGone
    /// EPERM: the process belongs to another user or is protected by the system.
    case notPermitted
    case unexpected(errno: Int32)

    public var errorDescription: String? {
        switch self {
        case .protectedPID(let pid):
            return "Refusing to signal protected pid \(pid)"
        case .ownProcess:
            return "Refusing to signal Localhost Control Center itself"
        case .alreadyGone:
            return "The process has already exited"
        case .notPermitted:
            return "Not permitted to signal this process (owned by another user or protected)"
        case .unexpected(let code):
            return "kill failed: \(String(cString: strerror(code)))"
        }
    }
}

public enum ProcessControl {
    /// Sends SIGTERM, or SIGKILL when `force` is true.
    @discardableResult
    public static func terminate(pid: Int32, force: Bool = false) -> Result<Void, ProcessControlError> {
        if let refusal = refusal(for: pid) {
            return .failure(refusal)
        }
        if Darwin.kill(pid, force ? SIGKILL : SIGTERM) == 0 {
            return .success(())
        }
        return .failure(mapErrno(errno))
    }

    /// True if a process with this pid exists, including processes we may not signal.
    public static func isAlive(pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if Darwin.kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    static func refusal(for pid: Int32) -> ProcessControlError? {
        if pid <= 1 { return .protectedPID(pid) }
        if pid == getpid() { return .ownProcess }
        return nil
    }

    static func mapErrno(_ code: Int32) -> ProcessControlError {
        switch code {
        case ESRCH: return .alreadyGone
        case EPERM: return .notPermitted
        default: return .unexpected(errno: code)
        }
    }
}

/// Decides whether the UI may offer to kill the process behind a port.
/// Container runtimes forward published ports through helper processes;
/// killing those breaks every container, so they are never offered.
public enum KillPolicy: Equatable, Sendable {
    case killable
    case managedByContainerRuntime
    /// A macOS system service (executable under /System/ or /usr/libexec/), such as
    /// ControlCenter, which serves AirPlay Receiver on :5000 and :7000. launchd starts
    /// these again right away, so killing one frees the port only for a moment.
    case systemService

    /// Executable locations that belong to macOS itself (read-only system volume).
    static let systemExecutablePrefixes = ["/System/", "/usr/libexec/"]

    /// macOS processes that listen on TCP ports and that launchd restarts.
    static let systemProcessNames: Set<String> = [
        "ControlCenter", "rapportd", "sharingd", "remoted", "AirPlayXPCHelper", "WiFiAgent",
        "identityservicesd", "mDNSResponder", "launchd", "UserEventAgent", "screensharingd"
    ]

    /// Lowercased process name prefixes of known port forwarders.
    static let runtimeNamePrefixes = [
        "com.docker.",          // com.docker.backend, com.docker.vpnkit, com.docker.proxy
        "vpnkit",               // vpnkit, vpnkit-bridge
        "docker-proxy",
        "dockerd",
        "orbstack",             // OrbStack, OrbStack Helper
        "limactl",              // Lima, Colima and Rancher Desktop host agent
        "colima",
        "gvproxy",              // Podman machine networking
        "podman",               // podman, podman-mac-helper
        "vfkit",
        "krunkit",
        "rancher desktop",
        "qemu-system-"
    ]

    /// Path fragments of runtime app bundles, matched against the command line.
    static let runtimeBundlePaths = [
        "/docker.app/contents/",
        "/orbstack.app/contents/",
        "/rancher desktop.app/contents/",
        "/podman desktop.app/contents/",
        // Lima/Colima ssh port forwards: ssh -F ~/.lima/<vm>/ssh.config ... -L ...
        "/.lima/",
        "/.colima/"
    ]

    public static func classify(processName: String, commandLine: String?) -> KillPolicy {
        let name = processName.lowercased()
        if runtimeNamePrefixes.contains(where: { name.hasPrefix($0) }) {
            return .managedByContainerRuntime
        }
        if let commandLine = commandLine?.lowercased() {
            if runtimeBundlePaths.contains(where: { commandLine.contains($0) }) {
                return .managedByContainerRuntime
            }
            // The executable is the first token; check its basename too, since lsof
            // and ps can disagree on the process name.
            let executable = commandLine.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
            let basename = (executable as NSString).lastPathComponent
            if !basename.isEmpty, runtimeNamePrefixes.contains(where: { basename.hasPrefix($0) }) {
                return .managedByContainerRuntime
            }
        }
        if let commandLine, isSystemExecutable(commandLine) {
            return .systemService
        }
        // Without a command line (ps could not read it), known macOS daemons by name.
        if commandLine?.isEmpty ?? true, systemProcessNames.contains(processName) {
            return .systemService
        }
        return .killable
    }

    /// True when the command line starts with a path on the macOS system volume.
    /// /System/Volumes/ holds the data volume (e.g. /System/Volumes/Data/Users/...), so it does not count.
    static func isSystemExecutable(_ commandLine: String) -> Bool {
        if commandLine.hasPrefix("/System/Volumes/") { return false }
        return systemExecutablePrefixes.contains { commandLine.hasPrefix($0) }
    }
}

/// What to do once the port list has been refreshed after a kill signal.
public enum KillFollowUp: Equatable, Sendable {
    /// The process exited or no longer listens. Nothing more to offer.
    case done
    /// Still alive and listening after SIGTERM: offer Force Kill (SIGKILL).
    case offerForceKill
    /// Still alive and listening even after SIGKILL.
    case stillRunningAfterForceKill

    /// Force Kill is offered only when the pid is both alive and still listening.
    /// A pid that is gone, or a zombie that already released its socket, needs nothing more.
    public static func evaluate(
        pid: Int32,
        force: Bool,
        listeningPIDs: Set<Int32>,
        isAlive: (Int32) -> Bool = ProcessControl.isAlive
    ) -> KillFollowUp {
        guard listeningPIDs.contains(pid), isAlive(pid) else { return .done }
        return force ? .stillRunningAfterForceKill : .offerForceKill
    }
}
