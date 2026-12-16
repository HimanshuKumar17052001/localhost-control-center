import Foundation
import LCCCore

/// The last step of an update. The app can't open its own replacement, since it has to end
/// first, so the old version's program stays for a moment as a helper without a window
/// (`--finish-update`): it waits for the app to quit, opens the new version, and sees that
/// it runs. If it does not, the old version goes back in place and opens again.
enum UpdateRelaunch {
    static let finishFlag = "--finish-update"
    static let updatedFlag = "--updated-from"
    static let undoneFlag = "--update-undone"

    /// How long the app may take to quit, and the new version to start. It says that it
    /// works once it has run for `steady` seconds, or when it is quit before that.
    static let quitLimit: TimeInterval = 20
    static let startLimit: TimeInterval = 30
    static let steady: TimeInterval = 5
    /// The file that says so, beside the old version.
    private static let marker = "started"
    private static let markerFlag = "--update-marker"

    /// Starts the helper from `previous`, the old version where it was moved to.
    static func start(app: URL, previous: URL, from current: String, to version: String) throws {
        let helper = Process()
        helper.executableURL = try executable(of: previous)
        helper.arguments = [finishFlag, String(getpid()), app.path, previous.path, current, version]
        #if DEBUG
        // An isolated test copy starts its replacement with the same home and settings.
        helper.arguments? += CommandLine.arguments.dropFirst().filter { $0 != "--open-panel" }
        #endif
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
    }

    /// What the helper does. `arguments` is the whole command line.
    static func finish(_ arguments: [String]) {
        guard arguments.count >= 7, let pid = Int32(arguments[2]) else { return }
        let (app, previous) = (URL(fileURLWithPath: arguments[3]), URL(fileURLWithPath: arguments[4]))
        let (current, version, rest) = (arguments[5], arguments[6], Array(arguments.dropFirst(7)))
        let quit = wait(quitLimit) { !ProcessControl.isAlive(pid: pid) }
        let started = previous.deletingLastPathComponent().appendingPathComponent(marker)
        if quit, open(app, [updatedFlag, current, markerFlag, started.path] + rest), runs(app, started) {
            discard(previous)
            return
        }
        do { try AppUpdater.swap(previous, app) } catch { return }
        // It has not quit yet: it goes on, from its own place again. Should it end after all
        // (the Mac slept meanwhile), it is opened again.
        guard quit || wait(10 * 60, until: { !ProcessControl.isAlive(pid: pid) }) else { return discard(previous) }
        _ = open(app, [undoneFlag, version, markerFlag, started.path] + rest)
        // It reads what was handed over in its first moments.
        sleep(15)
        discard(previous)
    }

    // MARK: - Private

    private static func executable(of app: URL) throws -> URL {
        guard let url = Bundle(url: app)?.executableURL else { throw AppUpdater.Problem.replace("the app has no program") }
        return url
    }

    private static func open(_ app: URL, _ arguments: [String]) -> Bool {
        let opener = Process()
        opener.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // In the background: someone may be typing in another app.
        opener.arguments = ["-n", "-g"]
        #if DEBUG
        if let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] { opener.arguments? += ["--env", "CFFIXED_USER_HOME=\(home)"] }
        #endif
        opener.arguments? += [app.path, "--args"] + arguments
        guard (try? opener.run()) != nil else { return false }
        opener.waitUntilExit()
        return opener.terminationStatus == 0
    }

    /// The new version started and works. One that ends without a word did not; one that
    /// still runs at the limit does, even if it never said so.
    private static func runs(_ app: URL, _ started: URL) -> Bool {
        // Read from the file: Bundle may still remember what was in this place before.
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")), let name = info["CFBundleExecutable"] as? String else { return false }
        let path = app.appendingPathComponent("Contents/MacOS/\(name)").path
        func said() -> Bool { FileManager.default.fileExists(atPath: started.path) }
        var pid: Int32?
        guard wait(startLimit, until: { pid = ProcessInfoReader.pid(running: path); return pid != nil || said() }) else { return false }
        guard let pid else { return true }
        _ = wait(startLimit) { said() || !ProcessControl.isAlive(pid: pid) }
        return said() || ProcessControl.isAlive(pid: pid)
    }

    // MARK: - In the new version

    @MainActor private static var markerPath: String?

    /// What the old version left for this one.
    static var handover: Handover? {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: markerFlag), arguments.indices.contains(flag + 1) else { return nil }
        return Handover.read(from: URL(fileURLWithPath: arguments[flag + 1]).deletingLastPathComponent())
    }

    /// Says that it works, after a few seconds of doing so.
    @MainActor
    static func confirm() {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: markerFlag), arguments.indices.contains(flag + 1), (arguments[flag + 1] as NSString).lastPathComponent == marker else { return }
        markerPath = arguments[flag + 1]
        DispatchQueue.main.asyncAfter(deadline: .now() + steady) { confirmNow() }
    }

    @MainActor
    static func confirmNow() {
        if let markerPath { FileManager.default.createFile(atPath: markerPath, contents: nil) }
        markerPath = nil
    }

    /// The folder the old version was moved to holds nothing else.
    private static func discard(_ previous: URL) {
        try? FileManager.default.removeItem(at: previous.deletingLastPathComponent())
    }

    /// By a clock that stands still while the Mac sleeps.
    private static func wait(_ limit: TimeInterval, until done: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + limit
        while ProcessInfo.processInfo.systemUptime < deadline {
            if done() { return true }
            usleep(100_000)
        }
        return done()
    }
}
