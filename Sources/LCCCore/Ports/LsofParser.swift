import Foundation

/// Parses the field output of `lsof -nP -iTCP -sTCP:LISTEN -FpcLn`.
///
/// Each line starts with a one character field identifier:
/// `p` pid (starts a new process set), `c` command, `L` login name,
/// `f` file descriptor (starts a new file set), `n` socket name.
/// Other identifiers (t, P, T, ...) are ignored.
public enum LsofParser {
    public static func parse(_ output: String) -> [ListeningPort] {
        var merged: [String: ListeningPort] = [:]
        var order: [String] = []

        var currentPID: Int32?
        var currentCommand = ""
        var currentUser: String?

        // Split on both \n and \r\n; lsof uses \n but be lenient.
        for rawLine in output.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let line = rawLine.hasSuffix("\r") ? rawLine.dropLast() : Substring(rawLine)
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())

            switch tag {
            case "p":
                currentPID = Int32(value)
                currentCommand = ""
                currentUser = nil
            case "c":
                currentCommand = decodeEscapes(value)
            case "L":
                currentUser = value.isEmpty ? nil : value
            case "n":
                guard let pid = currentPID, let (host, port) = parseName(value) else { continue }
                let key = "\(pid):\(port)"
                if var existing = merged[key] {
                    if !existing.addresses.contains(host) {
                        existing.addresses.append(host)
                    }
                    merged[key] = existing
                } else {
                    merged[key] = ListeningPort(
                        pid: pid,
                        processName: currentCommand.isEmpty ? "pid \(pid)" : currentCommand,
                        user: currentUser,
                        port: port,
                        addresses: [host]
                    )
                    order.append(key)
                }
            default:
                continue
            }
        }

        return order.compactMap { merged[$0] }.sorted { lhs, rhs in
            if lhs.port != rhs.port { return lhs.port < rhs.port }
            return lhs.pid < rhs.pid
        }
    }

    /// Splits an lsof socket name such as `*:3000`, `127.0.0.1:5432`,
    /// `[::1]:8080` or `[::]:9000` into host and port. The port is the text
    /// after the last ':'. Connected sockets (`a->b`) use the local side.
    public static func parseName(_ name: String) -> (host: String, port: UInt16)? {
        var local = Substring(name)
        if let arrow = local.range(of: "->") {
            local = local[..<arrow.lowerBound]
        }
        // lsof may append a state such as " (LISTEN)" when -F is not used.
        if let space = local.firstIndex(of: " ") {
            local = local[..<space]
        }
        guard let colon = local.lastIndex(of: ":") else { return nil }
        let host = String(local[..<colon])
        let portText = local[local.index(after: colon)...]
        guard !host.isEmpty, let port = UInt16(portText), port > 0 else { return nil }
        return (host, port)
    }

    /// Decodes lsof's `\xNN` escapes for non-printable or non-ASCII bytes.
    /// Escaped byte runs are reassembled as UTF-8 (invalid sequences become U+FFFD).
    public static func decodeEscapes(_ value: String) -> String {
        guard value.contains("\\x") else { return value }
        let input = Array(value.utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(input.count)
        var index = 0
        while index < input.count {
            if input[index] == UInt8(ascii: "\\"),
               index + 3 < input.count,
               input[index + 1] == UInt8(ascii: "x"),
               let high = hexValue(input[index + 2]),
               let low = hexValue(input[index + 3]) {
                bytes.append(high << 4 | low)
                index += 4
            } else {
                bytes.append(input[index])
                index += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
        default: return nil
        }
    }
}
