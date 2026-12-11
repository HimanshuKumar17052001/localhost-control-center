import Foundation
import XCTest
@testable import LCCCore

enum TestSupport {
    /// Repository root, derived from this file's location (Tests/LCCCoreTests/TestSupport.swift).
    static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static var hookScriptPath: String {
        repositoryRoot.appendingPathComponent("shell/lcc.zsh").path
    }

    /// A fresh directory whose socket paths stay well under the 104 byte sun_path limit.
    static func makeShortTempDirectory() throws -> String {
        let candidates = [NSTemporaryDirectory(), "/tmp/"]
        for base in candidates {
            let directory = (base as NSString).appendingPathComponent("lcc-\(UUID().uuidString.prefix(8))")
            guard directory.utf8.count + 16 < UnixSocket.maxPathBytes else { continue }
            if (try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)) != nil {
                return directory
            }
        }
        throw XCTSkip("No writable temporary directory with a short enough path for a Unix socket")
    }

    /// Runs `script` with `zsh -f -c`. Positional parameters $1... are `arguments`.
    /// LCC_* variables from the developer's environment are removed first.
    static func runZsh(
        _ script: String,
        arguments: [String] = [],
        environment extra: [String: String] = [:]
    ) throws -> (status: Int32, stdout: String, stderr: String) {
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("LCC_") }
        for (key, value) in extra {
            environment[key] = value
        }
        let output = try ProcessRunner.run(
            executable: "/bin/zsh",
            arguments: ["-f", "-c", script, "zsh"] + arguments,
            environment: environment,
            timeout: 10
        )
        return (output.status, output.stdout, output.stderr)
    }

    /// Starts the server, converting sandbox socket restrictions into a skip.
    static func startOrSkip(_ server: EventSocketServer) throws {
        do {
            try server.start()
        } catch EventSocketServerError.bindFailed(let code) where code == EPERM || code == EACCES {
            throw XCTSkip("Unix socket bind is blocked in this environment (errno \(code): \(String(cString: strerror(code)))). This happens inside the agent OS sandbox.")
        } catch EventSocketServerError.socketFailed(let code) where code == EPERM || code == EACCES {
            throw XCTSkip("Creating Unix sockets is blocked in this environment (errno \(code)).")
        }
    }
}
