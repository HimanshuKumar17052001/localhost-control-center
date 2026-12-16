import XCTest
@testable import LCCCore

/// The update's steps on real disk images with small signed apps in them.
final class AppUpdaterTests: XCTestCase {
    private var folder: URL!
    private var installed: URL { folder.appendingPathComponent("Applications/LocalhostControlCenter.app") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lcc-update-\(UUID().uuidString)")
        try makeApp(at: installed, version: "0.6.0")
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func run(_ tool: String, _ arguments: String...) throws {
        let result = try ProcessRunner.run(executable: tool, arguments: arguments, timeout: 60)
        XCTAssertEqual(result.status, 0, result.stderr)
    }

    private func makeApp(at app: URL, version: String, identifier: String = "dev.lcc.test", sign: Bool = true) throws {
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let info: NSDictionary = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "App", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version]
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: contents.appendingPathComponent("MacOS/App").path)
        if sign { try run("/usr/bin/codesign", "--force", "--sign", "-", app.path) }
    }

    private func package(version: String = "0.6.1", identifier: String = "dev.lcc.test", tamper: (URL) throws -> Void = { _ in }) throws -> AppUpdater.Package {
        let stage = folder.appendingPathComponent("stage"), image = folder.appendingPathComponent("new.dmg")
        let app = stage.appendingPathComponent("LocalhostControlCenter.app")
        try? FileManager.default.removeItem(at: stage)
        try makeApp(at: app, version: version, identifier: identifier)
        try tamper(app)
        try run("/usr/bin/hdiutil", "create", "-volname", "Test", "-srcfolder", stage.path, "-format", "UDZO", "-ov", "-quiet", image.path)
        return AppUpdater.Package(version: AppVersion(0, 6, 1), url: image, sha256: try AppUpdater.checksum(of: image))
    }

    private func version(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }

    private func prepare(_ package: AppUpdater.Package) async throws -> URL {
        try await AppUpdater.prepare(package, in: AppUpdater.makeWorkFolder(for: installed), for: installed, progress: { _ in }, checking: {})
    }

    private func assertRefused(_ package: AppUpdater.Package, _ expected: AppUpdater.Problem, line: UInt = #line) async {
        do {
            _ = try await prepare(package)
            XCTFail("not refused", line: line)
        } catch {
            XCTAssertEqual(error as? AppUpdater.Problem, expected, line: line)
        }
        XCTAssertEqual(version(of: installed), "0.6.0", "the app stays as it is", line: line)
    }

    func testTheNewVersionTakesItsPlaceAndTheOldOneIsKept() async throws {
        let new = try await prepare(try package())
        XCTAssertEqual(version(of: new), "0.6.1")
        XCTAssertEqual(version(of: installed), "0.6.0", "nothing is in place yet")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: new.deletingLastPathComponent().path).sorted(), ["LocalhostControlCenter.app", "image"], "the download is gone and the image is detached")
        try AppUpdater.checkAgain(new, version: AppVersion(0, 6, 1), target: installed, current: "0.6.0")
        XCTAssertThrowsError(try AppUpdater.checkAgain(new, version: AppVersion(0, 6, 1), target: installed, current: "0.5.9"), "brew was quicker")
        try AppUpdater.swap(new, installed)
        XCTAssertEqual(version(of: installed), "0.6.1")
        XCTAssertEqual(version(of: new), "0.6.0")
        try AppUpdater.swap(new, installed)
        XCTAssertEqual(version(of: installed), "0.6.0", "the same step undoes it")
        // Days later, after a cleanup of temporary files.
        try FileManager.default.removeItem(at: new.appendingPathComponent("Contents/MacOS/App"))
        XCTAssertThrowsError(try AppUpdater.checkAgain(new, version: AppVersion(0, 6, 1), target: installed, current: "0.6.0"))
        AppUpdater.discard(new.deletingLastPathComponent())
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.deletingLastPathComponent().path))
    }

    /// The app quits while the image is attached.
    func testNothingIsLeftOfAnUpdateThatWasCutShort() throws {
        let package = try package()
        let work = try AppUpdater.makeWorkFolder(for: installed), mount = work.appendingPathComponent("image")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", "attach", package.url.path, "-nobrowse", "-readonly", "-quiet", "-mountpoint", mount.path)
        XCTAssertTrue(AppUpdater.isAttached(mount))
        AppUpdater.discard(work)
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.path), "detached and deleted")
    }

    func testAnythingUnexpectedIsThrownAway() async throws {
        var wrongSum = try package()
        wrongSum.sha256 = String(repeating: "0", count: 64)
        await assertRefused(wrongSum, .checksum)
        await assertRefused(try package(version: "0.5.0"), .wrongApp("another version"))
        await assertRefused(try package(identifier: "com.example.other"), .wrongApp("another app"))
        await assertRefused(try package { try Data("x".utf8).write(to: $0.appendingPathComponent("Contents/added")) }, .wrongApp("its signature is not valid"))
        var gone = try package()
        gone.url = folder.appendingPathComponent("gone.dmg")
        do { _ = try await prepare(gone); XCTFail("not refused") } catch {
            guard case .download? = error as? AppUpdater.Problem else { return XCTFail("\(error)") }
        }
        let garbage = folder.appendingPathComponent("garbage.dmg")
        try Data("not an image".utf8).write(to: garbage)
        do { _ = try await prepare(.init(version: AppVersion(0, 6, 1), url: garbage, sha256: try AppUpdater.checksum(of: garbage))); XCTFail("not refused") } catch {
            guard case .unpack? = error as? AppUpdater.Problem else { return XCTFail("\(error)") }
        }
    }

    func testWhereTheAppCannotReplaceItself() throws {
        XCTAssertEqual(try AppUpdater.target(bundlePath: installed.path).path, installed.path)
        func problem(_ path: String) -> AppUpdater.Problem? {
            do { _ = try AppUpdater.target(bundlePath: path); return nil } catch { return error as? AppUpdater.Problem }
        }
        XCTAssertEqual(problem("/Users/me/lcc/.build/debug"), .notAnApp)
        XCTAssertEqual(problem("/private/var/folders/x/AppTranslocation/1/d/LocalhostControlCenter.app"), .diskImage)
        XCTAssertEqual(problem("/Volumes/Localhost Control Center/LocalhostControlCenter.app"), .diskImage)
        XCTAssertEqual(problem("/System/Applications/Chess.app"), .notWritable("/System/Applications"))
    }

    func testTheTapSaysWhichVersionAndChecksum() throws {
        let sum = String(repeating: "ab", count: 32)
        let cask = """
        cask "localhost-control-center" do
          version "0.6.1"
          sha256 "\(sum)"

          url "https://example.com/elsewhere-#{version}.dmg"
        end
        """
        let package = try XCTUnwrap(AppUpdater.parseCask(cask))
        XCTAssertEqual(package.version, AppVersion(0, 6, 1))
        XCTAssertEqual(package.sha256, sum)
        XCTAssertEqual(package.url.absoluteString, "https://github.com/HimanshuKumar17052001/localhost-control-center/releases/download/v0.6.1/LocalhostControlCenter-0.6.1.dmg",
                       "always the app's own release, whatever the file says")
        XCTAssertNil(AppUpdater.parseCask("version \"latest\"\nsha256 :no_check"))
        XCTAssertNil(AppUpdater.parseCask("404: Not Found"))
    }

    func testFindsARunningProgramByItsPath() throws {
        let app = installed.appendingPathComponent("Contents/MacOS/App")
        try FileManager.default.removeItem(at: app)
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: app.path)
        // A copy of a system program runs only with a signature of its own.
        try run("/usr/bin/codesign", "--force", "--sign", "-", app.path)
        let path = app.path
        let process = Process()
        process.executableURL = app
        process.arguments = ["30"]
        XCTAssertNil(ProcessInfoReader.pid(running: path))
        try process.run()
        XCTAssertEqual(ProcessInfoReader.pid(running: path), process.processIdentifier)
        process.terminate()
        process.waitUntilExit()
        XCTAssertNil(ProcessInfoReader.pid(running: path))
    }
}
