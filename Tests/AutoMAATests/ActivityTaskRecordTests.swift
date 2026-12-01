import AutoMAAKit
import Foundation
import Testing
@testable import AutoMAA

struct ActivityTaskRecordTests {
    @Test("resumed tasks retain the attempt that actually ran, and each account opens its own task event")
    func exactTaskAndAttempt() throws {
        let plan = UUID(), round = UUID(), client = UUID(), first = UUID(), second = UUID()
        let firstRun = UUID(), resume = UUID()
        let focus = WorkflowStep(planID: plan, clientID: client, accountID: second, task: .recruit)
        let target = PlanTaskRecordTarget(planID: plan, roundID: round, task: .recruit, focusedStep: focus)
        func event(_ offset: Double, _ run: UUID, _ account: UUID, task: TaskKind = .recruit,
                   roundID: UUID? = round, level: LogLevel, message: String) -> LogEntry {
            .init(timestamp: Date(timeIntervalSince1970: offset), level: level, message: message, runID: run,
                  phase: .runningTask, planID: plan, clientID: client, accountID: account, task: task, roundID: roundID)
        }
        let done = event(1, firstRun, first, level: .success, message: "招募完成")
        let failure = event(2, firstRun, second, level: .error, message: "招募失败")
        let skipped = event(3, resume, first, level: .info, message: TaskKind.recruit.title + "本轮已处理，已跳过")
        let progress = event(4, resume, second, level: .info, message: "正在招募")
        let unrelated = event(5, resume, second, task: .award, level: .success, message: "奖励完成")
        let otherRound = event(6, UUID(), second, roundID: UUID(), level: .success, message: "其他轮次")
        let unknownRound = event(7, UUID(), second, roundID: nil, level: .success, message: "早期记录")
        let sessions = ActivityHistory.sessions(from: [done, failure, skipped, progress, unrelated, otherRound, unknownRound])
        let evidence = ActivityTaskRecordEvidence(target: target, sessions: sessions)
        let firstStep = WorkflowStep(planID: plan, clientID: client, accountID: first, task: .recruit)
        #expect(evidence.events.count == 2)
        let firstEvent = try #require(evidence.events[firstStep])
        #expect(firstEvent.entry.id == done.id)
        #expect(firstEvent.sessionID == sessions.first { $0.runID == firstRun }?.id)
        #expect(firstEvent.archivedStatus == "已完成")
        #expect(firstEvent.canOpenLog(forCurrentResult: true))
        #expect(evidence.events[focus]?.entry.id == progress.id)
        #expect(evidence.events[focus]?.archivedStatus == "未记录结果")
        let unknown = PlanTaskRecordTarget(planID: plan, roundID: nil, task: .recruit, focusedStep: nil)
        let empty = ActivityTaskRecordEvidence(target: unknown, sessions: sessions)
        #expect(empty.events.isEmpty)
    }

    @Test("a retained resume checkpoint can open its own archived skip but cannot stand in for a missing execution")
    func retainedCheckpointHasNoExecutionLink() throws {
        let step = WorkflowStep(planID: UUID(), clientID: UUID(), accountID: UUID(), task: .recruit)
        let round = UUID()
        let target = PlanTaskRecordTarget(planID: step.planID, roundID: round, task: step.task, focusedStep: step)
        let skip = LogEntry(level: .info, message: "账号「测试」：\(step.task.title)本轮已处理，已跳过",
                            runID: UUID(), phase: .runningTask, planID: step.planID, clientID: step.clientID,
                            accountID: step.accountID, task: step.task, roundID: round)
        let evidence = ActivityTaskRecordEvidence(target: target, sessions: ActivityHistory.sessions(from: [skip]))
        let event = try #require(evidence.events[step])
        #expect(!event.canOpenLog(forCurrentResult: true))
        #expect(event.canOpenLog(forCurrentResult: false))
        #expect(event.archivedStatus == "本次已跳过")
        #expect(event.entry.id == skip.id)
    }

    @Test("a task summary is temporary and never counted as a history session")
    func temporarySelection() {
        let target = PlanTaskRecordTarget(planID: UUID(), roundID: UUID(), task: .fight, focusedStep: nil)
        #expect(ActivityWorkspaceSelection.restored(.task(target), current: nil, history: ["a"], visibleTask: target) == .task(target))
        #expect(ActivityWorkspaceSelection.restored(.session("a"), current: nil, history: ["a"], visibleTask: target) == .session("a"))
        #expect(ActivityWorkspaceSelection.restored(.task(target), current: nil, history: ["a"]) == .session("a"))
        #expect(ActivityWorkspaceSelection.restored(.task(target), current: nil, history: []) == nil)
    }

    @Test("a focused live event stays with its historical run when the next run begins")
    func completedLiveLogSelection() {
        let previous = ActivityWorkspaceSelection.plan(UUID())
        let current = ActivityWorkspaceSelection.plan(UUID())
        #expect(ActivityWorkspaceSelection.restored(previous, current: current, history: ["newer", "finished"],
                                                     focusedSessionID: "finished") == .session("finished"))
        #expect(ActivityWorkspaceSelection.restored(previous, current: current, history: ["newer"],
                                                     focusedSessionID: "removed") == current)
    }

    @Test("a shared weekly issue links only to the matching annihilation phase of this round")
    func weeklyEvidenceAcrossPlansAndAttempts() throws {
        let client = ClientConfiguration(name: "测试", kind: .official, appPath: "/tmp/Fixture.app",
            address: "127.0.0.1:61749", profileName: "fixture", bundleIdentifier: "org.example.fixture", accounts: [])
        let step = WorkflowStep(planID: UUID(), clientID: client.id, accountID: UUID(), task: .fight)
        let round = UUID(), firstRun = UUID()
        let target = PlanTaskRecordTarget(planID: step.planID, roundID: round, task: .fight, focusedStep: step)
        let weekly = FightResult(status: .unnecessary, stage: "Annihilation", reason: .navigationUnavailable, kind: .annihilation)
        let regular = FightResult(status: .completed, stage: "1-7", times: 3, kind: .regular)
        func entry(at time: Double, run: UUID, plan: UUID, phases: [FightResult]) -> LogEntry {
            .init(timestamp: Date(timeIntervalSince1970: time), level: phases.isEmpty ? .info : .success,
                  message: "作战", runID: run, phase: .runningTask, planID: plan, clientID: client.id,
                  accountID: step.accountID, task: .fight, fightResult: phases.last, executedFightPhases: phases, roundID: round)
        }
        let begin = entry(at: 1, run: firstRun, plan: step.planID, phases: [])
        let combined = entry(at: 10, run: firstRun, plan: step.planID, phases: [weekly, regular])
        let laterRegular = entry(at: 20, run: UUID(), plan: step.planID, phases: [regular])
        let otherPlan = entry(at: 30, run: UUID(), plan: UUID(), phases: [weekly])
        let sessions = ActivityHistory.sessions(from: [begin, combined, laterRegular, otherPlan])
        func evidence(updatedAt time: Double, in sessions: [ActivitySession]) throws -> ActivityTaskRecordEvidence {
            var state = WeeklyAnnihilationState()
            let date = Date(timeIntervalSince1970: time)
            state.record(weekly, client: client, accountID: step.accountID, weekStart: GameWeek(client: client.kind, at: date).start,
                         at: date)
            let attempt = try #require(state.entry(clientID: client.id, accountID: step.accountID))
            return ActivityTaskRecordEvidence(target: target, sessions: sessions, weeklyAttempts: [step: attempt])
        }
        let original = try evidence(updatedAt: 5, in: sessions)
        #expect(original.weeklyEvents[step]?.entry.id == combined.id)
        #expect(original.events[step]?.entry.id == laterRegular.id)
        // The other plan later reports the same weekly issue. Neither local attempt produced that checkpoint.
        #expect(try evidence(updatedAt: 30, in: sessions).weeklyEvents[step] == nil)
        #expect(try evidence(updatedAt: 30, in: ActivityHistory.sessions(from: [laterRegular, otherPlan])).weeklyEvents[step] == nil)
    }
}
