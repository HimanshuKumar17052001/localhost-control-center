import Foundation

/// Finds repositories with worktrees from folders the app already knows: where agents,
/// servers and commands run. It looks upward from each folder for `.git` and reads a
/// few small files; git itself runs only for repositories that have worktrees.
public enum WorktreeScanner {
    /// Where a folder's repository keeps its data.
    public struct Location: Hashable, Sendable {
        /// The worktree the folder is in.
        public var root: String
        /// Shared by all its worktrees.
        public var commonDirectory: String
    }

    /// The path with symbolic links resolved, as git and the kernel report paths. Nil when
    /// nothing is there.
    public static func realPath(_ path: String) -> String? {
        guard path.hasPrefix("/"), let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// True for a folder the app may read without macOS asking the user for access.
    static func mayRead(_ path: String, home: String) -> Bool {
        !ProtectedFolders.mayPrompt(path, home: home)
    }

    /// The repository `folder` is in. Nil outside one, and for the home folder itself: a
    /// repository of dotfiles there is not every project's. Never reads folders macOS guards.
    public static func locate(_ folder: String, home: String = NSHomeDirectory()) -> Location? {
        let home = realPath(home) ?? home
        guard mayRead(folder, home: home), let start = realPath(folder), mayRead(start, home: home) else { return nil }
        var current = start
        while current != "/", current != home {
            let dot = current + "/.git"
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: dot, isDirectory: &isDirectory) {
                let common = isDirectory.boolValue ? realPath(dot) : linkedCommonDirectory(dot)
                guard let common, mayRead(common, home: home) else { return nil }
                return Location(root: current, commonDirectory: common)
            }
            current = (current as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// A worktree's `.git` is a file: "gitdir: …/.git/worktrees/x", whose `commondir` names
    /// the shared folder. A submodule's has none: its own folder is the shared one.
    private static func linkedCommonDirectory(_ file: String) -> String? {
        guard let text = smallFile(file), text.hasPrefix("gitdir:") else { return nil }
        let admin = resolve(text.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines), from: (file as NSString).deletingLastPathComponent)
        guard let common = smallFile(admin + "/commondir") else { return realPath(admin) }
        return realPath(resolve(common.trimmingCharacters(in: .whitespacesAndNewlines), from: admin))
    }

    static func resolve(_ path: String, from folder: String) -> String {
        path.hasPrefix("/") ? path : ((folder as NSString).appendingPathComponent(path) as NSString).standardizingPath
    }

    /// Git's own one-line files; anything longer than a path is not one.
    static func smallFile(_ path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4097), data.count <= 4096 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// A repository with worktrees besides its own folder has a folder for each of them.
    static func hasLinkedWorktrees(_ commonDirectory: String) -> Bool {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: commonDirectory + "/worktrees")) ?? []
        return entries.contains { !$0.hasPrefix(".") }
    }

    public struct Result: Equatable, Sendable {
        /// Repositories with more than one worktree, by name.
        public var repos: [WorktreeRepo] = []
        /// Every repository found, with or without worktrees: where a new one can be made.
        public var known: [String] = []
        /// The ones with worktrees, to look at again after a restart. Also has those git
        /// could not list this time.
        public var linked: [String] = []

        public init(repos: [WorktreeRepo] = [], known: [String] = [], linked: [String] = []) {
            self.repos = repos
            self.known = known
            self.linked = linked
        }
    }

    /// Repositories around `folders`, and the ones listed before (`remembered`, by common
    /// directory). Blocking. Without git, or when it fails, a repository is left out.
    public static func scan(folders: [String], remembered: [String], git: GitTool?, home: String = NSHomeDirectory()) -> Result {
        let home = realPath(home) ?? home
        var known: [String] = []
        var seen: Set<String> = []
        for common in folders.compactMap({ locate($0, home: home)?.commonDirectory })
            + remembered.filter({ mayRead($0, home: home) }).compactMap(realPath) where mayRead(common, home: home) {
            if seen.insert(common).inserted { known.append(common) }
        }
        guard let git else { return Result() }
        let linked = known.filter(hasLinkedWorktrees)
        let repos = linked.compactMap { list(commonDirectory: $0, git: git) }
        return Result(
            repos: repos.filter(\.hasLinked).sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) },
            known: known, linked: linked
        )
    }

    public static func list(commonDirectory: String, git: GitTool) -> WorktreeRepo? {
        guard let output = try? git.run(["worktree", "list", "--porcelain"], in: commonDirectory) else { return nil }
        var worktrees = GitWorktree.parseList(output)
        let admin = adminDirectories(commonDirectory: commonDirectory)
        for index in worktrees.indices {
            guard let folder = worktrees[index].isMain ? commonDirectory : admin[worktrees[index].path] else { continue }
            worktrees[index].lastUsed = ["index", "HEAD", "logs/HEAD"]
                .compactMap { (try? FileManager.default.attributesOfItem(atPath: folder + "/" + $0))?[.modificationDate] as? Date }.max()
        }
        return worktrees.isEmpty ? nil : WorktreeRepo(commonDirectory: commonDirectory, worktrees: worktrees)
    }

    /// Git's own folder for each linked worktree, by the worktree's path: the one whose
    /// `gitdir` points back at it.
    static func adminDirectories(commonDirectory: String) -> [String: String] {
        let parent = commonDirectory + "/worktrees"
        var folders: [String: String] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? [] {
            let admin = parent + "/" + name
            guard let text = smallFile(admin + "/gitdir") else { continue }
            let path = (resolve(text.trimmingCharacters(in: .whitespacesAndNewlines), from: admin) as NSString).deletingLastPathComponent
            folders[path] = admin
        }
        return folders
    }

    /// `git status` of one worktree; nil when its folder is gone, guarded, or git fails.
    public static func status(of worktree: GitWorktree, git: GitTool, ignored: Bool = false, home: String = NSHomeDirectory(), timeout: TimeInterval = 5) throws -> WorktreeStatus? {
        guard !worktree.isBare, !worktree.isGone, mayRead(worktree.path, home: home) else { return nil }
        return WorktreeStatus.parse(try git.run(WorktreeStatus.arguments(ignored: ignored), in: worktree.path, timeout: timeout))
    }

    /// The worktree `folder` is in: the deepest one, since some keep worktrees inside the
    /// repository's own folder (`.claude/worktrees/x`).
    public static func owner(of folder: String, among paths: [String]) -> String? {
        paths.filter { folder == $0 || folder.hasPrefix($0 + "/") }.max { $0.count < $1.count }
    }
}
