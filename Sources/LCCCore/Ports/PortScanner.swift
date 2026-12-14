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

/// Lists TCP listeners on this machine with lsof and enriches them with
/// full command lines from ps.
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
        try scan(arguments: PortScanner.lsofArguments)
    }

    /// Blocking scan of a few ports only (about 35 ms instead of a full scan).
    public func scan(ports: [UInt16]) throws -> [ListeningPort] {
        guard !ports.isEmpty else { return [] }
        return try scan(arguments: PortScanner.lsofArguments(ports: ports))
    }

    /// `-iTCP:3000,5173` selects only those ports.
    public static func lsofArguments(ports: [UInt16]) -> [String] {
        let list = Array(Set(ports)).sorted().map(String.init).joined(separator: ",")
        return ["-nP", "-iTCP:\(list)", "-sTCP:LISTEN", "+c", "0", "-FpcLn"]
    }

    private func scan(arguments: [String]) throws -> [ListeningPort] {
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

        var ports = try Self.listeners(from: result)
        guard !ports.isEmpty else { return [] }

        let commandLines = fetchCommandLines(pids: Set(ports.map(\.pid)))
        for index in ports.indices {
            ports[index].commandLine = commandLines[ports[index].pid]
        }
        return ports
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

    /// One ps call for all pids. Failures leave command lines empty.
    private func fetchCommandLines(pids: Set<Int32>) -> [Int32: String] {
        let list = pids.filter { $0 > 0 }.sorted().map(String.init).joined(separator: ",")
        guard !list.isEmpty else { return [:] }
        // ps exits 1 if some pid has exited in the meantime but still prints the rest.
        guard let output = try? ProcessRunner.run(
            executable: PortScanner.psPath,
            arguments: ["-o", "pid=,command=", "-p", list],
            timeout: timeout
        ) else { return [:] }
        return PortScanner.parsePsCommandLines(output.stdout)
    }

    /// Parses `ps -o pid=,command=` output: each line is a right-aligned pid,
    /// whitespace, then the full command line.
    public static func parsePsCommandLines(_ output: String) -> [Int32: String] {
        var result: [Int32: String] = [:]
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.drop(while: { $0 == " " || $0 == "\t" })
            guard let separator = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            guard let pid = Int32(line[..<separator]) else { continue }
            let command = line[separator...].trimmingCharacters(in: .whitespaces)
            guard !command.isEmpty else { continue }
            result[pid] = command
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
