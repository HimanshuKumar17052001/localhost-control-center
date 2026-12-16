import Foundation

/// Finding the folder a command runs in: what a typed path means, and the folders inside
/// one. Folders macOS guards are never read, so looking around raises no prompt.
public enum FolderBrowser {
    /// The folders inside one folder.
    public struct Listing: Equatable, Sendable {
        public var folder: String
        public var names: [String]
        /// macOS guards it (Desktop, Documents, another disk), so it was not read.
        public var isGuarded: Bool

        public init(folder: String, names: [String] = [], isGuarded: Bool = false) {
            self.folder = folder
            self.names = names
            self.isGuarded = isGuarded
        }
    }

    /// A full path without `.`, `..` and repeated slashes, as `cd` writes it: by its
    /// names, whatever is a link.
    public static func resolve(_ typed: String, in base: String, home: String = NSHomeDirectory()) -> String {
        let path: String
        if typed.isEmpty { path = base } else if typed == "~" || typed.hasPrefix("~/") { path = home + typed.dropFirst() } else {
            path = typed.hasPrefix("/") ? typed : base + "/" + typed
        }
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    public static func parent(of folder: String) -> String? {
        folder == "/" ? nil : resolve("..", in: folder)
    }

    /// The path in `cd <path>`, or "~" for `cd` alone. Nil for any other command and for
    /// what only the shell can work out: `cd -`, `cd $DIR`, `cd sh*p`, `cd a && b`.
    public static func destination(ofCd command: String) -> String? {
        let tokens = ShellCommand.tokens(command)
        guard tokens.first == .word("cd"), tokens.count <= 2 else { return nil }
        guard tokens.count == 2 else { return "~" }
        guard case .word(let path) = tokens[1] else { return nil }
        let typed = command.drop { $0 != " " }
        guard !typed.contains(where: { "$`*?[]{}()<>!=#".contains($0) }), !path.hasPrefix("-"), !path.hasPrefix("+"),
              !path.hasPrefix("~") || path == "~" || path.hasPrefix("~/") else { return nil }
        return path
    }

    /// What is being typed after `cd `: "" right after the space. Nil when it is not that.
    public static func typedPath(afterCd command: String) -> String? {
        guard command.hasPrefix("cd "), !command.contains("\n") else { return nil }
        let rest = command.dropFirst(3).drop { $0 == " " }
        if rest.isEmpty { return "" }
        return destination(ofCd: "cd " + rest)
    }

    /// The folder to look in for a path that is being typed, and the start of the name
    /// that is wanted there: "~/code/sh" is "sh" in ~/code.
    public static func split(_ typed: String) -> (folder: String, name: String) {
        if typed == "~" || typed == ".." || typed.hasSuffix("/..") { return (typed, "") }
        guard let slash = typed.lastIndex(of: "/") else { return ("", typed) }
        return (String(typed[...slash]), String(typed[typed.index(after: slash)...]))
    }

    /// Names that start with what is typed, then names that contain it. Hidden folders
    /// show once a dot is typed.
    public static func matching(_ name: String, in names: [String]) -> [String] {
        let visible = names.filter { !$0.hasPrefix(".") || name.hasPrefix(".") }
        guard !name.isEmpty else { return visible }
        let first = visible.filter { $0.range(of: name, options: [.caseInsensitive, .anchored]) != nil }
        return first + visible.filter { !first.contains($0) && $0.range(of: name, options: .caseInsensitive) != nil }
    }

    /// A path as one word for the shell: "My Folder" gives `My\ Folder`.
    public static func escaped(_ path: String) -> String {
        path.reduce(into: "") { text, character in
            let plain = character.isLetter || character.isNumber || "/._-~+,:@%".contains(character)
            text += plain ? String(character) : "\\\(character)"
        }
    }

    public static func isFolder(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue
    }

    /// The folders in `folder`, links to folders included, apps and other packages left
    /// out. Reads the disk: call it off the main thread.
    public static func list(_ folder: String, home: String = NSHomeDirectory(), limit: Int = 500) -> Listing {
        if ProtectedFolders.mayPrompt(folder, home: home) { return Listing(folder: folder, isGuarded: true) }
        let url = URL(fileURLWithPath: folder, isDirectory: true)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys))) ?? []
        let names = items.filter { item in
            guard let values = try? item.resourceValues(forKeys: keys), values.isPackage != true else { return false }
            if values.isSymbolicLink == true {
                // Where it leads may be guarded: looking there would prompt.
                guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: item.path) else { return false }
                let path = resolve(target, in: folder, home: home)
                return !ProtectedFolders.mayPrompt(path, home: home) && isFolder(path)
            }
            return values.isDirectory == true
        }.map(\.lastPathComponent)
        return Listing(folder: folder, names: Array(names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.prefix(limit)))
    }
}
