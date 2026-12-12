import Combine
import Foundation
import LCCCore

/// The active AWS profile (AWS_PROFILE of the newest shell, else the app's own
/// environment, else "default") and when its credentials expire.
///
/// Reads ~/.aws/config, ~/.aws/credentials and the expiry times in
/// ~/.aws/sso/cache and ~/.aws/cli/cache. Only profile names, URLs, ARNs and
/// expiry times are kept in memory; keys and tokens are dropped while parsing
/// and nothing is written anywhere.
@MainActor
final class AWSStore: ObservableObject {
    static let reloadInterval: TimeInterval = 30
    static let tickInterval: TimeInterval = 15
    /// Flash once when this little time is left.
    static let warningThreshold: TimeInterval = 5 * 60

    @Published private(set) var status: AWSSessionStatus?
    @Published private(set) var isConfigured = false
    /// Bumped by the tick so countdown labels refresh.
    @Published private(set) var now = Date()

    /// Called when the credentials are about to expire or have just expired.
    var onAlert: ((AWSSessionStatus) -> Void)?

    /// AWS_PROFILE reported by the shell hook.
    var shellProfile: String? {
        didSet { if shellProfile != oldValue { reload() } }
    }

    var profile: String {
        if let shellProfile, !shellProfile.isEmpty { return shellProfile }
        let environment = ProcessInfo.processInfo.environment
        return environment["AWS_PROFILE"] ?? environment["AWS_DEFAULT_PROFILE"] ?? "default"
    }

    /// The collapsed notch shows a countdown at or below this.
    var isExpiringSoon: Bool {
        guard let left = status?.secondsLeft(now: now) else { return false }
        return left <= 10 * 60 && status?.expiresAt != .distantPast
    }

    private let home: String
    private var reloadTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    /// Expiry times already warned about / reported expired.
    private var warned: Set<Date> = []
    private var reportedExpired: Set<Date> = []
    /// Expiry times seen while still valid; only those can raise "expired".
    private var seenValid: Set<Date> = []

    init(home: String = NSHomeDirectory()) {
        self.home = home
    }

    func start() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.reload()
                try? await Task.sleep(nanoseconds: UInt64(AWSStore.reloadInterval * 1_000_000_000))
            }
        }
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(AWSStore.tickInterval * 1_000_000_000))
                self?.tick()
            }
        }
    }

    func stop() {
        reloadTask?.cancel()
        tickTask?.cancel()
    }

    func reload() {
        let aws = (home as NSString).appendingPathComponent(".aws")
        let configText = read((aws as NSString).appendingPathComponent("config"))
        let credentialsText = read((aws as NSString).appendingPathComponent("credentials"))
        isConfigured = configText != nil || credentialsText != nil
        guard isConfigured else {
            status = nil
            return
        }
        let config = configText.map(AWSConfigParser.parseConfig) ?? [:]
        let credentials = credentialsText.map(AWSConfigParser.parseCredentials) ?? [:]
        let tokens = jsonFiles(in: (aws as NSString).appendingPathComponent("sso/cache")).compactMap(AWSConfigParser.parseSSOToken)
        let roles = jsonFiles(in: (aws as NSString).appendingPathComponent("cli/cache")).compactMap(AWSConfigParser.parseCachedRole)
        let next = AWSSessionResolver.status(profile: profile, config: config, credentials: credentials, ssoTokens: tokens, cachedRoles: roles)
        if next != status { status = next }
        tick()
    }

    private func tick() {
        now = Date()
        guard let status, let expiry = status.expiresAt, let left = status.secondsLeft(now: now) else { return }
        if left > 0 { seenValid.insert(expiry) }
        if left > 0 && left <= AWSStore.warningThreshold && !warned.contains(expiry) {
            warned.insert(expiry)
            onAlert?(status)
        } else if left <= 0 && seenValid.contains(expiry) && !reportedExpired.contains(expiry) {
            reportedExpired.insert(expiry)
            onAlert?(status)
        }
    }

    private func read(_ path: String) -> String? {
        FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Contents of the *.json files in a cache directory (newest 50).
    private func jsonFiles(in directory: String) -> [Data] {
        let url = URL(fileURLWithPath: directory)
        guard let entries = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        return entries
            .filter { $0.pathExtension == "json" }
            .sorted {
                let lhs = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rhs = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lhs > rhs
            }
            .prefix(50)
            .compactMap { try? Data(contentsOf: $0) }
    }
}
