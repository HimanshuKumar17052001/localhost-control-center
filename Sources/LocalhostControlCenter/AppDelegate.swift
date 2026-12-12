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
    private let kube = KubeStore()
    private let aws = AWSStore()

    private var notchController: NotchWindowController?
    private var statusItem: NSStatusItem?
    private var hookInstallError: String?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        hookInstallError = HookInstaller.install()

        containers.onAlerts = { [weak self] alerts, exits in
            self?.alertCenter.post(FlashAlertFactory.alerts(for: alerts, exits: exits))
        }
        commands.onEvent = { [weak self] event in
            // A Ctrl-C'd tunnel went away on purpose.
            if event.wasInterrupted { self?.ports.noteInterrupted(command: event.command) }
            // Commands stopped with Ctrl-C are listed but do not flash.
            guard let alert = FlashAlertFactory.alert(for: event) else { return }
            self?.alertCenter.post(alert)
        }
        ports.onTunnelStopped = { [weak self] tunnel in
            self?.alertCenter.post(FlashAlertFactory.alert(forStoppedTunnel: tunnel))
        }
        aws.onAlert = { [weak self] status in
            self?.alertCenter.post(FlashAlertFactory.alert(forAWS: status))
        }
        // Clicking or opening a container flash mutes that container until it recovers.
        alertCenter.onAcknowledge = { [weak self] alert in
            self?.containers.acknowledge(ids: alert.containerIDs)
        }
        // The newest shell decides the AWS profile and kubeconfig.
        commands.$latestEnv
            .compactMap { $0 }
            .sink { [weak self] env in
                self?.aws.shellProfile = env.awsProfile
                self?.kube.kubeconfigEnv = env.kubeconfig
            }
            .store(in: &cancellables)
        // Poll faster and sample container stats only while the panel is open.
        state.$isExpanded
            .removeDuplicates()
            .sink { [weak self] expanded in
                self?.ports.isExpanded = expanded
                self?.containers.isExpanded = expanded
                if expanded { self?.containers.markSeen() }
            }
            .store(in: &cancellables)

        commands.start()
        ports.start()
        containers.start()
        kube.start()
        aws.start()

        let controller = NotchWindowController(state: state, alertCenter: alertCenter) {
            CollapsedView(state: self.state, ports: self.ports, containers: self.containers, kube: self.kube, aws: self.aws)
        } toast: {
            ToastHost(alerts: self.alertCenter) { [unowned self] alert in
                self.state.expand(tab: alert.targetTab)
                self.alertCenter.dismissCurrent(acknowledge: true)
            }
        } panel: { onHeight in
            PanelView(
                state: self.state, alerts: self.alertCenter, ports: self.ports, containers: self.containers,
                commands: self.commands, kube: self.kube, aws: self.aws, onHeightChange: onHeight
            )
        }
        notchController = controller
        // Show the notch once the first counts are in (or after 2s), so it never
        // appears with empty or placeholder counters.
        showNotchWhenReady(controller)

        setUpStatusItem()

        // `--open-panel` opens the panel once at launch, and the distributed
        // notifications below open or close it in a running copy (screenshots, demos).
        // `defaults write dev.localhostcontrolcenter.app openPanelOnLaunch -bool YES`
        // does the same for the next launch only.
        let openOnce = UserDefaults.standard.bool(forKey: "openPanelOnLaunch")
        if openOnce { UserDefaults.standard.removeObject(forKey: "openPanelOnLaunch") }
        if openOnce || CommandLine.arguments.contains("--open-panel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                self?.state.expand()
            }
        }
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: Notification.Name("dev.localhostcontrolcenter.app.openPanel"), object: nil, queue: .main) { [weak self] note in
            // The notification's object may name a section: context, ports, containers, commands.
            let tab = (note.object as? String).flatMap(PanelTab.init(rawValue:))
            MainActor.assumeIsolated { self?.state.expand(tab: tab) }
        }
        center.addObserver(forName: Notification.Name("dev.localhostcontrolcenter.app.closePanel"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.state.collapse() }
        }
    }

    private func showNotchWhenReady(_ controller: NotchWindowController) {
        var shown = false
        let show = { [weak controller] in
            guard !shown else { return }
            shown = true
            controller?.show()
        }
        if ports.hasLoaded || ports.lastKnownCount != nil {
            show()
            return
        }
        ports.$hasLoaded
            .filter { $0 }
            .first()
            .receive(on: RunLoop.main)
            .sink { _ in show() }
            .store(in: &cancellables)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { show() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        commands.stop()
        ports.stop()
        containers.stop()
        kube.stop()
        aws.stop()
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
        menu.addItem(makeToastDetailsItem())
        menu.addItem(makeLaunchAtLoginItem())
        menu.addItem(makeProductionContextsItem())
        menu.addItem(.separator())

        menu.addItem(makeInfoItem(dockerStatusLine))
        if let context = kube.current {
            menu.addItem(makeInfoItem("kubectl: \(KubeProduction.shortName(context.name)) · \(context.effectiveNamespace)\(kube.isProduction ? " (production)" : "")"))
        }
        if let status = aws.status {
            menu.addItem(makeInfoItem("AWS: \(status.profile)\(status.remainingLabel().map { " · \($0)" } ?? "")"))
        }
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

    /// "Production Contexts" with a checkbox per kubectl context: checked ones show
    /// red in the notch and the panel whenever they are active.
    private func makeProductionContextsItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Production Contexts", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let contexts = kube.config?.contexts ?? []
        if contexts.isEmpty {
            submenu.addItem(makeInfoItem("No kubectl contexts found"))
        }
        for context in contexts {
            let entry = makeItem(KubeProduction.shortName(context.name), action: #selector(toggleProduction(_:)))
            entry.representedObject = context.name
            entry.state = kube.isProduction(context.name) ? .on : .off
            entry.toolTip = context.name
            submenu.addItem(entry)
        }
        item.submenu = submenu
        return item
    }

    /// "Toast Details" with Hide (the default) and Show.
    private func makeToastDetailsItem() -> NSMenuItem {
        let help = "Hide keeps commands and names out of toasts, so a screen share does not leak them. The panel always shows them."
        let item = NSMenuItem(title: "Toast Details", action: nil, keyEquivalent: "")
        item.toolTip = help
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for (title, value) in [("Hide", ToastDetails.hide), ("Show", ToastDetails.show)] {
            let entry = makeItem(title, action: #selector(chooseToastDetails(_:)))
            entry.representedObject = value.rawValue
            entry.state = alertCenter.toastDetails == value ? .on : .off
            entry.toolTip = help
            submenu.addItem(entry)
        }
        item.submenu = submenu
        return item
    }

    @objc private func chooseToastDetails(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let value = ToastDetails(rawValue: raw) else { return }
        alertCenter.toastDetails = value
    }

    @objc private func toggleProduction(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        kube.setProduction(name, !kube.isProduction(name))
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
        notchController?.focusPanel()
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
