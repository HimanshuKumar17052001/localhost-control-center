import XCTest
@testable import LCCCore

final class HookSetupTests: XCTestCase {
    private var directory: String!

    override func setUpWithError() throws {
        directory = (NSTemporaryDirectory() as NSString).appendingPathComponent("lcc-hook-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(atPath: directory)
        }
    }

    func testZshrcLineSourcesTheInstalledHook() {
        let installed = AppPaths(homeDirectory: "$HOME").installedHookPath
        XCTAssertEqual(HookSetup.zshrcLine, "[[ -r \"\(installed)\" ]] && source \"\(installed)\"")
    }

    func testHookScriptDocumentsTheSameLine() throws {
        let script = try String(contentsOfFile: TestSupport.hookScriptPath, encoding: .utf8)
        XCTAssertTrue(script.contains(HookSetup.zshrcLine), "shell/lcc.zsh header must show HookSetup.zshrcLine")
    }

    func testInstallCreatesPrivateDirectoryAndOverwrites() throws {
        let source = URL(fileURLWithPath: TestSupport.hookScriptPath)
        let destination = (directory as NSString).appendingPathComponent("nested/lcc.zsh")

        try HookSetup.install(from: source, to: destination)
        let attributes = try FileManager.default.attributesOfItem(atPath: (destination as NSString).deletingLastPathComponent)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertTrue(HookSetup.isInstalled(source, at: destination))

        try Data("# old version\n".utf8).write(to: URL(fileURLWithPath: destination))
        XCTAssertFalse(HookSetup.isInstalled(source, at: destination))
        try HookSetup.install(from: source, to: destination)
        XCTAssertEqual(FileManager.default.contents(atPath: destination), try Data(contentsOf: source))
        let fileAttributes = try FileManager.default.attributesOfItem(atPath: destination)
        XCTAssertEqual((fileAttributes[.posixPermissions] as? NSNumber)?.intValue, 0o644)
    }

    func testMissingSourceThrows() {
        let missing = URL(fileURLWithPath: (directory as NSString).appendingPathComponent("missing.zsh"))
        XCTAssertThrowsError(try HookSetup.install(from: missing, to: (directory as NSString).appendingPathComponent("lcc.zsh"))) { error in
            XCTAssertEqual(error as? HookSetupError, .sourceMissing(missing.path))
        }
        XCTAssertFalse(HookSetup.isInstalled(nil, at: (directory as NSString).appendingPathComponent("lcc.zsh")))
    }
}
