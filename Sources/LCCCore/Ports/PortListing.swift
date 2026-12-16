import Foundation

extension ListeningPort {
    /// The program's name for a row title: the last path component of argv[0]
    /// ("claude"), falling back to lsof's process name. lsof reports the executable's
    /// file name, which for versioned installs is a version string ("2.1.341").
    public var displayName: String {
        if let executable = commandParts?.executable {
            // A server that renames itself: "nginx: master process /usr/sbin/nginx".
            let name = (executable as NSString).lastPathComponent
            if name.count > 1 { return name.hasSuffix(":") ? String(name.dropLast()) : name }
            if !name.isEmpty { return name }
        }
        return processName
    }

    /// lsof's process name when it adds something to `displayName` (a version).
    public var processNameDetail: String? {
        processName == displayName ? nil : processName
    }

    /// Arguments after argv[0].
    public var arguments: String? { commandParts?.arguments }

    /// The row's second line: the arguments, after the version lsof saw when argv[0]
    /// is a bare name ("2.1.341 --chrome"). The executable's path is left out: the
    /// title already names the program ("/Applications/Raycast.app/…/Raycast" says
    /// nothing "Raycast" does not), and the tooltip has the whole command line.
    public var rowDetail: String? {
        guard let parts = commandParts else { return nil }
        var out: [String] = []
        if !parts.executable.contains("/"), let version = processNameDetail { out.append(version) }
        if let arguments = parts.arguments { out.append(arguments) }
        return out.isEmpty ? nil : out.joined(separator: " ")
    }

    /// argv[0] and the rest. ps joins argv with spaces, so an app's executable, whose
    /// path may hold spaces ("/Applications/Wispr Flow.app/Contents/MacOS/Wispr Flow"),
    /// ends where its options start (the first " -"), not at the first space.
    var commandParts: (executable: String, arguments: String?)? {
        guard let line = commandLine?.trimmingCharacters(in: .whitespaces), !line.isEmpty else { return nil }
        let options = line.range(of: " -")
        let head = options.map { String(line[..<$0.lowerBound]) } ?? line
        if line.hasPrefix("/"), head.contains(".app/Contents/") {
            let rest = options.map { String(line[$0.lowerBound...]).trimmingCharacters(in: .whitespaces) }
            return (head, rest?.isEmpty == false ? rest : nil)
        }
        let parts = line.split(separator: " ", maxSplits: 1)
        let rest = parts.count == 2 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        return (String(parts[0]), rest.isEmpty ? nil : rest)
    }

    /// Bound only to 127.0.0.1 / ::1: reachable from this Mac only.
    public var isLoopbackOnly: Bool {
        !addresses.isEmpty && addresses.allSatisfy(ListeningPort.isLoopbackAddress)
    }

    /// 32768 and up: macOS hands these out for ephemeral ports.
    public var isEphemeral: Bool { port >= ListeningPort.ephemeralStart }

    public static let ephemeralStart: UInt16 = 32768

    public static func isLoopbackAddress(_ address: String) -> Bool {
        let bare = address.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return bare == "::1" || bare.hasPrefix("127.") || bare == "localhost"
    }
}

/// Orders the ports list and folds repeats of one program into a group.
public enum PortListing {
    public enum Item: Identifiable, Equatable {
        case single(ListeningPort)
        /// Two or more ports owned by programs with the same name ("claude · 11 ports").
        case group(name: String, ports: [ListeningPort])

        public var id: String {
            switch self {
            case .single(let port): return port.id
            case .group(let name, _): return "group:\(name)"
            }
        }

        public var ports: [ListeningPort] {
            switch self {
            case .single(let port): return [port]
            case .group(_, let ports): return ports
            }
        }
    }

    /// Well-known and low ports first; ephemeral (32768+) and loopback-only ones later.
    public static func sortKey(_ port: ListeningPort) -> (Int, Int, UInt16) {
        (port.isEphemeral ? 1 : 0, port.isLoopbackOnly ? 1 : 0, port.port)
    }

    public static func sorted(_ ports: [ListeningPort]) -> [ListeningPort] {
        ports.sorted { lhs, rhs in
            let l = sortKey(lhs), r = sortKey(rhs)
            if l != r { return l < r }
            return lhs.pid < rhs.pid
        }
    }

    /// Sorted items; programs with more than one port become one group placed
    /// where its first port would sort.
    public static func items(_ ports: [ListeningPort]) -> [Item] {
        let ordered = sorted(ports)
        var byName: [String: [ListeningPort]] = [:]
        for port in ordered { byName[port.displayName, default: []].append(port) }
        var placed = Set<String>()
        var items: [Item] = []
        for port in ordered {
            let name = port.displayName
            let members = byName[name] ?? [port]
            if members.count == 1 {
                items.append(.single(port))
            } else if !placed.contains(name) {
                placed.insert(name)
                items.append(.group(name: name, ports: members))
            }
        }
        return items
    }
}
