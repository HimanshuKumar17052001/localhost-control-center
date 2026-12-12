import XCTest
@testable import LCCCore

final class DiskWatchTests: XCTestCase {
    private func space(_ percent: Double) -> DiskSpace {
        DiskSpace(total: 1_000_000_000_000, available: Int64(percent * 10_000_000_000))
    }

    func testOneToastPerDipWithRearmAbove15Percent() {
        var watch = DiskWatch()
        XCTAssertFalse(watch.ingest(space(20)))
        XCTAssertFalse(watch.shows())
        XCTAssertTrue(watch.ingest(space(9)), "under 10%: the one toast")
        XCTAssertTrue(watch.shows())
        XCTAssertFalse(watch.ingest(space(8)))
        XCTAssertFalse(watch.ingest(space(11)), "back over 10% but not 15%: still the same dip")
        XCTAssertFalse(watch.ingest(space(9.5)))
        XCTAssertTrue(watch.shows())
        XCTAssertFalse(watch.ingest(space(15)), "exactly 15% does not re-arm")
        XCTAssertTrue(watch.isLow)
        XCTAssertFalse(watch.ingest(space(16)))
        XCTAssertFalse(watch.isLow)
        XCTAssertFalse(watch.shows())
        XCTAssertTrue(watch.ingest(space(7)), "a new dip after re-arming")
    }

    func testUnreadableValuesChangeNothing() {
        var watch = DiskWatch()
        XCTAssertFalse(watch.ingest(nil))
        XCTAssertFalse(watch.ingest(DiskSpace(total: 0, available: 0)))
        XCTAssertFalse(watch.isLow)
        _ = watch.ingest(space(5))
        XCTAssertFalse(watch.ingest(nil))
        XCTAssertTrue(watch.isLow)
    }

    func testHideForTodayLastsUntilMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let evening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 21, minute: 30)))
        var watch = DiskWatch()
        _ = watch.ingest(space(8))
        watch.hideForToday(now: evening, calendar: calendar)
        XCTAssertFalse(watch.shows(now: evening))
        XCTAssertFalse(watch.shows(now: evening.addingTimeInterval(2 * 3600 + 29 * 60)), "23:59")
        XCTAssertTrue(watch.shows(now: evening.addingTimeInterval(2 * 3600 + 31 * 60)), "00:01 the next day")
        // A new dip after re-arming starts unhidden.
        _ = watch.ingest(space(20))
        XCTAssertTrue(watch.ingest(space(8)))
        XCTAssertTrue(watch.shows(now: evening))
    }

    func testThresholdsAndPersistence() throws {
        var watch = DiskWatch(warnBelow: 0.5, rearmAbove: 0.6)
        XCTAssertTrue(watch.ingest(space(40)))
        let data = try JSONEncoder().encode(watch)
        let decoded = try JSONDecoder().decode(DiskWatch.self, from: data)
        XCTAssertEqual(decoded, watch)
        XCTAssertTrue(decoded.isLow, "a relaunch during a dip does not toast again")
        XCTAssertEqual(DiskWatch(warnBelow: 0.2, rearmAbove: 0.1).rearmAbove, 0.2, "re-arm is never below the warning")
    }

    func testLabels() {
        let low = DiskSpace(total: 500_000_000_000, available: 41_900_000_000)
        XCTAssertEqual(low.percentFree, 8)
        XCTAssertEqual(low.percentLabel, "8%")
        XCTAssertEqual(DiskSpace(total: 100, available: 99).percentLabel, "99%")
        XCTAssertEqual(DiskSpace(total: 1000, available: 99).percentLabel, "9%", "9.9% reads 9%, never 10% while under 10%")
        XCTAssertEqual(DiskSpace.formatBytes(18_400_000_000), "18.4 GB")
        XCTAssertEqual(DiskSpace.formatBytes(51_070_000_000), "51.1 GB", "one decimal, not 51.07")
        XCTAssertEqual(DiskSpace.formatBytes(494_384_795_648), "494 GB")
        XCTAssertEqual(DiskSpace.formatBytes(2_000_000_000_000), "2.0 TB")
        XCTAssertEqual(DiskSpace.formatBytes(940_000_000), "940 MB")
        XCTAssertEqual(DiskSpace(total: 0, available: 0).freeFraction, 1)
    }

    func testReadsTheStartupVolume() throws {
        let space = try XCTUnwrap(DiskSpace.read())
        XCTAssertGreaterThan(space.total, 0)
        XCTAssertGreaterThanOrEqual(space.available, 0)
    }

    func testLowDiskToast() {
        let alert = FlashAlertFactory.alert(forLowDisk: DiskSpace(total: 500_000_000_000, available: 41_900_000_000))
        XCTAssertEqual(alert.kind, .disk)
        XCTAssertEqual(alert.severity, .warning)
        XCTAssertTrue(alert.severity.isProblem)
        XCTAssertEqual(alert.title, "Disk is almost full")
        XCTAssertEqual(alert.trailing, "8% free")
        XCTAssertEqual(alert.subtitle, "41.9 GB left. Click to see what is big.")
        XCTAssertEqual(alert.targetTab, .disk)
        XCTAssertEqual(alert.symbolName, "exclamationmark.triangle.fill")
        XCTAssertEqual(alert.soundName, "Basso")
        XCTAssertEqual(alert.toastText(.hide).title, "Disk is almost full", "sizes are not hidden")
        XCTAssertEqual(PanelTab.disk.title, "Disk")
    }
}

final class DiskScannerTests: XCTestCase {
    private let home = "/Users/me"

    func testCandidatesFindProjectRootsAndSkipGuardedFolders() {
        let existing: Set<String> = [
            "/Users/me/.npm", "/Users/me/Library/Caches/pip", "/Users/me/Library/Caches/Homebrew",
            "/Users/me/web/package.json", "/Users/me/web/node_modules",
            "/Users/me/api/package.json",
            "/Users/me/Documents/site/package.json", "/Users/me/Documents/site/node_modules"
        ]
        let folders = ["/Users/me/web/src/components", "/Users/me/web", "/Users/me/api", "/Users/me/Documents/site", "/Users/me/plain", "/tmp/x"]
        let (candidates, skipped) = DiskScanner.candidates(home: home, projectFolders: folders) { existing.contains($0) }
        XCTAssertEqual(candidates.map(\.id), ["derived-data", "simulators", "package-caches", "node-modules:/Users/me/web"])
        XCTAssertEqual(candidates[0].paths, ["/Users/me/Library/Developer/Xcode/DerivedData"])
        XCTAssertEqual(candidates[2].detail, "npm, pip and Homebrew downloads")
        XCTAssertEqual(candidates[2].paths, ["/Users/me/.npm", "/Users/me/Library/Caches/pip", "/Users/me/Library/Caches/Homebrew"])
        XCTAssertEqual(candidates[3].title, "node_modules in web")
        XCTAssertEqual(skipped, 1, "Documents would ask for permission")
    }

    /// A server whose folder is Docker's app data (com.docker.backend) or one in
    /// Documents: nothing there is touched, not even a package.json check.
    func testGuardedProjectFoldersAreNeverTouched() {
        var touched: [String] = []
        let (candidates, skipped) = DiskScanner.candidates(
            home: home,
            projectFolders: ["/Users/me/Library/Containers/com.docker.docker/Data", "/Users/me/Documents/site/src", "/Users/me/Documents/site/src"]
        ) { path in
            touched.append(path)
            return false
        }
        XCTAssertEqual(skipped, 1, "the Documents folder counts once; ~/Library is ignored")
        XCTAssertFalse(touched.contains { $0.hasPrefix("/Users/me/Library/Containers") || $0.hasPrefix("/Users/me/Documents") }, "\(touched)")
        XCTAssertEqual(candidates.map(\.id), ["derived-data", "simulators"])
    }

    func testRowsAreTheFiveLargestOver1GB() {
        let folders = [3.1, 0.9, 18.4, 11.2, 2.4, 1.2, 1.0].enumerated().map { index, gb in
            DiskFolder(id: "\(index)", title: "f\(index)", detail: "", revealPath: "/x", bytes: Int64(gb * 1_000_000_000))
        }
        XCTAssertEqual(DiskScanner.rows(folders).map(\.title), ["f2", "f3", "f0", "f4", "f5"])
        XCTAssertEqual(DiskScanner.rows(folders)[0].sizeLabel, "18.4 GB")
    }

    /// A sparse file 1 GB long that takes a few KB: the allocated size counts the KB.
    func testAllocatedSizeIsSpaceOnDiskNotLength() throws {
        let directory = try TestSupport.makeShortTempDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        try FileManager.default.createDirectory(atPath: directory + "/sub", withIntermediateDirectories: true)
        let sparse = directory + "/sub/disk.img"
        FileManager.default.createFile(atPath: sparse, contents: nil)
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: sparse))
        try handle.seek(toOffset: 1_000_000_000)
        try handle.write(contentsOf: Data([1]))
        try handle.close()
        try Data(repeating: 7, count: 100_000).write(to: URL(fileURLWithPath: directory + "/plain.bin"))
        try FileManager.default.createSymbolicLink(atPath: directory + "/link", withDestinationPath: "/usr")

        let length = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: sparse)[.size] as? NSNumber).int64Value
        XCTAssertEqual(length, 1_000_000_001)
        let allocated = try XCTUnwrap(DiskScanner.allocatedSize(of: directory))
        XCTAssertGreaterThanOrEqual(allocated, 100_000)
        XCTAssertLessThan(allocated, 10_000_000, "sparse length and the /usr symlink are not counted")
        XCTAssertNil(DiskScanner.allocatedSize(of: directory + "/missing"))
        XCTAssertNil(DiskScanner.allocatedSize(of: directory, isCancelled: { true }), "a stopped scan gives no number")
    }

    func testDockerDiskUsageAddsLayersContainersVolumesAndUnsharedCache() throws {
        let json = #"""
        {"LayersSize": 9000000000,
         "Images": [{"Id": "sha256:1", "Size": 5000000000, "SharedSize": 1000}],
         "Containers": [{"Id": "a", "SizeRw": 120000000}, {"Id": "b", "SizeRw": -1}, {"Id": "c"}],
         "Volumes": [{"Name": "pg", "UsageData": {"Size": 2000000000, "RefCount": 1}}, {"Name": "x", "UsageData": {"Size": -1, "RefCount": 0}}],
         "BuildCache": [{"ID": "1", "Size": 700000000, "Shared": false}, {"ID": "2", "Size": 300000000, "Shared": true}]}
        """#
        let usage = try JSONDecoder().decode(DockerDiskUsage.self, from: Data(json.utf8))
        XCTAssertEqual(usage.totalBytes, 9_000_000_000 + 120_000_000 + 2_000_000_000 + 700_000_000)
        XCTAssertEqual(try JSONDecoder().decode(DockerDiskUsage.self, from: Data("{}".utf8)).totalBytes, 0)
    }
}
