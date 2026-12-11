import Darwin
import Foundation

public enum UnixHTTPError: Error, Equatable, LocalizedError {
    case socketNotFound(String)
    case permissionDenied(String)
    case connectionRefused(String)
    case timeout
    case malformedResponse(String)
    case pathTooLong(String)
    case invalidRequest(String)
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .socketNotFound(let path): return "No socket at \(path)"
        case .permissionDenied(let path): return "Permission denied connecting to \(path)"
        case .connectionRefused(let path): return "Connection refused at \(path) (is the daemon running?)"
        case .timeout: return "Timed out talking to the socket"
        case .malformedResponse(let reason): return "Malformed HTTP response: \(reason)"
        case .pathTooLong(let path): return "Socket path is too long for a Unix socket: \(path)"
        case .invalidRequest(let reason): return "Invalid request: \(reason)"
        case .io(let reason): return "Socket I/O error: \(reason)"
        }
    }
}

/// Minimal HTTP/1.1 client over a Unix domain socket (URLSession cannot use them).
/// One request per connection, `Connection: close`, response read until EOF.
public final class UnixHTTPClient: @unchecked Sendable {
    public let socketPath: String
    public let timeout: TimeInterval
    /// Upper bound on response size so a misbehaving peer cannot exhaust memory.
    public var maxResponseBytes = 32 * 1024 * 1024

    private let queue = DispatchQueue(label: "dev.localhostcontrolcenter.unixhttp", qos: .utility, attributes: .concurrent)

    public init(socketPath: String, timeout: TimeInterval = 5) {
        self.socketPath = socketPath
        self.timeout = timeout
    }

    /// Sends a request without a body. `timeout` overrides the client default
    /// for slow endpoints such as container stop/restart.
    public func send(method: String, path: String, timeout: TimeInterval? = nil) async throws -> HTTPResponse {
        let effectiveTimeout = timeout ?? self.timeout
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    try self.sendBlocking(method: method, path: path, timeout: effectiveTimeout)
                })
            }
        }
    }

    /// Blocking variant of `send`. Do not call on the main thread.
    public func sendBlocking(method: String, path: String, timeout: TimeInterval? = nil) throws -> HTTPResponse {
        let effectiveTimeout = timeout ?? self.timeout
        let request = try UnixHTTPClient.buildRequest(method: method, path: path)

        let fd = try UnixSocket.connect(path: socketPath, timeout: effectiveTimeout)
        defer { Darwin.close(fd) }

        let deadline = Date().addingTimeInterval(effectiveTimeout)
        try writeAll(fd: fd, data: Data(request.utf8))
        let raw = try readToEOF(fd: fd, deadline: deadline)

        do {
            return try HTTPResponseParser.parse(raw)
        } catch {
            throw UnixHTTPError.malformedResponse(error.localizedDescription)
        }
    }

    static func buildRequest(method: String, path: String) throws -> String {
        let allowedMethods: Set<String> = ["GET", "POST", "DELETE", "HEAD", "PUT"]
        guard allowedMethods.contains(method) else {
            throw UnixHTTPError.invalidRequest("unsupported method \(method)")
        }
        // Reject anything that could split the request line or inject headers.
        guard path.hasPrefix("/"),
              !path.unicodeScalars.contains(where: { $0.value < 0x21 || $0.value == 0x7F || $0.value > 0x7E }) else {
            throw UnixHTTPError.invalidRequest("path must be printable ASCII without spaces")
        }
        var request = "\(method) \(path) HTTP/1.1\r\n"
        request += "Host: docker\r\n"
        request += "User-Agent: LocalhostControlCenter\r\n"
        request += "Accept: application/json\r\n"
        request += "Connection: close\r\n"
        if method == "POST" || method == "PUT" {
            request += "Content-Length: 0\r\n"
        }
        request += "\r\n"
        return request
    }

    private func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, base + offset, buffer.count - offset)
                if written > 0 {
                    offset += written
                    continue
                }
                let code = errno
                if written < 0 && code == EINTR { continue }
                if code == EAGAIN || code == EWOULDBLOCK { throw UnixHTTPError.timeout }
                throw UnixHTTPError.io(String(cString: strerror(code)))
            }
        }
    }

    private func readToEOF(fd: Int32, deadline: Date) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            if Date() > deadline { throw UnixHTTPError.timeout }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                result.append(buffer, count: count)
                if result.count > maxResponseBytes {
                    throw UnixHTTPError.malformedResponse("response larger than \(maxResponseBytes) bytes")
                }
                continue
            }
            if count == 0 { return result }
            let code = errno
            if code == EINTR { continue }
            if code == EAGAIN || code == EWOULDBLOCK { throw UnixHTTPError.timeout }
            throw UnixHTTPError.io(String(cString: strerror(code)))
        }
    }
}

/// POSIX helpers shared by the HTTP client and the event socket server.
enum UnixSocket {
    /// sun_path is 104 bytes on Darwin, including the terminating NUL.
    static let maxPathBytes = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    static func makeAddress(path: String) -> sockaddr_un? {
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count <= maxPathBytes else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    static func setTimeouts(fd: Int32, seconds: TimeInterval) {
        let whole = Int(seconds)
        var tv = timeval(tv_sec: whole, tv_usec: Int32((seconds - Double(whole)) * 1_000_000))
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, size)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, size)
    }

    static func setNoSigPipe(fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Connects a blocking AF_UNIX stream socket with I/O timeouts applied.
    static func connect(path: String, timeout: TimeInterval) throws -> Int32 {
        guard var address = makeAddress(path: path) else {
            throw UnixHTTPError.pathTooLong(path)
        }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw UnixHTTPError.io(String(cString: strerror(errno)))
        }
        setNoSigPipe(fd: fd)
        setTimeouts(fd: fd, seconds: timeout)

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result != 0 {
            let code = errno
            Darwin.close(fd)
            switch code {
            case ENOENT, ENOTDIR, ENOTSOCK: throw UnixHTTPError.socketNotFound(path)
            case EACCES, EPERM: throw UnixHTTPError.permissionDenied(path)
            case ECONNREFUSED: throw UnixHTTPError.connectionRefused(path)
            case ETIMEDOUT, EAGAIN: throw UnixHTTPError.timeout
            default: throw UnixHTTPError.io(String(cString: strerror(code)))
            }
        }
        return fd
    }
}
