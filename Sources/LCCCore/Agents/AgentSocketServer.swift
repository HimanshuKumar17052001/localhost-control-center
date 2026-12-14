import Darwin
import Foundation

/// Receives coding agents' hook events from `lcc-agent.zsh` on its own socket, and for
/// a permission prompt writes the decision clicked in the notch back on the same
/// connection. One request per connection; only the same user can connect (mode 0600
/// and a peer check).
///
/// The command hook's socket stays one-way; this one exists because a decision can
/// take minutes.
public final class AgentSocketServer: @unchecked Sendable {
    public struct Request: Sendable {
        public let id: UUID
        public let envelope: AgentEnvelope
        /// The helper's process; the agent is one of its ancestors.
        public let peerPID: Int32?
        /// True when the helper waits for a decision.
        public var awaitsDecision: Bool { envelope.wait > 0 }
    }

    public let socketPath: String
    private let handler: (Request) -> Void
    /// A waiting helper went away or ran out of time before a decision.
    private let onGone: (UUID) -> Void
    private let handlerQueue: DispatchQueue
    private let acceptQueue = DispatchQueue(label: "dev.localhostcontrolcenter.agents.accept", qos: .utility)
    private let connectionQueue = DispatchQueue(label: "dev.localhostcontrolcenter.agents.connection", qos: .utility, attributes: .concurrent)
    private let lock = NSLock()
    private var source: DispatchSourceRead?
    private var boundInode: ino_t?
    private var waiting: [UUID: Waiter] = [:]

    private final class Waiter {
        let fd: Int32
        var hangUp: DispatchSourceRead?
        var deadline: DispatchWorkItem?
        init(fd: Int32) { self.fd = fd }
    }

    /// Seconds to read the request line.
    static let readTimeout: TimeInterval = 2

    public init(
        socketPath: String = AppPaths.agentSocketPath,
        handlerQueue: DispatchQueue = .main,
        onGone: @escaping (UUID) -> Void = { _ in },
        handler: @escaping (Request) -> Void
    ) {
        self.socketPath = socketPath
        self.handlerQueue = handlerQueue
        self.onGone = onGone
        self.handler = handler
    }

    deinit { stop() }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return source != nil
    }

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard source == nil else { return }
        let (fd, inode) = try UnixListener.open(path: socketPath)
        boundInode = inode
        let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        readSource.setEventHandler { [weak self] in self?.acceptPending(listenFD: fd) }
        readSource.setCancelHandler { Darwin.close(fd) }
        source = readSource
        readSource.resume()
    }

    /// Stops accepting; waiting helpers get no decision, so their agents ask in the terminal.
    public func stop() {
        lock.lock()
        let pending = waiting
        waiting.removeAll()
        let current = source
        source = nil
        let inode = boundInode
        boundInode = nil
        lock.unlock()
        for (_, waiter) in pending { close(waiter) }
        guard let current else { return }
        current.cancel()
        UnixListener.remove(path: socketPath, inode: inode)
    }

    /// Sends the hook output for a waiting request and closes it. Nil sends nothing:
    /// the agent then shows its own prompt. Returns false when the helper already left.
    @discardableResult
    public func respond(to id: UUID, output: String?) -> Bool {
        lock.lock()
        let waiter = waiting.removeValue(forKey: id)
        lock.unlock()
        guard let waiter else { return false }
        let line = (output ?? "") + "\n"
        let sent = line.utf8CString.withUnsafeBufferPointer { buffer -> Bool in
            let count = buffer.count - 1 // without the terminating NUL
            return Darwin.write(waiter.fd, buffer.baseAddress, count) == count
        }
        close(waiter)
        return sent
    }

    public var waitingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return waiting.count
    }

    // MARK: - Connections

    private func acceptPending(listenFD: Int32) {
        while true {
            let client = Darwin.accept(listenFD, nil, nil)
            if client < 0 {
                if errno == EINTR { continue }
                return
            }
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            UnixSocket.setNoSigPipe(fd: client)
            UnixSocket.setTimeouts(fd: client, seconds: AgentSocketServer.readTimeout)

            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            guard getpeereid(client, &peerUID, &peerGID) == 0, peerUID == getuid() else {
                Darwin.close(client)
                continue
            }
            // Read now: once a helper that does not wait has closed, the peer is gone.
            let peer = AgentSocketServer.peerPID(fd: client)
            connectionQueue.async { [self] in serveConnection(fd: client, peerPID: peer) }
        }
    }

    /// Reads one request line. Internal so tests can drive it through a socketpair.
    func serveConnection(fd: Int32, peerPID knownPID: Int32? = nil) {
        guard let line = readLine(fd: fd), let envelope = AgentEnvelope.decode(line: line) else {
            Darwin.close(fd)
            return
        }
        let request = Request(id: UUID(), envelope: envelope, peerPID: knownPID ?? AgentSocketServer.peerPID(fd: fd))
        guard request.awaitsDecision else {
            Darwin.close(fd)
            handlerQueue.async { [handler] in handler(request) }
            return
        }
        let waiter = Waiter(fd: fd)
        // EOF on the connection means the helper went away: the hook timed out, or the
        // agent stopped waiting because the user answered in the terminal.
        let hangUp = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        hangUp.setEventHandler { [weak self] in
            // Anything sent after the request is read and ignored; end of file means gone.
            var scratch = [UInt8](repeating: 0, count: 512)
            let count = scratch.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }
            if count == 0 || (count < 0 && errno != EAGAIN && errno != EINTR) { self?.drop(request.id) }
        }
        waiter.hangUp = hangUp
        let deadline = DispatchWorkItem { [weak self] in self?.drop(request.id) }
        waiter.deadline = deadline
        lock.lock()
        waiting[request.id] = waiter
        lock.unlock()
        hangUp.resume()
        acceptQueue.asyncAfter(deadline: .now() + .seconds(envelope.wait + 1), execute: deadline)
        handlerQueue.async { [handler] in handler(request) }
    }

    private func drop(_ id: UUID) {
        lock.lock()
        let waiter = waiting.removeValue(forKey: id)
        lock.unlock()
        guard let waiter else { return }
        close(waiter)
        handlerQueue.async { [onGone] in onGone(id) }
    }

    private func close(_ waiter: Waiter) {
        waiter.deadline?.cancel()
        if let hangUp = waiter.hangUp {
            hangUp.setCancelHandler { Darwin.close(waiter.fd) }
            hangUp.cancel()
        } else {
            Darwin.close(waiter.fd)
        }
    }

    private func readLine(fd: Int32) -> String? {
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while pending.count <= AgentEnvelope.maxLineBytes {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                pending.append(buffer, count: count)
                if let newline = pending.firstIndex(of: 0x0A) {
                    return String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                }
                continue
            }
            if count == 0 { return pending.isEmpty ? nil : String(decoding: pending, as: UTF8.self) }
            if errno == EINTR { continue }
            return nil
        }
        return nil
    }

    static func peerPID(fd: Int32) -> Int32? {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else { return nil }
        return pid
    }
}
