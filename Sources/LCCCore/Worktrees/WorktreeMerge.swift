import Foundation

/// Whether a branch's work is already in the repository's main branch: the question to
/// answer before a worktree or its branch goes.
///
/// A branch merged with a merge commit is an ancestor of main. One that GitHub squashed
/// is not, but its files are the same there. If main has changed them since, merging the
/// branch again would still change nothing: that is checked by doing the merge on the
/// side, without touching any file, index or branch. It takes seconds in a big
/// repository, so it is asked for only when something is about to be removed.
public struct WorktreeMergeCheck: Sendable {
    public struct Target: Equatable, Sendable {
        /// "main" or "origin/main", for texts.
        public var name: String
        public var commit: String
    }

    let commonDirectory: String
    let git: GitTool
    /// The branches work is merged into, the remote's first: merged into any counts.
    public let targets: [Target]
    /// A branch that changed more files than this is not compared file by file: it did not
    /// start from that main branch, or not lately.
    static let maxFiles = 1_000

    public init(commonDirectory: String, git: GitTool) {
        self.commonDirectory = commonDirectory
        self.git = git
        // What the clone noted as the remote's main branch can be long out of date, so the
        // usual names count too.
        let noted = (try? git.run(["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"], in: commonDirectory))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var names = ["main", "master", "develop"]
        if let noted, case let name = String(noted.dropFirst("refs/remotes/origin/".count)), !names.contains(name) { names.append(name) }
        let refs = names.map { "refs/remotes/origin/\($0)" } + names.map { "refs/heads/\($0)" }
        let output = try? git.run(["for-each-ref", "--format=%(objectname) %(refname)"] + refs, in: commonDirectory)
        let found = (output ?? "").split(whereSeparator: \.isNewline).compactMap { line -> (String, Target)? in
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let ref = String(parts[1])
            return (ref, Target(name: ref.replacingOccurrences(of: "refs/heads/", with: "").replacingOccurrences(of: "refs/remotes/", with: ""), commit: String(parts[0])))
        }
        targets = refs.compactMap { ref in found.first { $0.0 == ref }?.1 }
    }

    /// The main branches themselves are never "merged".
    public func isMain(_ branch: String) -> Bool {
        targets.contains { $0.name == branch || $0.name == "origin/\(branch)" } 
    }

    /// Where the commit's changes already are, or nil. Blocking.
    public func merged(_ commit: String, thorough: Bool) -> Target? {
        if let target = targets.first(where: { isAncestor(commit, of: $0.commit) }) { return target }
        for target in targets {
            guard let files = changedFiles(commit, since: target.commit) else { continue }
            // Nothing but an empty commit, or the same files in both.
            if files.isEmpty || isSame(files, in: commit, and: target.commit) { return target }
            if thorough, addsNothing(commit, to: target.commit) { return target }
        }
        return nil
    }

    /// The files the branch changed since it left `target`; nil when there are too many.
    private func changedFiles(_ commit: String, since target: String) -> [String]? {
        guard let base = try? git.run(["merge-base", target, commit], in: commonDirectory).trimmingCharacters(in: .whitespacesAndNewlines),
              let output = try? git.run(["diff", "--name-only", "--no-renames", "--no-ext-diff", "-z", base, commit], in: commonDirectory, timeout: 10) else { return nil }
        let files = output.split(separator: "\0").map(String.init)
        return files.count > WorktreeMergeCheck.maxFiles ? nil : files
    }

    /// `diff --quiet` ends with 1, an error here, when they differ.
    private func isSame(_ files: [String], in commit: String, and target: String) -> Bool {
        (try? git.run(["--literal-pathspecs", "diff", "--quiet", "--no-ext-diff", commit, target, "--"] + files, in: commonDirectory, timeout: 10)) != nil
    }

    private func isAncestor(_ commit: String, of target: String) -> Bool {
        let missing = try? git.run(["rev-list", "--max-count=1", commit, "--not", target], in: commonDirectory, timeout: 10)
        return missing?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
    }

    /// Merges the two in a scratch folder for git's objects, so the repository gets none.
    private func addsNothing(_ commit: String, to target: String) -> Bool {
        let scratch = NSTemporaryDirectory() + "lcc-merge-\(UUID().uuidString)"
        guard (try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)) != nil else { return false }
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let aside = ["GIT_OBJECT_DIRECTORY": scratch, "GIT_ALTERNATE_OBJECT_DIRECTORIES": commonDirectory + "/objects"]
        guard let merged = try? git.run(["-c", "merge.renames=false", "merge-tree", "--write-tree", "--no-messages", target, commit], in: commonDirectory, timeout: 15, extra: aside),
              let tree = try? git.run(["rev-parse", target + "^{tree}"], in: commonDirectory) else { return false }
        return merged.trimmingCharacters(in: .whitespacesAndNewlines) == tree.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when the branch is still where it was made: nothing was ever committed on it,
    /// so calling a worktree made a minute ago "Merged" would be wrong.
    public func isUntouched(_ branch: String, at commit: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: commonDirectory + "/logs/refs/heads/" + branch) else { return false }
        defer { try? handle.close() }
        // "<old> <new> name <mail> time\tbranch: Created from main"
        let line = String(decoding: (try? handle.read(upToCount: 400)) ?? Data(), as: UTF8.self).prefix { $0 != "\n" }
        let words = line.split(separator: " ", maxSplits: 2)
        return words.count > 1 && words[1] == commit
    }
}

/// Files git ignores that a new worktree needs to run: it starts with tracked files only,
/// so without its `.env` the project does not start.
public enum WorktreeFiles {
    /// Paths in `source`, relative to it: what `.worktreeinclude` there names (Claude Code
    /// and Conductor read the same file), or else its `.env` files. Only ignored ones: a
    /// tracked file is in the new worktree already. Blocking.
    public static func toCopy(from source: String, git: GitTool) -> [String] {
        let include = source + "/.worktreeinclude"
        let found: [String]
        if FileManager.default.fileExists(atPath: include) {
            let output = try? git.run(["ls-files", "--others", "--ignored", "--directory", "--exclude-from=\(include)"], in: source, timeout: 15)
            found = (output ?? "").split(whereSeparator: \.isNewline).map { $0.hasSuffix("/") ? String($0.dropLast()) : String($0) }
        } else {
            found = environmentFiles(in: source)
        }
        guard !found.isEmpty else { return [] }
        // Exits 1 when none is ignored.
        let ignored = try? git.run(["check-ignore", "--"] + found.sorted().prefix(200), in: source, timeout: 10)
        return (ignored ?? "").split(whereSeparator: \.isNewline).map(String.init)
    }

    /// `.env` and `.env.*` a few folders deep, without folders that hold other people's
    /// code or another worktree.
    static func environmentFiles(in source: String, depth: Int = 3) -> [String] {
        var found: [String] = []
        var looked = 0
        func look(_ folder: String, _ left: Int) {
            let path = folder.isEmpty ? source : source + "/" + folder
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted() {
                looked += 1
                guard looked < 20_000 else { return }
                let item = folder.isEmpty ? name : folder + "/" + name
                let full = source + "/" + item
                let type = (try? FileManager.default.attributesOfItem(atPath: full))?[.type] as? FileAttributeType
                if type == .typeRegular, name == ".env" || name.hasPrefix(".env.") {
                    found.append(item)
                } else if type == .typeDirectory, left > 0, !name.hasPrefix("."), !WorktreeRemoval.generated.contains(name),
                          !FileManager.default.fileExists(atPath: full + "/.git") {
                    look(item, left - 1)
                }
            }
        }
        look("", depth)
        return found
    }

    /// Copies them with their permissions, never over a file that is there. Returns the
    /// ones that could not be copied.
    public static func copy(_ paths: [String], from source: String, to destination: String) -> [String] {
        paths.filter { path in
            guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return true }
            let target = destination + "/" + path
            if FileManager.default.fileExists(atPath: target) { return false }
            do {
                try FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try FileManager.default.copyItem(atPath: source + "/" + path, toPath: target)
                return false
            } catch {
                return true
            }
        }
    }
}
