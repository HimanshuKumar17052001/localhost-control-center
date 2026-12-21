import Darwin
import Foundation

/// One process started by the app, with its output as it comes.
///
/// Its output is a terminal device, so programs print line by line as they would in a
/// terminal window, but it has no input and no terminal to ask on: a command that wants
/// a password or an answer fails at once instead of waiting unseen. It leads a session
/// of its own, so `stop` reaches everything it started.
public final class CommandRun: @unchecked Sendable {
    public struct LaunchError: LocalizedError {
        let code: Int32
        public var errorDescription: String? { "The command could not be started: \(String(cString: strerror(code)))." }
    }

    public let pid: Int32
    /// How long `stop` waits before it stops asking.
    public static let grace: TimeInterval = 3

    private let master: Int32
    /// Kept open until the end: macOS drops unread output once the last writer is gone.
    private let slave: Int32
    private let queue = DispatchQueue(label: "dev.localhostcontrolcenter.run", qos: .userInitiated)
    private let reader: DispatchSourceRead
    private let onOutput: (Data) -> Void
    private let lock = NSLock()
    private var ended = false

    /// `onOutput` and `onEnd` are called on a background queue, the output first and all
    /// of it. `onEnd` gets the exit code, or 128 plus the signal that ended it.
    public init(
        executable: String, arguments: [String], environment: [String: String], folder: String,
        onOutput: @escaping (Data) -> Void, onEnd: @escaping (Int32) -> Void
    ) throws {
        var master: Int32 = -1, slave: Int32 = -1
        var size = winsize(ws_row: 40, ws_col: 80, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &size) == 0 else { throw LaunchError(code: errno) }
        var mode = termios()
        tcgetattr(slave, &mode)
        mode.c_oflag &= ~tcflag_t(OPOST)
        mode.c_lflag &= ~tcflag_t(ECHO)
        tcsetattr(slave, TCSANOW, &mode)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        // CLOEXEC_DEFAULT: none of the app's own files and sockets reach the command.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, slave, 1)
        posix_spawn_file_actions_adddup2(&actions, slave, 2)
        posix_spawn_file_actions_addchdir_np(&actions, folder)

        var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, executable, &actions, &attributes, &argv, &envp)
        guard code == 0 else {
            close(master)
            close(slave)
            throw LaunchError(code: code)
        }
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(slave, F_SETFD, FD_CLOEXEC)
        self.pid = pid
        self.master = master
        self.slave = slave
        self.onOutput = onOutput
        reader = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        reader.setEventHandler { [weak self] in self?.drain() }
        reader.setCancelHandler {
            close(master)
            close(slave)
        }
        reader.resume()
        Thread.detachNewThread { [self] in
            // Waits without collecting the process first, so its pid stays its own until
            // `ended` says that no signal may be sent to it any more.
            var info = siginfo_t()
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1 && errno == EINTR {}
            lock.lock()
            ended = true
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
            lock.unlock()
            let signal = status & 0x7f
            let exit = signal == 0 ? (status >> 8) & 0xff : 128 + signal
            queue.async { [self] in
                drain()
                reader.cancel()
                onEnd(exit)
            }
        }
    }

    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 32_768)
        // A command that never stops printing must not keep the queue from its end.
        for _ in 0..<64 {
            let count = read(master, &buffer, buffer.count)
            guard count > 0 else { return }
            onOutput(Data(buffer[0..<count]))
        }
    }

    /// Asks the command and everything in its session's group to end (SIGTERM), and ends
    /// what is left 3 seconds later (SIGKILL).
    public func stop() {
        signal(SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + CommandRun.grace) { [self] in signal(SIGKILL) }
    }

    /// At once, for when the app quits.
    public func kill() { signal(SIGKILL) }

    private func signal(_ signal: Int32) {
        lock.lock()
        defer { lock.unlock() }
        if !ended { _ = killpg(pid, signal) }
    }
}

/// Plain text from what a program prints to a terminal: colors and cursor codes are
/// dropped, and a line rewritten in place (a progress bar) is kept as it was last.
public struct TerminalText: Equatable, Sendable {
    public static let maxLines = 400
    static let maxLineLength = 2_000

    /// Finished lines, oldest first.
    public private(set) var lines: [String] = []
    /// Lines dropped from the start.
    public private(set) var dropped = 0
    private var current: [UInt8] = []
    /// A carriage return was seen: the next text starts the line over.
    private var rewinds = false
    private var state = State.text

    private enum State { case text, escape, csi, string, stringEscape, skipOne }

    public init() {}

    public var isEmpty: Bool { lines.isEmpty && current.isEmpty }

    /// Everything kept, with the unfinished last line.
    public var text: String {
        let last = String(decoding: current, as: UTF8.self)
        return (current.isEmpty ? lines : lines + [last]).joined(separator: "\n")
    }

    /// The last `count` lines, for while it grows: laying out all of it again and again
    /// would keep the main thread busy.
    public func tail(_ count: Int) -> TerminalText {
        guard lines.count > count else { return self }
        var tail = self
        tail.lines = Array(lines.suffix(count))
        tail.dropped += lines.count - count
        return tail
    }

    public mutating func append(_ data: Data) {
        for byte in data { take(byte) }
    }

    private mutating func take(_ byte: UInt8) {
        switch state {
        case .text: takeText(byte)
        case .escape:
            switch byte {
            case 0x5B: state = .csi
            case 0x5D, 0x50, 0x58, 0x5E, 0x5F: state = .string
            case 0x20, 0x23, 0x25, 0x28...0x2F: state = .skipOne
            default: state = .text
            }
        case .csi:
            // Parameters, then one final byte.
            if (0x40...0x7E).contains(byte) { state = .text }
        case .string:
            if byte == 0x07 { state = .text } else if byte == 0x1B { state = .stringEscape }
        case .stringEscape: state = byte == 0x5C ? .text : .string
        case .skipOne: state = .text
        }
    }

    private mutating func takeText(_ byte: UInt8) {
        switch byte {
        case 0x1B: state = .escape
        case 0x0A: endLine()
        case 0x0D: rewinds = true
        case 0x08:
            // One character, however many bytes it has.
            while let last = current.popLast(), last & 0xC0 == 0x80 {}
        case 0x09: add([0x20, 0x20])
        case 0x00..<0x20, 0x7F: break
        default: add([byte])
        }
    }

    private mutating func add(_ bytes: [UInt8]) {
        if rewinds {
            current = []
            rewinds = false
        }
        if current.count < TerminalText.maxLineLength { current += bytes }
    }

    private mutating func endLine() {
        lines.append(String(decoding: current, as: UTF8.self))
        current = []
        rewinds = false
        if lines.count > TerminalText.maxLines {
            let extra = lines.count - TerminalText.maxLines
            lines.removeFirst(extra)
            dropped += extra
        }
    }
}
