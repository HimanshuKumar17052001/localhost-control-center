import Foundation

/// One working folder of a repository, as `git worktree list` reports it.
public struct GitWorktree: Identifiable, Hashable, Sendable {
    public var path: String
    /// The commit it is at.
    public var head: String?
    /// "feat/login"; nil when no branch is checked out (a detached HEAD).
    public var branch: String?
    /// The repository's first folder, which git cannot remove.
    public var isMain: Bool
    /// The repository itself without files, as some keep beside their worktrees.
    public var isBare: Bool
    /// Why it is locked ("" without a reason); nil when it is not.
    public var lockReason: String?
    /// Git says its folder is gone.
    public var isGone: Bool
    /// When something was last committed, staged or checked out there.
    public var lastUsed: Date?

    public init(path: String, head: String? = nil, branch: String? = nil, isMain: Bool = false, isBare: Bool = false, lockReason: String? = nil, isGone: Bool = false, lastUsed: Date? = nil) {
        self.path = path
        self.head = head
        self.branch = branch
        self.isMain = isMain
        self.isBare = isBare
        self.lockReason = lockReason
        self.isGone = isGone
        self.lastUsed = lastUsed
    }

    public var id: String { path }

    /// "feat/login", or its folder's name when no branch is checked out.
    public var title: String { branch ?? (path as NSString).lastPathComponent }

    /// Parses `git worktree list --porcelain`: blocks of `key value` lines, the main one first.
    public static func parseList(_ output: String) -> [GitWorktree] {
        var list: [GitWorktree] = []
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            let value = parts.count > 1 ? String(parts[1]) : ""
            if parts[0] == "worktree" {
                list.append(GitWorktree(path: value, isMain: list.isEmpty))
                continue
            }
            guard !list.isEmpty else { continue }
            let last = list.count - 1
            switch parts[0] {
            case "HEAD": list[last].head = value
            case "branch": list[last].branch = value.hasPrefix("refs/heads/") ? String(value.dropFirst(11)) : value
            case "bare": list[last].isBare = true
            case "locked": list[last].lockReason = value
            case "prunable": list[last].isGone = true
            default: break
            }
        }
        return list
    }
}

/// A repository with its worktrees.
public struct WorktreeRepo: Identifiable, Hashable, Sendable {
    /// The folder all its worktrees share: "/Users/me/shop/.git".
    public var commonDirectory: String
    public var worktrees: [GitWorktree]

    public init(commonDirectory: String, worktrees: [GitWorktree]) {
        self.commonDirectory = commonDirectory
        self.worktrees = worktrees
    }

    public var id: String { commonDirectory }
    public var name: String { WorktreeRepo.name(commonDirectory: commonDirectory) }
    /// The ones with files in them, the last used first.
    public var folders: [GitWorktree] {
        worktrees.filter { !$0.isBare && !$0.isGone }.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
    }
    /// Listed by git though their folders are gone.
    public var gone: [GitWorktree] { worktrees.filter(\.isGone) }
    /// More than the repository's own folder.
    public var hasLinked: Bool { worktrees.contains { !$0.isMain } }

    /// "shop" for shop/.git, shop/.bare and shop.git.
    public static func name(commonDirectory: String) -> String {
        let last = (commonDirectory as NSString).lastPathComponent
        if last.hasPrefix(".") { return ((commonDirectory as NSString).deletingLastPathComponent as NSString).lastPathComponent }
        return last.hasSuffix(".git") ? String(last.dropLast(4)) : last
    }
}

/// What `git status` says about one worktree.
public struct WorktreeStatus: Equatable, Sendable {
    /// Tracked files with changes, staged or not, conflicts included.
    public var changed = 0
    public var untracked = 0
    public var conflicts = 0
    /// Commits its upstream branch does not have, and the other way around; nil without one.
    public var ahead: Int?
    public var behind: Int?
    /// Files and folders git ignores, when asked for.
    public var ignored: [String] = []

    public init(changed: Int = 0, untracked: Int = 0, conflicts: Int = 0, ahead: Int? = nil, behind: Int? = nil, ignored: [String] = []) {
        self.changed = changed
        self.untracked = untracked
        self.conflicts = conflicts
        self.ahead = ahead
        self.behind = behind
        self.ignored = ignored
    }

    public var uncommitted: Int { changed + untracked }

    /// Untracked files are asked for by name: a `status.showUntrackedFiles=no` in the
    /// user's config must not make a worktree with new files look clean.
    public static func arguments(ignored: Bool) -> [String] {
        ["status", "--porcelain=v2", "--branch", "--untracked-files=normal", "--no-renames"]
            + (ignored ? ["--ignored=traditional"] : ["--ignore-submodules=dirty"])
    }

    public static func parse(_ output: String) -> WorktreeStatus {
        var status = WorktreeStatus()
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            switch line.first {
            case "1", "2": status.changed += 1
            case "u":
                status.changed += 1
                status.conflicts += 1
            case "?": status.untracked += 1
            case "!": status.ignored.append(String(line.dropFirst(2)))
            case "#":
                let words = line.split(separator: " ")
                if words.count == 4, words[1] == "branch.ab" {
                    status.ahead = Int(words[2].dropFirst())
                    status.behind = Int(words[3].dropFirst())
                }
            default: break
            }
        }
        return status
    }

    /// "2 conflicts, 3 uncommitted, 1 to push"; nil when there is nothing to do.
    public var summary: String? {
        var parts: [String] = []
        if conflicts > 0 { parts.append(conflicts == 1 ? "1 conflict" : "\(conflicts) conflicts") }
        if uncommitted > conflicts { parts.append("\(uncommitted - conflicts) uncommitted") }
        if let ahead, ahead > 0 { parts.append("\(ahead) to push") }
        if let behind, behind > 0 { parts.append("\(behind) to pull") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
