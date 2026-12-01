import AutoMAAKit
import Foundation
import SwiftUI
import Testing
@testable import AutoMAA

@Suite("Plan task status")
struct PlanTaskStatusTests {
    @Test("each target keeps its own outcomes and only confirmed fight phases are presented")
    func accountResultsRespectActualPhaseAndAccount() {
        let fixture = Fixture()
        var state = fixture.emptyState
        let round = state.startRound(for: fixture.plan.id, at: fixture.now)
        let confirmed = FightResult(status: .completed, stage: "1-7", times: 3, kind: .regular)
        state.record(confirmed, for: fixture.step(.fight).key, at: fixture.now)
        let weekly = FightResult(status: .completed, stage: "Annihilation", times: 1, kind: .annihilation)
        let failed = FightResult(status: .failed, stage: "2-1", reason: .stageUnavailable, kind: .regular)
        let second = fixture.step(.fight, account: 1)
        var progress = FightProgress(regularStage: "2-1")
        progress.annihilation = weekly
        progress.regular = failed
        state.fightProgress = [second.key: progress]
        state.record(failed, for: second.key, at: fixture.now)

        var event = fixture.entry(task: .fight, account: 1, level: .error, fightResult: failed)
        event.roundID = round.id
        event.executedFightPhases = [weekly, failed]
        let accounts = fixture.snapshot(state: state, entries: [event]).accounts(for: .fight)
        #expect(accounts.map(\.step) == [fixture.step(.fight), second])
        #expect(accounts.map(\.status) == [.success, .failure])
        #expect(accounts.map(\.settledPhases) == [[confirmed], [weekly]])
        #expect(accounts.last?.fightResult == failed)
        event.planID = UUID()
        let sharedWeekly = fixture.snapshot(state: state, entries: [event]).accounts(for: .fight)
        #expect(sharedWeekly.map(\.settledPhases) == [[confirmed], []])
    }

    @Test("a damaged task order can open its results and report blocking configuration problems")
    @MainActor
    func malformedConfigurationKeepsResultsAndReadinessAccessible() throws {
        var fixture = Fixture()
        fixture.plan.stepOrder = [.fight, .fight, .recruit]
        fixture.clients[0].accounts.append(fixture.clients[0].accounts[0])
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-plan-readiness-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let model = AppModel(directories: directories, launchAgentsDirectory: root.appending(path: "LaunchAgents"),
            managesSystemLaunchAgents: false, checksForUpdatesAutomatically: false, allowsAutomaticMAAMaintenance: false)
        model.configuration = .init(cliPath: "/usr/bin/true", clients: fixture.clients, plans: [fixture.plan])
        var state = ExecutionState().forGameDays(of: fixture.clients, at: Date())
        state.startRound(for: fixture.plan.id, at: Date())
        state.record(.init(status: .failed), for: fixture.step(.fight).key, at: Date())
        try ExecutionStateStore(directories: directories).save(state)
        model.reloadActivityHistory()

        let snapshot = fixture.snapshot()
        #expect(snapshot.taskOrder == [.fight, .recruit])
        #expect(snapshot.accounts(for: .fight).map(\.step) == [fixture.step(.fight), fixture.step(.fight, account: 1)])
        #expect(model.continuation(for: fixture.plan.id).fightRecoveryItems.count > 1)
        let host = NSHostingView(rootView: PlanEditorView(plan: .constant(fixture.plan)).environmentObject(model))
        host.frame.size = CGSize(width: 800, height: 500)
        host.layoutSubtreeIfNeeded()
        #expect(model.planRunState(planID: fixture.plan.id) == .configurationIncomplete)
        #expect(model.readinessIssues(for: fixture.plan.id).contains { $0.id.hasSuffix("-step-order") })
    }

    @Test("round results include resumed attempts and isolate a new run while preparing")
    func roundEventsHaveVerifiedIdentity() {
        let fixture = Fixture()
        var state = fixture.emptyState
        let round = state.startRound(for: fixture.plan.id, at: fixture.now)
        for account in [0, 1] { state.completedSteps.insert(fixture.step(.recruit, account: account).key) }
        var prior = fixture.entry(level: .success, runID: UUID())
        prior.roundID = round.id
        var archived = prior
        archived.id = UUID()
        archived.roundID = UUID()
        var foreign = prior
        foreign.id = UUID()
        foreign.planID = UUID()
        let current = fixture.entry(task: nil, phase: .preparing)
        let entries = [archived, foreign, prior, current]
        let preparing = fixture.snapshot(state: state, entries: entries, activeRun: fixture.active(phase: .preparing))
        #expect(preparing.isPreparingRound)
        #expect(preparing.roundEntries == [current])
        #expect(preparing.status(for: .recruit) == .none)

        var resumed = fixture.entry(task: .infrast)
        resumed.roundID = round.id
        let active = fixture.snapshot(state: state, entries: entries + [resumed], activeRun: fixture.active())
        #expect(!active.isPreparingRound)
        #expect(active.roundEntries == [prior, current, resumed])
        #expect(active.status(for: .recruit) == .success)
        #expect(active.status(for: .infrast) == .running)
        #expect(fixture.snapshot(state: state, entries: entries + [resumed]).roundEntries == [prior, resumed])
    }

    @Test("task record links preserve the round and select the requested account, running task or failure")
    func recordLinksResolveWithinTheRequestedScope() {
        let fixture = Fixture()
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: fixture.clients, plans: [fixture.plan])
        var state = fixture.emptyState
        let round = state.startRound(for: fixture.plan.id, at: fixture.now)
        var failure = fixture.entry(task: .infrast, level: .error)
        failure.roundID = round.id
        let progress = PlanContinuation(configuration: config, planID: fixture.plan.id, state: state, history: [failure],
                                        now: fixture.now, calendar: fixture.calendar)
        func target(_ snapshot: PlanTaskStatusSnapshot, task: TaskKind? = nil, step: WorkflowStep? = nil) -> PlanTaskRecordTarget {
            PlanTaskRecordTarget(plan: fixture.plan, statuses: snapshot, continuation: progress, task: task, focusing: step)
        }
        let failed = target(fixture.snapshot(state: state, entries: [failure]))
        #expect(failed.task == .infrast && failed.roundID == round.id)
        var running = fixture.entry(task: .award)
        running.roundID = round.id
        let live = fixture.snapshot(state: state, entries: [failure, running], activeRun: fixture.active())
        #expect(target(live).focusedStep == fixture.step(.award))
        let step = fixture.step(.fight, account: 1)
        #expect(target(live, step: step) == .init(planID: fixture.plan.id, roundID: round.id, task: .fight, focusedStep: step))
        #expect(target(live, task: .recruit, step: step).focusedStep == nil)
        #expect(target(live, task: .recruit).task == .recruit)
        let foreign = WorkflowStep(planID: UUID(), clientID: step.clientID, accountID: step.accountID, task: .fight)
        #expect(target(live, step: foreign).focusedStep == fixture.step(.award))
    }

    @Test("an archived round's failures cannot mark the current round's tasks")
    func statusesAreScopedToCurrentRound() {
        let fixture = Fixture()
        var state = fixture.emptyState
        let old = state.startRound(for: fixture.plan.id, at: fixture.now)
        var failure = fixture.entry(level: .error)
        failure.roundID = old.id
        state.startRound(for: fixture.plan.id, at: fixture.now)
        #expect(fixture.snapshot(state: state, entries: [failure]).status(for: .recruit) == .none)
        failure.roundID = state.currentRound(for: fixture.plan.id)?.id
        #expect(fixture.snapshot(state: state, entries: [failure]).status(for: .recruit) == .failure)
    }

    @Test("a task succeeds only after every participating account has a successful daily checkpoint")
    func successRequiresEveryTarget() {
        var fixture = Fixture()
        var state = fixture.completed(.recruit, accounts: [0])
        let entries = [fixture.entry(level: .success)]
        #expect(fixture.snapshot(state: state, entries: entries).status(for: .recruit) == .partial)
        #expect(fixture.snapshot(state: state).status(for: .recruit, hasPendingIssue: true) == .attention)
        let failure = fixture.entry(account: 1, level: .error)
        #expect(fixture.snapshot(state: state, entries: [failure]).status(for: .recruit, hasPendingIssue: true) == .failure)
        #expect(fixture.snapshot(entries: [fixture.entry(level: .success),
                                          fixture.entry(account: 1, level: .success)]).status(for: .recruit) == .none)
        state.completedSteps.insert(fixture.step(.recruit, account: 1).key)
        #expect(fixture.snapshot(state: state).status(for: .recruit) == .success)

        fixture.plan.includesAllEnabledAccounts = false
        fixture.plan.accountIDs = [fixture.clients[0].accounts[0].id]
        #expect(fixture.snapshot(state: fixture.completed(.recruit, accounts: [0])).status(for: .recruit) == .success)
        fixture.plan.recruit.enabled = false
        #expect(fixture.snapshot(state: state).status(for: .recruit) == .none)
    }

    @Test("disabled clients and accounts do not participate and an empty scope never vacuously succeeds")
    func targetScopeUsesEnabledParticipants() {
        var fixture = Fixture()
        let state = fixture.completed(.recruit, accounts: [0])
        fixture.clients[0].accounts[1].enabled = false
        #expect(fixture.snapshot(state: state).status(for: .recruit) == .success)
        fixture.clients[0].enabled = false
        #expect(fixture.snapshot(state: state).status(for: .recruit) == .none)
        fixture.clients = []
        #expect(fixture.snapshot(state: state).status(for: .recruit) == .none)
    }

    @Test("yesterday's checkpoints and foreign plan or account events do not fill today's task status")
    func statusesRespectDayAndIdentity() {
        let fixture = Fixture()
        var state = fixture.completed(.recruit)
        state.dateKey = ExecutionStateStore.dateKey(for: fixture.now.addingTimeInterval(-86_400), calendar: fixture.calendar)
        var foreignPlan = fixture.entry(level: .error)
        foreignPlan.planID = UUID()
        var foreignClient = fixture.entry(level: .error)
        foreignClient.clientID = UUID()
        var foreignAccount = fixture.entry(level: .error)
        foreignAccount.accountID = UUID()
        let yesterday = fixture.entry(level: .error, at: fixture.now.addingTimeInterval(-86_400))
        #expect(fixture.snapshot(state: state, entries: [foreignPlan, foreignClient, foreignAccount, yesterday])
            .status(for: .recruit) == .none)
        state = fixture.emptyState
        state.completedSteps.insert(WorkflowStep(planID: UUID(), clientID: fixture.clients[0].id,
            accountID: fixture.clients[0].accounts[0].id, task: .recruit).key)
        #expect(fixture.snapshot(state: state).status(for: .recruit) == .none)
    }

    @Test("only the current run's latest overall event can animate a task")
    func runningFollowsTheActualTask() {
        let fixture = Fixture()
        let recruit = fixture.entry()
        let active = fixture.active()
        #expect(fixture.snapshot(entries: [recruit], activeRun: active).status(for: .recruit) == .running)
        let next = fixture.entry(task: .infrast)
        let snapshot = fixture.snapshot(entries: [recruit, next], activeRun: active)
        #expect(snapshot.status(for: .recruit) == .none)
        #expect(snapshot.status(for: .infrast) == .running)
        let switching = fixture.entry(task: nil, phase: .switchingAccount)
        #expect(fixture.snapshot(entries: [recruit, switching], activeRun: fixture.active(phase: .switchingAccount))
            .status(for: .recruit) == .none)
        #expect(fixture.snapshot(entries: [recruit], activeRun: fixture.active(runID: UUID()))
            .status(for: .recruit) == .none)
        let foreign = PlanTaskStatusSnapshot.ActiveRun(planID: UUID(), runID: fixture.runID, phase: .runningTask)
        #expect(fixture.snapshot(entries: [recruit], activeRun: foreign).status(for: .recruit) == .none)
        let unidentified = PlanTaskStatusSnapshot.ActiveRun(planID: fixture.plan.id, runID: nil, phase: .runningTask)
        #expect(fixture.snapshot(entries: [recruit], activeRun: unidentified).status(for: .recruit) == .none)
    }

    @Test("an active task remains identifiable across midnight without reusing yesterday's idle status")
    func activeRunCanSpanMidnight() {
        let fixture = Fixture()
        let start = fixture.entry(at: fixture.now.addingTimeInterval(-86_400))
        #expect(fixture.snapshot(entries: [start], activeRun: fixture.active()).status(for: .recruit) == .running)
        #expect(fixture.snapshot(entries: [start]).status(for: .recruit) == .none)
    }

    @Test("an expired plan hides its old account results while preserving current weekly actions and in-flight work")
    func expiredRoundDoesNotPresentDailyCheckpointsFromAnAdvancedClient() throws {
        var fixture = Fixture()
        fixture.plan.fight.weeklyAnnihilation.enabled = true
        let old = fixture.now
        let now = old.addingTimeInterval(86_400)
        let client = fixture.clients[0], step = fixture.step(.fight)
        var state = fixture.emptyState.forGameDays(of: fixture.clients, at: now)
        let round = state.startRound(for: fixture.plan.id, at: old)
        let result = FightResult(status: .completed, stage: "1-7", times: 8, kind: .regular)
        var phase = FightProgress(regularStage: "1-7")
        phase.regular = result
        state.fightProgress = [step.key: phase]
        state.record(result, for: step.key, at: old)
        state.completedSteps.insert(fixture.step(.recruit).key)
        state.startRound(for: UUID(), at: now)
        var weekly = WeeklyAnnihilationState()
        weekly.record(.init(status: .unnecessary, reason: .navigationUnavailable, kind: .annihilation),
                      client: client, accountID: step.accountID, weekStart: GameWeek(client: client.kind, at: now).start)
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: fixture.clients, plans: [fixture.plan])
        let continuation = PlanContinuation(configuration: config, planID: fixture.plan.id, state: state, history: [],
                                            weeklyAnnihilation: weekly, now: now)
        #expect(continuation.weeklyRewardItems.map(\.step) == [step])

        var entry = fixture.entry(task: .award, at: old)
        entry.roundID = round.id
        let snapshot = PlanTaskStatusSnapshot(plan: fixture.plan, clients: fixture.clients, state: state, entries: [entry],
                                             weeklyAnnihilation: weekly, activeRun: fixture.active(), now: now)
        let account = try #require(snapshot.accounts(for: .fight).first)
        #expect(account.expired && account.status == .none && account.fightResult == nil && account.settledPhases.isEmpty)
        #expect(snapshot.accounts(for: .recruit).first?.status == PlanTaskStatus.none)
        #expect(snapshot.status(for: .award) == .running)
    }

    @Test("foreground task results update row feedback before the rest of the plan finishes")
    @MainActor
    func taskFeedbackFollowsPersistedResultsImmediately() throws {
        let fixture = Fixture()
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-live-task-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let model = AppModel(directories: directories, launchAgentsDirectory: root.appending(path: "LaunchAgents"),
            managesSystemLaunchAgents: false, checksForUpdatesAutomatically: false, allowsAutomaticMAAMaintenance: false)
        model.configuration = .init(cliPath: "/usr/bin/true", clients: fixture.clients, plans: [fixture.plan])
        model.isRunning = true
        model.runningPlanID = fixture.plan.id
        let store = ExecutionStateStore(directories: directories)
        var state = ExecutionState().forGameDays(of: fixture.clients, at: Date())

        func send(_ task: TaskKind, account: Int = 0, level: LogLevel = .info) {
            let entry = fixture.entry(task: task, account: account, level: level, at: Date())
            model.consume(.init(phase: .runningTask, message: entry.message, progress: 0, log: entry))
        }

        func status(_ task: TaskKind) -> PlanTaskStatus {
            PlanTaskStatusSnapshot(plan: fixture.plan, clients: fixture.clients, state: model.executionState,
                entries: model.activityEntries, activeRun: .init(planID: model.activePlanID, runID: model.activeRunID,
                    phase: model.activePhase), now: model.currentDate).status(for: task)
        }

        send(.recruit)
        #expect(status(.recruit) == .running)
        state.completedSteps.insert(fixture.step(.recruit).key)
        try store.save(state)
        send(.recruit, level: .success)
        #expect(status(.recruit) == .partial)
        send(.recruit, account: 1)
        #expect(status(.recruit) == .running)
        state.completedSteps.insert(fixture.step(.recruit, account: 1).key)
        try store.save(state)
        send(.recruit, account: 1, level: .success)
        #expect(status(.recruit) == .success)
        send(.infrast)
        #expect(status(.infrast) == .running)
        send(.infrast, level: .error)
        #expect(status(.infrast) == .failure)
        #expect(status(.recruit) == .success)
        #expect(status(.award) == .none)
        #expect(model.isWorkflowRunning)
    }

    @Test("a failed stage being retried via fallback is still in progress")
    func fallbackShowsFinalFailureOnlyAfterRetry() {
        let fixture = Fixture()
        let failed = FightResult(status: .failed, reason: .stageUnavailable, failurePhase: .navigation)
        var state = fixture.emptyState
        state.record(failed, for: fixture.step(.fight).key, at: fixture.now)
        let fallback = fixture.entry(task: .fight, level: .warning, fightResult: failed)
        #expect(fixture.snapshot(state: state, entries: [fallback], activeRun: fixture.active())
            .status(for: .fight) == .running)
        let preparing = fixture.entry(task: nil, phase: .switchingAccount)
        #expect(fixture.snapshot(state: state, entries: [fallback, preparing], activeRun: fixture.active(phase: .switchingAccount))
            .status(for: .fight) == .none)
        let final = fixture.entry(task: .fight, level: .error, fightResult: failed)
        #expect(fixture.snapshot(state: state, entries: [fallback, final], activeRun: fixture.active())
            .status(for: .fight) == .failure)
    }

    @Test("checkpoint skips do not animate and a newer attempt replaces an earlier task failure")
    func resolvedAndRetriedTasksDoNotKeepStaleFeedback() {
        let fixture = Fixture()
        let start = fixture.entry()
        #expect(fixture.snapshot(state: fixture.completed(.recruit, accounts: [0]), entries: [start],
                                 activeRun: fixture.active()).status(for: .recruit) == .partial)
        let failed = fixture.entry(level: .error)
        #expect(fixture.snapshot(entries: [failed]).status(for: .recruit) == .failure)
        #expect(fixture.snapshot(entries: [failed, start], activeRun: fixture.active()).status(for: .recruit) == .running)
        #expect(fixture.snapshot(entries: [failed, fixture.entry(level: .success)]).status(for: .recruit) == .none)
        #expect(fixture.snapshot(state: fixture.completed(.recruit), entries: [failed]).status(for: .recruit) == .success)
    }

    @Test("cancellation belongs to the unfinished task and preserves earlier successful tasks")
    func cancellationDoesNotBecomeCompletionOrAffectUnstartedTasks() {
        let fixture = Fixture()
        let state = fixture.completed(.recruit)
        let entries = [fixture.entry(level: .success), fixture.entry(account: 1, level: .success),
                       fixture.entry(task: .infrast), fixture.entry(task: nil, phase: .cancelled)]
        let snapshot = fixture.snapshot(state: state, entries: entries)
        #expect(snapshot.status(for: .recruit) == .success)
        #expect(snapshot.status(for: .infrast) == .cancelled)
        #expect(snapshot.status(for: .award) == .none)
        let cancelling = fixture.active(phase: .closing, isCancelling: true)
        #expect(fixture.snapshot(entries: [fixture.entry()], activeRun: cancelling).status(for: .recruit) == .cancelled)
        #expect(fixture.snapshot(entries: [fixture.entry(level: .success),
                                          fixture.entry(task: nil, phase: .cancelled)]).status(for: .recruit) == .none)
        #expect(fixture.snapshot(entries: [fixture.entry(), fixture.entry(task: nil, level: .success, phase: .cancelled)])
            .status(for: .recruit) == .cancelled)
    }

    @Test("later runs replace cancellation feedback and terminal task failures remain failures")
    func interruptionsRespectTheLatestAttempt() {
        let fixture = Fixture()
        let cancelled = [fixture.entry(), fixture.entry(task: nil, phase: .cancelled)]
        let later = fixture.entry(runID: UUID())
        #expect(fixture.snapshot(entries: cancelled + [later]).status(for: .recruit) == .none)
        #expect(fixture.snapshot(entries: [fixture.entry(), fixture.entry(task: nil, level: .error, phase: .failed)])
            .status(for: .recruit) == .failure)
        #expect(fixture.snapshot(entries: [fixture.entry(level: .error), fixture.entry(task: nil, phase: .cancelled)])
            .status(for: .recruit) == .failure)
        var state = fixture.emptyState
        state.record(.init(status: .failed), for: fixture.step(.fight).key, at: fixture.now)
        #expect(fixture.snapshot(state: state, entries: [fixture.entry(task: .fight, level: .error, runID: UUID()),
            fixture.entry(task: .fight),
            fixture.entry(task: nil, phase: .cancelled)]).status(for: .fight) == .cancelled)
    }

    @Test("fight confirmation, manual handling and unnecessary work never claim automatic success")
    func fightResultsRetainTheirMeaning() {
        let fixture = Fixture()
        var state = fixture.emptyState
        state.record(.init(status: .unconfirmed), for: fixture.step(.fight).key, at: fixture.now)
        #expect(fixture.snapshot(state: state).status(for: .fight) == .attention)
        state.record(.init(status: .manuallyHandled), for: fixture.step(.fight).key, at: fixture.now)
        #expect(fixture.snapshot(state: state).status(for: .fight) == .skipped)
        state.record(.init(status: .failed), for: fixture.step(.fight).key, at: fixture.now)
        #expect(fixture.snapshot(state: state).status(for: .fight) == .failure)
        for index in [0, 1] { state.record(.init(status: .unnecessary), for: fixture.step(.fight, account: index).key, at: fixture.now) }
        #expect(fixture.snapshot(state: state).status(for: .fight) == .skipped)
        state.record(.init(status: .unnecessary, reason: .navigationUnavailable), for: fixture.step(.fight).key, at: fixture.now)
        #expect(fixture.snapshot(state: state).status(for: .fight) == .attention)
        #expect(fixture.snapshot(state: fixture.completed(.fight)).status(for: .fight) == .success)
    }

    @Test("weekly annihilation invalidates an old completed fight checkpoint without resurrecting it from logs")
    func weeklyPendingWorkPreventsAGreenCheck() {
        var fixture = Fixture()
        fixture.plan.fight.weeklyAnnihilation.enabled = true
        let state = fixture.completed(.fight)
        let entries = [fixture.entry(task: .fight, level: .success,
                                    fightResult: .init(status: .completed)),
                       fixture.entry(task: .fight, account: 1, level: .success,
                                    fightResult: .init(status: .completed))]
        #expect(fixture.snapshot(state: state, entries: entries).status(for: .fight) == .none)
    }

    @Test("skipping regular fights keeps the separate weekly task visible")
    func regularSkipKeepsWeeklyProgress() throws {
        var fixture = Fixture()
        fixture.plan.fight.weeklyAnnihilation.enabled = true
        let step = fixture.step(.fight)
        var state = fixture.emptyState
        state.startRound(for: fixture.plan.id, at: fixture.now)
        let result = FightResult(status: .unconfirmed, stage: "1-7", kind: .regular)
        state.record(result, for: step.key, at: fixture.now)
        try state.handleRegularWithoutRetry(step, expected: result, at: fixture.now)
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: fixture.clients, plans: [fixture.plan])
        let continuation = PlanContinuation(configuration: config, planID: step.planID, state: state, history: [], now: fixture.now)
        let pending = try #require(continuation.pendingItems.first { $0.step == step })
        #expect(pending.targets == [.weeklyAnnihilation])
        let snapshot = fixture.snapshot(state: state)
        let account = try #require(snapshot.accounts(for: .fight).first)
        #expect(account.label(recovery: nil, pending: pending) == "本周剿灭未完成")
        #expect(snapshot.status(for: .fight, hasPendingIssue: true) == .attention)

        let client = fixture.clients[0]
        var weekly = WeeklyAnnihilationState()
        weekly.record(.init(status: .unconfirmed, reason: .navigationUnavailable, kind: .annihilation),
                      client: client, accountID: step.accountID, weekStart: GameWeek(client: client.kind, at: fixture.now).start)
        let uncertain = PlanTaskStatusSnapshot(plan: fixture.plan, clients: fixture.clients, state: state, entries: [],
                                               weeklyAnnihilation: weekly, now: fixture.now)
        #expect(uncertain.status(for: .fight) == .attention)
    }

    private struct Fixture {
        var plan = AutomationPlan.lightRoutine
        var clients: [ClientConfiguration]
        let runID = UUID()
        let now = ISO8601DateFormatter().date(from: "2026-11-02T12:00:00Z")!
        var calendar: Calendar {
            var value = Calendar(identifier: .gregorian)
            value.timeZone = TimeZone(secondsFromGMT: 0)!
            return value
        }
        var emptyState: ExecutionState {
            .init(dateKey: ExecutionStateStore.dateKey(for: now, calendar: calendar), updatedAt: now)
        }

        init() {
            let root = FileManager.default.temporaryDirectory.appending(path: "automaa-task-status-\(UUID())")
            clients = [.init(name: "演示客户端", kind: .official,
                appPath: root.appending(path: "Fixture.app").path, address: "127.0.0.1:61397",
                profileName: "task-status-fixture", bundleIdentifier: "dev.automaa.tests.task-status", accounts: [
                    .init(name: "演示账号 A", accountSelector: "TEST-A"),
                    .init(name: "演示账号 B", accountSelector: "TEST-B")
                ])]
        }

        func step(_ task: TaskKind, account: Int = 0) -> WorkflowStep {
            .init(planID: plan.id, clientID: clients[0].id, accountID: clients[0].accounts[account].id, task: task)
        }

        func completed(_ task: TaskKind, accounts: [Int] = [0, 1]) -> ExecutionState {
            var state = emptyState
            for index in accounts {
                if task == .fight { state.record(.init(status: .completed), for: step(task, account: index).key, at: now) }
                else { state.completedSteps.insert(step(task, account: index).key) }
            }
            return state
        }

        func active(phase: RunnerPhase = .runningTask, runID: UUID? = nil,
                    isCancelling: Bool = false) -> PlanTaskStatusSnapshot.ActiveRun {
            .init(planID: plan.id, runID: runID ?? self.runID, phase: phase, isCancelling: isCancelling)
        }

        func entry(task: TaskKind? = .recruit, account: Int = 0, level: LogLevel = .info,
                   phase: RunnerPhase = .runningTask, runID: UUID? = nil, at date: Date? = nil,
                   fightResult: FightResult? = nil) -> LogEntry {
            .init(timestamp: date ?? now, level: level, message: "演示任务事件", runID: runID ?? self.runID,
                  phase: phase, planID: plan.id, clientID: clients[0].id,
                  accountID: clients[0].accounts[account].id, task: task, fightResult: fightResult)
        }

        func snapshot(state: ExecutionState? = nil, entries: [LogEntry] = [],
                      activeRun: PlanTaskStatusSnapshot.ActiveRun? = nil) -> PlanTaskStatusSnapshot {
            .init(plan: plan, clients: clients, state: state ?? emptyState, entries: entries,
                  activeRun: activeRun, now: now, calendar: calendar)
        }
    }
}
