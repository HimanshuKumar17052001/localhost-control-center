import Foundation
import LCCCore
import XCTest
@testable import LocalhostControlCenter

/// The welcome of a new install: shown once, step by step, never to someone who used the app.
@MainActor
final class WelcomeStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        suite = "lcc-welcome-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func makeStore(hook: @escaping () -> Bool = { false }, ran: @escaping (WelcomeStore.Step.Kind) -> Void = { _ in }) -> WelcomeStore {
        let store = WelcomeStore(defaults: defaults)
        store.hasZshHook = hook
        store.opensAtLogin = { false }
        store.agents = { [(.claude, false), (.codex, true)] }
        store.perform = ran
        return store
    }

    func testANewInstallSeesItUntilDone() {
        var hooked = false
        var ran: [WelcomeStore.Step.Kind] = []
        let store = makeStore(hook: { hooked }, ran: { kind in ran.append(kind); if kind == .zshHook { hooked = true } })
        store.begin(isNewInstall: true)
        XCTAssertTrue(store.isShowing)
        XCTAssertTrue(store.opensPanel)
        XCTAssertEqual(store.steps.map(\.title), ["Terminal commands", "Open at login", "Claude Code", "Codex"])
        XCTAssertEqual(store.steps.map(\.isDone), [false, false, false, true])

        store.run(store.steps[0])
        XCTAssertEqual(ran, [.zshHook])
        XCTAssertTrue(store.steps[0].isDone, "it says so at once")
        store.run(store.steps[3])
        XCTAssertEqual(ran, [.zshHook], "a step that is done does nothing")

        // Quit before Done: it's there at the next launch.
        let again = makeStore()
        again.begin(isNewInstall: false)
        XCTAssertTrue(again.isShowing)
        XCTAssertFalse(again.opensPanel, "the panel opens by itself once, at the first launch")
        again.finish()
        XCTAssertFalse(again.isShowing)
        let later = makeStore()
        later.begin(isNewInstall: true)
        XCTAssertFalse(later.isShowing, "gone for good")
    }

    func testSomeoneWhoUsedTheAppBeforeNeverSeesIt() {
        let store = makeStore()
        store.begin(isNewInstall: false)
        XCTAssertFalse(store.isShowing)
        XCTAssertTrue(store.steps.isEmpty)
        XCTAssertTrue(defaults.bool(forKey: WelcomeStore.doneKey))
    }

    func testWithoutTheAppBundleThereIsNoLoginStep() {
        let store = makeStore()
        store.opensAtLogin = { nil }
        store.agents = { [] }
        store.begin(isNewInstall: true)
        XCTAssertEqual(store.steps.map(\.kind), [.zshHook])
    }
}
