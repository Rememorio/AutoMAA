import AutoMAAKit
import Foundation
import Testing
@testable import AutoMAA

@Suite("Recent recruitment highlights")
struct DashboardRunHighlightTests {
    private let client = ClientConfiguration(name: "测试客户端", kind: .official, appPath: "",
        address: "127.0.0.1:52871", profileName: "test", bundleIdentifier: "test.automaa.highlights",
        accounts: [.init(name: "甲"), .init(name: "乙", accountSelector: "fixture-selector")])
    private let runID = UUID()
    private let planID = UUID()
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func entry(_ level: LogLevel, account: Int = 0, stars: Int? = nil, message: String = "记录") -> LogEntry {
        .init(timestamp: date, level: level, message: message, runID: runID, phase: .runningTask,
              planID: planID, clientID: client.id, accountID: client.accounts[account].id, task: .recruit,
              recruitRarity: stars)
    }

    private func highlight(_ entries: [LogEntry], clients: [ClientConfiguration]? = nil, failed: Int = 0,
                           pending: Int = 0, phase: RunnerPhase = .completed) -> DashboardRunHighlight? {
        let count = Set(entries.compactMap(\.accountID)).count
        let end = LogEntry(timestamp: date, level: .warning, message: "结束", runID: runID, phase: phase,
                           planID: planID, runSummary: .init(completedSteps: count - failed - pending,
                           failedSteps: failed, unexecutedSteps: 0, totalSteps: count, unconfirmedSteps: pending))
        let session = ActivitySession(id: "sample", runID: runID, entries: entries + [end])
        return DashboardRunHighlight(session, clients: clients ?? [client])
    }

    @Test("A single typed warning targets the notice, not the task's later success", arguments: [5, 6])
    func single(stars: Int) throws {
        let notice = entry(.warning, stars: stars)
        let result = try #require(highlight([notice, entry(.success)]))
        #expect(result.kind == .recruitment)
        #expect(result.title == "公招发现 \(stars)★ 组合")
        #expect(result.entryID == notice.id)
    }

    @Test("Only the recorded participants determine whether a name is needed")
    func accountNames() throws {
        let notice = entry(.warning, account: 1, stars: 6)
        let entries = [entry(.success), notice, entry(.success, account: 1)]
        let result = try #require(highlight(entries))
        #expect(result.entryID == notice.id)
        #expect(result.title == "乙 · 公招发现 6★ 组合")
        #expect(highlight(entries, clients: [])?.title == "公招发现 6★ 组合")
        var renamed = client
        renamed.accounts[1].name = "账号 fixture-selector"
        #expect(highlight(entries, clients: [renamed])?.title == "账号 [已隐藏] · 公招发现 6★ 组合")
    }

    @Test("Several high-rarity results lead to the entire run, mixed messages keep the normal caption")
    func multiple() throws {
        let first = entry(.warning, stars: 5)
        let second = entry(.warning, account: 1, stars: 6)
        let successes = [entry(.success), entry(.success, account: 1)]
        let result = try #require(highlight([first, second] + successes))
        #expect(result.entryID == nil)
        #expect(result.title == "2 条高星公招提醒")
        #expect(highlight([first, entry(.warning, account: 1)] + successes) == nil)
        // Distinct results can share the same redacted message.
        #expect(highlight([first, entry(.warning, stars: 6), entry(.success)])?.title == result.title)
        #expect(highlight([first, entry(.warning), entry(.success)]) == nil)
    }

    @Test("Legacy messages, automatic actions and invalid evidence never imply an alert")
    func evidence() throws {
        let legacy = entry(.warning, message: "公招发现 6★ 组合")
        let restored = try JSONDecoder().decode(LogEntry.self, from: JSONEncoder().encode(legacy))
        #expect(restored.recruitRarity == nil)
        var unrelated = entry(.warning, stars: 6)
        unrelated.task = .mall
        for event in [restored, unrelated, entry(.info, stars: 6), entry(.warning, stars: 4)] {
            #expect(highlight([event, entry(.success)]) == nil)
        }
    }

    @Test("Terminal failure takes precedence, successful retries do not hide a notice")
    func precedence() throws {
        let failure = entry(.error)
        let notices = [failure, entry(.warning, account: 1, stars: 5), entry(.success, account: 1)]
        let result = try #require(highlight(notices, failed: 1))
        #expect(result.kind == .failure)
        #expect(result.entryID == failure.id)
        #expect(highlight(notices, pending: 1) == nil)
        #expect(highlight(notices + [entry(.success)], phase: .cancelled) == nil)
        #expect(highlight(notices + [entry(.success)])?.entryID == notices[1].id)
    }
}
