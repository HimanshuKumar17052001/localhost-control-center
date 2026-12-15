import LCCCore
import SwiftUI

/// The last section, only while the disk is almost full: the five largest developer
/// folders over 1 GB, each with Reveal in Finder. It sizes them when the panel opens
/// (cached for 5 minutes) and deletes nothing.
struct DiskSection: View {
    @ObservedObject var disk: DiskStore

    var body: some View {
        PanelSection(tab: .disk, title: "Disk", count: disk.space.map { "\($0.percentLabel) free" }) {
            Button("Hide for today") { disk.hideForToday() }
                .buttonStyle(QuietButtonStyle())
                .help("Hide the disk warning for today")
                .accessibilityLabel("Hide the disk warning for today")
        } content: {
            VStack(spacing: 0) {
                if let scan = disk.scan {
                    if scan.folders.isEmpty {
                        CompactNote(symbol: "checkmark.circle", text: "No developer folder is over 1 GB", detail: "Check Downloads and Trash in Finder.")
                    }
                    ForEach(scan.folders) { folder in
                            DiskFolderRow(folder: folder, isGone: disk.goneIDs.contains(folder.id)) { disk.reveal(folder) }
                    }
                    if scan.skippedForPermission > 0 {
                        let count = scan.skippedForPermission
                        CompactNote(symbol: "lock", text: "Skipped \(count) \(count == 1 ? "folder" : "folders") that needs permission",
                                    detail: "In Desktop, Documents, Downloads or iCloud Drive")
                    }
                }
                // Only before the first result, and from the first frame, so the panel does
                // not change height twice. A later scan says so in the line below: a row
                // that comes and goes would make the panel jump at every scan.
                if disk.scan == nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).frame(width: 16)
                        Text("Looking for big folders…")
                            .font(PanelFont.title)
                            .foregroundColor(NotchStyle.secondaryText)
                        Spacer(minLength: 4)
                    }
                    .panelRow(hovered: false)
                }
                Text(disk.scan != nil && disk.isScanning ? "Updating sizes…" : "Nothing is deleted. Reveal the folder and decide in Finder.")
                    .font(PanelFont.detail)
                    .foregroundColor(NotchStyle.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .reportsRowFrame()
            }
        }
    }
}

private struct DiskFolderRow: View {
    let folder: DiskFolder
    let isGone: Bool
    let onReveal: () -> Void
    @State private var isHovered = false
    @FocusState private var focus: RowFocus?
    @ObservedObject private var keyboard = KeyboardNavigation.shared

    /// Hovered, or focused from the keyboard: the row shows its actions.
    private var revealed: Bool { isHovered || keyboard.reveals(focus) }

    var body: some View {
        HStack(spacing: 8) {
            RowIcon(symbol: folder.revealPath == nil ? "shippingbox" : "folder")
            RowText {
                Text(folder.title).font(PanelFont.title).foregroundColor(NotchStyle.primaryText).truncationMode(.middle)
            } detail: {
                Text(isGone ? "Folder is gone" : folder.detail).truncationMode(.middle)
            }
            .help(folder.revealPath.map { "\($0) · \(folder.sizeLabel) on disk" } ?? folder.detail)
            Spacer(minLength: 4)
            if revealed, !isGone, folder.revealPath != nil {
                RowAction(
                    symbol: "folder", label: "Reveal in Finder", tint: NotchStyle.info,
                    help: "Show it in Finder", rowHovered: true, action: onReveal
                )
                .focused($focus, equals: .action(0))
                .accessibilityLabel("Reveal \(folder.title) in Finder")
            } else {
                Text(folder.sizeLabel)
                    .font(PanelFont.number)
                    .foregroundColor(NotchStyle.primaryText)
                    .fixedSize()
            }
        }
        .panelRow(hovered: revealed)
        .onHover { isHovered = $0 }
        .rowFocus($focus)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(folder.title), \(folder.sizeLabel)")
        .accessibilityValue(isGone ? "Folder is gone" : folder.detail)
        .rowCommands(folder.title, !isGone && folder.revealPath != nil ? [RowCommand(title: "Reveal in Finder", action: onReveal)] : [])
    }
}
