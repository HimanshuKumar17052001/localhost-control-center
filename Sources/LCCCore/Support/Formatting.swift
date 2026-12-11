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

    /// Replaces the home directory prefix with "~".
    public static func shortenPath(_ path: String, home: String = NSHomeDirectory()) -> String {
        let home = home.hasSuffix("/") && home.count > 1 ? String(home.dropLast()) : home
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

    private static func pad(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}
