import AppKit
import LCCCore
import SwiftUI

/// A command field at the top of the panel: type, paste or pick a command, choose its
/// folder, run it and read the output there. Opened by the header's terminal button,
/// so it takes no room until it is wanted.
struct RunBox: View {
    @ObservedObject var store: QuickRunStore
    @FocusState private var isFocused: Bool
    /// The suggestion the arrow keys are on.
    @State private var selected: Int?
    @State private var showsList = true
    @State private var copied = false

    private static let outputHeight: CGFloat = 170

    private var suggestions: [CommandSuggestion] {
        guard showsList, isFocused, !store.isRunning else { return [] }
        return store.suggestions
    }

    var body: some View {
        let suggestions = suggestions
        VStack(alignment: .leading, spacing: 4) {
            field(suggestions)
            controls
            if !suggestions.isEmpty { list(suggestions) }
            result
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous).fill(NotchStyle.hoverFill))
        .reportsRowFrame()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Run a command")
        .onAppear { focus() }
        .onChange(of: store.focusRequest) { _ in focus() }
        .onChange(of: store.command) { _ in
            selected = nil
            showsList = true
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { copied = false }
        }
    }

    /// After the panel has become the key window.
    private func focus() {
        showsList = true
        DispatchQueue.main.async { isFocused = true }
    }

    // MARK: - The field

    private func field(_ suggestions: [CommandSuggestion]) -> some View {
        HStack(spacing: 4) {
            TextField(store.isRunning ? "Running…" : "Run a command", text: $store.command)
                .textFieldStyle(.plain)
                .font(PanelFont.code)
                .foregroundColor(NotchStyle.primaryText)
                .focused($isFocused)
                .onSubmit { submit(suggestions) }
                .onExitCommand { escape(suggestions) }
                .modifier(ArrowKeys { step in move(step, in: suggestions) })
                .padding(.leading, 8)
            IconButton(symbol: showsList && isFocused ? "chevron.up" : "chevron.down", help: "Bookmarks and recent commands") {
                if isFocused { showsList.toggle() } else { focus() }
            }
        }
        .frame(height: 28)
        .background(ControlShape.shape.fill(Color.white.opacity(0.08)))
        .disabled(store.isRunning)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button(action: showFolders) {
                HStack(spacing: 4) {
                    Image(systemName: "folder").font(.system(size: 10))
                    Text(Formatting.shortenPath(store.folder)).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                }
            }
            .buttonStyle(QuietButtonStyle())
            .help("Runs in this folder. Click for your worktrees and recent folders.")
            .accessibilityLabel("Folder, \(Formatting.shortenPath(store.folder))")
            .disabled(store.isRunning)
            Spacer(minLength: 4)
            if store.isRunning {
                RowAction(symbol: "stop.fill", label: "Stop", tint: NotchStyle.failure, help: "Stop the command and everything it started", rowHovered: true) { store.stop() }
            } else {
                Button("Close") { store.close() }
                    .buttonStyle(QuietButtonStyle())
                RowAction(symbol: "play.fill", label: "Run", tint: NotchStyle.success, help: "Run it here (Return)", rowHovered: true) { store.start() }
                    .disabled(store.command.isEmpty)
                    .opacity(store.command.isEmpty ? 0.45 : 1)
            }
        }
        .frame(height: 24)
    }

    /// Return on a highlighted suggestion fills the field; it never runs unread.
    private func submit(_ suggestions: [CommandSuggestion]) {
        if let selected, suggestions.indices.contains(selected) {
            pick(suggestions[selected])
        } else {
            store.start()
        }
    }

    private func pick(_ suggestion: CommandSuggestion) {
        store.pick(suggestion)
        selected = nil
        DispatchQueue.main.async { showsList = false }
    }

    private func escape(_ suggestions: [CommandSuggestion]) {
        if selected != nil { selected = nil } else { store.close() }
    }

    private func move(_ step: Int, in suggestions: [CommandSuggestion]) {
        guard !suggestions.isEmpty else { return }
        let next = (selected ?? (step > 0 ? -1 : suggestions.count)) + step
        selected = suggestions.indices.contains(next) ? next : nil
    }

    private func showFolders() {
        let menu = ClosureMenu()
        menu.addHeader("Run In")
        for item in store.folders() {
            menu.add(item.title, checked: item.path == store.folder, enabled: true) { store.pick(folder: item.path) }
        }
        menu.popUpAtMouse()
    }

    // MARK: - Suggestions

    private func list(_ suggestions: [CommandSuggestion]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, item in
                SuggestionRow(item: item, isSelected: index == selected) { pick(item) }
            }
        }
    }

    // MARK: - The result

    @ViewBuilder
    private var result: some View {
        if store.phase != .idle {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("$ " + FlashAlertFactory.displayCommand(Redactor.redact(store.ran), maxLength: 120))
                        .font(PanelFont.detailCode)
                        .foregroundColor(NotchStyle.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    state
                }
                .frame(height: 20)
                if !store.output.isEmpty { OutputView(output: store.output, height: RunBox.outputHeight) }
                footer
            }
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private var state: some View {
        switch store.phase {
        case .idle, .refused: EmptyView()
        case .running(let since):
            TimelineView(.periodic(from: since, by: 1)) { context in
                label("Running \(Formatting.formatDuration(max(1, context.date.timeIntervalSince(since))))", NotchStyle.secondaryText)
            }
        case .finished(0, let seconds): label("Done in \(Formatting.formatDuration(max(1, seconds)))", NotchStyle.success)
        case .finished(let code, _): label("Failed, exit \(code)", NotchStyle.failure)
        case .stopped: label("Stopped", NotchStyle.secondaryText)
        }
    }

    private func label(_ text: String, _ color: Color) -> some View {
        Text(text).font(PanelFont.detail.monospacedDigit()).foregroundColor(color).fixedSize()
    }

    @ViewBuilder
    private var footer: some View {
        switch store.phase {
        case .idle, .running: EmptyView()
        case .refused(let reason, let terminal, let copy):
            Text(reason)
                .font(PanelFont.detail)
                .foregroundColor(NotchStyle.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            actions(terminal: terminal, copyTitle: copy ? "Copy Command" : nil) { store.ran }
        case .finished, .stopped:
            if store.output.isEmpty {
                Text("No output.").font(PanelFont.detail).foregroundColor(NotchStyle.secondaryText)
            }
            actions(terminal: true, copyTitle: store.output.isEmpty ? nil : "Copy Output") { store.output.text }
        }
    }

    private func actions(terminal: Bool, copyTitle: String?, text: @escaping () -> String) -> some View {
        HStack(spacing: 12) {
            if let copyTitle {
                Button(copied ? "Copied" : copyTitle) {
                    Clipboard.copy(text())
                    copied = true
                }
            }
            if terminal {
                Button("Run in Terminal") { store.runInTerminal() }.help("Run the same command in a terminal window")
            }
            Spacer(minLength: 4)
            Button("Clear") { store.clearResult() }
        }
        .buttonStyle(QuietButtonStyle())
        .frame(height: 20)
    }
}

private struct SuggestionRow: View {
    let item: CommandSuggestion
    let isSelected: Bool
    let onPick: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onPick) {
            HStack(spacing: 6) {
                Image(systemName: item.isBookmark ? "bookmark" : "clock")
                    .font(.system(size: 10))
                    .foregroundColor(NotchStyle.secondaryText)
                    .frame(width: 14)
                Text(item.command).font(PanelFont.detailCode).foregroundColor(NotchStyle.primaryText).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                Spacer(minLength: 4)
                if let note = item.name ?? item.folder.map({ ($0 as NSString).lastPathComponent }) {
                    Text(note).font(PanelFont.detail).foregroundColor(NotchStyle.secondaryText).lineLimit(1).truncationMode(.middle)
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(ControlShape.shape.fill(isSelected || isHovered ? Color.white.opacity(0.10) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Put it in the field\(item.folder.map { ", to run in \(Formatting.shortenPath($0))" } ?? "")")
        .accessibilityLabel("\(item.isBookmark ? "Bookmark" : "Recent command"), \(item.name ?? item.command)")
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
        .accessibilityLabel("Output")
    }
}

/// Up and down move through the suggestions (macOS 14 and later; a click works on all).
private struct ArrowKeys: ViewModifier {
    let move: (Int) -> Void

    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.onKeyPress(keys: [.upArrow, .downArrow]) { press in
                move(press.key == .downArrow ? 1 : -1)
                return .handled
            }
        } else {
            content
        }
    }
}
