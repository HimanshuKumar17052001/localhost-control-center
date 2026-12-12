import AppKit
import LCCCore
import QuartzCore

/// Moves the notch between its targets. Each change samples the springs' whole
/// motion ahead of time (at the display's frame rate) and hands it to NotchSurface,
/// which plays it on the render server: nothing on the main thread runs per frame,
/// so a poll or a SwiftUI update cannot drop a frame of the motion.
///
/// Reduce Motion (the system setting, or `defaults write dev.localhostcontrolcenter.app
/// reduceMotion -bool YES` to try it) replaces the springs with a 150ms cross-fade.
@MainActor
final class NotchMotion {
    private var animator: SilhouetteAnimator
    private let surface: NotchSurface
    private var playing: SilhouetteTrajectory?
    private let probe: MotionProbe
    var reduceMotion: () -> Bool = { false }

    init(resting params: SilhouetteParams, surface: NotchSurface) {
        animator = SilhouetteAnimator(resting: params)
        self.surface = surface
        probe = MotionProbe(view: surface.view)
        surface.show(animator.frame)
    }

    /// A display's frame interval: the fastest it refreshes (60 or 120 frames a second).
    private var frameInterval: Double {
        1 / Double(max(surface.view.window?.screen?.maximumFramesPerSecond ?? 60, 60))
    }

    func transition(to params: SilhouetteParams, content: Double, toast: Double, wings: Double, growing: Bool, kind: String) {
        let now = CACurrentMediaTime()
        let trajectory: SilhouetteTrajectory
        if reduceMotion() {
            let from = onScreen(at: now)
            animator.reset(to: params, contentOpacity: content, toastOpacity: toast, wingsOpacity: wings)
            trajectory = .crossfade(from: from, to: animator.frame, start: now, interval: frameInterval)
        } else {
            // Nobody stepped the springs while the last motion played: catch up to the
            // frame on screen, so an interruption continues from where the shape is.
            animator.catchUp(to: now)
            animator.transition(to: params, contentOpacity: content, toastOpacity: toast, wingsOpacity: wings, growing: growing, now: now)
            trajectory = animator.trajectory(from: now, interval: frameInterval)
        }
        playing = trajectory
        surface.play(trajectory)
        probe.record(trajectory, kind: kind)
    }

    /// Shows a target at once (first show, a display change).
    func jump(to params: SilhouetteParams, content: Double, toast: Double, wings: Double) {
        animator.reset(to: params, contentOpacity: content, toastOpacity: toast, wingsOpacity: wings)
        playing = nil
        surface.show(animator.frame)
    }

    /// The frame on screen at `now`: from the last motion, playing or finished. The
    /// animator's own frame lags behind a spring motion (nobody steps it while the
    /// render server plays it), so it is only used before any motion.
    private func onScreen(at now: Double) -> SilhouetteFrame {
        playing?.frame(at: now) ?? animator.frame
    }
}

/// Opt-in frame log for measuring motion: `defaults write dev.localhostcontrolcenter.app
/// motionLog -bool YES`. While a motion plays, a display link records each display
/// frame (`timestamp`, `targetTimestamp`, and when the callback ran); when the motion
/// ends one JSON line is appended to `motion.log` in Application Support. Nothing runs
/// when the setting is off. The motion itself does not depend on this link: a late
/// callback here means the main thread was busy, not that a frame of the motion was
/// dropped.
@MainActor
final class MotionProbe: NSObject {
    private struct Record {
        var kind: String
        var start: Double
        var end: Double
        var interval: Double
        var frames: Int
        var ticks: [(timestamp: Double, target: Double, callback: Double)] = []
    }

    private weak var view: NSView?
    private var link: AnyObject?
    private var current: Record?

    init(view: NSView) {
        self.view = view
    }

    /// One line for an event without frames, such as the window becoming key
    /// (`key-on`) or giving it up (`key-off`), so tests can check where typing goes.
    nonisolated static func note(_ kind: String) {
        guard UserDefaults.standard.bool(forKey: "motionLog") else { return }
        let now = CACurrentMediaTime()
        append(String(format: "{\"kind\":\"%@\",\"start\":%.6f,\"end\":%.6f,\"interval\":0,\"frames\":0,\"interrupted\":false,\"ticks\":[]}\n", kind, now, now))
    }

    func record(_ trajectory: SilhouetteTrajectory, kind: String) {
        guard UserDefaults.standard.bool(forKey: "motionLog") else { return }
        if let current { write(current, interrupted: true) }
        current = Record(kind: kind, start: trajectory.start, end: trajectory.end, interval: trajectory.interval, frames: trajectory.frames.count)
        startLink()
    }

    private func startLink() {
        guard link == nil else { return }
        if #available(macOS 14.0, *), let view {
            let displayLink = view.displayLink(target: self, selector: #selector(tick(_:)))
            displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            displayLink.add(to: .main, forMode: .common)
            link = displayLink
        }
    }

    private func stopLink() {
        if #available(macOS 14.0, *), let displayLink = link as? CADisplayLink {
            displayLink.invalidate()
        }
        link = nil
    }

    @available(macOS 14.0, *)
    @objc private func tick(_ displayLink: CADisplayLink) {
        let callback = CACurrentMediaTime()
        guard var record = current else { stopLink(); return }
        record.ticks.append((displayLink.timestamp, displayLink.targetTimestamp, callback))
        current = record
        // Two frames past the end, so the last frame of the motion is in the log.
        if displayLink.timestamp > record.end + 2 * record.interval {
            write(record, interrupted: false)
            current = nil
            stopLink()
        }
    }

    private func write(_ record: Record, interrupted: Bool) {
        let ticks = record.ticks.map { String(format: "[%.6f,%.6f,%.6f]", $0.timestamp, $0.target, $0.callback) }.joined(separator: ",")
        let line = String(
            format: "{\"kind\":\"%@\",\"start\":%.6f,\"end\":%.6f,\"interval\":%.6f,\"frames\":%d,\"interrupted\":%@,\"ticks\":[%@]}\n",
            record.kind, record.start, record.end, record.interval, record.frames, interrupted ? "true" : "false", ticks
        )
        MotionProbe.append(line)
    }

    private nonisolated static func append(_ line: String) {
        let path = (AppPaths.appSupportDirectory as NSString).appendingPathComponent("motion.log")
        guard let data = line.data(using: .utf8) else { return }
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }
}
