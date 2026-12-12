import XCTest
@testable import LCCCore

final class ProtectedFoldersTests: XCTestCase {
    private let home = "/Users/me"

    func testFoldersThatAskForPermission() {
        XCTAssertTrue(ProtectedFolders.needsPermission("/Users/me/Desktop/app", home: home))
        XCTAssertTrue(ProtectedFolders.needsPermission("/Users/me/Documents", home: home))
        XCTAssertTrue(ProtectedFolders.needsPermission("/Users/me/Library/Mobile Documents/com~apple~CloudDocs/x", home: home))
        XCTAssertTrue(ProtectedFolders.needsPermission("/Volumes/External/app", home: home))
        XCTAssertTrue(ProtectedFolders.needsPermission("/Users/me/Developer/../Documents/app", home: home))
        XCTAssertFalse(ProtectedFolders.needsPermission("/Users/me/Developer/app", home: home))
        XCTAssertFalse(ProtectedFolders.needsPermission("/Users/me/DesktopApps/app", home: home))
    }

    /// Other apps' data in ~/Library asks too ("would like to access data from other apps").
    func testLibraryIsLeftAlone() {
        XCTAssertTrue(ProtectedFolders.mayPrompt("/Users/me/Library/Containers/com.docker.docker/Data", home: home))
        XCTAssertTrue(ProtectedFolders.mayPrompt("/Users/me/Library/Group Containers/x.dev.orbstack", home: home))
        XCTAssertTrue(ProtectedFolders.mayPrompt("/Users/me/Documents/web/package.json", home: home))
        XCTAssertFalse(ProtectedFolders.mayPrompt("/Users/me/LibraryTools", home: home))
        XCTAssertFalse(ProtectedFolders.mayPrompt("/Users/me/.npm", home: home))
        XCTAssertFalse(ProtectedFolders.mayPrompt("/Users/me/Developer/web/package.json", home: home))
    }
}
