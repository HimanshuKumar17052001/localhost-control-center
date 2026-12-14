import XCTest
@testable import LocalhostControlCenter

/// In an open row menu, Tab and the down arrow highlight the first item, and Return
/// chooses it. The first item must therefore never stop, kill, restart or switch anything.
final class RowCommandTests: XCTestCase {
    private func command(_ title: String, risky: Bool = false) -> RowCommand {
        RowCommand(title: title, risky: risky) {}
    }

    private func titles(_ list: [RowCommand]) -> [String] { list.map(\.title) }

    func testHarmlessActionsComeBeforeRiskyOnes() {
        let list = RowCommand.ordered([
            command("Kill with SIGTERM", risky: true),
            command("Stop container web", risky: true),
            command("Name this port"),
            command("Copy command"),
        ], title: "Port 3000")

        XCTAssertEqual(titles(list), ["Name this port", "Copy command", "Kill with SIGTERM", "Stop container web"])
        XCTAssertFalse(list[0].risky)
    }

    func testARowWithOnlyRiskyActionsStartsWithCopyDetails() {
        let list = RowCommand.ordered([command("Stop with SIGTERM", risky: true)], title: "Tunnel to db:5432")

        XCTAssertEqual(titles(list), [RowCommand.copyDetailsTitle, "Stop with SIGTERM"])
        XCTAssertFalse(list[0].risky)
    }

    func testHarmlessOnlyAndEmptyListsAreUnchanged() {
        XCTAssertEqual(titles(RowCommand.ordered([command("Reveal in Finder")], title: "Caches")), ["Reveal in Finder"])
        XCTAssertTrue(RowCommand.ordered([], title: "Busy row").isEmpty)
    }

    func testTheMenuPutsADividerAboveTheRiskyItems() {
        func layout(_ commands: [RowCommand]) -> [String] {
            RowCommand.menuLayout(RowCommand.ordered(commands, title: "row")).map { $0?.title ?? "---" }
        }
        XCTAssertEqual(layout([command("Kill with SIGTERM", risky: true), command("Name this port")]),
                       ["Name this port", "---", "Kill with SIGTERM"])
        XCTAssertEqual(layout([command("Restart container", risky: true)]),
                       [RowCommand.copyDetailsTitle, "---", "Restart container"])
        XCTAssertEqual(layout([command("Copy command"), command("Reveal in Finder")]),
                       ["Copy command", "Reveal in Finder"])
    }

    func testTheFirstItemIsNeverRisky() {
        let mixes: [[RowCommand]] = [
            [command("Re-run in a new terminal window", risky: true), command("Copy command")],
            [command("Stop treating as production", risky: true), command("Switch to staging", risky: true)],
            [command("Restart container", risky: true)],
            [command("Force kill with SIGKILL", risky: true), command("Keep, do not list again")],
        ]
        for mix in mixes {
            let list = RowCommand.ordered(mix, title: "row")
            XCTAssertEqual(list.first?.risky, false, "first of \(titles(list))")
            XCTAssertEqual(list.filter(\.risky).count, mix.filter(\.risky).count, "keeps every risky action of \(titles(mix))")
        }
    }
}
