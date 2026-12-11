import Combine
import Foundation
import LCCCore

/// "Long command finished" events received from the zsh hook over the event socket.
@MainActor
final class CommandsStore: ObservableObject {
    static let maxEvents = 25

    /// Newest first.
    @Published private(set) var events: [CommandEvent] = []
    @Published private(set) var isListening = false
    /// Why the event socket could not be opened, shown in the Commands tab.
    @Published private(set) var serverError: String?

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
        let server = EventSocketServer(socketPath: socketPath, handlerQueue: .main) { [weak self] event in
            MainActor.assumeIsolated {
                self?.receive(event)
            }
        }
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
        events.removeAll()
    }

    private func receive(_ event: CommandEvent) {
        events.insert(event, at: 0)
        if events.count > CommandsStore.maxEvents {
            events.removeLast(events.count - CommandsStore.maxEvents)
        }
        onEvent?(event)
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
