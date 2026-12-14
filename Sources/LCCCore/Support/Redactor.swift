import Foundation

/// Hides values that look like secrets in command lines before they are shown
/// on screen (the notch stays visible during screen sharing). Only redacted text
/// is displayed. The original text is written to disk only in Re-run's short-lived,
/// user-only launcher file.
public enum Redactor {
    public static let mask = "•••"

    /// Option names whose value is a secret: `--password x`, `--token=x`, `-p x` is not
    /// included because `-p` usually means port.
    static let secretOptionNames = [
        "password", "passwd", "pass", "pwd", "token", "secret", "api-key", "apikey",
        "access-key", "secret-key", "client-secret", "auth", "auth-token", "private-key",
        "session-token", "bearer"
    ]

    private static let rules: [(NSRegularExpression, String)] = {
        let names = secretOptionNames.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let patterns: [(String, String)] = [
            // --password=value, --token value, -token value (quoted or bare).
            (#"(?i)(--?(?:[a-z0-9]+[-_])*(?:\#(names))(?:[-_][a-z0-9]+)*)(=|\s+)("[^"]*"|'[^']*'|\S+)"#, "$1$2\(mask)"),
            // KEY=value assignments such as DB_PASSWORD=x, GITHUB_TOKEN=x, password=x.
            (#"(?i)\b([a-z0-9_]*(?:password|passwd|token|secret|api_?key|access_?key|private_?key)[a-z0-9_]*)=("[^"]*"|'[^']*'|\S+)"#, "$1=\(mask)"),
            // Authorization headers: -H "Authorization: Bearer x".
            (#"(?i)(authorization:\s*(?:bearer|basic|token)?\s*)[^\s"']+"#, "$1\(mask)"),
            // user:password@host in URLs.
            (#"(?i)([a-z][a-z0-9+.-]*://[^\s:/@]+:)[^\s@/]+(@)"#, "$1\(mask)$2"),
            // mysql -psecret (no space after -p).
            (#"(\bmysql\S*\s(?:.*\s)?-p)(\S+)"#, "$1\(mask)"),
            // Well-known token formats.
            (#"\b(AKIA|ASIA)[0-9A-Z]{16}\b"#, mask),
            (#"\bgh[pousr]_[A-Za-z0-9]{20,}\b"#, mask),
            (#"\bgithub_pat_[A-Za-z0-9_]{20,}\b"#, mask),
            (#"\bxox[abposr]-[A-Za-z0-9-]{10,}\b"#, mask),
            (#"\bsk-[A-Za-z0-9_-]{20,}\b"#, mask),
            (#"\bglpat-[A-Za-z0-9_-]{20,}\b"#, mask),
            (#"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#, mask)
        ]
        return patterns.compactMap { pattern, template in
            (try? NSRegularExpression(pattern: pattern)).map { ($0, template) }
        }
    }()

    /// The text with secret-looking values replaced by `mask`.
    public static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var result = text
        for (regex, template) in rules {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: template)
        }
        return result
    }
}
