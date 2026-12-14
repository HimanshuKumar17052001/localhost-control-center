import LCCCore
import XCTest
@testable import LocalhostControlCenter

final class CommandsStoreTests: XCTestCase {
    @MainActor
    func testClusterReviewAppliesEvenWithoutAPreviouslyMarkedProductionContext() {
        let store = CommandsStore()
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        for (command, context) in [("kubectl scale deployment fixture", nil), ("deploy-alias", "prod")] {
            let event = CommandEvent(command: command, exitCode: 0, durationSeconds: 12, cwd: missing, prodContext: context)
            store.record(event)
            guard let record = store.records.first else { return XCTFail("Missing command") }
            XCTAssertTrue(record.requiresTerminalReview)
            store.rerun(record)
            XCTAssertEqual(store.actionMessage, "Copy this command and check the cluster in your terminal before running it.")
            store.actionMessage = nil
        }
        let read = CommandEvent(command: "kubectl get deployments", exitCode: 0, durationSeconds: 12)
        XCTAssertFalse(CommandRecord(event: read).requiresTerminalReview)
        // An alias the hook expanded: only its flag shows that this changes a cluster.
        let alias = CommandEvent(command: "k delete pod fixture", exitCode: 0, durationSeconds: 12, clusterChange: true)
        XCTAssertTrue(CommandRecord(event: alias).requiresTerminalReview)
    }
}
