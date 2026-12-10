import AutoMAAKit
import Foundation
import Testing
@testable import AutoMAA

@Suite("Account workspace details")
struct AccountWorkspaceSummaryTests {
    private let monday = GameWeek(client: .official, at: Date(timeIntervalSince1970: 1_800_000_000)).start
    private let client = ClientConfiguration(name: "测试客户端", kind: .official, appPath: "",
        address: "127.0.0.1:49735", profileName: "fixture", bundleIdentifier: "test.client.details",
        accounts: [.init(name: "同名账号"), .init(name: "同名账号")])
    private var account: AccountConfiguration { client.accounts[0] }

    @Test("only live operations and issues need an account row indicator")
    func accountIndicators() {
        for outcome: ActivityOutcome? in [nil, .completed, .handled, .partiallyHandled, .cancelled, .recorded] {
            #expect(ActivityOutcome.accountListIndicator(outcome, hasMatchingIssue: false) == nil)
        }
        for outcome: ActivityOutcome in [.running, .stopping, .failed, .awaitingReview] {
            #expect(ActivityOutcome.accountListIndicator(outcome, hasMatchingIssue: false) == outcome)
        }
        #expect(ActivityOutcome.accountListIndicator(nil, hasMatchingIssue: true) == .awaitingReview)
    }

    private func summary(plans: [AutomationPlan] = [], date: Date? = nil, memory: FightStageMemory = .init(),
                         weekly: WeeklyAnnihilationState = .init(), entries: [LogEntry] = [], active: UUID? = nil) -> AccountWorkspaceSummary {
        .init(client: client, account: account, plans: plans, at: date ?? monday,
              memory: memory, weekly: weekly, entries: entries, activeRunID: active)
    }

    @Test("the selected account shows the recovery stage and the earliest participating weekly policy")
    func applicablePolicies() {
        var early = AutomationPlan(name: "周一")
        early.fight.weeklyAnnihilation = .init(enabled: true)
        var late = AutomationPlan(name: "周日")
        late.fight.weeklyAnnihilation = .init(enabled: true, startDay: .sunday)
        var memory = FightStageMemory()
        memory.remember("1-7", clientID: client.id, accountID: account.id)
        memory.markRecoveryRequired(clientID: client.id, accountID: account.id, stage: "CE-6", temporaryStage: "LS-6")
        memory.remember("SK-5", clientID: client.id, accountID: client.accounts[1].id)
        let details = summary(plans: [late, early], memory: memory)
        #expect(details.stage == "CE-6")
        #expect(details.weeklyStatus == .pending)
        early.fight.enabled = false
        #expect(summary(plans: [late, early]).weeklyStatus == .notStarted)
        late.includesAllEnabledAccounts = false
        late.accountIDs = [client.accounts[1].id]
        #expect(summary(plans: [late, early]).weeklyStatus == .disabled)
    }

    @Test("the account retains shared weekly evidence until its server week changes")
    func sharedWeeklyResult() {
        var weekly = WeeklyAnnihilationState()
        weekly.record(.init(status: .unconfirmed), client: client, accountID: account.id, weekStart: monday)
        #expect(summary(weekly: weekly).weeklyStatus == .unconfirmed)
        weekly.record(.init(status: .completed, reason: .weeklyLimit), client: client, accountID: account.id, weekStart: monday)
        #expect(summary(weekly: weekly).weeklyStatus == .completed)
        #expect(summary(date: monday.addingTimeInterval(7 * 86400), weekly: weekly).weeklyStatus == .disabled)
    }

    @Test("a schedule caption preserves membership status and distinguishes an unverified installation")
    func membershipSchedule() throws {
        let active = try #require(AccountPlanMembership(plan: .init(name: "计划"), clientEnabled: true, account: account))
        #expect(active.caption(schedule: .unscheduled, at: monday) == nil)
        #expect(active.caption(schedule: .needsAttention, at: monday) == "定时需检查")
        let membership = try #require(AccountPlanMembership(plan: .init(name: "计划"), clientEnabled: false, account: account))
        #expect(membership.caption(schedule: .unscheduled, at: monday) == membership.detail)
        #expect(membership.caption(schedule: .needsAttention, at: monday) == "启用客户端后自动参与 · 定时需检查")
        #expect(membership.caption(schedule: .scheduled(monday), at: monday)?.contains("方案下次定时 今天") == true)
    }

    @Test("only the three newest matching runs link to this account's results, excluding live runs and manual decisions")
    func recentHistory() {
        let plan = AutomationPlan(name: "日常")
        let results = (0..<8).map { index in
            LogEntry(timestamp: monday.addingTimeInterval(Double(index)), level: .success, message: "完成",
                     runID: UUID(), phase: .runningTask, planID: plan.id, clientID: client.id, accountID: account.id, task: .award)
        }
        var entries = results
        entries[4].accountID = client.accounts[1].id
        entries[5].clientID = UUID()
        entries[6].manualFightDecision = true
        entries.append(.init(timestamp: monday.addingTimeInterval(4), level: .error, message: "失败",
                             runID: results[3].runID, planID: plan.id, clientID: client.id, accountID: client.accounts[1].id, task: .fight))
        let recent = summary(plans: [plan], entries: entries, active: results[7].runID).recentRuns
        #expect(recent.map(\.entryID) == [results[3].id, results[2].id, results[1].id])
        #expect(recent.map(\.runID) == [results[3].runID, results[2].runID, results[1].runID])
        #expect(recent.allSatisfy { $0.issue == nil })
        #expect(recent.first?.detail == "已处理 1 项")
        #expect(recent.first?.title == plan.name)
    }

    @Test("unconfirmed fights take precedence over later successes without borrowing the plan's result")
    func accountIssue() {
        let planID = UUID()
        let runID = UUID()
        let issue = LogEntry(timestamp: monday, level: .warning, message: "作战中断", runID: runID,
                             planID: planID, clientID: client.id, accountID: account.id, task: .fight, fightResult: .init(status: .unconfirmed))
        let success = LogEntry(timestamp: monday.addingTimeInterval(1), level: .success, message: "完成", runID: runID,
                               planID: planID, clientID: client.id, accountID: account.id, task: .award)
        let recent = summary(entries: [issue, success]).recentRuns
        #expect(recent.first?.entryID == issue.id)
        #expect(recent.first?.runID == runID)
        #expect(recent.first?.issue == .awaitingReview)
        #expect(recent.first?.detail == "理智作战 · 结果未确认")
        #expect(recent.first?.title == "已移除的方案")
    }

    @Test("legacy account history keeps an exact log target without inventing a run ID")
    func legacyRecord() throws {
        let entry = LogEntry(timestamp: monday, level: .error, message: "未完成",
                             planID: UUID(), clientID: client.id, accountID: account.id, task: .recruit)
        let recent = try #require(summary(entries: [entry]).recentRuns.first)
        #expect(recent.runID == nil)
        #expect(recent.id == ActivityHistory.sessions(from: [entry]).first?.id)
        #expect(recent.entryID == entry.id)
        #expect(recent.issue == .failed)
    }
}
