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

        XCTAssertEqual(batteryWidgetStatusText(snapshot: onBattery), "59% - on battery, 2h 5m remaining")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: pluggedInDraining), "91% - plugged in, still draining, 1h 40m remaining")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: charging), "58% - charging, 45m until full")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: onHold), "80% - plugged in, not charging")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: full), "100% - fully charged")
        XCTAssertEqual(batteryWidgetStatusText(snapshot: lowPowerMode), "54% - on battery (Low Power Mode), 4h 0m remaining")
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

        if let folder = ProcessInfo.processInfo.environment["BATTERY_WIDGET_SNAPSHOT"],
           let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("battery-widget-states.png"))
        }
    }
}
