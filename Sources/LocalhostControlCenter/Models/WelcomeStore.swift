import Foundation
import LCCCore

/// The welcome a new install opens with: the setup steps, each done with a click on its
/// own button, which shows the change before it makes it (the same dialogs as the menu).
/// It goes away for good with Done. Someone who used the app before never sees it.
@MainActor
final class WelcomeStore: ObservableObject {
    struct Step: Identifiable, Equatable {
        enum Kind: Equatable {
            case zshHook
            case openAtLogin
            case agent(AgentKind)
        }

        var kind: Kind
        var title: String
        var detail: String
        var button: String
        var isDone: Bool

        var id: String {
            switch kind {
            case .zshHook: return "zsh"
            case .openAtLogin: return "login"
            case .agent(let agent): return "agent-\(agent.rawValue)"
            }
        }
    }

    static let doneKey = "welcomeDone"

    @Published private(set) var isShowing = false
    /// At the first launch only: then the panel opens by itself, once.
    private(set) var opensPanel = false
    @Published private(set) var steps: [Step] = []

    /// Whether the zsh hook's line is in ~/.zshrc.
    var hasZshHook: () -> Bool = { false }
    /// Whether the app opens at login; nil where it can't (not the .app bundle).
    var opensAtLogin: () -> Bool? = { nil }
    /// The coding agents found on this Mac, and whether each is connected.
    var agents: () -> [(agent: AgentKind, connected: Bool)] = { [] }
    var perform: (Step.Kind) -> Void = { _ in }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// At launch. `isNewInstall`: nothing of the app's was on this Mac before.
    func begin(isNewInstall: Bool) {
        // Written at once, so a new install quit before Done still has it at the next launch,
        // when its files are there.
        if defaults.object(forKey: WelcomeStore.doneKey) == nil { defaults.set(!isNewInstall, forKey: WelcomeStore.doneKey) }
        isShowing = !defaults.bool(forKey: WelcomeStore.doneKey)
        opensPanel = isShowing && isNewInstall
        refresh()
    }

    func refresh() {
        guard isShowing else { return }
        // Short enough for a row next to its button.
        var next = [Step(kind: .zshHook, title: "Terminal commands", detail: "One line in ~/.zshrc", button: "Set Up…", isDone: hasZshHook())]
        if let login = opensAtLogin() {
            next.append(Step(kind: .openAtLogin, title: "Open at login", detail: "Back after a restart", button: "Turn On", isDone: login))
        }
        for (agent, connected) in agents() {
            next.append(Step(kind: .agent(agent), title: agent.displayName, detail: "Prompts and progress here", button: "Connect…", isDone: connected))
        }
        if next != steps { steps = next }
    }

    func run(_ step: Step) {
        guard !step.isDone else { return }
        perform(step.kind)
        refresh()
    }

    /// Done or skipped: it doesn't come back. The menu has the same steps.
    func finish() {
        defaults.set(true, forKey: WelcomeStore.doneKey)
        isShowing = false
    }
}
