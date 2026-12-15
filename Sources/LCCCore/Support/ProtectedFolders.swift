import Foundation

/// Places where reading a file makes macOS ask the user for permission on behalf of
/// this app. The app never reads there, so it never raises such a prompt.
public enum ProtectedFolders {
    /// Folders macOS guards with a per-app prompt, relative to the home folder.
    static let guarded = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Pictures", "Movies", "Music"]

    /// One spelling per folder: `standardizingPath` drops "/private" only from paths that
    /// exist, so a folder and the home it is in could differ in it.
    private static func plain(_ path: String) -> String {
        let path = (path as NSString).standardizingPath
        return path.hasPrefix("/private/") ? String(path.dropFirst(8)) : path
    }

    /// Desktop, Documents, Downloads, iCloud Drive, Pictures, Movies, Music, and other
    /// volumes (external and network disks prompt too). A project can live there; it is
    /// skipped and counted as such.
    public static func needsPermission(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let (path, home) = (plain(path), plain(home))
        if guarded.contains(where: { path == home + "/" + $0 || path.hasPrefix(home + "/" + $0 + "/") }) { return true }
        return path.hasPrefix("/Volumes/")
    }

    /// ~/Library holds other apps' data (their containers, group containers, mail),
    /// which prompts "would like to access data from other apps". No project lives
    /// there, so it is ignored without counting.
    public static func isLibrary(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let (path, home) = (plain(path), plain(home))
        return path == home + "/Library" || path.hasPrefix(home + "/Library/")
    }

    /// True when reading a file at `path` could raise a permission prompt.
    public static func mayPrompt(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        needsPermission(path, home: home) || isLibrary(path, home: home)
    }
}
