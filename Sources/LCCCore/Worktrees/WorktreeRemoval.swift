import Darwin
import Foundation

/// What is known about a worktree just before it is removed, and the rules that decide
/// whether it may be.
///
/// `git worktree remove` alone is not careful enough for one click: it deletes files git
/// ignores (an `.env` with keys in it) for good and without a word, and removes a
/// worktree whose commits are on no branch. So the app refuses the second, says the
/// first, and moves the folder to the Trash instead of deleting it.
public struct WorktreeRemoval: Equatable, Sendable {
    public var worktree: GitWorktree
    /// With its ignored files; nil when the folder is gone.
    public var status: WorktreeStatus?
    /// "rebase", "merge"…: started there and not finished.
    public var unfinished: String?
    public var hasSubmodules = false
    /// No branch, remote branch or tag has the commit it is at.
    public var commitsOnNoBranch = false
    /// The main branch that already has everything its branch did ("main"), or nil.
    public var mergedInto: String?
    /// Commits of its branch that no remote has; nil without a remote.
    public var notPushed: Int?
    /// Agents and servers running in it: "Claude Code", "node on port 3000".
    public var running: [String] = []
    /// A shell sits in it, waiting: not a reason to keep it, but worth saying.
    public var hasOpenShell = false

    public init(worktree: GitWorktree, status: WorktreeStatus? = nil, unfinished: String? = nil, hasSubmodules: Bool = false, commitsOnNoBranch: Bool = false, notPushed: Int? = nil, running: [String] = []) {
        self.worktree = worktree
        self.status = status
        self.unfinished = unfinished
        self.hasSubmodules = hasSubmodules
        self.commitsOnNoBranch = commitsOnNoBranch
        self.notPushed = notPushed
        self.running = running
    }

    /// Why it stays, with what to do about it. Nil when it may be removed.
    public var refusal: String? {
        let name = worktree.title
        if worktree.isMain || worktree.isBare { return "This is the repository's own folder, not an extra worktree." }
        if let reason = worktree.lockReason {
            return "\(name) is locked\(reason.isEmpty ? "" : " (\(reason))"). Unlock it first, in its menu."
        }
        if !running.isEmpty {
            return "\(running.joined(separator: " and ")) \(running.count == 1 ? "is" : "are") running in \(name). Stop \(running.count == 1 ? "it" : "them") first."
        }
        if let unfinished { return "\(name) has an unfinished \(unfinished). Finish or abort it first." }
        if let count = status?.uncommitted, count > 0 {
            return "\(name) has \(count) uncommitted \(count == 1 ? "file" : "files"). Commit or stash \(count == 1 ? "it" : "them") first."
        }
        if hasSubmodules { return "\(name) has submodules, which may hold work of their own. Remove it with git." }
        if commitsOnNoBranch { return "Its commits are on no branch and would be lost. Make a branch there first: git switch -c name." }
        if status == nil && !worktree.isGone { return "Git could not check \(name), so it stays." }
        return nil
    }

    /// The confirmation's text: what goes, what stays, and what git would not have said.
    public func explanation(home: String = NSHomeDirectory()) -> String {
        let folder = Formatting.shortenPath(worktree.path, home: home)
        var parts: [String] = []
        if worktree.isGone {
            parts.append("Its folder, \(folder), is already gone. Git forgets the worktree.")
        } else {
            parts.append("Its folder, \(folder), moves to the Trash.")
        }
        if let branch = worktree.branch {
            let commits = mergedInto != nil ? "" : notPushed.flatMap { $0 > 0 ? ", with \($0 == 1 ? "1 commit that is" : "\($0) commits that are") not pushed" : nil } ?? ""
            parts.append("The branch \(branch) stays\(commits)\(mergedInto == nil ? "" : ", unless you tick the box").")
        }
        if hasOpenShell { parts.append("A terminal is still open in it.") }
        var text = parts.joined(separator: " ")
        if let list = WorktreeRemoval.ignoredList(status?.ignored ?? []) {
            text += "\n\nFiles git ignores go with it: \(list). They are in no commit, so take them out of the Trash if you still need them."
        }
        return text
    }

    /// Folders that a build or an install makes again, named last.
    static let generated: Set<String> = [
        "node_modules", ".build", "build", "dist", "out", "target", ".next", ".nuxt", ".turbo", ".cache", ".venv", "venv",
        "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", "DerivedData", "Pods", "vendor", "coverage", ".gradle", ".DS_Store",
    ]

    /// ".env.local, notes.txt, node_modules and 3 more": what cannot be made again first.
    static func ignoredList(_ paths: [String], limit: Int = 4) -> String? {
        func isGenerated(_ path: String) -> Bool {
            let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
            return generated.contains((trimmed as NSString).lastPathComponent)
        }
        let names = paths.filter { !isGenerated($0) } + paths.filter(isGenerated)
        guard !names.isEmpty else { return nil }
        let shown = names.prefix(limit).map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
        let rest = names.count - shown.count
        if rest > 0 { return shown.joined(separator: ", ") + " and \(rest) more" }
        return DiskScanner.cacheNames(shown)
    }

    // MARK: - Looking and removing (blocking)

    /// Everything the rules need, read fresh. `running` comes from the app.
    public static func check(_ path: String, commonDirectory: String, running: [String], git: GitTool) throws -> WorktreeRemoval {
        let list = GitWorktree.parseList(try git.run(["worktree", "list", "--porcelain"], in: commonDirectory))
        guard let worktree = list.first(where: { $0.path == path }) else { throw GitError.failed("Git no longer lists this worktree.") }
        var removal = WorktreeRemoval(worktree: worktree, running: running)
        // Agents that are not connected and tools without a port: whatever works there.
        let processes = processes(in: path)
        if running.isEmpty { removal.running = processes.programs }
        removal.hasOpenShell = processes.hasShell
        guard !worktree.isMain, !worktree.isBare, let admin = WorktreeScanner.adminDirectories(commonDirectory: commonDirectory)[path] else { return removal }
        removal.unfinished = unfinishedOperation(in: admin)
        removal.hasSubmodules = FileManager.default.fileExists(atPath: admin + "/modules")
        // Every file is looked at, so a big worktree may take a while.
        removal.status = try WorktreeScanner.status(of: worktree, git: git, ignored: true, timeout: 30)
        if let head = worktree.head {
            let merge = WorktreeMergeCheck(commonDirectory: commonDirectory, git: git)
            if let branch = worktree.branch, !merge.isMain(branch) { removal.mergedInto = merge.merged(head, thorough: true)?.name }
            if worktree.branch == nil {
                let refs = try git.run(["for-each-ref", "--count=1", "--contains", head, "--format=%(refname)", "refs/heads", "refs/remotes", "refs/tags"], in: commonDirectory, timeout: 20)
                removal.commitsOnNoBranch = refs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } else if let remotes = try? git.run(["remote"], in: commonDirectory), !remotes.isEmpty {
                removal.notPushed = (try? git.run(["rev-list", "--count", head, "--not", "--remotes"], in: commonDirectory, timeout: 10))
                    .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        }
        return removal
    }

    /// Checks again, moves the folder to the Trash, then has git forget the worktree,
    /// never with `--force`. Throws with nothing changed when a rule now says no.
    /// `deletingBranch` also deletes its branch, only when main has everything it did.
    /// Returns the branch's last commit when it was deleted: it can be made again from that.
    @discardableResult
    public static func remove(_ path: String, commonDirectory: String, running: [String], deletingBranch: Bool = false, git: GitTool, trash: (String) throws -> Void) throws -> String? {
        let now = try check(path, commonDirectory: commonDirectory, running: running, git: git)
        if let refusal = now.refusal { throw GitError.failed(refusal) }
        if !now.worktree.isGone { try trash(path) }
        do {
            try git.run(["worktree", "remove", "--", path], in: commonDirectory, timeout: 20)
        } catch {
            guard !now.worktree.isGone else { throw error }
            throw GitError.failed("The folder is in the Trash, but git still lists the worktree: \(error.localizedDescription)")
        }
        guard deletingBranch, now.mergedInto != nil, let branch = now.worktree.branch, let commit = now.worktree.head else { return nil }
        do {
            // Only while it is still at the commit that was checked.
            let tip = try git.run(["rev-parse", "--verify", "refs/heads/\(branch)"], in: commonDirectory).trimmingCharacters(in: .whitespacesAndNewlines)
            guard tip == commit else { throw GitError.failed("It has new commits.") }
            try git.run(["branch", "-D", "--", branch], in: commonDirectory)
        } catch {
            throw GitError.failed("The worktree is gone, but its branch \(branch) stays: \(error.localizedDescription)")
        }
        return commit
    }

    /// Locked worktrees are kept by every cleanup, git's and the app's, until unlocked.
    public static func setLocked(_ locked: Bool, _ path: String, commonDirectory: String, git: GitTool) throws {
        try git.run(["worktree", locked ? "lock" : "unlock", "--", path], in: commonDirectory)
    }

    /// Has git forget the worktrees whose folders are gone, one by one and by the same
    /// rules. One whose commits are on no branch stays: forgetting it would lose them.
    /// So does one on another disk, which may only be unplugged. Returns how many went
    /// and how many stayed. Blocking.
    public static func forgetGone(commonDirectory: String, git: GitTool, home: String = NSHomeDirectory()) throws -> (forgotten: Int, kept: Int) {
        let gone = GitWorktree.parseList(try git.run(["worktree", "list", "--porcelain"], in: commonDirectory)).filter(\.isGone)
        var (forgotten, kept) = (0, 0)
        for worktree in gone {
            do {
                guard WorktreeScanner.mayRead(worktree.path, home: home), !FileManager.default.fileExists(atPath: worktree.path) else {
                    kept += 1
                    continue
                }
                try remove(worktree.path, commonDirectory: commonDirectory, running: [], git: git) { _ in throw GitError.failed("Its folder is back.") }
                forgotten += 1
            } catch {
                kept += 1
            }
        }
        return (forgotten, kept)
    }

    /// The user's programs whose working folder is in `folder`, at most three by name, and
    /// whether a shell is among them.
    static func processes(in folder: String) -> (programs: [String], hasShell: Bool) {
        var pids = [pid_t](repeating: 0, count: 8_192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var (programs, hasShell): ([String], Bool) = ([], false)
        for pid in pids.prefix(max(0, count)) where pid > 1 && pid != getpid() {
            guard let cwd = ProcessInfoReader.cwd(of: pid), cwd == folder || cwd.hasPrefix(folder + "/"),
                  let name = ProcessInfoReader.bsdInfo(of: pid)?.name, !name.isEmpty else { continue }
            if ["zsh", "bash", "sh", "fish", "login", "tmux"].contains(name) {
                hasShell = true
            } else if !programs.contains(name) {
                programs.append(name)
            }
        }
        return (Array(programs.sorted().prefix(3)), hasShell)
    }

    static func unfinishedOperation(in admin: String) -> String? {
        let marks = [("rebase-merge", "rebase"), ("rebase-apply", "rebase"), ("MERGE_HEAD", "merge"),
                     ("CHERRY_PICK_HEAD", "cherry-pick"), ("REVERT_HEAD", "revert"), ("BISECT_LOG", "bisect")]
        return marks.first { FileManager.default.fileExists(atPath: admin + "/" + $0.0) }?.1
    }
}
