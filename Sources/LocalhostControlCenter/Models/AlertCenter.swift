import AppKit
import Combine
import LCCCore

/// Queue of toasts. Shows one at a time and optionally plays a sound. A toast
/// stays 4 seconds (8 for failures); the time stops while the pointer is on it.
@MainActor
final class AlertCenter: ObservableObject {
    nonisolated static let playSoundsKey = "playSounds"
    static let successDuration: TimeInterval = 4
    static let failureDuration: TimeInterval = 8
    /// Pause between two toasts so the change is visible.
    static let gapBetweenAlerts: TimeInterval = 0.45
    /// Older queued alerts are dropped beyond this many.
    static let maxQueued = 6

    @Published private(set) var current: FlashAlert?
    /// The last toast shown, kept while it animates away.
    @Published private(set) var lastShown: FlashAlert?
    @Published private(set) var isPaused = false
    @Published var playSounds: Bool {
        didSet { defaults.set(playSounds, forKey: AlertCenter.playSoundsKey) }
    }
    /// Hide (the default) keeps commands, folders, AWS profiles and cluster names out of
    /// toasts; the panel always shows them.
    @Published var toastDetails: ToastDetails {
        didSet { defaults.set(toastDetails.rawValue, forKey: ToastDetails.defaultsKey) }
    }

    /// Called when the user clicks or opens a toast: the problem has been seen.
    var onAcknowledge: ((FlashAlert) -> Void)?

    private let defaults: UserDefaults
    private var queue: [FlashAlert] = []
    private var timer: Task<Void, Never>?
    /// Time left on the current toast while it is paused.
    private var remaining: TimeInterval = 0
    private var shownAt = Date()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [AlertCenter.playSoundsKey: true])
        playSounds = defaults.bool(forKey: AlertCenter.playSoundsKey)
        toastDetails = defaults.string(forKey: ToastDetails.defaultsKey).flatMap(ToastDetails.init(rawValue:)) ?? .hide
    }

    static func duration(for alert: FlashAlert) -> TimeInterval {
        alert.severity == .error ? failureDuration : successDuration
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

    /// The pointer is on the toast: stop its clock.
    func pause() {
        guard current != nil, !isPaused else { return }
        isPaused = true
        remaining = max(remaining - Date().timeIntervalSince(shownAt), 0.5)
        timer?.cancel()
        timer = nil
    }

    /// The pointer left the toast: run out the time that was left.
    func resume() {
        guard current != nil, isPaused else { return }
        isPaused = false
        startClock(remaining)
    }

    /// Hides the current toast and moves on to the next one. `acknowledge` (the user
    /// clicked or opened it) also silences repeats of the same container problem.
    func dismissCurrent(acknowledge: Bool = false) {
        guard let alert = current else { return }
        if acknowledge {
            onAcknowledge?(alert)
            // Queued repeats about the same containers are dropped as well.
            let ids = Set(alert.containerIDs)
            if !ids.isEmpty {
                queue.removeAll { !$0.containerIDs.isEmpty && Set($0.containerIDs).isSubset(of: ids) }
            }
        }
        timer?.cancel()
        isPaused = false
        current = nil
        scheduleNext(after: AlertCenter.gapBetweenAlerts)
    }

    private func showNext() {
        timer = nil
        guard current == nil, !queue.isEmpty else { return }
        let alert = queue.removeFirst()
        lastShown = alert
        current = alert
        isPaused = false
        if playSounds {
            NSSound(named: NSSound.Name(alert.soundName))?.play()
        }
        startClock(AlertCenter.duration(for: alert))
    }

    private func startClock(_ seconds: TimeInterval) {
        remaining = seconds
        shownAt = Date()
        timer?.cancel()
        timer = Task { [weak self] in
            try? await AlertCenter.sleep(seconds)
            guard !Task.isCancelled, let self else { return }
            self.current = nil
            self.isPaused = false
            self.scheduleNext(after: AlertCenter.gapBetweenAlerts)
        }
    }

    private func scheduleNext(after delay: TimeInterval) {
        timer = Task { [weak self] in
            try? await AlertCenter.sleep(delay)
            guard !Task.isCancelled else { return }
            self?.showNext()
        }
    }

    /// A plain `Task.sleep` lets the system fire up to 10% late (0.4s on a 4s toast);
    /// the toast's time is part of its meaning, so keep it within a frame or so.
    private static func sleep(_ seconds: TimeInterval) async throws {
        try await Task.sleep(for: .seconds(seconds), tolerance: .milliseconds(10), clock: .continuous)
    }
}
