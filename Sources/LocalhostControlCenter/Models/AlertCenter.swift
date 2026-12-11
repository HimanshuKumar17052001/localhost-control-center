import AppKit
import Combine
import LCCCore

/// Queue of flash alerts. Shows one at a time for a few seconds and optionally plays a sound.
@MainActor
final class AlertCenter: ObservableObject {
    nonisolated static let playSoundsKey = "playSounds"
    static let displayDuration: TimeInterval = 5
    /// Pause between two flashes so the change is visible.
    static let gapBetweenAlerts: TimeInterval = 0.35
    /// Older queued alerts are dropped beyond this many.
    static let maxQueued = 6

    @Published private(set) var current: FlashAlert?
    @Published var playSounds: Bool {
        didSet { defaults.set(playSounds, forKey: AlertCenter.playSoundsKey) }
    }

    private let defaults: UserDefaults
    private var queue: [FlashAlert] = []
    private var timer: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [AlertCenter.playSoundsKey: true])
        playSounds = defaults.bool(forKey: AlertCenter.playSoundsKey)
    }

    func post(_ alert: FlashAlert) {
        post([alert])
    }

    func post(_ alerts: [FlashAlert]) {
        guard !alerts.isEmpty else { return }
        queue.append(contentsOf: alerts)
        if queue.count > AlertCenter.maxQueued {
            queue.removeFirst(queue.count - AlertCenter.maxQueued)
        }
        if current == nil && timer == nil {
            showNext()
        }
    }

    /// Hides the current flash (e.g. it was clicked) and moves on to the next one.
    func dismissCurrent() {
        guard current != nil else { return }
        timer?.cancel()
        current = nil
        scheduleNext(after: AlertCenter.gapBetweenAlerts)
    }

    private func showNext() {
        timer = nil
        guard current == nil, !queue.isEmpty else { return }
        let alert = queue.removeFirst()
        current = alert
        if playSounds {
            NSSound(named: NSSound.Name(alert.soundName))?.play()
        }
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(AlertCenter.displayDuration * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.current = nil
            self.scheduleNext(after: AlertCenter.gapBetweenAlerts)
        }
    }

    private func scheduleNext(after delay: TimeInterval) {
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.showNext()
        }
    }
}
