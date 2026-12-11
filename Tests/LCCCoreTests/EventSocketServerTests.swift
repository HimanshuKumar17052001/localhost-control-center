import Darwin
import XCTest
@testable import LCCCore

final class EventSocketServerTests: XCTestCase {
    private var directory: String!

    override func setUpWithError() throws {
        directory = try TestSupport.makeShortTempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(atPath: directory)
        }
    }

    @discardableResult
    private func write(_ text: String, to path: String) throws -> Int {
        let fd = try UnixSocket.connect(path: path, timeout: 2)
        defer { close(fd) }
        let bytes = Array(text.utf8)
        return bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    }

    // MARK: - Connection handling over a socketpair (needs no bound path, so it runs in sandboxes too)

    private func socketPair() throws -> (client: Int32, server: Int32) {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            throw XCTSkip("socketpair() is blocked in this environment (errno \(errno))")
        }
        // Writing after the server side closes must fail with EPIPE, not kill the test runner.
        UnixSocket.setNoSigPipe(fd: fds[0])
        UnixSocket.setNoSigPipe(fd: fds[1])
        return (fds[0], fds[1])
    }

    private func eventLine(_ command: String, exitCode: Int = 0) throws -> String {
        let event = CommandEvent(command: command, exitCode: exitCode, durationSeconds: 11, finishedAt: Date(timeIntervalSince1970: 1_733_900_000))
        return String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
    }

    private func send(_ payload: String, through fd: Int32) {
        let bytes = Array(payload.utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + offset, $0.count - offset) }
            guard written > 0 else { break }
            offset += written
        }
        Darwin.close(fd)
    }

    func testConnectionFramingAcrossReadBoundaries() throws {
        let pair = try socketPair()
        var received: [CommandEvent] = []
        let commands = (0..<10).map { "job \($0) " + String(repeating: "x", count: 600) } + ["last \"quoted\"\nline"]
        let done = expectation(description: "all events")
        done.expectedFulfillmentCount = commands.count
        let server = EventSocketServer(socketPath: directory + "/unused.sock") { event in
            XCTAssertTrue(Thread.isMainThread, "handler runs on the main queue")
            received.append(event)
            done.fulfill()
        }

        var lines = try commands.dropLast().map { try eventLine($0) }
        lines.insert("garbage that is not json", at: 3)
        lines.insert("", at: 5)
        // The last event has no trailing newline and is delivered at EOF.
        let payload = lines.joined(separator: "\n") + "\n" + (try eventLine(commands.last!, exitCode: 1))
        XCTAssertGreaterThan(payload.utf8.count, 4096, "payload spans several reads")

        DispatchQueue.global().async { server.serveConnection(fd: pair.server) }
        DispatchQueue.global().async { self.send(payload, through: pair.client) }

        wait(for: [done], timeout: 3)
        XCTAssertEqual(received.map(\.command), commands)
        XCTAssertEqual(received.last?.exitCode, 1)
    }

    func testConnectionOverByteCapIsDropped() throws {
        let pair = try socketPair()
        let delivered = expectation(description: "no event")
        delivered.isInverted = true
        let server = EventSocketServer(socketPath: directory + "/unused.sock", maxBytesPerConnection: 1024) { _ in
            delivered.fulfill()
        }
        let payload = try eventLine(String(repeating: "a", count: 2000)) + "\n"
        DispatchQueue.global().async { server.serveConnection(fd: pair.server) }
        DispatchQueue.global().async { self.send(payload, through: pair.client) }
        wait(for: [delivered], timeout: 0.5)
    }

    func testSingleLineOverDecoderLimitIsDropped() throws {
        let pair = try socketPair()
        var received: [String] = []
        let delivered = expectation(description: "only the small event")
        let server = EventSocketServer(socketPath: directory + "/unused.sock", maxBytesPerConnection: 1024 * 1024) { event in
            received.append(event.command)
            delivered.fulfill()
        }
        // A 70 KiB line followed by a valid one: the connection is closed at the oversize line.
        let payload = try eventLine("small") + "\n" + String(repeating: "z", count: 70 * 1024) + "\n" + (try eventLine("after")) + "\n"
        DispatchQueue.global().async { server.serveConnection(fd: pair.server) }
        DispatchQueue.global().async { self.send(payload, through: pair.client) }
        wait(for: [delivered], timeout: 3)
        let settle = expectation(description: "settle")
        settle.isInverted = true
        wait(for: [settle], timeout: 0.3)
        XCTAssertEqual(received, ["small"])
    }

    // MARK: - Bound socket tests (skipped where the OS sandbox forbids bind)

    func testPathTooLongIsReported() {
        let path = "/tmp/" + String(repeating: "p", count: 120) + "/events.sock"
        let server = EventSocketServer(socketPath: path) { _ in }
        XCTAssertThrowsError(try server.start()) {
            XCTAssertEqual($0 as? EventSocketServerError, .pathTooLong(path: path, maxBytes: 103))
        }
        XCTAssertFalse(server.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/tmp/" + String(repeating: "p", count: 120)))
    }

    func testRefusesToReplaceRegularFile() throws {
        let path = directory + "/e.sock"
        try Data("keep me".utf8).write(to: URL(fileURLWithPath: path))
        let server = EventSocketServer(socketPath: path) { _ in }
        XCTAssertThrowsError(try server.start()) {
            XCTAssertEqual($0 as? EventSocketServerError, .pathOccupied(path))
        }
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "keep me")
    }

    func testReceivesNewlineDelimitedEvents() throws {
        let path = directory + "/nested/e.sock"
        var received: [CommandEvent] = []
        let expectation = expectation(description: "two events")
        expectation.expectedFulfillmentCount = 2
        let server = EventSocketServer(socketPath: path) { event in
            XCTAssertTrue(Thread.isMainThread)
            received.append(event)
            expectation.fulfill()
        }
        try TestSupport.startOrSkip(server)
        defer { server.stop() }
        XCTAssertTrue(server.isRunning)

        // Socket is private to the user, inside a 0700 directory created by the server.
        let socketAttributes = try FileManager.default.attributesOfItem(atPath: path)
        XCTAssertEqual((socketAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(socketAttributes[.type] as? FileAttributeType, .typeSocket)
        let directoryAttributes = try FileManager.default.attributesOfItem(atPath: directory + "/nested")
        XCTAssertEqual((directoryAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)

        let first = #"{"type":"command_finished","command":"npm test","exit_code":0,"duration":12,"finished_at":1733900000}"#
        let garbage = "this is not json"
        let unknown = #"{"type":"other","command":"x","exit_code":0,"duration":1,"finished_at":1}"#
        // Last line has no trailing newline; it is delivered at EOF.
        let second = #"{"type":"command_finished","command":"make","exit_code":2,"duration":30,"finished_at":1733900001}"#
        let payload = [first, garbage, unknown].joined(separator: "\n") + "\n" + second
        XCTAssertEqual(try write(payload, to: path), payload.utf8.count)

        wait(for: [expectation], timeout: 3)
        XCTAssertEqual(received.map(\.command), ["npm test", "make"])
        XCTAssertEqual(received.map(\.exitCode), [0, 2])

        server.stop()
        XCTAssertFalse(server.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path), "stop() removes the socket file")
        server.stop() // idempotent
    }

    func testOversizedConnectionIsDropped() throws {
        let path = directory + "/e.sock"
        let delivered = expectation(description: "no event")
        delivered.isInverted = true
        let server = EventSocketServer(socketPath: path, maxBytesPerConnection: 1024) { _ in delivered.fulfill() }
        try TestSupport.startOrSkip(server)
        defer { server.stop() }

        let padded = #"{"type":"command_finished","command":""# + String(repeating: "a", count: 2000) + #"","exit_code":0,"duration":1,"finished_at":1}"# + "\n"
        _ = try? write(padded, to: path)
        wait(for: [delivered], timeout: 0.5)
    }

    func testSecondServerOnSamePathIsRejectedAndStaleSocketIsReplaced() throws {
        let path = directory + "/e.sock"
        let first = EventSocketServer(socketPath: path) { _ in }
        try TestSupport.startOrSkip(first)

        let second = EventSocketServer(socketPath: path) { _ in }
        XCTAssertThrowsError(try second.start()) {
            XCTAssertEqual($0 as? EventSocketServerError, .alreadyInUse(path))
        }
        first.stop()

        // Leave a stale socket file behind, as a crashed app would.
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        var address = try XCTUnwrap(UnixSocket.makeAddress(path: path))
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        Darwin.close(fd)
        XCTAssertEqual(bound, 0)
        XCTAssertTrue(DockerSocketLocator.isUnixSocket(path))

        let third = EventSocketServer(socketPath: path) { _ in }
        XCTAssertNoThrow(try third.start())
        XCTAssertTrue(third.isRunning)
        third.stop()
    }

    /// Full path: zsh hook -> zsocket -> EventSocketServer -> CommandEventDecoder -> handler.
    func testZshHookDeliversFinishedCommandEndToEnd() throws {
        let path = directory + "/e.sock"
        var received: [CommandEvent] = []
        let arrived = expectation(description: "event from zsh")
        let server = EventSocketServer(socketPath: path) { event in
            received.append(event)
            arrived.fulfill()
        }
        try TestSupport.startOrSkip(server)
        defer { server.stop() }

        let command = "echo \"quoted\" and\\nnewline\nsecond line ✓"
        let script = #"""
        source "$1"
        _lcc_preexec "vim notes.txt"; true; _lcc_precmd; print -r -- "ignored=$?"
        LCC_MIN_SECONDS=1000
        _lcc_preexec "make slow"; true; _lcc_precmd; print -r -- "short=$?"
        LCC_MIN_SECONDS=0
        _lcc_preexec "$2"
        false
        _lcc_precmd
        print -r -- "rc=$?"
        """#
        let result = try TestSupport.runZsh(
            script,
            arguments: [TestSupport.hookScriptPath, command],
            environment: ["LCC_FORCE": "1", "LCC_SOCKET": path, "LCC_MIN_SECONDS": "0"]
        )
        XCTAssertEqual(result.stdout, "ignored=0\nshort=0\nrc=1\n", result.stderr)
        XCTAssertEqual(result.stderr, "")

        wait(for: [arrived], timeout: 3)
        XCTAssertEqual(received.count, 1)
        let event = try XCTUnwrap(received.first)
        XCTAssertEqual(event.command, command)
        XCTAssertEqual(event.exitCode, 1)
        XCTAssertGreaterThanOrEqual(event.durationSeconds, 0)
        XCTAssertNotNil(event.cwd)
        XCTAssertNotNil(event.shellPID)

        // Nothing else (the ignored or short commands) arrives later; a second
        // delivery would also over-fulfill `arrived` and fail the test.
        let settle = expectation(description: "settle")
        settle.isInverted = true
        wait(for: [settle], timeout: 0.3)
        XCTAssertEqual(received.count, 1)
    }
}
