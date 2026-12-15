import AppKit
import Combine
import LCCCore

/// Git worktrees of the repositories the user works in, found from the folders agents,
/// servers and commands run in.
///
/// Which worktrees exist is a few small files, read once a minute; `git status` runs
/// only while the panel is open, only for the rows in it, a few at a time, and never
/// holds git's lock. Nothing is created or removed without the user's click.
@MainActor
final class WorktreesStore: ObservableObject {
    static let pollInterval: TimeInterval = 60
    /// While the panel is open.
    static let statusInterval: TimeInterval = 15
    /// An open takes 617 ms at 60 Hz; the checks start after it.
    static let openSettle: TimeInterval = 0.7
    /// A row where nothing runs is checked again after this long, one in use every time:
    /// agents can leave dozens of worktrees behind.
    static let idleStatusAge: TimeInterval = 120

    struct Notice: Equatable {
        var text: String
        var isProblem = true
    }

    /// The form for a new worktree, opened for one repository.
    struct Draft: Equatable {
        var repo: WorktreeRepo
        /// The branch or commit it starts from.
        var start: String
        var token = UUID()
    }

    /// Repositories with more than one worktree.
    @Published private(set) var repos: [WorktreeRepo] = []
    @Published private(set) var statuses: [String: WorktreeStatus] = [:]
    /// By path: the main branch that already has everything the worktree's branch did.
    @Published private(set) var merged: [String: String] = [:]
    /// Every repository found, by common directory: where a first worktree can be made.
    @Published private(set) var known: [String] = []
    @Published var notice: Notice?
    /// "Creating feat/login…": one change at a time.
    @Published private(set) var busy: String?
    @Published var draft: Draft?

    /// Folders agents, servers and commands run in.
    var folders: () -> [String] = { [] }
    /// Agents and servers running in each worktree, by name; only those with some.
    var running: () -> [String: [String]] = { [:] }
    /// Opens the panel at Worktrees; true when the user types next, so it needs the keyboard.
    var showSection: (Bool) -> Void = { _ in }

    /// The panel is open and its Worktrees section, if any, is what the user may look at.
    var isExpanded = false {
        didSet {
            guard isExpanded != oldValue else { return }
            openTask?.cancel()
            openTask = nil
            guard isExpanded else { return }
            openTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(WorktreesStore.openSettle * 1_000_000_000))
                while !Task.isCancelled {
                    await self?.refresh(statuses: true)
                    try? await Task.sleep(nanoseconds: UInt64(WorktreesStore.statusInterval * 1_000_000_000))
                }
            }
        }
    }

    let git: GitTool?
    private let path: String
    private let home: String
    private let trash: (String) throws -> Void
    private var remembered: [String]
    /// What worktrees.json has.
    private var saved: [String]
    private var pollTask: Task<Void, Never>?
    private var openTask: Task<Void, Never>?
    private var isRefreshing = false
    private var isChecking = false
    /// Rows in the list now, by path, and when each was last checked.
    private var rows: Set<String> = []
    private var checkedAt: [String: Date] = [:]
    /// Answers of the merge check, which never change for the same two commits.
    private var mergeAnswers: [String: String?] = [:]
    private var rowsTask: Task<Void, Never>?
    /// Worktrees whose status took too long; checked again only by Refresh.
    private var slow: Set<String> = []
    /// Folders as reported, with symbolic links resolved, to match them to worktrees.
    private var realPaths: [String: String] = [:]

    init(
        git: GitTool? = GitTool.find(), path: String = AppPaths.worktreesPath, home: String = NSHomeDirectory(),
        trash: @escaping (String) throws -> Void = { try FileManager.default.trashItem(at: URL(fileURLWithPath: $0), resultingItemURL: nil) }
    ) {
        self.git = git
        self.path = path
        self.home = home
        self.trash = trash
        saved = WorktreesStore.load(path)
        remembered = saved
    }

    /// The section shows when there is a worktree to show, or while one is being made.
    var isShown: Bool { !repos.isEmpty || draft != nil || busy != nil || notice != nil }

    func start() {
        guard pollTask == nil, git != nil else { return }
        pollTask = Task { [weak self] in
            // After the first port scan, so the folders servers run in are known.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            while !Task.isCancelled {
                await self?.refresh(statuses: false)
                try? await Task.sleep(nanoseconds: UInt64(WorktreesStore.pollInterval * 1_000_000_000))
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        openTask?.cancel()
        openTask = nil
    }

    // MARK: - Reading

    /// Refresh in the header: everything again, the slow ones included.
    func refreshNow() {
        slow = []
        checkedAt = [:]
        Task { await refresh(statuses: true) }
    }

    /// Git and file reads run off the main actor; only what changed is published.
    func refresh(statuses wanted: Bool) async {
        guard let git, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let folders = Array(Set(folders()))
        let (remembered, home) = (remembered, home)

        let found = await Task.detached(priority: .utility) { () -> (result: WorktreeScanner.Result, real: [String: String]) in
            var real: [String: String] = [:]
            // Never a folder macOS guards: resolving a link reads it.
            for folder in folders where !ProtectedFolders.mayPrompt(folder, home: home) { real[folder] = WorktreeScanner.realPath(folder) }
            return (WorktreeScanner.scan(folders: folders, remembered: remembered, git: git, home: home), real)
        }.value
        realPaths = found.real
        if found.result.repos != repos { repos = found.result.repos }
        if found.result.known != known { known = found.result.known }
        remember(found.result.linked)
        if wanted { await checkRows() }
    }

    /// A row came into the list (the panel's first rows, or Show all).
    func rowAppeared(_ path: String) {
        guard rows.insert(path).inserted, isExpanded, checkedAt[path] == nil else { return }
        rowsTask?.cancel()
        rowsTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            if !Task.isCancelled { await self?.checkRows() }
        }
    }

    func rowDisappeared(_ path: String) { rows.remove(path) }

    private func checkRows() async {
        guard let git, !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let all = repos.flatMap { repo in repo.folders.map { Row(worktree: $0, commonDirectory: repo.commonDirectory) } }
        let active = running()
        let now = Date()
        let list = all.filter { row in
            let path = row.worktree.path
            guard rows.contains(path), !slow.contains(path) else { return false }
            guard let last = checkedAt[path], active[path] == nil else { return true }
            return now.timeIntervalSince(last) >= WorktreesStore.idleStatusAge
        }
        guard !list.isEmpty else { return }
        let (home, answers) = (home, mergeAnswers)
        let checked = await Task.detached(priority: .utility) { WorktreesStore.check(list, answers: answers, git: git, home: home) }.value
        slow.formUnion(checked.slow)
        mergeAnswers.merge(checked.answers) { $1 }
        for row in list { checkedAt[row.worktree.path] = now }
        // A worktree that is listed but was not checked this time keeps what it had.
        let paths = Set(all.map(\.worktree.path))
        checkedAt = checkedAt.filter { paths.contains($0.key) }
        let next = statuses.filter { paths.contains($0.key) }.merging(checked.statuses) { $1 }
        if next != statuses { statuses = next }
        let checkedPaths = Set(list.map(\.worktree.path))
        let nextMerged = merged.filter { paths.contains($0.key) && !checkedPaths.contains($0.key) }.merging(checked.merged) { $1 }
        if nextMerged != merged { merged = nextMerged }
    }

    private struct Row: Sendable {
        var worktree: GitWorktree
        var commonDirectory: String
    }

    private struct Checked: Sendable {
        var statuses: [String: WorktreeStatus] = [:]
        var merged: [String: String] = [:]
        var answers: [String: String?] = [:]
        var slow: Set<String> = []
    }

    nonisolated private static func check(_ list: [Row], answers: [String: String?], git: GitTool, home: String) -> Checked {
        var checked = Checked()
        let checks = Dictionary(uniqueKeysWithValues: Set(list.map(\.commonDirectory)).map { ($0, WorktreeMergeCheck(commonDirectory: $0, git: git)) })
        let lock = NSLock()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .utility
        for row in list {
            queue.addOperation {
                let path = row.worktree.path
                let result = Swift.Result { try WorktreeScanner.status(of: row.worktree, git: git, home: home) }
                var key: String?
                var answer: String?
                if let check = checks[row.commonDirectory], let branch = row.worktree.branch, let head = row.worktree.head,
                   !row.worktree.isMain, !check.isMain(branch), !check.isUntouched(branch, at: head) {
                    let name = ([head] + check.targets.map(\.commit)).joined(separator: "|")
                    key = name
                    answer = answers[name] ?? check.merged(head, thorough: false)?.name
                }
                lock.lock()
                defer { lock.unlock() }
                if let key { checked.answers[key] = .some(answer) }
                if let answer { checked.merged[path] = answer }
                switch result {
                case .success(let status?): checked.statuses[path] = status
                case .failure(GitError.timedOut): checked.slow.insert(path)
                default: break
                }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        return checked
    }

    /// The worktree a folder is in, among those listed.
    func owner(of folder: String) -> String? {
        WorktreeScanner.owner(of: realPaths[folder] ?? folder, among: repos.flatMap(\.folders).map(\.path))
    }

    // MARK: - Making one

    /// Opens the form for a repository; `start` is the branch it begins at, or else the
    /// one its own folder is on.
    func startDraft(commonDirectory: String, start: String? = nil) {
        guard let git, busy == nil else { return }
        notice = nil
        Task {
            let repo = await Task.detached(priority: .userInitiated) { WorktreeScanner.list(commonDirectory: commonDirectory, git: git) }.value
            if let repo {
                let main = repo.worktrees.first { $0.isMain }
                draft = Draft(repo: repo, start: start ?? main?.branch ?? main?.head ?? "HEAD")
            } else {
                notice = Notice(text: "Git could not read this repository.")
            }
            showSection(true)
        }
    }

    func branches(of repo: WorktreeRepo) async -> [String] {
        guard let git else { return [] }
        return await Task.detached(priority: .userInitiated) { NewWorktree.branches(commonDirectory: repo.commonDirectory, git: git) }.value
    }

    /// Returns why it was not made, in git's own words where they are git's; the form
    /// stays open with it. On success the form goes and the list has the new worktree.
    /// `files` are ignored ones to carry over from the repository's own folder.
    func create(branch: String, folder: String, start: String, files: [String] = [], in repo: WorktreeRepo) async -> String? {
        let branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        let folder = expand(folder)
        if let problem = NewWorktree.problem(branch: branch) { return problem }
        if folder.isEmpty { return "Type a folder." }
        guard let git, busy == nil else { return "Another change is still running." }
        busy = "Creating \(branch)…"
        defer { busy = nil }
        let home = self.home
        let result = await Task.detached(priority: .userInitiated) {
            Swift.Result { try NewWorktree.create(branch: branch, folder: folder, start: start, commonDirectory: repo.commonDirectory, git: git, home: home) }
        }.value
        if case .failure(let error) = result { return error.localizedDescription }
        var missed: [String] = []
        if !files.isEmpty, let source = WorktreesStore.source(of: repo) {
            missed = await Task.detached(priority: .userInitiated) { WorktreeFiles.copy(files, from: source, to: folder) }.value
        }
        if !remembered.contains(repo.commonDirectory) { remembered.append(repo.commonDirectory) }
        await refreshAfterChange()
        draft = nil
        let place = "Created \(branch) in \(Formatting.shortenPath(folder, home: home))"
        notice = missed.isEmpty ? Notice(text: "\(place).", isProblem: false) : Notice(text: "\(place), but could not copy \(missed.joined(separator: ", ")).")
        return nil
    }

    /// Where a new worktree's ignored files come from: the repository's own folder, or its
    /// first worktree when it has none.
    private static func source(of repo: WorktreeRepo) -> String? {
        let folders = repo.worktrees.filter { !$0.isBare && !$0.isGone }
        return (folders.first(where: \.isMain) ?? folders.first)?.path
    }

    /// The `.env` files (or what `.worktreeinclude` names) a new worktree would be without.
    func filesToCopy(in repo: WorktreeRepo) async -> [String] {
        guard let git, let source = WorktreesStore.source(of: repo), !ProtectedFolders.mayPrompt(source, home: home) else { return [] }
        return await Task.detached(priority: .userInitiated) { WorktreeFiles.toCopy(from: source, git: git) }.value
    }

    /// "~/code/x/" as a full path without the last slash.
    private func expand(_ folder: String) -> String {
        var path = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        if path == "~" || path.hasPrefix("~/") { path = home + path.dropFirst() }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    // MARK: - Removing one

    enum Answer { case cancel, remove, removeWithBranch }

    /// Checks the worktree, asks, and moves its folder to the Trash. Says why when a rule
    /// keeps it. `confirm` shows the dialog; tests answer for it.
    func remove(_ worktree: GitWorktree, in repo: WorktreeRepo, confirm: @escaping @MainActor (WorktreeRemoval) -> Answer = WorktreesStore.ask) {
        Task { await removeNow(worktree, in: repo, confirm: confirm) }
    }

    func removeNow(_ worktree: GitWorktree, in repo: WorktreeRepo, confirm: @MainActor (WorktreeRemoval) -> Answer) async {
        guard let git, busy == nil else { return }
        notice = nil
        busy = "Checking \(worktree.title)…"
        defer { busy = nil }
        let (path, common, trash) = (worktree.path, repo.commonDirectory, trash)
        let before = running()[path] ?? []
        let answer: Answer
        let check = await Task.detached(priority: .userInitiated) {
            Swift.Result { try WorktreeRemoval.check(path, commonDirectory: common, running: before, git: git) }
        }.value
        switch check {
        case .failure(let error):
            notice = Notice(text: "Not removed: \(error.localizedDescription)")
            return
        case .success(let removal):
            if let refusal = removal.refusal {
                notice = Notice(text: refusal, isProblem: false)
                return
            }
            answer = confirm(removal)
            showSection(false)
            guard answer != .cancel else { return }
        }
        busy = "Removing \(worktree.title)…"
        // Checked once more: the dialog may have been open for a while.
        let after = running()[path] ?? []
        let result = await Task.detached(priority: .userInitiated) {
            Swift.Result { try WorktreeRemoval.remove(path, commonDirectory: common, running: after, deletingBranch: answer == .removeWithBranch, git: git, trash: trash) }
        }.value
        await refreshAfterChange()
        switch result {
        case .success(let deleted):
            let kept = deleted.map { " Deleted its branch too (it was at \($0.prefix(7)))." } ?? (worktree.branch == nil ? "" : " The branch is still there.")
            notice = Notice(text: "Moved \(worktree.title) to the Trash.\(kept)", isProblem: false)
        case .failure(let error):
            notice = Notice(text: "Not removed: \(error.localizedDescription)")
        }
    }

    /// Clean Up: git forgets the worktrees of `repo` whose folders are gone.
    func forgetGone(in repos: [WorktreeRepo], confirm: @escaping @MainActor (Int) -> Bool = WorktreesStore.askToForget) async {
        guard let git, busy == nil else { return }
        let count = repos.reduce(0) { $0 + $1.gone.count }
        guard count > 0 else { return }
        let confirmed = confirm(count)
        showSection(false)
        guard confirmed else { return }
        notice = nil
        busy = "Cleaning up…"
        defer { busy = nil }
        let (folders, home) = (repos.map(\.commonDirectory), home)
        let result = await Task.detached(priority: .userInitiated) {
            Swift.Result { try folders.map { try WorktreeRemoval.forgetGone(commonDirectory: $0, git: git, home: home) } }
        }.value
        await refreshAfterChange()
        switch result {
        case .success(let counts):
            let (forgotten, kept) = (counts.reduce(0) { $0 + $1.forgotten }, counts.reduce(0) { $0 + $1.kept })
            let stays = kept == 0 ? "" : " Kept \(kept): locked, unfinished, on another disk, or with commits on no branch."
            notice = Notice(text: "Git forgot \(forgotten) \(forgotten == 1 ? "worktree" : "worktrees").\(stays)", isProblem: false)
        case .failure(let error):
            notice = Notice(text: "Not cleaned up: \(error.localizedDescription)")
        }
    }

    static func askToForget(_ count: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = count == 1 ? "Forget 1 worktree whose folder is gone?" : "Forget \(count) worktrees whose folders are gone?"
        alert.informativeText = "Git still lists them. No file and no branch is deleted. Any whose commits are on no branch stay listed, so no work is lost."
        alert.addButton(withTitle: "Forget")
        alert.addButton(withTitle: "Cancel")
        return AppDialog.run(alert) == .alertFirstButtonReturn
    }

    /// Lock keeps a worktree from every cleanup, git's own included, until Unlock.
    func setLocked(_ locked: Bool, _ worktree: GitWorktree, in repo: WorktreeRepo) async {
        guard let git, busy == nil else { return }
        let (path, common) = (worktree.path, repo.commonDirectory)
        let result = await Task.detached(priority: .userInitiated) {
            Swift.Result { try WorktreeRemoval.setLocked(locked, path, commonDirectory: common, git: git) }
        }.value
        if case .failure(let error) = result { notice = Notice(text: "Not \(locked ? "locked" : "unlocked"): \(error.localizedDescription)") }
        await refreshAfterChange()
    }

    static func ask(_ removal: WorktreeRemoval) -> Answer {
        let alert = NSAlert()
        alert.messageText = "Remove the worktree \(removal.worktree.title)?"
        alert.informativeText = removal.explanation()
        let remove = alert.addButton(withTitle: "Move to Trash")
        remove.hasDestructiveAction = true
        // Return cancels: the folder goes only with a click on its button.
        remove.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        // Offered only when nothing on the branch is missing from main, and never preselected.
        let branch = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        if let name = removal.worktree.branch, let main = removal.mergedInto {
            branch.title = "Also delete the branch \(Formatting.truncateMiddle(name, maxLength: 32)): \(main) has all its changes"
            branch.sizeToFit()
            alert.accessoryView = branch
        }
        guard AppDialog.run(alert) == .alertFirstButtonReturn else { return .cancel }
        return branch.state == .on ? .removeWithBranch : .remove
    }

    /// The list right after a change, even when a poll is under way.
    private func refreshAfterChange() async {
        while isRefreshing || isChecking { try? await Task.sleep(nanoseconds: 50_000_000) }
        await refresh(statuses: isExpanded)
    }

    // MARK: - Opening one

    func open(_ worktree: GitWorktree, in app: FolderApp) {
        guard folderIsThere(worktree) else { return }
        FolderOpener.remember(app)
        FolderOpener.open(worktree.path, in: app) { [weak self] in self?.notice = Notice(text: $0) }
    }

    func showInFinder(_ worktree: GitWorktree) {
        if folderIsThere(worktree) { FolderOpener.showInFinder(worktree.path) }
    }

    private func folderIsThere(_ worktree: GitWorktree) -> Bool {
        if FileManager.default.fileExists(atPath: worktree.path) { return true }
        notice = Notice(text: "The folder \(Formatting.shortenPath(worktree.path, home: home)) is gone.")
        return false
    }

    // MARK: - Remembering

    private struct File: Codable { var repositories: [String] }

    /// Repositories with worktrees stay listed after a restart, when nothing runs there.
    private func remember(_ list: [String]) {
        let next = Array(list.sorted().prefix(40))
        remembered = next
        guard next != saved else { return }
        saved = next
        guard let data = try? JSONEncoder().encode(File(repositories: next)) else { return }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }

    private static func load(_ path: String) -> [String] {
        FileManager.default.contents(atPath: path).flatMap { try? JSONDecoder().decode(File.self, from: $0) }?.repositories ?? []
    }
}
