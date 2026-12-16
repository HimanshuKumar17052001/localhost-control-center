#if DEBUG
import Foundation
import LCCCore

/// Screenshots and demos only, and only in a debug build: `-demoPortsFile <path>`
/// lists made-up listeners in place of the lsof scan, so a screenshot never shows
/// the real ports of the Mac it was taken on. Release builds don't contain this.
///
/// The file is a JSON array:
/// `[{"pid": 99001, "name": "node", "port": 3000, "addresses": ["127.0.0.1"],
///    "command": "node node_modules/.bin/next dev", "owned": true}]`
/// `owned` shows the row as your process (with Kill on hover). Killing still checks
/// the real listener first, so it refuses: nothing listens there. `user` shows it as
/// another user's, such as a server started with sudo.
enum DemoPorts {
    private struct Entry: Decodable {
        var pid: Int32
        var name: String
        var port: UInt16
        var addresses: [String]?
        var command: String?
        var owned: Bool?
        var user: String?
    }

    /// A scanner that reads the file each time, or nil when the argument isn't set.
    static func scanner(defaults: UserDefaults = .standard) -> (@Sendable () throws -> [ListeningPort])? {
        guard let path = defaults.string(forKey: "demoPortsFile"), !path.isEmpty else { return nil }
        return {
            let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            return entries.map { entry in
                var port = ListeningPort(pid: entry.pid, processName: entry.name, user: entry.user, port: entry.port,
                                         addresses: entry.addresses ?? ["127.0.0.1"], commandLine: entry.command, isOtherUsers: entry.user != nil)
                if entry.owned == true { port.ownedProcessStart = Date(timeIntervalSince1970: 0) }
                return port
            }
        }
    }
}
#endif
