import Foundation

public enum Formatting {
    /// Compact elapsed time: "9s", "2m 14s", "1h 03m". Rounds to whole seconds.
    public static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0s" }
        let total = Int(seconds.rounded())
        if total < 60 {
            return "\(total)s"
        }
        if total < 3600 {
            return "\(total / 60)m " + pad(total % 60) + "s"
        }
        return "\(total / 3600)h " + pad((total % 3600) / 60) + "m"
    }

    /// How long something has been running, in its largest whole unit: "40 s", "5 min",
    /// "3 hours", "1 day", "2 days".
    public static func formatAge(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0 s" }
        let total = Int(seconds)
        if total < 60 { return "\(total) s" }
        if total < 3600 { return "\(total / 60) min" }
        if total < 86_400 {
            let hours = total / 3600
            return hours == 1 ? "1 hour" : "\(hours) hours"
        }
        let days = total / 86_400
        return days == 1 ? "1 day" : "\(days) days"
    }

    /// Binary units: "45.3 MiB", "512 MiB", "1.5 GiB".
    public static func formatBytes(_ bytes: UInt64) -> String {
        let mib = 1024.0 * 1024.0
        let gib = mib * 1024.0
        let value = Double(bytes)
        if value >= gib {
            return String(format: "%.1f GiB", value / gib)
        }
        let inMiB = value / mib
        if inMiB >= 100 {
            return String(format: "%.0f MiB", inMiB)
        }
        return String(format: "%.1f MiB", inMiB)
    }

    /// Replaces the home directory prefix with "~", and writes the system's own
    /// "/private/tmp" and "/private/var" the way people do.
    public static func shortenPath(_ path: String, home: String = NSHomeDirectory()) -> String {
        func plain(_ path: String) -> String {
            path.hasPrefix("/private/tmp/") || path.hasPrefix("/private/var/") ? String(path.dropFirst(8)) : path
        }
        let path = plain(path)
        let home = plain(home.hasSuffix("/") && home.count > 1 ? String(home.dropLast()) : home)
        guard !home.isEmpty, home != "/" else { return path }
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    /// Shortens `text` to at most `maxLength` characters by replacing the middle with "…".
    public static func truncateMiddle(_ text: String, maxLength: Int) -> String {
        guard maxLength > 0 else { return "" }
        guard text.count > maxLength else { return text }
        if maxLength == 1 { return "…" }
        let keep = maxLength - 1
        let head = (keep + 1) / 2
        let tail = keep - head
        return String(text.prefix(head)) + "…" + String(text.suffix(tail))
    }

    /// CPU usage as shown in container rows: "–" when unknown, "0.4%", "12%", "250%".
    public static func formatPercent(_ percent: Double?) -> String {
        guard let percent, percent.isFinite else { return "–" }
        let value = max(percent, 0)
        if value < 10 {
            return String(format: "%.1f%%", value)
        }
        return String(format: "%.0f%%", value)
    }

    /// "45.3 MiB / 1.5 GiB", "45.3 MiB" without a limit, "–" when unknown.
    public static func formatMemory(used: UInt64?, limit: UInt64?) -> String {
        guard let used else { return "–" }
        guard let limit, limit > 0 else { return formatBytes(used) }
        return "\(formatBytes(used)) / \(formatBytes(limit))"
    }

    /// Short relative time: "just now", "45s ago", "12m ago", "3h ago", "2d ago".
    public static func formatRelativeTime(_ date: Date, now: Date = Date()) -> String {
        let seconds = Int(now.timeIntervalSince(date).rounded(.down))
        if seconds < 10 { return "just now" }
        if seconds < 60 { return "\(seconds)s ago" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        if seconds < 86_400 { return "\(seconds / 3600)h ago" }
        return "\(seconds / 86_400)d ago"
    }

    private static func pad(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}
