import Foundation
import LCCCore

/// What an update takes along, so the new version goes on where the old one stopped. These
/// lists are otherwise only kept in memory: the file lies in the update's own folder, is
/// readable by the user only, and is deleted as soon as it is read.
struct Handover: Codable {
    var commands: [Command] = []
    /// The newest shell's AWS_PROFILE and KUBECONFIG.
    var env: ShellEnvEvent?
    var agents: [AgentSession] = []
    /// The run box's folder.
    var folder: String?
    var opensAtLogin = false

    struct Command: Codable {
        var event: CommandEvent
        /// Not part of the event's own form, which is the hook's.
        var stoppedByApp: Bool
    }

    private static let name = "handover.json"

    /// Beside the new version, where the old one waits until the new one runs.
    func write(beside app: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        FileManager.default.createFile(atPath: app.deletingLastPathComponent().appendingPathComponent(Handover.name).path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    /// Nil also when another version wrote it in another form: then the lists start empty.
    static func take(from folder: URL) -> Handover? {
        let file = folder.appendingPathComponent(name)
        defer { try? FileManager.default.removeItem(at: file) }
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Handover.self, from: $0) }
    }
}
