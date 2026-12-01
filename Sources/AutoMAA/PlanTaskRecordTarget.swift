import AutoMAAKit
import Foundation

struct PlanTaskRecordTarget: Hashable {
    let planID: UUID
    let roundID: UUID?
    let task: TaskKind
    let focusedStep: WorkflowStep?
}

extension PlanContinuation {
    var taskStepsNeedingAttention: Set<WorkflowStep> {
        let pending = pendingItems.filter { $0.reason != nil || $0.lastFailure != nil || $0.targets == [.weeklyAnnihilation] }
        return Set(pending.map(\.step) + fightRecoveryItems.map(\.step))
    }
}

extension PlanTaskRecordTarget {
    init(plan: AutomationPlan, statuses: PlanTaskStatusSnapshot, continuation: PlanContinuation,
         task requestedTask: TaskKind? = nil, focusing step: WorkflowStep? = nil) {
        let selected = step.flatMap { candidate in
            statuses.accounts(for: candidate.task).contains { $0.step == candidate } ? candidate : nil
        }
        let running = statuses.taskOrder.first { statuses.status(for: $0) == .running }
        let failure = continuation.pendingItems.first { $0.reason != nil || $0.lastFailure != nil }
        let pending = failure?.step.task ?? continuation.pendingItems.first?.step.task
        let unfinished = continuation.fightRecoveryItems.first?.step.task ?? pending
        let fallback = unfinished ?? plan.enabledTasks.first ?? .fight
        let task = requestedTask ?? selected?.task ?? running ?? fallback
        self.planID = plan.id
        self.roundID = continuation.roundID
        self.task = task
        self.focusedStep = selected?.task == task ? selected : statuses.accounts(for: task).first { $0.status == .running }?.step
    }

    func logEvent(in sessions: [ActivitySession], statuses: PlanTaskStatusSnapshot,
                  continuation: PlanContinuation, isCurrentRun: Bool,
                  weeklyState: WeeklyAnnihilationState, at date: Date) -> ActivityTaskRecordEvidence.Event? {
        let issues: Set<WorkflowStep> = !isCurrentRun && continuation.hasPendingWork ? continuation.taskStepsNeedingAttention : []
        let status = statuses.status(for: task, hasPendingIssue: issues.contains { $0.task == task })
        guard status != .none else { return nil }
        let weeklyIssues = Set(continuation.pendingItems.filter { $0.targets == [.weeklyAnnihilation] }.map(\.step)
            + continuation.fightRecoveryItems.filter(\.isWeeklyResult).map(\.step))
        var weekly: [WorkflowStep: WeeklyAnnihilationEntry] = [:]
        for step in weeklyIssues {
            if let attempt = weeklyState.entry(clientID: step.clientID, accountID: step.accountID),
               attempt.weekStart == GameWeek(client: attempt.clientKind, at: date).start {
                weekly[step] = attempt
            }
        }
        let evidence = ActivityTaskRecordEvidence(target: self, sessions: sessions, weeklyAttempts: weekly)
        let candidates = statuses.accounts(for: task).compactMap { account -> ActivityTaskRecordEvidence.Event? in
            let isIssue = status == .attention && issues.contains(account.step)
            let matchesStatus = account.status == (status == .partial ? .success : status)
            guard matchesStatus || isIssue else { return nil }
            if isIssue, weeklyIssues.contains(account.step) { return evidence.weeklyEvents[account.step] }
            guard !account.expired, let event = evidence.events[account.step], !event.isCheckpoint else { return nil }
            return event
        }
        return candidates.max { $0.entry.timestamp < $1.entry.timestamp }
    }
}
