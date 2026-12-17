import AppKit
import Foundation
import LCCCore
import ServiceManagement

/// `LocalhostControlCenter --diagnose`: prints what the app would see (screens and
/// notch geometry, listening ports, Docker socket, event socket and hook) and
/// returns. Creates no windows and no status item. Every probe reports its
/// failure instead of crashing, because sandboxes commonly block lsof and Docker.
enum Diagnose {
    @MainActor
    static func run() {
        print("Localhost Control Center diagnostics")
        print(String(repeating: "=", count: 36))
        item("Version", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unbundled build")
        item("Bundle id", Bundle.main.bundleIdentifier ?? "none (not running from the .app bundle)")
        item("Executable", Bundle.main.executablePath ?? CommandLine.arguments.first ?? "?")
        item("macOS", ProcessInfo.processInfo.operatingSystemVersionString)
        item("pid", String(getpid()))

        reportScreens()
        reportPorts()
        reportDocker()
        reportKube()
        reportAWS()
        reportEvents()
        reportSettings()
        print("")
        print("Done.")
    }

    // MARK: - Sections

    @MainActor
    private static func reportScreens() {
        section("Screens and notch geometry")
        // A bundled app registers with the window server on first NSScreen access and
        // aborts if there is no GUI session (ssh, sandboxed shells), so check first.
        guard CGSessionCopyCurrentDictionary() != nil else {
            print("  No window server session (ssh or sandboxed shell), so screens cannot be queried.")
            print("  The panel would use a \(describe(ScreenGeometry.fallback.screenFrame)) fallback with a fake notch.")
            return
        }
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            print("  No screens reported (no window server connection?). The panel would use a \(describe(ScreenGeometry.fallback.screenFrame)) fallback.")
            return
        }
        let target = ScreenGeometry.targetScreen()
        for (index, screen) in screens.enumerated() {
            let geometry = ScreenGeometry.geometry(for: screen)
            let marker = screen == target ? "  <- notch panel screen" : ""
            print("  [\(index)] \(screen.localizedName)\(marker)")
            item("frame", describe(screen.frame), indent: 6)
            item("visibleFrame", describe(screen.visibleFrame), indent: 6)
            item("backingScaleFactor", number(screen.backingScaleFactor), indent: 6)
            item("safeAreaInsets.top", number(screen.safeAreaInsets.top), indent: 6)
            item("auxiliaryTopLeftArea.width", screen.auxiliaryTopLeftArea.map { number($0.width) } ?? "nil", indent: 6)
            item("auxiliaryTopRightArea.width", screen.auxiliaryTopRightArea.map { number($0.width) } ?? "nil", indent: 6)
            item("menu bar height", number(ScreenGeometry.menuBarHeight(of: screen)), indent: 6)
            item("hasNotch", geometry.hasNotch ? "yes" : "no (the app draws one)", indent: 6)
            item("notchRect", describe(geometry.notchRect), indent: 6)
            let g = SilhouetteTargets.Geometry(
                notchWidth: geometry.notchWidth, notchHeight: geometry.notchHeight,
                menuBarHeight: geometry.menuBarHeight, wing: NotchLayout.wing, flare: NotchLayout.flare
            )
            let window = geometry.expandedFrame(size: NotchLayout.windowSize)
            let panel = SilhouetteTargets.expanded(g, width: NotchLayout.panelWidth, contentHeight: 300).hitRects(windowFrame: window)
            item("notch window (fixed)", describe(window), indent: 6)
            item("collapsed strip", "\(describe(SilhouetteTargets.collapsed(g).hitRects(windowFrame: window).first ?? .zero)) (wings \(number(NotchLayout.wing))pt per side)", indent: 6)
            if let body = panel.last {
                item("panel body (300pt content)", describe(body), indent: 6)
                item("panel center - notch center", number(body.midX - geometry.notchRect.midX), indent: 6)
                item("panel body starts below menu bar by", number(g.bodyTop - geometry.menuBarHeight), indent: 6)
            }
        }
    }

    private static func reportPorts() {
        section("Listening TCP ports (\(PortScanner.lsofPath) \(PortScanner.lsofArguments.joined(separator: " ")))")
        do {
            let ports = try PortScanner(timeout: 3).scan()
            item("count", String(ports.count))
            if ports.isEmpty {
                print("  lsof reported no listeners. Inside an OS sandbox lsof can return nothing.")
            }
            let ownPID = getpid()
            for port in ports.prefix(50) {
                let lan = port.isExposedToNetwork ? " LAN" : ""
                let action: String
                switch PortContainerMatcher.action(for: port, containers: [], ownPID: ownPID) {
                case .kill: action = "killable"
                case .stopContainer(_, let name): action = "container \(name)"
                case .managedByContainerRuntime: action = "managed by container runtime"
                case .systemService(let label, _): action = "macOS system service: \(label)"
                case .otherUser(let user): action = "run by \(user), not stoppable here"
                case .protected: action = "protected"
                }
                print("  :\(port.port)  pid \(port.pid)  \(port.processName)  [\(port.addresses.joined(separator: ", "))]\(lan)  (\(action))")
            }
            if ports.count > 50 {
                print("  ... and \(ports.count - 50) more")
            }
        } catch {
            item("error", error.localizedDescription)
        }
    }

    private static func reportDocker() {
        section("Docker / OrbStack")
        let override = UserDefaults.standard.string(forKey: ContainersStore.socketOverrideKey)
        item("socket override (dockerSocketPath)", override ?? "not set")
        let locator = DockerSocketLocator()
        print("  Candidates in priority order:")
        for candidate in locator.candidates(override: override) {
            print("    \(candidateState(candidate.path, isSocket: locator.isSocket))  \(candidate.path)  (\(candidate.sourceDescription))")
        }
        let existing = locator.existingCandidates(override: override)
        guard !existing.isEmpty else {
            item("result", "Docker not running or socket not found")
            return
        }

        // Same selection as the app: a socket nobody answers on is skipped for the next one.
        let selection = waitFor(timeout: 8) {
            await DockerSocketSelection.firstAnswering(existing) { candidate in
                try await DockerClient(socketPath: candidate.path, timeout: 3).listContainers(all: true)
            }
        }
        guard case .success(let outcome?) = selection else {
            item("listContainers", "timed out")
            return
        }
        item("using", "\(outcome.candidate.path) (\(outcome.candidate.sourceDescription))")
        switch outcome.result {
        case .failure(let error):
            item("listContainers", "error: \(ContainersStore.describe(error))")
        case .success(let containers):
            item("listContainers", "\(containers.count) containers")
            for container in ContainerOverview.sorted(containers).prefix(30) {
                let ports = container.publishedPortsLabel ?? ""
                print("    \(container.displayName)  \(container.state.rawValue)  \"\(container.status)\"  \(ports)")
            }
        }
    }

    private static func reportKube() {
        section("kubectl")
        let paths = KubeConfig.paths(kubeconfigEnv: ProcessInfo.processInfo.environment["KUBECONFIG"])
        item("kubeconfig", paths.map { Formatting.shortenPath($0) }.joined(separator: ":"))
        guard let config = KubeConfig.load(paths: paths) else {
            item("result", "no kubeconfig found")
            return
        }
        item("current context", config.currentContext.map { "\($0.name) · \($0.effectiveNamespace)" } ?? "none")
        item("contexts", String(config.contexts.count))
        let production = UserDefaults.standard.stringArray(forKey: KubeStore.productionKey) ?? []
        item("marked as production", production.isEmpty ? "none" : production.joined(separator: ", "))
        item("kubectl", KubeStore.kubectlPath() ?? "not found")
    }

    /// Profile names and expiry times only; no keys or tokens are printed.
    private static func reportAWS() {
        section("AWS")
        let aws = (NSHomeDirectory() as NSString).appendingPathComponent(".aws")
        let read: (String) -> String? = { name in
            FileManager.default.contents(atPath: (aws as NSString).appendingPathComponent(name)).map { String(decoding: $0, as: UTF8.self) }
        }
        let config = read("config").map(AWSConfigParser.parseConfig) ?? [:]
        let credentials = read("credentials").map(AWSConfigParser.parseCredentials) ?? [:]
        guard !config.isEmpty || !credentials.isEmpty else {
            item("result", "no ~/.aws/config or ~/.aws/credentials")
            return
        }
        let environment = ProcessInfo.processInfo.environment
        let profile = environment["AWS_PROFILE"] ?? environment["AWS_DEFAULT_PROFILE"] ?? "default"
        item("profiles", Set(config.keys).union(credentials.keys).sorted().joined(separator: ", "))
        item("active profile (this shell)", profile)
    }

    private static func reportEvents() {
        section("Shell command events")
        let socketPath = AppPaths.eventSocketPath
        item("event socket", socketPath)
        item("path length", "\(socketPath.utf8.count) of \(EventSocketServer.maxPathBytes) bytes")
        item("socket file", socketFileState(socketPath))

        let source = HookInstaller.sourceURL()
        item("bundled hook", source?.path ?? "not found")
        let installedPath = AppPaths.installedHookPath
        if FileManager.default.fileExists(atPath: installedPath) {
            let current = HookSetup.isInstalled(source, at: installedPath)
            item("installed hook", "\(installedPath) (\(current ? "up to date" : "differs from the bundled copy; the app updates it on launch"))")
        } else {
            item("installed hook", "not installed yet (the app installs it on launch)")
        }
        item("~/.zshrc sources the hook", zshrcState())
        item("setup line", HookSetup.zshrcLine)
    }

    private static func reportSettings() {
        section("Settings")
        item("git (for Worktrees)", GitTool.find()?.path ?? "not found")
        let defaults = UserDefaults.standard
        let sounds = defaults.object(forKey: AlertCenter.playSoundsKey) as? Bool ?? true
        item("playSounds", sounds ? "on" : "off")
        if Bundle.main.bundleIdentifier != nil {
            let status: String
            switch SMAppService.mainApp.status {
            case .enabled: status = "enabled"
            case .requiresApproval: status = "requires approval in System Settings"
            case .notRegistered: status = "off"
            case .notFound: status = "not found"
            @unknown default: status = "unknown"
            }
            item("launch at login", status)
        } else {
            item("launch at login", "unavailable when unbundled")
        }
    }

    // MARK: - Helpers

    /// "socket", "missing", "not a socket" or the stat() error (e.g. blocked by a sandbox).
    private static func candidateState(_ path: String, isSocket: (String) -> Bool) -> String {
        if isSocket(path) { return "socket      " }
        var info = stat()
        if stat(path, &info) == 0 { return "not a socket" }
        let code = errno
        if code == ENOENT || code == ENOTDIR { return "missing     " }
        return "no access (\(String(cString: strerror(code))))"
    }

    private static func socketFileState(_ path: String) -> String {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            return "absent (no app instance is listening)"
        }
        if (info.st_mode & S_IFMT) == S_IFSOCK {
            return "present (an app instance is probably listening)"
        }
        return "a non-socket file is in the way"
    }

    private static func zshrcState() -> String {
        let path = (NSHomeDirectory() as NSString).appendingPathComponent(".zshrc")
        let zdotdir = ZshrcEditor.zdotdirIsSet() ? " (~/.zshenv sets ZDOTDIR, so zsh may read another .zshrc)" : ""
        switch ZshrcEditor.state(of: path) {
        case .missing: return "no ~/.zshrc" + zdotdir
        case .notSetUp: return "no" + zdotdir
        case .setUp: return "yes" + zdotdir
        case .otherLine(let lines): return "no, but a line mentions the hook in another form (\(ZshrcEditor.describe(lines)))" + zdotdir
        case .problem(let reason): return reason
        }
    }

    /// Runs async work from this synchronous report. Returns nil on timeout.
    private static func waitFor<T: Sendable>(
        timeout: TimeInterval,
        _ operation: @escaping @Sendable () async throws -> T
    ) -> Result<T, Error>? {
        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                box.set(.success(try await operation()))
            } catch {
                box.set(.failure(error))
            }
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else { return nil }
        return box.get()
    }

    private static func section(_ title: String) {
        print("")
        print(title)
        print(String(repeating: "-", count: min(title.count, 72)))
    }

    private static func item(_ key: String, _ value: String, indent: Int = 2) {
        print("\(String(repeating: " ", count: indent))\(key): \(value)")
    }

    private static func describe(_ rect: CGRect) -> String {
        "x \(number(rect.minX)), y \(number(rect.minY)), w \(number(rect.width)), h \(number(rect.height))"
    }

    private static func number(_ value: CGFloat) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", Double(value))
    }
}

private final class ResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<T, Error>?

    func set(_ result: Result<T, Error>) {
        lock.lock()
        value = result
        lock.unlock()
    }

    func get() -> Result<T, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
