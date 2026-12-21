import Combine
import Foundation
import LCCCore

/// Saved commands, in the user's order, kept in bookmarks.json. Run starts one in the
/// app's run box, where it goes on in the background; one that needs a real terminal
/// (ssh, vim, a guarded folder) opens a terminal window instead. A command that may
/// change a cluster is offered for copying only, so the terminal's production check
/// applies: the rule of Re-run in Commands.
@MainActor
final class BookmarksStore: ObservableObject {
    /// One line at the top of the section.
    struct Notice: Equatable {
        var text: String
        /// Red for a failure, blue for a plain result such as an import.
        var isProblem = true
    }

    /// A command row's Bookmark: the section opens its form with these filled in.
    struct Draft: Equatable {
        var command: String
        var directory: String?
        var clusterChange: Bool
    }

    @Published private(set) var bookmarks: [Bookmark] = []
    @Published var notice: Notice?
    /// What went wrong with bookmarks.json at launch. Stays until dismissed.
    @Published var fileNotice: String?
    @Published var draft: Draft?
    /// Commands the run box runs now, by command and folder.
    @Published private(set) var running: Set<RunningCommand> = []

    /// The run box's side of Run, Show Output and Stop (QuickRunStore), set by the app.
    var runHere: (RunningCommand) -> Void = { _ in }
    var showHere: (RunningCommand) -> Void = { _ in }
    var stopHere: (RunningCommand) -> Void = { _ in }

    private var book = BookmarkBook()
    private let path: String
    private let home: String
    private let launch: (String, String?) throws -> Void
    /// False while bookmarks.json could not be read: saving would replace it.
    private var canSave = true

    init(
        path: String = AppPaths.bookmarksPath, home: String = NSHomeDirectory(),
        launch: @escaping (String, String?) throws -> Void = { try TerminalLauncher.run($0, in: $1) }
    ) {
        self.path = path
        self.home = home
        self.launch = launch
        switch BookmarkFile.load(from: path) {
        case .loaded(let loaded):
            book = loaded
        case .setAside(let keptAs):
            fileNotice = "Could not read bookmarks.json. It was kept as \((keptAs as NSString).lastPathComponent)."
        case .unreadable(let reason):
            canSave = false
            fileNotice = "Changes are not saved: could not read bookmarks.json. \(reason)"
        }
        bookmarks = book.bookmarks
    }

    // MARK: - Changes

    /// Adds a bookmark at the top. Returns what is wrong with the input, if anything.
    func add(command: String, name: String, directory: String, clusterChange: Bool = false) -> String? {
        var next = book
        do {
            try next.add(command: command, name: name, directory: directory, clusterChange: clusterChange, home: home)
        } catch {
            return error.localizedDescription
        }
        apply(next)
        return nil
    }

    /// Returns what is wrong with the input, if anything.
    func update(_ id: UUID, command: String, name: String, directory: String) -> String? {
        var next = book
        do {
            try next.update(id: id, command: command, name: name, directory: directory, home: home)
        } catch {
            return error.localizedDescription
        }
        apply(next)
        return nil
    }

    func delete(_ id: UUID) {
        var next = book
        next.delete(id: id)
        apply(next)
    }

    func move(_ id: UUID, by offset: Int) {
        var next = book
        next.move(id: id, by: offset)
        apply(next)
    }

    /// A command row's Bookmark. A command already saved for the same folder is only
    /// pointed out; otherwise the section's form opens with it filled in.
    func prepare(_ record: CommandRecord) {
        let event = record.event
        if let existing = book.bookmark(running: event.command, in: event.cwd, home: home) {
            notice = Notice(text: "Already in Bookmarks: \(existing.displayTitle)", isProblem: false)
            return
        }
        notice = nil
        draft = Draft(command: event.command, directory: event.cwd, clusterChange: event.clusterChange || event.prodContext != nil)
    }

    /// True when the command is saved for `folder`; a bookmark without a folder runs in
    /// the home folder.
    func has(_ command: String, in folder: String) -> Bool {
        book.bookmark(running: command, in: folder, home: home) != nil || (folder == home && book.bookmark(running: command, in: nil, home: home) != nil)
    }

    // MARK: - Run

    /// In the run box, in its folder, where it goes on when the panel closes. One that
    /// needs a real terminal opens a terminal window, as before.
    func run(_ bookmark: Bookmark) {
        guard !bookmark.requiresTerminalReview else { return refuseClusterChange() }
        if bookmark.needsTerminal(home: home) != nil { return runInTerminal(bookmark) }
        let folder = bookmark.folder(home: home)
        guard access(folder + "/.", X_OK) == 0 else { return folderUnavailable(folder) }
        notice = nil
        runHere(key(of: bookmark))
    }

    /// A terminal window of its own, in its folder: for a program that needs one, or
    /// when the user asks for it.
    func runInTerminal(_ bookmark: Bookmark) {
        guard !bookmark.requiresTerminalReview else { return refuseClusterChange() }
        do {
            try launch(bookmark.command, bookmark.directory)
            notice = nil
        } catch TerminalLauncher.LaunchError.unavailableDirectory(let folder) {
            folderUnavailable(folder)
        } catch {
            notice = Notice(text: "Could not run: \(error.localizedDescription)")
        }
    }

    func isRunning(_ bookmark: Bookmark) -> Bool { running.contains(key(of: bookmark)) }

    func showOutput(_ bookmark: Bookmark) { showHere(key(of: bookmark)) }

    func stop(_ bookmark: Bookmark) { stopHere(key(of: bookmark)) }

    /// From the run box, whenever what runs there changes.
    func runningChanged(_ now: Set<RunningCommand>) {
        if now != running { running = now }
    }

    /// The run box's shell refused it: it changes a cluster through an alias the app
    /// can't see. Its bookmark is copied only from now on.
    func clusterChangeFound(_ found: RunningCommand) {
        var next = book
        for bookmark in book.bookmarks where key(of: bookmark) == found { next.markClusterChange(id: bookmark.id) }
        apply(next)
    }

    private func key(of bookmark: Bookmark) -> RunningCommand {
        RunningCommand(command: bookmark.command, folder: bookmark.folder(home: home))
    }

    private func refuseClusterChange() {
        notice = Notice(text: "Copy this command and check the cluster in your terminal before running it.")
    }

    private func folderUnavailable(_ folder: String) {
        notice = Notice(text: "Not run: the folder “\(Formatting.shortenPath(folder, home: home))” is unavailable. Edit the bookmark to change it.")
    }

    // MARK: - Import and export

    /// Adds the file's bookmarks after the user's own; ones already saved are skipped.
    func importBookmarks(from url: URL) {
        let imported: BookmarkBook
        do {
            imported = try BookmarkBook.decode(try Data(contentsOf: url))
        } catch is DecodingError {
            notice = Notice(text: "Could not import: \(url.lastPathComponent) is not a bookmarks file.")
            return
        } catch {
            notice = Notice(text: "Could not import: \(error.localizedDescription)")
            return
        }
        var next = book
        let result = next.merge(imported.bookmarks, home: home)
        notice = Notice(text: result.summary, isProblem: false)
        apply(next)
    }

    func exportBookmarks(to url: URL) {
        do {
            try BookmarkFile.writePrivately(try book.encoded(), to: url.path)
            let count = book.bookmarks.count
            notice = Notice(text: "Exported \(count) \(count == 1 ? "bookmark" : "bookmarks") to \(url.lastPathComponent).", isProblem: false)
        } catch {
            notice = Notice(text: "Could not export: \(error.localizedDescription)")
        }
    }

    // MARK: - Saving

    /// Keeps `next` and writes it. Saving is synchronous: the file is small and changes
    /// only when the user acts. A failure replaces the notice.
    private func apply(_ next: BookmarkBook) {
        guard next != book else { return }
        book = next
        bookmarks = next.bookmarks
        guard canSave else { return }
        do {
            try BookmarkFile.save(next, to: path)
        } catch {
            notice = Notice(text: "Could not save bookmarks: \(error.localizedDescription)")
        }
    }
}
