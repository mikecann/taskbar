import XCTest
@testable import TaskbarApp

final class ControlCenterLightsWidgetTests: XCTestCase {
    func testToggleTurnsAllLightsOffOnlyWhenEveryReachableLightIsOn() {
        XCTAssertEqual(controlCenterLightsToggleTarget(for: [true, true]), false)
        XCTAssertEqual(controlCenterLightsToggleTarget(for: [true, false]), true)
        XCTAssertEqual(controlCenterLightsToggleTarget(for: [false, false]), true)
        XCTAssertNil(controlCenterLightsToggleTarget(for: []))
    }

    func testLightStateResponseReadsThePowerStateWithoutDependingOnOtherSettings() throws {
        let data = Data(#"{"numberOfLights":1,"lights":[{"on":1,"brightness":42,"temperature":218}]}"#.utf8)

        XCTAssertTrue(try controlCenterLightPowerState(from: data))
    }

    func testPowerRequestOnlyChangesPower() throws {
        let data = try controlCenterLightPowerRequestData(isOn: false)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let lights = try XCTUnwrap(object["lights"] as? [[String: Any]])

        XCTAssertEqual(object["numberOfLights"] as? Int, 1)
        XCTAssertEqual(lights.count, 1)
        XCTAssertEqual(lights[0]["on"] as? Int, 0)
        XCTAssertNil(lights[0]["brightness"])
        XCTAssertNil(lights[0]["temperature"])
    }

    func testBonjourEndpointBuildsTheElgatoLightsURL() {
        let endpoint = ControlCenterLightEndpoint(
            id: "Elgato Key Light MK 2 B2D7",
            host: "elgato-key-light-mk-2-b2d7.local.",
            port: 9123
        )

        XCTAssertEqual(
            endpoint.lightsURL.absoluteString,
            "http://elgato-key-light-mk-2-b2d7.local.:9123/elgato/lights"
        )
    }

    func testWidgetIsInstalledAndEnabledByDefault() {
        XCTAssertEqual(installedTaskbarWidgetIDs(), [.stats, .battery, .controlCenterLights, .dateTime])
        XCTAssertTrue(TaskbarSettingValues.defaults.controlCenterLightsWidget.isEnabled)
        XCTAssertFalse(TaskbarSettingValues.defaults.controlCenterLightsWidget.controlsTeleprompter)
        XCTAssertTrue(TaskbarSettingValues.defaults.controlCenterLightsWidget.controlsStudioDisplayScaling)
        XCTAssertEqual(activeTaskbarWidgets(for: .defaults).map(\.id), [.stats, .battery, .controlCenterLights, .dateTime])
    }

    func testLegacyLightsSettingsDoNotStartControllingThePrompterWithoutOptIn() throws {
        let data = Data(#"{"isEnabled":true}"#.utf8)

        let decoded = try JSONDecoder().decode(ControlCenterLightsWidgetSettings.self, from: data)

        XCTAssertTrue(decoded.isEnabled)
        XCTAssertFalse(decoded.controlsTeleprompter)
        XCTAssertTrue(decoded.controlsStudioDisplayScaling)
    }

    func testStudioDisplayUsesLargerTextWhenLightsTurnOnAndDefaultWhenTheyTurnOff() {
        XCTAssertEqual(
            studioDisplayScaleTarget(isStudioEnabled: true),
            StudioDisplayModeSize(width: 1600, height: 900, pixelWidth: 3200, pixelHeight: 1800)
        )
        XCTAssertEqual(
            studioDisplayScaleTarget(isStudioEnabled: false),
            StudioDisplayModeSize(width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880)
        )
    }

    func testStudioDisplayModeSelectionRequiresTheExactHiDPIMode() {
        let target = StudioDisplayModeSize(width: 1600, height: 900, pixelWidth: 3200, pixelHeight: 1800)
        let modes = [
            StudioDisplayModeSize(width: 1600, height: 900, pixelWidth: 1600, pixelHeight: 900),
            StudioDisplayModeSize(width: 1600, height: 900, pixelWidth: 3200, pixelHeight: 1800)
        ]

        XCTAssertEqual(studioDisplayModeIndex(matching: target, in: modes), 1)
    }

    func testRecordItLaunchURLIsOnlyProvidedWhenTheStudioTurnsOn() {
        let homeDirectory = URL(fileURLWithPath: "/Users/mike", isDirectory: true)

        XCTAssertEqual(
            recordItLaunchURL(isStudioEnabled: true, homeDirectory: homeDirectory)?.path,
            "/Users/mike/Applications/Record It.app"
        )
        XCTAssertNil(recordItLaunchURL(isStudioEnabled: false, homeDirectory: homeDirectory))
    }

    func testMissingSettingsMigrateToEnabledDefaults() throws {
        let encoded = try JSONEncoder().encode(TaskbarSettingValues.defaults)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "controlCenterLightsWidget")

        let decoded = try JSONDecoder().decode(
            TaskbarSettingValues.self,
            from: try JSONSerialization.data(withJSONObject: object)
        )

        XCTAssertEqual(decoded.controlCenterLightsWidget, .defaults)
    }

    func testMonitorOverrideCanHideLightsButtonWithoutChangingGeneralDefault() {
        let settings = TaskbarSettings(store: RecordingControlCenterLightsSettingsStore())
        settings.updateOverrides(for: "display:studio") {
            $0.controlCenterLightsWidget = ControlCenterLightsWidgetSettings(isEnabled: false)
        }

        XCTAssertTrue(settings.preferences.general.controlCenterLightsWidget.isEnabled)
        XCTAssertFalse(settings.values(for: "display:studio").controlCenterLightsWidget.isEnabled)
        XCTAssertTrue(settings.values(for: "display:other").controlCenterLightsWidget.isEnabled)
    }

    func testMonitorWidgetMenuUpdatesItsOverrideInsteadOfTheGeneralDefault() throws {
        let settings = TaskbarSettings(store: RecordingControlCenterLightsSettingsStore())
        settings.updateOverrides(for: "display:studio") {
            $0.controlCenterLightsWidget = ControlCenterLightsWidgetSettings(isEnabled: true)
        }
        let controller = TaskbarController(settings: settings, startAtLoginSync: { _ in })
        let menu = try XCTUnwrap(
            controller.makeWidgetMenu(
                for: .controlCenterLights,
                screenID: 7,
                monitorID: "display:studio"
            )
        )
        let showItem = try XCTUnwrap(menu.items.first { $0.title == "Show Lights Button" })
        let prompterItem = try XCTUnwrap(menu.items.first { $0.title == "Include Elgato Prompter" })
        let scalingItem = try XCTUnwrap(menu.items.first { $0.title == "Scale PA27JCV for Studio" })

        _ = controller.perform(try XCTUnwrap(showItem.action), with: showItem)
        _ = controller.perform(try XCTUnwrap(prompterItem.action), with: prompterItem)
        _ = controller.perform(try XCTUnwrap(scalingItem.action), with: scalingItem)

        XCTAssertTrue(settings.preferences.general.controlCenterLightsWidget.isEnabled)
        XCTAssertFalse(settings.preferences.monitorOverrides["display:studio"]?.controlCenterLightsWidget?.isEnabled ?? true)
        XCTAssertTrue(settings.preferences.monitorOverrides["display:studio"]?.controlCenterLightsWidget?.controlsTeleprompter ?? false)
        XCTAssertFalse(settings.preferences.monitorOverrides["display:studio"]?.controlCenterLightsWidget?.controlsStudioDisplayScaling ?? true)
    }
}

private final class RecordingControlCenterLightsSettingsStore: TaskbarSettingsStoring {
    func data(forKey key: String) -> Data? { nil }
    func set(_ data: Data, forKey key: String) {}
}

final class ControlCenterLightsControllerTests: XCTestCase {
    /// One light on the network. Reads can be held back, like a slow Wi-Fi reply, and then
    /// answer with the state the light was in when they were asked.
    private final class FakeLight {
        private let lock = NSLock()
        private var isOn = false
        private var holdsReads = false
        private var heldReads: [() -> Void] = []
        private var readCount = 0

        var reads: Int {
            lock.lock()
            defer { lock.unlock() }
            return readCount
        }

        func holdReads(_ holds: Bool) {
            lock.lock()
            holdsReads = holds
            lock.unlock()
        }

        func releaseHeldReads() {
            lock.lock()
            let reads = heldReads
            heldReads = []
            lock.unlock()
            reads.forEach { $0() }
        }

        func fetch(_ endpoint: ControlCenterLightEndpoint, _ completion: @escaping (Bool?) -> Void) {
            lock.lock()
            readCount += 1
            let state = isOn
            if holdsReads {
                heldReads.append { completion(state) }
                lock.unlock()
                return
            }
            lock.unlock()
            completion(state)
        }

        func send(_ endpoint: ControlCenterLightEndpoint, _ on: Bool, _ completion: @escaping (Bool) -> Void) {
            lock.lock()
            isOn = on
            lock.unlock()
            completion(true)
        }
    }

    private func controller(for light: FakeLight) -> ControlCenterLightsController {
        let controller = ControlCenterLightsController(fetchLight: light.fetch, sendLight: light.send)
        controller.useEndpoint(ControlCenterLightEndpoint(id: "Key Light", host: "key-light.local.", port: 9123))
        return controller
    }

    // The hover panel re-reads the lights every two seconds. A read that was still out when
    // Mike flipped the switch landed afterwards and flipped the switch and icon back.
    func testAReadThatWasOutDuringASwitchCannotUndoIt() {
        let light = FakeLight()
        let controller = controller(for: light)
        XCTAssertEqual(controller.snapshot().reachableCount, 1)
        XCTAssertEqual(controller.snapshot().onCount, 0)

        light.holdReads(true)
        let readLanded = expectation(description: "the slow read lands")
        controller.refresh { readLanded.fulfill() }
        light.holdReads(false)

        let switched = expectation(description: "the lights are on")
        controller.setAll(true) { _ in switched.fulfill() }
        wait(for: [switched], timeout: 2)
        XCTAssertEqual(controller.snapshot().onCount, 1)

        light.releaseHeldReads()
        wait(for: [readLanded], timeout: 2)
        XCTAssertEqual(controller.snapshot().onCount, 1, "the read from before the switch is dropped")
    }

    func testOnlyOneReadIsOutAtATime() {
        let light = FakeLight()
        let controller = controller(for: light)
        XCTAssertEqual(light.reads, 1)

        light.holdReads(true)
        let first = expectation(description: "first read")
        let second = expectation(description: "second read")
        controller.refresh { first.fulfill() }
        controller.refresh { second.fulfill() }

        XCTAssertEqual(light.reads, 2, "the second refresh waits for the first instead of racing it")
        light.holdReads(false)
        light.releaseHeldReads()
        wait(for: [first, second], timeout: 2)

        let third = expectation(description: "a later read")
        controller.refresh { third.fulfill() }
        wait(for: [third], timeout: 2)
        XCTAssertEqual(light.reads, 3, "reads carry on once the first is back")
    }

    func testARefreshCompletionCanReadTheLightsAndNeverRunsOnTheCaller() {
        let light = FakeLight()
        let controller = controller(for: light)

        let done = expectation(description: "refresh")
        var couldRead = false
        controller.refresh {
            // Run on the controller's own queue, this would block every read of the lights
            // until it returned, and a snapshot() inside it would deadlock.
            let read = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                _ = controller.snapshot()
                read.signal()
            }
            couldRead = read.wait(timeout: .now() + 0.5) == .success
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
        XCTAssertTrue(couldRead)

        // One that's skipped because another is out answers later, not inside the call.
        light.holdReads(true)
        let held = expectation(description: "held refresh")
        controller.refresh { held.fulfill() }
        let skipped = expectation(description: "skipped refresh")
        var ranInline = true
        controller.refresh {
            ranInline = Thread.isMainThread
            skipped.fulfill()
        }
        wait(for: [skipped], timeout: 2)
        XCTAssertFalse(ranInline)

        light.holdReads(false)
        light.releaseHeldReads()
        wait(for: [held], timeout: 2)
    }

    // A read started mid-switch is thrown away when the switch finishes, and while it was
    // out it blocked the next refresh that would have counted.
    func testNoReadStartsWhileASwitchIsGoing() {
        let light = FakeLight()
        let controller = controller(for: light)
        XCTAssertEqual(light.reads, 1)

        light.holdReads(true)
        let switched = expectation(description: "the lights are on")
        controller.setAll(true) { _ in switched.fulfill() }
        XCTAssertEqual(light.reads, 2, "the switch reads the lights first")
        XCTAssertTrue(controller.snapshot().isBusy)

        let skipped = expectation(description: "refresh during the switch")
        controller.refresh { skipped.fulfill() }
        XCTAssertEqual(light.reads, 2)

        light.holdReads(false)
        light.releaseHeldReads()
        wait(for: [switched, skipped], timeout: 2)

        let next = expectation(description: "refresh after the switch")
        controller.refresh { next.fulfill() }
        wait(for: [next], timeout: 2)
        XCTAssertEqual(light.reads, 3)
        XCTAssertEqual(controller.snapshot().onCount, 1)
    }

    func testARemovedLightIsNotPutBackByAReadThatWasOut() {
        let light = FakeLight()
        let controller = controller(for: light)

        light.holdReads(true)
        let landed = expectation(description: "the slow read lands")
        controller.refresh { landed.fulfill() }
        controller.netServiceBrowser(
            NetServiceBrowser(),
            didRemove: NetService(domain: "local.", type: "_elg._tcp.", name: "Key Light"),
            moreComing: false
        )
        light.holdReads(false)
        light.releaseHeldReads()
        wait(for: [landed], timeout: 2)

        XCTAssertEqual(controller.snapshot().discoveredCount, 0)
        XCTAssertEqual(controller.snapshot().reachableCount, 0, "the light that went away stays gone")
    }
}
