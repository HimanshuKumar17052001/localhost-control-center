import AppKit
import Combine
import LCCCore
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let state = NotchState()
    private let alertCenter = AlertCenter()
    private lazy var ports = PortsStore(containers: containers, scanAll: AppDelegate.portScanner)

    /// lsof, or in a debug build the made-up listeners of `-demoPortsFile` (screenshots).
    private static var portScanner: @Sendable () throws -> [ListeningPort] {
        #if DEBUG
        if let demo = DemoPorts.scanner() { return demo }
        #endif
        return { try PortScanner().scan() }
    }
    private let containers = ContainersStore()
    private let commands = CommandsStore()
    private let bookmarks = BookmarksStore()
    private let kube = KubeStore()
    private let aws = AWSStore()
    private let disk = DiskStore()
    private let agents = AgentsStore()
    private let updates = UpdatesStore()

    private var notchController: NotchWindowController?
    private var statusItem: NSStatusItem?
    private let panelHotKey = PanelHotKey()
    private var panelHotKeyRegistered = false
    private var hookInstallError: String?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        hookInstallError = HookInstaller.install()
        DispatchQueue.global(qos: .utility).async { TerminalLauncher.recoverLaunchers() }

        updates.onAvailable = { [weak self] release in
            self?.alertCenter.post(FlashAlertFactory.updateAlert(for: release))
        }
        agents.onAttention = { [weak self] transition in
            guard let alert = FlashAlertFactory.agentAlert(for: transition) else { return }
            self?.alertCenter.post(alert)
        }
        agents.onApprovalRequested = { [weak self] approval in
            self?.alertCenter.post(FlashAlertFactory.approvalAlert(
                id: approval.id, agent: approval.agent, project: approval.projectName, request: approval.request
            ))
        }
        agents.onApprovalGone = { [weak self] id in
            self?.alertCenter.retractApproval(id)
        }
        containers.onAlerts = { [weak self] alerts, exits in
            self?.alertCenter.post(FlashAlertFactory.alerts(for: alerts, exits: exits))
        }
        commands.attributesStop = { [weak self] event in
            self?.ports.stopExplains(event) ?? false
        }
        commands.onEvent = { [weak self] event in
            // A Ctrl-C'd tunnel went away on purpose.
            if event.wasInterrupted { self?.ports.noteInterrupted(command: event.command) }
            self?.commandFinished(event)
        }
        ports.onTunnelStopped = { [weak self] tunnel in
            self?.alertCenter.post(FlashAlertFactory.alert(forStoppedTunnel: tunnel))
        }
        aws.onAlert = { [weak self] status in
            self?.alertCenter.post(FlashAlertFactory.alert(forAWS: status))
        }
        disk.onLow = { [weak self] space in
            self?.alertCenter.post(FlashAlertFactory.alert(forLowDisk: space))
        }
        // node_modules worth sizing: where commands ran and where servers listened from.
        disk.projectFolders = { [weak self] in
            guard let self else { return [] }
            return self.commands.records.compactMap(\.event.cwd) + self.ports.book.holders.values.compactMap(\.cwd)
        }
        disk.dockerUsage = { [weak self] in await self?.containers.diskUsage() }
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
                self?.disk.isExpanded = expanded
                if expanded { self?.containers.markSeen() }
            }
            .store(in: &cancellables)

        commands.start()
        ports.start()
        containers.start()
        kube.start()
        aws.start()
        disk.start()
        agents.start()
        updates.start()

        let controller = NotchWindowController(state: state, alertCenter: alertCenter) {
            CollapsedView(state: self.state, ports: self.ports, containers: self.containers, kube: self.kube, aws: self.aws, disk: self.disk)
        } toast: {
            ToastHost(alerts: self.alertCenter) { [unowned self] alert in
                // An agent's toast takes the user to the agent: its terminal tab or editor.
                if case .showAgent(let id)? = alert.action?.kind {
                    self.showAgent(id)
                    return
                }
                // The AirPlay card opens the panel with the System group open.
                if alert.action?.kind == .openAirPlaySettings { self.ports.revealSystemGroup += 1 }
                self.state.expand(tab: alert.targetTab)
                self.alertCenter.dismissCurrent(acknowledge: true)
            } onAction: { [unowned self] alert, action in
                self.perform(action, from: alert)
            }
        } panel: { onHeight in
            PanelView(
                state: self.state, alerts: self.alertCenter, ports: self.ports, containers: self.containers,
                commands: self.commands, bookmarks: self.bookmarks, kube: self.kube, aws: self.aws, disk: self.disk, agents: self.agents, updates: self.updates, onHeightChange: onHeight,
                onShowMenu: { [unowned self] in self.showMenuFromPanel() }
            )
        }
        notchController = controller
        // Show the notch once the first counts are in (or after 2s), so it never
        // appears with empty or placeholder counters.
        showNotchWhenReady(controller)

        // Register before the menu is built, so Open Panel shows the shortcut.
        panelHotKeyRegistered = panelHotKey.register()
        NotificationCenter.default.addObserver(forName: panelHotKeyPressed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePanelFromKeyboard() }
        }
        NotificationCenter.default.addObserver(forName: zshHookSetupRequested, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setUpZshHook() }
        }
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
            // The notification's object may name a section: context, ports, containers, commands, bookmarks.
            let tab = (note.object as? String).flatMap(PanelTab.init(rawValue:))
            MainActor.assumeIsolated { self?.state.expand(tab: tab) }
        }
        center.addObserver(forName: Notification.Name("dev.localhostcontrolcenter.app.closePanel"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.state.collapse() }
        }
    }

    // MARK: - Commands and port clashes

    /// A failure whose port is held by another process becomes a "Port 3000 is in use"
    /// toast with a Stop button instead of the plain failure toast. A quick failure,
    /// which the hook sends only because it may be a port clash, stays quiet (and
    /// unlisted) when it is not one.
    private func commandFinished(_ event: CommandEvent) {
        // A production change sent only because the user confirmed it: its Commands
        // row is the whole trace, no toast.
        if event.prodContext != nil && event.quick { return }
        // Commands stopped on purpose (Ctrl-C, or Stop and Kill here) are listed but
        // do not flash.
        guard !event.succeeded, !event.endedOnPurpose else {
            if !event.quick, let alert = FlashAlertFactory.alert(for: event) { alertCenter.post(alert) }
            return
        }
        let containers = self.containers.containers
        Task { [weak self] in
            guard let self else { return }
            if let clash = await self.ports.findClash(for: event, containers: containers) {
                if event.quick { self.commands.record(event) }
                self.alertCenter.post(FlashAlertFactory.alert(forPortClash: clash, event: event))
            } else if !event.quick, let alert = FlashAlertFactory.alert(for: event) {
                self.alertCenter.post(alert)
            }
        }
    }

    /// Brings the agent's terminal or editor forward and lets its toast go. When that
    /// app no longer runs, the panel opens at Agents instead, as before.
    private func showAgent(_ sessionID: String) {
        alertCenter.dismissCurrent(acknowledge: true)
        if !agents.showHost(of: sessionID) { state.expand(tab: .agents) }
    }

    /// A toast's button. The toast shows progress, then the result in place.
    private func perform(_ action: FlashAction, from alert: FlashAlert) {
        // Show needs no result line: the agent's own window comes forward.
        if case .showAgent(let id) = action.kind {
            showAgent(id)
            return
        }
        guard alertCenter.beginAction(on: alert) else { return }
        let finish = { [weak self] (succeeded: Bool, message: String?) in
            self?.alertCenter.finishAction(
                on: alert, result: FlashAlertFactory.alert(forActionResult: action, succeeded: succeeded, message: message)
            )
        }
        switch action.kind {
        case .stopProcess(let pid, let startedAt, let port, _):
            Task { [weak self] in
                guard let self else { return }
                guard let startedAt else {
                    finish(false, ProcessControlError.cannotVerify.localizedDescription)
                    return
                }
                let target = ListenerTarget(pid: pid, port: port, startedAt: startedAt)
                switch await self.ports.stopHolder(target) {
                case .stopped(let other):
                    finish(true, other.map { "\($0) also holds port \(port)." })
                case .stillRunning:
                    finish(false, nil)
                case .failed(let reason):
                    finish(false, reason)
                }
            }
        case .stopContainer(let id, _, let port):
            containers.stopContainer(id: id) { [weak self] reason in
                if let reason {
                    finish(false, reason)
                } else if let self {
                    Task {
                        let listeners = await self.ports.scan(port: port)
                        finish(true, FlashAlertFactory.portStatusAfterStop(port: port, listeners: listeners))
                    }
                }
            }
        case .openAirPlaySettings:
            let opened = SystemSettings.openAirPlayReceiver()
            finish(opened, opened ? nil : "System Settings did not open.")
        case .installUpdate:
            let problem = updates.install()
            finish(problem == nil, problem)
        case .answerApproval(let id, let decision):
            let problem = agents.decide(id, decision)
            finish(problem == nil, problem)
        case .showAgent:
            break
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
        disk.stop()
        // Waiting agents get no decision, so they ask in their terminals.
        agents.stop()
        updates.stop()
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

        let open = makeItem("Open Panel", action: #selector(openPanel))
        if panelHotKeyRegistered {
            // Shown for reference; the shortcut itself works from any app.
            open.keyEquivalent = PanelHotKey.keyEquivalent
            open.keyEquivalentModifierMask = PanelHotKey.modifiers
        }
        if let release = updates.available {
            let update = makeItem("Update to \(release.version)…", action: #selector(installUpdateFromMenu))
            update.toolTip = release.summary
            menu.addItem(update)
            menu.addItem(.separator())
        }
        menu.addItem(open)
        if ZshrcEditor.state(of: ZshrcSetupFlow.zshrcPath) == .setUp {
            menu.addItem(makeItem("Remove zsh Hook from ~/.zshrc…", action: #selector(removeZshHook)))
        } else {
            menu.addItem(makeItem("Set Up zsh Hook…", action: #selector(setUpZshHook)))
        }
        menu.addItem(makeItem("Copy zsh Hook Setup", action: #selector(copyHookSetup)))
        menu.addItem(makeAgentsItem())
        menu.addItem(makeItem("Check for Updates…", action: #selector(checkForUpdates)))
        let automatic = makeItem("Check for Updates Automatically", action: #selector(toggleAutomaticUpdates))
        automatic.state = updates.automatic ? .on : .off
        automatic.toolTip = "Asks GitHub for the newest version a minute after launch and every 6 hours. Nothing about you or your Mac is sent."
        menu.addItem(automatic)
        if let hookInstallError {
            menu.addItem(makeInfoItem("Hook not installed: \(hookInstallError)"))
        }
        menu.addItem(.separator())

        let sounds = makeItem("Play Sounds", action: #selector(togglePlaySounds))
        sounds.state = alertCenter.playSounds ? .on : .off
        menu.addItem(sounds)
        menu.addItem(makeToastDetailsItem())
        let diskWarning = makeItem("Warn When Disk Is Almost Full", action: #selector(toggleDiskWarning))
        diskWarning.state = disk.warnsWhenAlmostFull ? .on : .off
        diskWarning.toolTip = "Under 10% free: one toast, the free space in the notch and a Disk section with the biggest developer folders. Nothing is deleted."
        menu.addItem(diskWarning)
        menu.addItem(makeLaunchAtLoginItem())
        menu.addItem(makeProductionContextsItem())
        let prodCheck = makeItem("Production Check in Terminal", action: #selector(toggleProdCheck))
        prodCheck.state = kube.prodCheckEnabled ? .on : .off
        prodCheck.toolTip = "Asks y/N before a change to a production cluster. Needs the hook."
        prodCheck.setAccessibilityLabel("Production check")
        menu.addItem(prodCheck)
        menu.addItem(.separator())

        menu.addItem(makeInfoItem(dockerStatusLine))
        if let context = kube.current {
            menu.addItem(makeInfoItem("kubectl: \(KubeProduction.shortName(context.name)) · \(context.effectiveNamespace)\(kube.isProduction ? " (production)" : "")"))
        }
        if let status = aws.status {
            menu.addItem(makeInfoItem("AWS: \(status.profile)\(status.remainingLabel().map { " · \($0)" } ?? "")"))
        }
        menu.addItem(makeInfoItem(commands.statusLine))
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

    /// Connect or disconnect each agent found on this Mac.
    private func makeAgentsItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Connect Agents", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for agent in AgentConnector.connectable {
            switch AgentConnector.state(of: agent) {
            case .notInstalled:
                submenu.addItem(makeInfoItem("\(agent.displayName): not found"))
            case .connected:
                let entry = makeItem("Disconnect \(agent.displayName)…", action: #selector(disconnectAgent(_:)))
                entry.representedObject = agent.rawValue
                entry.state = .on
                submenu.addItem(entry)
            case .outdated:
                let update = makeItem("Update \(agent.displayName) Hooks…", action: #selector(connectAgent(_:)))
                update.representedObject = agent.rawValue
                update.toolTip = "Adds the hook that clears a prompt from the notch as soon as it is answered in the terminal"
                submenu.addItem(update)
                let entry = makeItem("Disconnect \(agent.displayName)…", action: #selector(disconnectAgent(_:)))
                entry.representedObject = agent.rawValue
                entry.state = .on
                submenu.addItem(entry)
            case .notConnected:
                let entry = makeItem("Connect \(agent.displayName)…", action: #selector(connectAgent(_:)))
                entry.representedObject = agent.rawValue
                submenu.addItem(entry)
            case .problem(let reason):
                submenu.addItem(makeInfoItem("\(agent.displayName): \(reason)"))
            }
        }
        submenu.addItem(.separator())
        submenu.addItem(makeInfoItem("Prompts wait \(AgentConnector.approvalWait) s in the notch, then the terminal asks"))
        item.submenu = submenu
        return item
    }

    @objc private func checkForUpdates() {
        updates.checkFromMenu()
    }

    @objc private func toggleAutomaticUpdates() {
        updates.automatic.toggle()
    }

    @objc private func installUpdateFromMenu() {
        if let problem = updates.install() {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Could not start the update"
            alert.informativeText = problem
            alert.runModal()
        }
    }

    @objc private func connectAgent(_ sender: NSMenuItem) {
        guard let agent = (sender.representedObject as? String).flatMap(AgentKind.init(rawValue:)) else { return }
        AgentConnectFlow.connect(agent)
        agents.refreshConnections()
    }

    @objc private func disconnectAgent(_ sender: NSMenuItem) {
        guard let agent = (sender.representedObject as? String).flatMap(AgentKind.init(rawValue:)) else { return }
        AgentConnectFlow.disconnect(agent)
        agents.refreshConnections()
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

    /// Control-Option-Command-L: opens the panel with the keyboard in it, or closes it.
    private func togglePanelFromKeyboard() {
        if state.isExpanded {
            state.collapse()
        } else {
            openPanel()
        }
    }

    /// The menu bar item's menu, from the panel's menu button.
    private func showMenuFromPanel() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        rebuildMenu(menu)
        // A click opens it at the pointer. From the keyboard or VoiceOver the pointer may
        // be anywhere, so it opens under the button at the panel's top right instead.
        var point = NSEvent.mouseLocation
        if let body = notchController?.panelBodyFrame, !body.contains(point) {
            point = NSPoint(x: body.maxX - 30, y: body.maxY - 24)
        }
        menu.popUp(positioning: nil, at: point, in: nil)
    }

    @objc private func setUpZshHook() {
        ZshrcSetupFlow.setUp()
    }

    @objc private func removeZshHook() {
        ZshrcSetupFlow.remove()
    }

    @objc private func copyHookSetup() {
        hookInstallError = HookInstaller.install()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(HookSetup.zshrcLine, forType: .string)
    }

    @objc private func togglePlaySounds() {
        alertCenter.playSounds.toggle()
    }

    @objc private func toggleDiskWarning() {
        disk.warnsWhenAlmostFull.toggle()
    }

    @objc private func toggleProdCheck() {
        kube.setProdCheck(!kube.prodCheckEnabled)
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
