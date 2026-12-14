import Foundation

/// Adds the hook's line to ~/.zshrc, or takes it out again, only when the user chooses
/// to. Pasting the line by hand can go wrong: chat apps turn its straight quotes into
/// curly ones, and a changed clipboard pastes something else. So the app can write it.
///
/// Every change saves a copy of the file first (`~/.zshrc.lcc-backup-<date>`, readable
/// only by the user), the line is never added twice, and a ~/.zshrc that is a symlink
/// (a dotfiles repository) stays one: the change goes to the file it points to.
public enum ZshrcEditor {
    /// The comment written above the line, so it is clear where it came from.
    public static let marker = "# Localhost Control Center: command toasts and the production check"

    /// Any ~/.zshrc that mentions this refers to the hook.
    static let hookPathFragment = "\(AppPaths.directoryName)/lcc.zsh"

    /// A larger ~/.zshrc is unusual: something may keep adding to it. Nothing is changed.
    public static let sizeLimit = 1_000_000

    public enum State: Equatable, Sendable {
        /// There is no ~/.zshrc yet.
        case missing
        /// ~/.zshrc does not mention the hook.
        case notSetUp
        /// ~/.zshrc has the hook's line.
        case setUp
        /// Lines (numbered from 1) mention the hook but are not its line: edited, commented
        /// out, or pasted with curly quotes.
        case otherLine([Int])
        /// The app will not change the file, for the reason given.
        case problem(String)
    }

    public enum EditError: Error, Equatable, LocalizedError {
        case alreadySetUp
        case otherLine([Int])
        case problem(String)
        case nothingToRemove
        case writeFailed(String)

        public var errorDescription: String? {
            switch self {
            case .alreadySetUp: return "~/.zshrc already has the hook's line."
            case .otherLine(let lines): return "~/.zshrc \(ZshrcEditor.describe(lines)) mentions the hook but is not its line."
            case .problem(let reason): return reason
            case .nothingToRemove: return "~/.zshrc does not have the hook's line."
            case .writeFailed(let reason): return "Could not change ~/.zshrc: \(reason)"
            }
        }
    }

    /// "line 12" or "lines 3 and 12".
    public static func describe(_ lines: [Int]) -> String {
        let numbers = lines.map(String.init)
        if numbers.count == 1 { return "line \(numbers[0])" }
        return "lines " + numbers.dropLast().joined(separator: ", ") + " and " + numbers.last!
    }

    public static func state(of path: String) -> State {
        do {
            guard let text = try read(path) else { return .missing }
            return classify(text, path: path)
        } catch let error as EditError {
            if case .problem(let reason) = error { return .problem(reason) }
            return .problem(error.localizedDescription)
        } catch {
            return .problem(error.localizedDescription)
        }
    }

    /// Adds the comment and the line at the end of the file, or creates the file with
    /// them. With `replacingOtherLines`, lines that mention the hook but are not its
    /// line are taken out first (only after the user saw them). Returns the backup's
    /// path, or nil when there was no file to back up.
    @discardableResult
    public static func addHook(to path: String, replacingOtherLines: Bool = false, now: Date = Date()) throws -> String? {
        guard let text = try read(path) else {
            let contents = Data((marker + "\n" + HookSetup.zshrcLine + "\n").utf8)
            guard FileManager.default.createFile(atPath: path, contents: contents, attributes: [.posixPermissions: 0o644]) else {
                throw EditError.writeFailed("the file could not be created")
            }
            return nil
        }
        var kept = text
        switch classify(text, path: path) {
        case .setUp: throw EditError.alreadySetUp
        case .problem(let reason): throw EditError.problem(reason)
        case .otherLine(let lines):
            guard replacingOtherLines else { throw EditError.otherLine(lines) }
            kept = text.components(separatedBy: "\n")
                .filter { !$0.contains(hookPathFragment) && trimmed($0) != marker }
                .joined(separator: "\n")
        case .missing, .notSetUp:
            break
        }

        var addition = ""
        if !kept.isEmpty && !kept.hasSuffix("\n") { addition += "\n" }
        if !kept.isEmpty { addition += "\n" }
        addition += marker + "\n" + HookSetup.zshrcLine + "\n"

        let backup = try saveBackup(of: path, text: text, now: now)
        if kept == text {
            // Appending keeps everything else about the file, and follows a symlink.
            guard let handle = FileHandle(forWritingAtPath: path) else {
                throw EditError.writeFailed("the file could not be opened")
            }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(addition.utf8))
                try handle.close()
            } catch {
                throw EditError.writeFailed(error.localizedDescription)
            }
        } else {
            try replaceContents(of: path, with: kept + addition)
        }
        return backup
    }

    /// Takes out the comment and every copy of the hook's line that starts its line, as
    /// the app writes it, and nothing else. An indented copy may sit inside an `if`
    /// block that would be left empty, which zsh rejects, so it stays and the user is told.
    /// Lines that only mention the hook stay too. Returns the backup's path.
    @discardableResult
    public static func removeHook(from path: String, now: Date = Date()) throws -> String {
        guard let text = try read(path) else { throw EditError.nothingToRemove }
        var kept: [String] = []
        var removedLines = 0
        var indented: [Int] = []
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            let content = trimmed(line)
            let startsTheLine = line.first.map { !$0.isWhitespace } ?? false
            if content == HookSetup.zshrcLine && !startsTheLine {
                indented.append(index + 1)
            } else if (content == HookSetup.zshrcLine || content == marker) && startsTheLine {
                // The blank line written above the comment goes with it.
                if content == marker, let last = kept.last, trimmed(last).isEmpty { kept.removeLast() }
                if content == HookSetup.zshrcLine { removedLines += 1 }
                continue
            }
            kept.append(line)
        }
        guard removedLines > 0 else {
            if !indented.isEmpty {
                throw EditError.problem("~/.zshrc has the hook's line indented, \(describe(indented)), perhaps inside a block, so the app leaves it. Remove it by hand.")
            }
            throw EditError.nothingToRemove
        }
        let backup = try saveBackup(of: path, text: text, now: now)
        try replaceContents(of: path, with: kept.joined(separator: "\n"))
        return backup
    }

    /// True when ~/.zshenv sets ZDOTDIR, so zsh reads a .zshrc in another folder.
    public static func zdotdirIsSet(homeDirectory: String = NSHomeDirectory()) -> Bool {
        let zshenv = (homeDirectory as NSString).appendingPathComponent(".zshenv")
        guard let text = try? String(contentsOfFile: zshenv, encoding: .utf8) else { return false }
        return text.components(separatedBy: "\n").contains { line in
            let content = trimmed(line)
            return !content.hasPrefix("#") && content.contains("ZDOTDIR")
        }
    }

    // MARK: - Reading

    /// The file's text, or nil when there is no file. Refuses anything but a regular,
    /// UTF-8 file under `sizeLimit`.
    static func read(_ path: String) throws -> String? {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else {
            if (try? fileManager.destinationOfSymbolicLink(atPath: path)) != nil {
                throw EditError.problem("~/.zshrc is a link to a file that does not exist.")
            }
            return nil
        }
        let attributes = try fileManager.attributesOfItem(atPath: resolved(path))
        guard !isDirectory.boolValue, attributes[.type] as? FileAttributeType == .typeRegular else {
            throw EditError.problem("~/.zshrc is not a regular file.")
        }
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard size <= sizeLimit else {
            let shown = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            throw EditError.problem("~/.zshrc is \(shown), far larger than usual, so something may keep adding to it. Check it before setting up the hook.")
        }
        guard let data = fileManager.contents(atPath: path), let text = String(data: data, encoding: .utf8) else {
            throw EditError.problem("~/.zshrc could not be read as text.")
        }
        return text
    }

    static func classify(_ text: String, path: String) -> State {
        let lines = text.components(separatedBy: "\n")
        if let looping = selfAppendingLines(lines, path: path), !looping.isEmpty {
            return .problem("~/.zshrc \(describe(looping)) adds text to ~/.zshrc itself each time a terminal starts, which can repeat without end. Remove it before setting up the hook.")
        }
        if lines.contains(where: { trimmed($0) == HookSetup.zshrcLine }) { return .setUp }
        let other = lines.enumerated()
            .filter { $0.element.contains(hookPathFragment) }
            .map { $0.offset + 1 }
        return other.isEmpty ? .notSetUp : .otherLine(other)
    }

    /// Lines (from 1) that are not comments and append to this same file, such as
    /// `pbpaste >> ~/.zshrc`.
    static func selfAppendingLines(_ lines: [String], path: String) -> [Int]? {
        let home = NSRegularExpression.escapedPattern(for: (path as NSString).deletingLastPathComponent)
        let name = NSRegularExpression.escapedPattern(for: (path as NSString).lastPathComponent)
        let pattern = #">>\s*["']?(~|\$HOME|\$\{HOME\}|"# + home + #")/"# + name + #"(["'\s;&|]|$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return lines.enumerated().compactMap { index, line in
            let content = trimmed(line)
            guard !content.hasPrefix("#") else { return nil }
            let range = NSRange(content.startIndex..., in: content)
            return regex.firstMatch(in: content, range: range) == nil ? nil : index + 1
        }
    }

    // MARK: - Writing

    /// A copy of the file as it was, next to it, readable only by the user (a .zshrc can
    /// hold tokens). A ~/.zshrc that links into a repository gets its copy in the home
    /// folder, not in the repository.
    static func saveBackup(of path: String, text: String, now: Date) throws -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = "\(path).lcc-backup-\(formatter.string(from: now))"
        var candidate = base
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate) {
            candidate = "\(base)-\(counter)"
            counter += 1
        }
        guard FileManager.default.createFile(atPath: candidate, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw EditError.writeFailed("the backup could not be saved")
        }
        return candidate
    }

    /// Writes the file it points to in one step, keeping its permissions.
    static func replaceContents(of path: String, with text: String) throws {
        let target = resolved(path)
        let permissions = (try? FileManager.default.attributesOfItem(atPath: target))?[.posixPermissions]
        do {
            try Data(text.utf8).write(to: URL(fileURLWithPath: target), options: .atomic)
            if let permissions {
                try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: target)
            }
        } catch {
            throw EditError.writeFailed(error.localizedDescription)
        }
    }

    static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    static func trimmed(_ line: String) -> String {
        line.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
