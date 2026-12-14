import Darwin
import Foundation

public enum EventSocketServerError: Error, Equatable, LocalizedError {
    /// sun_path holds at most `maxBytes` bytes (103 on macOS, plus the NUL).
    case pathTooLong(path: String, maxBytes: Int)
    case directoryCreationFailed(String)
    /// Something other than a socket already exists at the path; it is left alone.
    case pathOccupied(String)
    /// Another process is already accepting connections on the socket.
    case alreadyInUse(String)
    case socketFailed(errno: Int32)
    case bindFailed(errno: Int32)
    case chmodFailed(errno: Int32)
    case listenFailed(errno: Int32)

    public var errorDescription: String? {
        switch self {
        case .pathTooLong(let path, let maxBytes):
            return "Socket path is longer than \(maxBytes) bytes: \(path)"
        case .directoryCreationFailed(let reason):
            return "Could not create the socket directory: \(reason)"
        case .pathOccupied(let path):
            return "A non-socket file already exists at \(path)"
        case .alreadyInUse(let path):
            return "Another instance is already listening on \(path)"
        case .socketFailed(let code):
            return "socket() failed: \(String(cString: strerror(code)))"
        case .bindFailed(let code):
            return "bind() failed: \(String(cString: strerror(code)))"
        case .chmodFailed(let code):
            return "chmod() on the socket failed: \(String(cString: strerror(code)))"
        case .listenFailed(let code):
            return "listen() failed: \(String(cString: strerror(code)))"
        }
    }
}

/// Unix domain socket server that receives newline-delimited `CommandEvent`
/// JSON from the zsh hook. Only connections from the same user are accepted.
public final class EventSocketServer: @unchecked Sendable {
    public let socketPath: String
    /// Bytes accepted per connection before it is closed.
    public let maxBytesPerConnection: Int

    private let handler: (CommandEvent) -> Void
    private let envHandler: ((ShellEnvEvent) -> Void)?
    private let handlerQueue: DispatchQueue
    private let acceptQueue = DispatchQueue(label: "dev.localhostcontrolcenter.events.accept", qos: .utility)
    private let connectionQueue = DispatchQueue(label: "dev.localhostcontrolcenter.events.connection", qos: .utility, attributes: .concurrent)
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var boundInode: ino_t?

    /// Idle connections are dropped after this many seconds without data.
    static let readTimeout: TimeInterval = 2

    /// Longest socket path that fits in sockaddr_un.sun_path (103 bytes on macOS).
    public static var maxPathBytes: Int { UnixSocket.maxPathBytes }

    public init(
        socketPath: String = AppPaths.eventSocketPath,
        maxBytesPerConnection: Int = 256 * 1024,
        handlerQueue: DispatchQueue = .main,
        envHandler: ((ShellEnvEvent) -> Void)? = nil,
        handler: @escaping (CommandEvent) -> Void
    ) {
        self.socketPath = socketPath
        self.maxBytesPerConnection = maxBytesPerConnection
        self.handlerQueue = handlerQueue
        self.envHandler = envHandler
        self.handler = handler
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return source != nil
    }

    /// Creates the parent directory (0700) if needed, replaces a stale socket,
    /// binds, restricts the socket to the current user (0600) and starts accepting.
    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard source == nil else { return }

        let (fd, inode) = try UnixListener.open(path: socketPath)
        boundInode = inode

        let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        readSource.setEventHandler { [weak self] in
            self?.acceptPending(listenFD: fd)
        }
        readSource.setCancelHandler {
            Darwin.close(fd)
        }
        source = readSource
        readSource.resume()
    }

    /// Stops accepting, closes the listening socket and removes the socket file.
    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard let source else { return }
        source.cancel()
        self.source = nil

        UnixListener.remove(path: socketPath, inode: boundInode)
        boundInode = nil
    }

    // MARK: - Connections

    private func acceptPending(listenFD: Int32) {
        while true {
            let client = Darwin.accept(listenFD, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return // EAGAIN: nothing left to accept
            }

            // Accepted sockets inherit O_NONBLOCK on Darwin; reads below are blocking with a timeout.
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            UnixSocket.setNoSigPipe(fd: client)
            UnixSocket.setTimeouts(fd: client, seconds: EventSocketServer.readTimeout)

            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            guard getpeereid(client, &peerUID, &peerGID) == 0, peerUID == getuid() else {
                Darwin.close(client)
                continue
            }

            connectionQueue.async { [self] in
                self.serveConnection(fd: client)
            }
        }
    }

    /// Reads newline-delimited events from one connected client until EOF,
    /// timeout or the byte cap, then closes `fd`. Internal so tests can drive it
    /// through a socketpair when binding a path is not possible.
    func serveConnection(fd: Int32) {
        defer { Darwin.close(fd) }
        var pending = Data()
        var total = 0
        var buffer = [UInt8](repeating: 0, count: 4096)

        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                total += count
                guard total <= maxBytesPerConnection else { return }
                pending.append(buffer, count: count)
                while let newline = pending.firstIndex(of: 0x0A) {
                    let line = pending[pending.startIndex..<newline]
                    deliver(line)
                    pending.removeSubrange(pending.startIndex...newline)
                }
                // A single line can never be valid past the decoder limit.
                guard pending.count <= CommandEventDecoder.maxLineBytes else { return }
                continue
            }
            if count == 0 {
                if !pending.isEmpty { deliver(pending) }
                return
            }
            if errno == EINTR { continue }
            return // timeout or connection error
        }
    }

    private func deliver(_ line: Data) {
        let text = String(decoding: line, as: UTF8.self)
        if let envHandler, let env = ShellEnvEvent.decode(line: text) {
            handlerQueue.async { envHandler(env) }
            return
        }
        guard let event = CommandEventDecoder.decode(line: text) else { return }
        let handler = self.handler
        handlerQueue.async {
            handler(event)
        }
    }
}

/// Binding a listening Unix socket the way both servers need it: a private directory,
/// a stale socket replaced (never another program's file, never a live server), mode
/// 0600, non-blocking accepts.
enum UnixListener {
    /// The listening descriptor and the socket file's inode.
    static func open(path: String, backlog: Int32 = 16) throws -> (fd: Int32, inode: ino_t?) {
        guard var address = UnixSocket.makeAddress(path: path) else {
            throw EventSocketServerError.pathTooLong(path: path, maxBytes: UnixSocket.maxPathBytes)
        }
        try prepareDirectory(for: path)
        try removeStaleSocket(at: path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw EventSocketServerError.socketFailed(errno: errno) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let code = errno
            Darwin.close(fd)
            throw EventSocketServerError.bindFailed(errno: code)
        }
        guard chmod(path, 0o600) == 0 else {
            let code = errno
            Darwin.close(fd)
            unlink(path)
            throw EventSocketServerError.chmodFailed(errno: code)
        }
        guard listen(fd, backlog) == 0 else {
            let code = errno
            Darwin.close(fd)
            unlink(path)
            throw EventSocketServerError.listenFailed(errno: code)
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        var info = stat()
        return (fd, lstat(path, &info) == 0 ? info.st_ino : nil)
    }

    /// Removes the socket file only if it is still the one this server created.
    static func remove(path: String, inode: ino_t?) {
        var info = stat()
        if lstat(path, &info) == 0,
           (info.st_mode & S_IFMT) == S_IFSOCK,
           inode == nil || info.st_ino == inode {
            unlink(path)
        }
    }

    private static func prepareDirectory(for path: String) throws {
        let directory = (path as NSString).deletingLastPathComponent
        guard !directory.isEmpty, !FileManager.default.fileExists(atPath: directory) else { return }
        do {
            try FileManager.default.createDirectory(
                atPath: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw EventSocketServerError.directoryCreationFailed(error.localizedDescription)
        }
    }

    private static func removeStaleSocket(at path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        guard (info.st_mode & S_IFMT) == S_IFSOCK else {
            throw EventSocketServerError.pathOccupied(path)
        }
        if let fd = try? UnixSocket.connect(path: path, timeout: 0.5) {
            Darwin.close(fd)
            throw EventSocketServerError.alreadyInUse(path)
        }
        unlink(path)
    }
}
