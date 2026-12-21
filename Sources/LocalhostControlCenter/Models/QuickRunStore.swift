import Combine
import Foundation
import LCCCore

/// A command and the folder it runs in: how a bookmark knows it runs in the run box.
struct RunningCommand: Hashable {
    var command: String
    var folder: String
}

/// The run box: commands run from the notch, several at once, each with its output. What
/// may run there is decided by QuickCommand; the rest goes to the terminal or is copied.
@MainActor
final class QuickRunStore: ObservableObject {
    /// One command that runs or has run here.
    struct Run: Identifiable, Equatable {
        enum State: Equatable {
            case running
            /// Exit code and seconds.
            case finished(Int32, Double)
            case stopped
        }

        let id: UUID
        let command: String
        let folder: String
        let startedAt: Date
        var state = State.running
        var output = TerminalText()

        var isRunning: Bool { state == .running }
    }

    /// A command that still ran when the app was force-quit or crashed. Its output is gone;
    /// it can be stopped, or left running and taken off the list.
    struct LeftOver: Identifiable, Equatable {
        var record: RunRecord
        var id: String { record.key }
        var command: String { record.command }
        var folder: String { record.folder }
        var startedAt: Date { record.startedAt }
        var stopping = false
    }

    /// Not run, and why. `terminal` offers to run it there.
    struct Refused: Equatable {
        var command = ""
        var folder = ""
        var message: String
        var terminal = false
    }

    /// A folder offered in the box's folder list.
    struct Place: Equatable {
        enum Kind { case home, recent, worktree }
        var title: String
        var path: String
        var kind: Kind
    }

    @Published private(set) var isOpen = false
    /// Bumped when the box should take the keyboard.
    @Published private(set) var focusRequest = 0
    @Published var command = "" {
        didSet {
            guard command != oldValue else { return }
            guard refuses(command) else { return refreshListing() }
            // Typed, dragged or dictated in: PanelApplication stops a paste before this. The
            // field would go on showing the text. While someone types it is taken back as an
            // edit, which leaves the cursor at the end and Command-Z working.
            command = oldValue
            if let editor = PanelApplication.runBoxEditor {
                DispatchQueue.main.async { editor.insertText(oldValue, replacementRange: NSRange(location: 0, length: editor.string.utf16.count)) }
            } else {
                fieldID += 1
            }
        }
    }
    /// Another one makes a new field, which shows the command again.
    @Published private(set) var fieldID = 0
    /// Where the next command runs. Starts at the home folder and stays where the user
    /// (or a `cd`) leaves it until the app restarts.
    @Published var folder: String
    /// Newest first.
    @Published private(set) var runs: [Run] = []
    /// The run whose output shows: one at a time, so the box stays short.
    @Published private(set) var expanded: UUID?
    @Published private(set) var refused: Refused?
    @Published private(set) var runningCount = 0
    /// Newest first.
    @Published private(set) var leftOver: [LeftOver] = []

    /// The folder list is open in place of the suggestions.
    @Published private(set) var isBrowsing = false
    @Published var folderQuery = "" { didSet { if folderQuery != oldValue { refreshListing() } } }
    @Published private(set) var listing: FolderBrowser.Listing?

    /// Bookmarks and commands that ran before, newest first.
    var bookmarks: () -> [CommandSuggestion] = { [] }
    var recent: () -> [CommandSuggestion] = { [] }
    /// Home, recent folders and worktrees, for the folder list.
    var places: () -> [Place] = { [] }
    var isBookmarked: (String, String) -> Bool = { _, _ in false }
    /// Saves a command with its folder. Returns what is wrong, if anything.
    var saveBookmark: (String, String) -> String? = { _, _ in nil }
    var showBookmarks: () -> Void = {}
    /// Listed in Commands like any other, with a toast when the panel is closed.
    var onFinished: (CommandEvent) -> Void = { _ in }
    /// Puts the scripts that the shell needs in place, should they be gone.
    var prepare: () -> Void = {}
    /// Opens the panel with the keyboard in it.
    var showPanel: () -> Void = {}
    /// Output that nobody sees waits until the panel opens (`catchUp`).
    var isVisible: () -> Bool = { true }
    /// What runs now, left over from before included, whenever that changes: Bookmarks
    /// shows its own as running.
    var onRunningChange: (Set<RunningCommand>) -> Void = { _ in }
    /// The shell found that a command changes a cluster, through an alias the app can't
    /// see: a bookmark of it becomes copy only.
    var onClusterRefusal: (RunningCommand) -> Void = { _ in }

    static let maxRunning = 8
    /// Finished ones beyond this leave the list, oldest first.
    static let maxKept = 8

    private let home: String
    private let hook: String
    private let guardFolder: String
    private let terminal: (String, String) throws -> Void
    private let recordsPath: String
    /// What runs now, as written to `recordsPath`.
    private var records: [UUID: RunRecord] = [:]
    private var leftOverWatch: Task<Void, Never>?

    /// What goes with a command while it runs.
    private struct Live {
        var process: CommandRun
        var stopping = false
        /// Output on its way to the screen.
        var pending: TerminalText?
    }

    private var live: [UUID: Live] = [:]
    /// At most ten screen updates a second, for all of them together.
    private var flush: Task<Void, Never>?
    private var listTask: Task<Void, Never>?

    init(
        home: String = NSHomeDirectory(), hook: String = AppPaths.installedHookPath, guardFolder: String = AppPaths.guardDirectory,
        terminal: @escaping (String, String) throws -> Void = { try TerminalLauncher.run($0, in: $1) },
        records: String = AppPaths.current.runRecordsPath
    ) {
        self.home = home
        recordsPath = records
        self.hook = hook
        self.guardFolder = guardFolder
        self.terminal = terminal
        folder = home
    }

    // MARK: - Opening

    func open(folder wanted: String? = nil) {
        if let wanted { folder = wanted }
        isBrowsing = false
        isOpen = true
        focusRequest += 1
        showPanel()
    }

    /// Commands that run keep running; their results come as toasts.
    func close() {
        isOpen = false
        isBrowsing = false
    }

    func toggle() { isOpen ? close() : open() }

    func pick(_ suggestion: CommandSuggestion) {
        // Not its folder either: what is in the field would run there.
        guard !refuses(suggestion.command) else { return }
        command = suggestion.command
        if let folder = suggestion.folder { self.folder = folder }
        focusRequest += 1
    }

    var suggestions: [CommandSuggestion] {
        // Several lines are a block that was pasted or written: nothing to complete.
        command.contains("\n") ? [] : CommandSuggestion.matching(command, bookmarks: bookmarks(), recent: recent())
    }

    // MARK: - Folders

    /// One line of the folder list.
    struct Entry: Identifiable, Equatable {
        enum Kind { case up, inside, home, recent, worktree }
        var kind: Kind
        var title: String
        var path: String
        var id: String { "\(kind)|\(path)" }
        /// One jump to a known folder closes the list; a step up or in keeps it open for
        /// the next one.
        var isJump: Bool { kind != .up && kind != .inside }
    }

    func browse() {
        folderQuery = ""
        isBrowsing = true
        refreshListing(again: true)
        focusRequest += 1
    }

    func endBrowsing() {
        guard isBrowsing else { return }
        isBrowsing = false
        folderQuery = ""
        focusRequest += 1
    }

    /// Up, the folders inside, then home, recent folders and worktrees, as far as they fit
    /// what is typed.
    var entries: [Entry] {
        let (path, name) = FolderBrowser.split(folderQuery)
        let base = FolderBrowser.resolve(path, in: folder, home: home)
        var entries: [Entry] = []
        if folderQuery.isEmpty, let parent = FolderBrowser.parent(of: folder) {
            entries.append(Entry(kind: .up, title: parent == "/" ? "/" : (parent as NSString).lastPathComponent, path: parent))
        }
        if let listing, listing.folder == base {
            entries += FolderBrowser.matching(name, in: listing.names).map { Entry(kind: .inside, title: $0, path: FolderBrowser.resolve($0, in: base)) }
        }
        guard path.isEmpty else { return entries }
        var seen = Set(entries.filter { $0.kind == .up }.map(\.path) + [folder])
        entries += places().filter { place in
            (name.isEmpty || place.title.localizedCaseInsensitiveContains(name) || place.path.localizedCaseInsensitiveContains(name)) && seen.insert(place.path).inserted
        }.map { Entry(kind: $0.kind == .home ? .home : $0.kind == .recent ? .recent : .worktree, title: $0.title, path: $0.path) }
        return entries
    }

    func go(to entry: Entry) {
        folder = entry.path
        refused = nil
        folderQuery = ""
        if entry.isJump { endBrowsing() } else { refreshListing(again: true) }
    }

    /// Return in the folder field: the path typed, or the first folder that fits.
    func goToTyped() {
        let typed = folderQuery.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else {
            endBrowsing()
            return
        }
        let path = FolderBrowser.resolve(typed, in: folder, home: home)
        if exists(path) {
            folder = path
            refused = nil
            endBrowsing()
        } else if let first = entries.first {
            go(to: first)
        } else {
            refused = Refused(message: "There is no folder “\(typed)” here.")
        }
    }

    /// Folders that complete a `cd` being typed, as the whole command.
    var completions: [(title: String, command: String)] {
        guard !isBrowsing, let typed = FolderBrowser.typedPath(afterCd: command) else { return [] }
        let (path, name) = FolderBrowser.split(typed)
        guard let listing, listing.folder == FolderBrowser.resolve(path, in: folder, home: home) else { return [] }
        let lead = path.isEmpty || path.hasSuffix("/") ? path : path + "/"
        return FolderBrowser.matching(name, in: listing.names).map { ($0, "cd " + FolderBrowser.escaped(lead + $0) + "/") }
    }

    func complete(with command: String) {
        self.command = command
        focusRequest += 1
    }

    /// Reads the folder the list or the `cd` needs, off the main thread.
    private func refreshListing(again: Bool = false) {
        let typed = isBrowsing ? folderQuery : FolderBrowser.typedPath(afterCd: command)
        guard let typed else { return }
        let wanted = FolderBrowser.resolve(FolderBrowser.split(typed).folder, in: folder, home: home)
        guard again || listing?.folder != wanted else { return }
        let home = home
        listTask?.cancel()
        listTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { FolderBrowser.list(wanted, home: home) }.value
            if !Task.isCancelled { self?.listing = found }
        }
    }

    /// Looking into a guarded folder would make macOS ask, so it is taken at its word.
    private func exists(_ path: String) -> Bool {
        ProtectedFolders.mayPrompt(path, home: home) || FolderBrowser.isFolder(path)
    }

    // MARK: - Running

    /// Runs what is typed, beside whatever runs already.
    func start() {
        let command = QuickCommand.clean(self.command)
        guard !command.isEmpty else { return }
        if changeFolder(command) { return }
        if start(command, in: folder) { self.command = "" }
    }

    /// A plain `cd` moves the box: no shell is needed, and there is nothing to show.
    private func changeFolder(_ command: String) -> Bool {
        guard let typed = FolderBrowser.destination(ofCd: command) else { return false }
        let path = FolderBrowser.resolve(typed, in: folder, home: home)
        if exists(path) {
            folder = path
            self.command = ""
            refused = nil
        } else {
            refused = Refused(message: "There is no folder “\(typed)” in \(Formatting.shortenPath(folder, home: home)).")
        }
        return true
    }

    /// A bookmark's Run: in the box, beside whatever runs. One that runs already, here or
    /// left over from before the app quit, is shown instead of started twice: a second dev
    /// server would only find its port taken. It goes on when the panel closes. The box
    /// goes to its folder, unless a command is half typed there: that one stays where the
    /// user meant it to run.
    func run(_ command: String, in folder: String) {
        if let running = runningRun(command, in: folder) {
            refused = nil
            expanded = running.id
        } else if leftOverRun(command, in: folder) != nil {
            // Its row with Stop is at the top of the panel.
            refused = nil
        } else if start(command, in: folder), self.command.isEmpty {
            self.folder = folder
        }
        open()
    }

    /// Opens the box with its output. One left over from before has none: its row is at
    /// the top of the panel, above the box.
    func showOutput(_ command: String, in folder: String) {
        if let running = runningRun(command, in: folder) { expanded = running.id }
        open()
    }

    /// Stops it and everything it started, as its Stop in the box does.
    func stop(_ command: String, in folder: String) {
        if let running = runningRun(command, in: folder) {
            stop(running.id)
        } else if let left = leftOverRun(command, in: folder) {
            stopLeftOver(left.id)
        }
    }

    private func runningRun(_ command: String, in folder: String) -> Run? {
        runs.first { $0.isRunning && $0.command == command && $0.folder == folder }
    }

    private func leftOverRun(_ command: String, in folder: String) -> LeftOver? {
        leftOver.first { $0.command == command && $0.folder == folder }
    }

    private func noteRunning() {
        let here = runs.filter(\.isRunning).map { RunningCommand(command: $0.command, folder: $0.folder) }
        onRunningChange(Set(here + leftOver.map { RunningCommand(command: $0.command, folder: $0.folder) }))
    }

    /// Again, in the folder it ran in.
    func runAgain(_ id: UUID) {
        guard let run = runs.first(where: { $0.id == id }), !run.isRunning else { return }
        if start(run.command, in: run.folder) { remove(id) }
    }

    @discardableResult
    private func start(_ command: String, in folder: String) -> Bool {
        refused = nil
        if let refusal = QuickCommand.refusal(command, folder: folder, home: home) {
            refuse(refusal, command, folder)
            return false
        }
        guard live.count < QuickRunStore.maxRunning else {
            refused = Refused(command: command, folder: folder, message: "\(QuickRunStore.maxRunning) commands are running here. Stop one first, or use your terminal.", terminal: true)
            return false
        }
        let id = UUID()
        let key = UUID().uuidString
        prepare()
        do {
            let process = try QuickCommand.start(command, in: folder, hook: hook, guardFolder: guardFolder, key: key, onText: { [weak self] text in
                Task { @MainActor in self?.received(text, id) }
            }, onEnd: { [weak self] end, folder in
                Task { @MainActor in self?.ended(end, folder, id) }
            })
            live[id] = Live(process: process)
            if let shell = ProcessInfoReader.bsdInfo(of: process.pid) {
                records[id] = RunRecord(key: key, pid: process.pid, startedAt: shell.startedAt, command: command, folder: folder)
                saveRecords()
            }
        } catch {
            refused = Refused(command: command, folder: folder, message: error.localizedDescription, terminal: true)
            return false
        }
        runs.insert(Run(id: id, command: command, folder: folder, startedAt: Date()), at: 0)
        expanded = id
        trim()
        runningCount = live.count
        noteRunning()
        return true
    }

    private func refuse(_ refusal: QuickCommand.Refusal, _ command: String, _ folder: String) {
        refused = Refused(command: command, folder: folder, message: refusal.message, terminal: refusal != .cluster && refusal != .unchecked)
    }

    /// Ctrl-C's job: the command and everything it started.
    func stop(_ id: UUID) {
        guard live[id] != nil else { return }
        live[id]?.stopping = true
        live[id]?.process.stop()
    }

    /// The app quits: nothing it started stays behind unseen.
    func shutDown() {
        live.values.forEach { $0.process.kill() }
        records = [:]
        saveRecords()
    }

    // MARK: - Left over from before

    /// Finds the commands that a force quit or a crash left running, at launch. True when
    /// there are some.
    @discardableResult
    func findLeftOver() -> Bool {
        let found = LeftOverRuns.load(from: recordsPath)
            .filter { record in !records.values.contains { $0.key == record.key } && !LeftOverRuns.members(of: record).isEmpty }
            .sorted { $0.startedAt > $1.startedAt }
        leftOver = found.map { LeftOver(record: $0) }
        saveRecords()
        watchLeftOver()
        noteRunning()
        return !leftOver.isEmpty
    }

    /// Asks it to end, and ends what is left of it 3 seconds later. Only its own processes,
    /// checked again before each signal.
    func stopLeftOver(_ key: String) {
        guard let index = leftOver.firstIndex(where: { $0.id == key }), !leftOver[index].stopping else { return }
        leftOver[index].stopping = true
        let record = leftOver[index].record
        LeftOverRuns.members(of: record).forEach { _ = kill($0, SIGTERM) }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(CommandRun.grace * 1_000_000_000))
            LeftOverRuns.members(of: record).forEach { _ = kill($0, SIGKILL) }
            self?.refreshLeftOver()
        }
    }

    /// Leaves it running and off the list.
    func keepLeftOver(_ key: String) {
        leftOver.removeAll { $0.id == key }
        saveRecords()
        noteRunning()
    }

    /// Drops the ones that ended by themselves.
    private func refreshLeftOver() {
        let running = leftOver.filter { !LeftOverRuns.members(of: $0.record).isEmpty }
        if running != leftOver {
            leftOver = running
            saveRecords()
            noteRunning()
        }
    }

    private func watchLeftOver() {
        leftOverWatch?.cancel()
        guard !leftOver.isEmpty else { return }
        leftOverWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.refreshLeftOver()
                if self.leftOver.isEmpty { return }
            }
        }
    }

    /// The commands that run now and the ones left over, for the next launch.
    private func saveRecords() {
        LeftOverRuns.save(Array(records.values) + leftOver.map(\.record), to: recordsPath)
    }

    private func received(_ text: TerminalText, _ id: UUID) {
        guard live[id] != nil else { return }
        live[id]?.pending = text
        guard flush == nil else { return }
        flush = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            self?.flush = nil
            if self?.isVisible() == true { self?.catchUp() }
        }
    }

    func catchUp() { live.keys.forEach(show) }

    private func show(_ id: UUID) {
        guard let text = live[id]?.pending, let index = runs.firstIndex(where: { $0.id == id }) else { return }
        live[id]?.pending = nil
        if runs[index].output != text { runs[index].output = text }
    }

    private func ended(_ end: QuickCommand.End, _ lastFolder: String?, _ id: UUID) {
        defer { noteRunning() }
        show(id)
        if records.removeValue(forKey: id) != nil { saveRecords() }
        guard let stopping = live.removeValue(forKey: id)?.stopping, let index = runs.firstIndex(where: { $0.id == id }) else { return }
        runningCount = live.count
        let run = runs[index]
        let seconds = Date().timeIntervalSince(run.startedAt)
        switch end {
        case .refused(let refusal):
            runs.remove(at: index)
            refuse(refusal, run.command, run.folder)
            if refusal == .cluster { onClusterRefusal(RunningCommand(command: run.command, folder: run.folder)) }
            // Back in the field, to change it.
            if command.isEmpty { command = run.command }
        case .notRun(let reason):
            runs.remove(at: index)
            refused = Refused(command: run.command, folder: run.folder, message: reason, terminal: true)
        case .exited(let code):
            runs[index].state = stopping ? .stopped : .finished(code, seconds)
            // It changed the folder (`cd api && npm i`, `z shop`): so does the box, unless
            // the user has moved on since.
            if let lastFolder, lastFolder != run.folder, folder == run.folder, runs.first?.id == id { folder = lastFolder }
            var event = CommandEvent(command: run.command, exitCode: Int(code), durationSeconds: seconds, cwd: run.folder)
            event.stoppedByApp = stopping
            onFinished(event)
        }
    }

    // MARK: - The list

    func toggleOutput(_ id: UUID) { expanded = expanded == id ? nil : id }

    func remove(_ id: UUID) {
        runs.removeAll { $0.id == id && !$0.isRunning }
    }

    func clearFinished() { runs.removeAll { !$0.isRunning } }

    func dismissRefusal() { refused = nil }

    /// Too long for the field: says so, and leaves what is there.
    func refuses(_ text: String) -> Bool {
        guard let message = QuickCommand.tooLong(text) else { return false }
        refused = Refused(message: message)
        return true
    }

    private func trim() {
        while runs.count > QuickRunStore.maxKept, let last = runs.lastIndex(where: { !$0.isRunning }) { runs.remove(at: last) }
    }

    /// The same command in a terminal window, in the same folder. Never a way around the
    /// cluster rule: what the shell refused is not offered here, and the terminal's shell
    /// checks again, with its aliases (TerminalLauncher).
    func runInTerminal(_ command: String, in folder: String) {
        guard !ShellCommand.containsClusterChange(command), refused?.command != command || refused?.terminal == true else { return }
        do {
            try terminal(command, folder)
            refused = nil
            close()
        } catch {
            refused = Refused(command: command, folder: folder, message: error.localizedDescription)
        }
    }

    // MARK: - Bookmarks

    func bookmark(_ run: Run) {
        if isBookmarked(run.command, run.folder) {
            showBookmarks()
        } else if let problem = saveBookmark(run.command, run.folder) {
            refused = Refused(message: problem)
        } else {
            // The bookmarks are another store's: the row reads them again.
            objectWillChange.send()
        }
    }
}
