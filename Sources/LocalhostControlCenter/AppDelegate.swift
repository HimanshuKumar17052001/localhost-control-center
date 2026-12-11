import AppKit
import Combine
import LCCCore
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let state = NotchState()
    private let alertCenter = AlertCenter()
    private let ports = PortsStore()
    private let containers = ContainersStore()
    private let commands = CommandsStore()

    private var notchController: NotchWindowController?
    private var statusItem: NSStatusItem?
    private var hookInstallError: String?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        hookInstallError = HookInstaller.install()

        containers.onAlerts = { [weak self] alerts in
            self?.alertCenter.post(FlashAlertFactory.alerts(for: alerts))
        }
        commands.onEvent = { [weak self] event in
            // Commands stopped with Ctrl-C are listed but do not flash.
            guard let alert = FlashAlertFactory.alert(for: event) else { return }
            self?.alertCenter.post(alert)
        }
        // Poll faster and sample container stats only while the panel is open.
        state.$isExpanded
            .removeDuplicates()
            .sink { [weak self] expanded in
                self?.ports.isExpanded = expanded
                self?.containers.isExpanded = expanded
            }
            .store(in: &cancellables)

        commands.start()
        ports.start()
        containers.start()

        let root = NotchRootView(
            state: state,
            alerts: alertCenter,
            ports: ports,
            containers: containers,
            commands: commands
        )
        let controller = NotchWindowController(state: state, alertCenter: alertCenter, content: root)
        notchController = controller
        controller.show()

        setUpStatusItem()
    }

    func applicationWillTerminate(_ notification: Notification) {
        commands.stop()
        ports.stop()
        containers.stop()
    }

    // MARK: - Status item

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let image = NSImage(systemSymbolName: "network", accessibilityDescription: "Localhost Control Center")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "Localhost Control Center"
        }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
        rebuildMenu(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu(menu)
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(makeItem("Open Panel", action: #selector(openPanel)))
        menu.addItem(makeItem("Copy zsh Hook Setup", action: #selector(copyHookSetup)))
        if let hookInstallError {
            menu.addItem(makeInfoItem("Hook not installed: \(hookInstallError)"))
        }
        menu.addItem(.separator())

        let sounds = makeItem("Play Sounds", action: #selector(togglePlaySounds))
        sounds.state = alertCenter.playSounds ? .on : .off
        menu.addItem(sounds)
        menu.addItem(makeLaunchAtLoginItem())
        menu.addItem(.separator())

        menu.addItem(makeInfoItem(dockerStatusLine))
        menu.addItem(makeInfoItem(commands.isListening ? "Shell events: listening" : "Shell events: not listening"))
        menu.addItem(.separator())

        let quit = makeItem("Quit Localhost Control Center", action: #selector(quit))
        quit.keyEquivalent = "q"
        menu.addItem(quit)
    }

    private var dockerStatusLine: String {
        switch containers.connection {
        case .connected(let path):
            return "Docker: \(Formatting.shortenPath(path))"
        case .error(let message, let path):
            return "Docker: \(Formatting.shortenPath(path)) (\(message))"
        case .notFound:
            return "Docker: not found"
        case .searching:
            return "Docker: searching…"
        }
    }

    private func makeItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func makeInfoItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func makeLaunchAtLoginItem() -> NSMenuItem {
        guard Bundle.main.bundleIdentifier != nil else {
            let item = makeInfoItem("Launch at Login (needs the .app bundle)")
            item.toolTip = "Build the app with scripts/build-app.sh and run it from the .app to enable this."
            return item
        }
        let item = makeItem("Launch at Login", action: #selector(toggleLaunchAtLogin))
        switch SMAppService.mainApp.status {
        case .enabled:
            item.state = .on
        case .requiresApproval:
            item.state = .mixed
            item.toolTip = "Approve Localhost Control Center in System Settings > General > Login Items."
        default:
            item.state = .off
        }
        return item
    }

    // MARK: - Actions

    @objc private func openPanel() {
        state.expand()
    }

    @objc private func copyHookSetup() {
        hookInstallError = HookInstaller.install()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(HookSetup.zshrcLine, forType: .string)
    }

    @objc private func togglePlaySounds() {
        alertCenter.playSounds.toggle()
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Could not change Launch at Login"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
