import XCTest
@testable import TaskbarApp

final class DateTimeWidgetClickTests: XCTestCase {
    func testClickOpensCalenbearWhenInstalled() {
        let calenbear = URL(fileURLWithPath: "/Applications/Calenbear.app")
        let calendar = URL(fileURLWithPath: "/System/Applications/Calendar.app")
        let url = calendarAppURLForClockClick { bundleID in
            switch bundleID {
            case calenbearBundleIdentifier: return calenbear
            case appleCalendarBundleIdentifier: return calendar
            default: return nil
            }
        }
        XCTAssertEqual(url, calenbear)
    }

    func testClickFallsBackToAppleCalendarWithoutCalenbear() {
        let calendar = URL(fileURLWithPath: "/System/Applications/Calendar.app")
        let url = calendarAppURLForClockClick { bundleID in
            bundleID == appleCalendarBundleIdentifier ? calendar : nil
        }
        XCTAssertEqual(url, calendar)
    }

    func testClickDoesNothingWithNoCalendarApp() {
        XCTAssertNil(calendarAppURLForClockClick { _ in nil })
    }
}
