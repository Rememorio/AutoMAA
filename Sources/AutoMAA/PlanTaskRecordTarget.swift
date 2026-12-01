import AutoMAAKit
import Foundation

struct PlanTaskRecordTarget: Hashable {
    let planID: UUID
    let roundID: UUID?
    let task: TaskKind
    let focusedStep: WorkflowStep?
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
}
