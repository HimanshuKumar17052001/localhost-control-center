import Foundation

/// The parts of a profile in ~/.aws/config that decide how it gets credentials.
/// Nothing secret is kept: only names, URLs and ARNs.
public struct AWSProfile: Hashable, Sendable {
    public var name: String
    public var ssoStartURL: String?
    public var ssoSession: String?
    public var roleARN: String?
    public var sourceProfile: String?
    public var usesCredentialProcess = false
    public var ssoAccountID: String?
    public var region: String?

    public init(name: String, ssoStartURL: String? = nil, ssoSession: String? = nil, roleARN: String? = nil, sourceProfile: String? = nil, usesCredentialProcess: Bool = false, ssoAccountID: String? = nil, region: String? = nil) {
        self.name = name
        self.ssoAccountID = ssoAccountID
        self.region = region
        self.ssoStartURL = ssoStartURL
        self.ssoSession = ssoSession
        self.roleARN = roleARN
        self.sourceProfile = sourceProfile
        self.usesCredentialProcess = usesCredentialProcess
    }
}

/// Facts about one [profile] in ~/.aws/credentials. Key values are never stored:
/// the account ID is decoded from the access key ID and the key ID is dropped.
public struct AWSCredentialsEntry: Hashable, Sendable {
    public var hasSessionToken: Bool
    public var expiresAt: Date?
    public var accountID: String?
    public var region: String?

    public init(hasSessionToken: Bool, expiresAt: Date? = nil, accountID: String? = nil, region: String? = nil) {
        self.hasSessionToken = hasSessionToken
        self.expiresAt = expiresAt
        self.accountID = accountID
        self.region = region
    }
}

/// An SSO token from ~/.aws/sso/cache: which portal it is for and when it expires.
public struct AWSSSOToken: Hashable, Sendable {
    public var startURL: String
    public var expiresAt: Date
}

/// Temporary role credentials from ~/.aws/cli/cache.
public struct AWSCachedRole: Hashable, Sendable {
    /// arn:aws:sts::<account>:assumed-role/<role>/<session>, when present.
    public var assumedRoleARN: String?
    public var expiresAt: Date
}

public struct AWSSessionStatus: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case sso = "SSO"
        case assumedRole = "role"
        case sessionKeys = "session"
        case staticKeys = "keys"
        case credentialProcess = "process"
        case unknown = "unknown"
    }

    public var profile: String
    public var kind: Kind
    /// Nil when the credentials do not expire or the expiry is not known.
    public var expiresAt: Date?
    public var accountID: String?
    public var region: String?
    /// Role name for assumed roles and SSO permission sets.
    public var roleName: String?

    public init(profile: String, kind: Kind, expiresAt: Date? = nil, accountID: String? = nil, region: String? = nil, roleName: String? = nil) {
        self.profile = profile
        self.kind = kind
        self.expiresAt = expiresAt
        self.accountID = accountID
        self.region = region
        self.roleName = roleName
    }

    /// "account 1234 5678 9012 · eu-west-1", the parts that are known.
    public var accountLine: String? {
        let parts = [accountID.map { "account \(AWSAccount.grouped($0))" }, region].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// SSO sessions, assumed roles and session credentials run out; long-lived keys do not.
    public var isTemporary: Bool {
        switch kind {
        case .sso, .assumedRole, .sessionKeys: return true
        case .staticKeys, .credentialProcess, .unknown: return false
        }
    }

    public func secondsLeft(now: Date = Date()) -> TimeInterval? {
        expiresAt.map { $0.timeIntervalSince(now) }
    }

    public func isExpired(now: Date = Date()) -> Bool {
        (secondsLeft(now: now) ?? 1) <= 0
    }

    /// "42m left", "1h 5m left", "expired".
    public func remainingLabel(now: Date = Date()) -> String? {
        guard let left = secondsLeft(now: now) else { return nil }
        if left <= 0 { return "expired" }
        let minutes = Int((left / 60).rounded(.up))
        if minutes < 60 { return "\(minutes)m left" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours)h left" : "\(hours)h \(rest)m left"
    }

    /// The command that renews these credentials, if there is a standard one.
    public var loginCommand: String? {
        let flag = profile == "default" ? "" : " --profile \(profile)"
        switch kind {
        case .sso: return "aws sso login\(flag)"
        default: return nil
        }
    }
}

public enum AWSConfigParser {
    /// Profiles from ~/.aws/config. `[sso-session x]` start URLs are resolved into
    /// the profiles that use them.
    public static func parseConfig(_ text: String) -> [String: AWSProfile] {
        var profiles: [String: AWSProfile] = [:]
        var sessions: [String: String] = [:]
        for (section, values) in sections(text) {
            if section.hasPrefix("sso-session ") {
                let name = String(section.dropFirst("sso-session ".count)).trimmingCharacters(in: .whitespaces)
                if let url = values["sso_start_url"] { sessions[name] = url }
                continue
            }
            let name: String
            if section == "default" {
                name = "default"
            } else if section.hasPrefix("profile ") {
                name = String(section.dropFirst("profile ".count)).trimmingCharacters(in: .whitespaces)
            } else {
                continue
            }
            profiles[name] = AWSProfile(
                name: name,
                ssoStartURL: values["sso_start_url"],
                ssoSession: values["sso_session"],
                roleARN: values["role_arn"],
                sourceProfile: values["source_profile"],
                usesCredentialProcess: values["credential_process"] != nil,
                ssoAccountID: values["sso_account_id"],
                region: values["region"]
            )
        }
        for (name, profile) in profiles where profile.ssoStartURL == nil {
            if let session = profile.ssoSession, let url = sessions[session] {
                profiles[name]?.ssoStartURL = url
            }
        }
        return profiles
    }

    /// Profiles from ~/.aws/credentials, reduced to whether they hold session
    /// credentials and when those expire (`x_security_token_expires`, `expiration`).
    public static func parseCredentials(_ text: String) -> [String: AWSCredentialsEntry] {
        var result: [String: AWSCredentialsEntry] = [:]
        for (section, values) in sections(text) {
            let expiry = values["x_security_token_expires"] ?? values["expiration"] ?? values["aws_expiration"]
            result[section] = AWSCredentialsEntry(
                hasSessionToken: values["aws_session_token"] != nil || values["aws_security_token"] != nil,
                expiresAt: expiry.flatMap(parseDate),
                accountID: values["aws_access_key_id"].flatMap(AWSAccount.accountID(fromAccessKeyID:)),
                region: values["region"]
            )
        }
        return result
    }

    /// startUrl and expiresAt of an SSO cache file. Other fields (the token) are dropped.
    public static func parseSSOToken(_ data: Data) -> AWSSSOToken? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let url = object["startUrl"] as? String,
              let expiry = (object["expiresAt"] as? String).flatMap(parseDate) else { return nil }
        return AWSSSOToken(startURL: url, expiresAt: expiry)
    }

    /// Expiration and assumed-role ARN of a CLI cache file. Keys are dropped.
    public static func parseCachedRole(_ data: Data) -> AWSCachedRole? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let credentials = object["Credentials"] as? [String: Any],
              let expiry = (credentials["Expiration"] as? String).flatMap(parseDate) else { return nil }
        let arn = (object["AssumedRoleUser"] as? [String: Any])?["Arn"] as? String
        return AWSCachedRole(assumedRoleARN: arn, expiresAt: expiry)
    }

    /// ISO 8601 with or without fractions, "Z", "+00:00" or the older "UTC" suffix.
    public static func parseDate(_ raw: String) -> Date? {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("UTC") { text = String(text.dropLast(3)).trimmingCharacters(in: .whitespaces) + "Z" }
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        if !text.hasSuffix("Z") && !text.contains("+") { return plain.date(from: text + "Z") }
        return nil
    }

    /// INI sections: header -> key/value. Values are trimmed; comments start with # or ;.
    static func sections(_ text: String) -> [(String, [String: String])] {
        var result: [(String, [String: String])] = []
        var name: String?
        var values: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                if let name { result.append((name, values)) }
                name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                values = [:]
                continue
            }
            guard name != nil, let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            values[key] = value
        }
        if let name { result.append((name, values)) }
        return result
    }
}

public enum AWSSessionResolver {
    /// How `profile` gets credentials and when they run out.
    public static func status(
        profile: String,
        config: [String: AWSProfile],
        credentials: [String: AWSCredentialsEntry],
        ssoTokens: [AWSSSOToken],
        cachedRoles: [AWSCachedRole]
    ) -> AWSSessionStatus? {
        let entry = credentials[profile]
        let settings = config[profile]
        guard entry != nil || settings != nil else { return nil }
        // Region: the profile's own, else the default profile's.
        let region = settings?.region ?? entry?.region ?? config["default"]?.region

        if let settings, let url = settings.ssoStartURL {
            let token = ssoTokens
                .filter { normalize($0.startURL) == normalize(url) }
                .max { $0.expiresAt < $1.expiresAt }
            return AWSSessionStatus(profile: profile, kind: .sso, expiresAt: token?.expiresAt ?? .distantPast, accountID: settings.ssoAccountID, region: region)
        }
        if let settings, let roleARN = settings.roleARN {
            let match = matchingRole(roleARN, in: cachedRoles)
            let role = roleARN.split(separator: "/").last.map(String.init)
            return AWSSessionStatus(profile: profile, kind: .assumedRole, expiresAt: match?.expiresAt, accountID: AWSAccount.accountID(fromARN: roleARN), region: region, roleName: role)
        }
        if let entry {
            if entry.hasSessionToken {
                return AWSSessionStatus(profile: profile, kind: .sessionKeys, expiresAt: entry.expiresAt, accountID: entry.accountID, region: region)
            }
            return AWSSessionStatus(profile: profile, kind: .staticKeys, accountID: entry.accountID, region: region)
        }
        if settings?.usesCredentialProcess == true {
            return AWSSessionStatus(profile: profile, kind: .credentialProcess, region: region)
        }
        return AWSSessionStatus(profile: profile, kind: .unknown, region: region)
    }

    /// The newest cached credentials for arn:aws:iam::<account>:role/<path>/<name>.
    static func matchingRole(_ roleARN: String, in cached: [AWSCachedRole]) -> AWSCachedRole? {
        let parts = roleARN.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 6 else { return nil }
        let account = String(parts[4])
        guard let roleName = parts[5].split(separator: "/").last.map(String.init) else { return nil }
        return cached
            .filter { role in
                guard let arn = role.assumedRoleARN else { return false }
                return arn.contains(":\(account):assumed-role/\(roleName)/")
            }
            .max { $0.expiresAt < $1.expiresAt }
    }

    private static func normalize(_ url: String) -> String {
        var text = url.trimmingCharacters(in: .whitespaces).lowercased()
        while text.hasSuffix("/") || text.hasSuffix("#") { text.removeLast() }
        return text
    }
}
