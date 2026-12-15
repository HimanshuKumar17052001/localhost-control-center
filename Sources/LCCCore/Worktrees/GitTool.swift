import Foundation

public enum GitError: Error, Equatable, LocalizedError {
    case notFound
    case timedOut
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notFound: return "Git was not found. Install the Command Line Tools or Homebrew's git."
        case .timedOut: return "Git took too long and was stopped."
        case .failed(let message): return message
        }
    }
}

/// Runs git, quietly and without getting in the way of the user's own git commands.
///
/// - `GIT_OPTIONAL_LOCKS=0`: a status check never takes `index.lock`, so it cannot make
///   a commit that runs at the same moment fail.
/// - `core.fsmonitor=false`: reading a repository starts no program its config names.
/// - A fixed environment: nothing of the shell that may have started the app (GIT_DIR and
///   the like) changes which repository is read. PATH has Homebrew's folders, which git
///   needs for Git LFS.
public struct GitTool: Sendable {
    public var path: String
    private let environment: [String: String]

    /// The real programs only. `/usr/bin/git` is a stand-in that opens the "install the
    /// developer tools" dialog on a Mac without them, so it is never run.
    static let candidates = [
        "/opt/homebrew/bin/git",
        "/usr/local/bin/git",
        "/opt/local/bin/git",
        "/Library/Developer/CommandLineTools/usr/bin/git",
        "/var/db/xcode_select_link/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
    ]

    public init(path: String, inherited: [String: String] = ProcessInfo.processInfo.environment) {
        self.path = path
        var environment = [
            "HOME": NSHomeDirectory(),
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/opt/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LC_ALL": "C",
            "GIT_OPTIONAL_LOCKS": "0",
            "GIT_TERMINAL_PROMPT": "0",
        ]
        for key in ["USER", "LOGNAME", "TMPDIR", "XDG_CONFIG_HOME", "SSH_AUTH_SOCK"] {
            if let value = inherited[key] { environment[key] = value }
        }
        self.environment = environment
    }

    public static func find(isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> GitTool? {
        candidates.first(where: isExecutable).map { GitTool(path: $0) }
    }

    /// Runs git in `folder` and returns what it prints. Blocking: call it off the main
    /// thread. `mayFetch` lets a partial clone download the files a checkout needs; a
    /// read never uses the network.
    @discardableResult
    public func run(_ arguments: [String], in folder: String, timeout: TimeInterval = 5, mayFetch: Bool = false, extra: [String: String] = [:]) throws -> String {
        var environment = environment.merging(extra) { $1 }
        if !mayFetch { environment["GIT_NO_LAZY_FETCH"] = "1" }
        let output: ProcessRunner.Output
        do {
            output = try ProcessRunner.run(
                executable: path,
                arguments: ["-C", folder, "-c", "core.fsmonitor=false", "-c", "core.quotePath=false"] + arguments,
                environment: environment, timeout: timeout
            )
        } catch ProcessRunner.Failure.timedOut {
            throw GitError.timedOut
        } catch {
            throw GitError.failed("Could not run git: \(error.localizedDescription)")
        }
        guard output.status == 0 else {
            throw GitError.failed(GitTool.message(output.stderr) ?? "Git stopped with status \(output.status).")
        }
        return output.stdout
    }

    /// Git's own words for what went wrong, without "fatal:" and its hints.
    static func message(_ stderr: String) -> String? {
        let lines = stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let line = lines.first { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") } ?? lines.last { !$0.hasPrefix("hint:") && !$0.isEmpty }
        guard var text = line else { return nil }
        for prefix in ["fatal:", "error:"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        guard let first = text.first else { return nil }
        text = Formatting.truncateMiddle(first.uppercased() + text.dropFirst(), maxLength: 240)
        return text.hasSuffix(".") ? text : text + "."
    }
}
