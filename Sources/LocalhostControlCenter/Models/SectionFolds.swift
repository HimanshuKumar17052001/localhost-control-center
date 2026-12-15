import Combine
import Foundation
import LCCCore

/// Which panel sections are folded to their header. Every section starts open; a
/// section the user folds stays folded, across launches too, until they open it
/// again. Going to a section on purpose (its link in the header, a toast that opens
/// the panel there) opens it.
@MainActor
final class SectionFolds: ObservableObject {
    static let shared = SectionFolds()
    static let defaultsKey = "collapsedSections"

    @Published private(set) var collapsed: Set<PanelTab>
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        collapsed = Set((defaults.stringArray(forKey: SectionFolds.defaultsKey) ?? []).compactMap(PanelTab.init(rawValue:)))
    }

    func isCollapsed(_ tab: PanelTab) -> Bool { collapsed.contains(tab) }

    func toggle(_ tab: PanelTab) { set(tab, collapsed: !isCollapsed(tab)) }

    func expand(_ tab: PanelTab) { set(tab, collapsed: false) }

    func set(_ tab: PanelTab, collapsed fold: Bool) {
        var next = collapsed
        if fold { next.insert(tab) } else { next.remove(tab) }
        save(next)
    }

    /// Every section folded, or every section open.
    func setAll(collapsed fold: Bool) { save(fold ? Set(PanelTab.allCases) : []) }

    /// This section open, every other one folded.
    func showOnly(_ tab: PanelTab) { save(Set(PanelTab.allCases).subtracting([tab])) }

    private func save(_ next: Set<PanelTab>) {
        guard next != collapsed else { return }
        collapsed = next
        if next.isEmpty {
            defaults.removeObject(forKey: SectionFolds.defaultsKey)
        } else {
            defaults.set(next.map(\.rawValue).sorted(), forKey: SectionFolds.defaultsKey)
        }
    }
}
