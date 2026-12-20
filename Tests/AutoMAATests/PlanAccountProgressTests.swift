import AutoMAAKit
import Foundation
import Testing
@testable import AutoMAA

@Suite("Account progress by plan and round")
struct PlanAccountProgressTests {
    private var plan = AutomationPlan.completeRoutine
    private let client = ClientConfiguration(name: "测试", kind: .official, appPath: "",
        address: "127.0.0.1:52715", profileName: "test", bundleIdentifier: "test.automaa.progress",
        accounts: [.init(name: "同名", accountSelector: "sample-a"), .init(name: "同名", accountSelector: "sample-b")])
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private let runID = UUID()

    private func step(_ index: Int, _ task: TaskKind) -> WorkflowStep {
        .init(planID: plan.id, clientID: client.id, accountID: client.accounts[index].id, task: task)
    }

    private func snapshot(_ state: ExecutionState, entries: [LogEntry] = [], phase: RunnerPhase? = nil,
                          clients: [ClientConfiguration]? = nil, now: Date? = nil) -> PlanAccountProgress {
        let clients = clients ?? [client]
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: clients, plans: [plan])
        let statuses = PlanTaskStatusSnapshot(plan: plan, clients: clients, state: state, entries: entries,
            activeRun: phase.map { .init(planID: plan.id, runID: runID, phase: $0) }, now: now ?? date)
        let progress = PlanContinuation(configuration: config, planID: plan.id, state: state, history: entries, now: now ?? date)
        return PlanAccountProgress(plan: plan, clients: clients, statuses: statuses, progress: progress,
                                   running: phase != nil, cancelling: false, runID: phase == nil ? nil : runID)
    }

    @Test("display order follows eligible accounts and only exposes matching problems by name")
    func eligibleRows() {
        var first = client
        first.accounts.reverse()
        first.accounts[0].accountSelector = ""
        first.accounts.append(.init(name: "停用", enabled: false))
        var disabled = client
        disabled.id = UUID()
        disabled.enabled = false
        let rows = snapshot(.init(), clients: [disabled, first]).rows
        #expect(rows.map(\.id.account) == first.accounts.prefix(2).map(\.id))
        #expect(rows.first?.hasMatchingIssue == true)
        #expect(rows.first?.detail == "缺少匹配片段")
        #expect(rows.last?.outcome == nil)
        #expect(rows.last?.detail == "尚未运行")
        var scoped = self
        scoped.plan.includesAllEnabledAccounts = false
        scoped.plan.accountIDs = [first.accounts[0].id]
        #expect(scoped.snapshot(.init(), clients: [first]).rows.map(\.detail) == ["缺少匹配片段"])
    }

    @Test("a new attempt never borrows the previous round and running steps follow identity rather than name")
    func activeIdentity() {
        var state = ExecutionState().forGameDays(of: [client], at: date)
        let round = state.startRound(for: plan.id, at: date)
        for task in plan.enabledTasks { state.completedSteps.insert(step(0, task).key) }
        let preparing = snapshot(state, phase: .preparing)
        #expect(preparing.rows.allSatisfy { $0.outcome == nil })
        var event = LogEntry(timestamp: date, level: .info, message: "准备", runID: runID, phase: .switchingAccount,
                             planID: plan.id, clientID: client.id, accountID: client.accounts[1].id, roundID: round.id)
        let switching = snapshot(state, entries: [event], phase: .switchingAccount)
        #expect(switching.rows[1].outcome == .running)
        #expect(switching.rows.first?.outcome == .completed)
        event.task = .infrast
        event.phase = .runningTask
        let active = snapshot(state, entries: [event], phase: .runningTask)
        #expect(active.rows[1].detail == TaskKind.infrast.title)
        #expect(active.rows[1].id.account == client.accounts[1].id)
        event.runID = UUID()
        #expect(snapshot(state, entries: [event], phase: .runningTask).rows.allSatisfy { $0.outcome != .running })
    }

    @Test("failed and successful tasks stay scoped to their account and game day")
    func scopedOutcomes() {
        var state = ExecutionState().forGameDays(of: [client], at: date)
        let round = state.startRound(for: plan.id, at: date)
        for task in plan.enabledTasks { state.completedSteps.insert(step(0, task).key) }
        let completed = LogEntry(timestamp: date, level: .success, message: "已完成", runID: runID, phase: .runningTask,
                                 planID: plan.id, clientID: client.id, accountID: client.accounts[0].id, task: .award, roundID: round.id)
        var failure = LogEntry(timestamp: date, level: .error, message: "未完成", runID: runID, phase: .runningTask,
                               planID: plan.id, clientID: client.id, accountID: client.accounts[1].id, task: .infrast, roundID: round.id)
        let rows = snapshot(state, entries: [completed, failure]).rows
        #expect(rows[0].outcome == .completed)
        #expect(rows[1].detail == "基建失败")
        #expect(rows[1].outcome == .failed)
        failure.roundID = UUID()
        #expect(snapshot(state, entries: [failure]).rows[1].outcome == nil)
        #expect(snapshot(state, entries: [completed], now: date.addingTimeInterval(86400)).rows[0].outcome == nil)
    }

    @Test("skips, missing history and unconfirmed results cannot turn into successful tasks")
    func uncertainWork() {
        var state = ExecutionState().forGameDays(of: [client], at: date)
        state.startRound(for: plan.id, at: date)
        for task in plan.enabledTasks where task != .fight { state.completedSteps.insert(step(0, task).key) }
        state.record(.init(status: .manuallyHandled), for: step(0, .fight).key, at: date)
        state.record(.init(status: .unconfirmed, stage: "1-7", kind: .regular), for: step(1, .fight).key, at: date)
        let rows = snapshot(state).rows
        #expect(rows[0].outcome == .handled)
        #expect(rows[1].outcome == .awaitingReview)
        #expect(rows[1].detail == "理智作战需处理")
    }

    @Test("the overview and plan use the same eligible account order and never repeat a live account name")
    func accountTitles() {
        let scope = PlanAccountScope(plan: plan, clients: [client])
        #expect(scope.planTitle == "2 个账号")
        #expect(scope.overviewTitle == "1 个客户端 · 2 个账号")
        var event = LogEntry(timestamp: date, level: .info, message: "账号「同名」：正在执行基建（重试 1）",
                             runID: runID, phase: .runningTask, planID: plan.id, clientID: client.id,
                             accountID: client.accounts[1].id, task: .infrast)
        #expect(scope.statusMessage(event.message, entry: event) == "测试 · 同名（2/2） · 正在执行基建（重试 1）")
        #expect(scope.statusMessage("正在安全停止", entry: event) == "正在安全停止")
        event.message = "正在准备账号「同名」"
        #expect(scope.statusMessage(event.message, entry: event) == "测试 · 同名（2/2） · 正在准备")
        var one = client
        one.accounts.removeFirst()
        let single = PlanAccountScope(plan: plan, clients: [one])
        #expect(single.planTitle == "同名")
        #expect(single.overviewTitle == "测试 · 同名")
        #expect(single.statusMessage(event.message, entry: event) == "测试 · 同名 · 正在准备")
        let empty = PlanAccountScope(plan: plan, clients: [])
        #expect(empty.planTitle == "尚未选择账号")
        #expect(empty.statusMessage(event.message, entry: event) == event.message)
    }

    @Test("the task list always identifies a single account and keeps scheduling and missing-account information")
    func taskListSummary() {
        let multiple = PlanAccountScope(plan: plan, clients: [client])
        #expect(multiple.taskListSummary(schedule: nil) == "2 个账号")
        #expect(multiple.taskListSummary(schedule: "每天 08:00") == "2 个账号 · 每天 08:00")
        var one = client
        one.accounts[1].enabled = false
        let single = PlanAccountScope(plan: plan, clients: [one])
        #expect(single.taskListSummary(schedule: nil) == "同名")
        #expect(single.taskListSummary(schedule: "每天 08:00") == "同名 · 每天 08:00")
        #expect(single.taskListSummary(schedule: "定时需检查") == "同名 · 定时需检查")
        let empty = PlanAccountScope(plan: plan, clients: [])
        #expect(empty.taskListSummary(schedule: nil) == "尚未选择账号")
    }

    @Test("only one terminal task failure can be named and linked from a recent run")
    func recentFailure() {
        var fixture = client
        fixture.accounts[1].name = "小号"
        let first = LogEntry(timestamp: date, level: .error, message: "失败", runID: runID, phase: .runningTask,
                             planID: plan.id, clientID: client.id, accountID: client.accounts[0].id, task: .recruit)
        var retry = first
        retry.id = UUID()
        retry.level = .success
        let failure = LogEntry(timestamp: date, level: .error, message: "失败", runID: runID, phase: .runningTask,
                               planID: plan.id, clientID: client.id, accountID: client.accounts[1].id, task: .infrast)
        var end = LogEntry(timestamp: date, level: .warning, message: "部分完成", runID: runID, phase: .completed,
                           planID: plan.id, runSummary: .init(completedSteps: 1, failedSteps: 1, unexecutedSteps: 0, totalSteps: 2))
        func session(_ entries: [LogEntry]) -> ActivitySession {
            .init(id: "sample", runID: runID, entries: entries + [end])
        }
        let recorded = session([first, retry, failure])
        let issue = DashboardRunHighlight(recorded, clients: [fixture])
        #expect(issue?.entryID == failure.id)
        #expect(issue?.title == "小号 · 基建失败")
        #expect(DashboardRunHighlight(recorded, clients: []) == nil)
        #expect(DashboardRunHighlight(recorded, clients: [client]) == nil)
        var other = fixture
        other.id = UUID()
        other.name = "另一个客户端"
        #expect(DashboardRunHighlight(recorded, clients: [other, fixture])?.title == "测试 · 小号 · 基建失败")
        #expect(DashboardRunHighlight(session([first, failure]), clients: [fixture]) == nil)
        #expect(DashboardRunHighlight(session([first, retry]), clients: [fixture]) == nil)
        end.runSummary?.unconfirmedSteps = 1
        #expect(DashboardRunHighlight(session([failure]), clients: [fixture]) == nil)
    }
}
