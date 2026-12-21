import AppKit
import LCCCore
import SwiftUI

/// A command field at the top of the panel: type, paste or pick a command, choose its
/// folder, run it and read the output there. Each command gets a row of its own, so the
/// next one can start while others run. Opened by the header's terminal button, so it
/// takes no room until it is wanted.
struct RunBox: View {
    @ObservedObject var store: QuickRunStore
    @FocusState private var isFocused: Bool
    /// The line of the list the arrow keys are on.
    @State private var selected: Int?
    @State private var showsList = true

    private static let listHeight: CGFloat = 192

    private var suggestions: [CommandSuggestion] { showsList && isFocused && !store.isBrowsing ? store.suggestions : [] }
    private var completions: [(title: String, command: String)] { isFocused ? store.completions : [] }

    var body: some View {
        let entries = store.isBrowsing ? store.entries : []
        let completions = completions
        // A `cd` being typed lists folders, not commands.
        let suggestions = completions.isEmpty ? suggestions : []
        let count = store.isBrowsing ? entries.count : completions.isEmpty ? suggestions.count : completions.count
        VStack(alignment: .leading, spacing: 4) {
            field(count: count) { index in
                if store.isBrowsing { store.go(to: entries[index]) } else if completions.isEmpty { pick(suggestions[index]) } else { store.complete(with: completions[index].command) }
            }
            controls
            if store.isBrowsing {
                folderList(entries)
            } else if !completions.isEmpty {
                list(completions.count) { index in
                    ListRow(symbol: "folder", title: completions[index].title, isSelected: index == selected, help: "Go on from this folder") { store.complete(with: completions[index].command) }
                }
            } else if !suggestions.isEmpty {
                list(suggestions.count) { index in suggestion(suggestions[index], isSelected: index == selected) }
            }
            if let refused = store.refused { RefusedNote(refused: refused, store: store) }
            ForEach(store.runs) { run in
                RunRow(run: run, isExpanded: store.expanded == run.id, isSaved: store.isBookmarked(run.command, run.folder), store: store)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous).fill(NotchStyle.hoverFill))
        .reportsRowFrame()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Run a command")
        .onAppear { focus() }
        .onChange(of: store.focusRequest) { _ in focus() }
        .onChange(of: store.command) { command in
            selected = nil
            // Emptied by a run: its output is what to look at now, not the recent commands.
            showsList = !command.isEmpty || store.runs.isEmpty
        }
        .onChange(of: store.folderQuery) { _ in selected = nil }
        .onChange(of: store.folder) { _ in selected = nil }
    }

    /// After the panel has become the key window.
    private func focus() {
        showsList = !store.command.isEmpty || store.runs.isEmpty
        selected = nil
        DispatchQueue.main.async { isFocused = true }
    }

    // MARK: - The field

    /// Commands, or the folder being looked for: one field, so the keyboard stays put.
    private func field(count: Int, choose: @escaping (Int) -> Void) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Group {
                if store.isBrowsing {
                    TextField("Find a folder or type a path", text: $store.folderQuery)
                } else {
                    TextField(store.runningCount > 0 ? "Run another command" : "Run a command", text: $store.command, axis: .vertical)
                        .lineLimit(1...6)
                        .id(store.fieldID)
                        .help("Return runs it. Option-Return adds a line; several lines run in order.")
                }
            }
            .textFieldStyle(.plain)
            .font(PanelFont.code)
            .foregroundColor(NotchStyle.primaryText)
            .focused($isFocused)
            .onSubmit { submit(count: count, choose) }
            .onExitCommand(perform: escape)
            .modifier(FieldKeys(listCount: count, isMultiline: !store.isBrowsing && store.command.contains("\n"), move: { move($0, count: count) }, complete: { complete(count: count, choose) }))
            .padding(.leading, 8)
            .padding(.vertical, 6)
            if !store.isBrowsing {
                IconButton(symbol: showsList && isFocused ? "chevron.up" : "chevron.down", help: "Bookmarks and recent commands") {
                    if isFocused { showsList.toggle() } else {
                        focus()
                        showsList = true
                    }
                }
                .frame(height: 28)
            }
        }
        .frame(minHeight: 28)
        .background(ControlShape.shape.fill(Color.white.opacity(0.08)))
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button { store.isBrowsing ? store.endBrowsing() : store.browse() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder").font(.system(size: 10))
                    Text(Formatting.shortenPath(store.folder)).lineLimit(1).truncationMode(.middle)
                    Image(systemName: store.isBrowsing ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .semibold))
                }
            }
            .buttonStyle(QuietButtonStyle())
            .help("Commands run in this folder. Click to go to another one, or type cd.")
            .accessibilityLabel("Folder, \(Formatting.shortenPath(store.folder))")
            Spacer(minLength: 4)
            if store.isBrowsing {
                RowAction(symbol: "checkmark", label: "Done", tint: NotchStyle.success, help: "Run commands in \(Formatting.shortenPath(store.folder))", rowHovered: true) { store.endBrowsing() }
            } else {
                if lines > 1 {
                    Text("\(lines) lines, in order").font(PanelFont.detail).foregroundColor(NotchStyle.secondaryText).lineLimit(1)
                        .help("One after another, in one shell. The first that fails ends the run.")
                }
                Button("Close") { store.close() }
                    .buttonStyle(QuietButtonStyle())
                RowAction(symbol: "play.fill", label: "Run", tint: NotchStyle.success, help: "Run it here (Return)", rowHovered: true) { store.start() }
                    .disabled(lines == 0)
                    .opacity(lines == 0 ? 0.45 : 1)
            }
        }
        .frame(height: 24)
    }

    /// Lines that will run: a pasted block's comments and blank lines don't count.
    private var lines: Int { QuickCommand.lineCount(store.command) }

    /// Return on a highlighted line takes it; a command is only put in the field, so
    /// nothing runs unread.
    private func submit(count: Int, _ choose: (Int) -> Void) {
        if let selected, selected < count {
            choose(selected)
        } else if store.isBrowsing {
            store.goToTyped()
        } else {
            store.start()
        }
    }

    /// Tab completes a `cd`, as in a shell. False leaves Tab to the keyboard focus.
    private func complete(count: Int, _ choose: (Int) -> Void) -> Bool {
        guard count > 0, store.isBrowsing ? !store.folderQuery.isEmpty : !completions.isEmpty else { return false }
        choose(min(selected ?? 0, count - 1))
        return true
    }

    private func pick(_ suggestion: CommandSuggestion) {
        store.pick(suggestion)
        selected = nil
        DispatchQueue.main.async { showsList = false }
    }

    private func escape() {
        if selected != nil { selected = nil } else if store.isBrowsing { store.endBrowsing() } else { store.close() }
    }

    private func move(_ step: Int, count: Int) {
        guard count > 0 else { return }
        let next = (selected ?? (step > 0 ? -1 : count)) + step
        selected = (0..<count).contains(next) ? next : nil
    }

    // MARK: - Lists under the field

    /// As tall as its rows, up to a limit, then it scrolls; the highlighted row stays in view.
    private func list<Row: View>(_ count: Int, @ViewBuilder row: @escaping (Int) -> Row) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(0..<count, id: \.self) { index in row(index).id(index) }
                }
            }
            .frame(height: min(CGFloat(count) * ListRow.height, RunBox.listHeight))
            .onChange(of: selected) { if let index = $0 { proxy.scrollTo(index) } }
        }
    }

    private func suggestion(_ item: CommandSuggestion, isSelected: Bool) -> some View {
        ListRow(
            symbol: item.isBookmark ? "bookmark" : "clock", title: FlashAlertFactory.displayCommand(item.command, maxLength: 120), isCode: true,
            note: item.name ?? item.folder.map { ($0 as NSString).lastPathComponent }, isSelected: isSelected,
            help: "Put it in the field\(item.folder.map { ", to run in \(Formatting.shortenPath($0))" } ?? "")",
            label: "\(item.isBookmark ? "Bookmark" : "Recent command"), \(item.name ?? item.command)"
        ) { pick(item) }
    }

    @ViewBuilder
    private func folderList(_ entries: [QuickRunStore.Entry]) -> some View {
        if entries.isEmpty {
            Text(store.folderQuery.isEmpty ? "No folders inside." : "No folder fits. Return goes to a path you type.")
                .font(PanelFont.detail).foregroundColor(NotchStyle.secondaryText).frame(height: ListRow.height).padding(.leading, 6)
        } else {
            list(entries.count) { index in
                let entry = entries[index]
                ListRow(symbol: symbol(for: entry.kind), title: entry.title, note: note(for: entry), isSelected: index == selected,
                        help: Formatting.shortenPath(entry.path), label: label(for: entry), goesIn: !entry.isJump && entry.kind != .up) { store.go(to: entry) }
            }
        }
        if store.listing?.isGuarded == true, store.listing?.folder == store.folder {
            Text("macOS guards this folder, so its contents are not listed and commands here run in your terminal.")
                .font(PanelFont.detail).foregroundColor(NotchStyle.secondaryText).fixedSize(horizontal: false, vertical: true).padding(.leading, 6)
        }
    }

    private func symbol(for kind: QuickRunStore.Entry.Kind) -> String {
        switch kind {
        case .up: return "arrow.up"
        case .inside: return "folder"
        case .home: return "house"
        case .recent: return "clock"
        case .worktree: return PanelTab.worktrees.symbolName
        }
    }

    private func note(for entry: QuickRunStore.Entry) -> String? {
        switch entry.kind {
        case .up: return "Up"
        case .inside, .worktree: return nil
        case .home: return "~"
        case .recent: return "Recent"
        }
    }

    private func label(for entry: QuickRunStore.Entry) -> String {
        switch entry.kind {
        case .up: return "Up to \(entry.title)"
        case .inside: return "Folder \(entry.title)"
        case .home: return "Home folder"
        case .recent: return "Recent folder \(entry.title)"
        case .worktree: return "Worktree \(entry.title)"
        }
    }
}

/// One line of a list under the field.
private struct ListRow: View {
    static let height: CGFloat = 24
    let symbol: String
    let title: String
    var isCode = false
    var note: String?
    let isSelected: Bool
    let help: String
    var label: String?
    /// A click looks into the folder.
    var goesIn = false
    let onPick: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 10))
                    .foregroundColor(NotchStyle.secondaryText)
                    .frame(width: 14)
                Text(title).font(isCode ? PanelFont.detailCode : PanelFont.detail).foregroundColor(NotchStyle.primaryText).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                Spacer(minLength: 4)
                if let note {
                    Text(note).font(PanelFont.detail).foregroundColor(NotchStyle.secondaryText).lineLimit(1).truncationMode(.middle)
                }
                if goesIn {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundColor(NotchStyle.secondaryText)
                }
            }
            .padding(.horizontal, 6)
            .frame(height: ListRow.height)
            .background(ControlShape.shape.fill(isSelected || isHovered ? Color.white.opacity(0.10) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(label ?? title)
    }
}

/// Why a command was not run, and what can be done instead.
private struct RefusedNote: View {
    let refused: QuickRunStore.Refused
    let store: QuickRunStore
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(refused.message)
                .font(PanelFont.detail)
                .foregroundColor(NotchStyle.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                if !refused.command.isEmpty {
                    Button(copied ? "Copied" : "Copy Command") {
                        Clipboard.copy(refused.command)
                        copied = true
                    }
                }
                if refused.terminal {
                    Button("Run in Terminal") { store.runInTerminal(refused.command, in: refused.folder) }.help("Run it in a terminal window")
                }
                Spacer(minLength: 4)
                Button("Dismiss") { store.dismissRefusal() }
            }
            .buttonStyle(QuietButtonStyle())
            .frame(height: 20)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(ControlShape.shape.fill(NotchStyle.warning.opacity(0.16)))
        .onChange(of: refused) { _ in copied = false }
    }
}

/// One command: how it is doing, what can be done with it, and its output when open.
private struct RunRow: View {
    let run: QuickRunStore.Run
    let isExpanded: Bool
    let isSaved: Bool
    let store: QuickRunStore
    @State private var isHovered = false
    @State private var copied = false

    private static let outputHeight: CGFloat = 170
    /// Shown while it runs; all that is kept shows when it ends.
    private static let liveLines = 80
    private var command: String { FlashAlertFactory.displayCommand(Redactor.redact(run.command), maxLength: 120) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                Button { store.toggleOutput(run.id) } label: {
                    HStack(spacing: 6) {
                        lead.frame(width: 16)
                        Text(command)
                            .font(PanelFont.detailCode)
                            .foregroundColor(NotchStyle.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        state
                    }
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "Hide the output" : "Show the output")
                .accessibilityLabel("\(command), in \(Formatting.shortenPath(run.folder))")
                .accessibilityValue("\(spokenState). \(isExpanded ? "Output shown" : "Output hidden")")
                IconButton(symbol: isSaved ? "bookmark.fill" : "bookmark", help: isSaved ? "In Bookmarks. Click to see it there" : "Save to Bookmarks, with its folder",
                           tint: isSaved ? NotchStyle.info : NotchStyle.secondaryText) { store.bookmark(run) }
                if run.isRunning {
                    IconButton(symbol: "stop.fill", help: "Stop it and everything it started", tint: NotchStyle.failure) { store.stop(run.id) }
                } else {
                    IconButton(symbol: "arrow.clockwise", help: "Run it again in \(Formatting.shortenPath(run.folder))") { store.runAgain(run.id) }
                    IconButton(symbol: "xmark", help: "Remove it from this list") { store.remove(run.id) }
                }
            }
            if isExpanded {
                if !run.output.isEmpty { OutputView(output: run.isRunning ? run.output.tail(RunRow.liveLines) : run.output, height: RunRow.outputHeight) }
                footer
            }
        }
        .padding(.leading, 6)
        .padding(.bottom, isExpanded ? 4 : 0)
        .background(ControlShape.shape.fill(isHovered || isExpanded ? Color.white.opacity(0.05) : .clear))
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(command)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { copied = false }
        }
    }

    @ViewBuilder
    private var lead: some View {
        switch run.state {
        case .running: ProgressView().controlSize(.mini).accessibilityHidden(true)
        case .finished(0, _): glyph("checkmark.circle.fill", NotchStyle.success)
        case .finished: glyph("xmark.octagon.fill", NotchStyle.failure)
        case .stopped: glyph("stop.circle", NotchStyle.secondaryText)
        }
    }

    private func glyph(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 12)).foregroundColor(color).accessibilityHidden(true)
    }

    private var spokenState: String {
        switch run.state {
        case .running: return "Running"
        case .finished(0, let seconds): return "Done in \(Formatting.formatDuration(max(1, seconds)))"
        case .finished(let code, _): return "Failed, exit \(code)"
        case .stopped: return "Stopped"
        }
    }

    @ViewBuilder
    private var state: some View {
        switch run.state {
        case .running:
            TimelineView(.periodic(from: run.startedAt, by: 1)) { context in
                label(Formatting.formatDuration(max(1, context.date.timeIntervalSince(run.startedAt))), NotchStyle.secondaryText)
            }
        case .finished(0, let seconds): label("Done in \(Formatting.formatDuration(max(1, seconds)))", NotchStyle.secondaryText)
        case .finished(let code, _): label("Exit \(code)", NotchStyle.failure)
        case .stopped: label("Stopped", NotchStyle.secondaryText)
        }
    }

    private func label(_ text: String, _ color: Color) -> some View {
        Text(text).font(PanelFont.detail.monospacedDigit()).foregroundColor(color).fixedSize()
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if run.output.isEmpty {
                Text(run.isRunning ? "No output yet" : "No output").font(PanelFont.detail).foregroundColor(NotchStyle.secondaryText)
            } else {
                Button(copied ? "Copied" : "Copy Output") {
                    Clipboard.copy(run.output.text)
                    copied = true
                }
            }
            if !run.isRunning {
                Button("Run in Terminal") { store.runInTerminal(run.command, in: run.folder) }.help("Run the same command in a terminal window")
            }
            Spacer(minLength: 4)
            Text(Formatting.shortenPath(run.folder)).font(PanelFont.detail).foregroundColor(NotchStyle.secondaryText).lineLimit(1).truncationMode(.head)
        }
        .buttonStyle(QuietButtonStyle())
        .frame(height: 20)
        .padding(.leading, 2)
        .padding(.trailing, 8)
    }
}

/// Commands that still ran when the app was force-quit or crashed, at the top of the panel:
/// they need a decision, so they don't wait behind the run box's button.
struct LeftOverList: View {
    @ObservedObject var store: QuickRunStore

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(store.leftOver) { LeftOverRow(item: $0, store: store) }
        }
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous).fill(NotchStyle.hoverFill))
    }
}

/// A command that still ran when the app was force-quit or crashed. Its output went with
/// the app; what can be done is to stop it, or to leave it and take it off the list.
private struct LeftOverRow: View {
    let item: QuickRunStore.LeftOver
    @ObservedObject var store: QuickRunStore

    var body: some View {
        HStack(spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle").font(.system(size: 12)).foregroundColor(NotchStyle.warning).frame(width: 16).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(FlashAlertFactory.displayCommand(item.command, maxLength: 80))
                        .font(PanelFont.detailCode).foregroundColor(NotchStyle.primaryText).lineLimit(1).truncationMode(.middle)
                    Text(item.stopping ? "Stopping…" : "Still running from before the app quit")
                        .font(PanelFont.detail).foregroundColor(NotchStyle.secondaryText).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
            }
            .accessibilityElement(children: .combine)
            .help("\(item.command)\nIn \(Formatting.shortenPath(item.folder)). Its output went with the app.")
            IconButton(symbol: "stop.fill", help: "Stop it and everything it started", tint: NotchStyle.failure) { store.stopLeftOver(item.id) }
                .disabled(item.stopping)
            IconButton(symbol: "xmark", help: "Leave it running and take it off this list") { store.keepLeftOver(item.id) }
        }
        .frame(minHeight: 34)
        .padding(.leading, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.command), still running from before the app quit")
    }
}

/// The last lines of the output, following it as it grows.
private struct OutputView: View {
    let output: TerminalText
    let height: CGFloat
    @State private var textHeight: CGFloat = 0
    private static let end = "output.end"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if output.dropped > 0 {
                        Text("\(output.dropped) earlier lines not shown").font(PanelFont.detail).foregroundColor(NotchStyle.secondaryText)
                    }
                    Text(Redactor.redact(output.text))
                        .font(PanelFont.detailCode)
                        .foregroundColor(NotchStyle.primaryText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id(OutputView.end)
                }
                .padding(6)
                .background(GeometryReader { geometry in
                    Color.clear.onAppear { textHeight = geometry.size.height }.onChange(of: geometry.size.height) { textHeight = $0 }
                })
            }
            // As tall as its text, up to the limit, so one line of output is one line.
            .frame(height: min(max(textHeight, 24), height))
            .background(ControlShape.shape.fill(Color.black.opacity(0.35)))
            .onChange(of: output) { _ in proxy.scrollTo(OutputView.end, anchor: .bottom) }
            .onAppear { proxy.scrollTo(OutputView.end, anchor: .bottom) }
        }
        .padding(.trailing, 6)
        .accessibilityLabel("Output")
    }
}

/// Keys of the field, on macOS 14 and later (clicks work on all): up and down move
/// through the list under it, Tab completes a folder, Shift-Return adds a line.
private struct FieldKeys: ViewModifier {
    let listCount: Int
    /// In text of several lines the arrows move the cursor.
    let isMultiline: Bool
    let move: (Int) -> Void
    let complete: () -> Bool

    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.onKeyPress(keys: [.upArrow, .downArrow, .tab, .return]) { press in
                switch press.key {
                case .upArrow, .downArrow:
                    // With Shift, Option or Command they select and move in the text.
                    guard listCount > 0, !isMultiline, press.modifiers.isDisjoint(with: [.shift, .option, .command, .control]) else { return .ignored }
                    move(press.key == .downArrow ? 1 : -1)
                    return .handled
                case .tab:
                    return press.modifiers.isEmpty && complete() ? .handled : .ignored
                case .return where press.modifiers.contains(.shift):
                    NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                    return .handled
                default:
                    return .ignored
                }
            }
        } else {
            content
        }
    }
}
