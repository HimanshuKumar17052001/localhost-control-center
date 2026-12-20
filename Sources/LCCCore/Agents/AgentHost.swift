import Foundation

/// The app a coding agent runs in: the terminal or editor whose window holds its
/// session. A click on the agent's toast, or Show in the panel, brings it forward,
/// at the agent's own tab in Terminal and iTerm2.
public struct AgentHost: Equatable, Sendable, Codable {
    /// Short name for buttons: "iTerm", "Terminal", "VS Code".
    public var name: String
    public var bundleIdentifier: String
    /// The app's process when it was found, to tell it from a later process with the same pid.
    public var pid: Int32
    /// The agent's terminal device ("/dev/ttys009"), which names its tab.
    public var tty: String?
    /// Its tmux or WezTerm pane, when it runs in one.
    public var pane: AgentPane?

    public init(name: String, bundleIdentifier: String, pid: Int32, tty: String? = nil, pane: AgentPane? = nil) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.pid = pid
        self.tty = tty.flatMap(AgentHost.validTTY)
        self.pane = pane
    }

    /// AppleScript that selects the tab whose terminal is its first argument, for the
    /// apps that can; nil for the rest, which are only brought forward.
    public var tabScript: [String]? {
        guard tty != nil else { return nil }
        return AgentHost.tabScripts[bundleIdentifier]
    }

    /// The tab script of an app, whatever device it is given: under tmux, the device of the
    /// terminal that shows the session.
    public static func tabScript(for bundleIdentifier: String) -> [String]? { tabScripts[bundleIdentifier] }

    /// "/dev/ttys009" and the like; anything else is refused.
    public static func validTTY(_ path: String) -> String? {
        guard path.hasPrefix("/dev/tty"), path.count <= 24,
              path.dropFirst(8).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }), path.count > 8 else { return nil }
        return path
    }

    /// One line per element: osascript takes each line as its own `-e`. The scripts
    /// only look and select; they never type, close or run anything. The app is known
    /// to be running, so `tell` does not start it.
    static let tabScripts: [String: [String]] = [
        "com.apple.Terminal": [
            "on run argv",
            "set wanted to item 1 of argv",
            "tell application id \"com.apple.Terminal\"",
            "repeat with w in windows",
            "repeat with t in tabs of w",
            "if tty of t is wanted then",
            "if miniaturized of w then set miniaturized of w to false",
            "set selected of t to true",
            "set index of w to 1",
            "return \"found\"",
            "end if",
            "end repeat",
            "end repeat",
            "end tell",
            "return \"missing\"",
            "end run",
        ],
        "com.googlecode.iterm2": [
            "on run argv",
            "set wanted to item 1 of argv",
            "tell application id \"com.googlecode.iterm2\"",
            "repeat with w in windows",
            "repeat with t in tabs of w",
            "repeat with s in sessions of t",
            "if tty of s is wanted then",
            "if miniaturized of w then set miniaturized of w to false",
            "select w",
            "select t",
            "select s",
            "return \"found\"",
            "end if",
            "end repeat",
            "end repeat",
            "end repeat",
            "end tell",
            "return \"missing\"",
            "end run",
        ],
    ]
}

/// The pane a coding agent runs in, inside a terminal multiplexer.
public enum AgentPane: Equatable, Sendable, Codable {
    /// "%12" on the tmux server at `socket` ("/private/tmp/tmux-501/default").
    case tmux(socket: String, pane: String)
    /// A WezTerm pane id ("3").
    case wezterm(pane: String)

    /// From the hook's `TMUX_PANE`, the socket in `TMUX` and `WEZTERM_PANE`; nil for
    /// anything that isn't plainly one of them.
    public init?(tmuxPane: String?, tmuxSocket: String?, weztermPane: String?) {
        if let pane = tmuxPane, let socket = tmuxSocket, AgentPane.isTmuxPane(pane), AgentPane.isSocketPath(socket) {
            self = .tmux(socket: socket, pane: pane)
        } else if let pane = weztermPane, (1...9).contains(pane.count), pane.allSatisfy({ $0.isASCII && $0.isNumber }) {
            self = .wezterm(pane: pane)
        } else {
            return nil
        }
    }

    static func isTmuxPane(_ text: String) -> Bool {
        text.hasPrefix("%") && (2...9).contains(text.count) && text.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func isSocketPath(_ text: String) -> Bool {
        text.hasPrefix("/") && text.count <= 200 && !text.contains("..")
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/._-".contains($0)) }
    }
}

/// What the hook's environment says about the app the agent runs in: macOS names the
/// app that started the shell (`__CFBundleIdentifier`), and most terminals name
/// themselves (`TERM_PROGRAM`). Used when the process tree does not lead to an app,
/// as under tmux.
public struct AgentHostHint: Equatable, Sendable {
    public var bundleIdentifier: String?
    public var termProgram: String?
    /// Its tmux or WezTerm pane.
    public var pane: AgentPane?

    public init(bundleIdentifier: String? = nil, termProgram: String? = nil, pane: AgentPane? = nil) {
        self.bundleIdentifier = AgentHostHint.clean(bundleIdentifier, limit: 128)
        self.termProgram = AgentHostHint.clean(termProgram, limit: 64)
        self.pane = pane
    }

    /// Apps to look for, the most specific first.
    public var candidates: [String] {
        var list: [String] = []
        if let bundleIdentifier { list.append(bundleIdentifier) }
        if let termProgram, let app = AgentHostHint.termPrograms[termProgram.lowercased()], !list.contains(app) { list.append(app) }
        return list
    }

    /// Terminals whose `TERM_PROGRAM` names one app. "vscode" is left out: VS Code,
    /// Cursor and Windsurf all say it.
    static let termPrograms: [String: String] = [
        "apple_terminal": "com.apple.Terminal",
        "iterm.app": "com.googlecode.iterm2",
        "warpterminal": "dev.warp.Warp-Stable",
        "ghostty": "com.mitchellh.ghostty",
        "wezterm": "com.github.wez.wezterm",
    ]

    /// Letters, digits, dots, dashes and underscores only.
    static func clean(_ text: String?, limit: Int) -> String? {
        guard let text, !text.isEmpty, text.count <= limit,
              text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }) else { return nil }
        return text
    }
}

public enum AgentHostFinder {
    /// One process above the agent, from the agent up.
    public struct Step: Equatable, Sendable {
        public var pid: Int32
        /// Set when the process is an app with a Dock icon: a terminal or an editor.
        public var appBundleIdentifier: String?

        public init(pid: Int32, appBundleIdentifier: String?) {
            self.pid = pid
            self.appBundleIdentifier = appBundleIdentifier
        }
    }

    /// The first app above the agent. When the process tree leads to none (tmux,
    /// screen, a terminal that restarted under its sessions), the app the hook's
    /// environment names, if it runs: `running` gives its pid. Never this app itself.
    public static func find(
        steps: [Step], hint: AgentHostHint, excluding own: String?, running: (String) -> Int32?
    ) -> (bundleIdentifier: String, pid: Int32)? {
        for step in steps {
            if let app = step.appBundleIdentifier, app != own { return (app, step.pid) }
        }
        for app in hint.candidates where app != own {
            if let pid = running(app) { return (app, pid) }
        }
        return nil
    }

    /// The name buttons use: "Show in iTerm", "Show in VS Code".
    public static func displayName(bundleIdentifier: String, localizedName: String?) -> String {
        if let known = names[bundleIdentifier] { return known }
        let name = localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty { return Formatting.truncateMiddle(name, maxLength: 20) }
        return bundleIdentifier.split(separator: ".").last.map(String.init) ?? bundleIdentifier
    }

    static let names: [String: String] = [
        "com.apple.Terminal": "Terminal",
        "com.googlecode.iterm2": "iTerm",
        "com.microsoft.VSCode": "VS Code",
        "com.microsoft.VSCodeInsiders": "VS Code Insiders",
        "com.todesktop.230313mzl4w4u92": "Cursor",
        "com.exafunction.windsurf": "Windsurf",
        "dev.zed.Zed": "Zed",
        "dev.warp.Warp-Stable": "Warp",
        "com.mitchellh.ghostty": "Ghostty",
        "com.github.wez.wezterm": "WezTerm",
        "net.kovidgoyal.kitty": "kitty",
        "org.alacritty": "Alacritty",
        "co.zeit.hyper": "Hyper",
    ]
}
