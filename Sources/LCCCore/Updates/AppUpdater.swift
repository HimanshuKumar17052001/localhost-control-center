import CryptoKit
import Foundation
import Security

/// Replaces the app with a newer version, without a terminal or admin rights.
///
/// It downloads the disk image `brew` would install and compares it with the checksum the
/// Homebrew tap pins. The tap pins one only after checking that the image was built by the
/// app's own release workflow. Then the app inside is checked, and the two bundles change
/// places in one step, so there is never half an app on disk. The old version is kept until
/// the new one runs (see UpdateRelaunch).
public enum AppUpdater {
    public enum Problem: LocalizedError, Equatable {
        case notAnApp
        case diskImage
        case notWritable(String)
        case download(String)
        case checksum
        case unpack(String)
        case wrongApp(String)
        case replace(String)

        public var errorDescription: String? {
            switch self {
            case .notAnApp: return "This copy does not run from an app, so it can't replace itself."
            case .diskImage: return "Move the app to Applications first. This copy can't be replaced where it is."
            case .notWritable(let folder): return "Your account can't change apps in \(folder)."
            case .download(let reason): return "The download did not finish: \(reason)"
            case .checksum: return "The download does not match the published checksum, so it was thrown away."
            case .unpack(let reason): return "The download could not be opened: \(reason)"
            case .wrongApp(let reason): return "The download is not the expected app (\(reason)), so it was thrown away."
            case .replace(let reason): return "The app could not be replaced: \(reason). The version you have is unchanged."
            }
        }
    }

    /// The disk image of one version, with the checksum it must have.
    public struct Package: Equatable, Sendable {
        public var version: AppVersion
        public var url: URL
        public var sha256: String

        public init(version: AppVersion, url: URL, sha256: String) {
            self.version = version
            self.url = url
            self.sha256 = sha256
        }
    }

    public static let caskURL = URL(string: "https://raw.githubusercontent.com/HimanshuKumar17052001/homebrew-tap/main/Casks/localhost-control-center.rb")!
    static let appName = "LocalhostControlCenter"
    private static let mountName = "image"

    static func imageName(_ version: AppVersion) -> String { "\(appName)-\(version).dmg" }

    /// Version and checksum from the tap's cask. The address is the release's own and never
    /// read from the file.
    public static func parseCask(_ text: String, folder: URL? = nil) -> Package? {
        func value(_ pattern: String) -> String? {
            guard let range = text.range(of: "(?m)^ *" + pattern, options: .regularExpression) else { return nil }
            return text[range].split(separator: "\"").dropFirst().first.map(String.init)
        }
        guard let version = value(#"version "[0-9.]+"$"#).flatMap(AppVersion.init), let sum = value(#"sha256 "[0-9a-f]{64}"$"#) else { return nil }
        let release = URL(string: "https://github.com/\(UpdateCheck.repository)/releases/download/v\(version)/")!
        return Package(version: version, url: (folder ?? release).appendingPathComponent(imageName(version)), sha256: sum)
    }

    /// The package the tap offers now. `testFolder` stands in for the tap and the release:
    /// a local folder with `cask.rb` and the image.
    public static func fetchPackage(testFolder: URL? = nil, session: URLSession = .shared) async throws -> Package? {
        let url = testFolder?.appendingPathComponent("cask.rb") ?? caskURL
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        let (data, response) = try await session.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw UpdateCheck.Failure.badResponse(status) }
        return parseCask(String(decoding: data, as: UTF8.self), folder: testFolder)
    }

    // MARK: - Steps

    /// The bundle to replace, when this copy can replace itself.
    public static func target(bundlePath: String = Bundle.main.bundlePath) throws -> URL {
        let url = URL(fileURLWithPath: bundlePath)
        guard url.pathExtension == "app" else { throw Problem.notAnApp }
        // macOS runs a quarantined app that was never moved from a hidden read-only copy.
        guard !bundlePath.contains("/AppTranslocation/"), !bundlePath.hasPrefix("/Volumes/") else { throw Problem.diskImage }
        let parent = url.deletingLastPathComponent().path
        guard access(parent, W_OK) == 0, access(bundlePath, W_OK) == 0 else { throw Problem.notWritable(Formatting.shortenPath(parent)) }
        return url
    }

    /// A new folder on the app's own disk for one update: the download, the image while it
    /// is attached, the new app, and then the old one until the new one runs.
    public static func makeWorkFolder(for target: URL) throws -> URL {
        do {
            return try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        } catch {
            throw Problem.replace(error.localizedDescription)
        }
    }

    /// Deletes the folder, also in the middle of an update.
    public static func discard(_ folder: URL) {
        let mount = folder.appendingPathComponent(mountName)
        if isAttached(mount) {
            _ = try? ProcessRunner.run(executable: "/usr/bin/hdiutil", arguments: ["detach", mount.path, "-force", "-quiet"], timeout: 10)
        }
        try? FileManager.default.removeItem(at: folder)
    }

    /// An attached image is another device than the folder around it. Looking inside instead
    /// could make macOS ask for access to the volume.
    static func isAttached(_ mount: URL) -> Bool {
        var inside = stat(), outside = stat()
        return stat(mount.path, &inside) == 0 && stat(mount.deletingLastPathComponent().path, &outside) == 0 && inside.st_dev != outside.st_dev
    }

    /// Downloads, checks and unpacks the package into `folder` and returns the new app in
    /// it. Deletes the folder when anything is not as expected.
    public static func prepare(_ package: Package, in folder: URL, for target: URL, inLowDataMode: Bool = true, progress: @escaping @Sendable (Double) -> Void, checking: @escaping @Sendable () -> Void) async throws -> URL {
        do {
            let image = folder.appendingPathComponent(imageName(package.version))
            try await download(package.url, to: image, inLowDataMode: inLowDataMode, progress: progress)
            checking()
            return try await Task.detached(priority: .userInitiated) {
                guard try checksum(of: image) == package.sha256 else { throw Problem.checksum }
                let app = try unpack(image, in: folder)
                try check(app, version: package.version, replacing: target)
                try? FileManager.default.removeItem(at: image)
                return app
            }.value
        } catch {
            discard(folder)
            throw error
        }
    }

    /// Once more right before the swap, which may come days later: the new app is still
    /// whole, and the installed one is still the version that this update is for.
    public static func checkAgain(_ app: URL, version: AppVersion, target: URL, current: String) throws {
        guard self.version(of: target) == current else { throw Problem.replace("another update was installed meanwhile. Quit the app and open it again") }
        try check(app, version: version, replacing: target)
    }

    private static func version(of app: URL) -> String? { info(of: app)?["CFBundleShortVersionString"] as? String }

    /// From the file itself: Bundle remembers what it read before.
    private static func info(of app: URL) -> NSDictionary? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) }

    static func download(_ url: URL, to destination: URL, inLowDataMode: Bool = true, progress: @escaping @Sendable (Double) -> Void) async throws {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpShouldHandleCookies = false
        request.allowsConstrainedNetworkAccess = inLowDataMode
        var observation: NSKeyValueObservation?
        defer { observation?.invalidate() }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let task = URLSession.shared.downloadTask(with: request) { file, response, error in
                done.resume(with: Result {
                    if let error { throw Problem.download(error.localizedDescription) }
                    if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw Problem.download("the server answered with status \(status).") }
                    guard let file else { throw Problem.download("nothing arrived.") }
                    do { try FileManager.default.moveItem(at: file, to: destination) } catch { throw Problem.download(error.localizedDescription) }
                })
            }
            observation = task.progress.observe(\.fractionCompleted) { value, _ in progress(min(max(value.fractionCompleted, 0), 1)) }
            task.resume()
        }
    }

    static func checksum(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Copies the app out of the image, which is attached without showing up in the Finder.
    static func unpack(_ image: URL, in folder: URL) throws -> URL {
        let mount = folder.appendingPathComponent(mountName)
        func run(_ tool: String, _ arguments: [String]) throws {
            let result = try ProcessRunner.run(executable: tool, arguments: arguments, timeout: 60)
            if result.status != 0 { throw Problem.unpack(result.stderr.split(separator: "\n").last.map(String.init) ?? "status \(result.status)") }
        }
        do {
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            // Also after an attach that failed or took too long: it may have attached.
            defer {
                if (try? run("/usr/bin/hdiutil", ["detach", mount.path, "-quiet"])) == nil { try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force", "-quiet"]) }
            }
            try run("/usr/bin/hdiutil", ["attach", image.path, "-nobrowse", "-readonly", "-noautoopen", "-quiet", "-mountpoint", mount.path])
            let app = folder.appendingPathComponent("\(appName).app")
            try run("/usr/bin/ditto", [mount.appendingPathComponent("\(appName).app").path, app.path])
            return app
        } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem.unpack(error.localizedDescription)
        }
    }

    /// The right app, in the right version, with every file as it was signed.
    static func check(_ app: URL, version: AppVersion, replacing target: URL) throws {
        guard let found = info(of: app)?["CFBundleIdentifier"] as? String, found == info(of: target)?["CFBundleIdentifier"] as? String else { throw Problem.wrongApp("another app") }
        guard self.version(of: app).flatMap(AppVersion.init) == version else { throw Problem.wrongApp("another version") }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate), nil) == errSecSuccess
        else { throw Problem.wrongApp("its signature is not valid") }
    }

    /// Two bundles change places in one step. Also undoes itself.
    public static func swap(_ one: URL, _ other: URL) throws {
        guard renamex_np(one.path, other.path, UInt32(RENAME_SWAP)) == 0 else { throw Problem.replace(String(cString: strerror(errno))) }
    }
}
