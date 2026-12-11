import XCTest
@testable import LCCCore

final class ContainerStatsTests: XCTestCase {
    private func sample(
        total: UInt64? = nil,
        system: UInt64? = nil,
        cpus: Int? = 4,
        perCPU: [UInt64]? = nil,
        usage: UInt64? = nil,
        limit: UInt64? = nil,
        inactiveFile: UInt64? = nil,
        totalInactiveFile: UInt64? = nil,
        cache: UInt64? = nil
    ) -> DockerStatsSample {
        DockerStatsSample(
            cpuStats: .init(
                cpuUsage: .init(totalUsage: total, percpuUsage: perCPU),
                systemCPUUsage: system,
                onlineCPUs: cpus
            ),
            memoryStats: .init(
                usage: usage,
                limit: limit,
                stats: .init(inactiveFile: inactiveFile, totalInactiveFile: totalInactiveFile, cache: cache)
            )
        )
    }

    func testCPUPercentFromTwoSamples() throws {
        let first = sample(total: 1_000_000_000, system: 50_000_000_000)
        let second = sample(total: 1_500_000_000, system: 54_000_000_000)
        // (0.5e9 / 4e9) * 4 CPUs * 100
        let percent = try XCTUnwrap(ContainerStats.cpuPercent(previous: first, current: second))
        XCTAssertEqual(percent, 50, accuracy: 0.0001)
    }

    func testFirstSampleHasNoCPUPercent() {
        XCTAssertNil(ContainerStats.cpuPercent(previous: nil, current: sample(total: 1, system: 2)))
    }

    func testNonPositiveSystemDeltaOrCounterResetGivesNil() {
        let base = sample(total: 1_000, system: 10_000)
        XCTAssertNil(ContainerStats.cpuPercent(previous: base, current: sample(total: 2_000, system: 10_000)))
        XCTAssertNil(ContainerStats.cpuPercent(previous: base, current: sample(total: 2_000, system: 9_000)))
        XCTAssertNil(ContainerStats.cpuPercent(previous: base, current: sample(total: 500, system: 20_000)))
    }

    func testIdleContainerReportsZero() {
        let base = sample(total: 1_000, system: 10_000)
        XCTAssertEqual(ContainerStats.cpuPercent(previous: base, current: sample(total: 1_000, system: 20_000)), 0)
    }

    func testMissingFieldsGiveNil() {
        let base = sample(total: 1_000, system: 10_000)
        XCTAssertNil(ContainerStats.cpuPercent(previous: base, current: sample(total: nil, system: 20_000)))
        XCTAssertNil(ContainerStats.cpuPercent(previous: base, current: sample(total: 2_000, system: nil)))
        XCTAssertNil(ContainerStats.cpuPercent(previous: base, current: sample(total: 2_000, system: 20_000, cpus: nil)))
        XCTAssertNil(ContainerStats.cpuPercent(previous: DockerStatsSample(), current: DockerStatsSample()))
    }

    func testFallsBackToPerCPUCountWhenOnlineCPUsMissing() throws {
        let first = sample(total: 0, system: 0, cpus: 0, perCPU: [0, 0])
        let second = sample(total: 1_000, system: 4_000, cpus: 0, perCPU: [500, 500])
        let percent = try XCTUnwrap(ContainerStats.cpuPercent(previous: first, current: second))
        XCTAssertEqual(percent, 50, accuracy: 0.0001)
    }

    func testMemoryExcludesInactiveFileOnCgroupV2() {
        let mib: UInt64 = 1024 * 1024
        XCTAssertEqual(ContainerStats.memoryUsed(sample(usage: 100 * mib, inactiveFile: 20 * mib, cache: 50 * mib)), 80 * mib)
    }

    func testMemoryUsesCacheOnCgroupV1() {
        let mib: UInt64 = 1024 * 1024
        XCTAssertEqual(ContainerStats.memoryUsed(sample(usage: 100 * mib, cache: 30 * mib)), 70 * mib)
        XCTAssertEqual(ContainerStats.memoryUsed(sample(usage: 100 * mib, totalInactiveFile: 10 * mib, cache: 30 * mib)), 90 * mib)
    }

    func testMemoryClampsAtZeroAndHandlesMissingData() {
        XCTAssertEqual(ContainerStats.memoryUsed(sample(usage: 10, inactiveFile: 20)), 0)
        XCTAssertEqual(ContainerStats.memoryUsed(sample(usage: 10)), 10)
        XCTAssertNil(ContainerStats.memoryUsed(sample(usage: nil)))
        XCTAssertNil(ContainerStats.memoryUsed(DockerStatsSample()))
    }

    func testMemoryLimitAndCombinedUsage() {
        XCTAssertNil(ContainerStats.memoryLimit(sample(limit: 0)))
        XCTAssertEqual(ContainerStats.memoryLimit(sample(limit: 2048)), 2048)

        let usage = ContainerStats.usage(
            previous: sample(total: 0, system: 0),
            current: sample(total: 100, system: 400, cpus: 2, usage: 500, limit: 1000, inactiveFile: 100)
        )
        XCTAssertEqual(usage.cpuPercent ?? -1, 50, accuracy: 0.0001)
        XCTAssertEqual(usage.memoryUsed, 400)
        XCTAssertEqual(usage.memoryLimit, 1000)
    }
}
