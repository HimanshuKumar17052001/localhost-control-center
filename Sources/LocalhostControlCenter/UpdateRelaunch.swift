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

    /// How long the app may take to quit, the new version to start, and how long it must
    /// then run to count as working.
    static let quitLimit: TimeInterval = 20
    static let startLimit: TimeInterval = 30
    static let steady: TimeInterval = 5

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
        if quit, open(app, [updatedFlag, current] + rest), runs(app) {
            discard(previous)
            return
        }
        do { try AppUpdater.swap(previous, app) } catch { return }
        // It never quit: it goes on running, from its own place again.
        if quit { _ = open(app, [undoneFlag, version] + rest) }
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
        opener.arguments = ["-n"]
        #if DEBUG
        if let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] { opener.arguments? += ["--env", "CFFIXED_USER_HOME=\(home)"] }
        #endif
        opener.arguments? += [app.path, "--args"] + arguments
        guard (try? opener.run()) != nil else { return false }
        opener.waitUntilExit()
        return opener.terminationStatus == 0
    }

    /// The new version started, and still runs a few seconds later.
    private static func runs(_ app: URL) -> Bool {
        // Read from the file: Bundle may still remember what was in this place before.
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")), let name = info["CFBundleExecutable"] as? String else { return false }
        let path = app.appendingPathComponent("Contents/MacOS/\(name)").path
        var pid: Int32?
        guard wait(startLimit, until: { pid = ProcessInfoReader.pid(running: path); return pid != nil }), let pid else { return false }
        return !wait(steady) { !ProcessControl.isAlive(pid: pid) }
    }

    /// The folder the old version was moved to holds nothing else.
    private static func discard(_ previous: URL) {
        try? FileManager.default.removeItem(at: previous.deletingLastPathComponent())
    }

    private static func wait(_ limit: TimeInterval, until done: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(limit)
        while Date() < deadline {
            if done() { return true }
            usleep(100_000)
        }
        return done()
    }
}
