import Foundation

/// A version as the app and its release tags write it: "0.3.1" or "v0.3.1".
public struct AppVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var patch: Int

    public init(_ major: Int, _ minor: Int, _ patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Nil for anything but MAJOR.MINOR.PATCH (a pre-release such as "0.4.0-beta" is
    /// not offered as an update).
    public init?(_ text: String) {
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("v") { trimmed.removeFirst() }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]) else { return nil }
        self.init(major, minor, patch)
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// The newest published release on GitHub.
public struct ReleaseInfo: Equatable, Sendable {
    public var version: AppVersion
    public var tag: String
    /// The release page, with its notes and downloads.
    public var pageURL: URL
    /// The first line of the release notes, for the toast.
    public var summary: String?
    public var publishedAt: Date?

    public init(version: AppVersion, tag: String, pageURL: URL, summary: String? = nil, publishedAt: Date? = nil) {
        self.version = version
        self.tag = tag
        self.pageURL = pageURL
        self.summary = summary
        self.publishedAt = publishedAt
    }
}

/// Checking for a newer release: one unauthenticated GET to GitHub's API. Nothing about
/// the user or the Mac is sent; the request names the app and its version.
public enum UpdateCheck {
    public static let repository = "HimanshuKumar17052001/localhost-control-center"
    public static let latestURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    public static let releasesPage = URL(string: "https://github.com/\(repository)/releases/latest")!
    /// How often the app checks while it runs.
    public static let interval: TimeInterval = 6 * 60 * 60

    public enum Failure: Error, Equatable, LocalizedError {
        case badResponse(Int)
        case unreadable

        public var errorDescription: String? {
            switch self {
            case .badResponse(let status): return "GitHub answered with status \(status)."
            case .unreadable: return "GitHub's answer could not be read."
            }
        }
    }

    /// Reads GitHub's `releases/latest` answer. Drafts, pre-releases and tags that are
    /// not a plain version are refused.
    public static func parseLatest(_ data: Data) throws -> ReleaseInfo {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String,
              let version = AppVersion(tag),
              (object["draft"] as? Bool) != true,
              (object["prerelease"] as? Bool) != true else { throw Failure.unreadable }
        let page = (object["html_url"] as? String).flatMap(URL.init(string:))
            .flatMap { $0.host == "github.com" ? $0 : nil } ?? releasesPage
        let published = (object["published_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        return ReleaseInfo(version: version, tag: tag, pageURL: page,
                           summary: summary(of: object["body"] as? String), publishedAt: published)
    }

    /// The first line of prose in Markdown release notes: no headings, lists or code.
    static func summary(of notes: String?) -> String? {
        guard let notes else { return nil }
        var inCode = false
        for raw in notes.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inCode.toggle(); continue }
            guard !inCode, !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("-"), !line.hasPrefix("*"),
                  !line.hasPrefix("|"), !line.hasPrefix(">") else { continue }
            return line.count > 200 ? String(line.prefix(200)) + "…" : line
        }
        return nil
    }

    /// Asks GitHub for the latest release. `appVersion` goes in the User-Agent, which
    /// GitHub's API requires.
    public static func fetchLatest(appVersion: String, feed: URL? = nil, session: URLSession = .shared) async throws -> ReleaseInfo {
        let url = feed.flatMap(testFeed) ?? latestURL
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("LocalhostControlCenter/\(appVersion)", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        let (data, response) = try await session.data(for: request)
        if url.isFileURL { return try parseLatest(data) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.badResponse(status) }
        return try parseLatest(data)
    }

    /// A feed for testing (`-updateFeedURL file:///…`): local files only, so it can never
    /// send the app to another server.
    static func testFeed(_ url: URL) -> URL? {
        url.isFileURL ? url : nil
    }
}

/// How the app was installed, which decides how it updates.
public enum InstallChannel: Equatable, Sendable {
    /// Through the Homebrew cask: Update runs `brew upgrade`, which checks the download
    /// against the checksum pinned in the tap.
    case homebrew(brew: String)
    /// From the DMG or zip, or a build: Update opens the release page.
    case manual

    public static let caskName = "localhost-control-center"

    public static func detect(fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> InstallChannel {
        for prefix in ["/opt/homebrew", "/usr/local"] {
            let brew = "\(prefix)/bin/brew"
            if fileExists("\(prefix)/Caskroom/\(caskName)"), fileExists(brew) { return .homebrew(brew: brew) }
        }
        return .manual
    }

    /// What Update runs in a new terminal window: refresh Homebrew's taps, upgrade, then
    /// quit this copy and open the new one. `brew upgrade` alone refreshes the taps only
    /// once a day, so right after a release it would find nothing to upgrade. macOS asks
    /// once to open the new version (see the README), since the app is not notarized.
    public static func upgradeCommand(brew: String) -> String {
        "\(brew) update --quiet; \(brew) upgrade --cask \(caskName) && pkill -x LocalhostControlCenter; sleep 1; open -a LocalhostControlCenter"
    }
}

public extension FlashAlertFactory {
    /// "Localhost Control Center 0.3.1 is available", with Update.
    static func updateAlert(for release: ReleaseInfo) -> FlashAlert {
        FlashAlert(
            kind: .update,
            severity: .info,
            title: "Localhost Control Center \(release.version) is available",
            subtitle: release.summary,
            targetTab: .ports,
            action: FlashAction(kind: .installUpdate(version: release.version.description), label: "Update",
                                symbol: "arrow.down.circle", accessibilityLabel: "Update to version \(release.version)")
        )
    }
}
