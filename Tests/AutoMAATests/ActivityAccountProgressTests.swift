import AutoMAAKit
import Foundation
import Testing
@testable import AutoMAA

@Suite("Per-account activity steps")
struct ActivityAccountProgressTests {
    let plan = AutomationPlan.completeRoutine
    let run = UUID()
    let client = ClientConfiguration(name: "测试端", kind: .official, appPath: "",
        address: "127.0.0.1:57129", profileName: "fixture", bundleIdentifier: "test.automaa.activity",
        accounts: [.init(name: "主号", accountSelector: "test-a"), .init(name: "小号", accountSelector: "test-b")])

    private func event(_ index: Int, _ task: TaskKind, _ level: LogLevel, _ text: String = "") -> LogEntry {
        LogEntry(level: level, message: text, runID: run, phase: .runningTask, planID: plan.id,
                 clientID: client.id, accountID: client.accounts[index].id, task: task)
    }

    @Test("history keeps original order, final retry and unresolved evidence even when the plan changes")
    func history() throws {
        let entries = [event(1, .mall, .error), event(1, .mall, .success), event(1, .recruit, .info, "正在执行公开招募"),
                       event(0, .infrast, .error), event(0, .award, .info, "领取奖励本轮已处理，已跳过")]
        let session = try #require(ActivityHistory.sessions(from: entries).first)
        let progress = ActivityRunProgress(history: session, clients: [client])
        #expect(progress.accounts.map(\.name) == ["小号", "主号"])
        let first = try #require(progress.accounts.first)
        #expect(first.steps.map(\.task) == [.mall, .recruit])
        #expect(first.steps.map(\.status) == [.success, .none])
        #expect(first.steps.map(\.entryID) == [entries[1].id, entries[2].id])
        #expect(progress.accounts.last?.steps.map(\.status) == [.failure, .skipped])
        #expect(progress.entries(entries, for: first.id) == Array(entries.prefix(3)))
        #expect(progress.entries(entries, for: nil) == entries)
        #expect(progress.entries(entries, for: .init(client: UUID(), account: first.id.account)) == entries)
    }

    @Test("a live run shows waiting accounts and links only to events in this run")
    func current() throws {
        var state = ExecutionState().forGameDays(of: [client], at: .now)
        let round = state.startRound(for: plan.id, at: .now)
        var start = event(0, .infrast, .info, "正在执行基建")
        start.roundID = round.id
        var earlier = event(1, .infrast, .error)
        earlier.roundID = round.id
        earlier.runID = UUID()
        let status = PlanTaskStatusSnapshot(plan: plan, clients: [client], state: state, entries: [earlier, start],
            activeRun: .init(planID: plan.id, runID: run, phase: .runningTask))
        let progress = ActivityRunProgress(plan: plan, clients: [client], statuses: status, entries: [start])
        #expect(progress.accounts.count == 2)
        #expect(progress.current == progress.accounts.first?.id)
        #expect(progress.accounts.first?.steps.map(\.task) == plan.enabledTasks)
        #expect(progress.accounts.first?.steps.first(where: { $0.task == .infrast })?.status == .running)
        #expect(progress.accounts.last?.steps.allSatisfy { $0.entryID == nil } == true)
    }
}
