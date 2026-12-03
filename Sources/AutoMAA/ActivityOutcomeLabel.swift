import AutoMAAKit
import SwiftUI

extension AppModel {
    var liveActivityOutcome: ActivityOutcome { isCancellingRun ? .stopping : .running }
}

struct ActivityOutcomeIcon: View {
    let outcome: ActivityOutcome

    var body: some View {
        if let symbol = outcome.symbol {
            Image(systemName: symbol)
                .foregroundStyle(outcome.color)
                .accessibilityHidden(true)
        }
    }
}

struct ActivityOutcomeLabel: View {
    @Environment(\.backgroundProminence) private var backgroundProminence
    let outcome: ActivityOutcome
    var isSelected = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let symbol = outcome.symbol {
                Image(systemName: symbol).accessibilityHidden(true)
            }
            Text(outcome.title)
        }
        .foregroundStyle(isSelected && backgroundProminence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(outcome.color))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

struct ActivityRunCaption {
    let outcome: ActivityOutcome
    let detail: String
    var text: String { "\(outcome.title) · \(detail)" }

    init(_ session: ActivitySession, attempts: Int = 1) {
        outcome = session.outcome
        if let blocker = session.startBlocker {
            detail = attempts > 1 ? "\(blocker.title) · \(attempts) 次尝试" : blocker.title
            return
        }

        let notices = session.warningCount + session.errorCount
        if outcome == .completed && notices > 0 {
            detail = "\(notices) 条提醒"
        } else if let run = session.runSummary, run.totalSteps > 0 {
            detail = Self.taskDetail(run)
        } else {
            detail = "\(session.entries.count) 条记录"
        }
    }

    private static func taskDetail(_ run: WorkflowRunSummary) -> String {
        switch (run.failedSteps, run.unconfirmedSteps, run.unexecutedSteps) {
        case (0, 0, 0): break
        case (let failed, 0, 0): return "\(failed) 项失败"
        case (0, let unconfirmed, 0): return "\(unconfirmed) 项结果未确认"
        case (0, 0, let unexecuted): return "\(unexecuted) 项未执行"
        default:
            let handled = run.completedSteps + run.unnecessarySteps + run.manuallyHandledSteps
            return "\(handled)/\(run.totalSteps) 项"
        }
        if run.pendingWeeklyAnnihilation > 0 { return "本周剿灭未完成" }
        if run.manuallyHandledSteps > 0 { return "\(run.manuallyHandledSteps) 项手动跳过" }
        if run.unnecessarySteps > 0 { return "\(run.unnecessarySteps) 项无需执行" }
        return "\(run.totalSteps) 项"
    }
}

struct ActivityRunCaptionLabel: View {
    @Environment(\.backgroundProminence) private var backgroundProminence
    let caption: ActivityRunCaption
    var isSelected = false
    var date: Date?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            ActivityOutcomeLabel(outcome: caption.outcome, isSelected: isSelected)
            Text("·").accessibilityHidden(true)
            Group {
                if let date {
                    Text("\(caption.detail) · \(date, format: .dateTime.month().day().hour().minute())")
                } else {
                    Text(caption.detail)
                }
            }
        }
        .foregroundStyle(isSelected && backgroundProminence == .increased ? HierarchicalShapeStyle.primary : .secondary)
        .accessibilityElement(children: .combine)
    }
}
