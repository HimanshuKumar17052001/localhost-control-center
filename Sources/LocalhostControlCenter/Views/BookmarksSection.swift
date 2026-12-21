import AppKit
import LCCCore
import SwiftUI
import UniformTypeIdentifiers

/// Saved commands (port-forwards, dev servers) in the user's order, to copy or to run
/// again in the app's run box, where they go on in the background.
struct BookmarksSection: View {
    @ObservedObject var bookmarks: BookmarksStore
    /// Closed while a file dialog is open, since the panel floats above it.
    let state: NotchState
    /// The open form: a new bookmark (no id) or one being edited in place.
    @State private var form: FormContent?

    var body: some View {
        PanelSection(tab: .bookmarks, title: "Bookmarks", count: String(bookmarks.bookmarks.count)) {
            IconButton(symbol: "ellipsis", help: "New bookmark, import or export", action: showFileMenu)
        } content: {
            VStack(spacing: 0) {
                if let message = bookmarks.fileNotice {
                    Banner(text: message, color: NotchStyle.warning) { bookmarks.fileNotice = nil }
                }
                if let notice = bookmarks.notice {
                    Banner(text: notice.text, color: notice.isProblem ? NotchStyle.failure : NotchStyle.info) { bookmarks.notice = nil }
                }
                if let form, form.id == nil {
                    BookmarkForm(content: form, onSave: save, onCancel: { self.form = nil })
                        .id(form.token)
                }
                if bookmarks.bookmarks.isEmpty && form == nil {
                    EmptyBookmarksRow(onAdd: startAdding, onImport: importFile)
                }
                LimitedList(items: bookmarks.bookmarks) { bookmark in
                    if let form, form.id == bookmark.id {
                        BookmarkForm(content: form, onSave: save, onCancel: { self.form = nil })
                            .id(form.token)
                    } else {
                        BookmarkRow(
                            bookmark: bookmark,
                            isFirst: bookmarks.bookmarks.first?.id == bookmark.id,
                            isLast: bookmarks.bookmarks.last?.id == bookmark.id,
                            isRunning: bookmarks.isRunning(bookmark),
                            needsTerminal: bookmark.needsTerminal(),
                            onRun: { bookmarks.run(bookmark) },
                            onRunInTerminal: { bookmarks.runInTerminal(bookmark) },
                            onShowOutput: { bookmarks.showOutput(bookmark) },
                            onStop: { bookmarks.stop(bookmark) },
                            onEdit: { edit(bookmark) },
                            onMove: { bookmarks.move(bookmark.id, by: $0) },
                            onDelete: {
                                if form?.id == bookmark.id { form = nil }
                                bookmarks.delete(bookmark.id)
                            }
                        )
                    }
                }
                if !bookmarks.bookmarks.isEmpty && form == nil {
                    // Adding lives in the list as a plain +, after the last bookmark.
                    AddBookmarkRow(onAdd: startAdding)
                }
            }
        }
        // A command row's Bookmark: the form opens with its command and folder.
        .onReceive(bookmarks.$draft.compactMap { $0 }) { draft in
            form = FormContent(
                command: draft.command, directory: draft.directory.map { Formatting.shortenPath($0) } ?? "",
                clusterChange: draft.clusterChange, hidesCommand: Redactor.redact(draft.command) != draft.command
            )
            bookmarks.draft = nil
        }
    }

    private func startAdding() {
        bookmarks.notice = nil
        form = FormContent()
    }

    private func edit(_ bookmark: Bookmark) {
        form = FormContent(
            id: bookmark.id, command: bookmark.command, name: bookmark.name ?? "",
            directory: bookmark.directory.map { Formatting.shortenPath($0) } ?? "",
            hidesCommand: Redactor.redact(bookmark.command) != bookmark.command
        )
    }

    /// Returns what is wrong with the input; the form closes when nothing is.
    private func save(_ command: String, _ name: String, _ directory: String) -> String? {
        guard let form else { return nil }
        let problem = form.id.map { bookmarks.update($0, command: command, name: name, directory: directory) }
            ?? bookmarks.add(command: command, name: name, directory: directory, clusterChange: form.clusterChange)
        if problem == nil { self.form = nil }
        return problem
    }

    // MARK: - Import and export

    private func showFileMenu() {
        let menu = ClosureMenu()
        menu.addHeader("Bookmarks")
        menu.add("New Bookmark…", checked: false, enabled: true, action: startAdding)
        menu.addSeparator()
        menu.add("Import…", checked: false, enabled: true, action: importFile)
        menu.add("Export…", checked: false, enabled: !bookmarks.bookmarks.isEmpty, action: exportFile)
        menu.popUpAtMouse()
    }

    private func importFile() {
        presentDialog {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.json]
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            panel.prompt = "Import"
            panel.message = "Bookmarks in the file are added after yours. Ones you already have are skipped."
            if AppDialog.run(panel) == .OK, let url = panel.url { bookmarks.importBookmarks(from: url) }
        }
    }

    private func exportFile() {
        presentDialog {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "bookmarks.json"
            panel.prompt = "Export"
            panel.message = "Commands are saved as typed, including any tokens in them."
            if AppDialog.run(panel) == .OK, let url = panel.url { bookmarks.exportBookmarks(to: url) }
        }
    }

    /// The dialog closes the panel (see AppDialog), which opens again at Bookmarks
    /// with the result. Run after the menu that asked for it has closed.
    private func presentDialog(_ run: @escaping () -> Void) {
        DispatchQueue.main.async {
            run()
            state.expand(tab: .bookmarks)
        }
    }
}

/// What the form starts with.
private struct FormContent: Equatable {
    /// Nil for a new bookmark.
    var id: UUID?
    var command = ""
    var name = ""
    var directory = ""
    /// From a command row: the hook found that the line changes a cluster.
    var clusterChange = false
    /// The command came from a row or from the file and looks like it holds a secret,
    /// so it stays hidden until the user asks to edit it.
    var hidesCommand = false
    /// A new form for every opening, so its fields start fresh.
    var token = UUID()
}

/// Adds or edits a bookmark in place: the command, an optional name and an optional
/// folder. Return saves and Esc cancels.
private struct BookmarkForm: View {
    let isNew: Bool
    let onSave: (String, String, String) -> String?
    let onCancel: () -> Void
    @State private var command: String
    @State private var name: String
    @State private var directory: String
    @State private var hidesCommand: Bool
    @State private var problem: String?
    @FocusState private var focused: Field?

    private enum Field { case command, name, directory }

    init(content: FormContent, onSave: @escaping (String, String, String) -> String?, onCancel: @escaping () -> Void) {
        isNew = content.id == nil
        self.onSave = onSave
        self.onCancel = onCancel
        _command = State(initialValue: content.command)
        _name = State(initialValue: content.name)
        _directory = State(initialValue: content.directory)
        _hidesCommand = State(initialValue: content.hidesCommand)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if hidesCommand {
                HStack(spacing: 6) {
                    Text(FlashAlertFactory.displayCommand(Redactor.redact(command), maxLength: 160))
                        .font(PanelFont.code)
                        .foregroundColor(NotchStyle.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Show to edit") {
                        hidesCommand = false
                        focused = .command
                    }
                    .buttonStyle(QuietButtonStyle())
                    .help("The command looks like it holds a secret, so it is hidden. Show it to change it.")
                }
                .frame(height: 24)
                .accessibilityElement(children: .combine)
            } else {
                field("Command, such as npm run dev", text: $command, field: .command, font: PanelFont.code)
            }
            field("Name (optional)", text: $name, field: .name, font: PanelFont.title)
            field("Folder (optional), such as ~/code/shop", text: $directory, field: .directory, font: PanelFont.code)
            HStack(spacing: 8) {
                if let problem {
                    Text(problem)
                        .font(PanelFont.detail)
                        .foregroundColor(NotchStyle.failure)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button("Cancel", action: onCancel)
                    .buttonStyle(QuietButtonStyle())
                RowAction(symbol: "checkmark", label: isNew ? "Add" : "Save", tint: NotchStyle.info,
                          help: isNew ? "Add this bookmark" : "Save changes", rowHovered: true, action: save)
            }
            .frame(minHeight: 24)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous)
                .fill(NotchStyle.hoverFill)
        )
        .reportsRowFrame()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isNew ? "New bookmark" : "Edit bookmark")
        // A command from a row is there already: start at its name.
        .onAppear { focused = command.isEmpty ? .command : .name }
    }

    private func field(_ placeholder: String, text: Binding<String>, field: Field, font: Font) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain)
            .font(font)
            .foregroundColor(NotchStyle.primaryText)
            .focused($focused, equals: field)
            .onSubmit(save)
            .onExitCommand(perform: onCancel)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(ControlShape.shape.fill(Color.white.opacity(0.08)))
    }

    private func save() {
        problem = onSave(command, name, directory)
    }
}

private struct BookmarkRow: View {
    let bookmark: Bookmark
    let isFirst: Bool
    let isLast: Bool
    /// It runs in the run box now.
    let isRunning: Bool
    /// Why Run opens a terminal window for this one (ssh, vim, a guarded folder). Nil
    /// when it runs in the app.
    let needsTerminal: String?
    let onRun: () -> Void
    let onRunInTerminal: () -> Void
    let onShowOutput: () -> Void
    let onStop: () -> Void
    let onEdit: () -> Void
    let onMove: (Int) -> Void
    let onDelete: () -> Void
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared
    @State private var copied = false

    /// Hovered, or focused from the keyboard: the row shows its actions.
    private var revealed: Bool { isHovered || keyboard.reveals(focus) }

    /// A command that may change a cluster is copied, never run from here.
    private var canRun: Bool { !bookmark.requiresTerminalReview }

    private var runHelp: String {
        if let needsTerminal { return "Run in a new terminal window: \(needsTerminal)" }
        return "Run it here, in \(folder). It goes on when the panel closes."
    }

    private var command: String { FlashAlertFactory.displayCommand(bookmark.displayCommand, maxLength: 160) }

    /// The folder it runs in; the home folder without one.
    private var folder: String { Formatting.shortenPath(bookmark.directory ?? NSHomeDirectory()) }

    var body: some View {
        HStack(spacing: 8) {
            if isRunning {
                StatusDot(color: NotchStyle.success)
            } else {
                RowIcon(symbol: "bookmark")
            }

            RowText {
                if bookmark.name != nil {
                    Text(bookmark.displayTitle)
                        .font(PanelFont.title)
                        .foregroundColor(NotchStyle.primaryText)
                } else {
                    Text(command)
                        .font(PanelFont.code)
                        .foregroundColor(NotchStyle.primaryText)
                        .truncationMode(.middle)
                }
            } detail: {
                if isRunning {
                    Text("Running").foregroundColor(NotchStyle.success).layoutPriority(1)
                }
                if bookmark.name != nil {
                    Text(command).font(PanelFont.detailCode).truncationMode(.middle)
                }
                Text(folder).font(PanelFont.detailCode).truncationMode(.middle)
            }
            .help(bookmark.name == nil ? "\(bookmark.displayCommand) · \(folder)" : "\(bookmark.displayTitle): \(bookmark.displayCommand) · \(folder)")

            Spacer(minLength: 4)

            if revealed, isRunning {
                IconButton(symbol: "text.alignleft", help: "Show its output", action: onShowOutput)
                    .focused($focus, equals: .action(0))
                IconButton(symbol: "stop.fill", help: "Stop it and everything it started", tint: NotchStyle.failure, action: onStop)
                    .focused($focus, equals: .action(3))
            } else if revealed, canRun {
                IconButton(symbol: needsTerminal == nil ? "play" : "terminal", help: runHelp, action: onRun)
                    .focused($focus, equals: .action(0))
            }
            if revealed {
                IconButton(symbol: copied ? "checkmark" : "doc.on.doc", help: copyHelp,
                           tint: copied ? NotchStyle.success : NotchStyle.secondaryText, action: copy)
                    .focused($focus, equals: .action(1))
                IconButton(symbol: "ellipsis", help: "Edit, move or delete", action: showMenu)
                    .focused($focus, equals: .action(2))
            }
        }
        .panelRow(hovered: revealed)
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        .onCopyKey(copy)
        // One element per row, with its actions by name, like a command row.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bookmark, \(bookmark.displayTitle)")
        .accessibilityValue(accessibilityDetail)
        .rowCommands(FlashAlertFactory.displayCommand(bookmark.displayTitle, maxLength: 60), commands)
        // Stop goes away when the command ends: the keyboard stays on the row.
        .onChange(of: isRunning) { running in
            if !running, focus == .action(3) { focus = .row }
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { copied = false }
        }
    }

    /// Harmless ones first; Run and Delete come last, below the divider.
    private var commands: [RowCommand] {
        var list = [RowCommand(title: copyHelp, action: copy), RowCommand(title: "Edit bookmark", action: onEdit)]
        if !isFirst { list.append(RowCommand(title: "Move up") { onMove(-1) }) }
        if !isLast { list.append(RowCommand(title: "Move down") { onMove(1) }) }
        if isRunning {
            list.append(RowCommand(title: "Show its output", action: onShowOutput))
            list.append(RowCommand(title: "Stop it", risky: true, action: onStop))
        } else if canRun, needsTerminal == nil {
            list.append(RowCommand(title: "Run it here", risky: true, action: onRun))
        }
        // Not while it runs here: a second one would only find its port taken.
        if canRun, !isRunning { list.append(RowCommand(title: "Run in a new terminal window", risky: true, action: onRunInTerminal)) }
        list.append(RowCommand(title: "Delete bookmark", risky: true, action: onDelete))
        return list
    }

    private var copyHelp: String {
        canRun ? "Copy command" : "Copy command to review the cluster in Terminal"
    }

    private func copy() {
        Clipboard.copy(bookmark.command)
        copied = true
    }

    private func showMenu() {
        let menu = ClosureMenu()
        menu.addHeader(FlashAlertFactory.displayCommand(bookmark.displayTitle, maxLength: 60))
        menu.add("Edit Bookmark", checked: false, enabled: true, action: onEdit)
        menu.add("Move Up", checked: false, enabled: !isFirst) { onMove(-1) }
        menu.add("Move Down", checked: false, enabled: !isLast) { onMove(1) }
        menu.addSeparator()
        if canRun, !isRunning { menu.add("Run in a New Terminal Window", checked: false, enabled: true, action: onRunInTerminal) }
        menu.add("Delete Bookmark", checked: false, enabled: true, action: onDelete)
        menu.popUpAtMouse()
    }

    private var accessibilityDetail: String {
        var parts: [String] = []
        if isRunning { parts.append("running") }
        if bookmark.name != nil { parts.append(bookmark.displayCommand) }
        parts.append("in \(folder)")
        if !canRun { parts.append("copy only, it may change a cluster") }
        if let needsTerminal { parts.append("runs in a terminal window: \(needsTerminal)") }
        return parts.joined(separator: ", ")
    }
}

/// Says how to add a bookmark. Focusable, so the keyboard can add or import one too.
private struct EmptyBookmarksRow: View {
    let onAdd: () -> Void
    let onImport: () -> Void
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared

    private static let hint = "Bookmark a command from its row, or press + to add one"

    var body: some View {
        HStack(spacing: 8) {
            RowIcon(symbol: "bookmark")
            RowText {
                Text("No bookmarks").font(PanelFont.title).foregroundColor(NotchStyle.secondaryText)
            } detail: {
                Text(EmptyBookmarksRow.hint).truncationMode(.tail)
            }
            Spacer(minLength: 4)
            IconButton(symbol: "plus", help: "New bookmark", action: onAdd)
                .focused($focus, equals: .action(0))
        }
        .panelRow(hovered: isHovered || keyboard.reveals(focus))
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("No bookmarks")
        .accessibilityValue(EmptyBookmarksRow.hint)
        .rowCommands("Bookmarks", [
            RowCommand(title: "Add a bookmark", action: onAdd),
            RowCommand(title: "Import bookmarks…", action: onImport),
        ])
    }
}

/// After the last bookmark: a + in the icon column that opens the form for a new one.
private struct AddBookmarkRow: View {
    let onAdd: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onAdd) {
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 13))
                    .foregroundColor(isHovered ? NotchStyle.primaryText : NotchStyle.secondaryText)
                    .frame(width: 16)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous)
                    .fill(Color.white.opacity(isHovered ? 0.06 : 0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("New bookmark")
        .accessibilityLabel("New bookmark")
        .reportsRowFrame()
    }
}
