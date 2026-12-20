import AppKit
import LCCCore
import SwiftUI

/// Jump links, then every section stacked in one scroll view, so the panel is
/// never mostly empty. The visible part ends at a row edge and a footer says how
/// many rows are below. The panel reports its height so the window fits it.
struct PanelView: View {
    /// Not observed: opening and closing the panel must not re-render its content
    /// (that would commit a new layer tree in the middle of the motion). Scroll
    /// requests arrive through `onReceive`; only the Commands section follows
    /// `isExpanded`, for its info button.
    let state: NotchState
    @ObservedObject var alerts: AlertCenter
    @ObservedObject var ports: PortsStore
    @ObservedObject var containers: ContainersStore
    @ObservedObject var commands: CommandsStore
    @ObservedObject var bookmarks: BookmarksStore
    @ObservedObject var kube: KubeStore
    @ObservedObject var aws: AWSStore
    @ObservedObject var disk: DiskStore
    @ObservedObject var agents: AgentsStore
    @ObservedObject var worktrees: WorktreesStore
    /// Not observed here: the box redraws itself, so output never redraws the panel.
    let quickRun: QuickRunStore
    @State private var showsRunBox = false
    /// Away from the notch there is no strip to drag the panel by.
    @State private var showsGrabber = false
    @State private var heightLimit = CGFloat.infinity
    /// Commands the run box runs now; they go on while it is closed.
    @State private var runsCommands = false
    /// Commands left running when the app quit unexpectedly, shown in the box.
    @State private var hasLeftOver = false
    @ObservedObject var updates: UpdatesStore
    @ObservedObject var welcome: WelcomeStore
    /// Called with the height the content needs below the neck.
    var onHeightChange: (CGFloat) -> Void
    /// Opens the menu bar item's menu from the panel, for when macOS hides the item
    /// behind the notch on a full menu bar.
    var onShowMenu: (() -> Void)?

    @State private var headerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var rows: [RowMetric] = []

    /// Lets a row that Tab focused scroll itself into view.
    @State private var revealer = RowRevealer()
    private static let endID = "panel.end"
    private static let runID = "panel.run"
    private static let footerHeight: CGFloat = 24
    private static let bottomPadding: CGFloat = 6

    private var showsContext: Bool { kube.current != nil || aws.status != nil }

    /// Agents only with a session, a prompt or a connected agent.
    private var showsAgents: Bool { !agents.sessions.isEmpty || !agents.approvals.isEmpty || !agents.connected.isEmpty }

    private var isScrollable: Bool { contentHeight > maxViewportHeight + 0.5 }

    /// Less on a small screen, so the footer is never past its edge.
    private var maxViewportHeight: CGFloat {
        min(NotchLayout.maxViewportHeight, heightLimit - headerHeight - PanelView.footerHeight - PanelView.bottomPadding)
    }

    /// All of the content, or up to the last row edge that fits.
    private var viewportHeight: CGFloat {
        guard isScrollable else { return contentHeight }
        let edges = rows.map(\.contentMaxY).filter { $0 <= maxViewportHeight }
        return (edges.max() ?? maxViewportHeight) + 1
    }

    /// A row is cut by the top edge (scrolled), so the top fades.
    private var atTop: Bool { !rows.contains { $0.viewportMinY < -1 && $0.viewportMaxY > 1 } }

    /// A row is cut by the bottom edge, so the bottom fades. At rest the visible part
    /// ends on a row edge, nothing is cut, and the footer counts what is below.
    private var moreBelow: Bool { rows.contains { $0.viewportMinY < viewportHeight - 1 && $0.viewportMaxY > viewportHeight + 1 } }

    private var hiddenBelow: Int {
        rows.filter { $0.viewportMinY >= viewportHeight - 1 }.count
    }

    private var totalHeight: CGFloat {
        ceil(headerHeight + viewportHeight + (isScrollable ? PanelView.footerHeight : 0) + PanelView.bottomPadding)
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                header
                    .background(GeometryReader { Color.clear.preference(key: HeaderHeightKey.self, value: $0.size.height) })

                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if welcome.isShowing {
                            WelcomeSection(welcome: welcome)
                        }
                        if showsRunBox {
                            RunBox(store: quickRun).id(PanelView.runID)
                        }
                        if let release = updates.available {
                            UpdateNote(release: release, updates: updates)
                        }
                        if showsAgents {
                            AgentsSection(agents: agents, state: state).id(PanelTab.agents)
                        }
                        if showsContext {
                            ContextSection(kube: kube, aws: aws).id(PanelTab.context)
                        }
                        if worktrees.isShown {
                            WorktreesSection(worktrees: worktrees, agents: agents, ports: ports, quickRun: quickRun, state: state).id(PanelTab.worktrees)
                        }
                        PortsSection(ports: ports, containers: containers).id(PanelTab.ports)
                        ContainersSection(containers: containers).id(PanelTab.containers)
                        CommandsSection(commands: commands, bookmarks: bookmarks, state: state, revealEnd: {
                            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(PanelView.endID, anchor: .bottom) }
                        })
                        .id(PanelTab.commands)
                        BookmarksSection(bookmarks: bookmarks, state: state).id(PanelTab.bookmarks)
                        if disk.showsLow {
                            DiskSection(disk: disk).id(PanelTab.disk)
                        }
                        Color.clear.frame(height: 0).id(PanelView.endID)
                    }
                    .padding(.horizontal, 8)
                    .coordinateSpace(name: PanelSpace.content)
                    .background(GeometryReader { Color.clear.preference(key: ContentHeightKey.self, value: $0.size.height) })
                }
                .coordinateSpace(name: PanelSpace.viewport)
                .scrollIndicators(isScrollable ? .visible : .hidden)
                .frame(height: viewportHeight)
                // Rows cut by a scrolled edge fade out instead of ending mid-row.
                .mask(EdgeFade(top: isScrollable && !atTop, bottom: isScrollable && moreBelow))
                .onPreferenceChange(RowMetricsKey.self) { rows = $0 }
                // Every row reads the revealer, so a row that Tab focuses below the
                // visible part can scroll itself into view.
                .environment(\.rowRevealer, revealer)
                .onAppear {
                    // The smallest scroll that shows the whole row.
                    revealer.scroll = { id in
                        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) }
                    }
                }

                if isScrollable {
                    footer(proxy)
                }
            }
            .padding(.bottom, PanelView.bottomPadding)
            .onReceive(state.$panelHeightLimit.removeDuplicates()) { heightLimit = $0 }
            .onReceive(state.$edge.map { $0 != nil }.removeDuplicates()) { showsGrabber = $0 }
            .onReceive(quickRun.$isOpen.removeDuplicates()) { showsRunBox = $0 }
            .onReceive(quickRun.$runningCount.map { $0 > 0 }.removeDuplicates()) { runsCommands = $0 }
            .onReceive(quickRun.$leftOver.map { !$0.isEmpty }.removeDuplicates()) { hasLeftOver = $0 }
            // Asked for from a row further down: the box is at the top.
            .onReceive(quickRun.$focusRequest.dropFirst()) { _ in
                DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(PanelView.runID, anchor: .top) } }
            }
            .onReceive(state.$scrollRequest.removeDuplicates().dropFirst()) { request in
                guard let request else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(request.tab, anchor: .top) }
            }
        }
        .onPreferenceChange(HeaderHeightKey.self) { headerHeight = $0 }
        .onPreferenceChange(ContentHeightKey.self) { contentHeight = $0 }
        .onChange(of: totalHeight) { onHeightChange($0) }
        .onAppear { onHeightChange(totalHeight) }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 4) {
            if showsGrabber {
                Capsule().fill(Color.white.opacity(0.28)).frame(width: 36, height: 4)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 5)
                    .contentShape(Rectangle())
                    .help("Drag to move")
                    .accessibilityHidden(true)
            }
            PanelLinks(items: tabs.map { PanelLinks.Item(tab: $0, count: count(for: $0), dot: dot(for: $0)) }) { state.jump(to: $0) }
            // Room for the menu button on the right (20pt, 4pt from the edge, 6pt apart from
            // the links), the same on the left so the links stay centered under the notch.
            .padding(.horizontal, onShowMenu == nil ? 0 : 30)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                IconButton(symbol: "terminal", help: hasLeftOver ? "Commands from before the app quit still run" : runsCommands ? "Commands are running here" : "Run a command",
                           tint: showsRunBox ? NotchStyle.primaryText : NotchStyle.secondaryText) { quickRun.toggle() }
                    .overlay(alignment: .topTrailing) {
                        if (runsCommands || hasLeftOver) && !showsRunBox {
                            Circle().fill(hasLeftOver ? NotchStyle.warning : NotchStyle.success).frame(width: 6, height: 6).padding(3).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .padding(.leading, 4)
            }
            .overlay(alignment: .trailing) {
                if let onShowMenu {
                    IconButton(symbol: "ellipsis.circle", help: "Menu: Open Panel (⌃⌥⌘L), hook setup, sounds, Quit", action: onShowMenu)
                        .padding(.trailing, 4)
                }
            }
            .frame(height: 24)

            // An agent's prompt has its own card in Agents, with its buttons, and a new
            // version its own row.
            if let alert = alerts.current, alert.approvalID == nil, alert.kind != .update || updates.available == nil {
                Button {
                    state.jump(to: alert.targetTab)
                    alerts.dismissCurrent(acknowledge: true)
                } label: {
                    // A problem gets a tinted line; a success or a note is a quiet line
                    // with its glyph, since nothing needs doing.
                    HStack(spacing: 8) {
                        Image(systemName: alert.symbolName)
                            .font(PanelFont.glyph)
                            .foregroundColor(NotchStyle.color(for: alert.severity))
                        Text(alert.title)
                            .foregroundColor(alert.severity.isProblem ? NotchStyle.primaryText : NotchStyle.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text("Dismiss").foregroundColor(NotchStyle.secondaryText)
                    }
                    .font(PanelFont.detail)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous)
                            .fill(alert.severity.isProblem ? NotchStyle.color(for: alert.severity).opacity(0.16) : .clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(alert.detail ?? alert.title)
                .padding(.horizontal, 8)
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 2)
    }

    /// Context only with a context, Bookmarks only with a bookmark, Disk only while
    /// the disk is almost full.
    private var tabs: [PanelTab] {
        PanelTab.allCases.filter { tab in
            switch tab {
            case .agents: return showsAgents
            case .context: return showsContext
            case .worktrees: return worktrees.isShown
            case .bookmarks: return !bookmarks.bookmarks.isEmpty
            case .disk: return disk.showsLow
            case .ports, .containers, .commands: return true
            }
        }
    }

    private func footer(_ proxy: ScrollViewProxy) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.25)) {
                if hiddenBelow > 0 {
                    proxy.scrollTo(PanelView.endID, anchor: .bottom)
                } else {
                    proxy.scrollTo(tabs.first ?? .ports, anchor: .top)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: hiddenBelow > 0 ? "chevron.down" : "chevron.up")
                    .font(.system(size: 10, weight: .medium))
                Text(hiddenBelow > 0 ? "\(hiddenBelow) more below" : "Back to top")
            }
            .font(PanelFont.label)
            .foregroundColor(NotchStyle.secondaryText)
            .frame(maxWidth: .infinity)
            .frame(height: PanelView.footerHeight)
            .overlay(alignment: .top) {
                Rectangle().fill(NotchStyle.hairline).frame(height: 1).padding(.horizontal, 12)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The same numbers as the section headers and the collapsed notch.
    private func count(for tab: PanelTab) -> String? {
        switch tab {
        case .agents: return agents.sessions.isEmpty ? nil : String(agents.sessions.filter { !$0.state.isOver }.count)
        case .context: return nil
        case .worktrees: return String(worktrees.repos.reduce(0) { $0 + $1.folders.count })
        case .ports: return (ports.hasLoaded ? ports.ports.count : ports.lastKnownCount).map(String.init)
        case .containers: return containers.countsLabel
        case .commands: return String(commands.records.count)
        case .bookmarks: return String(bookmarks.bookmarks.count)
        case .disk: return disk.space?.percentLabel
        }
    }

    private func dot(for tab: PanelTab) -> Color? {
        switch tab {
        case .agents:
            if !agents.approvals.isEmpty { return NotchStyle.warning }
            return agents.needsAttention ? NotchStyle.failure : nil
        case .context:
            if kube.isProduction { return NotchStyle.failure }
            return aws.isExpiringSoon ? NotchStyle.warning : nil
        case .ports:
            return ports.stoppedTunnels.isEmpty ? nil : NotchStyle.warning
        case .containers:
            return containers.needsAttention ? NotchStyle.failure : nil
        // An agent that waits in a worktree shows on Agents.
        case .commands, .bookmarks, .worktrees:
            return nil
        case .disk:
            return NotchStyle.warning
        }
    }
}

/// The links at the top of the panel, one per section, in the room between the run and
/// the menu button. Names only (the counts are in the section headers). When they don't
/// fit, closer together, then with Bookmarks as its symbol, and then all of them as
/// symbols: half names and half symbols would be hard to read, and a row that is too
/// wide would push the menu button off the panel.
struct PanelLinks: View {
    struct Item: Identifiable {
        let tab: PanelTab
        var count: String?
        var dot: Color?
        var id: PanelTab { tab }
    }

    let items: [Item]
    let onJump: (PanelTab) -> Void
    /// Between the two buttons, 30pt on each side.
    static let room = NotchLayout.panelWidth - 60

    var body: some View {
        let all = Set(PanelTab.allCases)
        ViewThatFits(in: .horizontal) {
            row(gap: 12)
            row(gap: 8)
            row(gap: 6)
            row(gap: 6, symbols: [.bookmarks])
            row(gap: 16, symbols: all)
            row(gap: 10, symbols: all)
            row(gap: 4, symbols: all)
        }
    }

    func row(gap: CGFloat, symbols: Set<PanelTab> = []) -> some View {
        // No separators: a dot in this panel means a status.
        HStack(spacing: gap) {
            ForEach(items) { item in
                JumpLink(title: item.tab.title, count: item.count, dot: item.dot,
                         symbol: symbols.contains(item.tab) ? item.tab.symbolName : nil) { onJump(item.tab) }
            }
        }
        .fixedSize()
    }
}

/// A link that scrolls to its section: no selected state, underlined on hover.
private struct JumpLink: View {
    let title: String
    let count: String?
    let dot: Color?
    /// Shown instead of the title when the links are short of space.
    var symbol: String?
    let action: () -> Void
    @State private var isHovered = false

    /// Every link is its section's name. Only a section that needs you says more: its
    /// count in the status color (Agents waiting for an answer), or a status dot
    /// before the name when it has no count (Context on a production cluster).
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let dot, count == nil {
                    Circle().fill(dot).frame(width: 6, height: 6)
                }
                if let symbol {
                    Image(systemName: symbol)
                        .font(PanelFont.glyph)
                        .foregroundColor(isHovered ? NotchStyle.primaryText : NotchStyle.secondaryText)
                        .frame(minWidth: 16, minHeight: 20)
                        .accessibilityLabel(title)
                } else {
                    Text(title)
                        .font(PanelFont.label)
                        .foregroundColor(isHovered ? NotchStyle.primaryText : NotchStyle.secondaryText)
                        .underline(isHovered)
                }
                if let dot, let count {
                    Text(count)
                        .font(Font.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundColor(dot)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .help("Jump to \(title)")
    }
}

/// The first `limit` rows and a "Show all N" row.
struct LimitedList<Item: Identifiable, Row: View>: View {
    let items: [Item]
    var limit = 5
    @ViewBuilder var row: (Item) -> Row
    @State private var showsAll = false

    var body: some View {
        VStack(spacing: 0) {
            ForEach(showsAll ? items : Array(items.prefix(limit))) { item in
                row(item)
            }
            if items.count > limit {
                Button(showsAll ? "Show less" : "Show all \(items.count)") {
                    withAnimation(.easeOut(duration: 0.18)) { showsAll.toggle() }
                }
                .buttonStyle(QuietButtonStyle())
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .reportsRowFrame()
            }
        }
    }
}

/// Opaque in the middle, fading over 16pt at an edge that has more content beyond it.
private struct EdgeFade: View {
    let top: Bool
    let bottom: Bool

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(top ? 0 : 1), .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 16)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(bottom ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: 16)
        }
    }
}

private struct HeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A newer version is out: what it is, Update, and then how far it is.
private struct UpdateNote: View {
    let release: ReleaseInfo
    @ObservedObject var updates: UpdatesStore

    var body: some View {
        CompactNote(symbol: symbol, text: text, detail: detail, tint: tint) {
            HStack(spacing: 8) {
                switch updates.phase {
                case .idle:
                    Button("Notes") { NSWorkspace.shared.open(release.pageURL) }
                        .buttonStyle(QuietButtonStyle())
                        .help("Open the release page")
                    RowAction(symbol: "arrow.down.circle", label: "Update", tint: NotchStyle.info, help: UpdatesStore.installNote, rowHovered: true) { updates.install() }
                case .downloading(let share):
                    ProgressView(value: share).progressViewStyle(.linear).tint(NotchStyle.info).frame(width: 72)
                        .accessibilityLabel("Download, \(Int(share * 100)) percent")
                case .checking, .restarting:
                    ProgressView().controlSize(.small).frame(width: 24)
                case .ready:
                    RowAction(symbol: "arrow.clockwise", label: "Restart", tint: NotchStyle.info, help: "Opens version \(release.version) now", rowHovered: true) { updates.install() }
                case .failed:
                    Button("Download") { updates.openReleasePage() }
                        .buttonStyle(QuietButtonStyle())
                        .help("Open the release page to install it by hand")
                    RowAction(symbol: "arrow.clockwise", label: "Try Again", tint: NotchStyle.info, help: UpdatesStore.installNote, rowHovered: true) { updates.install() }
                }
            }
        }
        .help(detail)
    }

    private var symbol: String {
        if case .failed = updates.phase { return "exclamationmark.triangle" }
        return "arrow.down.circle"
    }

    private var tint: Color {
        if case .failed = updates.phase { return NotchStyle.warning }
        return NotchStyle.info
    }

    private var text: String {
        switch updates.phase {
        case .idle: return "Version \(release.version) is available"
        case .downloading: return "Downloading \(release.version)"
        case .checking: return "Checking \(release.version)"
        case .ready: return "Version \(release.version) is ready"
        case .restarting: return "Restarting"
        case .failed: return "Could not update to \(release.version)"
        }
    }

    private var detail: String {
        switch updates.phase {
        case .idle: return release.summary ?? "You have \(updates.currentText)."
        case .downloading: return "From GitHub"
        case .checking: return "Against its published checksum"
        case .ready: return updates.whatWouldStop().map { "Restarting now stops \($0)" } ?? (updates.installsSoon ? "Installs when you're not using it" : "Restart installs it")
        case .restarting: return "Opening version \(release.version)"
        case .failed(let reason): return reason
        }
    }
}
