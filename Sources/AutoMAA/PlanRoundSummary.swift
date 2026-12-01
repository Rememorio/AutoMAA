import AutoMAAKit
import Foundation

struct PlanResumeTarget: Equatable {
    let planID: UUID
    let roundID: UUID
}

extension PlanContinuation {
    var needsChoiceToContinue: Bool {
        let uncertain = retryDecisionItems
        return !uncertain.isEmpty && remainingCount == uncertain.count && !uncertain.contains(where: \.canRetrySafely)
    }

    var supplementGuidance: String? {
        guard resumableRoundID != nil else { return nil }
        if !needsChoiceToContinue { return "点「继续上次」做完剩下的任务。" }
        if retryDecisionItems.contains(where: \.hasUncertainTarget) {
            return "上次进入的关卡不确定。点「继续上次」可选择是否再试一次。"
        }
        return "上次作战可能已结算。点「继续上次」可选择是否再打。"
    }

    var weeklyRewardItems: [FightRecoveryItem] {
        var seen: Set<WorkflowStep> = []
        return fightRecoveryItems.filter { $0.canConfirmWeeklyCompletion && seen.insert($0.step).inserted }
    }
}
