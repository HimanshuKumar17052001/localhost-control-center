import AppKit
import LCCCore
import SwiftUI

/// What runs in a worktree now: agents by their folder, servers by the folder they
/// listen from.
struct WorktreeActivity {
    var agents: [AgentSession] = []
    var ports: [ListeningPort] = []

    var isEmpty: Bool { agents.isEmpty && ports.isEmpty }
    /// Without the passing ports tools open for themselves (macOS gives those out from 49152).
    var serverPorts: [UInt16] { ports.map(\.port).filter { $0 < 49_152 }.sorted() }

    /// By worktree path; only the ones where something runs.
    @MainActor
    static func all(worktrees: WorktreesStore, agents: AgentsStore, ports: PortsStore) -> [String: WorktreeActivity] {
        var all: [String: WorktreeActivity] = [:]
        for session in agents.sessions where !session.state.isOver {
            if let path = session.cwd.flatMap(worktrees.owner) { all[path, default: WorktreeActivity()].agents.append(session) }
        }
        var seen: Set<UInt16> = []
        for port in ports.plainPorts where seen.insert(port.port).inserted {
            // The book's entry is this process only while it has the same name.
            guard let holder = ports.book.holders[port.port], holder.processName == port.processName else { continue }
            if let path = holder.cwd.flatMap(worktrees.owner) { all[path, default: WorktreeActivity()].ports.append(port) }
        }
        return all
    }

    /// For the rule that nothing is removed while in use: "Claude Code", "node on port 3000".
    var names: [String] { agents.map(\.agent.displayName) + ports.map { "\($0.processName) on port \($0.port)" } }
}

/// The worktrees of the repositories in use: the branch, what is not committed or
/// pushed, and which ports and agents run in each.
struct WorktreesSection: View {
    @ObservedObject var worktrees: WorktreesStore
    @ObservedObject var agents: AgentsStore
    @ObservedObject var ports: PortsStore
    /// Run Command Here opens its box at the worktree's folder. Not observed.
    let quickRun: QuickRunStore
    /// Closed when another app comes forward: the user is going there.
    let state: NotchState

    /// Refresh shows a checkmark for a moment, as in Agents.
    @State private var refreshed = false

    private struct Item: Identifiable {
        let worktree: GitWorktree
        let repo: WorktreeRepo
        let activity: WorktreeActivity
        var id: String { worktree.path }
    }

    /// The ones in use first, then the last used.
    private var items: [Item] {
        let activity = WorktreeActivity.all(worktrees: worktrees, agents: agents, ports: ports)
        let all = worktrees.repos.flatMap { repo in
            repo.folders.map { Item(worktree: $0, repo: repo, activity: activity[$0.path] ?? WorktreeActivity()) }
        }.sorted { ($0.worktree.lastUsed ?? .distantPast) > ($1.worktree.lastUsed ?? .distantPast) }
        return all.filter { !$0.activity.isEmpty } + all.filter(\.activity.isEmpty)
    }

    var body: some View {
        let items = items
        PanelSection(tab: .worktrees, title: "Worktrees", count: items.isEmpty ? nil : String(items.count), headerActions: [
            RowCommand(title: "New worktree") { showNewMenu() },
            RowCommand(title: "Refresh worktrees") { worktrees.refreshNow() },
        ]) {
            HStack(spacing: 0) {
                IconButton(symbol: refreshed ? "checkmark" : "arrow.clockwise", help: "Refresh: read the worktrees and their status again",
                           tint: refreshed ? NotchStyle.success : NotchStyle.secondaryText) {
                    worktrees.refreshNow()
                    refreshed = true
                }
                IconButton(symbol: "plus", help: "New worktree") { showNewMenu() }
            }
            .task(id: refreshed) {
                guard refreshed else { return }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if !Task.isCancelled { refreshed = false }
            }
        } content: {
            VStack(spacing: 0) {
                if let notice = worktrees.notice {
                    Banner(text: notice.text, color: notice.isProblem ? NotchStyle.failure : NotchStyle.info) { worktrees.notice = nil }
                }
                if let draft = worktrees.draft {
                    NewWorktreeForm(draft: draft, worktrees: worktrees).id(draft.token)
                } else if let busy = worktrees.busy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).frame(width: 16)
                        Text(busy).font(PanelFont.title).foregroundColor(NotchStyle.secondaryText).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                    }
                    .panelRow(hovered: false)
                }
                LimitedList(items: items, limit: 4) { item in
                    WorktreeRow(
                        worktree: item.worktree, repoName: worktrees.repos.count > 1 ? item.repo.name : nil, status: worktrees.statuses[item.worktree.path],
                        mergedInto: worktrees.merged[item.worktree.path], activity: item.activity,
                        isBusy: worktrees.busy != nil,
                        onOpen: { open(item.worktree, in: $0) },
                        onFinder: {
                            worktrees.showInFinder(item.worktree)
                            state.collapse()
                        },
                        onShowAgent: { if agents.showHost(of: $0.id) { state.collapse() } },
                        onRun: { quickRun.open(folder: item.worktree.path) },
                        onLock: { locked in Task { await worktrees.setLocked(locked, item.worktree, in: item.repo) } },
                        onNew: { worktrees.startDraft(commonDirectory: item.repo.commonDirectory, start: item.worktree.branch ?? item.worktree.head) },
                        onRemove: { worktrees.remove(item.worktree, in: item.repo) }
                    )
                    .onAppear { worktrees.rowAppeared(item.worktree.path) }
                    .onDisappear { worktrees.rowDisappeared(item.worktree.path) }
                }
                let gone = worktrees.repos.reduce(0) { $0 + $1.gone.count }
                if gone > 0 {
                    CompactNote(symbol: "questionmark.folder", text: gone == 1 ? "1 folder is gone" : "\(gone) folders are gone", detail: gone == 1 ? "Git still lists its worktree" : "Git still lists their worktrees") {
                        // After this click is handled: the dialog runs its own loop.
                        Button("Clean Up") { DispatchQueue.main.async { Task { await worktrees.forgetGone(in: worktrees.repos) } } }
                            .buttonStyle(QuietButtonStyle())
                            .disabled(worktrees.busy != nil)
                            .help("Have git forget them. No file and no branch is deleted.")
                    }
                }
            }
        }
    }

    private func open(_ worktree: GitWorktree, in app: FolderApp) {
        worktrees.open(worktree, in: app)
        if worktrees.notice == nil { state.collapse() }
    }

    /// One repository: its form opens at once. More: a menu asks which.
    private func showNewMenu() {
        let repos = worktrees.repos
        if repos.count == 1 {
            worktrees.startDraft(commonDirectory: repos[0].commonDirectory)
            return
        }
        let menu = ClosureMenu()
        menu.addHeader("New Worktree In")
        for repo in repos {
            menu.add(repo.name, checked: false, enabled: true) { worktrees.startDraft(commonDirectory: repo.commonDirectory) }
        }
        menu.popUpAtMouse()
    }
}

private struct WorktreeRow: View {
    let worktree: GitWorktree
    /// Nil when every row is from the same repository.
    let repoName: String?
    let status: WorktreeStatus?
    let mergedInto: String?
    let activity: WorktreeActivity
    /// A worktree is being made or removed; another has to wait.
    let isBusy: Bool
    let onOpen: (FolderApp) -> Void
    let onFinder: () -> Void
    let onShowAgent: (AgentSession) -> Void
    let onRun: () -> Void
    let onLock: (Bool) -> Void
    let onNew: () -> Void
    let onRemove: () -> Void
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared

    private var revealed: Bool { isHovered || keyboard.reveals(focus) }
    private var folder: String { Formatting.shortenPath(worktree.path) }

    /// Green while something runs there, amber while an agent there waits for the user.
    private var dot: Color? {
        if activity.agents.contains(where: \.state.needsAttention) { return NotchStyle.warning }
        return activity.isEmpty ? nil : NotchStyle.success
    }

    /// "3 uncommitted, 1 to push", "Merged into main", "No branch"; nil when there is
    /// nothing to say. A merged branch has nothing left to push or pull.
    private var statusText: String? {
        var status = status
        if mergedInto != nil {
            status?.ahead = nil
            status?.behind = nil
        }
        let parts = [worktree.branch == nil ? "No branch" : mergedInto.map { "Merged into \($0)" }, status?.summary].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// ":3000 :5173", at most two.
    private var portsText: String? {
        let ports = activity.serverPorts
        guard !ports.isEmpty else { return nil }
        let shown = ports.prefix(2).map { ":\($0)" }.joined(separator: " ")
        return ports.count > 2 ? "\(shown) +\(ports.count - 2)" : shown
    }

    /// "3 days": how long nothing has happened there, which says what may be cleaned up.
    private var ageText: String? {
        guard activity.isEmpty, let seconds = worktree.lastUsed.map({ Date().timeIntervalSince($0) }) else { return nil }
        return seconds < 60 ? "Just now" : Formatting.formatAge(seconds)
    }

    private var agentText: String? {
        guard let first = activity.agents.first else {
            // Something only with passing ports: say what it is, so the dot has a reason.
            return activity.serverPorts.isEmpty ? activity.ports.first?.processName : nil
        }
        return activity.agents.count == 1 ? first.agent.displayName : "\(activity.agents.count) agents"
    }

    var body: some View {
        HStack(spacing: 8) {
            if let dot { StatusDot(color: dot) } else { RowIcon(symbol: "arrow.triangle.branch") }
            RowText {
                Text(worktree.title).font(PanelFont.titleBold).foregroundColor(NotchStyle.primaryText).truncationMode(.middle).layoutPriority(1)
                if let repoName { Text(repoName).font(PanelFont.title).foregroundColor(NotchStyle.secondaryText) }
                if worktree.lockReason != nil {
                    Image(systemName: "lock.fill").font(.system(size: 10)).foregroundColor(NotchStyle.secondaryText)
                }
            } detail: {
                if let statusText {
                    Text(statusText).foregroundColor(status?.conflicts ?? 0 > 0 ? NotchStyle.failure : NotchStyle.secondaryText).truncationMode(.tail)
                } else {
                    Text(folder).truncationMode(.middle)
                }
            }
            .help([folder, statusText, worktree.lockReason.map { $0.isEmpty ? "Locked" : "Locked: \($0)" }].compactMap { $0 }.joined(separator: " · "))
            Spacer(minLength: 4)
            if revealed {
                actions
            } else {
                VStack(alignment: .trailing, spacing: 0) {
                    if let portsText { Text(portsText).font(PanelFont.detailCode).foregroundColor(NotchStyle.primaryText) }
                    if let note = agentText ?? ageText { Text(note).font(PanelFont.detail).foregroundColor(NotchStyle.secondaryText) }
                }
                .lineLimit(1)
                .fixedSize()
            }
        }
        .panelRow(hovered: revealed)
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        .onCopyKey { Clipboard.copy(worktree.path) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(["Worktree", worktree.title, repoName].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(accessibilityDetail)
        .rowCommands(worktree.title, commands)
    }

    @ViewBuilder
    private var actions: some View {
        if let app = FolderOpener.preferred(FolderOpener.apps) {
            RowAction(symbol: "arrow.up.forward.app", label: app.name, tint: NotchStyle.info,
                      help: "Open \(folder) in \(app.name). The menu has your other apps.", rowHovered: true) { onOpen(app) }
                .focused($focus, equals: .action(0))
        }
        if canRemove {
            // Asks first, and refuses while anything could be lost.
            IconButton(symbol: "trash", help: "Remove this worktree: its folder moves to the Trash") { DispatchQueue.main.async(execute: onRemove) }
                .focused($focus, equals: .action(1))
        }
        IconButton(symbol: "ellipsis", help: "Open elsewhere, run a command, copy, new worktree or lock", action: showMenu)
            .focused($focus, equals: .action(2))
    }

    private var isLocked: Bool { worktree.lockReason != nil }
    private var canRemove: Bool { !worktree.isMain && !isBusy }

    /// The same list as the menu, for VoiceOver and the keyboard.
    private var commands: [RowCommand] {
        var list = activity.agents.compactMap { session in
            session.host.map { host in RowCommand(title: "Show \(session.agent.displayName) in \(host.name)") { onShowAgent(session) } }
        }
        list += FolderOpener.apps.map { app in RowCommand(title: "Open in \(app.name)") { onOpen(app) } }
        list.append(RowCommand(title: "Show in Finder", action: onFinder))
        list.append(RowCommand(title: "Run a command here", action: onRun))
        list.append(RowCommand(title: "Copy path") { Clipboard.copy(worktree.path) })
        if let branch = worktree.branch { list.append(RowCommand(title: "Copy branch name") { Clipboard.copy(branch) }) }
        if !isBusy { list.append(RowCommand(title: "New worktree from \(worktree.title)", action: onNew)) }
        if !worktree.isMain { list.append(RowCommand(title: isLocked ? "Unlock" : "Lock") { onLock(!isLocked) }) }
        if canRemove { list.append(RowCommand(title: "Remove worktree", risky: true, action: onRemove)) }
        return list
    }

    private func showMenu() {
        let menu = ClosureMenu()
        menu.addHeader([worktree.title, repoName].compactMap { $0 }.joined(separator: " · "))
        for session in activity.agents {
            guard let host = session.host else { continue }
            menu.add("Show \(session.agent.displayName) in \(host.name)", checked: false, enabled: true) { onShowAgent(session) }
        }
        for port in activity.serverPorts.prefix(5) {
            menu.add("Open localhost:\(String(port)) in Browser", checked: false, enabled: true) {
                if let url = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(url) }
            }
        }
        if activity.agents.contains(where: { $0.host != nil }) || !activity.serverPorts.isEmpty { menu.addSeparator() }
        let apps = FolderOpener.apps
        let preferred = FolderOpener.preferred(apps)
        for app in apps { menu.add("Open in \(app.name)", checked: app == preferred, enabled: true) { onOpen(app) } }
        menu.add("Show in Finder", checked: false, enabled: true, action: onFinder)
        menu.add("Run Command Here…", checked: false, enabled: true, action: onRun)
        menu.addSeparator()
        menu.add("Copy Path", checked: false, enabled: true) { Clipboard.copy(worktree.path) }
        menu.add("Copy Branch Name", checked: false, enabled: worktree.branch != nil) { Clipboard.copy(worktree.branch ?? "") }
        menu.addSeparator()
        menu.add("New Worktree from \(worktree.title)…", checked: false, enabled: !isBusy, action: onNew)
        // Locked: no cleanup takes it, git's own included.
        menu.add(isLocked ? "Unlock" : "Lock (Keep from Cleanup)", checked: false, enabled: !worktree.isMain && !isBusy) { onLock(!isLocked) }
        // After the menu has closed: the dialog runs its own loop.
        menu.add("Remove Worktree…", checked: false, enabled: canRemove) { DispatchQueue.main.async(execute: onRemove) }
        menu.popUpAtMouse()
    }

    private var accessibilityDetail: String {
        var parts = [statusText, portsText.map { "ports \($0)" }, ageText.map { "last used \($0) ago" }]
        parts += activity.agents.map { "\($0.agent.displayName) \($0.state.label.lowercased())" }
        if worktree.lockReason != nil { parts.append("locked") }
        parts.append(folder)
        return parts.compactMap { $0 }.joined(separator: ", ")
    }
}

/// A branch, where it starts and the folder it goes in. Return creates, Esc cancels. A
/// branch that already exists is checked out as it is.
private struct NewWorktreeForm: View {
    let draft: WorktreesStore.Draft
    @ObservedObject var worktrees: WorktreesStore
    @State private var branch = ""
    @State private var start: String
    @State private var folder = ""
    /// The folder follows the branch name until the user types one.
    @State private var typedFolder = false
    @State private var branches: [String] = []
    /// Ignored files the new folder would be without, and whether to bring them.
    @State private var files: [String] = []
    @State private var copiesFiles = true
    @State private var problem: String?
    @State private var isCreating = false
    @FocusState private var focused: Field?

    private enum Field { case branch, folder }

    init(draft: WorktreesStore.Draft, worktrees: WorktreesStore) {
        self.draft = draft
        self.worktrees = worktrees
        _start = State(initialValue: draft.start)
    }

    /// ".env and web/.env.local", ".env, a.key and 3 more".
    private var filesText: String {
        files.count > 2 ? "\(files[0]), \(files[1]) and \(files.count - 2) more" : files.joined(separator: " and ")
    }

    private var exists: Bool { branches.contains(branch) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("New worktree in \(draft.repo.name)").font(PanelFont.titleBold).foregroundColor(NotchStyle.primaryText).lineLimit(1)
                Spacer(minLength: 4)
                Button { showStartMenu() } label: {
                    HStack(spacing: 3) {
                        Text(exists ? "Existing branch" : "From \(start.count == 40 ? String(start.prefix(7)) : start)").lineLimit(1).truncationMode(.middle)
                        if !exists { Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)) }
                    }
                }
                .buttonStyle(QuietButtonStyle())
                .disabled(exists || branches.isEmpty)
                .help(exists ? "This branch is already there; the worktree checks it out" : "The new branch starts here")
            }
            .frame(height: 24)
            field("Branch, such as feat/login", text: $branch, field: .branch)
            field("Folder", text: Binding(get: { folder }, set: { folder = $0; typedFolder = !$0.isEmpty }), field: .folder)
            if !files.isEmpty {
                Toggle(isOn: $copiesFiles) {
                    Text("Copy \(filesText)").font(PanelFont.detail).foregroundColor(NotchStyle.primaryText).lineLimit(1).truncationMode(.middle)
                }
                .toggleStyle(.checkbox)
                .frame(height: 22)
                .help("Git ignores these, so a new worktree starts without them: \(files.joined(separator: ", "))")
            }
            HStack(spacing: 8) {
                if let problem {
                    Text(problem)
                        .font(PanelFont.detail)
                        .foregroundColor(NotchStyle.failure)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if isCreating {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Cancel") { worktrees.draft = nil }.buttonStyle(QuietButtonStyle())
                    RowAction(symbol: "checkmark", label: "Create", tint: NotchStyle.info, help: "Make the branch and its folder", rowHovered: true, action: create)
                }
            }
            .frame(minHeight: 24)
        }
        .disabled(isCreating)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous).fill(NotchStyle.hoverFill))
        .reportsRowFrame()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("New worktree")
        .onAppear { focused = .branch }
        .task { branches = await worktrees.branches(of: draft.repo) }
        .task { files = await worktrees.filesToCopy(in: draft.repo) }
        .onChange(of: branch) { name in
            problem = nil
            guard !typedFolder else { return }
            folder = name.isEmpty ? "" : Formatting.shortenPath(NewWorktree.folder(for: name, in: draft.repo))
        }
    }

    private func field(_ placeholder: String, text: Binding<String>, field: Field) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(PanelFont.code)
            .foregroundColor(NotchStyle.primaryText)
            .focused($focused, equals: field)
            .onSubmit(create)
            .onExitCommand { worktrees.draft = nil }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(ControlShape.shape.fill(Color.white.opacity(0.08)))
    }

    private func showStartMenu() {
        let menu = ClosureMenu()
        menu.addHeader("Start From")
        for name in branches { menu.add(name, checked: name == start, enabled: true) { start = name } }
        menu.popUpAtMouse()
    }

    private func create() {
        guard !isCreating else { return }
        isCreating = true
        Task {
            problem = await worktrees.create(branch: branch, folder: folder, start: start, files: copiesFiles ? files : [], in: draft.repo)
            isCreating = false
        }
    }
}
