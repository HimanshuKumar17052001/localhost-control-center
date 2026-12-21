import AppKit
import LCCCore
import SwiftUI
import XCTest
@testable import LocalhostControlCenter

/// The real panel in a window off screen, with stores that never start. What it reports
/// as its height must be what its content needs, however quickly rows come and go.
@MainActor
final class PanelLayoutTests: XCTestCase {
    private let state = NotchState()
    private let alerts = AlertCenter()
    private let containers = ContainersStore()
    private let commands = CommandsStore(socketPath: "/nowhere")
    private let bookmarks = BookmarksStore(path: NSTemporaryDirectory() + "lcc-none-\(UUID().uuidString).json")
    private let worktrees = WorktreesStore(git: nil, path: "/nowhere", home: "/nowhere")
    private var reported: [CGFloat] = []
    private var window: NSWindow!

    private func show() {
        SectionFolds.shared.setAll(collapsed: false)
        let view = PanelView(
            state: state, alerts: alerts, ports: PortsStore(containers: containers, bookPath: "/nowhere", scanAll: { [] }), containers: containers,
            commands: commands, bookmarks: bookmarks, kube: KubeStore(), aws: AWSStore(), disk: DiskStore(), agents: AgentsStore(),
            worktrees: worktrees, quickRun: QuickRunStore(records: NSTemporaryDirectory() + "lcc-runs-\(UUID().uuidString).json"), updates: UpdatesStore(), welcome: WelcomeStore(),
            onHeightChange: { [unowned self] in reported.append($0) }, onShowMenu: {}
        )
        window = NSWindow(contentRect: NSRect(x: -5_000, y: -5_000, width: 352, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 352).frame(maxHeight: .infinity, alignment: .top))
        window.orderFrontRegardless()
        settle()
    }

    private func settle(_ seconds: TimeInterval = 0.25) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    override func tearDown() {
        window?.close()
        window = nil
    }

    /// With every section there and needing attention, the links must leave the run and the
    /// menu button their room: a row that is too wide pushed the menu button off the panel.
    func testTheLinksNeverOutgrowTheirRoom() {
        let counts: [PanelTab: String] = [.agents: "12", .ports: "128", .containers: "10/12", .disk: "10%"]
        let worst = PanelTab.allCases.map { PanelLinks.Item(tab: $0, count: counts[$0], dot: $0 == .commands || $0 == .bookmarks ? nil : .red) }
        let usual = [PanelTab.ports, .containers, .commands].map { PanelLinks.Item(tab: $0) }
        func width(_ view: some View) -> CGFloat { NSHostingView(rootView: view).fittingSize.width }

        let links = PanelLinks(items: worst) { _ in }
        XCTAssertGreaterThan(width(links.row(gap: 6)), PanelLinks.room, "the names don't fit here")
        XCTAssertLessThanOrEqual(width(links.row(gap: 4, symbols: Set(PanelTab.allCases))), PanelLinks.room)
        for items in [worst, usual, Array(worst.dropLast()), Array(worst.prefix(6))] {
            XCTAssertEqual(width(PanelLinks(items: items) { _ in }.frame(width: PanelLinks.room)), PanelLinks.room)
        }
        // The few most people have keep their names, well apart.
        XCTAssertLessThanOrEqual(width(PanelLinks(items: usual) { _ in }.row(gap: 12)), PanelLinks.room)
    }

    func testTheReportedHeightFollowsRowsThatComeAndGo() throws {
        show()
        let resting = try XCTUnwrap(reported.last)
        bookmarks.notice = BookmarksStore.Notice(text: "x")
        settle()
        let taller = try XCTUnwrap(reported.last)
        XCTAssertGreaterThan(taller, resting + 20)
        bookmarks.notice = nil
        settle()
        XCTAssertEqual(reported.last, resting)

        var wrong: [Int] = []
        for round in 0..<30 {
            // A row for a moment, as "Updating sizes…" is, with another change beside it.
            bookmarks.notice = BookmarksStore.Notice(text: "x")
            if round % 3 > 0 { settle(Double(round % 7) * 0.003) }
            commands.actionMessage = "y"
            if round % 2 == 0 { settle(Double(round % 5) * 0.003) }
            bookmarks.notice = nil
            if round % 4 == 0 { settle(0.004) }
            commands.actionMessage = nil
            settle(0.05)
            if reported.last != resting { wrong.append(round) }
        }
        XCTAssertEqual(wrong, [], "stuck at \(reported.last ?? 0), not \(resting)")
    }
}
