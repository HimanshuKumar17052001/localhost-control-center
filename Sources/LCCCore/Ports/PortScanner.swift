import Foundation

public enum PortScanError: Error, Equatable, LocalizedError {
    case launchFailed(String)
    case timedOut(TimeInterval)
    case failed(status: Int32, message: String)

    public var errorDescription: String? {
        switch self {
        case .launchFailed(let reason):
            return "Could not run lsof: \(reason)"
        case .timedOut(let seconds):
            return "lsof did not finish within \(Int(seconds))s"
        case .failed(let status, let message):
            let detail = message.isEmpty ? "" : ": \(message)"
            return "lsof exited with status \(status)\(detail)"
        }
    }
}

/// Lists TCP listeners on this machine with lsof, adds the ones of other users (a server
/// started with sudo) from netstat, and gets full command lines from ps.
public struct PortScanner: Sendable {
    public static let lsofPath = "/usr/sbin/lsof"
    public static let psPath = "/bin/ps"
    /// `+c 0` asks lsof for the full command name instead of the first 9 characters.
    public static let lsofArguments = ["-nP", "-iTCP", "-sTCP:LISTEN", "+c", "0", "-FpcLn"]

    public var timeout: TimeInterval

    public init(timeout: TimeInterval = 3) {
        self.timeout = timeout
    }

    /// Blocking scan. Call from a background thread.
    public func scan() throws -> [ListeningPort] {
        try scan(arguments: PortScanner.lsofArguments, only: nil)
    }

    /// Blocking scan of a few ports only (about 35 ms instead of a full scan).
    public func scan(ports: [UInt16]) throws -> [ListeningPort] {
        guard !ports.isEmpty else { return [] }
        return try scan(arguments: PortScanner.lsofArguments(ports: ports), only: Set(ports))
    }

    /// `-iTCP:3000,5173` selects only those ports.
    public static func lsofArguments(ports: [UInt16]) -> [String] {
        let list = Array(Set(ports)).sorted().map(String.init).joined(separator: ",")
        return ["-nP", "-iTCP:\(list)", "-sTCP:LISTEN", "+c", "0", "-FpcLn"]
    }

    private func scan(arguments: [String], only wanted: Set<UInt16>?) throws -> [ListeningPort] {
        let result: ProcessRunner.Output
        do {
            result = try ProcessRunner.run(
                executable: PortScanner.lsofPath,
                arguments: arguments,
                timeout: timeout
            )
        } catch ProcessRunner.Failure.timedOut {
            throw PortScanError.timedOut(timeout)
        } catch {
            throw PortScanError.launchFailed(error.localizedDescription)
        }

        let own = try Self.listeners(from: result)
        // Without netstat's answer the list is the current user's, as lsof gave it.
        let all = (try? ProcessRunner.run(executable: NetstatParser.path, arguments: NetstatParser.arguments, timeout: timeout))
            .map { NetstatParser.parse($0.stdout) } ?? []
        let others = all.filter { wanted?.contains($0.port) ?? true }
        let processes = fetchProcesses(pids: Set(own.map(\.pid)).union(others.map(\.pid)))
        return Self.merge(own: own, all: others, processes: processes)
    }

    /// lsof's listeners with their command lines, then netstat's that belong to another
    /// user. One of the current user's that only netstat saw has just opened or closed:
    /// the next scan tells.
    static func merge(
        own: [ListeningPort], all: [NetstatParser.Listener], processes: [Int32: ProcessLine], uid: uid_t = getuid()
    ) -> [ListeningPort] {
        var ports = own
        for index in ports.indices {
            ports[index].commandLine = processes[ports[index].pid]?.command
        }
        let known = Set(own.map(\.pid))
        var added: [String: ListeningPort] = [:]
        for listener in all where !known.contains(listener.pid) {
            guard let process = processes[listener.pid], process.uid != uid else { continue }
            var port = ListeningPort(pid: listener.pid, processName: "pid \(listener.pid)", user: process.user, port: listener.port,
                                     addresses: [], commandLine: process.command, isOtherUsers: true)
            port.processName = port.displayName
            port.addresses = (added[port.id]?.addresses ?? []) + [listener.address]
            added[port.id] = port
        }
        guard !added.isEmpty else { return ports }
        return (ports + added.values).sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    static func listeners(from result: ProcessRunner.Output) throws -> [ListeningPort] {
        let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let ports = LsofParser.parse(result.stdout)
        // lsof exits 1 for a clean no-match as well as for errors. Keep partial
        // listeners, but a diagnostic with no rows cannot establish a free port.
        guard result.status == 0 || (result.status == 1 && (!ports.isEmpty || message.isEmpty)) else {
            throw PortScanError.failed(status: result.status, message: message)
        }
        return ports
    }

    /// Runs `scan()` off the calling actor.
    public func scanAsync() async throws -> [ListeningPort] {
        let scanner = self
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try scanner.scan() })
            }
        }
    }

    /// A process's user and its full command line.
    struct ProcessLine: Equatable {
        var uid: uid_t
        var user: String
        var command: String
    }

    /// One ps call for all pids. Failures leave command lines empty.
    private func fetchProcesses(pids: Set<Int32>) -> [Int32: ProcessLine] {
        let list = pids.filter { $0 > 0 }.sorted().map(String.init).joined(separator: ",")
        guard !list.isEmpty else { return [:] }
        // ps exits 1 if some pid has exited in the meantime but still prints the rest.
        guard let output = try? ProcessRunner.run(
            executable: PortScanner.psPath,
            arguments: ["-o", "pid=,uid=,user=,command=", "-p", list],
            timeout: timeout
        ) else { return [:] }
        return PortScanner.parseProcesses(output.stdout)
    }

    /// Parses `ps -o pid=,uid=,user=,command=` output: the pid, the user's id and name, then the
    /// full command line.
    static func parseProcesses(_ output: String) -> [Int32: ProcessLine] {
        var result: [Int32: ProcessLine] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(maxSplits: 3, omittingEmptySubsequences: true) { $0 == " " || $0 == "\t" }
            guard parts.count == 4, let pid = Int32(parts[0]), let uid = uid_t(parts[1]) else { continue }
            let command = parts[3].trimmingCharacters(in: .whitespaces)
            guard !command.isEmpty else { continue }
            result[pid] = ProcessLine(uid: uid, user: String(parts[2]), command: command)
        }
        return result
    }
}

/// Runs an executable by absolute path without a shell and captures its output.
struct ProcessRunner {
    struct Output {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    enum Failure: Error {
        case timedOut
    }

    static func run(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval
    ) throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        process.standardInput = FileHandle.nullDevice

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }

        try process.run()

        // Drain both pipes concurrently so a full pipe buffer cannot stall the child.
        let readers = DispatchGroup()
        var stdoutData = Data()
        var stderrData = Data()
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            readers.leave()
        }

        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 1)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            _ = readers.wait(timeout: .now() + 1)
            throw Failure.timedOut
        }

        // A grandchild holding the pipe open would keep the readers busy.
        guard readers.wait(timeout: .now() + 2) == .success else {
            throw Failure.timedOut
        }
        return Output(
            status: process.terminationStatus,
            stdout: String(decoding: stdoutData, as: UTF8.self),
            stderr: String(decoding: stderrData, as: UTF8.self)
        )
    }
}
