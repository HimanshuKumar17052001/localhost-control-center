import Foundation

/// A command saved to run again (a port-forward, a dev server), with the folder to run
/// it in. The command is kept as typed, tokens included, like the clipboard copy of a
/// command row; only redacted text is shown.
public struct Bookmark: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// The user's name for it. Without one the row shows the command.
    public var name: String?
    public var command: String
    /// A full path. Without one the command runs in the home folder.
    public var directory: String?
    public var createdAt: Date
    /// The hook found that the line changes a cluster through an alias, which the app
    /// cannot see, or the line ran on a production context. Kept when the command is
    /// edited, since the alias is most likely still in it.
    public var clusterChange: Bool

    public init(
        id: UUID = UUID(), name: String? = nil, command: String, directory: String? = nil,
        createdAt: Date = Date(), clusterChange: Bool = false
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.directory = directory
        self.createdAt = createdAt
        self.clusterChange = clusterChange
    }

    /// The name, else the command, with secret-looking values hidden.
    public var displayTitle: String { Redactor.redact(name ?? command) }

    /// The command with secret-looking values hidden.
    public var displayCommand: String { Redactor.redact(command) }

    /// True when the command may change a cluster. Run opens a new shell, whose context
    /// may differ and which skips the terminal's production check, so such a bookmark
    /// is copied instead: the same rule as Re-run in Commands.
    public var requiresTerminalReview: Bool {
        clusterChange || ShellCommand.containsClusterChange(command)
    }

    /// The folder it runs in: its own, else the home folder.
    public func folder(home: String = NSHomeDirectory()) -> String { directory ?? home }

    /// Why Run opens a terminal window for it instead of running it in the app: a
    /// program that takes over the screen or asks for input (ssh, vim, k9s), or a folder
    /// macOS guards. Nil when the app's run box takes it, and for one that is copied only.
    public func needsTerminal(home: String = NSHomeDirectory()) -> String? {
        guard !requiresTerminalReview, let refusal = QuickCommand.refusal(command, folder: folder(home: home), home: home) else { return nil }
        switch refusal {
        case .needsTerminal, .guardedFolder: return refusal.message
        case .empty, .cluster, .unchecked: return nil
        }
    }

    /// Same name, command and folder.
    func isDuplicate(of other: Bookmark) -> Bool {
        name == other.name && command == other.command && directory == other.directory
    }

    enum CodingKeys: String, CodingKey {
        case id, name, command, directory, createdAt, clusterChange
    }

    /// Only the command is required, so a file written by hand imports too.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name)
        command = try container.decode(String.self, forKey: .command)
        directory = try container.decodeIfPresent(String.self, forKey: .directory)
        createdAt = (try? container.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date()
        clusterChange = (try? container.decodeIfPresent(Bool.self, forKey: .clusterChange)) ?? false
    }
}

/// The saved bookmarks, in the user's order. No two have the same name, command and
/// folder. Saved as JSON by `BookmarkFile`.
public struct BookmarkBook: Equatable, Sendable {
    public static let formatVersion = 1
    static let maxNameLength = 80

    public private(set) var bookmarks: [Bookmark]

    public init(bookmarks: [Bookmark] = []) {
        self.bookmarks = bookmarks
    }

    public enum Problem: LocalizedError, Equatable {
        case emptyCommand
        case relativeFolder
        /// The display title of the bookmark that already exists.
        case duplicate(String)
        case notFound

        public var errorDescription: String? {
            switch self {
            case .emptyCommand: return "Type a command."
            case .relativeFolder: return "Use a full folder path, such as ~/code/shop."
            case .duplicate(let title): return "Already in Bookmarks: \(title)"
            case .notFound: return "This bookmark was deleted."
            }
        }
    }

    /// What was typed, cleaned up: the command trimmed, an empty name or folder dropped,
    /// a leading `~` in the folder expanded. The launcher runs only in a full path, so a
    /// relative folder is refused here rather than when the bookmark runs.
    public static func clean(
        command: String, name: String?, directory: String?, home: String = NSHomeDirectory()
    ) throws -> (command: String, name: String?, directory: String?) {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { throw Problem.emptyCommand }
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        var folder = directory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if folder == "~" || folder.hasPrefix("~/") {
            folder = home + folder.dropFirst()
        }
        while folder.count > 1 && folder.hasSuffix("/") { folder.removeLast() }
        guard folder.isEmpty || (folder.hasPrefix("/") && !folder.contains("\0")) else { throw Problem.relativeFolder }
        return (
            command,
            name.flatMap { $0.isEmpty ? nil : String($0.prefix(maxNameLength)) },
            folder.isEmpty ? nil : folder
        )
    }

    /// Adds a bookmark at the top, where the add form was, so it is in view.
    @discardableResult
    public mutating func add(
        command: String, name: String? = nil, directory: String? = nil, clusterChange: Bool = false,
        now: Date = Date(), home: String = NSHomeDirectory()
    ) throws -> Bookmark {
        let clean = try Self.clean(command: command, name: name, directory: directory, home: home)
        // Whole seconds: the file keeps ISO 8601 dates, which have none.
        let created = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970))
        let bookmark = Bookmark(name: clean.name, command: clean.command, directory: clean.directory,
                                createdAt: created, clusterChange: clusterChange)
        if let existing = bookmarks.first(where: { $0.isDuplicate(of: bookmark) }) {
            throw Problem.duplicate(existing.displayTitle)
        }
        bookmarks.insert(bookmark, at: 0)
        return bookmark
    }

    /// Changes the command, name and folder. The id, the date and the hook's
    /// cluster flag stay.
    public mutating func update(
        id: UUID, command: String, name: String?, directory: String?, home: String = NSHomeDirectory()
    ) throws {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { throw Problem.notFound }
        let clean = try Self.clean(command: command, name: name, directory: directory, home: home)
        var updated = bookmarks[index]
        updated.command = clean.command
        updated.name = clean.name
        updated.directory = clean.directory
        if let other = bookmarks.first(where: { $0.id != id && $0.isDuplicate(of: updated) }) {
            throw Problem.duplicate(other.displayTitle)
        }
        bookmarks[index] = updated
    }

    /// The shell found that it changes a cluster, through an alias the app cannot see:
    /// from now on it is copied only, like one the hook flagged when it was saved.
    @discardableResult
    public mutating func markClusterChange(id: UUID) -> Bool {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }), !bookmarks[index].clusterChange else { return false }
        bookmarks[index].clusterChange = true
        return true
    }

    @discardableResult
    public mutating func delete(id: UUID) -> Bool {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { return false }
        bookmarks.remove(at: index)
        return true
    }

    /// Moves a bookmark up (negative `offset`) or down. False at either end.
    @discardableResult
    public mutating func move(id: UUID, by offset: Int) -> Bool {
        guard offset != 0, let index = bookmarks.firstIndex(where: { $0.id == id }),
              bookmarks.indices.contains(index + offset) else { return false }
        bookmarks.insert(bookmarks.remove(at: index), at: index + offset)
        return true
    }

    /// The bookmark that runs `command` in `directory`, whatever its name: a command row
    /// that is already saved says so instead of opening the form again.
    public func bookmark(running command: String, in directory: String?, home: String = NSHomeDirectory()) -> Bookmark? {
        guard let clean = try? Self.clean(command: command, name: nil, directory: directory, home: home) else { return nil }
        return bookmarks.first { $0.command == clean.command && $0.directory == clean.directory }
    }

    public struct MergeResult: Equatable, Sendable {
        public var added = 0
        /// Already saved with the same name, command and folder.
        public var duplicates = 0
        /// Without a command, or with a folder that is not a full path.
        public var invalid = 0

        public init(added: Int = 0, duplicates: Int = 0, invalid: Int = 0) {
            self.added = added
            self.duplicates = duplicates
            self.invalid = invalid
        }

        /// "Imported 2 bookmarks. 1 was already saved."
        public var summary: String {
            var parts = [added == 0 ? "No new bookmarks." : "Imported \(added) \(added == 1 ? "bookmark" : "bookmarks")."]
            if duplicates > 0 { parts.append("\(duplicates) \(duplicates == 1 ? "was" : "were") already saved.") }
            if invalid > 0 { parts.append("Skipped \(invalid) without a command or a full folder path.") }
            return parts.joined(separator: " ")
        }
    }

    /// Adds imported bookmarks after the user's own, in the file's order. Exact
    /// duplicates are skipped, and so are bookmarks that `clean` refuses.
    public mutating func merge(_ imported: [Bookmark], home: String = NSHomeDirectory()) -> MergeResult {
        var result = MergeResult()
        for item in imported {
            guard let clean = try? Self.clean(command: item.command, name: item.name, directory: item.directory, home: home) else {
                result.invalid += 1
                continue
            }
            var bookmark = item
            bookmark.command = clean.command
            bookmark.name = clean.name
            bookmark.directory = clean.directory
            if let index = bookmarks.firstIndex(where: { $0.isDuplicate(of: bookmark) }) {
                // Keep the word of a hook that saw this line change a cluster.
                if bookmark.clusterChange { bookmarks[index].clusterChange = true }
                result.duplicates += 1
                continue
            }
            if bookmarks.contains(where: { $0.id == bookmark.id }) { bookmark.id = UUID() }
            bookmarks.append(bookmark)
            result.added += 1
        }
        return result
    }

    // MARK: - JSON

    private struct FileFormat: Codable {
        var version: Int?
        var bookmarks: [Bookmark]
    }

    /// Reads `{"version": 1, "bookmarks": [...]}`, or a plain list of bookmarks.
    public static func decode(_ data: Data) throws -> BookmarkBook {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let file = try? decoder.decode(FileFormat.self, from: data) {
            return BookmarkBook(bookmarks: file.bookmarks)
        }
        return BookmarkBook(bookmarks: try decoder.decode([Bookmark].self, from: data))
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(FileFormat(version: Self.formatVersion, bookmarks: bookmarks))
    }
}
