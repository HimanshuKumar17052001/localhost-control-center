import AppKit
import LCCCore
import SwiftUI

/// Finished commands reported by the zsh hook: long ones and failed ones.
struct CommandsSection: View {
    @ObservedObject var commands: CommandsStore
    /// Bookmark on a row hands its command to the Bookmarks section's form. Not
    /// observed: the rows do not change with the bookmarks.
    let bookmarks: BookmarksStore
    /// The hook setup opened by the info button closes with the panel. Not observed,
    /// so opening and closing do not re-render the section.
    let state: NotchState
    /// Scrolls the panel to its end, so the hook setup opened by the info button is
    /// in view even when the panel is at its full height.
    var revealEnd: () -> Void = {}
    @State private var showsSetup = false

    var body: some View {
        PanelSection(title: "Commands", count: String(commands.records.count)) {
            if !commands.records.isEmpty {
                Button("Clear") { commands.clear() }
                    .buttonStyle(QuietButtonStyle())
                    .help("Clear the list")
            }
        } content: {
            VStack(spacing: 0) {
                if let error = commands.serverError {
                    Banner(text: error)
                }
                if let message = commands.actionMessage {
                    Banner(text: message) { commands.actionMessage = nil }
                }
                if commands.records.isEmpty && !commands.hookWorks {
                    HookSetupHelp(isListening: commands.isListening, onRetry: commands.serverError == nil ? nil : { commands.start() })
                } else if commands.records.isEmpty {
                    // The hook has reported: one quiet row that says when. The info button
                    // opens the setup below it (and closes it again).
                    CompactNote(symbol: "terminal", text: emptyText, detail: emptyDetail) {
                        IconButton(
                            symbol: showsSetup ? "info.circle.fill" : "info.circle",
                            help: showsSetup ? "Hide hook setup" : "Show hook setup",
                            tint: showsSetup ? NotchStyle.primaryText : NotchStyle.secondaryText
                        ) {
                            showsSetup.toggle()
                        }
                    }
                    if showsSetup {
                        HookSetupHelp(isListening: commands.isListening, showsStatus: false)
                            .onAppear { DispatchQueue.main.async { revealEnd() } }
                    }
                } else {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        LimitedList(items: commands.records) { record in
                            CommandRow(record: record, now: context.date) {
                                commands.rerun(record)
                            } onBookmark: {
                                bookmarks.prepare(record)
                                state.jump(to: .bookmarks)
                            }
                        }
                    }
                }
            }
        }
        .onReceive(state.$isExpanded.removeDuplicates()) { open in
            if !open && showsSetup { showsSetup = false }
        }
    }

    private var emptyText: String {
        if case .reportedBefore = commands.hookStatus { return "No shell has reported since launch" }
        return "No commands since launch"
    }

    private var emptyDetail: String? {
        switch commands.hookStatus {
        case .connected(let at):
            return "Hook reported at \(at.formatted(date: .omitted, time: .shortened))"
        case .reportedBefore:
            return "Worked before. A new tab reports at once."
        case .notSetUp:
            return nil
        }
    }
}

private struct CommandRow: View {
    let record: CommandRecord
    let now: Date
    let onRerun: () -> Void
    let onBookmark: () -> Void
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared
    @State private var copied = false

    private var event: CommandEvent { record.event }
    private var failed: Bool { !event.succeeded && !event.endedOnPurpose }

    /// Hovered, or focused from the keyboard: the row shows its actions.
    private var revealed: Bool { isHovered || keyboard.reveals(focus) }

    var body: some View {
        HStack(spacing: 8) {
            RowIcon(symbol: symbolName, color: symbolColor)
                .accessibilityLabel(statusDescription)

            RowText {
                Text(FlashAlertFactory.displayCommand(record.display, maxLength: 160))
                    .font(PanelFont.code)
                    .foregroundColor(NotchStyle.primaryText)
                    .truncationMode(.middle)
                    .help(record.display)
            } detail: {
                if let prod = event.prodContext {
                    // A production change the user said y to in the terminal.
                    Text("exit \(String(event.exitCode)), \(Formatting.formatDuration(event.durationSeconds)), ran on \(KubeProduction.shortName(prod)), you confirmed")
                        .truncationMode(.middle)
                        .accessibilityLabel("Ran on production, you confirmed")
                } else {
                    if event.wasInterrupted { Text("interrupted") }
                    if event.stoppedByApp { Text("you stopped it") }
                    if let cwd = event.cwd, !cwd.isEmpty {
                        Text(Formatting.shortenPath(cwd)).font(PanelFont.detailCode).truncationMode(.middle)
                    }
                    if let term = event.termProgram, !term.isEmpty {
                        Text(term.replacingOccurrences(of: ".app", with: ""))
                    }
                }
            }

            Spacer(minLength: 4)

            if event.prodContext != nil && !revealed {
                Badge(text: "Prod", color: NotchStyle.failure, help: "Ran on a production context after you confirmed it in the terminal")
                    .accessibilityLabel("Production")
            }

            if revealed, !record.requiresTerminalReview {
                IconButton(symbol: "arrow.clockwise", help: "Re-run in a new terminal window", action: onRerun)
                    .focused($focus, equals: .action(0))
            }
            if revealed {
                IconButton(symbol: copied ? "checkmark" : "doc.on.doc", help: copyHelp,
                           tint: copied ? NotchStyle.success : NotchStyle.secondaryText, action: copy)
                    .focused($focus, equals: .action(1))
                IconButton(symbol: "bookmark", help: "Bookmark this command", action: onBookmark)
                    .focused($focus, equals: .action(2))
            }

            // A production row says exit and duration in its detail; at rest the Prod
            // badge stands in for this column, which still gives the time on hover.
            if event.prodContext == nil || revealed {
            VStack(alignment: .trailing, spacing: 0) {
                // A failure shows its exit code beside the red glyph, so it does not
                // rely on color alone.
                Text(failed ? "exit \(String(event.exitCode))" : Formatting.formatDuration(event.durationSeconds))
                    .font(PanelFont.number)
                    .foregroundColor(failed ? NotchStyle.failure : NotchStyle.primaryText)
                Text(revealed ? CommandRow.absolute(event.finishedAt) : timeLine)
                    .font(PanelFont.detail)
                    .foregroundColor(NotchStyle.secondaryText)
            }
            .lineLimit(1)
            }
        }
        .panelRow(hovered: revealed)
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        .onCopyKey(copy)
        // One element per row. Its actions are named, so VoiceOver and other assistive
        // apps reach them without hovering, and nothing runs on a plain activation.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(statusDescription), \(record.display)")
        .accessibilityValue(accessibilityDetail)
        .rowCommands(FlashAlertFactory.displayCommand(record.display, maxLength: 60), commands)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { copied = false }
        }
    }

    private var commands: [RowCommand] {
        var list: [RowCommand] = []
        if !record.requiresTerminalReview {
            list.append(RowCommand(title: "Re-run in a new terminal window", risky: true, action: onRerun))
        }
        list.append(RowCommand(title: copyHelp, action: copy))
        list.append(RowCommand(title: "Bookmark", action: onBookmark))
        return list
    }

    private var copyHelp: String {
        record.requiresTerminalReview ? "Copy command to review the cluster in Terminal" : "Copy command"
    }

    private func copy() {
        Clipboard.copy(event.command)
        copied = true
    }

    private var accessibilityDetail: String {
        if let prod = event.prodContext {
            return "ran on \(KubeProduction.shortName(prod)), you confirmed, exit \(String(event.exitCode)), \(Formatting.formatDuration(event.durationSeconds)), \(timeLine)"
        }
        var parts: [String] = []
        if event.wasInterrupted { parts.append("interrupted") }
        if event.stoppedByApp { parts.append("you stopped it") }
        if let cwd = event.cwd, !cwd.isEmpty { parts.append(Formatting.shortenPath(cwd)) }
        if let term = event.termProgram, !term.isEmpty { parts.append(term.replacingOccurrences(of: ".app", with: "")) }
        parts.append(failed ? timeLine : "\(Formatting.formatDuration(event.durationSeconds)), \(timeLine)")
        return parts.joined(separator: ", ")
    }

    private var timeLine: String {
        let relative = Formatting.formatRelativeTime(event.finishedAt, now: now)
        return failed ? "\(Formatting.formatDuration(event.durationSeconds)) · \(relative)" : relative
    }

    private var symbolName: String {
        if event.endedOnPurpose { return "stop.circle.fill" }
        return event.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill"
    }

    private var symbolColor: Color {
        if event.endedOnPurpose { return NotchStyle.secondaryText }
        return event.succeeded ? NotchStyle.success : NotchStyle.failure
    }

    private var statusDescription: String {
        if event.wasInterrupted { return "Interrupted" }
        if event.stoppedByApp { return "Stopped by you" }
        return event.succeeded ? "Succeeded" : "Failed with exit code \(event.exitCode)"
    }

    /// "01:10:42", "Yesterday 23:02:10" or "12 Dec, 01:10".
    static func absolute(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .standard)
        if calendar.isDateInToday(date) { return time }
        if calendar.isDateInYesterday(date) { return "Yesterday \(time)" }
        return date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}

/// Empty state: how to turn on the zsh hook, in a few lines. Also shown under the
/// info button once the hook works, then without the status line (the row above
/// already says there are no commands).
private struct HookSetupHelp: View {
    let isListening: Bool
    var showsStatus = true
    var onRetry: (() -> Void)?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showsStatus {
                HStack(spacing: 6) {
                    Circle()
                        .fill(isListening ? NotchStyle.success : NotchStyle.failure)
                        .frame(width: 6, height: 6)
                    Text(isListening ? "No commands yet" : "Not listening for shell events")
                        .font(PanelFont.title)
                        .foregroundColor(NotchStyle.primaryText)
                    Spacer(minLength: 4)
                    if let onRetry {
                        Button("Retry", action: onRetry).buttonStyle(QuietButtonStyle())
                    }
                }
            }
            Text("Long commands (10s+) and failures (2s+) show up here once ~/.zshrc has this line. The app can add it for you, after asking:")
                .font(PanelFont.detail)
                .foregroundColor(NotchStyle.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 6) {
                Text(HookSetup.zshrcLine)
                    .font(PanelFont.detailCode)
                    .foregroundColor(NotchStyle.secondaryText)
                    .textSelection(.enabled)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                IconButton(symbol: copied ? "checkmark" : "doc.on.doc", help: "Copy line", tint: copied ? NotchStyle.success : NotchStyle.secondaryText) {
                    Clipboard.copy(HookSetup.zshrcLine)
                    copied = true
                }
            }
            RowAction(symbol: "plus", label: "Add to ~/.zshrc…", tint: NotchStyle.info,
                      help: "Shows the change and saves a copy of ~/.zshrc before making it", rowHovered: true) {
                NotificationCenter.default.post(name: zshHookSetupRequested, object: nil)
            }
            Text("Start a command with a space to keep it private. Events stay on this Mac.")
                .font(PanelFont.detail)
                .foregroundColor(NotchStyle.secondaryText)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .reportsRowFrame()
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { copied = false }
        }
    }
}
