@testable import AutoMAAKit
import Foundation
import Testing
@testable import AutoMAA

@Suite("Continuation presentation")
struct ContinuationPresentationTests {
    @Test("collapsed fight settings summarize only active controls inside the disclosure")
    func collapsedFightSettings() {
        var fight = FightConfiguration()
        fight.stone = 0
        fight.medicine = 3
        fight.drGrandet = true
        #expect(fight.advancedOptionsSummary == nil)
        fight.medicineExpireDays = 2
        fight.fallbackStage = "1-7"
        #expect(fight.advancedOptionsSummary == "用 2 天内到期的理智药 · 备用关卡 1-7")
        fight.stone = 3
        #expect(fight.advancedOptionsSummary?.contains("博朗台碎石") == true)
        fight.usesCustomSettings = false
        #expect(fight.advancedOptionsSummary == nil)
    }

    @Test("pending accounts are scoped to a client and show each recoverable task once")
    func pendingAccounts() {
        let planID = UUID()
        let accountID = UUID()
        let fight = WorkflowStep(planID: planID, clientID: UUID(), accountID: accountID, task: .fight)
        let award = WorkflowStep(planID: planID, clientID: fight.clientID, accountID: accountID, task: .award)
        let other = WorkflowStep(planID: planID, clientID: UUID(), accountID: accountID, task: .fight)
        let pending = [other, fight, award].map {
            PendingWorkflowItem(step: $0, targets: [.task], reason: nil, lastFailure: nil)
        }
        let recovery = FightRecoveryItem(step: fight, result: .init(status: .failed),
                                         roundID: UUID(), clientKind: .yoStarJP, gameDayStart: Date(), weeklyAttempt: nil,
                                         canConfirmWeeklyCompletion: false, retryStage: "1-7", canHandleRegularWithoutRetry: false)
        let groups = PendingAccountWork.groups(items: pending, recovery: [recovery])
        #expect(groups.map(\.step) == [fight, other])
        #expect(groups.map { $0.tasks.map(\.step) } == [[award], [other]])
        #expect(groups.map { $0.recovery.map(\.step) } == [[fight], []])
    }

    @Test("confirming a regular fight keeps the diagnostic without adding a run")
    @MainActor
    func confirmingWithoutRetryPreservesHistory() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "review-history-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let model = AppModel(directories: directories, launchAgentsDirectory: root.appending(path: "LaunchAgents"),
                             managesSystemLaunchAgents: false, checksForUpdatesAutomatically: false,
                             allowsAutomaticMAAMaintenance: false)
        let account = AccountConfiguration(name: "测试账号")
        let client = ClientConfiguration(name: "测试客户端", kind: .yoStarJP, appPath: root.appending(path: "Fake.app").path,
                                         address: "127.0.0.1:65491", profileName: "review-history",
                                         bundleIdentifier: "dev.automaa.tests.review-history", accounts: [account])
        let plan = AutomationPlan.lightRoutine, now = Date()
        let step = WorkflowStep(planID: plan.id, clientID: client.id, accountID: account.id, task: .fight)
        let original = FightResult(status: .unconfirmed, stage: "1-7", reason: .interruptedBattle, kind: .regular)
        var state = ExecutionState().forGameDays(of: [client], at: now)
        let round = state.startRound(for: plan.id, at: now)
        state.record(original, for: step.key, at: now)
        let stateStore = ExecutionStateStore(directories: directories)
        try stateStore.save(state)
        let run = LogEntry(level: .warning, message: "部分完成", runID: UUID(), phase: .completed, planID: plan.id,
                           runSummary: .init(completedSteps: 0, failedSteps: 0, unexecutedSteps: 0, totalSteps: 1,
                                             unconfirmedSteps: 1), roundID: round.id)
        try HistoryStore(directories: directories).append(run)
        model.configuration = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
        model.reloadActivityHistory()
        let item = try #require(model.continuation(for: plan.id).fightRecoveryItems.first)
        #expect(item.title == "上次中途停止")
        #expect(!item.canConfirmWeeklyCompletion)
        #expect(model.continuation(for: plan.id).supplementGuidance?.contains("继续上次") == true)
        model.reviewFight(item, weeklyReward: true)
        #expect(model.fightRecoveryDestination == nil)
        model.handleRegularFightWithoutRetry(item)

        let logs = HistoryStore(directories: directories).load()
        let event = try #require(logs.first { $0.isManualFightDecision })
        #expect(event.roundID == round.id)
        #expect(event.runID == nil && event.phase == nil && event.runSummary == nil)
        #expect(event.fightResult?.status == .manuallyHandled)
        #expect(try stateStore.loadForExecution().fightProgress?[step.key]?.regular == original)
        let sessions = ActivityHistory.sessions(from: model.activityEntries)
        #expect(sessions.map(\.runID) == [run.runID])
        #expect(sessions.first?.runSummary == run.runSummary)
    }

    @Test("continuation lists the exact remaining scope independently of history")
    @MainActor
    func weeklyOnlyContinuation() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "continuation-ui-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let model = AppModel(directories: directories, launchAgentsDirectory: root.appending(path: "LaunchAgents"),
                             managesSystemLaunchAgents: false, checksForUpdatesAutomatically: false,
                             allowsAutomaticMAAMaintenance: false)
        let account = AccountConfiguration(name: "测试账号")
        let client = ClientConfiguration(name: "测试客户端", kind: .yoStarJP, appPath: root.appending(path: "Fake.app").path,
                                         address: "127.0.0.1:65491", profileName: "continuation-test",
                                         bundleIdentifier: "dev.automaa.tests.continuation", accounts: [account])
        var plan = AutomationPlan.lightRoutine
        plan.recruit.enabled = false
        plan.infrast.enabled = false
        plan.mall.enabled = false
        plan.fight.weeklyAnnihilation.enabled = true
        let step = WorkflowStep(planID: plan.id, clientID: client.id, accountID: account.id, task: .fight)
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        let round = state.startRound(for: plan.id, at: Date())
        var progress = FightProgress(regularStage: "1-7")
        progress.annihilation = .init(status: .unnecessary, reason: .insufficientSanity)
        progress.regular = .init(status: .completed, stage: "1-7", times: 3)
        state.fightProgress = [step.key: progress]
        state.record(progress.regular!, for: step.key)
        state.completedSteps.insert(WorkflowStep(planID: plan.id, clientID: client.id, accountID: account.id, task: .award).key)
        try ExecutionStateStore(directories: directories).save(state)
        var weekly = WeeklyAnnihilationState()
        weekly.record(progress.annihilation!, client: client, accountID: account.id,
                      weekStart: GameWeek(client: client.kind, at: Date()).start)
        try WeeklyAnnihilationStore(directories: directories).save(weekly)
        model.configuration = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
        model.reloadActivityHistory()
        #expect(model.continuation(for: plan.id).resumableRoundID == round.id)
        #expect(model.continuation(for: plan.id).pending == 1)
        #expect(model.continuation(for: plan.id).unconfirmed == 0)
        let pending = try #require(model.continuation(for: plan.id).pendingItems.first)
        #expect(pending.step == step)
        #expect(pending.targets == [.weeklyAnnihilation])
        #expect(pending.detail?.contains("理智不足") == true)
        #expect(model.continuation(for: plan.id).fightRecoveryItems.isEmpty)

        state.completedSteps.remove(WorkflowStep(planID: plan.id, clientID: client.id, accountID: account.id, task: .award).key)
        try ExecutionStateStore(directories: directories).save(state)
        model.reloadActivityHistory()
        #expect(model.continuation(for: plan.id).pendingItems.map(\.step.task) == [.fight, .award])

        state.record(.init(status: .unconfirmed, reason: .interruptedBattle), for: step.key)
        state.fightProgress?[step.key]?.regular = .init(status: .unconfirmed, reason: .interruptedBattle)
        try ExecutionStateStore(directories: directories).save(state)
        model.reloadActivityHistory()
        #expect(model.continuation(for: plan.id).resumableRoundID == round.id)
        #expect(model.continuation(for: plan.id).pendingItems.map(\.step.task) == [.award])
        #expect(model.continuation(for: plan.id).fightRecoveryItems.map(\.step) == [step])
    }
}
