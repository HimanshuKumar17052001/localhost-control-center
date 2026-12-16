import AppKit
import Combine
import LCCCore

/// Queue of toasts. Shows one at a time and optionally plays a sound. A toast
/// stays 4 seconds (6 with a button, 8 for failures, 10 for a failure with a button);
/// the time stops while the pointer is on it.
@MainActor
final class AlertCenter: ObservableObject {
    /// What the current toast's button is doing.
    enum ActionPhase: Equatable {
        case idle
        /// Pressed: the button shows progress and the toast waits for the result.
        case working
        /// The result replaces the toast's text in place, at the same size.
        case done(FlashAlert)
    }

    nonisolated static let playSoundsKey = "playSounds"
    static let successDuration: TimeInterval = 4
    /// A button needs time to reach, on good news too (Show in iTerm).
    static let successWithActionDuration: TimeInterval = 6
    static let failureDuration: TimeInterval = 8
    /// A button needs time to reach.
    static let actionFailureDuration: TimeInterval = 10
    /// The line that replaces a toast after its button was pressed.
    static let resultDuration: TimeInterval = 4
    /// Time left when the pointer leaves a toast, at least: enough to read the rest,
    /// and for a toast with a button, enough to come back to it.
    static let minimumResume: TimeInterval = 0.5
    static let minimumResumeWithAction: TimeInterval = 2
    /// Pause between two toasts so the change is visible.
    static let gapBetweenAlerts: TimeInterval = 0.45
    /// Older queued alerts are dropped beyond this many.
    static let maxQueued = 6

    @Published private(set) var current: FlashAlert?
    /// The last toast shown, kept while it animates away.
    @Published private(set) var lastShown: FlashAlert?
    @Published private(set) var isPaused = false
    @Published private(set) var actionPhase: ActionPhase = .idle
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
    /// No toast shows or waits to.
    var isIdle: Bool { current == nil && queue.isEmpty }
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

    /// An agent's prompt stays this long; after it the card in the panel still waits.
    static let approvalDuration: TimeInterval = 15

    static func duration(for alert: FlashAlert) -> TimeInterval {
        if alert.approvalID != nil { return approvalDuration }
        guard alert.severity.isProblem else { return alert.action == nil ? successDuration : successWithActionDuration }
        return alert.action == nil ? failureDuration : actionFailureDuration
    }

    /// What VoiceOver says before the toast's text, and the glyph's label.
    static func lead(for severity: FlashSeverity) -> String {
        switch severity {
        case .error: return "Failed"
        case .warning: return "Warning"
        case .success, .info: return "Done"
        }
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
        guard let alert = current, !isPaused else { return }
        isPaused = true
        if actionPhase != .working {
            let floor = alert.action != nil && actionPhase == .idle ? AlertCenter.minimumResumeWithAction : AlertCenter.minimumResume
            remaining = max(remaining - Date().timeIntervalSince(shownAt), floor)
        }
        timer?.cancel()
        timer = nil
    }

    /// The pointer left the toast: run out the time that was left. A toast whose
    /// button is still working waits for the result instead.
    func resume() {
        guard current != nil, isPaused else { return }
        isPaused = false
        guard actionPhase != .working else { return }
        startClock(remaining)
    }

    /// The current toast's button was pressed: hold the toast until `finishAction`.
    /// False when the toast is gone or its button already ran.
    func beginAction(on alert: FlashAlert) -> Bool {
        guard current?.id == alert.id, actionPhase == .idle else { return false }
        actionPhase = .working
        timer?.cancel()
        timer = nil
        return true
    }

    /// Shows what the button did in place of the toast for 4 seconds. If the toast was
    /// dismissed meanwhile (the panel was opened), the result is queued as a toast.
    func finishAction(on alert: FlashAlert, result: FlashAlert) {
        guard current?.id == alert.id, actionPhase == .working else {
            post(result)
            return
        }
        actionPhase = .done(result)
        if playSounds {
            NSSound(named: NSSound.Name(result.soundName))?.play()
        }
        AlertCenter.announce([result.title, result.subtitle].compactMap { $0 }.joined(separator: ". "))
        if isPaused {
            remaining = AlertCenter.resultDuration
            shownAt = Date()
        } else {
            startClock(AlertCenter.resultDuration)
        }
    }

    /// An agent's prompt was answered elsewhere (the panel, the terminal) or went away:
    /// its toast goes from the queue, and from the screen unless its button is working.
    func retractApproval(_ id: UUID) {
        queue.removeAll { $0.approvalID == id }
        if current?.approvalID == id, actionPhase == .idle {
            dismissCurrent()
        }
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
        actionPhase = .idle
        current = alert
        isPaused = false
        if playSounds, !alert.isSilent {
            NSSound(named: NSSound.Name(alert.soundName))?.play()
        }
        // VoiceOver reads the toast as it appears ("Failed. Port 3000 is in use. ..."),
        // with the same text the toast shows.
        let text = alert.toastText(toastDetails)
        let lead = AlertCenter.lead(for: alert.severity)
        AlertCenter.announce(([lead, text.title, text.subtitle] as [String?]).compactMap { $0 }.joined(separator: ". "))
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

    private static func announce(_ text: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(
            element: app, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    /// A plain `Task.sleep` lets the system fire up to 10% late (0.4s on a 4s toast);
    /// the toast's time is part of its meaning, so keep it within a frame or so.
    private static func sleep(_ seconds: TimeInterval) async throws {
        try await Task.sleep(for: .seconds(seconds), tolerance: .milliseconds(10), clock: .continuous)
    }
}
