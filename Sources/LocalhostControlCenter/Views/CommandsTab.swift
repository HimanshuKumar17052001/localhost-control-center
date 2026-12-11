import AppKit
import LCCCore
import SwiftUI

/// Long-running shell commands reported by the zsh hook.
struct CommandsTab: View {
    @ObservedObject var commands: CommandsStore

    var body: some View {
        VStack(spacing: 6) {
            if let error = commands.serverError {
                HStack(spacing: 6) {
                    Banner(text: error)
                    Button("Retry") { commands.start() }
                        .buttonStyle(PillButtonStyle())
                }
            }
            if commands.events.isEmpty {
                HookSetupHelp(isListening: commands.isListening)
            } else {
                HStack {
                    Text("Recent")
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundColor(NotchStyle.tertiaryText)
                        .help("Commands that ran longer than the hook threshold")
                    Spacer()
                    Button("Clear") { commands.clear() }
                        .buttonStyle(PillButtonStyle(tint: NotchStyle.secondaryText))
                }
                .padding(.leading, 12)
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    NotchList {
                        ForEach(commands.events) { event in
                            CommandRow(event: event, now: context.date)
                        }
                    }
                }
            }
        }
    }
}

private struct CommandRow: View {
    let event: CommandEvent
    let now: Date

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbolName)
                .font(.system(size: 13))
                .foregroundColor(symbolColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(FlashAlertFactory.displayCommand(event.command, maxLength: 120))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(NotchStyle.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(event.command)
                HStack(spacing: 6) {
                    if event.wasInterrupted {
                        Text("interrupted")
                            .foregroundColor(NotchStyle.secondaryText)
                    } else if !event.succeeded {
                        Text("exit \(String(event.exitCode))")
                            .foregroundColor(NotchStyle.failure)
                    }
                    if let cwd = event.cwd, !cwd.isEmpty {
                        Text(Formatting.truncateMiddle(Formatting.shortenPath(cwd), maxLength: 48))
                            .lineLimit(1)
                    }
                    if let term = event.termProgram, !term.isEmpty {
                        Text(term).lineLimit(1)
                    }
                }
                .font(.system(size: 10))
                .foregroundColor(NotchStyle.tertiaryText)
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 2) {
                Text(Formatting.formatDuration(event.durationSeconds))
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundColor(NotchStyle.primaryText)
                Text(Formatting.formatRelativeTime(event.finishedAt, now: now))
                    .font(.system(size: 10))
                    .foregroundColor(NotchStyle.tertiaryText)
            }
        }
        .notchRow()
    }

    private var symbolName: String {
        if event.wasInterrupted { return "stop.circle.fill" }
        return event.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill"
    }

    private var symbolColor: Color {
        if event.wasInterrupted { return NotchStyle.secondaryText }
        return event.succeeded ? NotchStyle.success : NotchStyle.failure
    }
}

/// Empty state: how to enable the zsh hook. The privacy hint stays visible; the
/// hook settings live in the tooltip of the info icon (and the README) to keep
/// the state short.
private struct HookSetupHelp: View {
    let isListening: Bool
    @State private var copied = false

    var body: some View {
        EmptyStateView(
            symbol: "terminal",
            title: "No commands yet",
            message: "Commands that run 10 seconds or longer show up here. Add this line to ~/.zshrc, then open a new terminal.",
            messageWidth: 380
        ) {
            VStack(spacing: 10) {
                codeCard
                footer
            }
            .padding(.top, 4)
        }
        // Show the checkmark for 1.5 seconds after copying, then the copy icon again.
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { copied = false }
        }
    }

    private var codeCard: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(HookSetup.zshrcLine)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundColor(NotchStyle.primaryText.opacity(0.85))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(HookSetup.zshrcLine, forType: .string)
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(copied ? NotchStyle.success : NotchStyle.secondaryText)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Copy line")
        }
        .padding(10)
        .frame(maxWidth: 440)
        .background(
            RoundedRectangle(cornerRadius: NotchStyle.cardCornerRadius, style: .continuous)
                .fill(NotchStyle.rowBackground)
        )
    }

    private var footer: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(isListening ? NotchStyle.success : NotchStyle.failure)
                        .frame(width: 6, height: 6)
                    Text(isListening ? "Listening" : "Not listening")
                }
                Text("Try: ") + Text("sleep 11").font(.system(size: 10, design: .monospaced))
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .help("Settings: LCC_MIN_SECONDS (default 10), LCC_IGNORE, LCC_SOCKET.")
            }
            // Visible, not in a tooltip: commands stay on screen during screen sharing.
            Text("Start a command with a space to keep it private.")
        }
        .font(.system(size: 10, design: .rounded))
        .foregroundColor(NotchStyle.tertiaryText)
    }
}
