import Combine
import Foundation
import LCCCore

/// History is held in memory. Copy and Re-run use the original command.
struct CommandRecord: Identifiable, Hashable {
    let event: CommandEvent
    let display: String
    let requiresTerminalReview: Bool

    var id: UUID { event.id }

    init(event: CommandEvent) {
        self.event = event
        self.display = Redactor.redact(event.command)
        self.requiresTerminalReview = event.prodContext != nil || event.clusterChange
            || ShellCommand.containsClusterChange(event.command)
    }
}

/// Command events and shell environment reports received from the zsh hook
/// over the event socket.
@MainActor
final class CommandsStore: ObservableObject {
    static let maxEvents = 25

    /// Newest first.
    @Published private(set) var records: [CommandRecord] = []
    @Published private(set) var isListening = false
    /// Why the event socket could not be opened, shown in the Commands section.
    @Published private(set) var serverError: String?
    /// The newest shell's AWS_PROFILE and KUBECONFIG.
    @Published private(set) var latestEnv: ShellEnvEvent?
    @Published var actionMessage: String?

    /// True once any command has ever arrived: the hook is set up, so the setup
    /// text stays hidden (it moves behind the info button).
    @Published private(set) var hookWorks = UserDefaults.standard.bool(forKey: CommandsStore.hookWorksKey)
    nonisolated static let hookWorksKey = "hookHasReported"

    /// Called for every received event (the app forwards it to AlertCenter).
    var onEvent: ((CommandEvent) -> Void)?

    let socketPath: String
    private var server: EventSocketServer?

    init(socketPath: String = AppPaths.eventSocketPath) {
        self.socketPath = socketPath
    }

    /// Starts the socket server. Failures (another instance, sandbox, path issues)
    /// leave the app running and are reported in `serverError`.
    func start() {
        guard server == nil else { return }
        let server = EventSocketServer(
            socketPath: socketPath,
            handlerQueue: .main,
            envHandler: { [weak self] env in
                MainActor.assumeIsolated { self?.receive(env) }
            },
            handler: { [weak self] event in
                MainActor.assumeIsolated { self?.receive(event) }
            }
        )
        do {
            try server.start()
            self.server = server
            isListening = true
            serverError = nil
        } catch {
            isListening = false
            serverError = CommandsStore.describe(error)
        }
    }

    func stop() {
        server?.stop()
        server = nil
        isListening = false
    }

    func clear() {
        records.removeAll()
    }

    func rerun(_ record: CommandRecord) {
        guard !record.requiresTerminalReview else {
            actionMessage = "Copy this command and check the cluster in your terminal before running it."
            return
        }
        do {
            try TerminalLauncher.run(record.event.command, in: record.event.cwd)
        } catch {
            actionMessage = "Could not re-run: \(error.localizedDescription)"
        }
    }

    /// Lists a command. A quick failure (sent only because it may be a port clash) is
    /// listed by the app once the clash is confirmed, like any reported command.
    func record(_ event: CommandEvent) {
        guard !records.contains(where: { $0.id == event.id }) else { return }
        records.insert(CommandRecord(event: event), at: 0)
        if records.count > CommandsStore.maxEvents {
            records.removeLast(records.count - CommandsStore.maxEvents)
        }
    }

    private func receive(_ event: CommandEvent) {
        if !hookWorks {
            hookWorks = true
            UserDefaults.standard.set(true, forKey: CommandsStore.hookWorksKey)
        }
        // A quick production change the user confirmed is listed (its row is the
        // record of it); a quick failure is listed only once it is a port clash.
        if !event.quick || event.prodContext != nil { record(event) }
        onEvent?(event)
    }

    private func receive(_ env: ShellEnvEvent) {
        if env != latestEnv { latestEnv = env }
    }

    nonisolated static func describe(_ error: Error) -> String {
        switch error {
        case EventSocketServerError.alreadyInUse:
            return "Another Localhost Control Center is already listening for shell events."
        case EventSocketServerError.bindFailed(let code) where code == EPERM || code == EACCES:
            return "Not allowed to create the event socket (\(String(cString: strerror(code)))). This happens when the app runs inside a sandbox."
        default:
            return error.localizedDescription
        }
    }
}
