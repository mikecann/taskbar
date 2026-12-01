import Foundation
import XCTest
@testable import TaskbarApp

final class TaskbarStatsSamplerTests: XCTestCase {
    func testSamplerAcquiresOneMachHostPortAndReleasesItOnDeinit() {
        var acquisitionCount = 0
        var releasedPorts: [host_t] = []

        do {
            let sampler = TaskbarStatsSampler(
                commandOutput: { _, _ in nil },
                cpuTickReader: { nil },
                memoryReader: { nil },
                hostPortProvider: {
                    acquisitionCount += 1
                    return host_t(42)
                },
                hostPortReleaser: { releasedPorts.append($0) }
            )

            _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000))
            _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_001))
            XCTAssertEqual(acquisitionCount, 1)
            XCTAssertTrue(releasedPorts.isEmpty)
        }

        XCTAssertEqual(acquisitionCount, 1)
        XCTAssertEqual(releasedPorts, [host_t(42)])
    }

    func testSamplerDoesNotRunSubprocessesWithoutDemand() {
        let queue = DispatchQueue(label: "TaskbarStatsSamplerTests.noDemand")
        var executables: [String] = []
        let sampler = TaskbarStatsSampler(
            commandOutput: { executable, _ in
                executables.append(executable)
                return nil
            },
            backgroundQueue: queue,
            cpuTickReader: { nil },
            memoryReader: { nil },
            networkCounterReader: { nil }
        )

        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000), demand: [])
        queue.sync {}

        XCTAssertTrue(executables.isEmpty)
    }

    func testSamplingDemandMatchesVisibleTilesAndPopoverDetails() {
        var settings = StatsWidgetSettings.defaults
        settings.showCPU = true
        settings.showGPU = false
        settings.showMemory = false
        settings.showNetwork = false
        XCTAssertEqual(StatsSamplingDemand.visibleMetrics(settings), [])

        settings.showGPU = true
        XCTAssertEqual(StatsSamplingDemand.visibleMetrics(settings), [.gpu])

        settings.isEnabled = false
        XCTAssertEqual(StatsSamplingDemand.visibleMetrics(settings), [])
        XCTAssertEqual(StatsSamplingDemand.popover(.cpu), [.processes])
        XCTAssertEqual(StatsSamplingDemand.popover(.memory), [.processes])
        XCTAssertEqual(StatsSamplingDemand.popover(.gpu), [.gpu])
        XCTAssertEqual(StatsSamplingDemand.popover(.network), [.networkProcesses])
        XCTAssertEqual(StatsSamplingDemand.menuSummary, [.gpu])
    }

    func testSamplerRunsOnlyTheRequestedSubprocess() {
        let scenarios: [(demand: StatsSamplingDemand, executable: String)] = [
            ([.gpu], "/usr/sbin/ioreg"),
            ([.processes], "/bin/ps"),
            ([.networkProcesses], "/usr/bin/nettop")
        ]

        for (index, scenario) in scenarios.enumerated() {
            let queue = DispatchQueue(label: "TaskbarStatsSamplerTests.demand.\(index)")
            var executables: [String] = []
            let sampler = TaskbarStatsSampler(
                commandOutput: { executable, _ in
                    executables.append(executable)
                    return nil
                },
                backgroundQueue: queue,
                cpuTickReader: { nil },
                memoryReader: { nil },
                networkCounterReader: { nil },
                processLister: { nil },
                networkStreamFactory: { _ in
                    executables.append("/usr/bin/nettop")
                    return nil
                }
            )

            _ = sampler.snapshot(
                now: Date(timeIntervalSince1970: 1_000),
                demand: scenario.demand
            )
            queue.sync {}

            XCTAssertEqual(executables, [scenario.executable])
        }
    }

    func testNewPopoverDemandIsNotBlockedByFreshSnapshotCache() {
        let queue = DispatchQueue(label: "TaskbarStatsSamplerTests.freshSnapshotDemand")
        var executables: [String] = []
        let sampler = TaskbarStatsSampler(
            commandOutput: { executable, _ in
                executables.append(executable)
                return nil
            },
            backgroundQueue: queue,
            cpuTickReader: { nil },
            memoryReader: { nil },
            networkCounterReader: { nil },
            networkStreamFactory: { _ in
                executables.append("/usr/bin/nettop")
                return nil
            }
        )
        let start = Date(timeIntervalSince1970: 1_000)

        _ = sampler.snapshot(now: start, demand: [])
        _ = sampler.snapshot(
            now: start.addingTimeInterval(0.1),
            demand: StatsSamplingDemand.popover(.network)
        )
        queue.sync {}

        XCTAssertEqual(executables, ["/usr/bin/nettop"])
    }

    func testNetworkTransferRatesUseSteadyPerInterfaceCounterDeltas() {
        let rates = networkTransferRates(
            previous: [
                "en0": NetworkInterfaceCounters(upload: 1_000, download: 2_000)
            ],
            current: [
                "en0": NetworkInterfaceCounters(upload: 1_300, download: 2_600)
            ],
            elapsed: 2
        )

        XCTAssertEqual(rates.upload, 150, accuracy: 0.001)
        XCTAssertEqual(rates.download, 300, accuracy: 0.001)
    }

    func testNetworkTransferRatesIgnoreAnInterfaceThatDisappears() {
        let rates = networkTransferRates(
            previous: [
                "en0": NetworkInterfaceCounters(upload: 9_000, download: 12_000),
                "en1": NetworkInterfaceCounters(upload: 500, download: 800)
            ],
            current: [
                "en1": NetworkInterfaceCounters(upload: 650, download: 1_100)
            ],
            elapsed: 1
        )

        XCTAssertEqual(rates.upload, 150, accuracy: 0.001)
        XCTAssertEqual(rates.download, 300, accuracy: 0.001)
    }

    func testNetworkTransferRatesGiveNewOrReappearedInterfacesAZeroFirstSample() {
        let rates = networkTransferRates(
            previous: [:],
            current: [
                "en0": NetworkInterfaceCounters(upload: 8_000_000_000, download: 12_000_000_000)
            ],
            elapsed: 0.75
        )

        XCTAssertEqual(rates, .zero)
    }

    func testNetworkTransferRatesAggregateOnlyComparableInterfacesInAMixedSample() {
        let rates = networkTransferRates(
            previous: [
                "en0": NetworkInterfaceCounters(upload: 1_000, download: 2_000),
                "gone": NetworkInterfaceCounters(upload: 900_000, download: 800_000)
            ],
            current: [
                "en0": NetworkInterfaceCounters(upload: 1_150, download: 2_300),
                "new": NetworkInterfaceCounters(upload: 5_000_000, download: 9_000_000)
            ],
            elapsed: 0.75
        )

        XCTAssertEqual(rates.upload, 200, accuracy: 0.001)
        XCTAssertEqual(rates.download, 400, accuracy: 0.001)
    }

    func testNetworkTransferRatesRecoverA32BitCounterWrap() {
        let rates = networkTransferRates(
            previous: [
                "en0": NetworkInterfaceCounters(
                    upload: UInt64(UInt32.max) - 100,
                    download: UInt64(UInt32.max) - 300,
                    width: .bits32
                )
            ],
            current: [
                "en0": NetworkInterfaceCounters(upload: 49, download: 99, width: .bits32)
            ],
            elapsed: 1
        )

        XCTAssertEqual(rates.upload, 150, accuracy: 0.001)
        XCTAssertEqual(rates.download, 400, accuracy: 0.001)
    }

    func testNetworkTransferRatesDoNotWrapAcrossCounterWidthChanges() {
        let rates = networkTransferRates(
            previous: [
                "en0": NetworkInterfaceCounters(
                    upload: UInt64(UInt32.max) - 100,
                    download: UInt64(UInt32.max) - 100,
                    width: .bits32
                )
            ],
            current: [
                "en0": NetworkInterfaceCounters(upload: 49, download: 49, width: .bits64)
            ],
            elapsed: 1
        )

        XCTAssertEqual(rates, .zero)
    }

    func testNetworkTransferRatesRejectASmall64BitCounterReset() {
        let rates = networkTransferRates(
            previous: [
                "en0": NetworkInterfaceCounters(upload: 1_000, download: 2_000)
            ],
            current: [
                "en0": NetworkInterfaceCounters(upload: 999, download: 1_999)
            ],
            elapsed: 0.75
        )

        XCTAssertEqual(rates, .zero)
    }

    func testNetworkTransferRatesRejectA64BitCounterResetBefore4GiB() {
        let rates = networkTransferRates(
            previous: [
                "en0": NetworkInterfaceCounters(upload: 2_200_000_000, download: 2_200_000_000)
            ],
            current: [
                "en0": NetworkInterfaceCounters(upload: 0, download: 0)
            ],
            elapsed: 0.75
        )

        XCTAssertEqual(rates, .zero)
    }

    func testNetworkTransferRatesRejectA64BitCounterRegression() {
        let over32Bits = UInt64(UInt32.max) + 10_000
        let rates = networkTransferRates(
            previous: [
                "en0": NetworkInterfaceCounters(upload: over32Bits, download: over32Bits + 100)
            ],
            current: [
                "en0": NetworkInterfaceCounters(upload: 49, download: over32Bits + 50)
            ],
            elapsed: 1
        )

        XCTAssertEqual(rates, .zero)
    }

    func testNetworkTransferRatesReturnZeroWithoutAPositiveElapsedInterval() {
        let previous = [
            "en0": NetworkInterfaceCounters(upload: 100, download: 200)
        ]
        let current = [
            "en0": NetworkInterfaceCounters(upload: 150, download: 300)
        ]

        XCTAssertEqual(
            networkTransferRates(previous: previous, current: current, elapsed: 0),
            .zero
        )
        XCTAssertEqual(
            networkTransferRates(previous: previous, current: current, elapsed: -1),
            .zero
        )
    }

    func testNetworkTransferRatesDiscardValuesAbove100GigabitsPerSecond() {
        let rates = networkTransferRates(
            previous: [
                "en0": NetworkInterfaceCounters(upload: 0, download: 0)
            ],
            current: [
                "en0": NetworkInterfaceCounters(
                    upload: maximumPlausibleNetworkBytesPerSecond + 1,
                    download: maximumPlausibleNetworkBytesPerSecond
                )
            ],
            elapsed: 1
        )

        XCTAssertEqual(rates.upload, 0)
        XCTAssertEqual(rates.download, Double(maximumPlausibleNetworkBytesPerSecond), accuracy: 0.001)
    }

    func testNetworkTransferRatesDiscardAnAggregateAbove100GigabitsPerSecond() {
        let perInterfaceDelta = maximumPlausibleNetworkBytesPerSecond / 2 + 1
        let rates = networkTransferRates(
            previous: [
                "en0": NetworkInterfaceCounters(upload: 0, download: 0),
                "en1": NetworkInterfaceCounters(upload: 0, download: 0)
            ],
            current: [
                "en0": NetworkInterfaceCounters(upload: perInterfaceDelta, download: perInterfaceDelta),
                "en1": NetworkInterfaceCounters(upload: perInterfaceDelta, download: perInterfaceDelta)
            ],
            elapsed: 1
        )

        XCTAssertEqual(rates, .zero)
    }

    func testPerInterface64BitAggregationMatchesLegacyGlobalMathBefore32BitWrap() {
        let previous = [
            "en0": NetworkInterfaceCounters(upload: 1_000, download: 2_000),
            "en1": NetworkInterfaceCounters(upload: 3_000, download: 4_000)
        ]
        let current = [
            "en0": NetworkInterfaceCounters(upload: 1_150, download: 2_300),
            "en1": NetworkInterfaceCounters(upload: 3_225, download: 4_450)
        ]
        let elapsed = 0.75

        let rates = networkTransferRates(previous: previous, current: current, elapsed: elapsed)
        let legacyUpload = Double(
            current.values.reduce(UInt64(0)) { $0 + $1.upload }
                - previous.values.reduce(UInt64(0)) { $0 + $1.upload }
        ) / elapsed
        let legacyDownload = Double(
            current.values.reduce(UInt64(0)) { $0 + $1.download }
                - previous.values.reduce(UInt64(0)) { $0 + $1.download }
        ) / elapsed

        XCTAssertEqual(rates.upload, legacyUpload, accuracy: 0.001)
        XCTAssertEqual(rates.download, legacyDownload, accuracy: 0.001)
    }

    func testSamplerReplacesInterfaceStateAcrossAFlapAndKeepsTheArtifactOutOfHistory() {
        var readings: [[String: NetworkInterfaceCounters]?] = [
            ["en0": NetworkInterfaceCounters(upload: 1_000, download: 2_000)],
            ["en0": NetworkInterfaceCounters(upload: 1_100, download: 2_200)],
            [:],
            ["en0": NetworkInterfaceCounters(upload: 9_000_000_000, download: 12_000_000_000)],
            ["en0": NetworkInterfaceCounters(upload: 9_000_000_075, download: 12_000_000_150)]
        ]
        let sampler = TaskbarStatsSampler(
            commandOutput: { _, _ in nil },
            backgroundQueue: DispatchQueue(label: "TaskbarStatsSamplerTests.network"),
            cpuTickReader: { nil },
            memoryReader: { nil },
            networkCounterReader: { readings.removeFirst() }
        )
        let start = Date(timeIntervalSince1970: 1_000)

        _ = sampler.snapshot(now: start)
        let moving = sampler.snapshot(now: start.addingTimeInterval(1))
        let disappeared = sampler.snapshot(now: start.addingTimeInterval(2))
        let reappeared = sampler.snapshot(now: start.addingTimeInterval(3))
        let resumed = sampler.snapshot(now: start.addingTimeInterval(4))

        XCTAssertEqual(moving.networkUploadBytesPerSecond, 100, accuracy: 0.001)
        XCTAssertEqual(moving.networkDownloadBytesPerSecond, 200, accuracy: 0.001)
        XCTAssertEqual(disappeared.networkUploadBytesPerSecond, 0, accuracy: 0.001)
        XCTAssertEqual(disappeared.networkDownloadBytesPerSecond, 0, accuracy: 0.001)
        XCTAssertEqual(reappeared.networkUploadBytesPerSecond, 0, accuracy: 0.001)
        XCTAssertEqual(reappeared.networkDownloadBytesPerSecond, 0, accuracy: 0.001)
        XCTAssertEqual(reappeared.networkUploadHistory.max(), 100)
        XCTAssertEqual(reappeared.networkDownloadHistory.max(), 200)
        XCTAssertEqual(resumed.networkUploadBytesPerSecond, 75, accuracy: 0.001)
        XCTAssertEqual(resumed.networkDownloadBytesPerSecond, 150, accuracy: 0.001)
    }

    func testSamplerStoresZeroInsteadOfAnImplausibleRateArtifact() {
        var readings: [[String: NetworkInterfaceCounters]?] = [
            ["en0": NetworkInterfaceCounters(upload: 10, download: 20)],
            [
                "en0": NetworkInterfaceCounters(
                    upload: 11 + maximumPlausibleNetworkBytesPerSecond,
                    download: 21 + maximumPlausibleNetworkBytesPerSecond
                )
            ]
        ]
        let sampler = TaskbarStatsSampler(
            commandOutput: { _, _ in nil },
            backgroundQueue: DispatchQueue(label: "TaskbarStatsSamplerTests.networkArtifact"),
            cpuTickReader: { nil },
            memoryReader: { nil },
            networkCounterReader: { readings.removeFirst() }
        )
        let start = Date(timeIntervalSince1970: 1_000)

        _ = sampler.snapshot(now: start)
        let snapshot = sampler.snapshot(now: start.addingTimeInterval(1))

        XCTAssertEqual(snapshot.networkUploadBytesPerSecond, 0)
        XCTAssertEqual(snapshot.networkDownloadBytesPerSecond, 0)
        XCTAssertEqual(snapshot.networkUploadHistory.max(), 0)
        XCTAssertEqual(snapshot.networkDownloadHistory.max(), 0)
    }

    func testStatsSnapshotEqualityIncludesMeasuredBreakdowns() {
        var changed = StatsSnapshot.empty
        changed.cpuUserPercent = 1
        XCTAssertNotEqual(changed, .empty)

        changed = .empty
        changed.memoryCompressedBytes = 1
        XCTAssertNotEqual(changed, .empty)
    }

    func testCPUUsageSplitsRealTickDeltasAndFoldsNiceIntoUser() throws {
        let usage = try XCTUnwrap(
            cpuUsage(
                currentTicks: [130, 220, 350, 410],
                previousTicks: [100, 200, 300, 400]
            )
        )

        XCTAssertEqual(usage.userPercent, 40.0 / 110.0 * 100, accuracy: 0.001)
        XCTAssertEqual(usage.systemPercent, 20.0 / 110.0 * 100, accuracy: 0.001)
        XCTAssertEqual(usage.idlePercent, 50.0 / 110.0 * 100, accuracy: 0.001)
        XCTAssertEqual(usage.activePercent, 60.0 / 110.0 * 100, accuracy: 0.001)
        XCTAssertEqual(usage.userPercent + usage.systemPercent, usage.activePercent, accuracy: 0.001)
    }

    func testCPUUsageRejectsSamplesWithoutAnInterval() {
        let ticks: [UInt32] = [100, 200, 300, 400]

        XCTAssertNil(cpuUsage(currentTicks: ticks, previousTicks: nil))
        XCTAssertNil(cpuUsage(currentTicks: ticks, previousTicks: ticks))
    }

    func testCPUProcessorPercentsPublishOneCurrentValuePerLogicalCPU() throws {
        let percents = try XCTUnwrap(
            cpuProcessorPercents(
                currentTicks: [
                    [130, 220, 350, 410],
                    [110, 210, 360, 420]
                ],
                previousTicks: [
                    [100, 200, 300, 400],
                    [100, 200, 300, 400]
                ]
            )
        )

        XCTAssertEqual(percents.count, 2)
        XCTAssertEqual(percents[0], 60.0 / 110.0 * 100, accuracy: 0.001)
        XCTAssertEqual(percents[1], 40, accuracy: 0.001)
    }

    func testCPUProcessorPercentsRejectMismatchedProcessorSamples() {
        XCTAssertNil(
            cpuProcessorPercents(
                currentTicks: [[100, 200, 300, 400]],
                previousTicks: [
                    [100, 200, 300, 400],
                    [100, 200, 300, 400]
                ]
            )
        )
    }

    func testCPUPerformanceLevelsReadSystemNamesAndCountsInPerformanceOrder() {
        let integers = [
            "hw.nperflevels": 2,
            "hw.perflevel0.logicalcpu": 6,
            "hw.perflevel1.logicalcpu": 12
        ]
        let strings = [
            "hw.perflevel0.name": "Super",
            "hw.perflevel1.name": "Performance"
        ]

        let levels = cpuPerformanceLevels(
            integerReader: { integers[$0] },
            stringReader: { strings[$0] }
        )

        XCTAssertEqual(
            levels,
            [
                CPUPerformanceLevel(name: "Super", processorCount: 6),
                CPUPerformanceLevel(name: "Performance", processorCount: 12)
            ]
        )
    }

    func testCPUPerformanceLevelsRejectIncompleteTopology() {
        let levels = cpuPerformanceLevels(
            integerReader: { name in
                [
                    "hw.nperflevels": 2,
                    "hw.perflevel0.logicalcpu": 6
                ][name]
            },
            stringReader: { _ in nil }
        )

        XCTAssertTrue(levels.isEmpty)
    }

    func testProcessorLevelIndicesReversePerformanceLevelsToMatchLogicalCPUOrder() {
        let levels = [
            CPUPerformanceLevel(name: "Super", processorCount: 2),
            CPUPerformanceLevel(name: "Performance", processorCount: 4)
        ]

        XCTAssertEqual(
            cpuProcessorPerformanceLevelIndices(levels: levels, processorCount: 6),
            [1, 1, 1, 1, 0, 0]
        )
        XCTAssertEqual(
            cpuProcessorPerformanceLevelIndices(levels: levels, processorCount: 5),
            [nil, nil, nil, nil, nil]
        )
    }

    func testCPUPerformanceColourRolesUseReportedLevelNames() {
        XCTAssertEqual(
            cpuPerformanceColorRole(
                for: CPUPerformanceLevel(name: "Super", processorCount: 6),
                index: 0,
                totalLevels: 2
            ),
            .superCore
        )
        XCTAssertEqual(
            cpuPerformanceColorRole(
                for: CPUPerformanceLevel(name: "Performance", processorCount: 12),
                index: 1,
                totalLevels: 2
            ),
            .performance
        )
        XCTAssertEqual(
            cpuPerformanceColorRole(
                for: CPUPerformanceLevel(name: "Efficiency", processorCount: 4),
                index: 1,
                totalLevels: 2
            ),
            .efficiency
        )
    }

    func testSnapshotPublishesAndPreservesRealCPUSplit() {
        var readings: [[UInt32]?] = [
            [100, 200, 300, 400],
            [140, 220, 330, 410],
            nil
        ]
        let sampler = TaskbarStatsSampler(
            commandOutput: { _, _ in nil },
            backgroundQueue: DispatchQueue(label: "TaskbarStatsSamplerTests.cpu"),
            cpuTickReader: { readings.removeFirst() }
        )

        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000))
        let measured = sampler.snapshot(now: Date(timeIntervalSince1970: 1_001))
        let cached = sampler.snapshot(now: Date(timeIntervalSince1970: 1_002))

        XCTAssertEqual(measured.cpuPercent, 70, accuracy: 0.001)
        XCTAssertEqual(measured.cpuUserPercent, 50, accuracy: 0.001)
        XCTAssertEqual(measured.cpuSystemPercent, 20, accuracy: 0.001)
        XCTAssertEqual(cached.cpuPercent, measured.cpuPercent, accuracy: 0.001)
        XCTAssertEqual(cached.cpuUserPercent, measured.cpuUserPercent, accuracy: 0.001)
        XCTAssertEqual(cached.cpuSystemPercent, measured.cpuSystemPercent, accuracy: 0.001)
    }

    func testSnapshotPublishesAndPreservesPerProcessorCPUUtilisation() {
        var processorReadings: [[[UInt32]]?] = [
            [
                [100, 200, 300, 400],
                [100, 200, 300, 400]
            ],
            [
                [130, 220, 350, 410],
                [110, 210, 360, 420]
            ],
            nil
        ]
        let sampler = TaskbarStatsSampler(
            commandOutput: { _, _ in nil },
            backgroundQueue: DispatchQueue(label: "TaskbarStatsSamplerTests.cpuProcessors"),
            cpuTickReader: { nil },
            cpuProcessorTickReader: { processorReadings.removeFirst() },
            cpuPerformanceLevelReader: {
                [
                    CPUPerformanceLevel(name: "Performance", processorCount: 1),
                    CPUPerformanceLevel(name: "Efficiency", processorCount: 1)
                ]
            }
        )

        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000))
        let measured = sampler.snapshot(now: Date(timeIntervalSince1970: 1_001))
        let cached = sampler.snapshot(now: Date(timeIntervalSince1970: 1_002))

        XCTAssertEqual(measured.cpuProcessorPercents.count, 2)
        XCTAssertEqual(measured.cpuProcessorPercents[0], 60.0 / 110.0 * 100, accuracy: 0.001)
        XCTAssertEqual(measured.cpuProcessorPercents[1], 40, accuracy: 0.001)
        XCTAssertEqual(cached.cpuProcessorPercents, measured.cpuProcessorPercents)
        XCTAssertEqual(measured.cpuProcessorPerformanceLevelIndices, [1, 0])
        XCTAssertEqual(measured.cpuPerformanceLevels.map(\.name), ["Performance", "Efficiency"])
    }

    func testMemoryBreakdownUsesMeasuredComponentsAndAccountsForUsedBytes() {
        let breakdown = memoryBreakdown(
            usedBytes: 16_000,
            wiredBytes: 3_000,
            compressedBytes: 2_000
        )

        XCTAssertEqual(breakdown.appBytes, 11_000, accuracy: 0.001)
        XCTAssertEqual(breakdown.wiredBytes, 3_000, accuracy: 0.001)
        XCTAssertEqual(breakdown.compressedBytes, 2_000, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(breakdown.appBytes, 0)
        XCTAssertGreaterThanOrEqual(breakdown.wiredBytes, 0)
        XCTAssertGreaterThanOrEqual(breakdown.compressedBytes, 0)
        XCTAssertEqual(
            breakdown.appBytes + breakdown.wiredBytes + breakdown.compressedBytes,
            16_000,
            accuracy: 0.001
        )
    }

    func testMemoryBreakdownClampsOnlyAppAndPreservesMeasuredComponents() {
        let breakdown = memoryBreakdown(
            usedBytes: 10_000,
            wiredBytes: 8_000,
            compressedBytes: 4_000
        )

        XCTAssertEqual(breakdown.appBytes, 0, accuracy: 0.001)
        XCTAssertEqual(breakdown.wiredBytes, 8_000, accuracy: 0.001)
        XCTAssertEqual(breakdown.compressedBytes, 4_000, accuracy: 0.001)
        XCTAssertEqual(breakdown.usedBytes, 12_000, accuracy: 0.001)
    }

    func testSnapshotPublishesAndPreservesMeasuredMemoryBreakdown() {
        let measuredUsage = MemoryUsage(
            percent: 60,
            usedBytes: 6_000,
            totalBytes: 10_000,
            appBytes: 3_000,
            wiredBytes: 2_000,
            compressedBytes: 1_000
        )
        var readings: [MemoryUsage?] = [measuredUsage, nil]
        let sampler = TaskbarStatsSampler(
            commandOutput: { _, _ in nil },
            backgroundQueue: DispatchQueue(label: "TaskbarStatsSamplerTests.memory"),
            memoryReader: { readings.removeFirst() }
        )

        let measured = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000))
        let cached = sampler.snapshot(now: Date(timeIntervalSince1970: 1_001))

        XCTAssertEqual(measured.memoryAppBytes, 3_000, accuracy: 0.001)
        XCTAssertEqual(measured.memoryWiredBytes, 2_000, accuracy: 0.001)
        XCTAssertEqual(measured.memoryCompressedBytes, 1_000, accuracy: 0.001)
        XCTAssertEqual(cached.memoryUsedBytes, measured.memoryUsedBytes, accuracy: 0.001)
        XCTAssertEqual(cached.memoryAppBytes, measured.memoryAppBytes, accuracy: 0.001)
        XCTAssertEqual(cached.memoryWiredBytes, measured.memoryWiredBytes, accuracy: 0.001)
        XCTAssertEqual(cached.memoryCompressedBytes, measured.memoryCompressedBytes, accuracy: 0.001)
    }

    func testCPUPercentUsesOnlySampleDeltasWithoutOverflowing() throws {
        let sinceBootTicks: [UInt32] = [
            2_500_000_000,
            900_000_000,
            3_000_000_000,
            700_000_000
        ]

        XCTAssertNil(cpuPercent(currentTicks: sinceBootTicks, previousTicks: nil))

        let secondSamplePercent = try XCTUnwrap(
            cpuPercent(
                currentTicks: [2_500_000_060, 900_000_020, 3_000_000_120, 700_000_000],
                previousTicks: sinceBootTicks
            )
        )
        XCTAssertEqual(secondSamplePercent, 40, accuracy: 0.001)

        let largeDeltaPercent = try XCTUnwrap(
            cpuPercent(
                currentTicks: sinceBootTicks,
                previousTicks: [0, 0, 0, 0]
            )
        )
        XCTAssertEqual(
            largeDeltaPercent,
            4_100_000_000.0 / 7_100_000_000.0 * 100,
            accuracy: 0.001
        )

        let wrappedCounterPercent = try XCTUnwrap(
            cpuPercent(
                currentTicks: [5, 120, 230, 310],
                previousTicks: [UInt32.max - 10, 100, 200, 300]
            )
        )
        XCTAssertEqual(wrappedCounterPercent, 46.0 / 76.0 * 100, accuracy: 0.001)

        let allCountersWrapped = try XCTUnwrap(
            cpuUsage(
                currentTicks: [4, 5, 6, 7],
                previousTicks: [UInt32.max - 5, UInt32.max - 4, UInt32.max - 3, UInt32.max - 2]
            )
        )
        XCTAssertEqual(allCountersWrapped.activePercent, 75, accuracy: 0.001)
    }

    func testCommandOutputDrainsLargeOutputBeforeWaitingForExit() {
        let startedAt = Date()
        let output = runStatsCommandOutput(
            "/bin/sh",
            arguments: ["-c", "yes 1234567890 | head -n 20000"],
            timeout: 3
        )

        XCTAssertNotNil(output)
        XCTAssertGreaterThan(output?.count ?? 0, 100_000)
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 3)
    }

    func testCommandOutputTimesOutStuckCommands() {
        let startedAt = Date()
        let output = runStatsCommandOutput("/bin/sleep", arguments: ["5"], timeout: 0.1)

        XCTAssertNil(output)
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 1)
    }

    func testSnapshotDoesNotWaitForCommandBackedStatsReaders() {
        let sampler = TaskbarStatsSampler(
            commandOutput: { _, _ in
                Thread.sleep(forTimeInterval: 0.5)
                return nil
            },
            backgroundQueue: DispatchQueue(label: "TaskbarStatsSamplerTests.background")
        )

        let startedAt = Date()
        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000), demand: [.processes])

        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 0.2)
    }

    func testProcessCPUIsMeasuredOverTheSampleWindowAsAShareOfTheWholeMachine() {
        let queue = DispatchQueue(label: "TaskbarStatsSamplerTests.processes")
        var psOutput = """
        10 1 0:10.00 100 /usr/bin/swift-frontend
        11 1 0:01.00 100 /usr/bin/swift-frontend
        12 1 1:00.00 200 /Applications/Foo.app/Contents/MacOS/Foo

        """
        var ticks: [UInt32] = [0, 0, 0, 0]
        let sampler = TaskbarStatsSampler(
            commandOutput: { executable, _ in executable == "/bin/ps" ? psOutput : nil },
            backgroundQueue: queue,
            cpuTickReader: { ticks },
            memoryReader: { nil },
            networkCounterReader: { nil },
            processorCount: 4,
            processUsageReader: { _ in nil },
            processLister: { nil }
        )

        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000), demand: [.processes])
        queue.sync {}
        XCTAssertTrue(sampler.snapshot(now: Date(timeIntervalSince1970: 1_001)).processes.isEmpty)

        // Three seconds of wall time. Like Activity Monitor, 100% is one full core, so a
        // process can go past 100% on a machine with more than one.
        psOutput = """
        10 1 0:16.00 100 /usr/bin/swift-frontend
        11 1 0:02.00 100 /usr/bin/swift-frontend
        12 1 1:00.30 200 /Applications/Foo.app/Contents/MacOS/Foo
        13 1 0:01.50 50 /usr/bin/git

        """
        ticks = [60, 20, 20, 0]
        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_003), demand: [.processes])
        queue.sync {}
        let snapshot = sampler.snapshot(now: Date(timeIntervalSince1970: 1_004))

        let byName = Dictionary(uniqueKeysWithValues: snapshot.processes.map { ($0.name, $0) })
        XCTAssertEqual(byName["swift-frontend"]?.cpuPercent ?? 0, 7.0 / 3 * 100, accuracy: 0.01)
        XCTAssertEqual(byName["swift-frontend"]?.count, 2)
        XCTAssertEqual(byName["swift-frontend"]?.pid, 10)
        XCTAssertEqual(byName["swift-frontend"]?.memoryBytes, 200 * 1024)
        XCTAssertEqual(byName["Foo"]?.cpuPercent ?? 0, 0.3 / 3 * 100, accuracy: 0.01)
        XCTAssertEqual(byName["Foo"]?.appPath, "/Applications/Foo.app")
        // A process that started inside the window counts all of its CPU time.
        XCTAssertEqual(byName["git"]?.cpuPercent ?? 0, 1.5 / 3 * 100, accuracy: 0.01)
        // The machine was 80% busy, which is 3.2 of its 4 cores; whatever live processes
        // don't explain is the kernel plus processes that exited during the window.
        XCTAssertEqual(snapshot.unattributedProcessCPUPercent, 320 - 8.8 / 3 * 100, accuracy: 0.01)
    }

    func testOneProcessNeverShowsMoreThanEveryCoreBusy() {
        let queue = DispatchQueue(label: "TaskbarStatsSamplerTests.cap")
        let psOutput = "40 1 0:01.00 100 /usr/bin/swift-package\n"
        var childSeconds = 0.0
        let sampler = TaskbarStatsSampler(
            commandOutput: { executable, _ in executable == "/bin/ps" ? psOutput : nil },
            backgroundQueue: queue,
            cpuTickReader: { [0, 0, 0, 0] },
            memoryReader: { nil },
            networkCounterReader: { nil },
            processorCount: 4,
            processUsageReader: { _ in StatsProcessUsage(footprintBytes: 0, childCPUSeconds: childSeconds) },
            processLister: { nil }
        )

        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000), demand: [.processes])
        queue.sync {}
        // A child we never saw is reaped: 100s of its lifetime lands in a 3s window.
        childSeconds = 100
        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_003), demand: [.processes])
        queue.sync {}
        let row = sampler.snapshot(now: Date(timeIntervalSince1970: 1_004)).processes.first

        XCTAssertEqual(row?.cpuPercent ?? 0, 400, accuracy: 0.01)
    }

    func testAGroupedRowNeverShowsMoreThanEveryCoreBusy() {
        let queue = DispatchQueue(label: "TaskbarStatsSamplerTests.groupCap")
        let psOutput = "40 1 0:01.00 100 /usr/bin/swift-package\n41 1 0:01.00 100 /usr/bin/swift-package\n"
        var childSeconds = 0.0
        let sampler = TaskbarStatsSampler(
            commandOutput: { executable, _ in executable == "/bin/ps" ? psOutput : nil },
            backgroundQueue: queue,
            cpuTickReader: { [0, 0, 0, 0] },
            memoryReader: { nil },
            networkCounterReader: { nil },
            processorCount: 4,
            processUsageReader: { _ in StatsProcessUsage(footprintBytes: 0, childCPUSeconds: childSeconds) },
            processLister: { nil }
        )

        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000), demand: [.processes])
        queue.sync {}
        childSeconds = 100
        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_003), demand: [.processes])
        queue.sync {}
        let rows = sampler.snapshot(now: Date(timeIntervalSince1970: 1_004)).processes

        XCTAssertEqual(rows.count, 1, "both swift-package processes share a row")
        XCTAssertEqual(rows.first?.cpuPercent ?? 0, 400, accuracy: 0.01)
    }

    func testProcessRowsUseScriptNamesFoldersAndHistory() {
        let queue = DispatchQueue(label: "TaskbarStatsSamplerTests.processDetails")
        var psOutput = """
        20 1 0:01.00 100 /usr/local/bin/node
        21 1 0:01.00 100 /usr/local/bin/node
        22 1 0:01.00 100 /usr/bin/swift-frontend
        23 1 0:01.00 100 /usr/bin/swift-frontend
        30 1 0:00.00 100 /usr/local/bin/runner

        """
        let sampler = TaskbarStatsSampler(
            commandOutput: { executable, _ in executable == "/bin/ps" ? psOutput : nil },
            backgroundQueue: queue,
            cpuTickReader: { nil },
            memoryReader: { nil },
            networkCounterReader: { nil },
            processorCount: 1,
            processUsageReader: { _ in nil },
            processLister: { nil },
            processDetailReader: { pid, _ in
                switch pid {
                case 20: return StatsProcessDetails(arguments: ["node", "/r/node_modules/vite/bin/vite.js"], folder: nil, responsiblePID: 30)
                case 21: return StatsProcessDetails(arguments: ["node", "/r/scripts/deploy.mjs"], folder: nil, responsiblePID: 30)
                case 22: return StatsProcessDetails(arguments: nil, folder: "/w/one", responsiblePID: 30)
                case 23: return StatsProcessDetails(arguments: nil, folder: "/w/two", responsiblePID: 30)
                default: return nil
                }
            }
        )

        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000), demand: [.processes])
        queue.sync {}
        psOutput = psOutput.replacingOccurrences(of: "0:01.00", with: "0:01.10")
        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_001), demand: [.processes])
        queue.sync {}
        psOutput = psOutput.replacingOccurrences(of: "0:01.10", with: "0:01.30")
        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_004), demand: [.processes])
        queue.sync {}
        let snapshot = sampler.snapshot(now: Date(timeIntervalSince1970: 1_005))

        let byName = Dictionary(uniqueKeysWithValues: snapshot.processes.map { ($0.name, $0) })
        XCTAssertNotNil(byName["node · vite"])
        XCTAssertNotNil(byName["node · deploy"])
        XCTAssertEqual(byName["node · vite"]?.startedBy, "runner")
        let swift = byName["swift-frontend"]
        XCTAssertEqual(swift?.members.map(\.folder), ["/w/one", "/w/two"])
        XCTAssertEqual(swift?.key, "swift-frontend")
        XCTAssertEqual(swift?.cpuHistory.count, 2)
        XCTAssertEqual(swift?.cpuHistory.first ?? 0, 20, accuracy: 0.01)
        XCTAssertEqual(swift?.cpuHistory.last ?? 0, 0.4 / 3 * 100, accuracy: 0.01)
    }

    func testNetworkRowsComeFromTheStreamAndStopWhenThePopoverCloses() {
        final class FakeStream: StatsNetworkStream {
            var stopped = false
            func stop() { stopped = true }
        }
        let stream = FakeStream()
        var deliver: ((StatsNettopBlock) -> Void)?
        var starts = 0
        let sampler = TaskbarStatsSampler(
            commandOutput: { _, _ in nil },
            cpuTickReader: { nil },
            memoryReader: { nil },
            networkCounterReader: { nil },
            processLister: { nil },
            networkStreamFactory: { onBlock in
                starts += 1
                deliver = onBlock
                return stream
            },
            processPathReader: { pid in
                [
                    40: "/Applications/Foo.app/Contents/Frameworks/Foo Helper.app/Contents/MacOS/Foo Helper",
                    41: "/Applications/Foo.app/Contents/MacOS/Foo"
                ][pid]
            },
            processDetailReader: { _, _ in nil }
        )

        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000), demand: [.networkProcesses])
        XCTAssertEqual(starts, 1)
        XCTAssertFalse(sampler.snapshot(now: Date(timeIntervalSince1970: 1_001), demand: [.networkProcesses]).networkProcessesSampled)

        deliver?(StatsNettopBlock(entries: [
            .init(name: "Foo Helper", pid: 40, bytesIn: 4_000, bytesOut: 1_000),
            .init(name: "Foo", pid: 41, bytesIn: 2_000, bytesOut: 0),
            .init(name: "curl", pid: 42, bytesIn: 500, bytesOut: 100),
            .init(name: "idle", pid: 43, bytesIn: 0, bytesOut: 0)
        ], interval: 2))
        let snapshot = sampler.snapshot(now: Date(timeIntervalSince1970: 1_002), demand: [.networkProcesses])

        XCTAssertEqual(starts, 1, "the stream keeps running instead of restarting")
        XCTAssertTrue(snapshot.networkProcessesSampled)
        let byName = Dictionary(uniqueKeysWithValues: snapshot.networkProcesses.map { ($0.name, $0) })
        XCTAssertEqual(Set(byName.keys), ["Foo", "curl"])
        XCTAssertEqual(byName["Foo"]?.count, 2)
        XCTAssertEqual(byName["Foo"]?.downloadBytesPerSecond, 3_000)
        XCTAssertEqual(byName["Foo"]?.uploadBytesPerSecond, 500)
        XCTAssertEqual(byName["Foo"]?.pid, 40)
        XCTAssertEqual(byName["curl"]?.downloadBytesPerSecond, 250)

        // No network demand for more than five seconds stops nettop. The rows stay, so
        // reopening soon shows them straight away.
        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_005), demand: [])
        XCTAssertFalse(stream.stopped)
        let closed = sampler.snapshot(now: Date(timeIntervalSince1970: 1_008), demand: [])
        XCTAssertTrue(stream.stopped)
        XCTAssertEqual(closed.networkProcesses.count, 2)
    }

    // Only a stats tile drawing used to stop nettop. With the popover closed and no tile
    // drawing (fullscreen on the only display, Show Stats turned off), it ran on at about
    // 30% of a core. Closing the popover now checks again a few seconds later.
    func testNetworkStreamStopsAfterThePopoverClosesEvenWithNoTileDrawing() {
        final class FakeStream: StatsNetworkStream {
            var stopped = false
            func stop() { stopped = true }
        }
        let stream = FakeStream()
        var starts = 0
        let sampler = TaskbarStatsSampler(
            commandOutput: { _, _ in nil },
            cpuTickReader: { nil },
            memoryReader: { nil },
            networkCounterReader: { nil },
            processLister: { nil },
            networkStreamFactory: { _ in
                starts += 1
                return stream
            },
            processDetailReader: { _, _ in nil }
        )

        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000), demand: [.networkProcesses])
        XCTAssertEqual(starts, 1)

        sampler.stopNetworkStreamIfIdle(now: Date(timeIntervalSince1970: 1_003))
        XCTAssertFalse(stream.stopped, "reopening within a few seconds still finds it running")

        sampler.stopNetworkStreamIfIdle(now: Date(timeIntervalSince1970: 1_006))
        XCTAssertTrue(stream.stopped)

        // Opening it again starts a new one, as after a tile-driven stop.
        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_011), demand: [.networkProcesses])
        XCTAssertEqual(starts, 2)
    }

    func testWarmProcessesFillTheListBeforeThePopoverOpens() {
        let queue = DispatchQueue(label: "TaskbarStatsSamplerTests.warmProcesses")
        var psOutput = "10 1 0:10.00 100 /usr/bin/git\n"
        var captures = 0
        let sampler = TaskbarStatsSampler(
            commandOutput: { executable, _ in
                guard executable == "/bin/ps" else { return nil }
                captures += 1
                return psOutput
            },
            backgroundQueue: queue,
            cpuTickReader: { nil },
            memoryReader: { nil },
            networkCounterReader: { nil },
            processorCount: 1,
            processUsageReader: { _ in nil },
            processLister: { nil },
            processDetailReader: { _, _ in nil }
        )

        // The taskbar tile asks for warm samples every second; they're taken every five.
        for second in 0...5 {
            _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000 + Double(second)), demand: [.warmProcesses])
            queue.sync {}
            psOutput = "10 1 0:\(10 + second + 1).00 100 /usr/bin/git\n"
        }
        XCTAssertEqual(captures, 2)

        // Opening the popover shows the background rows at once...
        let opened = sampler.snapshot(now: Date(timeIntervalSince1970: 1_006), demand: [.processes])
        XCTAssertEqual(opened.processes.first?.name, "git")
        queue.sync {}
        // ...and takes a fresh sample a second after the last one rather than waiting three.
        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_007), demand: [.processes])
        queue.sync {}
        XCTAssertEqual(captures, 3)

        // Rows from long ago aren't shown as if they were current.
        XCTAssertTrue(sampler.snapshot(now: Date(timeIntervalSince1970: 1_100), demand: []).processes.isEmpty)
    }

    func testWarmNetworkTurnsTwoBackgroundTotalsIntoRows() {
        let queue = DispatchQueue(label: "TaskbarStatsSamplerTests.warmNetwork")
        var fakeNow = Date(timeIntervalSince1970: 1_000)
        var totals = ",bytes_in,bytes_out,\ncurl.42,1000,100,\n"
        var oneShots = 0
        let sampler = TaskbarStatsSampler(
            commandOutput: { executable, arguments in
                guard executable == "/usr/bin/nettop", arguments.contains("-L") else { return nil }
                oneShots += 1
                return totals
            },
            backgroundQueue: queue,
            cpuTickReader: { nil },
            memoryReader: { nil },
            networkCounterReader: { nil },
            processLister: { nil },
            networkStreamFactory: { _ in
                XCTFail("the streaming nettop only runs while the popover is open")
                return nil
            },
            processPathReader: { _ in nil },
            clock: { fakeNow },
            processDetailReader: { _, _ in nil }
        )

        _ = sampler.snapshot(now: fakeNow, demand: [.warmNetwork])
        queue.sync {}
        XCTAssertFalse(sampler.snapshot(now: fakeNow.addingTimeInterval(1), demand: []).networkProcessesSampled)

        fakeNow = fakeNow.addingTimeInterval(30)
        totals = ",bytes_in,bytes_out,\ncurl.42,31000,3100,\n"
        _ = sampler.snapshot(now: fakeNow, demand: [.warmNetwork])
        queue.sync {}
        let snapshot = sampler.snapshot(now: fakeNow.addingTimeInterval(1), demand: [])

        XCTAssertEqual(oneShots, 2)
        XCTAssertTrue(snapshot.networkProcessesSampled)
        XCTAssertEqual(snapshot.networkProcesses.first?.name, "curl")
        XCTAssertEqual(snapshot.networkProcesses.first?.downloadBytesPerSecond, 1_000)
        XCTAssertEqual(snapshot.networkProcesses.first?.uploadBytesPerSecond, 100)
    }

    func testProcessCPUWaitsForAFreshBaselineAfterAGap() {
        let queue = DispatchQueue(label: "TaskbarStatsSamplerTests.staleProcesses")
        var psOutput = "10 1 0:10.00 100 /usr/bin/git\n"
        let sampler = TaskbarStatsSampler(
            commandOutput: { executable, _ in executable == "/bin/ps" ? psOutput : nil },
            backgroundQueue: queue,
            cpuTickReader: { nil },
            memoryReader: { nil },
            networkCounterReader: { nil },
            processorCount: 4,
            processUsageReader: { _ in nil },
            processLister: { nil }
        )

        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000), demand: [.processes])
        queue.sync {}
        psOutput = "10 1 0:40.00 100 /usr/bin/git\n"
        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_060), demand: [.processes])
        queue.sync {}

        // A minute-long gap would average away what's happening now.
        XCTAssertTrue(sampler.snapshot(now: Date(timeIntervalSince1970: 1_061)).processes.isEmpty)
    }

    // Root daemons only come from `ps`. When one `ps` run failed, they dropped out of the
    // baseline, and next time each one showed its whole lifetime of CPU as if it were new.
    func testAFailedPsRunDoesNotMakeRootDaemonsShowTheirLifetimeCPU() {
        let queue = DispatchQueue(label: "TaskbarStatsSamplerTests.failedPs")
        var psOutputs: [String?] = [
            "20 1 10:00.00 100 /usr/sbin/rootd\n",
            nil,
            "20 1 10:00.03 100 /usr/sbin/rootd\n"
        ]
        var gitSeconds = 1.0
        let sampler = TaskbarStatsSampler(
            commandOutput: { executable, _ in
                guard executable == "/bin/ps", !psOutputs.isEmpty else { return nil }
                return psOutputs.removeFirst()
            },
            backgroundQueue: queue,
            cpuTickReader: { nil },
            memoryReader: { nil },
            networkCounterReader: { nil },
            processorCount: 4,
            processUsageReader: { _ in nil },
            processLister: {
                StatsLocalProcessList(
                    readings: [StatsProcessReading(
                        pid: 10,
                        parentPID: 1,
                        cpuSeconds: gitSeconds,
                        memoryBytes: 100,
                        executablePath: "/usr/bin/git"
                    )],
                    unreadablePIDs: [20]
                )
            },
            processDetailReader: { _, _ in nil }
        )

        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_000), demand: [.processes])
        queue.sync {}
        gitSeconds = 1.3
        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_003), demand: [.processes])
        queue.sync {}
        gitSeconds = 1.6
        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_006), demand: [.processes])
        queue.sync {}
        let rows = sampler.snapshot(now: Date(timeIntervalSince1970: 1_007)).processes
        let byName = Dictionary(uniqueKeysWithValues: rows.map { ($0.name, $0) })

        // 0.03 s over the six seconds since the last good capture, not ten minutes.
        XCTAssertEqual(byName["rootd"]?.cpuPercent ?? -1, 0.03 / 6 * 100, accuracy: 0.01)
        XCTAssertEqual(byName["git"]?.cpuPercent ?? -1, 0.6 / 6 * 100, accuracy: 0.01)
    }

    // Without libproc the whole list comes from one `ps -axo` run. When that failed, the
    // capture went ahead with nothing and blanked the list instead of keeping the last rows.
    func testAFailedFullPsRunKeepsTheLastRows() {
        let queue = DispatchQueue(label: "TaskbarStatsSamplerTests.failedFullPs")
        var psOutputs: [String?] = [
            "10 1 0:10.00 100 /usr/bin/git\n",
            "10 1 0:10.30 100 /usr/bin/git\n",
            nil,
            "10 1 0:10.90 100 /usr/bin/git\n"
        ]
        let sampler = TaskbarStatsSampler(
            commandOutput: { executable, _ in
                guard executable == "/bin/ps", !psOutputs.isEmpty else { return nil }
                return psOutputs.removeFirst()
            },
            backgroundQueue: queue,
            cpuTickReader: { nil },
            memoryReader: { nil },
            networkCounterReader: { nil },
            processorCount: 4,
            processUsageReader: { _ in nil },
            processLister: { nil },
            processDetailReader: { _, _ in nil }
        )

        for second in [1_000.0, 1_003.0] {
            _ = sampler.snapshot(now: Date(timeIntervalSince1970: second), demand: [.processes])
            queue.sync {}
        }
        XCTAssertEqual(sampler.snapshot(now: Date(timeIntervalSince1970: 1_004)).processes.first?.cpuPercent ?? -1, 10, accuracy: 0.01)

        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_006), demand: [.processes])
        queue.sync {}
        let afterFailure = sampler.snapshot(now: Date(timeIntervalSince1970: 1_007)).processes
        XCTAssertEqual(afterFailure.map(\.name), ["git"], "the last rows stay up")
        XCTAssertEqual(afterFailure.first?.cpuPercent ?? -1, 10, accuracy: 0.01)

        _ = sampler.snapshot(now: Date(timeIntervalSince1970: 1_009), demand: [.processes])
        queue.sync {}
        // Measured from the last good capture: 0.6 s over six seconds.
        XCTAssertEqual(sampler.snapshot(now: Date(timeIntervalSince1970: 1_010)).processes.first?.cpuPercent ?? -1, 10, accuracy: 0.01)
    }

    func testStatsCPUTimeParsesPsTimeColumn() {
        XCTAssertEqual(parseStatsCPUTime("0:04.21") ?? 0, 4.21, accuracy: 0.0001)
        XCTAssertEqual(parseStatsCPUTime("697:03.27") ?? 0, 41_823.27, accuracy: 0.0001)
        XCTAssertEqual(parseStatsCPUTime("1:02:03.50") ?? 0, 3_723.5, accuracy: 0.0001)
        XCTAssertNil(parseStatsCPUTime("abc"))
        XCTAssertNil(parseStatsCPUTime(""))
    }

    func testStatsProcessBundlePathGroupsHelpersUnderTheirApp() {
        XCTAssertEqual(
            statsProcessBundlePath(
                executablePath: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
            ),
            "/Applications/Google Chrome.app"
        )
        XCTAssertEqual(
            statsProcessBundlePath(executablePath: "/Applications/Foo.app/Contents/MacOS/Foo"),
            "/Applications/Foo.app"
        )
        // Command-line tools that happen to ship inside an app stay separate.
        XCTAssertNil(
            statsProcessBundlePath(
                executablePath: "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-frontend"
            )
        )
        XCTAssertNil(statsProcessBundlePath(executablePath: "/usr/bin/git"))
        XCTAssertNil(statsProcessBundlePath(executablePath: "node"))
    }

    func testFormattedStatsSharePercentKeepsADecimalForSmallValues() {
        XCTAssertEqual(formattedStatsSharePercent(5.24), "5.2%")
        XCTAssertEqual(formattedStatsSharePercent(0.04), "0%")
        XCTAssertEqual(formattedStatsSharePercent(11.6), "12%")
        // Per-core shares go past 100% when a process keeps several cores busy.
        XCTAssertEqual(formattedStatsSharePercent(233.4), "233%")
        XCTAssertEqual(formattedStatsSharePercent(-3), "0%")
    }

    func testUniquePositiveProcessLookupIgnoresInvalidAndDuplicatePIDs() {
        let lookup = uniquePositiveProcessLookup([
            (42, "first"),
            (-1, "transient"),
            (42, "duplicate"),
            (7, "other")
        ])

        XCTAssertEqual(lookup[42], "first")
        XCTAssertEqual(lookup[7], "other")
        XCTAssertNil(lookup[-1])
    }
}
