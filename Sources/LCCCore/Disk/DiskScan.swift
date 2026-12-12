import Foundation

/// A developer folder that may be what fills the disk.
public struct DiskFolder: Identifiable, Hashable, Sendable {
    public var id: String
    /// "Xcode DerivedData", "node_modules in web".
    public var title: String
    /// "~/Library/Developer/Xcode/DerivedData", or what the number means.
    public var detail: String
    /// What Reveal in Finder shows; nil when revealing would not help (Docker's data
    /// lives in its VM disk image, which must not be deleted by hand).
    public var revealPath: String?
    /// Allocated size: the space the files take on disk, not their length (a sparse
    /// disk image can be 1 TB long and take 30 GB).
    public var bytes: Int64

    public init(id: String, title: String, detail: String, revealPath: String?, bytes: Int64) {
        self.id = id
        self.title = title
        self.detail = detail
        self.revealPath = revealPath
        self.bytes = bytes
    }

    /// "18.4 GB".
    public var sizeLabel: String { DiskSpace.formatBytes(bytes) }
}

/// What the Disk section lists.
public struct DiskScanResult: Equatable, Sendable {
    /// The largest folders over 1 GB, largest first, at most five.
    public var folders: [DiskFolder]
    /// Folders left out because reading them would ask for permission (Desktop,
    /// Documents, Downloads, iCloud Drive, other volumes).
    public var skippedForPermission: Int
    public var scannedAt: Date

    public init(folders: [DiskFolder], skippedForPermission: Int, scannedAt: Date) {
        self.folders = folders
        self.skippedForPermission = skippedForPermission
        self.scannedAt = scannedAt
    }
}

/// Sizes a short list of known developer folders, on demand only. It reads sizes and
/// never deletes or moves anything.
public enum DiskScanner {
    /// "Over 1 GB", in Finder's decimal units.
    public static let minimumBytes: Int64 = 1_000_000_000
    public static let maxRows = 5

    /// One folder to size: a single path, or several summed into one row.
    public struct Candidate: Hashable, Sendable {
        public var id: String
        public var title: String
        /// Shown under the title; nil shows the (shortened) path.
        public var detail: String?
        public var paths: [String]

        public init(id: String, title: String, detail: String? = nil, paths: [String]) {
            self.id = id
            self.title = title
            self.detail = detail
            self.paths = paths
        }
    }

    /// Package manager caches, summed into one row: name and path under the home folder.
    public static let packageCaches: [(name: String, path: String)] = [
        ("npm", ".npm"),
        ("Yarn", "Library/Caches/Yarn"),
        ("pnpm", "Library/pnpm/store"),
        ("pip", "Library/Caches/pip"),
        ("Homebrew", "Library/Caches/Homebrew"),
        ("CocoaPods", "Library/Caches/CocoaPods"),
        ("Gradle", ".gradle/caches"),
        ("Go modules", "go/pkg/mod"),
        ("Cargo", ".cargo/registry")
    ]

    /// The folders to size. `projectFolders` are folders commands ran in or servers
    /// listened from; each project's node_modules is its own row.
    public static func candidates(home: String, projectFolders: [String], fileExists: (String) -> Bool) -> (candidates: [Candidate], skipped: Int) {
        var list: [Candidate] = [
            Candidate(id: "derived-data", title: "Xcode DerivedData", paths: [home + "/Library/Developer/Xcode/DerivedData"]),
            Candidate(id: "simulators", title: "iOS simulators", paths: [home + "/Library/Developer/CoreSimulator"])
        ]
        let caches = packageCaches.map { (name: $0.name, path: home + "/" + $0.path) }.filter { fileExists($0.path) }
        if !caches.isEmpty {
            list.append(Candidate(id: "package-caches", title: "Package caches", detail: cacheNames(caches.map(\.name)) + " downloads", paths: caches.map(\.path)))
        }
        var skipped: Set<String> = []
        var seen: Set<String> = []
        for folder in projectFolders {
            let folder = (folder as NSString).standardizingPath
            // Decided before any file is touched there: looking for package.json in a
            // guarded folder would itself raise the prompt.
            if ProtectedFolders.isLibrary(folder, home: home) { continue }
            if ProtectedFolders.needsPermission(folder, home: home) {
                skipped.insert(folder)
                continue
            }
            guard let root = projectRoot(of: folder, home: home, fileExists: fileExists), seen.insert(root).inserted else { continue }
            let modules = root + "/node_modules"
            guard fileExists(modules) else { continue }
            list.append(Candidate(id: "node-modules:" + root, title: "node_modules in \((root as NSString).lastPathComponent)", paths: [modules]))
        }
        return (list, skipped.count)
    }

    /// "npm, pip and Homebrew".
    static func cacheNames(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
        }
    }

    /// The nearest folder at or above `folder` (but below the home folder) that has a
    /// package.json, so `~/web/src` gives `~/web`.
    static func projectRoot(of folder: String, home: String, fileExists: (String) -> Bool) -> String? {
        var current = (folder as NSString).standardizingPath
        let homePath = (home as NSString).standardizingPath
        while current.hasPrefix(homePath + "/") {
            if fileExists(current + "/package.json") { return current }
            current = (current as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// The five largest over 1 GB, largest first.
    public static func rows(_ sized: [DiskFolder]) -> [DiskFolder] {
        Array(sized.filter { $0.bytes > minimumBytes }.sorted { $0.bytes > $1.bytes }.prefix(maxRows))
    }

    /// Allocated size of everything under `path`, without following symbolic links.
    /// Nil when it does not exist or `isCancelled` says to stop.
    public static func allocatedSize(of path: String, isCancelled: () -> Bool = { false }) -> Int64? {
        let url = URL(fileURLWithPath: path)
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard !isCancelled(), (try? url.checkResourceIsReachable()) == true,
              let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true })
        else { return nil }
        let keySet = Set(keys)
        var total: Int64 = 0
        var count = 0
        for case let file as URL in enumerator {
            count += 1
            if count % 4096 == 0, isCancelled() { return nil }
            guard let values = try? file.resourceValues(forKeys: keySet), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }
}
