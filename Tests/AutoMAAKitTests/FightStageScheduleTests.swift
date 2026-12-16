import Foundation
import XCTest
@testable import AutoMAAKit

final class FightStageScheduleTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_735_689_600) // 2025-01-01 00:00 UTC

    private func schedule(_ groups: String, server: String = "Official") throws -> FightStageSchedule {
        let json = #"{"\#(server)":{"sideStoryStage":{\#(groups)}}}"#
        return try FightStageSchedule(data: Data(json.utf8))
    }

    func testMatchesValuesByServerAndLocalDeadline() throws {
        let group = """
        "SSReopen":{
          "Activity":{"TimeZone":8,"UtcStartTime":"2024/12/20 04:00:00","UtcExpireTime":"2025/01/01 08:00:00"},
          "Stages":[{"Value":"ZZ-7","Display":"复刻"},{"Value":"SSReopen-ZZ"}]
        }
        """
        let calendar = try schedule(group)
        XCTAssertFalse(calendar.isExpired("ZZ-7", for: .official, at: now.addingTimeInterval(-1)))
        XCTAssertTrue(calendar.isExpired("ZZ-7", for: .official, at: now))
        XCTAssertTrue(calendar.isExpired("zz-7", for: .bilibili, at: now))
        XCTAssertTrue(calendar.isExpired("SSReopen-ZZ", for: .official, at: now))
        XCTAssertFalse(calendar.isExpired("ZZ-8", for: .official, at: now))
        XCTAssertFalse(calendar.isExpired("ZZ-7", for: .txwy, at: now))
        XCTAssertTrue(try schedule(group, server: "txwy").isExpired("ZZ-7", for: .txwy, at: now))
    }

    func testStageDatesOverrideTheGroupAndActiveRerunsTakePrecedence() throws {
        let calendar = try schedule("""
        "past":{
          "Activity":{"TimeZone":-7,"UtcStartTime":"2024/12/12 04:00:00","UtcExpireTime":"2024/12/31 17:00:00"},
          "Stages":[{"Value":"ZZ-6"},{"Value":"ZZ-7"},{"Value":"ZZ-8","Activity":{
            "TimeZone":-7,"UtcStartTime":"2024/12/25 04:00:00","UtcExpireTime":"2024/12/31 17:00:01"
          }}]
        },
        "SSReopen":{
          "Activity":{"TimeZone":-7,"UtcStartTime":"2024/12/31 16:00:00","UtcExpireTime":"2025/01/10 04:00:00"},
          "Stages":[{"Value":"ZZ-7"}]
        }
        """, server: "YoStarEN")
        XCTAssertTrue(calendar.isExpired("ZZ-6", for: .yoStarEN, at: now))
        XCTAssertFalse(calendar.isExpired("ZZ-7", for: .yoStarEN, at: now))
        XCTAssertFalse(calendar.isExpired("ZZ-8", for: .yoStarEN, at: now))
    }

    func testMissingOrInvalidDatesDoNotBlockNavigation() throws {
        for date in ["", "2024/02/31 12:00:00", "2024/02/01", "2024/01/01 00:00:00"] {
            let calendar = try schedule("""
            "past":{
              "Activity":{"TimeZone":8,"UtcStartTime":"2024/01/05 04:00:00","UtcExpireTime":"\(date)"},
              "Stages":[{"Value":"ZZ-7"}]
            }
            """)
            XCTAssertFalse(calendar.isExpired("ZZ-7", for: .official, at: now))
        }
        XCTAssertFalse(try schedule(#""missing":{"Stages":[{"Value":"ZZ-7"}]}"#)
            .isExpired("ZZ-7", for: .official, at: now))
    }
}
