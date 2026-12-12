import Foundation

/// Why a container last stopped, from `GET /containers/{id}/json`: Docker's own
/// out-of-memory flag, the exit code and the number of restarts its restart policy made.
public struct ContainerExit: Hashable, Sendable {
    public var oomKilled: Bool
    public var exitCode: Int?
    public var restartCount: Int?

    public init(oomKilled: Bool = false, exitCode: Int? = nil, restartCount: Int? = nil) {
        self.oomKilled = oomKilled
        self.exitCode = exitCode
        self.restartCount = restartCount
    }

    /// "Out of memory (reported by Docker)", "Exit 1: the app crashed", ...
    public var summary: String? { ExitReason.summary(exitCode: exitCode, oomKilled: oomKilled) }
}

/// The parts of the inspect response that say why a container stopped.
struct ContainerInspectResponse: Decodable {
    struct State: Decodable {
        var oomKilled: Bool?
        var exitCode: Int?

        enum CodingKeys: String, CodingKey {
            case oomKilled = "OOMKilled"
            case exitCode = "ExitCode"
        }
    }

    var state: State?
    var restartCount: Int?

    enum CodingKeys: String, CodingKey {
        case state = "State"
        case restartCount = "RestartCount"
    }

    var exit: ContainerExit {
        ContainerExit(oomKilled: state?.oomKilled ?? false, exitCode: state?.exitCode, restartCount: restartCount)
    }
}

/// Exit codes in plain words. The out-of-memory text only appears when Docker itself
/// says so: 137 alone means "killed", which is also what a stop timeout looks like.
public enum ExitReason {
    /// A line for a toast or a row.
    public static func summary(exitCode: Int?, oomKilled: Bool) -> String? {
        if oomKilled { return "Out of memory (reported by Docker)" }
        guard let exitCode else { return nil }
        switch exitCode {
        case 0: return "Exit 0: it finished"
        case 1: return "Exit 1: the app crashed"
        default:
            if let meaning = known[exitCode] { return "\(exitCode): \(meaning)" }
            return "Exited with code \(exitCode)"
        }
    }

    /// "Last exit 137: stopped by a kill signal", for a container that keeps restarting.
    public static func lastExit(exitCode: Int?, oomKilled: Bool) -> String? {
        guard let exitCode else { return oomKilled ? "Last exit: out of memory (reported by Docker)" : nil }
        if oomKilled { return "Last exit \(exitCode): out of memory (reported by Docker)" }
        let meaning: String?
        switch exitCode {
        case 0: meaning = "it finished"
        case 1: meaning = "the app crashed"
        default: meaning = known[exitCode]
        }
        return meaning.map { "Last exit \(exitCode): \($0)" } ?? "Last exit \(exitCode)"
    }

    /// 128 + signal number, for the signals a container usually dies of.
    static let known: [Int: String] = [
        137: "stopped by a kill signal",
        143: "asked to stop",
        139: "crashed (segmentation fault)",
        134: "crashed (aborted)",
        130: "interrupted"
    ]
}
