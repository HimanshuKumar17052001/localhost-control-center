import Foundation

/// Making a worktree: which folder it goes in, and the git command for it.
public enum NewWorktree {
    /// Where the worktree for `branch` goes unless the user types another folder: beside
    /// the repository's other worktrees, named the way they are, or else beside the
    /// repository as "shop-feat-login".
    public static func folder(for branch: String, in repo: WorktreeRepo) -> String {
        let slug = slug(branch)
        let name = repo.name
        let last = (repo.commonDirectory as NSString).lastPathComponent
        // shop/.git and shop/.bare belong to the folder shop; shop.git is its own.
        let main = last.hasPrefix(".") ? (repo.commonDirectory as NSString).deletingLastPathComponent : repo.commonDirectory
        // Agents make their own worktrees inside the repository (.claude/worktrees).
        let others = repo.folders.filter { !$0.isMain && !$0.path.contains("/.claude/") && !$0.path.contains("/.codex/") && !$0.path.contains("/.cursor/") }
        if let sibling = others.last {
            let parent = (sibling.path as NSString).deletingLastPathComponent
            let named = (sibling.path as NSString).lastPathComponent.hasPrefix(name + "-")
            if named || parent != (main as NSString).deletingLastPathComponent { return parent + "/" + (named ? "\(name)-\(slug)" : slug) }
        }
        return (main as NSString).deletingLastPathComponent + "/\(name)-\(slug)"
    }

    /// "feat/Login page" becomes "feat-Login-page".
    static func slug(_ branch: String) -> String {
        let text = branch.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" ? $0 : "-" }
        return String(text).split(separator: "-").joined(separator: "-")
    }

    /// What is wrong with the branch name before git is asked; nil when nothing is.
    public static func problem(branch: String) -> String? {
        if branch.isEmpty { return "Type a branch name." }
        if branch.hasPrefix("-") { return "A branch name can't start with a dash." }
        if branch.contains(where: \.isWhitespace) { return "A branch name can't have spaces." }
        return nil
    }

    /// `git worktree add` for the branch: an existing one is checked out, one that only a
    /// remote has is tracked, and a new one starts at `start` with no upstream.
    static func arguments(branch: String, folder: String, start: String, local: Bool, remote: String?) -> [String] {
        if local { return ["worktree", "add", "--", folder, branch] }
        if let remote { return ["worktree", "add", "--track", "-b", branch, "--", folder, remote] }
        return ["worktree", "add", "--no-track", "-b", branch, "--", folder, start]
    }

    /// Makes the worktree. Blocking; a big checkout takes a while.
    public static func create(branch: String, folder: String, start: String, commonDirectory: String, git: GitTool, home: String = NSHomeDirectory()) throws {
        if let problem = problem(branch: branch) { throw GitError.failed(problem) }
        guard folder.hasPrefix("/") else { throw GitError.failed("Type a full folder path, such as ~/code/shop-feat.") }
        // The folder it goes in may be a link to a guarded one.
        let parent = WorktreeScanner.realPath((folder as NSString).deletingLastPathComponent)
        guard ![folder, parent].compactMap({ $0 }).contains(where: { ProtectedFolders.mayPrompt($0, home: home) }) else {
            throw GitError.failed("macOS guards that folder. Pick one outside Desktop, Documents and Downloads.")
        }
        guard !FileManager.default.fileExists(atPath: folder) else {
            throw GitError.failed("\(Formatting.shortenPath(folder, home: home)) already exists. Pick another folder.")
        }
        guard (try? git.run(["check-ref-format", "--branch", branch], in: commonDirectory)) != nil else {
            throw GitError.failed("Git does not allow the branch name \(branch).")
        }
        let refs = try git.run(["for-each-ref", "--format=%(refname)", "refs/heads/\(branch)", "refs/remotes/*/\(branch)"], in: commonDirectory)
            .split(whereSeparator: \.isNewline).map(String.init)
        let remotes = refs.filter { $0.hasPrefix("refs/remotes/") }
        try git.run(arguments(
            branch: branch, folder: folder, start: start, local: refs.contains("refs/heads/\(branch)"),
            remote: remotes.count == 1 ? String(remotes[0].dropFirst("refs/remotes/".count)) : nil
        ), in: commonDirectory, timeout: 600, mayFetch: true)
    }

    /// Local branches, the most recently committed first.
    public static func branches(commonDirectory: String, git: GitTool, limit: Int = 20) -> [String] {
        let output = try? git.run(["for-each-ref", "--sort=-committerdate", "--count=\(limit)", "--format=%(refname:short)", "refs/heads"], in: commonDirectory)
        return (output ?? "").split(whereSeparator: \.isNewline).map(String.init)
    }
}
