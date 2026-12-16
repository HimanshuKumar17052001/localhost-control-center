import Foundation

/// Reads `netstat -anv -p tcp`: the listeners of every user. Without admin rights lsof
/// lists only the current user's, so a server started with sudo is missing from it.
enum NetstatParser {
    static let path = "/usr/sbin/netstat"
    static let arguments = ["-anv", "-p", "tcp"]

    struct Listener: Equatable {
        var pid: Int32
        var port: UInt16
        var address: String
    }

    /// The process is the "process:pid" column on newer macOS, and a "pid" column on older
    /// ones. A process name may hold spaces, so there the pid is found by what follows it:
    /// the socket's state and options, two fixed-width hex numbers.
    static func parse(_ output: String) -> [Listener] {
        var pidColumn: Int?
        var found: [Listener] = []
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("Proto") {
                let header = line.replacingOccurrences(of: "Local Address", with: "local").replacingOccurrences(of: "Foreign Address", with: "foreign")
                pidColumn = header.split(separator: " ").firstIndex(of: "pid")
                continue
            }
            let columns = line.split(separator: " ")
            guard columns.count > 6, columns[0].hasPrefix("tcp"), columns[5] == "LISTEN", let (address, port) = endpoint(columns[3]) else { continue }
            let pid: Int32?
            if let pidColumn {
                pid = columns.indices.contains(pidColumn) ? Int32(columns[pidColumn]) : nil
            } else {
                pid = line.range(of: #":[0-9]+ +[0-9a-f]{5} +[0-9a-f]{8} "#, options: .regularExpression)
                    .flatMap { Int32(line[$0].dropFirst().prefix { $0.isNumber }) }
            }
            guard let pid, pid > 0 else { continue }
            let listener = Listener(pid: pid, port: port, address: address)
            if !found.contains(listener) { found.append(listener) }
        }
        return found
    }

    /// "127.0.0.1.3000", "*.80", "::1.631": the port is after the last dot. Addresses are
    /// written as lsof writes them.
    private static func endpoint(_ text: Substring) -> (String, UInt16)? {
        guard let dot = text.lastIndex(of: "."), let port = UInt16(text[text.index(after: dot)...]), port > 0 else { return nil }
        let host = String(text[..<dot])
        return (host.contains(":") ? "[\(host)]" : host, port)
    }
}
