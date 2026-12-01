import XCTest
@testable import TaskbarApp

final class SingleInstanceTests: XCTestCase {
    func testASecondLaunchIsRefusedWhileTheFirstHoldsTheLock() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SingleInstanceTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // The folder doesn't exist yet, like Application Support on a fresh Mac.
        let path = folder.appendingPathComponent("taskbar.lock").path

        var first = SingleInstance.acquire(path: path)
        XCTAssertNotNil(first)
        XCTAssertNil(SingleInstance.acquire(path: path))

        first = nil
        XCTAssertNotNil(SingleInstance.acquire(path: path), "quitting lets the next launch in")
    }

    // macOS's daily tmp cleaner deleted /tmp/mikerosoft-taskbar.lock from under the running
    // bar after a few days, so a second launch would have started a second set of bars.
    func testTheLockLivesSomewhereTmpCleanupDoesNotSweep() {
        let path = SingleInstance.defaultLockPath

        XCTAssertFalse(path.hasPrefix("/tmp/"))
        XCTAssertFalse(path.hasPrefix("/private/tmp/"))
        XCTAssertTrue(path.hasSuffix("/Library/Application Support/Mikerosoft Taskbar/taskbar.lock"), path)
    }
}
