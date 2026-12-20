import SwiftUI

/// The welcome at the top of the panel of a new install: a step per row, each with its own
/// button, and Done.
struct WelcomeSection: View {
    @ObservedObject var welcome: WelcomeStore

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Welcome").font(PanelFont.titleBold).foregroundColor(NotchStyle.primaryText)
                Spacer(minLength: 8)
                Button(allDone ? "Done" : "Skip") { welcome.finish() }
                    .buttonStyle(QuietButtonStyle())
                    .help("Close this for good. The menu has the same steps.")
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)
            Text(allDone ? "All set. The menu has these steps too." : "A few steps make it work best. Each shows what it changes first.")
                .font(PanelFont.detail).foregroundColor(NotchStyle.secondaryText)
                .padding(.horizontal, 6)
                .padding(.bottom, 2)
            ForEach(welcome.steps) { step in
                CompactNote(symbol: step.isDone ? "checkmark.circle.fill" : "circle", text: step.title, detail: step.isDone ? "Done" : step.detail,
                            tint: step.isDone ? NotchStyle.success : NotchStyle.secondaryText) {
                    if !step.isDone {
                        RowAction(symbol: "arrow.right.circle", label: step.button, tint: NotchStyle.info, help: step.detail, rowHovered: true) { welcome.run(step) }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(step.title), \(step.isDone ? "done" : "not done")")
            }
        }
        .padding(.bottom, 4)
        .background(RoundedRectangle(cornerRadius: NotchStyle.rowCornerRadius, style: .continuous).fill(NotchStyle.hoverFill))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Welcome")
    }

    private var allDone: Bool { welcome.steps.allSatisfy(\.isDone) }
}
