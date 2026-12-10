import AutoMAAKit
import Foundation
import Testing
@testable import AutoMAA

@Suite("Dashboard account readings")
struct DashboardAccountsTests {
    let date = Date(timeIntervalSince1970: 1_795_000_000)

    @Test("natural recovery advances in six-minute steps and preserves an over-cap observation")
    func naturalRecovery() {
        func estimate(_ current: Int, secondsAgo: Double) -> DashboardSanity {
            .init(reading: .init(current: current, maximum: 135, observedAt: date.addingTimeInterval(-secondsAgo)), at: date)
        }
        #expect(estimate(60, secondsAgo: 359).value == "60 / 135")
        #expect(estimate(60, secondsAgo: 360).value == "61 / 135")
        #expect(estimate(134, secondsAgo: 600).detail == "预计已回满")
        #expect(estimate(141, secondsAgo: 600).value == "141 / 135")
        #expect(estimate(141, secondsAgo: 600).metric.fraction == 1)
    }

    @Test("uncertain and day-old readings remain historical, missing or future readings produce no estimate")
    func historicalReadings() {
        let old = SanityReading(current: 64, maximum: 135, observedAt: date.addingTimeInterval(-86_400))
        let uncertain = SanityReading(current: 64, maximum: 135, observedAt: date.addingTimeInterval(-400), isReliable: false)
        let future = SanityReading(current: 64, maximum: 135, observedAt: date.addingTimeInterval(4))
        for reading in [old, uncertain] {
            let sanity = DashboardSanity(reading: reading, at: date)
            #expect(sanity.fullAt == nil && sanity.observedAt == reading.observedAt)
            #expect(sanity.title == "上次理智" && sanity.value == "64 / 135")
        }
        for reading: SanityReading? in [nil, future] {
            #expect(DashboardSanity(reading: reading, at: date).observedAt == nil)
        }
    }

    @Test("account filter and plan switch preserve observed rewards and compare only usable estimates")
    func planScope() {
        let accounts = ["小号", "主号", "其他"].map { AccountConfiguration(name: $0) }
        let client = ClientConfiguration(name: "测试客户端", kind: .official, appPath: "/tmp/board-fixture.app",
                                        address: "127.0.0.1:49331", profileName: "board-fixture",
                                        bundleIdentifier: "test.board.client", accounts: accounts)
        var readings = AccountSanityState()
        for (index, current) in [135, 134, 100].enumerated() {
            readings.record(.init(current: current, maximum: 135, observedAt: date, isReliable: index != 0),
                            client: client, account: accounts[index])
        }
        var weekly = WeeklyAnnihilationState()
        weekly.record(.init(status: .completed, times: 1, reason: .weeklyLimit, kind: .annihilation),
                      client: client, accountID: accounts[1].id, weekStart: GameWeek(client: .official, at: date).start, at: date)
        weekly.record(.init(status: .unconfirmed, times: 0, reason: .missingEvidence, kind: .annihilation),
                      client: client, accountID: accounts[0].id, weekStart: GameWeek(client: .official, at: date).start, at: date)
        let schedule = DashboardScheduleState.scheduled(date.addingTimeInterval(3600))
        func board(_ plan: AutomationPlan, schedule: DashboardScheduleState) -> DashboardAccounts {
            .init(plan: plan, clients: [client], readings: readings, weekly: weekly, schedule: schedule, at: date)
        }
        let all = board(.init(name: "全部"), schedule: schedule)
        let overview = all.metrics(for: nil)
        #expect(overview.sanity.detail == "主号 · 2/3 可估算")
        #expect(overview.weekly.value == "1 / 3 已满" && overview.weekly.detail.contains("1 个账号待确认"))
        #expect(overview.footnote?.contains("54 分钟") == true)
        let groupSelection = all.metrics(for: all.rows[0].id)
        #expect(groupSelection.sanity.title == "上次理智" && groupSelection.weekly.value == "待确认")
        let single = board(.init(name: "单账号", includesAllEnabledAccounts: false, accountIDs: [accounts[1].id]),
                           schedule: .needsAttention)
        #expect(single.rows.count == 1)
        #expect(single.metrics(for: nil).weekly.value == "本周已满")
        #expect(single.metrics(for: nil).sanity.value == "134 / 135")
        #expect(single.metrics(for: nil).schedule.value == "需检查")
    }
}
