import XCTest
@testable import LCCCore

final class FolderBrowserTests: XCTestCase {
    func testWhatATypedPathMeans() {
        func resolve(_ typed: String) -> String { FolderBrowser.resolve(typed, in: "/Users/me/code", home: "/Users/me") }
        XCTAssertEqual(resolve("shop"), "/Users/me/code/shop")
        XCTAssertEqual(resolve("../.config/./x/"), "/Users/me/.config/x")
        XCTAssertEqual(resolve("~"), "/Users/me")
        XCTAssertEqual(resolve("~/a b"), "/Users/me/a b")
        XCTAssertEqual(resolve("/usr//local"), "/usr/local")
        XCTAssertEqual(resolve("../../../../.."), "/")
        XCTAssertEqual(resolve(""), "/Users/me/code")
        XCTAssertEqual(FolderBrowser.parent(of: "/Users"), "/")
        XCTAssertNil(FolderBrowser.parent(of: "/"))
    }

    func testOnlyAPlainCdIsAnsweredWithoutAShell() {
        XCTAssertEqual(FolderBrowser.destination(ofCd: "cd"), "~")
        XCTAssertEqual(FolderBrowser.destination(ofCd: "cd ../api"), "../api")
        XCTAssertEqual(FolderBrowser.destination(ofCd: "cd 'My Folder'"), "My Folder")
        XCTAssertEqual(FolderBrowser.destination(ofCd: "cd My\\ Folder/"), "My Folder/")
        for command in ["cd -", "cd $HOME", "cd sh*p", "cd a && ls", "cd a b", "cd ~other", "cd `pwd`", "cdx", "ls", "", "cd a\nls", "cd +1", "cd =x"] {
            XCTAssertNil(FolderBrowser.destination(ofCd: command), command)
        }
    }

    func testCompletingAPathAfterCd() {
        XCTAssertEqual(FolderBrowser.typedPath(afterCd: "cd "), "")
        XCTAssertEqual(FolderBrowser.typedPath(afterCd: "cd ~/co"), "~/co")
        XCTAssertNil(FolderBrowser.typedPath(afterCd: "cd"), "not before the space: cdk is a command too")
        XCTAssertNil(FolderBrowser.typedPath(afterCd: "cd a && l"))
        XCTAssertTrue(FolderBrowser.split("~/code/sh") == ("~/code/", "sh"))
        XCTAssertTrue(FolderBrowser.split("sh") == ("", "sh"))
        XCTAssertTrue(FolderBrowser.split("..") == ("..", ""))
        XCTAssertTrue(FolderBrowser.split("/") == ("/", ""))
        let names = [".git", "api", "Shop", "workshop"]
        XCTAssertEqual(FolderBrowser.matching("", in: names), ["api", "Shop", "workshop"])
        XCTAssertEqual(FolderBrowser.matching("sh", in: names), ["Shop", "workshop"])
        XCTAssertEqual(FolderBrowser.matching(".", in: names), [".git"])
        XCTAssertEqual(FolderBrowser.escaped("~/My Folder (1)/é"), "~/My\\ Folder\\ \\(1\\)/é")
    }

    func testListsFoldersOnly() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("lcc-folders-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        for name in ["b10", "b2", "Tool.app", "Documents/secret", ".hidden"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data().write(to: home.appendingPathComponent("file"))
        for (link, target) in [("link", "b2"), ("broken", "nowhere"), ("guarded", "Documents"), ("to-file", "file")] {
            try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent(link).path, withDestinationPath: target)
        }
        XCTAssertEqual(FolderBrowser.list(home.path, home: home.path).names, [".hidden", "b2", "b10", "Documents", "link"])
        let guarded = FolderBrowser.list(home.path + "/Documents", home: home.path)
        XCTAssertTrue(guarded.isGuarded)
        XCTAssertEqual(guarded.names, [], "never read")
        XCTAssertEqual(FolderBrowser.list(home.path + "/gone", home: home.path), .init(folder: home.path + "/gone"))
    }
}
