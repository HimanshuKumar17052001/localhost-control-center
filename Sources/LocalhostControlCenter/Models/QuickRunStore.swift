import Combine
import Foundation
import LCCCore

/// The run box: one command at a time, run from the notch, with its output. What may
/// run there is decided by QuickCommand; the rest goes to the terminal or is copied.
@MainActor
final class QuickRunStore: ObservableObject {
    enum Phase: Equatable {
        case idle
        case running(since: Date)
        /// Exit code and seconds.
        case finished(Int32, Double)
        case stopped
        /// Not run, and why. `terminal` offers to run it there, `copy` to copy it.
        case refused(String, terminal: Bool, copy: Bool)
    }

    @Published private(set) var isOpen = false
    /// Bumped when the box should take the keyboard.
    @Published private(set) var focusRequest = 0
    @Published var command = ""
    @Published private(set) var folder: String
    @Published private(set) var phase = Phase.idle
    /// What ran, as typed: the field may hold the next command already.
    @Published private(set) var ran = ""
    @Published private(set) var output = TerminalText()

    /// Bookmarks and commands that ran before, newest first.
    var bookmarks: () -> [CommandSuggestion] = { [] }
    var recent: () -> [CommandSuggestion] = { [] }
    /// Folders offered in the box's menu, with what they are called.
    var folders: () -> [(title: String, path: String)] = { [] }
    /// Listed in Commands like any other, with a toast when the panel is closed.
    var onFinished: (CommandEvent) -> Void = { _ in }
    /// Opens the panel with the keyboard in it.
    var showPanel: () -> Void = {}

    private let home: String
    private let hook: String
    private let terminal: (String, String) throws -> Void
    private var run: CommandRun?
    private var startedAt = Date()
    private var stopping = false
    /// Counts runs, so a late answer of an earlier one changes nothing.
    private var token = 0
    /// Output on its way to the screen: at most ten updates a second.
    private var pending: TerminalText?
    private var flush: Task<Void, Never>?
    private var pickedFolder = false

    init(
        home: String = NSHomeDirectory(), hook: String = AppPaths.installedHookPath,
        terminal: @escaping (String, String) throws -> Void = { try TerminalLauncher.run($0, in: $1) }
    ) {
        self.home = home
        self.hook = hook
        self.terminal = terminal
        folder = home
    }

    var isRunning: Bool { if case .running = phase { return true } else { return false } }

    // MARK: - Opening

    /// Without a folder: the last one picked here, or the one the newest command ran in.
    func open(folder wanted: String? = nil) {
        if let wanted {
            folder = wanted
            pickedFolder = true
        } else if !pickedFolder, let last = recent().compactMap(\.folder).first {
            folder = last
        }
        isOpen = true
        focusRequest += 1
        showPanel()
    }

    /// A command that runs keeps running; its result comes as a toast.
    func close() { isOpen = false }

    func toggle() { isOpen ? close() : open() }

    func pick(folder path: String) {
        folder = path
        pickedFolder = true
    }

    func pick(_ suggestion: CommandSuggestion) {
        command = suggestion.command
        if let folder = suggestion.folder { pick(folder: folder) }
        focusRequest += 1
    }

    var suggestions: [CommandSuggestion] {
        CommandSuggestion.matching(command, bookmarks: bookmarks(), recent: recent())
    }

    // MARK: - Running

    func start() {
        guard !isRunning else { return }
        let command = self.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        ran = command
        output = TerminalText()
        if let refusal = QuickCommand.refusal(command, folder: folder, home: home) {
            refuse(refusal)
            return
        }
        token += 1
        let token = token
        stopping = false
        startedAt = Date()
        do {
            run = try QuickCommand.start(command, in: folder, hook: hook, onText: { [weak self] text in
                Task { @MainActor in self?.received(text, token: token) }
            }, onEnd: { [weak self] end in
                Task { @MainActor in self?.ended(end, token: token) }
            })
            phase = .running(since: startedAt)
            self.command = ""
        } catch {
            phase = .refused(error.localizedDescription, terminal: true, copy: true)
        }
    }

    private func refuse(_ refusal: QuickCommand.Refusal) {
        switch refusal {
        case .empty: phase = .idle
        case .cluster: phase = .refused(refusal.message, terminal: false, copy: true)
        case .needsTerminal, .guardedFolder: phase = .refused(refusal.message, terminal: true, copy: true)
        }
    }

    /// Ctrl-C's job: the command and everything it started.
    func stop() {
        guard isRunning else { return }
        stopping = true
        run?.stop()
    }

    /// The app quits: nothing it started stays behind unseen.
    func shutDown() { run?.kill() }

    private func received(_ text: TerminalText, token: Int) {
        guard token == self.token else { return }
        pending = text
        guard flush == nil else { return }
        flush = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            self?.show()
        }
    }

    private func show() {
        flush?.cancel()
        flush = nil
        if let pending { output = pending }
        pending = nil
    }

    private func ended(_ end: QuickCommand.End, token: Int) {
        guard token == self.token else { return }
        show()
        run = nil
        let seconds = Date().timeIntervalSince(startedAt)
        switch end {
        case .refused(let refusal):
            refuse(refusal)
        case .notRun(let reason):
            phase = .refused(reason, terminal: true, copy: true)
        case .exited(let code):
            phase = stopping ? .stopped : .finished(code, seconds)
            var event = CommandEvent(command: ran, exitCode: Int(code), durationSeconds: seconds, cwd: folder)
            event.stoppedByApp = stopping
            onFinished(event)
        }
    }

    // MARK: - After it

    /// The same command in a terminal window, in the same folder.
    func runInTerminal() {
        // Never a way around the cluster rule, whether the app or the shell's aliases found it.
        if case .refused(_, terminal: false, _) = phase { return }
        guard !ShellCommand.containsClusterChange(ran) else { return }
        do {
            try terminal(ran, folder)
            phase = .idle
            isOpen = false
        } catch {
            phase = .refused(error.localizedDescription, terminal: false, copy: true)
        }
    }

    func clearResult() {
        guard !isRunning else { return }
        phase = .idle
        output = TerminalText()
        ran = ""
    }
}
