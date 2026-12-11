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
                    Text("Commands that ran longer than the hook threshold")
                        .font(.system(size: 10))
                        .foregroundColor(NotchStyle.tertiaryText)
                    Spacer()
                    Button("Clear") { commands.clear() }
                        .buttonStyle(PillButtonStyle())
                }
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(commands.events) { event in
                                CommandRow(event: event, now: context.date)
                            }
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
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(NotchStyle.primaryText)
                Text(Formatting.formatRelativeTime(event.finishedAt, now: now))
                    .font(.system(size: 10))
                    .foregroundColor(NotchStyle.tertiaryText)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(NotchStyle.rowBackground))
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

/// Empty state: how to enable the zsh hook.
private struct HookSetupHelp: View {
    let isListening: Bool
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No finished commands yet")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(NotchStyle.primaryText)
            Text("Commands that run 10 seconds or longer show up here and flash the notch when they finish. Add this line to ~/.zshrc, then open a new terminal:")
                .font(.system(size: 11))
                .foregroundColor(NotchStyle.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Text(HookSetup.zshrcLine)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(NotchStyle.primaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(NotchStyle.rowBackground))
            HStack(spacing: 8) {
                Button(copied ? "Copied" : "Copy Line") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(HookSetup.zshrcLine, forType: .string)
                    copied = true
                }
                .buttonStyle(PillButtonStyle())
                Text("Try it with: sleep 11")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(NotchStyle.tertiaryText)
                Spacer()
                Label(isListening ? "Listening" : "Not listening", systemImage: isListening ? "dot.radiowaves.left.and.right" : "xmark.circle")
                    .font(.system(size: 10))
                    .foregroundColor(isListening ? NotchStyle.success : NotchStyle.failure)
            }
            Text("Settings: LCC_MIN_SECONDS (default 10), LCC_IGNORE, LCC_SOCKET. Start a command with a space to keep it private.")
                .font(.system(size: 10))
                .foregroundColor(NotchStyle.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
