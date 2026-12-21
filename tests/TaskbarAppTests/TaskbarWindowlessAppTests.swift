import XCTest
@testable import TaskbarApp

final class TaskbarWindowlessAppTests: XCTestCase {
    func testRunningAppWithoutWindowsIsCompactAndReopensOnClick() throws {
        let app = TaskbarRunningApp(name: "Preview", pid: 42, bundleID: "com.apple.Preview", appPath: "/Applications/Preview.app")
        let items = buildTaskbarItems(windows: [], frontmostPID: 42, runningApps: [app])
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(item.pid, 42)
        XCTAssertTrue(item.isFrontmost)
        XCTAssertFalse(taskbarItemShowsLabel(item))
        XCTAssertEqual(taskbarItemClickAction(for: item), .launch)
    }

    func testRunningPinnedAppDoesNotAlsoCreateClosedLauncher() {
        let app = TaskbarRunningApp(name: "Preview", pid: 42, bundleID: "com.apple.Preview", appPath: "/Applications/Preview.app")
        let items = buildTaskbarItems(windows: [], frontmostPID: nil,
            pinnedApps: [PinnedApp(displayName: app.name, bundleID: app.bundleID, appPath: app.appPath)], runningApps: [app])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.pid, 42)
        XCTAssertEqual(items.first?.isPinned, true)
    }

    func testAppsWithWindowsOnAnotherMonitorDoNotGetWindowlessButtons() {
        let app = TaskbarRunningApp(name: "Preview", pid: 42, bundleID: "com.apple.Preview", appPath: "/Applications/Preview.app")
        XCTAssertTrue(taskbarWindowlessApps([app], representedPIDs: [42]).isEmpty)
        XCTAssertEqual(taskbarWindowlessApps([app], representedPIDs: []).count, 1)
    }

    // macOS sometimes lists old copies of an app whose processes are long gone (on 21 Dec 2026,
    // eleven dead MessageBear pids from earlier days came back at once and each got a button).
    func testAppsWhoseProcessHasExitedDoNotGetWindowlessButtons() {
        let live = TaskbarRunningApp(name: "MessageBear", pid: 42, bundleID: "co.cannstudios.messagebear", appPath: "/Applications/MessageBear.app")
        let dead = TaskbarRunningApp(name: "MessageBear", pid: 7, bundleID: "co.cannstudios.messagebear", appPath: "/Applications/MessageBear.app")
        let apps = taskbarWindowlessApps([live, dead], representedPIDs: [], isProcessAlive: { $0 == 42 })
        XCTAssertEqual(apps.map(\.pid), [42])
    }

    func testProcessAliveCheckSeesThisProcessAndNotAnUnusedPID() {
        XCTAssertTrue(isProcessAlive(getpid()))
        XCTAssertFalse(isProcessAlive(99_999_999))
    }
}
