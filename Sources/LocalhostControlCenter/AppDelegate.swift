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
    private let worktrees = WorktreesStore()
    private let quickRun = QuickRunStore()
    private let welcome = WelcomeStore()
    /// The toast about commands left over from before, which opens the run box.
    private var leftOverAlert: UUID?
    private let updates = UpdatesStore()

    private var notchController: NotchWindowController?
    private var statusItem: NSStatusItem?
    private let panelHotKey = PanelHotKey()
    private var panelHotKeyRegistered = false
    private var hookInstallError: String?
    private var cancellables = Set<AnyCancellable>()
    private var termination: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = EditMenu.make()
        (NSApp as? PanelApplication)?.runBoxRefuses = { [quickRun] in quickRun.refuses($0) }
        quitOnTermination()
        // Nothing of the app's here yet (its hook is copied in at every launch): a new install.
        let isNewInstall = !FileManager.default.fileExists(atPath: AppPaths.installedHookPath) && UpdateRelaunch.handover == nil
        hookInstallError = HookInstaller.install()
        configureWelcome(isNewInstall: isNewInstall)
        DispatchQueue.global(qos: .utility).async { TerminalLauncher.recoverLaunchers() }

        updates.onAvailable = { [weak self] release in
            self?.alertCenter.post(FlashAlertFactory.updateAlert(for: release))
        }
        updates.onFailed = { [weak self] version, reason in
            self?.alertCenter.post(FlashAlertFactory.updateFailedAlert(version, reason: reason))
        }
        updates.whatWouldStop = { [weak self] in
            guard let count = self?.quickRun.runningCount, count > 0 else { return nil }
            return count == 1 ? "a running command" : "\(count) running commands"
        }
        updates.isQuiet = { [weak self] in self?.isQuiet ?? false }
        updates.handover = { [weak self] in self?.handover ?? Handover() }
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
        // Repositories are found from where agents, servers and commands run.
        worktrees.folders = { [weak self] in
            guard let self else { return [] }
            return self.agents.sessions.compactMap(\.cwd) + self.commands.records.compactMap(\.event.cwd) + self.ports.book.holders.values.compactMap(\.cwd)
        }
        worktrees.running = { [weak self] in
            guard let self else { return [:] }
            return WorktreeActivity.all(worktrees: self.worktrees, agents: self.agents, ports: self.ports).mapValues(\.names)
        }
        worktrees.showSection = { [weak self] typing in
            self?.state.expand(tab: .worktrees)
            if typing { self?.notchController?.focusPanel() }
        }
        wireQuickRun()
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
                self?.lastUse = Date()
                self?.ports.isExpanded = expanded
                self?.containers.isExpanded = expanded
                self?.disk.isExpanded = expanded
                self?.worktrees.isExpanded = expanded
                if expanded {
                    self?.containers.markSeen()
                    self?.quickRun.catchUp()
                    self?.welcome.refresh()
                }
            }
            .store(in: &cancellables)

        if let known = UpdateRelaunch.handover {
            commands.restore(known.commands.map { command in
                var event = command.event
                event.stoppedByApp = command.stoppedByApp
                return event
            }, env: known.env)
            agents.restore(known.agents)
            if let folder = known.folder { quickRun.folder = folder }
            // macOS ties the login item to the signature, which every version has its own of.
            if known.opensAtLogin, SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
        }
        // What a force quit or a crash left running from the run box.
        if quickRun.findLeftOver() {
            let alert = FlashAlertFactory.alert(forLeftOver: quickRun.leftOver.map(\.command))
            leftOverAlert = alert.id
            alertCenter.post(alert)
        }
        commands.start()
        ports.start()
        containers.start()
        kube.start()
        aws.start()
        disk.start()
        agents.start()
        worktrees.start()
        updates.start()

        let controller = NotchWindowController(state: state, alertCenter: alertCenter) {
            CollapsedView(state: self.state, ports: self.ports, containers: self.containers, kube: self.kube, aws: self.aws, disk: self.disk) { [unowned self] in
                // A drawn notch keeps its numbers over a toast: a click on them is for both.
                if !self.state.isExpanded, let alert = self.alertCenter.current { self.showPanel(for: alert) } else { self.state.toggle() }
            }
        } toast: {
            ToastHost(alerts: self.alertCenter) { [unowned self] alert in
                // An agent's toast takes the user to the agent: its terminal tab or editor.
                if case .showAgent(let id)? = alert.action?.kind {
                    self.showAgent(id)
                    return
                }
                // The AirPlay card opens the panel with the System group open.
                if alert.action?.kind == .openAirPlaySettings { self.ports.revealSystemGroup += 1 }
                self.showPanel(for: alert)
            } onAction: { [unowned self] alert, action in
                self.perform(action, from: alert)
            }
        } panel: { onHeight in
            PanelView(
                state: self.state, alerts: self.alertCenter, ports: self.ports, containers: self.containers,
                commands: self.commands, bookmarks: self.bookmarks, kube: self.kube, aws: self.aws, disk: self.disk, agents: self.agents, worktrees: self.worktrees, quickRun: self.quickRun, updates: self.updates, welcome: self.welcome, onHeightChange: onHeight,
                onShowMenu: { [unowned self] in self.showMenuFromPanel() }
            )
        }
        notchController = controller
        // Dialogs close the panel first: it floats above them and would hide them.
        AppDialog.closePanel = { [weak self] in self?.state.collapse() }
        // Show the notch once the first counts are in (or after 2s), so it never
        // appears with empty or placeholder counters.
        showNotchWhenReady(controller)
        noteUpdate()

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

    // MARK: - Updates

    /// When the panel was last opened or closed, or a command in the run box ended.
    private var lastUse = Date()

    /// Nobody would notice a restart, and nothing would be lost by it: the panel has been
    /// closed for a minute, nothing runs, is typed or waits for an answer, and output in the
    /// run box has been there for half an hour. What is new in the app and can be
    /// interrupted belongs here.
    private var isQuiet: Bool {
        guard !state.isExpanded, alertCenter.isIdle, notchController?.isMoving == false, NSApp.modalWindow == nil,
              quickRun.runningCount == 0, quickRun.command.isEmpty, agents.approvals.isEmpty,
              worktrees.busy == nil, worktrees.draft == nil, bookmarks.draft == nil else { return false }
        var delay: TimeInterval = quickRun.runs.isEmpty ? 60 : 30 * 60
        #if DEBUG
        if let test = UserDefaults.standard.string(forKey: "updateQuietDelay").flatMap(Double.init) { delay = test }
        #endif
        return Date().timeIntervalSince(lastUse) >= delay
    }

    private var handover: Handover {
        Handover(
            commands: commands.records.map { Handover.Command(event: $0.event, stoppedByApp: $0.event.stoppedByApp) },
            env: commands.latestEnv, agents: agents.sessions, folder: quickRun.folder, opensAtLogin: SMAppService.mainApp.status == .enabled
        )
    }

    /// Started by an update (see UpdateRelaunch): says how it went, once the notch is there.
    private func noteUpdate() {
        func value(after flag: String) -> String? {
            CommandLine.arguments.firstIndex(of: flag).flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }
        }
        let alert: FlashAlert
        if value(after: UpdateRelaunch.updatedFlag) != nil {
            UpdateRelaunch.confirm()
            alert = FlashAlertFactory.updatedAlert(to: updates.currentText)
        } else if let version = value(after: UpdateRelaunch.undoneFlag) {
            updates.didNotStart(version)
            alert = FlashAlertFactory.updateUndoneAlert(version, current: updates.currentText)
        } else {
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.alertCenter.post(alert) }
    }

    // MARK: - The run box

    private func wireQuickRun() {
        quickRun.bookmarks = { [weak self] in
            (self?.bookmarks.bookmarks ?? []).filter { !$0.requiresTerminalReview }.map {
                CommandSuggestion(command: $0.command, name: $0.name, folder: $0.directory ?? NSHomeDirectory(), isBookmark: true)
            }
        }
        quickRun.recent = { [weak self] in
            (self?.commands.records ?? []).filter { !$0.requiresTerminalReview }.map {
                CommandSuggestion(command: $0.event.command, folder: $0.event.cwd)
            }
        }
        quickRun.places = { [weak self] in self?.runPlaces() ?? [] }
        quickRun.isBookmarked = { [weak self] command, folder in self?.bookmarks.has(command, in: folder) ?? false }
        quickRun.saveBookmark = { [weak self] command, folder in
            self?.bookmarks.add(command: command, name: "", directory: folder == NSHomeDirectory() ? "" : folder)
        }
        quickRun.showBookmarks = { [weak self] in self?.state.jump(to: .bookmarks) }
        // A bookmark's Run starts it here, and its row shows while it runs.
        quickRun.onRunningChange = { [weak self] in self?.bookmarks.runningChanged($0) }
        bookmarks.runHere = { [weak self] in self?.quickRun.run($0.command, in: $0.folder) }
        bookmarks.showHere = { [weak self] in self?.quickRun.showOutput($0.command, in: $0.folder) }
        bookmarks.stopHere = { [weak self] in self?.quickRun.stop($0.command, in: $0.folder) }
        quickRun.onClusterRefusal = { [weak self] in self?.bookmarks.clusterChangeFound($0) }
        // Listed like a command from a shell; a toast only when nobody sees the result.
        quickRun.onFinished = { [weak self] event in
            guard let self else { return }
            self.commands.record(event)
            self.lastUse = Date()
            if !self.state.isExpanded { self.commandFinished(event) }
        }
        quickRun.prepare = { HookInstaller.installGuard() }
        quickRun.isVisible = { [weak self] in self?.state.isExpanded ?? false }
        quickRun.showPanel = { [weak self] in
            self?.state.expand()
            self?.notchController?.focusPanel()
        }
    }

    /// The home folder, the folders commands last ran in, then the worktrees last used.
    private func runPlaces() -> [QuickRunStore.Place] {
        let recent = (commands.records.compactMap(\.event.cwd) + bookmarks.bookmarks.compactMap(\.directory)).prefix(40)
            .map { QuickRunStore.Place(title: Formatting.shortenPath($0), path: $0, kind: .recent) }
        let trees = worktrees.repos.flatMap { repo in repo.folders.map { (repo, $0) } }
            .sorted { ($0.1.lastUsed ?? .distantPast) > ($1.1.lastUsed ?? .distantPast) }.prefix(8)
            .map { QuickRunStore.Place(title: "\($0.1.title) · \($0.0.name)", path: $0.1.path, kind: .worktree) }
        // A worktree keeps its branch name, also when a command ran in it.
        let treePaths = Set(trees.map(\.path))
        var seen: Set<String> = []
        let folders = recent.filter { !treePaths.contains($0.path) && seen.insert($0.path).inserted }.prefix(6)
        return [QuickRunStore.Place(title: "Home", path: NSHomeDirectory(), kind: .home)] + folders + trees
    }

    @objc private func openRunBox() {
        quickRun.open()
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

    /// Opens the panel at what a toast is about; the toast has been seen then.
    private func showPanel(for alert: FlashAlert) {
        // Commands left over show at the top of the panel.
        if alert.id == leftOverAlert { state.expand() } else { state.expand(tab: alert.targetTab) }
        alertCenter.dismissCurrent(acknowledge: true)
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

    /// The welcome's steps, done with the menu's own dialogs.
    private func configureWelcome(isNewInstall: Bool) {
        welcome.hasZshHook = { ZshrcEditor.state(of: ZshrcSetupFlow.zshrcPath) == .setUp }
        welcome.opensAtLogin = { Bundle.main.bundleIdentifier == nil ? nil : SMAppService.mainApp.status == .enabled }
        welcome.agents = { [weak self] in
            guard let self else { return [] }
            self.agents.refreshConnections()
            return self.agents.installed.map { ($0, self.agents.connected.contains($0)) }
        }
        welcome.perform = { [weak self] kind in
            switch kind {
            case .zshHook: ZshrcSetupFlow.setUp()
            case .openAtLogin:
                if SMAppService.mainApp.status != .enabled { self?.toggleLaunchAtLogin() }
            case .agent(let agent):
                AgentConnectFlow.connect(agent)
                self?.agents.refreshConnections()
            }
        }
        welcome.begin(isNewInstall: isNewInstall)
    }

    private func showNotchWhenReady(_ controller: NotchWindowController) {
        var shown = false
        let show = { [weak controller, weak self] in
            guard !shown else { return }
            shown = true
            controller?.show()
            // A new install opens once, with its welcome. The keyboard stays where it is.
            if self?.welcome.opensPanel == true { self?.state.expand() }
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
        // Quit right after an update: it did start.
        UpdateRelaunch.confirmNow()
        commands.stop()
        ports.stop()
        containers.stop()
        kube.stop()
        aws.stop()
        disk.stop()
        // Waiting agents get no decision, so they ask in their terminals.
        agents.stop()
        worktrees.stop()
        quickRun.shutDown()
        updates.stop()
    }

    /// Ended from outside (`kill`, `pkill`) it quits as from its menu, so no command of the
    /// run box is left behind.
    private func quitOnTermination() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        termination = source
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
            let update = makeItem(updates.phase == .ready ? "Restart to Update to \(release.version)" : "Update to \(release.version)…", action: #selector(installUpdateFromMenu))
            update.toolTip = UpdatesStore.installNote
            menu.addItem(update)
            menu.addItem(.separator())
        }
        menu.addItem(open)
        menu.addItem(makeItem("Run Command…", action: #selector(openRunBox)))
        menu.addItem(makePositionItem())
        if ZshrcEditor.state(of: ZshrcSetupFlow.zshrcPath) == .setUp {
            menu.addItem(makeItem("Remove zsh Hook from ~/.zshrc…", action: #selector(removeZshHook)))
        } else {
            menu.addItem(makeItem("Set Up zsh Hook…", action: #selector(setUpZshHook)))
        }
        menu.addItem(makeItem("Copy zsh Hook Setup", action: #selector(copyHookSetup)))
        menu.addItem(makeAgentsItem())
        if worktrees.git != nil { menu.addItem(makeWorktreeItem()) }
        menu.addItem(makeItem("Check for Updates…", action: #selector(checkForUpdates)))
        let automatic = makeItem("Check for Updates Automatically", action: #selector(toggleAutomaticUpdates))
        automatic.state = updates.automatic ? .on : .off
        automatic.toolTip = "Asks GitHub for the newest version a minute after launch and every 6 hours. Nothing about you or your Mac is sent."
        menu.addItem(automatic)
        let installs = makeItem("Install Updates Automatically", action: #selector(toggleInstallingUpdates))
        installs.state = updates.installsItself && updates.automatic ? .on : .off
        installs.toolTip = "Downloads a new version, checks it and restarts the app when you are not using it. Off: a toast offers it."
        if !updates.automatic { installs.action = nil }
        menu.addItem(installs)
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

    /// "Position": the notch, the top center of a screen without one, or the middle of an
    /// edge. Dragging the widget does the same and more; this is for the keyboard, and to get
    /// back to the notch.
    private func makePositionItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Position", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let current = notchController?.shownPlace
        for (title, place) in notchController?.choices ?? [] {
            let entry = makeItem(title, action: #selector(moveWidget(_:)))
            entry.representedObject = place.text
            entry.state = current?.isSameEdge(as: place) == true ? .on : .off
            submenu.addItem(entry)
        }
        submenu.addItem(.separator())
        submenu.addItem(makeInfoItem("Or drag it there, along any edge"))
        item.submenu = submenu
        return item
    }

    @objc private func moveWidget(_ sender: NSMenuItem) {
        guard let place = (sender.representedObject as? String).flatMap(WidgetPlace.init(text:)) else { return }
        notchController?.move(to: place)
    }

    /// "New Worktree" with the repositories agents, servers and commands ran in: the way
    /// to a first worktree, since the section shows only once there is one.
    private func makeWorktreeItem() -> NSMenuItem {
        let item = NSMenuItem(title: "New Worktree", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let repos = worktrees.known.map { (name: WorktreeRepo.name(commonDirectory: $0), path: $0) }
            .sorted { $0.name.lowercased() < $1.name.lowercased() }
        for repo in repos.prefix(20) {
            let entry = makeItem("\(repo.name)…", action: #selector(newWorktree(_:)))
            entry.representedObject = repo.path
            entry.toolTip = Formatting.shortenPath((repo.path as NSString).deletingLastPathComponent)
            submenu.addItem(entry)
        }
        if repos.isEmpty { submenu.addItem(makeInfoItem("Repositories show up here once an agent, a server or a command ran in them")) }
        item.submenu = submenu
        return item
    }

    @objc private func newWorktree(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        worktrees.startDraft(commonDirectory: path)
    }

    @objc private func checkForUpdates() {
        updates.checkFromMenu { [weak self] in self?.installUpdateFromMenu() }
    }

    @objc private func toggleAutomaticUpdates() {
        updates.automatic.toggle()
    }

    @objc private func toggleInstallingUpdates() {
        updates.installsItself.toggle()
    }

    /// The panel's first row shows the progress. When a restart would stop commands, it
    /// says so there, and only its button restarts.
    @objc private func installUpdateFromMenu() {
        if updates.phase != .ready || updates.whatWouldStop() == nil { updates.install() }
        state.expand()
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
            AppDialog.inform("Could not change Launch at Login", error.localizedDescription)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
