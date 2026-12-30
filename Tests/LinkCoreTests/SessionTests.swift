import XCTest
@testable import LinkCore

final class SessionTests: XCTestCase {
    func testSwitchingAppsDoesNotTimeOut() {
        var lifetime = SessionLifetime(start:0)
        for time in [0.0,3,31,60,3600,86400] {
            XCTAssertEqual(lifetime.update(.online, at:time),.keep)
        }
    }
    func testQuitReleasesOnceAndQuickReturnSurvives() {
        var life = SessionLifetime(start:0)
        XCTAssertEqual(life.update(.online,at:2),.keep)
        XCTAssertEqual(life.update(.absent,at:10),.keep)
        XCTAssertEqual(life.update(.online,at:12.4),.keep)
        XCTAssertEqual(life.update(.absent,at:21),.keep)
        XCTAssertEqual(life.update(.absent,at:23.49),.keep)
        XCTAssertEqual(life.update(.absent,at:23.5),.release)
    }
    func testStaleDisplayRequiresContinuousEvidence() {
        var life = SessionLifetime(start:1)
        for (time,state) in [(1.0,SessionObservation.online),(2,.noDisplay),(13.99,.noDisplay),
                              (14,.unknown),(15,.noDisplay),(26,.online),(200,.noDisplay),(211.9,.noDisplay)] {
            XCTAssertEqual(life.update(state,at:time),.keep)
        }
        XCTAssertEqual(life.update(.noDisplay,at:212),.retireStale)
        XCTAssertEqual(life.update(.online,at:212.5),.keep)
    }
    func testFailedStartsAndEnumerationErrors() {
        var failed = SessionLifetime(start:10)
        XCTAssertEqual(failed.update(.absent,at:42),.keep)
        XCTAssertEqual(failed.update(.absent,at:43),.release)
        var stale = SessionLifetime(start:0)
        XCTAssertEqual(stale.update(.noDisplay,at:1),.keep)
        XCTAssertEqual(stale.update(.noDisplay,at:20.99),.keep)
        XCTAssertEqual(stale.update(.noDisplay,at:21),.retireStale)
        XCTAssertEqual(SessionObservation.observe(listed:false,displayOnline:true),.absent)
        XCTAssertEqual(SessionObservation.observe(listed:true,displayOnline:nil),.unknown)
        XCTAssertEqual(SessionObservation.observe(listed:true,displayOnline:true),.online)
        XCTAssertEqual(SessionObservation.observe(listed:true,displayOnline:false),.noDisplay)
    }
}
