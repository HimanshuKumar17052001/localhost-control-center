import Foundation

/// Free space of the startup volume, as Finder counts it ("important usage": what is
/// free now plus what macOS would purge for the user).
public struct DiskSpace: Equatable, Sendable {
    public var total: Int64
    public var available: Int64

    public init(total: Int64, available: Int64) {
        self.total = total
        self.available = available
    }

    public var freeFraction: Double {
        total > 0 ? min(max(Double(available) / Double(total), 0), 1) : 1
    }

    /// Whole percent, rounded down, so 9.9% free reads "9%" and never "10%" while under 10%.
    public var percentFree: Int { Int((freeFraction * 100).rounded(.down)) }

    /// "8%".
    public var percentLabel: String { "\(percentFree)%" }

    /// "12 GB" in Finder's decimal units.
    public var availableLabel: String { DiskSpace.formatBytes(available) }

    /// Finder's decimal units with at most one decimal: "18.4 GB", "940 MB", "120 GB".
    public static func formatBytes(_ bytes: Int64) -> String {
        let value = Double(max(bytes, 0))
        if value >= 1e12 { return String(format: "%.1f TB", value / 1e12) }
        if value >= 1e11 { return String(format: "%.0f GB", value / 1e9) }
        if value >= 1e9 { return String(format: "%.1f GB", value / 1e9) }
        return String(format: "%.0f MB", value / 1e6)
    }

    /// Reads the volume that holds `path` (the home folder). Nil when macOS does not
    /// answer, so an unreadable value never raises a toast.
    public static func read(path: String = NSHomeDirectory()) -> DiskSpace? {
        let url = URL(fileURLWithPath: path)
        guard let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let total = values.volumeTotalCapacity, total > 0,
              let available = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return DiskSpace(total: Int64(total), available: available)
    }
}

/// Once per dip: the warning starts when free space falls under `warnBelow` (10%) and
/// ends only when it rises over `rearmAbove` (15%), so hovering around 10% never
/// repeats the toast. "Hide for today" hides the wing, the jump link and the section
/// until midnight; the dip itself goes on.
public struct DiskWatch: Codable, Equatable, Sendable {
    public static let defaultWarnBelow = 0.10
    public static let defaultRearmAbove = 0.15

    public var warnBelow: Double
    public var rearmAbove: Double
    public private(set) var isLow = false
    public private(set) var hiddenUntil: Date?

    public init(warnBelow: Double = DiskWatch.defaultWarnBelow, rearmAbove: Double = DiskWatch.defaultRearmAbove) {
        self.warnBelow = warnBelow
        self.rearmAbove = max(rearmAbove, warnBelow)
    }

    /// True when this reading starts a dip: the one toast for it.
    public mutating func ingest(_ space: DiskSpace?) -> Bool {
        guard let space, space.total > 0 else { return false }
        let free = space.freeFraction
        if !isLow {
            guard free < warnBelow else { return false }
            isLow = true
            return true
        }
        if free > rearmAbove {
            isLow = false
            hiddenUntil = nil
        }
        return false
    }

    /// Hidden until the next midnight.
    public mutating func hideForToday(now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        hiddenUntil = calendar.date(byAdding: .day, value: 1, to: today)
    }

    /// The wing, the jump link and the section show.
    public func shows(now: Date = Date()) -> Bool {
        guard isLow else { return false }
        guard let hiddenUntil else { return true }
        return now >= hiddenUntil
    }
}
