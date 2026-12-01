import XCTest
@testable import TaskbarApp

final class AgentChromeTests: XCTestCase {
    func testKnowsBrowserBearsAgentChromeByItsProfileFolder() {
        XCTAssertTrue(isAgentChromeArguments([
            "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            "--user-data-dir=/Users/m5-mike/Library/Application Support/BrowserBear/agent/chrome-profile",
            "--remote-debugging-port=9339",
        ]))
    }

    func testLeavesTheUsersOwnChromeAlone() {
        XCTAssertFalse(isAgentChromeArguments(["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"]))
        XCTAssertFalse(isAgentChromeArguments([
            "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            "--user-data-dir=/tmp/some-test-profile",
        ]))
    }

    // Pids come round again within minutes on a busy Mac. A restarted agent Chrome landing
    // on a pid remembered as "not the agent" brought its blank Chrome button back.
    func testAPidThatNowBelongsToANewProcessIsLookedUpAgain() {
        let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        let agentProfile = "--user-data-dir=/Users/mike/Library/Application Support/BrowserBear/agent/chrome-profile"
        var startTimes: [pid_t: UInt64] = [42: 1_000]
        var commandLines: [pid_t: [String]] = [42: [chrome]]
        var lookups = 0
        let processes = AgentChromeProcesses(
            arguments: { pid in
                lookups += 1
                return commandLines[pid]
            },
            startTime: { startTimes[$0] }
        )

        XCTAssertFalse(processes.contains(42))
        XCTAssertFalse(processes.contains(42))
        XCTAssertEqual(lookups, 1, "the same process is only looked up once")

        startTimes[42] = 2_000
        commandLines[42] = [chrome, agentProfile]
        XCTAssertTrue(processes.contains(42))
        XCTAssertTrue(processes.contains(42))
        XCTAssertEqual(lookups, 2)
    }

    func testReadsThisProcesssStartTime() {
        let started = processStartTime(pid: getpid())
        XCTAssertNotNil(started)
        XCTAssertEqual(processStartTime(pid: getpid()), started)
    }

    func testReadsThisProcesssOwnArguments() {
        let arguments = processArguments(pid: getpid())
        XCTAssertEqual(arguments?.first.map { URL(fileURLWithPath: $0).lastPathComponent }, URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent)
    }
}
