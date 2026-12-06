import AppKit
import XCTest
@testable import TaskbarApp

final class TaskbarBatteryWidgetTests: XCTestCase {
    func testBatterySnapshotConvertsCapacityToPercentageAndRemainingTime() throws {
        let snapshot = try XCTUnwrap(BatterySnapshot(powerSourceDescription: [
            "Is Present": true,
            "Current Capacity": 47,
            "Max Capacity": 80,
            "Is Charging": false,
            "Power Source State": "Battery Power",
            "Time to Empty": 125,
            "Name": "InternalBattery-0"
        ]))

        XCTAssertEqual(snapshot.percentage, 59)
        XCTAssertFalse(snapshot.isCharging)
        XCTAssertFalse(snapshot.isPluggedIn)
        XCTAssertEqual(snapshot.timeRemainingMinutes, 125)
        XCTAssertEqual(snapshot.name, "InternalBattery-0")
    }

    func testChargingBatteryUsesTimeToFullAndClampsReportedCapacity() throws {
        let snapshot = try XCTUnwrap(BatterySnapshot(powerSourceDescription: [
            "Is Present": true,
            "Current Capacity": 105,
            "Max Capacity": 100,
            "Is Charging": true,
            "Power Source State": "AC Power",
            "Time to Full Charge": 42
        ]))

        XCTAssertEqual(snapshot.percentage, 100)
        XCTAssertTrue(snapshot.isCharging)
        XCTAssertTrue(snapshot.isPluggedIn)
        XCTAssertEqual(snapshot.timeRemainingMinutes, 42)
    }

    func testAbsentOrInvalidBatteryIsIgnored() {
        XCTAssertNil(BatterySnapshot(powerSourceDescription: [
            "Is Present": false,
            "Current Capacity": 50,
            "Max Capacity": 100
        ]))
        XCTAssertNil(BatterySnapshot(powerSourceDescription: [
            "Is Present": true,
            "Current Capacity": 50,
            "Max Capacity": 0
        ]))
    }

    func testBatteryWidgetTextReflectsTheExactLevel() {
        let low = BatterySnapshot(
            percentage: 12,
            isCharging: false,
            isPluggedIn: false,
            timeRemainingMinutes: 30,
            name: "Battery"
        )
        let charging = BatterySnapshot(
            percentage: 76,
            isCharging: true,
            isPluggedIn: true,
            timeRemainingMinutes: 20,
            name: "Battery"
        )

        XCTAssertEqual(batteryWidgetText(snapshot: low), "12%")
        XCTAssertEqual(batteryWidgetText(snapshot: charging), "76%")
    }

    func testBatteryIconKeepsAWideAspectAndFillsToTheExactPercentage() {
        let bounds = NSRect(x: 0, y: 0, width: 24, height: 14)
        let empty = batteryIconGeometry(in: bounds, percentage: 0)
        let seventySix = batteryIconGeometry(in: bounds, percentage: 76)
        let full = batteryIconGeometry(in: bounds, percentage: 100)

        XCTAssertGreaterThan(seventySix.bodyRect.width / seventySix.bodyRect.height, 1.5)
        XCTAssertGreaterThan(seventySix.terminalRect.minX, seventySix.bodyRect.maxX)
        XCTAssertEqual(empty.fillRect.width, 0, accuracy: 0.001)
        XCTAssertEqual(
            seventySix.fillRect.width,
            seventySix.interiorRect.width * 0.76,
            accuracy: 0.001
        )
        XCTAssertEqual(full.fillRect.width, full.interiorRect.width, accuracy: 0.001)
    }

    func testBatteryWidgetIsInstalledBeforeDateAndTimeAndEnabledByDefault() {
        XCTAssertEqual(installedTaskbarWidgetIDs(), [.stats, .battery, .controlCenterLights, .dateTime])
        XCTAssertTrue(TaskbarSettingValues.defaults.batteryWidget.isEnabled)
        XCTAssertEqual(activeTaskbarWidgets(for: .defaults).map(\.id), [.stats, .battery, .controlCenterLights, .dateTime])
    }

    func testBatterySettingsDefaultWhenOlderTaskbarSettingsDoNotContainBatteryKey() throws {
        let existing = TaskbarSettingValues.defaults
        let encoded = try JSONEncoder().encode(existing)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "batteryWidget")
        let oldData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(TaskbarSettingValues.self, from: oldData)

        XCTAssertEqual(decoded.batteryWidget, .defaults)
    }

    func testBatteryMonitorCachesNativeReadsForRefreshInterval() throws {
        var loadCount = 0
        let monitor = TaskbarBatteryMonitor(refreshInterval: 15) {
            loadCount += 1
            return BatterySnapshot(
                percentage: 50 + loadCount,
                isCharging: false,
                isPluggedIn: false,
                timeRemainingMinutes: nil,
                name: "Battery"
            )
        }
        let start = Date(timeIntervalSince1970: 1_000)

        XCTAssertEqual(try XCTUnwrap(monitor.snapshot(now: start)).percentage, 51)
        XCTAssertEqual(try XCTUnwrap(monitor.snapshot(now: start.addingTimeInterval(14))).percentage, 51)
        XCTAssertEqual(loadCount, 1)
        XCTAssertEqual(try XCTUnwrap(monitor.snapshot(now: start.addingTimeInterval(15))).percentage, 52)
        XCTAssertEqual(loadCount, 2)
    }

    func testBatteryStatusTextExplainsPowerAndRemainingTime() {
        let onBattery = BatterySnapshot(
            percentage: 59,
            isCharging: false,
            isPluggedIn: false,
            timeRemainingMinutes: 125,
            name: "Battery"
        )
        let pluggedInDraining = BatterySnapshot(
            percentage: 91,
            isCharging: false,
            isPluggedIn: true,
            batteryPowerWatts: -30,
            timeRemainingMinutes: 100,
            name: "Battery"
        )
        let charging = BatterySnapshot(
            percentage: 58,
            isCharging: true,
            isPluggedIn: true,
            batteryPowerWatts: 42,
            timeRemainingMinutes: 45,
            name: "Battery"
        )
        let onHold = BatterySnapshot(
            percentage: 80,
            isCharging: false,
            isPluggedIn: true,
            batteryPowerWatts: 0,
            timeRemainingMinutes: nil,
            name: "Battery"
        )
        let full = BatterySnapshot(
            percentage: 100,
            isCharging: false,
            isPluggedIn: true,
            isFullyCharged: true,
            batteryPowerWatts: 0,
            timeRemainingMinutes: nil,
            name: "Battery"
        )
        let lowPowerMode = BatterySnapshot(
            percentage: 54,
            isCharging: false,
            isPluggedIn: false,
            isLowPowerMode: true,
            batteryPowerWatts: -8,
            timeRemainingMinutes: 240,
            name: "Battery"
        )

        let lowBattery = BatterySnapshot(
            percentage: 14,
            isCharging: false,
            isPluggedIn: false,
            batteryPowerWatts: -12,
            timeRemainingMinutes: 40,
            name: "Battery"
        )
        let lowBatteryWithLPM = BatterySnapshot(
            percentage: 14,
            isCharging: false,
            isPluggedIn: false,
            isLowPowerMode: true,
            batteryPowerWatts: -9,
            timeRemainingMinutes: 55,
            name: "Battery"
        )
        let pluggedInUnknownTelemetry = BatterySnapshot(
            percentage: 70,
            isCharging: false,
            isPluggedIn: true,
            batteryPowerWatts: nil,
            timeRemainingMinutes: nil,
            name: "Battery"
        )
        let pluggedInDrainingFromIOPS = BatterySnapshot(
            percentage: 70,
            isCharging: false,
            isPluggedIn: true,
            batteryPowerWatts: nil,
            timeRemainingMinutes: 95,
            name: "Battery"
        )

        XCTAssertEqual(batteryWidgetStatusText(snapshot: onBattery), "59% - on battery, 2h 5m remaining")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: pluggedInDraining), "91% - plugged in, still draining, 1h 40m remaining")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: charging), "58% - charging, 45m until full")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: onHold), "80% - plugged in, not charging")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: full), "100% - fully charged")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: lowPowerMode), "54% - on battery (Low Power Mode), 4h 0m remaining")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: lowBattery), "14% - low battery, 40m remaining")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: lowBatteryWithLPM), "14% - low battery (Low Power Mode), 55m remaining")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: pluggedInUnknownTelemetry), "70% - connected to power")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: pluggedInDrainingFromIOPS), "70% - plugged in, still draining, 1h 35m remaining")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: nil), "No internal battery detected")
    }

    func testBatteryPresentationCoversAllSevenVisualStates() {
        let draining = batteryWidgetPresentation(snapshot: BatterySnapshot(
            percentage: 91,
            isCharging: false,
            isPluggedIn: true,
            batteryPowerWatts: -29.8,
            timeRemainingMinutes: 100,
            name: "Battery"
        ))
        XCTAssertEqual(draining.state, .pluggedInDraining)
        XCTAssertEqual(draining.primaryText, "91%")
        XCTAssertEqual(draining.subText, "↓30W")
        XCTAssertEqual(draining.glyph, .plug)
        XCTAssertEqual(draining.accentColor, BatteryWidgetPalette.drainingOnPower)
        XCTAssertEqual(draining.subTextColor, BatteryWidgetPalette.drainingOnPower)

        let charging = batteryWidgetPresentation(snapshot: BatterySnapshot(
            percentage: 58,
            isCharging: true,
            isPluggedIn: true,
            batteryPowerWatts: 41.6,
            timeRemainingMinutes: 45,
            name: "Battery"
        ))
        XCTAssertEqual(charging.state, .charging)
        XCTAssertEqual(charging.primaryText, "58%")
        XCTAssertEqual(charging.subText, "↑42W")
        XCTAssertEqual(charging.glyph, .bolt)
        XCTAssertEqual(charging.accentColor, BatteryWidgetPalette.charging)
        XCTAssertEqual(charging.subTextColor, BatteryWidgetPalette.charging)

        let chargingWithoutTelemetry = batteryWidgetPresentation(snapshot: BatterySnapshot(
            percentage: 58,
            isCharging: true,
            isPluggedIn: true,
            batteryPowerWatts: nil,
            timeRemainingMinutes: 45,
            name: "Battery"
        ))
        XCTAssertEqual(chargingWithoutTelemetry.state, .charging)
        XCTAssertEqual(chargingWithoutTelemetry.subText, "CHG")

        let onHold = batteryWidgetPresentation(snapshot: BatterySnapshot(
            percentage: 80,
            isCharging: false,
            isPluggedIn: true,
            batteryPowerWatts: 0,
            timeRemainingMinutes: nil,
            name: "Battery"
        ))
        XCTAssertEqual(onHold.state, .onHold)
        XCTAssertEqual(onHold.subText, "HOLD")
        XCTAssertEqual(onHold.glyph, .plug)
        XCTAssertEqual(onHold.accentColor, BatteryWidgetPalette.onHold)
        XCTAssertEqual(onHold.subTextColor, BatteryWidgetPalette.onHold)

        let unknownAC = batteryWidgetPresentation(snapshot: BatterySnapshot(
            percentage: 70,
            isCharging: false,
            isPluggedIn: true,
            batteryPowerWatts: nil,
            timeRemainingMinutes: nil,
            name: "Battery"
        ))
        XCTAssertEqual(unknownAC.state, .connectedToPower)
        XCTAssertNil(unknownAC.subText)
        XCTAssertEqual(unknownAC.glyph, .plug)
        XCTAssertEqual(unknownAC.accentColor, BatteryWidgetPalette.normal)

        let drainingWithoutWattage = batteryWidgetPresentation(snapshot: BatterySnapshot(
            percentage: 70,
            isCharging: false,
            isPluggedIn: true,
            batteryPowerWatts: nil,
            timeRemainingMinutes: 95,
            name: "Battery"
        ))
        XCTAssertEqual(drainingWithoutWattage.state, .pluggedInDraining)
        XCTAssertEqual(drainingWithoutWattage.subText, "DRAIN")
        XCTAssertEqual(drainingWithoutWattage.glyph, .plug)
        XCTAssertEqual(drainingWithoutWattage.accentColor, BatteryWidgetPalette.drainingOnPower)

        let full = batteryWidgetPresentation(snapshot: BatterySnapshot(
            percentage: 100,
            isCharging: false,
            isPluggedIn: true,
            isFullyCharged: true,
            batteryPowerWatts: 0,
            timeRemainingMinutes: nil,
            name: "Battery"
        ))
        XCTAssertEqual(full.state, .full)
        XCTAssertEqual(full.subText, "FULL")
        XCTAssertEqual(full.glyph, .plug)
        XCTAssertEqual(full.accentColor, BatteryWidgetPalette.charging)

        let onBattery = batteryWidgetPresentation(snapshot: BatterySnapshot(
            percentage: 68,
            isCharging: false,
            isPluggedIn: false,
            batteryPowerWatts: -14.2,
            timeRemainingMinutes: 210,
            name: "Battery"
        ))
        XCTAssertEqual(onBattery.state, .onBattery)
        XCTAssertEqual(onBattery.subText, "-14W")
        XCTAssertEqual(onBattery.glyph, .none)
        XCTAssertEqual(onBattery.accentColor, BatteryWidgetPalette.normal)
        XCTAssertEqual(onBattery.subTextColor, BatteryWidgetPalette.muted)

        let onBatteryWithoutWatts = batteryWidgetPresentation(snapshot: BatterySnapshot(
            percentage: 68,
            isCharging: false,
            isPluggedIn: false,
            batteryPowerWatts: nil,
            timeRemainingMinutes: 210,
            name: "Battery"
        ))
        XCTAssertEqual(onBatteryWithoutWatts.state, .onBattery)
        XCTAssertNil(onBatteryWithoutWatts.subText)

        let lowPowerMode = batteryWidgetPresentation(snapshot: BatterySnapshot(
            percentage: 54,
            isCharging: false,
            isPluggedIn: false,
            isLowPowerMode: true,
            batteryPowerWatts: -9,
            timeRemainingMinutes: 240,
            name: "Battery"
        ))
        XCTAssertEqual(lowPowerMode.state, .lowPowerMode)
        XCTAssertEqual(lowPowerMode.subText, "LPM")
        XCTAssertEqual(lowPowerMode.glyph, .none)
        XCTAssertEqual(lowPowerMode.accentColor, BatteryWidgetPalette.lowPowerMode)

        let lowBattery = batteryWidgetPresentation(snapshot: BatterySnapshot(
            percentage: 14,
            isCharging: false,
            isPluggedIn: false,
            isLowPowerMode: true,
            batteryPowerWatts: -12.1,
            timeRemainingMinutes: 40,
            name: "Battery"
        ))
        XCTAssertEqual(lowBattery.state, .lowBattery, "Low battery warning takes priority over Low Power Mode")
        XCTAssertEqual(lowBattery.subText, "-12W")
        XCTAssertEqual(lowBattery.glyph, .none)
        XCTAssertEqual(lowBattery.accentColor, BatteryWidgetPalette.lowBattery)
        XCTAssertEqual(lowBattery.subTextColor, BatteryWidgetPalette.lowBattery)

        let lowBatteryWithoutWatts = batteryWidgetPresentation(snapshot: BatterySnapshot(
            percentage: 14,
            isCharging: false,
            isPluggedIn: false,
            batteryPowerWatts: nil,
            timeRemainingMinutes: 40,
            name: "Battery"
        ))
        XCTAssertEqual(lowBatteryWithoutWatts.subText, "LOW")
    }

    func testBatteryWidgetWidthFitsSingleLineAndStackedLabelsAcrossHeights() {
        let heights: [CGFloat] = [20, 22, 24, 30, 46, 64, 88]
        let subLabels = ["↓100W", "↑100W", "-100W", "DRAIN", "HOLD", "FULL", "LPM", "CHG", "LOW"]

        for height in heights {
            let totalWidth = BatteryWidgetMetrics.width(forHeight: height)
            let reservedTextWidth = totalWidth
                - BatteryWidgetMetrics.horizontalPadding * 2
                - BatteryWidgetMetrics.iconWidth(forHeight: height)
                - BatteryWidgetMetrics.iconTextGap

            let singleLineFont = NSFont.monospacedDigitSystemFont(
                ofSize: BatteryWidgetMetrics.fontSize(forHeight: height),
                weight: .medium
            )
            let singleLineWidth = ("100%" as NSString).size(withAttributes: [.font: singleLineFont]).width
            XCTAssertGreaterThanOrEqual(
                reservedTextWidth,
                singleLineWidth,
                "Single-line 100% clipped at height \(height)"
            )

            let primaryFont = NSFont.monospacedDigitSystemFont(
                ofSize: BatteryWidgetMetrics.primaryFontSize(forHeight: height),
                weight: .semibold
            )
            let primaryWidth = ("100%" as NSString).size(withAttributes: [.font: primaryFont]).width
            XCTAssertGreaterThanOrEqual(
                reservedTextWidth,
                primaryWidth,
                "Stacked 100% clipped at height \(height)"
            )

            let subFont = NSFont.monospacedDigitSystemFont(
                ofSize: BatteryWidgetMetrics.subLabelFontSize(forHeight: height),
                weight: .bold
            )
            for label in subLabels {
                let subWidth = (label as NSString).size(withAttributes: [.font: subFont]).width
                XCTAssertGreaterThanOrEqual(
                    reservedTextWidth,
                    subWidth,
                    "Sub-label \(label) clipped at height \(height)"
                )
            }
        }
    }

    func testBatteryMonitorRefreshesAsynchronouslyWithoutBlockingDrawPath() throws {
        let queueKey = DispatchSpecificKey<Bool>()
        let queue = DispatchQueue(label: "test.battery-monitor.async")
        queue.setSpecific(key: queueKey, value: true)
        let gate = DispatchSemaphore(value: 0)
        let started = expectation(description: "background loader started")
        let updated = expectation(description: "onChange notified")

        let monitor = TaskbarBatteryMonitor(refreshInterval: 5, backgroundQueue: queue) {
            started.fulfill()
            guard DispatchQueue.getSpecific(key: queueKey) == true else {
                XCTFail("Expected loader to run on backgroundQueue, not inline on caller thread")
                return nil
            }
            XCTAssertEqual(gate.wait(timeout: .now() + 2), .success)
            return BatterySnapshot(
                percentage: 87,
                isCharging: false,
                isPluggedIn: true,
                batteryPowerWatts: -18,
                timeRemainingMinutes: 120,
                name: "Battery"
            )
        }
        monitor.onChange = {
            updated.fulfill()
        }

        let t0 = Date(timeIntervalSince1970: 2_000)
        // Must return immediately with hasRefreshed == false while the loader is blocked on `gate`.
        let initialState = monitor.snapshotState(now: t0)
        XCTAssertNil(initialState.snapshot)
        XCTAssertFalse(initialState.hasRefreshed)
        XCTAssertEqual(
            batteryWidgetStatusText(snapshot: initialState.snapshot, isLoading: !initialState.hasRefreshed),
            "Reading battery..."
        )
        wait(for: [started], timeout: 1.0)
        // Repeated reads while in flight must not block or start another load.
        let whileInFlight = monitor.snapshotState(now: t0.addingTimeInterval(1))
        XCTAssertNil(whileInFlight.snapshot)
        XCTAssertFalse(whileInFlight.hasRefreshed)

        gate.signal()
        wait(for: [updated], timeout: 1.0)

        let cachedState = monitor.snapshotState(now: t0.addingTimeInterval(2))
        XCTAssertTrue(cachedState.hasRefreshed)
        let cached = try XCTUnwrap(cachedState.snapshot)
        XCTAssertEqual(cached.percentage, 87)
        XCTAssertEqual(batteryVisualState(for: cached), .pluggedInDraining)
    }

    func testBatteryMonitorNotifiesOnInitialNilLoadCompletion() {
        let queue = DispatchQueue(label: "test.battery-monitor.nil-initial")
        let updated = expectation(description: "onChange notified after initial nil load")

        let monitor = TaskbarBatteryMonitor(refreshInterval: 5, backgroundQueue: queue) {
            nil
        }
        monitor.onChange = {
            updated.fulfill()
        }

        let initial = monitor.snapshotState(now: Date(timeIntervalSince1970: 3_000))
        XCTAssertFalse(initial.hasRefreshed)
        XCTAssertNil(initial.snapshot)

        wait(for: [updated], timeout: 1.0)
        XCTAssertTrue(monitor.currentState.hasRefreshed)
        XCTAssertNil(monitor.currentState.snapshot)
        XCTAssertEqual(
            batteryWidgetStatusText(snapshot: monitor.currentState.snapshot, isLoading: !monitor.currentState.hasRefreshed),
            "No internal battery detected"
        )
    }

    func testSynchronousBatteryMonitorSerializesConcurrentCacheRefreshes() throws {
        let firstStarted = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let secondAboutToCall = DispatchSemaphore(value: 0)
        let secondEnteredLoader = DispatchSemaphore(value: 0)
        let secondFinished = DispatchSemaphore(value: 0)
        let stateLock = NSLock()
        var loadCount = 0
        var activeLoads = 0
        var maxConcurrentLoads = 0

        let monitor = TaskbarBatteryMonitor(refreshInterval: 5) {
            stateLock.lock()
            loadCount += 1
            activeLoads += 1
            maxConcurrentLoads = max(maxConcurrentLoads, activeLoads)
            let currentLoad = loadCount
            stateLock.unlock()

            defer {
                stateLock.lock()
                activeLoads -= 1
                stateLock.unlock()
            }

            if currentLoad == 1 {
                firstStarted.signal()
                XCTAssertEqual(releaseFirst.wait(timeout: .now() + 2), .success)
            } else if currentLoad == 2 {
                secondEnteredLoader.signal()
            }
            return BatterySnapshot(
                percentage: 40 + currentLoad,
                isCharging: false,
                isPluggedIn: false,
                timeRemainingMinutes: nil,
                name: "Battery"
            )
        }

        let t0 = Date(timeIntervalSince1970: 4_000)
        let t1 = t0.addingTimeInterval(10)
        var firstResult: BatterySnapshot?
        var secondResult: BatterySnapshot?
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            firstResult = monitor.snapshot(now: t0)
            group.leave()
        }

        XCTAssertEqual(firstStarted.wait(timeout: .now() + 2), .success)

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            secondAboutToCall.signal()
            secondResult = monitor.snapshot(now: t1)
            secondFinished.signal()
            group.leave()
        }

        // Wait until the second caller is running on its thread before verifying it is blocked on the lock.
        XCTAssertEqual(secondAboutToCall.wait(timeout: .now() + 2), .success)
        let concurrentEntry = secondEnteredLoader.wait(timeout: .now() + 0.15)
        if concurrentEntry == .success {
            _ = secondFinished.wait(timeout: .now() + 1)
        }
        XCTAssertEqual(concurrentEntry, .timedOut, "Second synchronous caller entered loader while first was still running")
        releaseFirst.signal()

        XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(maxConcurrentLoads, 1)
        XCTAssertEqual(try XCTUnwrap(firstResult).percentage, 41)
        XCTAssertEqual(try XCTUnwrap(secondResult).percentage, 42)
        // The earlier read must never overwrite the later cached snapshot.
        XCTAssertEqual(try XCTUnwrap(monitor.snapshot(now: t1.addingTimeInterval(1))).percentage, 42)
        XCTAssertEqual(loadCount, 2)
    }

    func testBatterySnapshotFromRegistryDetailsPreservesDrainingAndLowPowerState() throws {
        let reading = BatteryRegistryReading(battery: [
            "CurrentCapacity": 91,
            "MaxCapacity": 100,
            "IsCharging": false,
            "ExternalConnected": true,
            "FullyCharged": false,
            "AvgTimeToEmpty": 100,
            "AvgTimeToFull": 65535,
            "PowerTelemetryData": [
                "SystemLoad": 30000,
                "SystemPowerIn": 100,
                "BatteryPower": NSNumber(value: UInt64(bitPattern: -29900))
            ]
        ])
        let details = try XCTUnwrap(BatteryDetails(registry: reading, isLowPowerMode: true))
        let snapshot = BatterySnapshot(details: details)

        XCTAssertEqual(snapshot.percentage, 91)
        XCTAssertFalse(snapshot.isCharging)
        XCTAssertTrue(snapshot.isPluggedIn)
        XCTAssertFalse(snapshot.isFullyCharged)
        XCTAssertTrue(snapshot.isLowPowerMode)
        XCTAssertEqual(try XCTUnwrap(snapshot.batteryPowerWatts), -29.9, accuracy: 0.01)
        XCTAssertEqual(snapshot.timeRemainingMinutes, 100)
        XCTAssertEqual(batteryVisualState(for: snapshot), .pluggedInDraining)
    }

    func testBatterySnapshotFromRegistryPreservesTimeToEmptyWhenACWattageIsMissing() throws {
        let drainingReading = BatteryRegistryReading(battery: [
            "CurrentCapacity": 70,
            "MaxCapacity": 100,
            "IsCharging": false,
            "ExternalConnected": true,
            "FullyCharged": false,
            "AvgTimeToEmpty": 95,
            "AvgTimeToFull": 65535
        ])
        let drainingDetails = try XCTUnwrap(BatteryDetails(registry: drainingReading, isLowPowerMode: false))
        let drainingSnapshot = BatterySnapshot(details: drainingDetails)
        let drainingPopoverStatus = batteryPowerStatus(drainingDetails)

        XCTAssertNil(drainingSnapshot.batteryPowerWatts)
        XCTAssertEqual(drainingSnapshot.timeRemainingMinutes, 95)
        XCTAssertEqual(batteryVisualState(for: drainingSnapshot), .pluggedInDraining)
        XCTAssertEqual(batteryWidgetPresentation(snapshot: drainingSnapshot).subText, "DRAIN")
        XCTAssertEqual(
            batteryWidgetStatusText(snapshot: drainingSnapshot),
            "70% - plugged in, still draining, 1h 35m remaining"
        )
        XCTAssertEqual(drainingPopoverStatus.state, .chargerTooWeak)
        XCTAssertEqual(drainingPopoverStatus.title, "Plugged in, still draining")
        XCTAssertEqual(drainingPopoverStatus.timeValue, "1h 35m")
        XCTAssertEqual(drainingPopoverStatus.timeCaption, "until empty")
        XCTAssertEqual(
            batteryPopoverAccent(details: drainingDetails, status: drainingPopoverStatus),
            batteryWidgetPresentation(snapshot: drainingSnapshot).accentColor
        )

        let unknownACReading = BatteryRegistryReading(battery: [
            "CurrentCapacity": 70,
            "MaxCapacity": 100,
            "IsCharging": false,
            "ExternalConnected": true,
            "FullyCharged": false,
            "AvgTimeToEmpty": 65535,
            "AvgTimeToFull": 65535
        ])
        let unknownACDetails = try XCTUnwrap(BatteryDetails(registry: unknownACReading, isLowPowerMode: false))
        let unknownACSnapshot = BatterySnapshot(details: unknownACDetails)
        let unknownACPopoverStatus = batteryPowerStatus(unknownACDetails)

        XCTAssertNil(unknownACSnapshot.batteryPowerWatts)
        XCTAssertNil(unknownACSnapshot.timeRemainingMinutes)
        XCTAssertEqual(batteryVisualState(for: unknownACSnapshot), .connectedToPower)
        XCTAssertEqual(batteryWidgetStatusText(snapshot: unknownACSnapshot), "70% - connected to power")
        XCTAssertEqual(unknownACPopoverStatus.state, .connectedToPower)
        XCTAssertEqual(unknownACPopoverStatus.title, "Connected to power")
        XCTAssertEqual(
            batteryPopoverAccent(details: unknownACDetails, status: unknownACPopoverStatus),
            batteryWidgetPresentation(snapshot: unknownACSnapshot).accentColor
        )
    }

    func testBatteryPopoverAccentMatchesWidgetStates() throws {
        func makeDetails(
            pct: Int,
            pluggedIn: Bool,
            charging: Bool,
            full: Bool = false,
            watts: Int64 = 0,
            lpm: Bool = false
        ) throws -> BatteryDetails {
            let reading = BatteryRegistryReading(battery: [
                "CurrentCapacity": pct,
                "MaxCapacity": 100,
                "IsCharging": charging,
                "ExternalConnected": pluggedIn,
                "FullyCharged": full,
                "PowerTelemetryData": [
                    "SystemLoad": 15000,
                    "SystemPowerIn": pluggedIn ? 15000 : 0,
                    "BatteryPower": NSNumber(value: UInt64(bitPattern: watts * 1000))
                ]
            ])
            return try XCTUnwrap(BatteryDetails(registry: reading, isLowPowerMode: lpm))
        }

        let draining = try makeDetails(pct: 91, pluggedIn: true, charging: false, watts: -30)
        XCTAssertEqual(batteryPopoverAccent(details: draining, status: batteryPowerStatus(draining)), BatteryWidgetPalette.drainingOnPower)

        let onHold = try makeDetails(pct: 80, pluggedIn: true, charging: false, watts: 0)
        XCTAssertEqual(batteryPopoverAccent(details: onHold, status: batteryPowerStatus(onHold)), BatteryWidgetPalette.onHold)

        let lpm = try makeDetails(pct: 54, pluggedIn: false, charging: false, watts: -10, lpm: true)
        XCTAssertEqual(batteryPopoverAccent(details: lpm, status: batteryPowerStatus(lpm)), BatteryWidgetPalette.lowPowerMode)

        let low = try makeDetails(pct: 14, pluggedIn: false, charging: false, watts: -12, lpm: true)
        XCTAssertEqual(batteryPopoverAccent(details: low, status: batteryPowerStatus(low)), BatteryWidgetPalette.lowBattery)
    }

    func testBatteryWidgetRendersAllSevenStatesOffscreen() throws {
        let states: [(String, BatterySnapshot)] = [
            ("draining", BatterySnapshot(percentage: 91, isCharging: false, isPluggedIn: true, batteryPowerWatts: -30, timeRemainingMinutes: 100, name: "Battery")),
            ("charging", BatterySnapshot(percentage: 58, isCharging: true, isPluggedIn: true, batteryPowerWatts: 42, timeRemainingMinutes: 45, name: "Battery")),
            ("onhold", BatterySnapshot(percentage: 80, isCharging: false, isPluggedIn: true, batteryPowerWatts: 0, timeRemainingMinutes: nil, name: "Battery")),
            ("full", BatterySnapshot(percentage: 100, isCharging: false, isPluggedIn: true, isFullyCharged: true, batteryPowerWatts: 0, timeRemainingMinutes: nil, name: "Battery")),
            ("battery", BatterySnapshot(percentage: 68, isCharging: false, isPluggedIn: false, batteryPowerWatts: -14, timeRemainingMinutes: 210, name: "Battery")),
            ("lpm", BatterySnapshot(percentage: 54, isCharging: false, isPluggedIn: false, isLowPowerMode: true, batteryPowerWatts: -9, timeRemainingMinutes: 240, name: "Battery")),
            ("low", BatterySnapshot(percentage: 14, isCharging: false, isPluggedIn: false, batteryPowerWatts: -12, timeRemainingMinutes: 40, name: "Battery"))
        ]

        let widgetHeight: CGFloat = 30
        let widgetWidth = BatteryWidgetMetrics.width(forHeight: widgetHeight)
        let rowHeight: CGFloat = 38
        let sheetSize = NSSize(width: widgetWidth + 24, height: rowHeight * CGFloat(states.count) + 12)

        final class BatteryStatesPreviewView: NSView {
            let states: [(String, BatterySnapshot)]
            let widgetWidth: CGFloat
            let widgetHeight: CGFloat
            let rowHeight: CGFloat

            init(frame: NSRect, states: [(String, BatterySnapshot)], widgetWidth: CGFloat, widgetHeight: CGFloat, rowHeight: CGFloat) {
                self.states = states
                self.widgetWidth = widgetWidth
                self.widgetHeight = widgetHeight
                self.rowHeight = rowHeight
                super.init(frame: frame)
            }

            required init?(coder: NSCoder) { fatalError() }

            override func draw(_ dirtyRect: NSRect) {
                NSColor(calibratedWhite: 0.06, alpha: 1).setFill()
                dirtyRect.fill()
                for (index, entry) in states.enumerated() {
                    let y = bounds.height - 6 - CGFloat(index + 1) * rowHeight + (rowHeight - widgetHeight) / 2
                    let rect = NSRect(x: 12, y: y, width: widgetWidth, height: widgetHeight)
                    drawBatteryWidget(snapshot: entry.1, in: rect)
                }
            }
        }

        let view = BatteryStatesPreviewView(
            frame: NSRect(origin: .zero, size: sheetSize),
            states: states,
            widgetWidth: widgetWidth,
            widgetHeight: widgetHeight,
            rowHeight: rowHeight
        )
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)

        let scaleX = CGFloat(rep.pixelsWide) / view.bounds.width
        let scaleY = CGFloat(rep.pixelsHigh) / view.bounds.height
        let iconWidth = BatteryWidgetMetrics.iconWidth(forHeight: widgetHeight)

        func pixels(in viewRect: NSRect) -> [(r: CGFloat, g: CGFloat, b: CGFloat)] {
            let minX = max(0, Int(floor(viewRect.minX * scaleX)))
            let maxX = min(rep.pixelsWide - 1, Int(ceil(viewRect.maxX * scaleX)))
            let minY = max(0, rep.pixelsHigh - Int(ceil(viewRect.maxY * scaleY)))
            let maxY = min(rep.pixelsHigh - 1, rep.pixelsHigh - Int(floor(viewRect.minY * scaleY)))
            var result: [(CGFloat, CGFloat, CGFloat)] = []
            guard minX <= maxX, minY <= maxY else { return result }
            for y in minY...maxY {
                for x in minX...maxX {
                    if let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) {
                        result.append((color.redComponent, color.greenComponent, color.blueComponent))
                    }
                }
            }
            return result
        }

        func countNonBackground(_ samples: [(r: CGFloat, g: CGFloat, b: CGFloat)]) -> Int {
            samples.filter { max($0.r, $0.g, $0.b) > 0.2 }.count
        }

        func countMatching(_ samples: [(r: CGFloat, g: CGFloat, b: CGFloat)], color: NSColor) throws -> Int {
            let expected = try XCTUnwrap(color.usingColorSpace(.deviceRGB))
            return samples.filter { pixel in
                abs(pixel.r - expected.redComponent) < 0.2
                    && abs(pixel.g - expected.greenComponent) < 0.2
                    && abs(pixel.b - expected.blueComponent) < 0.2
            }.count
        }

        for (index, entry) in states.enumerated() {
            let y = view.bounds.height - 6 - CGFloat(index + 1) * rowHeight + (rowHeight - widgetHeight) / 2
            let rowRect = NSRect(x: 12, y: y, width: widgetWidth, height: widgetHeight)
            let iconRect = NSRect(
                x: rowRect.minX + BatteryWidgetMetrics.horizontalPadding,
                y: rowRect.minY,
                width: iconWidth,
                height: rowRect.height
            )
            let textX = iconRect.maxX + BatteryWidgetMetrics.iconTextGap
            let textWidth = rowRect.maxX - BatteryWidgetMetrics.horizontalPadding - textX
            let primaryBand = NSRect(
                x: textX,
                y: rowRect.midY,
                width: textWidth,
                height: rowRect.height / 2
            )
            let subBand = NSRect(
                x: textX,
                y: rowRect.minY,
                width: textWidth,
                height: rowRect.height / 2 - 2
            )

            let iconPixels = pixels(in: iconRect)
            let primaryPixels = pixels(in: primaryBand)
            let subPixels = pixels(in: subBand)
            XCTAssertGreaterThan(countNonBackground(iconPixels), 20, "Row \(entry.0) icon was blank")
            XCTAssertGreaterThan(countNonBackground(primaryPixels), 15, "Row \(entry.0) percentage label was blank")
            XCTAssertGreaterThan(countNonBackground(subPixels), 10, "Row \(entry.0) secondary label was blank")

            let presentation = batteryWidgetPresentation(snapshot: entry.1)
            XCTAssertGreaterThan(
                try countMatching(iconPixels, color: presentation.accentColor),
                10,
                "Row \(entry.0) icon did not render expected accent color"
            )
            XCTAssertGreaterThan(
                try countMatching(subPixels, color: presentation.subTextColor),
                5,
                "Row \(entry.0) secondary label did not render expected color"
            )

            if presentation.glyph != .none {
                let brightWhite = iconPixels.filter { $0.r > 0.85 && $0.g > 0.85 && $0.b > 0.85 }.count
                XCTAssertGreaterThan(brightWhite, 5, "Row \(entry.0) missing inner white glyph")
            }
        }

        if let folder = ProcessInfo.processInfo.environment["BATTERY_WIDGET_SNAPSHOT"],
           let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("battery-widget-states.png"))
        }
    }
}
