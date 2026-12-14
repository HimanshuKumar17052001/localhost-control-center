import Darwin
import Foundation

/// Reads and writes bookmarks.json. Commands may hold tokens, so the file is readable
/// by the user only. It is the only copy of the user's bookmarks, so a file that cannot
/// be read is never written over.
public enum BookmarkFile {
    public enum Loaded: Equatable {
        /// The saved bookmarks; none when there is no file yet.
        case loaded(BookmarkBook)
        /// The file was not valid JSON for bookmarks. It was renamed to `keptAs`, and the
        /// list starts empty.
        case setAside(keptAs: String)
        /// The file could not be read, or not set aside. Saving would replace it, so
        /// changes stay in memory.
        case unreadable(reason: String)
    }

    public static func load(from path: String, now: Date = Date()) -> Loaded {
        guard FileManager.default.fileExists(atPath: path) else { return .loaded(BookmarkBook()) }
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            return .unreadable(reason: error.localizedDescription)
        }
        if let book = try? BookmarkBook.decode(data) { return .loaded(book) }
        do {
            return .setAside(keptAs: try setAside(path, now: now))
        } catch {
            return .unreadable(reason: error.localizedDescription)
        }
    }

    /// Renames a file that could not be decoded to `<name>.corrupt-<date>`, next to it,
    /// never over an earlier copy.
    static func setAside(_ path: String, now: Date) throws -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = "\(path).corrupt-\(formatter.string(from: now))"
        var candidate = base
        var attempt = 1
        while true {
            do {
                try FileManager.default.moveItem(atPath: path, toPath: candidate)
                return candidate
            } catch let error as CocoaError where error.code == .fileWriteFileExists && attempt < 100 {
                attempt += 1
                candidate = "\(base)-\(attempt)"
            }
        }
    }

    /// Writes the bookmarks to `path` (mode 0600) in a folder only the user can open
    /// (0700). A folder that an older build made with a wider mode is tightened.
    public static func save(_ book: BookmarkBook, to path: String) throws {
        let directory = (path as NSString).deletingLastPathComponent
        let fileManager = FileManager.default
        try fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attributes = try fileManager.attributesOfItem(atPath: directory)
        if attributes[.type] as? FileAttributeType == .typeDirectory,
           let mode = attributes[.posixPermissions] as? Int, mode & 0o077 != 0 {
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        }
        try writePrivately(try book.encoded(), to: path)
    }

    /// Writes `data` to a new file that only the user can read, then renames it over
    /// `path`, so a crash never leaves half a file. Also used for exports.
    public static func writePrivately(_ data: Data, to path: String) throws {
        let directory = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let temporary = (directory as NSString).appendingPathComponent(".\(name).\(UUID().uuidString).tmp")
        // Created empty with its final mode, so the content is never readable by others.
        guard FileManager.default.createFile(atPath: temporary, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: path])
        }
        do {
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: temporary))
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            guard rename(temporary, path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(atPath: temporary)
            throw error
        }
    }
}
